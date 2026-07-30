# Face Vector Sidecar Files — Design

**Date:** 2026-07-30
**Status:** Approved

## Context

`asset_face_entity.face_embedding` (a `float32[512]` BLOB, ~2 KB, one per detected face — see `docs/face-clustering-spec.md`) currently lives as a column in the same SQLite file that `DbSyncService.push()`/`pull()` stream wholesale to/from `.meta/s3immich.db` on every sync (`push()` gzip-streams the raw local file; it does not build a filtered export first).

This is the same failure shape as two incidents already hit and fixed in this project (see `memory/project_gotchas.md`):

- `asset_label_entity` grew to 10M+ rows / 1.3GB+ from missing dedup, making every query — including search — take 80-120s.
- `DbSyncService.push()` threw `Error: Out of Memory` reading the whole DB into memory twice before upload, crashing the app.

`face_embedding` is the same shape of risk: unbounded per-row BLOB growth in a table that gets fully round-tripped through S3 on every push and pull, regardless of how little actually changed. The PC takeout-importer is the bigger risk of the two, since a single Takeout import run can create tens of thousands of face rows (and therefore vectors) in one pass — `face_cluster.py`'s DBSCAN step already reads every embedding into memory at once.

Goal: get raw vectors out of the file that syncs through S3, while keeping on-device (and on-PC) face matching working exactly as it does today.

## Section 1: Schema — flag instead of BLOB in the synced DB

`asset_face_entity.face_embedding BLOB` is replaced by `has_embedding INTEGER NOT NULL DEFAULT 0 CHECK (has_embedding IN (0,1))`, matching the existing `is_visible` column's style. This is the only face-vector-related state that travels through `.meta/s3immich.db` — a single bit per face row instead of a 2KB BLOB.

Files changed:
- `lib/infrastructure/ml/face_ml_schema.dart` — `ensureColumns` adds `has_embedding`, migrates existing `face_embedding` data (Section 4), stops adding/reading `face_embedding`
- `takeout-importer/db_builder.py` — `asset_face_entity` DDL: `face_embedding BLOB` → `has_embedding INTEGER NOT NULL DEFAULT 0`

## Section 2: Local-only vector store

Raw vectors move to a second, local-only SQLite database that is never uploaded:

- Mobile: `{documentsDir}/face_vectors.sqlite`
- PC: `face_vectors.db` alongside `immich.db`

Schema (same on both sides):
```sql
CREATE TABLE face_vectors (
  face_id TEXT PRIMARY KEY,
  embedding BLOB NOT NULL
);
```

This is `ATTACH`ed to the main connection (the same pattern `DbSyncService` already uses for `ATTACH DATABASE '$remotePath' AS remote`), so matching stays a single query:

```sql
SELECT f.person_id, v.embedding
FROM asset_face_entity f
JOIN vectors.face_vectors v ON v.face_id = f.id
WHERE f.person_id IS NOT NULL
```

`AssetFaceMlRepository.assignOrCreatePerson` and `face_cluster.py`'s embedding read both switch to this query shape. The nearest-neighbour algorithm itself (linear scan, cosine distance, `compute()` isolate offload) is unchanged — this is a storage-location change only. No ANN index, no per-person centroid: the existing spec's own numbers put a full linear scan under 25ms up to ~50,000 persons, well past what a personal library needs.

Files changed:
- `lib/infrastructure/repositories/asset_face_ml.repository.dart` — attach `face_vectors.sqlite`, rewrite `assignOrCreatePerson`'s SELECT/UPDATE to use it instead of `asset_face_entity.face_embedding`
- `takeout-importer/face_cluster.py` — same query change

## Section 3: S3 sidecar files

One file per source image, holding every face detected in that image:

```
.faces/{s3Key}.json.gz
```

e.g. `.faces/2020/03/06/IMG_20200306_120932.jpg.json.gz`, mirroring the existing `.thumbs/{s3Key}` convention. Plain gzip, not tar — it's a single JSON document, and both Dart and Python have gzip built in.

