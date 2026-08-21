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

Add a real, persisted `asset_count INTEGER NOT NULL DEFAULT 0` column to `local_album_entity`. Populate it directly
from the native `PlatformAlbum.assetCount` value the device already reports for every album, on every sync pass
(`toLocalAlbums()` already carries this value through; it just needs to be written to the new column instead of
discarded). This becomes the single source of truth for album photo counts everywhere — selected or not —
decoupling "how many photos does this album have" from "do we track those photos individually."

`schemaVersion` stays at its current value (28) — there is no new version. Instead, the column is folded into the
existing `from27To28` migration step and the v28 schema snapshot (`drift_schemas/main/drift_schema_v28.json`,
`test/drift/main/generated/schema_v28.dart`, regenerated via `dart run drift_dev schema dump`/`schema generate`
against the already-updated entity, then wired into `from27To28` with an extra `m.addColumn` call). This keeps a
fresh install (`createAll()`, which reflects whatever the entity currently declares) and an in-place upgrade from
an older version fully consistent — both end up with the same v28 shape. No manual backfill `UPDATE` is needed:
`m.addColumn` with the column's own `withDefault(0)` populates existing rows with `0` automatically, exactly as a
fresh install starts at `0` until the first sync pass corrects it from native truth.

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

### 4. Existing bloat is cleared by clearing app data, not by a migration

**No devices are in the field for this app** — it's a personal fork with a single known dev device. Clearing app
data before this ships is required, for two separate reasons. First, discarding the ~3,000 already-synced
`local_asset_entity`/`local_album_asset_entity` rows for non-selected albums (see the implementation plan's Task 7),
since there's no reason to carry that dead weight forward when there's no user base depending on an in-place
upgrade preserving it. Second, and independently, change #1's schema mechanics do **not** self-heal on the real
device: `schemaVersion` reached 28 back on 2026-05-21 (commit `e2ffef4f`), months before this branch, so the dev
device is almost certainly already sitting at `PRAGMA user_version = 28`. Drift's `onUpgrade` never runs for a
28→28 no-op, and there is no schema self-healing in `beforeOpen`, so the `from27To28` step that adds `asset_count`
never executes on that device — it only benefits a device upgrading from v27 or earlier. Without clearing app data
(or running a manual `ALTER TABLE`), the app would throw `no such column: asset_count` on the very first
`local_album_entity` read. No code deletes those rows or migrates that device in place — the DB is simply
recreated from scratch on that device, which resolves both problems at once.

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
- No dedicated data-correctness migration test beyond the existing generic schema-shape test
  (`test/drift/main/migration_test.dart`) — that test already validates the `from27To28` step produces a schema
  exactly matching the (now corrected) v28 snapshot for every version pair ending at 28, which is the only
  correctness property change #1's migration mechanics need.

## Verification

- Unit/medium tests for `addAlbum`/`checkAddition`/`fullDiff`: assert zero `local_asset_entity`/
  `local_album_asset_entity` rows are written for `none`/`excluded` albums, while `local_album_entity.asset_count`
  still reflects the native count.
- Unit test for `selectAlbum()`: assert per-asset rows populate immediately after selection.
- Manual: clear app data on the real device, install the build containing this change, select only "Camera" (as
  today), confirm `SELECT COUNT(*) FROM local_asset_entity` stays close to the Camera-only count rather than
  regrowing to ~4,000+ after a sync cycle, and that toggling a new album's selection in the picker populates its
  rows and eventually gets hashed/uploaded.
