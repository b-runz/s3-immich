# Unified Asset Model — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace every database interaction on the phone with a single-table model — one row per
photo, FTS5 for all text, add-only sync against S3 — with no change to how the app behaves.

**Architecture:** A new `gallery_asset` table carries everything the app reads, with children only
where a photo genuinely has many (labels, faces). FTS5 indexes it via `content=` and stays in sync
by trigger. The repository maps one row to the existing sealed `BaseAsset` variants, so the UI
behaves exactly as before. Sync is pull → add-only union → bundled upload, with S3 authoritative.

**Tech Stack:** Dart / Flutter, Drift (SQLite), FTS5, `flutter_test`, `mocktail`.

**Spec:** `docs/superpowers/specs/2026-09-03-unified-asset-model-design.md`

## Global Constraints

The spec is the authority. Do not re-derive its decisions — several were settled after review and
the losing options look reasonable in isolation.

- **Work in the worktree** at `.claude/worktrees/unified-asset-model` (branch
  `feat/unified-asset-model`, based on local `HEAD` 442babfa — *not* `origin/main`, which is 24
  commits behind). Never edit the main checkout. This must not land on `main` until Task 14 has
  passed on the device.
- **The bucket migration (Task 13) is one-way for the live key.** Once `.meta/s3immich.db.gz` holds
  the new schema, the current `main` build can no longer read it. That is why Task 13 backs the
  old database up locally *and* in the bucket before writing, and why Task 14 exists.

- **`checksum` is the database key and NEVER a domain id.** `RemoteAsset.id` is `remote_key`,
  `LocalAsset.id` is `local_id`. Putting a checksum in `RemoteAsset.id` breaks every image load,
  because the image pipeline presigns that value as the S3 key. This is the single most likely
  mistake in this plan.
- **Do not change how the app behaves for the user.** Screens, flows, what a tap does, what the
  timeline shows — all out of scope. A rewrite that "improves" any of it has failed.
  **Editing `lib/presentation/**` IS allowed** for mechanical consequences of the data-layer
  change: imports, repository call sites, types. The test is *would a user notice?* — a renamed
  method behind a widget, no; a changed screen, yes.
- **Keep the sealed `BaseAsset`/`RemoteAsset`/`LocalAsset` hierarchy.** It holds presentation
  churn to imports and call sites instead of 46 pattern-match rewrites.
- **`docs/superpowers/specs/2026-09-04-repository-api-surface.md` is the contract for the
  rewrite.** It captures every repository class and public signature as they were before deletion.
  Restore those names and signatures; bodies are free to change completely. Original source for
  any of them: `git show 442babfa:lib/infrastructure/repositories/<file>`.
- **Never run two `flutter test` processes at once on Windows.** They contend for
  `build\native_assets\windows\sqlite3.dll` and crash the tool with `PathAccessException:
  Deletion failed … Access is denied`. Run test commands strictly one at a time.
- Full suite: `mise test`. Single file: `flutter test <path>`.
- Run `mise codegen` after any change to a Drift table definition, before running tests.
- No nullable columns on `gallery_asset` — empty string and zero are the absence sentinels. This
  is what keeps generated SQL free of `IS NULL` branches.
- Text is folded by exactly one function, used by both the indexer and the query builder. A MATCH
  against unfolded input returns nothing, silently.

---

## Phase 0 — Clear the ground

### Task 0: Delete the old asset schema and everything bound to it

Done first, not last, so nothing collides and `schemaVersion` can go straight to 1 with no
migration chain to keep coherent. The worktree is the safety net: `git checkout .` restores
everything, and every deleted file stays readable at `git show 442babfa:<path>`.

**Delete — the asset model** (`lib/infrastructure/entities/`, both `.dart` and `.drift.dart` for
each): `asset_edit`, `asset_face`, `exif`, `local_album`, `local_album_asset`, `local_asset`,
`memory`, `memory_asset`, `person`, `remote_album`, `remote_album_asset`, `remote_album_user`,
`remote_asset`, `remote_asset_cloud_id`, `stack`, `trashed_local_asset`. Also `merged_asset.drift`
and `merged_asset.drift.dart`.