Content: gzip'd JSON array —
```json
[
  {"faceId": "<uuid>", "embedding": [0.0123, -0.045, ...]},
  {"faceId": "<uuid>", "embedding": [...]}
]
```

## Section 4: Write path

**Mobile** (`MlWorkerService` → `AssetFaceMlRepository`, per photo processed):
1. After embedding a photo's faces (unchanged detection/crop/embed steps), write each vector into local `face_vectors` and set `has_embedding = 1` on the corresponding `asset_face_entity` row(s).
2. Build the JSON array for every face found in that photo, gzip it, upload to `.faces/{remoteId}.json.gz` via `S3Service`.

**PC** (`db_builder.py`, `face_cluster.py`, `embed_existing_faces.py`):
- `db_builder.py`: as each image's faces are embedded, write vectors to local `face_vectors.db`, set `has_embedding`, and write that image's sidecar JSON before moving to the next image.
- `embed_existing_faces.py`: same change — replace `UPDATE asset_face_entity SET face_embedding = ?` with a `face_vectors` insert + flag update + sidecar write.
- `face_cluster.py`: reads embeddings from `face_vectors.db` (Section 2) instead of `asset_face_entity.face_embedding`.

Files changed:
- `lib/infrastructure/ml/ml_worker.service.dart`
- `lib/infrastructure/repositories/asset_face_ml.repository.dart`
- `takeout-importer/db_builder.py`
- `takeout-importer/embed_existing_faces.py`
- `takeout-importer/face_cluster.py`

## Section 5: Read path — rehydration on pull

After `DbSyncService` merges `asset_face_entity`/`person_entity` from the remote DB (unchanged merge logic, now moving `has_embedding` instead of `face_embedding`), any row where `has_embedding = 1` but there's no matching local `face_vectors` entry means: another device produced this vector, and this device doesn't have it yet.

Those rows are grouped by `asset_id`; one `.faces/{assetId}.json.gz` is fetched per distinct image (not per face), decompressed, parsed, and used to backfill `face_vectors` + implicitly satisfy the flag. This is idempotent — a device never re-fetches a vector it already has locally — so it stays cheap on the common case (a new photo, a new face) and only pays proportional cost when catching up on vectors from other devices (e.g. a fresh phone bootstrapping from the PC-imported library).

PC-side rehydration is out of scope: the takeout-importer is a one-shot batch tool, not a continuous puller, so it never needs to pull vectors back from S3.

Files changed:
- `lib/services/db_sync.service.dart` — after merge, compute missing `(asset_id)` set, fetch+parse sidecar files, insert into `face_vectors`

## Section 6: Migration of existing data

Both mobile and PC already have `asset_face_entity.face_embedding` data from the current face-clustering feature (recent commits `dd12ddaf`, `eca29603`). The schema-ensure step becomes a one-time migration, run idempotently on next launch (mobile) / next script run (PC):

1. For every row where `face_embedding IS NOT NULL`: insert `(id, face_embedding)` into `face_vectors`, set `has_embedding = 1`.
2. Set `face_embedding = NULL` on those rows (or drop the column, if the bundled SQLite version supports `ALTER TABLE ... DROP COLUMN`).
3. `VACUUM` to actually reclaim the freed page space — without it, dropping/nulling the column doesn't shrink the file.

Files changed:
- `lib/infrastructure/ml/face_ml_schema.dart` — migration step in `ensureColumns`
- `takeout-importer/embed_existing_faces.py` — equivalent migration step (already has a pattern for idempotent `ALTER TABLE` — see its existing `face_embedding` column check)

## Out of Scope

- ANN/vector-index SQLite extensions (e.g. `sqlite-vec`) — would need prebuilt native binaries per platform with no existing Dart plugin; not justified at personal-library scale.
- Per-person centroid embeddings — not needed since per-face linear scan stays fast enough.
- Cleanup of `face_vectors` rows / S3 sidecar entries when a face or asset is deleted.
- Two-way sync where the PC importer pulls phone-detected faces back from S3.
