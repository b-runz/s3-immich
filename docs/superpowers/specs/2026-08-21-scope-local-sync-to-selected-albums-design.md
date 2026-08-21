# Scope local asset sync/hashing to selected backup albums

## Problem

`LocalSyncService.sync()`/`fullSync()` (`lib/domain/services/local_sync.service.dart`) currently syncs **every**
device album into the local DB — regardless of `backupSelection` — fetching the full per-asset list from the
native platform channel and upserting rows into `local_asset_entity` and `local_album_asset_entity` for each one.
`HashService` already correctly restricts hashing to `backupSelection == selected` albums
(`getBackupAlbums()`), but by the time it runs, every photo in every device album — WhatsApp Images, Screenshots,
Messenger, Instagram, etc. — has already been pulled into the DB whether or not the user ever intends to back it
up.

On the device inspected for the ML-background-processing investigation, this means 2,171 rows for "WhatsApp
Images" alone, and ~3,000 rows total, sit in `local_asset_entity`/`local_album_asset_entity` for albums whose
`backup_selection` is `none` (never decided) or `excluded` (explicitly declined). Only the "Camera" album is
`selected`. These rows are never hashed or uploaded (that part already works correctly) but they are permanently
tracked, diffed, and re-synced on every sync cycle for no purpose — the user only cares about backing up
explicitly selected albums.

The main "Photos" timeline (`lib/infrastructure/entities/merged_asset.drift`) already filters local-only assets to
`backup_selection = 0` (selected), excluding `= 2` (excluded) and — notably — also excluding `none` (`1`), so this
change doesn't affect what's visible in the main timeline. The user has confirmed they don't browse individual
non-backed-up device albums inside the app either, so nothing in the UI depends on those per-photo rows existing.

## Goal for this round

Stop tracking individual photos for albums that are not explicitly `selected` for backup — no per-asset DB rows,
no hashing, no per-asset diffing on every sync cycle — while still keeping one lightweight row per device album
(name, native photo count, selection state) so the backup-album-selection picker keeps working and remembers
excluded/selected choices across syncs. Also clean up the ~3,000 rows already synced under the old behavior for
albums that aren't currently selected.

## Changes

### 1. Persist `asset_count` on `local_album_entity`

