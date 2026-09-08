# Takeout importer on the unified asset model

**Status:** design, approved in chat 2026-09-08 (faces folded into the pipeline; the four
old-schema side scripts deleted)
**Date:** 2026-09-08
**Depends on:** `2026-09-03-unified-asset-model-design.md` (the target schema),
`2026-09-08-album-membership-join-table-design.md`, `2026-09-08-onthisday-month-day-column-design.md`

## Problem

`takeout-importer/` still emits the old 22-table Immich-derived schema (`remote_asset_entity`,
`remote_exif_entity`, `asset_fts`, `asset_scan_entity`, ...). The rewritten app on
`feat/unified-asset-model` reads only the seven `gallery_*` tables, and its pull is a positional
`INSERT OR IGNORE INTO <table> SELECT * FROM remote.<table>`. A database the importer produces
today is unreadable by the new app, and the unified-model spec names the importer regenerating
`.meta/s3immich.db.gz` at the new schema as a **precondition** for installing the new app.

The bucket's *existing* database is handled separately by the one-off job in
`C:\Users\bru\spare-source\s3-schema-migration\` (master plan Task 13). This spec is about the
importer's own output for every future seed from a Google Takeout export.

## Goals

- The importer writes the seven unioned tables, column-for-column and in the same column order as
  `lib/infrastructure/db/gallery_schema.dart`, so the phone's positional union cannot shift a value.
- Derived columns (`name_normalized`, `label_text`, `camera_text`, `month_day`) are computed by
  byte-for-byte ports of the app's own helpers, so an FTS5 `MATCH` built by the app finds text the
  importer indexed.
- Scan bookkeeping lands as non-zero `*_scanned_at_ms` timestamps, so the phone does not re-run
  paid labelling over a freshly seeded library.
- Face embedding, clustering and `.faces/` sidecars become part of the single pipeline run, with
  person ids that are stable from the moment a crop is uploaded, so no `.thumbs/faces/*.jpg` is
  ever orphaned.
- `takeout-importer/` stays one A-to-Z pipeline: no side scripts against the old schema remain.

## Non-goals

- Changing the S3 object layout. Originals, `.thumbs/{key}`, `.thumbs/faces/{person_id}.jpg`,
  `.faces/{key}.json.gz` and `.meta/s3immich.db.gz` keep their keys.
- Merging into an existing bucket database. The single-writer model stands: the PC seeds once and
  the importer's output *replaces* whatever database is in the bucket, exactly as today.
- Reverse geocoding (`place_city/state/country` stay `''`), full EXIF (`lens`, `iso`, `f_number`,
  `exposure_time`, `focal_length` stay at their defaults), live-photo pairing
  (`live_photo_key` stays `''`).
- Honouring Google's `archived` flag. The old importer wrote every asset as timeline-visible and
  this one does too (`visibility = 0`). Mapping `archived` to `AssetVisibility.archive` is a
  behaviour change for a later decision.
- Teaching the phone to read `.faces/*.json.gz` back or to rebuild `vectors.cluster_centroids`
  after a restore. Nothing in `lib/` does either today, so importer-seeded people will not attract
  new faces on the phone until that lands. It is an app-side gap, recorded here so it is not
  mistaken for an importer bug.

## Design

### 1. Schema: copy, do not re-derive

`db_builder.py` replaces its 22 `CREATE TABLE` constants with one `SCHEMA_DDL` string holding the
seven tables and their indexes, copied verbatim from `s3-schema-migration/migrate.py`'s
`NEW_SCHEMA_DDL`, which was itself cross-checked against `gallery_schema.drift.dart`. Same column
order, `month_day` declared last, same index names.

Deliberately **not** created:

- `gallery_fts` and its three triggers. The app creates them on open via `ensureFts`, and the
  union inserts into the phone's own table, whose triggers fire. Shipping an FTS table would only
  add bytes to every download.
- `import_failure`. Local-only diagnostic on the phone; never unioned.
- Any `user_entity`/`auth_user_entity`/`store_entity`/`settings` table. The new app owns its own
  plumbing tables and does not read them from the remote file. `TakeoutConfig`'s `OWNER_*` fields
  become unused and are removed along with `insert_owner`.

`PRAGMA user_version = 1`, matching `schemaVersion` in `db.repository.dart`. Nothing reads it; the
file is self-describing.

No `STRICT`, no `WITHOUT ROWID`: the Dart schema uses neither, and `gallery_fts` is a
`content=` table keyed on `gallery_asset`'s rowid.

A unit test parses `lib/infrastructure/db/gallery_schema.dart` (each `class ...Entity`'s
`*Column get camelName` getters, in order, camelCase to snake_case) and asserts `PRAGMA table_info`
on the importer's fresh database lists identical names in identical order for all seven tables.
This is the guard against the positional-union trap. The test skips when the Dart file is not
present, so the importer's tests still run from a checkout that has only `takeout-importer/`.

### 2. Identity: checksum is the key, the S3 key rides alongside

`checksum` (`sha1_base64`, unchanged) is the primary key everywhere the old code used `asset_id`.
The S3 object key is still needed for uploads and becomes `remote_key`. The pipeline's working list
therefore carries three values per asset: `(remote_key, checksum, photo)`.

- `--resume` rebuilds the list from the progress file, whose entries already store both
  `asset_id` (now read as `remote_key`) and `checksum`.
- Duplicate detection is `DbBuilder.has_checksum(checksum)`; a duplicate file is mapped onto the
  existing row via `DbBuilder.remote_key_for(checksum)` so its album memberships still land.

`DbBuilder`'s public surface mirrors the app's `AssetWriter`, one method per write shape:

| Method | Writes |
|---|---|
| `insert_asset(remote_key, checksum, photo, now_ms)` | one `gallery_asset` row (section 3) |
| `set_ocr(checksum, text)` | `ocr_text` |
| `set_labels(checksum, [(label, confidence)])` | replaces `gallery_label` rows, recomputes `label_text`, resolves label embeddings |
| `mark_scanned(checksum, kind, now_ms)` | `{kind}_scanned_at_ms = now_ms` |
| `insert_person(person_id)` | `person` row, `name=''`, `cover_face_id=''`, `is_confirmed=0` |
| `insert_face(face_id, checksum, person_id, bbox)` | `gallery_face` row, `has_embedding=0` |
| `set_face_sidecar_key(checksum, key)` | `face_sidecar_key` |
| `insert_album(album_id, name)` | `album` row |
| `link_asset_album(checksum, album_id)` | `gallery_album_asset` row (`INSERT OR IGNORE`) |

`insert_ocr_text` (module-level, FTS-bound) is removed; its caller uses `set_ocr`.

### 3. `gallery_asset` column mapping

| Column | Source | Note |
|---|---|---|
| `checksum` | `sha1_base64(file)` | primary key |
| `type` | `2` if video else `1` | `AssetType.image=1`, `.video=2` |
| `name` / `name_normalized` | `photo.filename` / `fold_for_search(name)` | |
| `local_id` | `''` | the phone rediscovers by checksum |
| `remote_key` | `s3_key_for(filename, taken_at, prefix)` | unchanged key scheme |
| `thumb_key` | `.thumbs/{remote_key}` | by convention, unconditionally, same as Task 13 |
| `live_photo_key` | `''` | |
| `face_sidecar_key` | `''` at insert; set in section 5 when a sidecar is written | |
| `width`, `height`, `orientation` | one Pillow header read (`Image.open(...).size`, EXIF `0x0112`) for images | `0` for videos or undecodable files |
| `duration_ms` | `probe_duration_ms` for videos | `0` when unknown |
| `sort_time_utc_ms` | sidecar `photo_taken_at`, else file mtime | same fallback as the old `created_at` |
| `added_at_utc_ms` | `now_ms` | import time |
| `file_modified_utc_ms` | `os.path.getmtime` | |
| `latitude`, `longitude`, `has_location` | sidecar geo | `0.0/0.0/0` when absent |
| `place_*` | `''` | non-goal |
| `camera_make`, `camera_model` | Pillow EXIF `0x010F`/`0x0110`, stripped | `''` when absent |
| `camera_text` | `fold_for_search("make model")` | |
| `lens`, `iso`, `f_number`, `exposure_time`, `focal_length` | defaults | non-goal |
| `file_size_bytes` | `os.path.getsize` | |
| `mime_type` | `content_type_for(extension)` | already in `s3_uploader.py` |
| `is_favorite` | sidecar `favorited` | previously hard-coded `0`; the sidecar always had it |
| `visibility` | `0` | non-goal to change |
| `backup_state`, `backed_up_at_utc_ms` | `1`, `now_ms` | the object is being uploaded by this run |
| `backup_attempts`, `backup_error` | `0`, `''` | |
| `*_scanned_at_ms` | `0` at insert; `mark_scanned` stamps `now_ms` after each attempted scan | **must be non-zero after a scan**, see traps |
| `label_model`, `label_failures` | `''`, `0` | the app's `markScanned` never writes them either |
| `ocr_text` | raw OCR output, unfolded | mirrors `AssetWriter.setOcr` |
| `label_text` | `compute_label_text(labels)` | mirrors `AssetWriter._computeLabelText` |
| `month_day` | `month_day_of(sort_time_utc_ms)` | mirrors `AssetWriter._monthDayOf`; local calendar day |

The Pillow read is header-only (`Image.open` is lazy); it does not decode pixels. It is wrapped so
a HEIC without libheif, or a corrupt file, yields zeros and empty strings rather than aborting the
asset.

### 4. Text folding and derived text: one module, ported once

New `search_text.py` holds `fold_for_search`, `compute_label_text` and `month_day_of`, copied from
`s3-schema-migration/migrate.py` (including the diacritic table, which is the app's
`text_folding.dart` table transliterated). The module docstring names the Dart originals. Tests pin
parity cases: `"Été"` folds to `"ete"`, `"IMG_2020(1).JPG"` to `"img 2020 1 jpg"`, Cyrillic is
preserved, `ß` becomes `ss`.

`compute_label_text` requires one row per `(checksum, label)`; `set_labels` dedupes its input by
keeping the highest confidence per label before writing, since `gallery_label`'s primary key is
`(checksum, label)` and a labeller can return the same tag twice.

### 5. Faces: embed inline, cluster with stable ids, write sidecars

Phase 3 (ML) per image, when faces are enabled:

1. Detect. For each box: `face_id = uuid4()`, `person_id = uuid4()`, crop as today.
2. If the crop succeeded and the MobileFaceNet model is loaded, embed it
   (`MobileFaceNetEmbedder.embed(crop_bytes)`, already L2-normalised) and
   `face_sidecar.store_embedding(conn, face_id, vec.tobytes())`, which writes
   `vectors.face_vectors` and flips `gallery_face.has_embedding = 1`.
3. `insert_person(person_id)`, `insert_face(face_id, checksum, person_id, bbox)`; queue the crop
   as `.thumbs/faces/{person_id}.jpg`.
4. `mark_scanned(checksum, 'face', now_ms)` regardless of how many faces were found.

`mobilefacenet.tflite` is looked up at `takeout-importer/mobilefacenet.tflite` (the existing
default). If absent, the run prints one warning and continues with `has_embedding = 0`, one person
per face, no sidecars, the same result as the old pipeline before its side script ran. Embedding is
never a reason to abort an import.

After the ML loop, `face_cluster.cluster_faces(conn, threshold)` runs once over every embedded face
(DBSCAN, cosine, `min_samples=1`, as today) with **one change to how it names clusters**: the
cluster's `person_id` is the *existing* `person_id` of the cluster's central face (the member with
the smallest mean cosine distance to the others), not a fresh UUID. That face's crop is already
queued at `.thumbs/faces/{person_id}.jpg`, so the surviving person's cover exists without renaming
anything. Other members' faces are re-pointed at it; `person` rows no longer referenced by any face
are deleted. The function returns the set of surviving person ids, and the pipeline drops queued
crops for any person not in it before uploading. Result: exactly one crop per person, and no
orphans, which is the failure the unified-model spec's "Person ids are stable" section set out to
end.

Then, for every checksum with at least one embedded face, `face_sidecar.build_sidecar_json` produces
`[{"faceId", "embedding": [floats]}]` gzipped (the shape `ml_worker.service.dart` writes) and the
pipeline queues it at `.faces/{remote_key}.json.gz` and calls `set_face_sidecar_key`. Sidecars are
uploaded in the same phase as face crops, so `--skip-ingestion` skips both consistently.

`person.cover_face_id` stays `''`. Both app read paths fall back to `faces/{person_id}.jpg` when it
is empty, which is precisely the crop this pipeline uploads; setting it would have to pick one of
two app-side interpretations (a `face_id` to join, or a thumbnail path) that currently disagree.

Vectors live in `face_vectors.db` beside `--db-path` (existing `default_vectors_path`), ATTACHed as
`vectors`, never uploaded. `--clean` removes it with the other scratch files, and `.gitignore` gains
it. `cluster_faces` takes the open connection rather than a path, since the pipeline already holds
one with `vectors` attached.

`face_sidecar.py`'s queries move from `asset_face_entity(id, asset_id)` to
`gallery_face(face_id, checksum)`; behaviour is otherwise unchanged.

### 6. Labels, OCR, scan presence

- Labels: the ML loop collects the labeller's `(label, confidence)` pairs for an image and calls
  `set_labels` once, then `mark_scanned(checksum, 'label', now_ms)`. `set_labels` also runs
  `label_embedder.resolve` for the new labels (best-effort, isolated, as today), now writing
  `label_embedding(label, embedding, model, resolved_at_utc_ms)`.
- OCR: `set_ocr(checksum, text)` when non-empty, then `mark_scanned(checksum, 'ocr', now_ms)`.
- Scan presence is now the timestamp itself. `asset_scan_entity` is gone; a scan that found nothing
  leaves content columns at their defaults and the timestamp non-zero.

### 7. Albums

`album_id_for(folder_name)` (stable SHA-1-derived UUID, unchanged) becomes `album(album_id, name)`.
Each `(asset, album)` pair becomes one `gallery_album_asset(album_id, checksum)` row,
`INSERT OR IGNORE`, so a duplicate file in two album folders lands once. No owner/user rows, no
thumbnail asset.

### 8. Output

Phase 7 gzips the database to `.meta/s3immich.db.gz` as today. `.meta/db-status.json`
(`lastModified`, `assetCount`) is still written: the new app does not read it, but it is cheap,
harmless, and other tooling may. Its docstring says so.

### 9. Deletions

Removed outright, all four bound to the old schema and all outside the "one pipeline" rule:
`embed_existing_faces.py` (its job is section 5), `embed_existing_labels.py` (label embedding runs
inline in `set_labels`), `ram_relabel.py` (the pipeline already supports `LABEL_BACKEND=ram`),
`check_s3.py` (a hard-coded debug snippet). `.gitignore`'s `.backfill_labels.db*` entries go with
them. `.env.example` drops the `OWNER_*` block.

### 10. Traps carried over from Task 13

- **Zero scan timestamps re-run paid labelling.** `mark_scanned` writes `now_ms`, never `0`, and a
  test asserts the value is non-zero after a scan with no findings.
- **Regenerated person ids orphan every crop.** Clustering reuses the central face's id; a test
  asserts every surviving id existed before clustering and that every remaining face points at a
  surviving person.
- **Column order is the wire format.** The Dart-parsing test in section 1.

## Testing

`python -m unittest discover -s takeout-importer/tests` (stdlib `unittest`, as the existing tests).

- `test_db_builder.py` (rewritten): seven tables present, none of the old ones, `user_version == 1`;
  column names and order per table equal the Dart schema; `insert_asset` derived columns
  (`name_normalized`, `thumb_key`, `month_day`, `backup_state`, `is_favorite`, `type`, `mime_type`);
  `set_labels` dedupe, `label_text` ordering, replacement semantics; `set_ocr` stores raw text;
  `mark_scanned` per-kind, non-zero, independent; `link_asset_album` row-for-row and idempotent;
  duplicate checksum handling.
- `test_search_text.py` (new): folding parity cases, `compute_label_text`, `month_day_of`.
- `test_face_sidecar.py` (updated): same cases against `gallery_face`.
- `test_face_cluster.py` (new, skipped when `scikit-learn` is not importable): two synthetic
  clusters produce ids reused from central faces, orphan persons deleted, faces reassigned, return
  value matches the surviving set.

No test touches S3 or a real Takeout tree.
