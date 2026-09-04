# Bucket deletion reconciliation

**Status:** design, not yet implemented
**Date:** 2026-09-01

## Problem

`s3-web-view`, the browser gallery that reads the same bucket, can now delete
photos. It removes two objects — the original `YYYY/MM/DD/NAME.jpg` and its
`.thumbs/` twin — and nothing else. It deliberately does not touch
`.meta/s3immich.db.gz`, because this app is that file's only durable writer:
anything the browser wrote there would be overwritten by the next `push()`.

So the bucket and the snapshot drift apart. A deleted photo keeps its
`remote_asset_entity` row, and the search index built from that row keeps
matching a key that no longer exists.

The agreed contract is that the bucket is the source of truth and this app
reconciles against it:

> a row whose object is gone from the bucket is a row this app drops.

The browser side documents the same contract in its README and takes no other
action.

## What makes this harder than it looks

`push()` refuses to publish a DB smaller than the one already on S3
(`lib/services/db_sync.service.dart:283`). Its justification is explicit:

> A successful pull-before-push merges every remote row and the merge is
> additive, so `local >= remote` is an invariant here; a violation means the
> merge did not do what it claimed. No percentage threshold — the invariant is
> exact.

That guard exists because an empty DB replaced 7,075 assets on 2026-08-31.
`_localAssetCount()` (`:149`) is `SELECT COUNT(*) FROM remote_asset_entity` —
every row, tombstoned or not.

**Deleting rows breaks that invariant.** Left as is, the first reconciliation
would drop the count below the published `assetCount`, `push()` would abort,
`_clearSyncTimeForRepull()` would fire, the next `pull()` would re-download,
and `INSERT OR REPLACE INTO remote_asset_entity` (`:484`) would reinstate every
deleted row. The photo resurrects and the device refuses to push until it
re-merges.

Deletion is therefore not a feature that can be bolted on beside the guard. It
needs a replacement invariant that is just as exact.

## Design

### 1. Tombstones make the total monotonic again

Add a table whose only job is to keep the guard's arithmetic honest:

```sql
CREATE TABLE IF NOT EXISTS deleted_asset_entity (
  id         TEXT PRIMARY KEY,   -- the S3 object key, as in remote_asset_entity.id
  deleted_at DATETIME NOT NULL   -- when this device observed the object gone
);
```

Define

```
total = |remote_asset_entity| + |deleted_asset_entity|
```

and every operation leaves `total` non-decreasing:

| Operation | assets | tombstones | total |
|---|---|---|---|
| Backup uploads a new asset | +1 | 0 | **+1** |
| Reconciliation drops an asset | −1 | +1 | **0** |
| Merge adds unseen assets | +n | 0 | **+n** |
| Merge adds unseen tombstones, then applies them | −m | +m | **0** |

`total` is monotonically non-decreasing on every device, which restores an
exact invariant with no percentage threshold — the same shape of guarantee the
existing comment insists on, and the reason a tombstone table earns its keep
over a bare counter in `Store`. A counter cannot survive a re-pull or travel
between devices; a table does both for free.

The tombstones also propagate deletions directly. Without them, a second
device would keep its rows until its own sweep ran, and any `push()` in that
window would republish the very rows the first device removed. With them, a
device applies the deletion the moment it merges.

### 2. The reconciliation pass

**New file:** `lib/services/bucket_reconcile.service.dart`

```
Future<ReconcileOutcome> reconcile()
```

1. Record `startedAt = DateTime.now().toUtc()`.
2. List the bucket with `S3Service.listPrefix('')`
   (`lib/services/s3/s3_service.dart:306`; `listAllObjectsV2` pages
   internally). Discard keys under `.thumbs/` and `.meta/`. Build a
   `Set<String>` of the survivors.
3. Select candidate rows:

   ```sql
   SELECT id FROM remote_asset_entity
    WHERE uploaded_at IS NOT NULL
      AND uploaded_at < :startedAt
   ```

   `uploaded_at` is set together with `id = s3Key` in `markAsBackedUp`
   (`lib/infrastructure/repositories/backup.repository.dart:102`, `:109`), so it
   is exactly the marker for "we believe this object is in the bucket". Both
   clauses matter: `IS NULL` excludes an asset queued but never uploaded, and
   `< startedAt` excludes one uploaded *during* the listing, which would
   otherwise look missing because the listing predates it.
4. `missing = candidates - bucketKeys`.
5. In one transaction, for every missing id: insert a tombstone, then delete
   the asset row and its dependents (§4).
6. Return the counts. Do **not** push — see §5.

### 3. Fail closed, with no threshold

Chosen deliberately over a percentage cap, matching the house style of the
existing guards: the pass either has a complete, trustworthy listing or it does
nothing at all.

- `listPrefix` throws → abort, delete nothing, log `severe`.
- The listing completes but is **empty** → abort. A bucket this app has
  uploaded to never legitimately lists zero media objects; zero means a
  misconfigured client, a wrong bucket, or a truncated result.
- The S3 client is unconfigured → abort.
- Anything else — including a diff covering most of the library — is trusted
  and applied. A complete listing is authoritative by definition; there is no
  half-authoritative case for a threshold to arbitrate.

An aborted pass is a no-op that logs and returns; it never partially applies.

### 4. Dependent rows

Foreign keys are enabled (`PRAGMA foreign_keys = ON`,
`lib/infrastructure/repositories/db.repository.dart:312`), so deleting a
`remote_asset_entity` row cascades to everything declaring
`references(RemoteAssetEntity, #id, onDelete: KeyAction.cascade)`:
`remote_exif_entity`, `asset_face_entity`, `asset_edit_entity`,
`memory_asset_entity`, `remote_album_asset_entity`,
`remote_asset_cloud_id_entity`. `remote_album_entity.thumbnail_asset_id` is
`setNull` and needs nothing.

