# Deletion: tombstones, device-first order, and S3 proof

**Date:** 2026-09-11
**Status:** implemented 2026-09-11 (plan: docs/superpowers/plans/2026-09-11-deletion-tombstone.md)
**Supersedes:** the "Removal is always justified by S3" section and the "no tombstones" non-goal
of `2026-09-03-unified-asset-model-design.md`. Those are updated in place to point here.

## Problem

A deleted photo does not stay deleted. Three gaps in the current flow, all observed on device:

1. **The synced DB never learns about deletions.** Nothing in the delete path calls
   `GallerySyncService.markDirty`, so `.meta/s3immich.db.gz` keeps the row until some unrelated
   upload or ML pass happens to set the dirty flag.
2. **Pull resurrects the row.** `pull()` is a plain `INSERT OR IGNORE` union of the remote DB
   into the local one. Until a push replaces the remote snapshot, every launch and every
   background cycle re-adopts the row this phone just deleted. The row points at S3 objects that
   are gone, so the tile is blank until the thumbnail 404 removes it again, and the cycle
   repeats.
3. **The order is wrong for failure.** The row and the S3 objects go first, the device file
   last. A declined system dialog or a `photo_manager` error leaves the DCIM file in place; the
   next full local sync re-hashes it to the same checksum, recreates the row, and re-uploads it.

Rule 7 of the rewrite ("a row is removed only when S3 proves the object is gone") is right, but
today the proof only arrives lazily on a thumbnail fetch, and a removal is never durable.

## Goals

- A deletion made in S3 out of band (for example from `s3-web-view`) removes the row on the
  phone. This already works lazily on first view and stays lazy; no proactive check is added.
- A row removed on the phone stays removed: the next pull does not bring it back, and the next
  push carries the removal to `.meta/s3immich.db.gz`, so the synced DB reflects the phone.
- A deletion is only made durable when the bucket actually lacks the picture: either this app
  deleted the original successfully, or a fetch returned 404/NoSuchKey.
- Nothing is ever left half-deleted from the user's point of view.

## Non-goals

- Proactive bucket reconciliation, `HEAD` sweeps, or bucket listing. Out-of-band deletions are
  still discovered on first view via `handleFetchFailure`.
- Changing the bundled six-hour push cadence.
- Honouring tombstones in local discovery. A real file in a backup album is backed up, period.
- Multi-device semantics. The phone remains the sole writer.

## Design

### 1. Tombstone table

```sql
CREATE TABLE IF NOT EXISTS deleted_asset (
  checksum           TEXT    NOT NULL PRIMARY KEY,
  deleted_at_utc_ms  INTEGER NOT NULL
);
```

- Created in `Drift`'s `beforeOpen` (`db.repository.dart`) with `CREATE TABLE IF NOT EXISTS`,
  the same way `vector_store.dart` creates its tables. `schemaVersion` stays `1`; there is no
  Drift table class and no codegen. Existing installs get the table on next open with no
  reinstall.
- Not in `GallerySyncService._unionedTables`. The pull never reads `remote.deleted_asset`.
- Not created by the takeout importer, exactly like `import_failure`. The importer's "exactly
  the seven unioned tables" test is unaffected.
- It rides along inside the pushed `db.gz` because that is the same file. Harmless: nothing
  reads it back, and every push replaces the whole file, so the remote copy is always exactly
  the local table at push time, never a merge.

### 2. Every row removal leaves a tombstone

`AssetWriter.deleteAsset(checksum)` becomes, in one transaction:

```sql
DELETE FROM gallery_asset WHERE checksum = ?;
INSERT OR REPLACE INTO deleted_asset (checksum, deleted_at_utc_ms) VALUES (?, ?);
```

It keeps reading the four S3 key columns first and returning the non-empty ones, and it keeps
emitting `GalleryDataChangedEvent`. Children and the FTS row still cascade.

This is the single choke point, so every caller tombstones without knowing it:

- the in-app delete (`AssetHandler._deleteByRemoteKey`),
- the 404 path (`GallerySyncService.handleFetchFailure`; narrowed from 404/403, see §5),
- `ActionService._deleteLocalAssets` and `LocalSyncService._forgetLocalCopy` dropping a
  never-backed-up row whose file left the device.

Local-only rows matter as much as backed-up ones: they are in the pushed DB, so without a
tombstone the union would resurrect them as rows whose `local_id` points at nothing.

### 3. Pull never adopts a tombstoned row

`gallery_asset` gains a static tombstone clause:

```sql
INSERT OR IGNORE INTO gallery_asset
  SELECT * FROM remote.gallery_asset
  WHERE checksum NOT IN (SELECT checksum FROM main.deleted_asset);
```