**Keep — orthogonal plumbing, none of which references an asset table:** `auth_user`, `user`,
`user_metadata`, `partner`, `settings`, `store`, `log`. The app still needs credentials, settings,
the fake local user and logging.

**Delete — repositories bound to the deleted entities:** `backup`, `local_album`, `local_asset`,
`map`, `memory`, `people`, `remote_album`, `remote_asset`, `stack`, `sync_stream`, `timeline`,
`trashed_local_asset`. Plus `lib/services/db_sync.service.dart`, the four local-server handlers,
and `lib/infrastructure/ml/*_schema.dart`.

**Delete — the migration chain:** `db.repository.steps.dart`, the whole `migrationSteps(...)`
block in `db.repository.dart`, and `test/drift/`. Set `schemaVersion = 1`.

**Delete — every test whose subject is gone.** Do not weaken a test to keep it alive; if its
subject no longer exists, the test goes with it.

Then make the tree compile again: strip the deleted tables from the `@DriftDatabase` annotation,
and fix imports and call sites wherever they now dangle — including in `lib/presentation/**`,
which is allowed for imports, call sites and types.

Code that cannot compile because the thing it called is gone and has no replacement yet should be
**commented out with a `// TODO(unified-model): restored in Task N` marker**, not deleted and not
stubbed with fake behaviour. Later tasks restore it against the new schema.

- [ ] Delete the files above.
- [ ] Set `schemaVersion = 1` and remove the migration chain.
- [ ] Run `mise codegen`, then `dart analyze`. Iterate until it is clean.
- [ ] Run `mise test`. Record the surviving test count — it will fall a long way, and that is
      expected, not a regression.
- [ ] Commit: `refactor!: delete the Immich asset schema and its dependents`

---

## Phase 1 — Schema

### Task 1: `gallery_asset` and child tables

**Files:** Create `lib/infrastructure/db/gallery_schema.dart` (Drift table definitions);
modify `lib/infrastructure/repositories/db.repository.dart`; test
`test/infrastructure/db/gallery_schema_test.dart`

**Consumes:** nothing. **Produces:** Drift-generated `GalleryAssetEntity`, `GalleryLabelEntity`,
`GalleryFaceEntity`, `PersonEntity`, `AlbumEntity`, `LabelEmbeddingEntity`, `ImportFailureEntity`.

Columns are listed in the spec's *Schema* section — copy them exactly, including the indexes under
*Indexes*. Every column `NOT NULL` with an empty/zero default.

- [ ] Write failing tests: an inserted row round-trips every column group; omitting an optional
      column yields the sentinel default rather than null; a child row is deleted by cascade when
      its asset is deleted; inserting a second row with the same checksum conflicts.
- [ ] Run, confirm failure. Then define the tables and add them to the `@DriftDatabase`
      annotation. Task 0 has already removed the old asset tables, so there is nothing to collide
      with: name the person and album tables `PersonEntity` and `AlbumEntity` plainly.
      `schemaVersion` stays 1 and there are no migration steps.
- [ ] Run `mise codegen`, then the test. Confirm it passes.
- [ ] Commit: `feat: add the gallery_asset schema`

### Task 2: Text folding

**Files:** Create `lib/infrastructure/db/text_folding.dart`; test `test/infrastructure/db/text_folding_test.dart`

**Produces:** `String foldForSearch(String input)` — NFD normalise, strip combining marks,
lowercase, replace non-letter/digit with space, collapse whitespace, trim.

One function, used by both the indexer and the query builder. If the two ever diverge, MATCH
returns nothing with no error — which is why this is its own task rather than a helper buried in
the writer.

- [ ] Write failing tests: accented input folds to unaccented (`"Café"` → `"cafe"`); punctuation
      becomes separators (`"IMG_4821.HEIC"` → `"img 4821 heic"`); repeated whitespace collapses;
      empty input returns empty; already-folded input is unchanged (idempotent).