Today `LocalAlbum.assetCount` (used by the picker and by `_albumsEqual`/`checkAddition` to detect "did this album
change" between syncs) is computed as `COUNT(*)` over `local_album_asset_entity` at query time
(`local_album.repository.dart:getAll()`). That's only accurate because every album is currently fully synced. Once
per-asset rows stop being written for non-selected albums, this join would report `0` for everything not selected —
breaking both the picker's photo-count display and the sync engine's own change-detection.

Add a real, persisted `asset_count INTEGER NOT NULL DEFAULT 0` column to `local_album_entity` (Drift schema
migration, bumping the schema version). Populate it directly from the native `PlatformAlbum.assetCount` value the
device already reports for every album, on every sync pass (`toLocalAlbums()` already carries this value through;
it just needs to be written to the new column instead of discarded). This becomes the single source of truth for
album photo counts everywhere — selected or not — decoupling "how many photos does this album have" from "do we
track those photos individually."

Migration also backfills the new column for existing rows via
`UPDATE local_album_entity SET asset_count = (SELECT COUNT(*) FROM local_album_asset_entity WHERE album_id = local_album_entity.id)`
so it starts accurate immediately, before the next sync pass corrects it from native truth.

### 2. Gate per-asset sync on `backupSelection == selected`

This applies to every path that currently writes per-asset rows unconditionally — both the full-sync path in
`lib/domain/services/local_sync.service.dart` and, most importantly, the far more frequent delta-sync path in
`lib/infrastructure/repositories/local_album.repository.dart`, which is what actually produced the WhatsApp
Images/Screenshots bloat in production (the full-sync methods below run comparatively rarely — only when
`shouldFullSync()` or an explicit full resync is requested):

- **`DriftLocalAlbumRepository.processDelta(updates, deletes, assetAlbums)`**: this runs on every ordinary delta
  sync (`LocalSyncService.sync(full: false)`, the periodic background/foreground path) and today unconditionally
  upserts every asset the native `getMediaChanges()` delta reports, plus its album memberships, regardless of
  selection. Gate it: only upsert an asset (and write its `local_album_asset_entity` mappings) if at least one of
  its reported album memberships (`assetAlbums[assetId]`) is a `selected` album. An asset reachable through a
  `selected` album keeps mapping rows for *all* of its listed albums, not just the selected one (iOS many-to-many
  safety). An asset whose delta event reports no `selected` membership is a complete no-op — its existing row (if
  any, from back when it was in scope) is left exactly as-is, consistent with the "no cleanup on deselect" decision
  below, rather than partially updated.
- **`LocalSyncService.addAlbum(album)`**: only fetch (`getAssetsForAlbum`) and upsert per-asset rows when
  `album.backupSelection == BackupSelection.selected`. Otherwise upsert just the album row (name, native
  `assetCount`, `updatedAt`) with no `toUpsert` assets.
- **`checkAddition(dbAlbum, deviceAlbum)`** and **`fullDiff(dbAlbum, deviceAlbum)`**: same gate. For a non-selected
  `dbAlbum`, skip the native per-asset fetch/diff entirely and just upsert the refreshed album metadata (including
  the new `asset_count`).
- **`sync()`**'s Android per-album delete-detection pass (`getAssetIdsForAlbum` + `syncDeletes`) is skipped for
  non-selected albums — there are no tracked per-asset rows to detect deletions in.

`fullSync()`'s `diffSortedLists` callbacks (`both: updateAlbum`, `onlySecond: addAlbum`) are unchanged in shape;
the gating lives inside `updateAlbum`/`addAlbum` themselves, so no caller-side changes are needed.

### 3. Populate a newly-selected album on demand

`BackupAlbumNotifier.selectAlbum()` (`lib/providers/backup/backup_album.provider.dart`) currently only flips
`backupSelection` in the DB. It's extended to also trigger the same fetch-and-upsert an `addAlbum` would do for
that one album, so its photos populate immediately instead of waiting for the next full/delta sync. The existing
hash pass (`HashService.hashAssets()`, already scoped to `selected` albums) then picks them up normally — no
change needed there.

`deselectAlbum()`/`excludeAlbum()` only flip `backupSelection` — no cleanup of rows synced while the album was
selected. (Per explicit decision: toggling selection off does not delete already-synced local rows or touch
anything already uploaded to S3.)

### 4. One-time cleanup migration for existing bloat

Part of the same Drift schema migration as change #1: delete `local_asset_entity` rows that are only reachable
through albums whose `backup_selection` is currently `none` or `excluded` — i.e. rows with no path to any
`selected` album via `local_album_asset_entity`. `local_album_asset_entity` mapping rows cascade-delete
automatically (existing `ON DELETE CASCADE` on the asset FK).

The "only reachable through" qualifier matters on iOS, where one photo can belong to multiple device albums
(unlike Android's one-to-one asset↔album mapping, per the existing comment in `local_album.repository.dart:delete()`).
The migration must not delete an asset that's also reachable through a `selected` album, e.g.:

```sql
DELETE FROM local_asset_entity
WHERE id NOT IN (
  SELECT laa.asset_id FROM local_album_asset_entity laa
  JOIN local_album_entity la ON la.id = laa.album_id
  WHERE la.backup_selection = 0 -- selected
);
```

## Non-goals

- No change to `HashService`'s album filtering — it already correctly restricts to `selected` albums.
- No change to the main timeline's asset visibility rules (`merged_asset.drift`) — already correct.
- No cleanup of already-synced rows on deselect/exclude (explicit decision — see change #3).
- No change to trashed-asset handling (`_syncTrashedAssets`) — already scoped to `selected` albums via existing
  queries in `trashed_local_asset.repository.dart`.
- No change to the separate ML background-processing teardown race
  (`docs/superpowers/specs/2026-08-18-ml-background-diagnostic-logging-design.md`) — confirmed as a real bug via
  on-device logs during this same investigation, but it's an independent problem with its own fix, tracked
  separately.
- No iOS-specific testing beyond preserving the existing many-to-many-safe deletion logic already present
  elsewhere in the codebase (`local_album.repository.dart:delete()`) — this spec generalizes that same safety
  property to the new migration.

## Verification

- Unit/medium tests for `addAlbum`/`checkAddition`/`fullDiff`: assert zero `local_asset_entity`/
  `local_album_asset_entity` rows are written for `none`/`excluded` albums, while `local_album_entity.asset_count`
  still reflects the native count.
- Unit test for `selectAlbum()`: assert per-asset rows populate immediately after selection.
- Migration test: seed rows for a mix of `selected`/`none`/`excluded` albums (including an iOS-style asset shared
  between a `selected` and a `none` album), run the migration, assert only truly-orphaned rows are purged.
- Manual: on the real device, select only "Camera" (as today), confirm `SELECT COUNT(*) FROM local_asset_entity`
  drops to roughly the Camera-only count after the migration runs, and that toggling a new album's selection in
  the picker populates its rows and eventually gets hashed/uploaded.