Three stores have **no** foreign key and must be deleted explicitly, in the
same transaction:

| Store | Why it escapes the cascade |
|---|---|
| `asset_label_entity` | Raw `asset_id TEXT`, no FK (`lib/infrastructure/ml/label_ml_schema.dart:10`) |
| `asset_fts` | FTS5 virtual table (`lib/infrastructure/ml/ocr_ml_schema.dart:25`) |
| `vectors.face_vectors` | Lives in an attached DB; FKs do not cross databases (`lib/infrastructure/ml/face_ml_schema.dart:152`) |

`label_embedding_entity` is keyed by label, not by asset, and is left alone — an
embedding for a label no longer used costs a row and nothing else.

Any locally cached thumbnail for the asset should be evicted too; the browser
has already deleted the `.thumbs/` object, so the cache entry can never be
refilled.

### 5. Where it runs

Sync cadence is unchanged. The pass is a task in the existing worker pattern,
alongside `syncRemote()`, `hashAssets()` and `syncCloudIds()` in
`lib/domain/utils/background_sync.dart`, sequenced from
`background_worker.service.dart` **after** `syncRemote()` and before the backup
cycle's `push()`.

That order matters. Running after the pull means the merge has already
reinstated whatever the remote knows, so the pass sees the union and reconciles
it in one go. Running before `push()` means the tombstones it creates are in the
DB that gets published, so other devices learn about them on their next pull.

The pass does not call `push()` itself; the existing backup cycle does that, and
inserting a second publisher is how concurrent-write bugs start.

### 6. The reworked guard

In `push()`, replace the live-row comparison with the total.

```dart
final localTotal  = localAssetCount + localTombstoneCount;
final remoteTotal = remoteAssetCount + remoteDeletedCount;
if (localTotal < remoteTotal) { /* abort, clear sync time, log severe */ }
```

Everything else about the guard is kept verbatim: pull-before-push,
`provesLocalIsCurrent`, the count either side of the WAL checkpoint with `min()`
published, the fail-closed treatment of a null count, and
`_clearSyncTimeForRepull()` on a shortfall. Only the quantity being compared
changes, and only its justification needs rewriting — from "the merge is
additive" to "assets plus tombstones is monotonic".

`_localAssetCount()` stays as it is and gains a sibling
`_localTombstoneCount()`. Both are counted either side of the checkpoint and the
smaller taken, for the reason already documented there.

### 7. `db-status.json`

Add one field beside the existing `assetCount`:

```json
{ "lastModified": 1756732800000, "assetCount": 7063, "deletedCount": 12 }
```

**A missing `deletedCount` reads as 0**, which keeps every existing snapshot and
the PC importer's output valid: before any deletion has happened `deletedCount`
is 0, and the new comparison reduces exactly to the old one. The separate
"status file carries no `assetCount`" path is untouched.

### 8. Merging tombstones

In `_mergeRemoteDb`, after the asset merge:

```sql
INSERT OR IGNORE INTO deleted_asset_entity SELECT * FROM remote.deleted_asset_entity;
DELETE FROM remote_asset_entity WHERE id IN (SELECT id FROM deleted_asset_entity);
```

then the explicit dependent deletes from §4 for the ids just removed.

`INSERT OR IGNORE` keeps the tombstone table additive, so it merges with the
same semantics as everything else and a tombstone can never be un-set by a
merge. Wrap the pair in `try`/`catch` the way the album and label merges already
are, so a remote DB written before this table existed merges as it does today.

Order matters here too: assets merge first with `INSERT OR REPLACE`, which can
reinstate a row this device had dropped; the tombstone pass immediately after
removes it again. The end state does not depend on which side is staler.

## Interaction with the PC importer

The importer republishes a DB built from its own source rather than from the
bucket, so it does not know about tombstones. If it overwrites `s3immich.db.gz`
without carrying `deleted_asset_entity` forward, previously deleted assets
reappear in the snapshot and every device re-learns them as live rows — until
each device's next reconciliation removes them again.

The convergent end state is correct, but it flaps. **The importer should carry
the existing `deleted_asset_entity` forward and exclude tombstoned ids from the
DB it builds.** Out of scope here; tracked as follow-up work.

## Testing

Unit, against an in-memory Drift DB with a stubbed `S3Service`:

- an asset whose key is absent from the listing is tombstoned and its row deleted
- an asset whose key is present is untouched
- `uploaded_at IS NULL` is never tombstoned, even when absent from the listing
- `uploaded_at >= startedAt` is never tombstoned (the upload-during-listing race)
- a throwing `listPrefix` deletes nothing
- an empty listing deletes nothing, even with rows present
- label, FTS and face-vector rows for a tombstoned asset are all gone
- `total` is unchanged across a reconciliation, and the reworked guard permits
  the subsequent push
- a stale device with 0 assets and 0 tombstones still fails the guard against a
  remote total of 7,075 — the 2026-08-31 regression, retained
- merging a remote tombstone deletes the local asset row
- merging a remote DB with no `deleted_asset_entity` table succeeds

## Out of scope

- Deleting bucket objects from the phone. `S3Service.deleteObject` exists
  (`lib/services/s3/s3_service.dart:301`) but this pass only ever reads the
  listing; the browser is the only deleter.
- Any UI. This is a background reconciliation with no surface.
- Restoring a deleted asset. A tombstone is final here; undo belongs to bucket
  versioning, if anywhere.
- Purging old tombstones. They are ~40 bytes each and the guard depends on them;
  a purge rule needs proof that every device has seen them, which nothing
  currently tracks.