- [ ] Run the test, confirm it fails.
- [ ] Implement.
- [ ] Run the test, confirm it passes.
- [ ] Commit: `feat: add the single search-text folding function`

### Task 3: FTS5 table and sync triggers

**Files:** Create `lib/infrastructure/db/gallery_fts.dart`; test
`test/infrastructure/db/gallery_fts_test.dart`

**Produces:** `Future<void> ensureFts(DatabaseConnectionUser db)` — idempotent; creates the
virtual table and the three triggers. Drift cannot model FTS5, so this is raw SQL executed at
open. The exact `CREATE VIRTUAL TABLE` and the three trigger bodies are in the spec's
*`gallery_fts`* and *FTS5 stays in sync by trigger* sections — copy them verbatim.

- [ ] Write failing tests, all going through plain `INSERT`/`UPDATE`/`DELETE` on `gallery_asset`
      and never touching `gallery_fts` directly: an inserted asset is findable by a bare
      `MATCH`; a column-scoped match (`ocr_text : …`) finds it while a scope that should not
      (`name_normalized : …`) does not; updating `label_text` makes the old term stop matching and
      the new term start; deleting the asset removes it from search; `ensureFts` twice is a no-op
      that preserves rows.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: add the FTS5 index and its sync triggers`

### Task 4: Vector store

**Files:** Create `lib/infrastructure/db/vector_store.dart`; test
`test/infrastructure/db/vector_store_test.dart`

**Produces:**
- `Future<void> attachVectors(DatabaseConnectionUser db, {String? path})` — idempotent ATTACH as
  `vectors` plus `CREATE TABLE IF NOT EXISTS` for `face_vectors` and `cluster_centroids`.
- `Future<Float32List> faceEmbedding(String faceId)` / `putFaceEmbedding(String, Float32List)`
- `Future<Float32List> clusterCentroid(String personId)` / `putClusterCentroid(String, Float32List)`
- `Future<List<String>> missingFaceIds(int limit)` — faces with `has_embedding = 1` and no vector.

Embeddings are stored L2-normalised so cosine equals dot product at query time.

- [ ] Write failing tests: a stored vector round-trips; an absent one returns empty rather than
      throwing; `missingFaceIds` returns exactly the faces flagged `has_embedding` with no vector
      row; attaching twice is a no-op; a cross-database join from `gallery_face` to
      `vectors.face_vectors` returns rows.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: add the attached face-vector store`

---

## Phase 2 — Write path

### Task 5: `AssetWriter` — the only thing that writes assets

**Files:** Create `lib/infrastructure/db/asset_writer.dart`; test
`test/infrastructure/db/asset_writer_test.dart`

**Consumes:** the schema (T1), `foldForSearch` (T2), triggers (T3).

**Produces:**
- `Future<void> upsertAsset(GalleryAssetDraft draft)` — full write.
- `Future<void> upsertLocal(String checksum, String localId, …)` — local discovery. Must be
  `ON CONFLICT(checksum) DO UPDATE SET local_id = excluded.local_id` and must change **no other
  column**: after a restore, adopted rows carry the previous device's `local_id`, and everything
  else on a checksum-matched row already agrees.
- `Future<void> setLabels(String checksum, List<LabelDraft>)` — replaces the asset's labels and
  recomputes `label_text`.
- `Future<void> setOcr(String checksum, String text)`
- `Future<Set<String>> deleteAsset(String checksum)` — deletes the row (children and the FTS entry
  go by cascade/trigger) and **returns the S3 keys the caller must delete**: `remote_key`,
  `thumb_key`, `live_photo_key`, `face_sidecar_key`, skipping empties.
- `Future<void> recordImportFailure(String localId, String reason)`

No other code writes `gallery_asset`. Derived columns (`name_normalized`, `label_text`,
`camera_text`, `album_tokens`) are computed here and nowhere else.