**Narrowed 2026-09-11 (final review):** the three children — `gallery_label`, `gallery_face`,
`gallery_album_asset` — do NOT repeat the tombstone check. They are filtered on the parent's
existence instead:

```sql
INSERT OR IGNORE INTO gallery_label
  SELECT * FROM remote.gallery_label
  WHERE checksum IN (SELECT checksum FROM main.gallery_asset);
-- same clause on gallery_face, gallery_album_asset
```

The FK-violation reasoning is unchanged and is why the children need a clause at all:
`INSERT OR IGNORE` ignores only `UNIQUE`/`NOT NULL`/`CHECK`/PK conflicts, not a foreign-key
violation, so a label for a checksum this pull is about to skip would fail the whole pull.
Parent-exists honours a tombstone transitively (a skipped `gallery_asset` row is, by
construction, never a match for its children's `WHERE checksum IN (SELECT checksum FROM
gallery_asset)`) without naming `deleted_asset` a second time, and it fixes a bug the repeated
tombstone check had: since gallery_asset's own filter blocks the row only from *remote*
adoption, a checksum tombstoned and then re-discovered on the device (`upsertLocalDiscovered`
after a stale tombstone) has a real local `gallery_asset` row again but a stale, still-present
tombstone — a repeated `checksum NOT IN (SELECT checksum FROM deleted_asset)` clause on the
children would keep refusing that row's remote labels, faces, and album membership even though
its parent is right there. Parent-exists adopts them normally, because it never looks at
`deleted_asset` at all.

`person`, `album`, and `label_embedding` stay unfiltered — they carry neither a tombstoned
checksum nor a foreign key to one.

Filtering at adoption rather than deleting after the union is deliberate. A tombstone can then
never remove a row that exists locally. If a tombstoned checksum is re-discovered on the device
(a second copy, a re-download), `upsertLocalDiscovered` creates the row, it uploads and pushes
normally, and the stale tombstone is inert until it is pruned.

This does not conflict with rewrite rule 4: the clause is a fixed `WHERE`, not a `CASE WHEN` or a
conditionally concatenated query.

### 4. Tombstone pruning

At the end of every successful pull:

```sql
DELETE FROM deleted_asset
 WHERE deleted_at_utc_ms < ?   -- now - 30 days
   AND deleted_at_utc_ms < ?;  -- last successful push (PushScheduleStore.lastPushUtcMs)
