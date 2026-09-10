# Face-vector hydration from `.faces/*.json.gz`

**Status:** implemented 2026-09-09 (plan: `docs/superpowers/plans/2026-09-09-face-vector-hydration.md`)
**Date:** 2026-09-09
**Depends on:** `2026-09-03-unified-asset-model-design.md` ("Person ids are stable", "Faces:
`.faces/*.json.gz` in the bucket"), `2026-09-08-takeout-importer-unified-model-design.md` (section 5),
`2026-08-22-ml-background-sweep-design.md` and `2026-08-22-ml-drain-bounded-wait-design.md` (the
pacing pattern this mirrors)

## Problem

Face vectors are deliberately split across three places. `gallery_face` rows carry the box and a
`has_embedding` flag and travel in `.meta/s3immich.db.gz`. The 192-float vector for each face lives
only in the local, never-uploaded `face_vectors.sqlite`, ATTACHed as `vectors`. The durable copy is
`.faces/{remote_key}.json.gz` in the bucket, one sidecar per photo, and `gallery_asset.face_sidecar_key`
names it. `vectors.cluster_centroids` holds one averaged vector per person and is derived data.

`PersonClustering.assignFace` (`lib/infrastructure/ml/person_clustering.dart`) decides which person a
new face belongs to by comparing against every row in `vectors.cluster_centroids`. Nothing else.

After a wipe, the first pull unions the bucket database and brings in `gallery_face` rows with
`has_embedding = 1`, `person` rows and `face_sidecar_key`s. Both local vector tables start empty and
**nothing fills them**: `VectorStore.missingFaceIds` exists for exactly this and has no caller, and the
pre-rewrite `DbSyncService._rehydrateMissingFaceVectors` (which fetched every missing sidecar inline at
the end of `pull()`) was deleted in Task 0 and never rebuilt. The unified-model spec assumes the step
exists ("a restored phone recomputes [centroids] from whichever member vectors have rehydrated"), but no
task produced it.

Consequence: on a restored phone, every new face finds zero centroids and mints a new person. People
seeded by the importer never gain members. Person pages still browse correctly (they join `gallery_face`
to `person` and read crops by `faces/{person_id}.jpg`); only clustering is blind. The gap was invisible
while the importer wrote `has_embedding = 0`; as of 2026-09-09 it seeds embedded, clustered faces with
sidecars, so a seeded library now arrives with thousands of pointers and no vectors.

A second, adjacent defect surfaced while reading the code and is folded in as a prerequisite:
`backgroundSyncNativeEntrypoint` (`lib/domain/services/background_worker.service.dart`) constructs its own
`GallerySyncService` but never calls `VectorStore.attachVectors`, so in the background isolate every
`assignFace` call fails on a missing `vectors.cluster_centroids` table and is swallowed by the
"Face detection failed" catch. Hydration cannot run there either until this is fixed.

## Goals

- A restored phone ends up with every vector the bucket holds for the faces it knows about, and a
  centroid for every person, without blocking `pull()`, `push()`, or the UI.
- Fetching is paced: one sidecar at a time, bounded batches, yielding between items, so a seeded
  library with thousands of sidecars hydrates over minutes in the background rather than stalling
  first launch.
- Idempotent and resumable: a kill mid-sweep loses nothing; the next kick continues from whatever is
  still missing.
- The fresh-bucket steady state (scan detects a face, stores the vector locally, uploads the sidecar)
  is unchanged, and clustering keeps using the on-phone `vectors` database only.

## Design

### 1. A separate service, kicked after a successful pull and at isolate start

New `FaceVectorHydrationService` in `lib/services/face_vector_hydration.service.dart`, constructed with
the Drift connection and the `S3Service`, exposing a static `instance` like `GallerySyncService` and
`ThumbnailCacheService`. It owns a `VectorStore` and a `PersonClustering` built on the same connection.

It is not folded into `GallerySyncService` (whose contract is "pull, union, push" and must stay free
of long-running network loops) nor into `MlWorkerService` (which drains a queue of local files to scan;
hydration has no file and no queue). The only new edge between them is one call:

- `GallerySyncService._pull()` calls `FaceVectorHydrationService.instance?.kick()` immediately after it
  emits `GalleryDataChangedEvent` on a `unioned` outcome. Not on `noRemote` (nothing to hydrate) and not
  on `failed`.
- `main.dart` calls `kick()` once after `attachVectors` and before the startup pull, so a sweep
  interrupted by a previous app kill resumes without waiting for the network round-trip.
- `backgroundSyncNativeEntrypoint` calls `attachVectors` (the prerequisite fix above, with the same
  `face_vectors.sqlite` path `main.dart` uses), registers the service instance, and `_backgroundLoop`
  calls `kick()` at the start of the cycle, before the unscanned ML sweep is launched — so the sweep
  sees `isRunning` and defers its face scans (section 5), and so the drain gets the whole cycle rather
  than whatever is left after backup. The kick is skipped when `S3Service.isConfigured` is false.
  `_handleCleanup` calls `stop()` alongside the ML worker's stop.

`kick()` is non-blocking and idempotent: if a drain is running it returns; otherwise it starts one
with `unawaited(_drain())`, the same shape as `MlWorkerService.start()`. `stop()` sets a separate
stop-requested flag and the drain exits after the item in flight; it deliberately does not clear the
running flag, so a `kick()` racing a stopping drain cannot start a second, overlapping one.
`isRunning` exposes the running flag read-only and stays true until the drain has actually exited,
which is what section 5 needs. `awaitIdle()` polls it at 100 ms like the ML worker's, for tests and
for the background worker's bounded teardown.

**Pacing, concretely.** The drain is strictly sequential: one `GET` in flight at a time, never a
parallel fan-out. It selects work in batches of `batchSize = 25` assets. Within a batch it fetches
each sidecar, writes its vectors, and waits `yieldInterval = 50 ms` (the ML worker's constant) before
the next, so the shared Drift connection is never monopolised. After each batch it recomputes the
centroids touched by that batch (section 4), then selects the next batch. It runs until a selection
returns no rows or `stop()` is called. In the foreground that means "until done"; in the background
isolate it means "as far as this cycle's window allows", and convergence happens across cycles exactly
as the ML sweep converges.

### 2. Finding work

One query, run per batch:

```sql
SELECT a.checksum, a.face_sidecar_key
  FROM gallery_asset a
 WHERE EXISTS (
         SELECT 1 FROM gallery_face f
          WHERE f.checksum = a.checksum
            AND f.has_embedding = 1
            AND NOT EXISTS (SELECT 1 FROM vectors.face_vectors v WHERE v.face_id = f.face_id))
 ORDER BY a.sort_time_utc_ms DESC
 LIMIT ?
```

Newest first, because a user who just restored is most likely to take a new photo of someone who also
appears in recent photos. `VectorStore.missingFaceIds` stays as the per-face primitive tests already
cover; this per-asset query is what the drain uses, added to `VectorStore` as `assetsMissingVectors(limit)`
returning `(checksum, faceSidecarKey)` pairs.

The key is always read off the row. It is never derived from `remote_key` by convention: both writers
(`MlWorkerService._uploadFaceSidecar` and the importer) stamp `face_sidecar_key` only once the object
is actually in the bucket, so the column is the truth about what exists.

**`face_sidecar_key = ''` with a face flagged `has_embedding = 1`** is excluded by the query itself
(`WHERE a.face_sidecar_key != ''`) rather than skipped row by row: there is nothing to fetch for it,
so it must not cost a selection slot, a yield or a per-row warning. `MlWorkerService._uploadFaceSidecar`
does produce these rows — it swallows a failed upload after `assignFace` has already set the flag — so
they are common, not a writer bug. `VectorStore.countAssetsWithoutSidecarKey` counts them and the
drain logs the total once per drain at `warning`, alongside `countAssetsMissingVectors`'s remaining
total at `info`.

**Rows the query would return forever** are held in an in-memory `_skipped` set of checksums for the
lifetime of the process, logged once each at `warning`, and excluded from later selections by the
drain (filtered in Dart after the query, which simply over-fetches by the skip count). Nothing is
written to the database for them. The two cases:

- A sidecar that decodes fine but does not contain a face id the row claims is embedded: the two
  writers disagree; leave the row alone and let a human look.
- A sidecar that fails to decompress or parse.

A process restart clears the set and retries them, which is cheap (one `GET` each) and correct if the
bucket has been repaired in the meantime.

Re-running with nothing missing costs one indexed query and does nothing else.

### 3. Failure semantics

The sweep calls `S3Service.getObject` and classifies the `MinioS3Error` itself, deliberately more
narrowly than `S3Service.tryGetObject` or `GallerySyncService.handleFetchFailure`: **only a bare HTTP
404 or an S3 error code of `NoSuchKey` proves the object is absent.** `NoSuchBucket` (even when it
arrives with a 404 status) and every 403 — `AccessDenied`, `InvalidAccessKeyId`,
`SignatureDoesNotMatch` — describe the bucket or the credentials, not the object, and end the drain
without writing anything. Treating them as absence would clear `has_embedding` across the whole
library on a stale access key and push that snapshot to S3. As a second guard, `maxConsecutiveAbsences
= 10` proven absences in a row within one drain log at `severe` and end it: a run that long means the
bucket or the credentials are more likely wrong than the library is. The absences already recorded
stay recorded — each was individually proven — and the next kick re-selects whatever is left.

- **Proven absence (bare 404 or `NoSuchKey`).** The bucket has shown the claim `has_embedding = 1` to
  be false for every face on that asset that has no local vector. Write
  `UPDATE gallery_face SET has_embedding = 0 WHERE checksum = ?` (skipping faces that do have a row in
  `vectors.face_vectors` — for those the flag is true regardless of the sidecar) and
  `GallerySyncService.instance?.markDirty()` so the correction rides the next bundled push. Rationale: S3 is authoritative in every
  case (rewrite rule 7); leaving the flag at 1 would re-select the asset on every kick forever, and the
  in-memory skip set is the wrong tool for a fact that should outlive the process. The faces keep their
  `person_id` and their box; they simply become unembedded faces, as the pre-embedding importer used to
  produce. They are not rescanned: `face_scanned_at_ms` is already set, and a rescan would mint a new
  face id for the same box. Nothing else is deleted.
- **Network error, timeout, 5xx, any other throw from S3.** Not an absence. Leave every row untouched,
  log at `warning`, and **end the current drain** rather than continue hammering an unreachable bucket.
  The next `kick()` (next successful pull, or next app start) resumes. No backoff timer of its own: the
  pull cadence already is the backoff.
- **Per-asset decode failures** (bad gzip, bad JSON, wrong shape) go to `_skipped` (section 2) and the
  drain continues with the next asset.
- **Faces in a sidecar that `gallery_face` does not know** (a face id with no row) are ignored. The
  sidecar is the bucket's copy of what some device once embedded; `gallery_face` decides what exists.

The sweep never blocks `pull()` or `push()`: it runs on its own future, holds no lock either of them
takes, and its only synced-table write is the `has_embedding = 0` correction, which is a plain
`UPDATE` on rows the union has already inserted.

### 4. Centroid rebuild

`PersonClustering._recomputeCentroid(personId)` becomes public as `recomputeCentroid(personId)`. Its
body is unchanged: mean of every member face's stored vector, skipping members with no vector yet,
L2-normalised, written with `putClusterCentroid`. It is exactly what `assignFace` already calls after
adding a member to an existing person, so hydration and live clustering keep one definition of a
centroid.

The drain records the `person_id` of every face whose vector it writes (read from `gallery_face` when
it looks the face up). At the end of each batch of 25 it calls `recomputeCentroid` once per distinct
person touched. Not per face: a person with 40 members in one batch would otherwise be averaged 40
times for the same result. Not only at the end of the whole sweep: the sweep may be stopped by the
background worker's teardown, and a centroid computed from the members that have landed so far is
still a better match target than none. A person whose members are split across batches gets its
centroid refined batch by batch; the final value is the same as one recompute at the end.

`is_confirmed` plays no part here. Confirmation stops `assignFace` from moving a person's existing
faces; it says nothing about the centroid, which is derived data and must track the members.

No centroid is ever read from S3 or from the remote database. Centroids are recomputed on the phone
from vectors, full stop, as the unified-model spec requires.

### 5. A scan arriving while hydration is partial

Recommendation: **defer the face kind of a scan while a hydration drain is running.** In
`MlWorkerService._drain`, the face block's `_runIfUnscanned('face', ...)` gains one extra gate: if
`FaceVectorHydrationService.instance?.isRunning == true`, skip the face action entirely, do not call
`markScanned(checksum, 'face')`, and log at `info`. OCR and labels proceed as normal. Because
`face_scanned_at_ms` stays 0, the existing unscanned sweep (`LocalPhotoWatcherService.sweepUnscannedAssets`,
run at foreground start and every background cycle) re-enqueues the asset, and its face scan runs
once hydration has finished. One boolean check, no new state, no new table.

What the user notices: after a restore, faces in brand-new photos appear a few minutes later than
OCR and labels for the same photos. Nothing else.

Rejected alternative: let the scan run and accept that a face whose true person's centroid has not
landed yet mints a duplicate person. The duplicate is permanent: person ids are never regenerated and
merging is a deliberate user action, so the only way out is a manual merge for every person this
happens to. A few minutes of deferral is cheaper than a permanent artefact. Automatic mint-then-merge
is re-clustering, a non-goal.

Residual: if hydration ends on a network error (section 3) `isRunning` is false again, so scans resume
against whatever centroids exist. That can still mint a duplicate for a person whose vectors have not
arrived. It is the same failure the phone has today for a person it has never seen, bounded to the
window between a network failure and the next successful pull, and accepted.

### 6. The fresh-bucket steady state needs no new upload path

`MlWorkerService` already does the whole write side. `_detectAndAssignFace` inserts the `gallery_face`
row, `assignFace` stores the vector in `vectors.face_vectors`, sets `has_embedding = 1`, and updates or
creates the centroid; `_uploadFaceSidecar` then uploads `.faces/{remote_key}.json.gz` for every embedded
face on the asset and stamps `face_sidecar_key` on the row only after the upload succeeds. The bundled
push carries the rows to S3. On an empty bucket the sequence is: no faces anywhere, scan detects one,
local vector plus person plus centroid exist immediately, sidecar and rows follow. Exactly the additive
behaviour asked for.

The one thing missing for that path is the prerequisite in section 1: in the background isolate
`vectors` is never attached, so `assignFace` throws and the face is never stored. Attaching it there is
part of this change.

### 7. What the user notices

- Person pages, names, cover crops and "photos of this person" work immediately after a restore. They
  never needed vectors.
- Search, timeline and albums are unaffected; hydration touches neither the FTS table nor `gallery_asset`
  columns the UI reads.
- For a few minutes after a restore of a seeded library, new photos get OCR and labels first and faces a
  little later (section 5). Once hydration completes, a new face of a seeded person joins that person.
- Data usage: one small `GET` per photo that has embedded faces, once per device lifetime. Sidecars are a
  few kilobytes each.

### 8. Non-goals

- Bulk re-clustering of existing faces, on the phone or anywhere. Person ids are stable.
- Changing the sidecar format (`[{"faceId", "embedding": [floats]}]`, gzipped) or its key.
- Per-person or on-demand lazy fetch (only pull vectors for a person the user opens). The user chose the
  paced sweep; the whole missing set is the unit of work.
- Restoring `cluster_centroids` from S3 or from the remote database. Centroids are recomputed, never
  restored.
- Merging duplicate people automatically.
- Rescanning faces whose sidecar turned out to be absent.
- Any UI for hydration progress. Logs only.

## Testing

Unit tests in `test/services/face_vector_hydration_service_test.dart`, using the in-memory Drift database
and `MockS3Service` (mocktail) the sync tests already use, `VectorStore.attachVectors()` with no path
for an in-memory `vectors` schema, and `AssetWriter`/raw SQL to seed `gallery_asset`, `gallery_face` and
`person` rows. Sidecar fixtures are built by gzipping the JSON shape `_uploadFaceSidecar` writes.

- **Vectors land.** Two assets, three faces flagged embedded, S3 returns a valid sidecar for each:
  after `kick()` and `awaitIdle()`, `vectors.face_vectors` holds all three, byte-equal to the fixture
  floats, and `assetsMissingVectors` returns nothing.
- **Centroid recomputed.** Two faces of one person across two assets: after hydration
  `clusterCentroid(personId)` equals the normalised mean of the two vectors. A person with one hydrated
  and one still-missing member gets the mean of the one that landed.
- **Proven absence.** S3 returns `null` (404) for one asset: its faces end with `has_embedding = 0`,
  `markDirty` was called, the other asset still hydrates, and a second `kick()` selects nothing.
- **Network error leaves state untouched and stops the drain.** S3 throws a non-404 error for the first
  asset: no vector written, no flag changed, the second asset is not fetched in this drain, and a later
  `kick()` after S3 recovers hydrates both.
- **Bounded batch honoured.** 60 assets missing vectors, `batchSize = 25`: S3 sees at most one `GET` in
  flight at any time, centroid recompute is invoked once per touched person per batch (spy on
  `PersonClustering`), and all 60 land by `awaitIdle()`.
- **Skip set.** An asset with `face_sidecar_key = ''` and one whose sidecar omits a claimed face id are
  each fetched or inspected once, logged, and not re-selected within the process; nothing is written for
  them.
- **Idempotent.** With nothing missing, `kick()` performs one query and no S3 call.
- **Nothing runs after a failed pull.** `GallerySyncService.pull()` returning `failed` or `noRemote` does
  not call `kick()`; `unioned` does (spy via a fake `FaceVectorHydrationService.instance`).
- **Face scan defers while hydrating.** `MlWorkerService` with `isRunning == true`: the face kind is
  skipped, `face_scanned_at_ms` stays 0, OCR and label kinds still run and stamp their timestamps.

`flutter analyze` clean; `mise test` green; the two `flutter test` invocations never run concurrently
(Windows `sqlite3.dll` contention noted in the master plan).

On device, after Task 14's restore: pull `immich_logs.sqlite` and confirm a hydration start line after
the first `unioned` pull, a steadily decreasing "missing" count across batches, and, after completion,
that a newly taken photo of a seeded person attaches to that person rather than minting a new one.