- [ ] Write failing tests: an upsert populates every derived column; `upsertLocal` on an existing
      checksum changes `local_id` and leaves `remote_key`, `backup_state` and `label_text`
      untouched; `upsertLocal` on an unknown checksum inserts; `setLabels` replaces rather than
      appends and rewrites `label_text`; a scan that finds nothing still records its timestamp
      while leaving `label_text` empty; `deleteAsset` returns exactly the non-empty keys and
      removes children; `deleteAsset` on an unknown checksum returns empty and throws nothing.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: add AssetWriter as the single asset write path`

---

## Phase 3 — Read path

### Task 6: Query layer

**Files:** Create `lib/infrastructure/db/asset_queries.dart`; test
`test/infrastructure/db/asset_queries_test.dart`

**Produces** — each returning raw rows, one fixed SQL shape per the spec's *complete SQL surface*:
- `timeline({int limit, int offset})`
- `search({required String match, int limit})` — caller passes an already-folded FTS expression
- `byPerson(String personId, {int limit})` — the `gallery_face` join, not a token match
- `searchWithPerson({required String match, required String personId, int limit})`
- `backupQueue({int limit})`, `scanQueue({int limit})`
- `byRemoteKey(String)`, `byLocalId(String)`, `byChecksum(String)`

**Produces:** `String buildMatchExpression({String? freeText, String? albumId, String? name})` —
folds each term and joins them; unset criteria contribute nothing. No `CASE`, no conditional SQL
fragments.

- [ ] Write failing tests: timeline orders newest first and honours limit/offset; timeline
      excludes non-timeline `visibility`; a bare free-text match finds a photo by OCR text and by
      label text; `albumId` restricts to members and excludes non-members; `byPerson` returns only
      that person's photos; `searchWithPerson` returns the intersection; `backupQueue` returns
      only `backup_state = 0`; `scanQueue` excludes assets at the failure limit; `byRemoteKey`
      and `byLocalId` each find the row.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: add the gallery query layer`

### Task 7: Row → domain mapper

**Files:** Create `lib/infrastructure/db/asset_mapper.dart`; test
`test/infrastructure/db/asset_mapper_test.dart`

**Produces:** `BaseAsset toDomain(GalleryAssetData row)` and
`RemoteAssetExif toDomainWithExif(GalleryAssetData row)`.

Rules — from the spec's *The domain layer is unchanged*:
- `remote_key != ''` → `RemoteAsset(id: remote_key, localAssetId: local_id.isEmpty ? null : local_id)`
- otherwise → `LocalAsset(id: local_id, remoteAssetId: null)`
- `deletedAt` is always `null`; `ownerId` is the `kLocalUserId` constant
- `RemoteAssetExif` is built from the row's own EXIF columns — no second query

- [ ] Write failing tests, the first two being the ones that matter most: a row with a
      `remote_key` maps to a `RemoteAsset` **whose `id` is the S3 key, not the checksum**; a
      local-only row maps to a `LocalAsset` **whose `id` is the photo_manager id**; a row with
      both keys maps to a `RemoteAsset` carrying `localAssetId`; `deletedAt` is null and `ownerId`
      is `kLocalUserId`; sentinel empties map to the nulls the domain expects (`thumbHash: ''` →
      `null`); `toDomainWithExif` fills `ExifInfo` from the row.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: map gallery rows to the existing BaseAsset variants`

---

## Phase 4 — Sync

### Task 8: Pull and add-only union

**Files:** Create `lib/services/gallery_sync.service.dart`; test
`test/services/gallery_sync_pull_test.dart`

**Produces:** `Future<PullOutcome> pull()` where
`enum PullOutcome { unioned, noRemote, failed }`.

Behaviour — the spec's *Sync* section:
- Download `.meta/s3immich.db.gz`, decompress, `ATTACH … AS remote`.
- One `INSERT OR IGNORE INTO <t> SELECT * FROM remote.<t>` per table. Local rows always win.
- Rebuild FTS for adopted rows, DETACH, return `unioned`.
- A missing remote database returns `noRemote`. Any error returns `failed` — never throws past the
  caller, and never leaves the remote database attached.

- [ ] Write failing tests: rows only the remote has are adopted; rows the local DB already has are
      **not** overwritten (assert a differing column keeps its local value); rows only the local
      DB has survive; adopted rows are findable by search afterwards; a missing remote yields
      `noRemote` and changes nothing; a download failure yields `failed` and changes nothing;
      `remote` is detached even after a failure.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: add add-only union pull`