```

If no push has ever succeeded, nothing is pruned.

Why both conditions:

- **Older than the last successful push** is the guarantee. A push uploads the local file, which
  lost the row when the tombstone was written, so any tombstone created before that push is
  provably absent from the remote snapshot. No pull of that snapshot can bring the row back.
- **Older than 30 days** covers the one case the push time cannot: an older `db.gz` published
  over the bucket by hand. If that happens after a tombstone expired, the row comes back once
  and the existing 404 path removes and re-tombstones it.

### 5. Delete order and S3 proof

The in-app delete runs device → S3 original → row. Nothing is half-deleted on failure.

**`ActionService.deleteRemoteAndLocal(remoteIds, localIds)`** (and `trash`,
`trashRemoteAndDeleteLocal`, which delegate to it):

1. Filter `localIds` through `AssetMediaRepository.existingIds` as today, and delete the
   survivors with `deleteAll`. Ids MediaStore no longer knows count as already gone.
2. Compute `stillOnDevice = requested − deleted − alreadyGone`. If it is empty, proceed with all
   `remoteIds`. Otherwise, for each remote id look the row up with `AssetQueries.byRemoteKey`
   and drop the id if its `local_id` is in `stillOnDevice`. Those assets are left completely
   intact: file, row, and S3 objects.
3. Call `AssetApiRepository.delete(remainingRemoteIds, true)` if any remain.
4. Run the existing row bookkeeping for `deleted + alreadyGone` local ids (delete a
   never-backed-up row, clear `local_id` on a backed-up one). In the trash path the row is
   already gone from step 3, so this is a no-op for those.

`deleteLocal` is unchanged apart from inheriting the tombstone from `deleteAsset`.

**`AssetHandler._deleteByRemoteKey(remoteKey)`**:

1. `row = byRemoteKey(remoteKey)`; unknown key is a no-op as today.
2. If S3 is configured, `deleteObject(row.remoteKey)`. **Its error is not swallowed.** S3
   `DELETE` is idempotent, so an already-missing original succeeds and counts as proof of
   absence. A failure propagates, the handler returns a non-2xx response, the action reports
   failure, and the row keeps standing with no tombstone.
3. Best-effort `deleteObject` on the non-empty `thumb_key`, `live_photo_key`,
   `face_sidecar_key`, errors swallowed as today. An orphaned thumbnail is a bucket-hygiene
   matter, not a correctness one.
4. `AssetWriter.deleteAsset(row.checksum)` — row and tombstone. The returned key set is ignored
   because the keys were read from the row in step 1.

When S3 is not configured the handler deletes the row and tombstones as today; there is no
bucket to prove anything against.

**Narrowed 2026-09-11 (final review):** proof of absence is a bare `404` or a coded `NoSuchKey`
only. `403` and `NoSuchBucket` are no longer proof: a `403` describes the credentials presenting
the request — a rotated key, a bucket-policy change, a presign clock skew — not the object, and
`NoSuchBucket` says nothing about any one object, only that the whole bucket cannot be reached.
Now that removal writes a durable tombstone and marks the database dirty, treating either as
absence would turn a credentials or bucket misconfiguration into permanent, propagated metadata
loss as the user scrolls through the timeline — one row at a time, pushed to the bucket on the
next flush. This matches the line the 2026-09-09 hydration spec already draws
(`FaceVectorHydrationService._isObjectAbsent`).

### 6. Deletions reach the synced DB

`AssetWriter._notifyChanged()` additionally calls `GallerySyncService.instance?.markDirty()`.
`markDirty` gains a guard: it only writes when the flag is not already set, so a full local sync
writing thousands of rows costs one `Store.put`, not thousands.

Consequence: every local mutation, add or delete, rides the next due flush. This is rewrite
rule 5 ("DB updated and uploaded immediately on add and on delete") within the bundled cadence.
`pull()` does not go through the writer, so a pull that changes nothing does not dirty the DB.

`GallerySyncService.instance` is `null` in writer unit tests, so the call is a no-op there.

## Failure matrix

| Step that fails | Result |
|---|---|
| Device delete declined for some files | Those assets untouched everywhere; the rest deleted normally |
| Device delete succeeded, S3 original delete fails | Row keeps standing, no tombstone, action reports failure. Asset becomes remote-only; full local sync clears the stale `local_id`. User can retry. |
| Thumbnail / sidecar delete fails | Row and tombstone written; orphan object left in bucket |
| Push fails after a delete | Dirty flag stays set; tombstone blocks re-adoption meanwhile; next flush retries |
| Phone offline for 30+ days after a delete | Tombstone not pruned (no push newer than it); nothing changes |
| Older `db.gz` hand-published after a tombstone expired | Row comes back once; thumbnail 404 removes and re-tombstones it |

## Files

- `lib/infrastructure/repositories/db.repository.dart` — `CREATE TABLE IF NOT EXISTS
  deleted_asset` in `beforeOpen`.
- `lib/infrastructure/db/asset_writer.dart` — `deleteAsset` tombstones in the same transaction;
  `_notifyChanged` marks the sync service dirty.
- `lib/services/gallery_sync.service.dart` — filtered union statements, pruning after a
  successful union, guarded `markDirty`.
- `lib/infrastructure/local_server/handlers/asset_handler.dart` — S3 original before row, error
  propagated.
- `lib/services/action.service.dart` — device copy first, per-asset sparing of declined files.
- `docs/superpowers/specs/2026-09-03-unified-asset-model-design.md` — removal section and
  non-goal updated to point here.

## Tests

- **Writer:** `deleteAsset` inserts a tombstone with the row's checksum and a timestamp; the
  table exists on a freshly opened DB; `_notifyChanged` marks a fake sync service dirty exactly
  once across many writes.
- **Pull:** a tombstoned row in the remote DB is not adopted, nor are its labels, faces, or
  album memberships; a non-tombstoned row alongside it still is; a row that exists locally and
  is tombstoned survives the pull; pruning removes a tombstone older than both 30 days and the
  last push, keeps one older than 30 days with no push since, keeps one newer than 30 days;
  after pruning the row is adopted again.
- **Handler:** S3 original is deleted before the row; a failing original delete leaves the row
  and writes no tombstone and yields a non-2xx response; a failing thumbnail delete still removes
  the row; unconfigured S3 removes the row and tombstones.
- **Action service:** device copies are deleted before the remote call (flips the three existing
  "remote before local" assertions); a remote id whose device copy was declined is dropped from
  the remote call; ids already gone from MediaStore still count as deleted.
- **Sync service:** `markDirty` writes once when clean and not again when already dirty.

## Open point for implementation

The worktree currently carries uncommitted changes to `action.service.dart` and an untracked
`test/services/action.service_test.dart` from earlier work (the 2026-09-10 local-ids fix). This
change builds on top of them; they should be committed first so the two are separable.