### Task 9: Bundled upload, gated on a successful pull

**Files:** Modify `lib/services/gallery_sync.service.dart`; test
`test/services/gallery_sync_push_test.dart`

**Produces:**
- `void markDirty()` — records that a mutation happened.
- `Future<void> flush()` — uploads if dirty, after pulling.
- `Future<void> push()` — the immediate form used by `flush`.

**The one guard.** `push()` must refuse unless a `pull()` returned `unioned` or `noRemote` in this
cycle. Without it: fresh install → pull fails → empty DB → one photo → push replaces the whole
library. That is the 2026-08-31 incident, and the union prevents it only if the union actually
ran. This is a boolean, not a row count — do not add count comparisons.

Uploads are **bundled**: one after a backup batch drains, one after a quiet period following any
other mutation. Never one per row — the database is ~19 MB gzipped.

- [ ] Write failing tests: `push` after a failed pull uploads nothing; `push` after `unioned`
      uploads; `push` after `noRemote` uploads (bootstrapping an empty bucket); many `markDirty`
      calls inside the debounce window produce exactly one upload; `flush` with nothing dirty
      uploads nothing; an upload failure leaves the dirty flag set so the next flush retries.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: add bundled upload gated on a successful pull`

### Task 10: Removal on proven S3 absence

**Files:** Modify `lib/services/gallery_sync.service.dart` and the S3 fetch path; test
`test/services/gallery_sync_absence_test.dart`

**Produces:** `Future<bool> handleFetchFailure(String remoteKey, int statusCode)` — removes the
asset and returns true for 404 and 403 only.

This is what picks up deletions made in `s3-web-view`, replacing the whole reconciliation design.
**Only a proven absence counts**: a timeout, a connection error, or any 5xx must never remove a
row. Removal goes through `AssetWriter.deleteAsset` so children and the FTS entry go with it.

- [ ] Write failing tests: 404 removes the row and returns true; 403 removes and returns true; 500
      removes nothing and returns false; a timeout/connection error removes nothing; removal via
      this path also drops the asset's labels, faces and search entry; an unknown key is a no-op.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: remove assets only on proven S3 absence`

---

## Phase 5 — Stable person ids, and cutover

### Task 11: Incremental clustering

**Files:** Create `lib/infrastructure/ml/person_clustering.dart`; test
`test/infrastructure/ml/person_clustering_test.dart`

**Produces:** `Future<String> assignFace(String faceId, Float32List embedding)` — returns the
`person_id` the face was assigned to.

Behaviour — the spec's *Person ids are stable* section:
- Compare against existing centroids; assign to the best if `dot >= COHESION_THRESHOLD`, else mint
  a new `person_id` and insert a person row.
- Update the winning centroid incrementally.
- A person row is **never** deleted and re-created by a scan.
- `person.is_confirmed` means later runs may add faces but may never move existing ones.

- [ ] Write failing tests: a face similar to an existing centroid is assigned that person's
      existing id; a dissimilar face mints a new id; the same face assigned twice is idempotent;
      a second run over the same faces produces the **same** ids as the first (this is the whole
      point); a confirmed person's existing faces are never reassigned; assignment updates the
      centroid.
- [ ] Run, confirm failure. Implement. Run, confirm pass.
- [ ] Commit: `feat: assign faces to stable person ids incrementally`

### Task 12: Cutover and deletion

**Files:** Modify `lib/main.dart`, `lib/providers/infrastructure/db.provider.dart`, the local API
handlers; delete the old repositories, handlers, services and their tests.

`driftProvider` is the single DI seam — everything resolves `Drift` through it, so wiring the new
schema is a change at one point.

- [ ] Point startup at the new schema: open the DB, `ensureFts`, `attachVectors`, then `pull()`.
- [ ] Rewrite the local API handlers (`asset_handler`, `search_handler`, `map_handler`,
      `trash_handler`) against `AssetQueries` and `AssetWriter`. `/trash` returns an empty list;
      `/trash/restore` and `/trash/empty` are no-ops.
- [ ] Delete the superseded code and its tests: `lib/infrastructure/repositories/` (asset, album,
      timeline, people, map, search, backup, sync-stream), `lib/services/db_sync.service.dart`,
      `lib/infrastructure/ml/*_schema.dart`, and every test file whose subject is gone.
- [ ] Remove every `// TODO(unified-model)` marker left by Task 0, restoring the commented-out
      call sites against the new repositories. Search for the marker and confirm none remain.
- [ ] Run `mise codegen`, then `mise test`. **Expect the total test count to fall substantially** —
      old tests are deleted with their subjects. Report the before/after counts rather than
      treating the drop as a regression.
- [ ] Run `mise analyze`; expect no new warnings.
- [ ] Review `git diff -- lib/presentation` line by line. Every hunk must be an import, a call
      site, or a type — no changed widget structure, no changed navigation, no changed copy. If a
      hunk changes what the user sees, revert it and solve it in the repository instead.
- [ ] Commit: `refactor: cut over to the unified asset model and delete the old layer`

---

---

## Phase 6 — Migrate the bucket, then prove it on the device

### Task 13: One-off Python schema migration

**Files:** Create `C:\Users\bru\spare-source\s3-schema-migration\migrate.py` and a short
`README.md` beside it.

**Deliberately outside both repos.** Not in `takeout-importer/` — that stays one pipeline script
and does not accumulate one-off data jobs — and not in the app repo, which should not carry a
throwaway. `s3-test/` is the precedent for this kind of sibling directory. Python 3 with `boto3`
and stdlib `sqlite3`; reuse the credential handling from `s3-test/test_s3.py`.

The job, in order:

1. **Pull** `.meta/s3immich.db.gz` and decompress it.
2. **Back it up twice before writing anything** — to a local file
   `s3-schema-migration/backup/s3immich-pre-v2-<UTC timestamp>.db`, and to the bucket as
   `.meta/backup/s3immich-pre-v2-<UTC timestamp>.db.gz`. The local copy is the one that survives a
   mistake against the bucket itself.
3. **Build the new schema** in a fresh SQLite file, using the DDL from the spec. Keep the DDL in
   one string constant so it can be diffed against the Dart definitions by eye.
4. **Transform**, per the mapping table below.
5. **Verify** (below). Abort and upload nothing if any check fails.
6. **Upload** the gzipped result to `.meta/s3immich.db.gz`, and write `.meta/db-status.json` with
   the new `lastModified`.

**Mapping**

| From | To | Note |
|---|---|---|
| `remote_asset_entity.checksum` | `gallery_asset.checksum` | the new primary key |
| `remote_asset_entity.id` | `remote_key` | the S3 object key |
| — | `thumb_key` | `.thumbs/{remote_key}` by convention |
| — | `face_sidecar_key` | `.faces/{remote_key}.json.gz` by convention |
| `live_photo_video_id` | `live_photo_key` | empty string when absent |
| `remote_exif_entity.*` | the flattened exif and geo columns | including `city`/`state`/`country` |
| `asset_fts.ocr_text` | `ocr_text` | |
| `asset_label_entity` | `gallery_label` rows, and folded into `label_text` | |
| `person_entity.id` | `person.person_id` | **carry the id across unchanged** |
| `person_entity.name != ''` | `person.is_confirmed = 1` | a named person is user-confirmed |
| `asset_face_entity` | `gallery_face` | keep `has_embedding`; vectors stay in their sidecars |
| `label_embedding_entity` | `label_embedding` | |
| `local_asset_entity` | *nothing* | device-local; the phone rediscovers and matches by checksum |

**Two traps that cost real money or real work if missed:**

- **`asset_scan_entity` must become non-zero scan timestamps.** A row `(asset_id, 'label')` means
  that asset was scanned. If the migration leaves `label_scanned_at_ms = 0`, the app treats the
  entire library as never-scanned and re-runs **paid** GCV labelling over all ~7,000 assets. Where
  no real timestamp exists, write the asset's `uploaded_at` — or `1` as an explicit
  "scanned, time unknown" sentinel. Same for `ocr_scanned_at_ms` and `face_scanned_at_ms`.
- **Person ids must not be regenerated.** Minting new ids here would orphan every
  `faces/{person_id}.jpg` crop and defeat Task 11 before it ships.

**Verification, before upload — abort on any failure**

- Asset count in equals asset count out, or the difference is exactly the duplicate-checksum rows
  the job reports by name.
- `SELECT COUNT(*) FROM gallery_asset WHERE checksum IS NULL OR checksum = ''` is 0.
- Person count matches, and every `person_id` in the output also exists in the input.
- Non-zero `label_scanned_at_ms` count equals the `asset_scan_entity` label-row count.
- Label and OCR row counts match.
- `PRAGMA integrity_check` returns `ok`.
- Spot-print five random assets with their keys, exif and label text for eyeball comparison.

- [ ] Write the job with `--dry-run` as the default: do everything including verification, print
      the report, upload nothing. Uploading requires an explicit `--apply`.
- [ ] Run `--dry-run` against the live bucket. Read the report. Confirm the counts.
- [ ] Run with `--apply`. Confirm the backup objects exist in the bucket and locally.
- [ ] Commit the script in its own directory with its README (not in the app repo).

### Task 14: Prove it on the device before merging

**Files:** none. This is a manual verification gate.

The app cannot be merged on green unit tests alone — every test in this plan runs against
fixtures, and nothing so far has read the real 7,000-asset bucket.

- [ ] Build and install the branch build on the phone.
- [ ] **Wipe app data** so the phone starts from an empty database, which is the real restore path.
- [ ] Launch. Confirm the first pull unions the migrated database in, and the timeline populates.
- [ ] Check, in this order — each exercises a different task's output:
      timeline scrolls and thumbnails load (T7's identity rule — if images are blank,
      `RemoteAsset.id` is carrying a checksum); full-screen original loads; search by a word known
      to be in OCR text returns hits; search by a label returns hits; an album opens; a person
      opens and shows their photos; take a new photo and confirm it uploads and the database is
      re-uploaded; delete a photo and confirm both the objects and the row go.
- [ ] Confirm the scan queue is **not** churning — if the device starts re-labelling the whole
      library, Task 13's scan-timestamp mapping is wrong and it is spending money. Stop and fix.
- [ ] Record the new gzipped database size and compare it against the previous 19.2 MB. Tune the
      Task 9 debounce against the real figure.
- [ ] Only after all of the above: merge to `main`.

---

## Verification

Ordered by what would hurt most if wrong:

1. `git diff -- lib/presentation` contains only imports, call sites and types — nothing a user
   would notice.
2. A `RemoteAsset` produced by the mapper has an `id` that presigns as an S3 key — assert it
   equals `remote_key`, not `checksum` (T7).
3. `push()` uploads nothing after a failed pull (T9).
4. A second clustering run produces the same person ids as the first (T11).
5. `mise test` passes; `mise analyze` is clean.

## Notes for the executing agent

- Tasks within a phase may share files; run them in order.
- **Task 0 deletes; Tasks 1–11 build back up.** After Task 0 the tree compiles but the app is
  incomplete, and the suite is much smaller. That is the expected state. Each later task should
  leave `dart analyze` clean and its own tests passing; the full suite only becomes meaningful
  again at Task 12.
- **Task 0 leaves `// TODO(unified-model)` markers** where a call site had nothing to call yet.
  Task 12 must remove the last of them. Grep for the marker to see what is still outstanding.
- Prefer fixing the mapper over editing presentation: if a widget needs a shape the mapper could
  have produced, the mapper is wrong. Edit presentation only for imports, call sites and types.
- Task 13 is the only one that writes to the live bucket, and Task 14 is the only one that
  touches the device. Both are gated behind everything else passing.
- The new gzipped database size is measured in Task 14, against the real library. The spec assumes
  it lands far below the current 19.2 MB; tune the Task 9 debounce against that figure rather than
  the estimate.
