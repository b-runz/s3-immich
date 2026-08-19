# Scan-Tracking Simplification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the three-table presence tracking + 0/1/2 processed-flag enum + checksum-based backfill with one generic `asset_scan_entity` presence table and a live "needs processing" query, on both the phone (Dart) and the PC importer (Python), and normalize PC↔phone date formats at the source instead of sniffing types on every merge.

**Architecture:** Per the spec (`docs/superpowers/specs/2026-08-18-scan-tracking-simplification-design.md`) — this is a coordinated, breaking cutover, not a backward-compatible migration. Both sides change together; no dual-format bridging code.

**Tech Stack:** Dart/Flutter (Drift, Riverpod, `flutter_test`/`mocktail`), Python (sqlite3, pytest).

## Global Constraints

- No dual-format compatibility code — the PC importer and phone schema change together (spec's Non-goals / Migration sections).
- Every task must leave its own test suite green before being considered done.
- This plan is deliberately written at the "what and why" level, not "here is the exact code" — the implementing agent for each task writes the actual Dart/Python/SQL, following the existing conventions already present in the file(s) it's touching (naming, error handling style, test harness patterns). Where a query shape matters for correctness, it's given verbatim in the spec — follow that shape; don't re-derive it from scratch.
- Read the full spec before starting any task — it has the reasoning behind each decision (why remote-id-keying, why one presence table, why date format moves to the PC side) that these task descriptions assume as background.

---

### Task 1 (Python): Consolidate presence tables, drop dead column, normalize dates

**Files:**
- Modify: `takeout-importer/db_builder.py`
- Modify: `takeout-importer/migrate.py`
- Modify: `takeout-importer/tests/test_db_builder.py` (and any other test file exercising the touched functions)

**Interfaces:**
- Produces: a single `asset_scan_entity(asset_id TEXT, kind TEXT, PRIMARY KEY(asset_id, kind))` table (schema per spec's "New data model" section), replacing `asset_face_scan_entity`/`asset_ocr_scan_entity`/`asset_label_scan_entity`. A single `mark_scanned(asset_id, kind)` function replaces `mark_face_scanned`/`mark_ocr_scanned`/`mark_label_scanned`. A shared date-formatting helper that produces the phone's ISO-8601 text shape (`%Y-%m-%dT%H:%M:%S.000Z`), used everywhere a date is currently written as epoch-ms (`now_ms`-style).
- Consumes: nothing from other tasks — this is the PC-side half and is independent of the Dart tasks below.

- [ ] **Step 1: Write failing tests for the consolidated schema and helper**

  Update `test_db_builder.py` (and add new test cases as needed) to assert: `asset_scan_entity` exists with the right shape and no longer has three separate scan tables; the dead `local_asset_entity.face_processed` column is gone; the shared date helper produces the exact ISO-8601 string shape the phone's Drift schema already stores (check an existing Dart test or the phone's own `strftime` format string in `db_sync.service.dart` for the exact target format before writing this assertion). Run the suite and confirm these new/updated assertions fail against the current code.

- [ ] **Step 2: Implement the schema consolidation and date helper**

  In `db_builder.py`: replace the three `_CREATE_ASSET_*_SCAN_ENTITY` constants with one `_CREATE_ASSET_SCAN_ENTITY`; remove `face_processed` from the `local_asset_entity` schema stub; add the shared date-formatting helper and use it everywhere `now_ms`/epoch-ms is currently written for `remote_asset_entity`, `remote_exif_entity`, and `remote_album_entity` date columns specifically (leave columns outside this spec's scope, e.g. purely-internal PC bookkeeping columns, as they are unless a test says otherwise).

  In `migrate.py`: replace `mark_face_scanned`/`mark_ocr_scanned`/`mark_label_scanned` with one `mark_scanned(asset_id, kind)`; update all three call sites accordingly.

- [ ] **Step 3: Run the full Python test suite and fix fallout**

  Run: `python -m pytest takeout-importer/tests/ -v`
  Expected: all tests pass, including the ones updated/added in Step 1.

- [ ] **Step 4: Commit**

  ```bash
  git add takeout-importer/db_builder.py takeout-importer/migrate.py takeout-importer/tests/
  git commit -m "feat(takeout-importer): consolidate scan-presence tables and normalize dates to ISO-8601"
  ```

---

### Task 2 (Dart): New `asset_scan_entity` schema, drop old columns/tables

**Files:**
- Modify: `lib/infrastructure/ml/face_ml_schema.dart`, `lib/infrastructure/ml/ocr_ml_schema.dart`, `lib/infrastructure/ml/label_ml_schema.dart`
- Test: `test/infrastructure/ml/face_ml_schema_test.dart`, `test/infrastructure/ml/ocr_ml_schema_test.dart`, `test/infrastructure/ml/label_ml_schema_test.dart`

**Interfaces:**
- Consumes: nothing from Task 1 (independent codebase); nothing from other Dart tasks (this is the schema foundation they build on).
- Produces: an idempotent schema-ensure step (following the existing `ensureSchema`/`ensureColumns` convention already used in these three files) that creates `asset_scan_entity` per the spec's "New data model" section, and drops `local_asset_entity.face_processed`/`ocr_processed`/`labels_processed` plus the three old presence tables if they exist. Whichever one of the three schema files ends up owning `asset_scan_entity`'s creation (pick one — don't create it three times) is what Task 3's repositories should call into; document that choice in this task's commit message so Task 3 can rely on it.

- [ ] **Step 1: Write failing tests**

  For each of the three `_test.dart` files: add/update tests asserting the old `*_processed` columns and old presence table are gone after `ensureSchema`/`ensureColumns` runs on a fresh or pre-existing (simulated old-format) database, and that `asset_scan_entity` exists with the right primary key shape. Use the existing `PRAGMA table_info`-style assertions already present in these test files as the pattern to follow. Run and confirm failure.

- [ ] **Step 2: Implement**

  Update the idempotent schema-ensure logic per the existing check-then-act convention (`PRAGMA table_info`, `CREATE TABLE IF NOT EXISTS`, `ALTER TABLE ... DROP COLUMN` where the column is confirmed present) — see the spec's Migration section for why `DROP COLUMN` is safe here.

- [ ] **Step 3: Run tests, verify pass**

  Run: `flutter test test/infrastructure/ml/face_ml_schema_test.dart test/infrastructure/ml/ocr_ml_schema_test.dart test/infrastructure/ml/label_ml_schema_test.dart`

- [ ] **Step 4: Commit**

---

### Task 3 (Dart): Unify repository read/write shape around `asset_scan_entity`

**Files:**
- Modify: `lib/infrastructure/repositories/asset_face_ml.repository.dart`, `lib/infrastructure/repositories/asset_label.repository.dart`, `lib/infrastructure/ml/ocr_ml_schema.dart` (its `writeOcrText` function)
- Test: `test/infrastructure/repositories/asset_face_ml_repository_test.dart`, `test/medium/repositories/asset_label_repository_test.dart`, `test/infrastructure/ml/ocr_ml_schema_test.dart`

**Interfaces:**
- Consumes: `asset_scan_entity` table from Task 2.
- Produces: one shared-shape "is this (remoteId, kind) already scanned" query and one shared-shape "record that (remoteId, kind) was scanned" write, used identically by all three repositories (per the spec's "Write path changes" section). One `getUnscannedAssetIds(kind)`-equivalent query per repository (or a single shared method if the three repositories can reasonably share it — use judgement based on how much the face/ocr/label real-data joins actually differ). OCR and label writes move from local-id-keyed to remote-id-keyed, matching how face already works — this is the one behavior change in this task, not just a refactor, so make sure the tests explicitly cover it (a write with a known remote id should land in the real data table keyed by that remote id, not the local id).

- [ ] **Step 1: Write failing tests**

  Cover: (a) an asset with an `asset_scan_entity` row for one kind is reported as scanned for that kind and not for a different kind; (b) an asset with no remote-id match is never reported as needing a write attempted against it (per the spec, the eligibility query itself requires the join, so this is really about the query, not the write path — but add a test if there's a code path where this matters); (c) writing a label/OCR result for an asset with a known remote id lands in the real-data table keyed by the remote id, not the local id — this is the regression test for the behavior change described in Interfaces above. Confirm these fail first.

- [ ] **Step 2: Implement**

  Replace `markFaceProcessed`, `replaceLabels`'s presence-writing half, and `writeOcrText`'s presence-writing half with calls into the shared `asset_scan_entity` write shape. Replace `isFaceProcessed`/`isLabelsProcessed`/OCR's local-flag check with the shared `asset_scan_entity` read shape. Change label/OCR real-data writes to use the remote id once known (matching face's existing pattern), per the spec.

- [ ] **Step 3: Run tests, verify pass**

- [ ] **Step 4: Commit**

---

### Task 4 (Dart): Collapse `MlWorkerService`'s per-kind logic

**Files:**
- Modify: `lib/infrastructure/ml/ml_worker.service.dart`
- Test: `test/infrastructure/ml/ml_worker_service_test.dart`

**Interfaces:**
- Consumes: the unified repository methods from Task 3.
- Produces: `_drain()`'s three near-duplicate "check processed, maybe scan, mark processed" blocks (face/OCR/label) collapse to one shape parameterized by kind, per the spec's "Write path changes" section. The existing `_log.info('ML drain: processing ...')`/`'ML drain: finished ...'` logging from the diagnostic-logging work earlier tonight must keep working — don't regress that.
- All three kinds now uniformly require a resolved `remoteId` before scanning (face already did; OCR and label now do too) — the missing-local-file branch's behavior (mark all three "attempted, no results" without invoking any detector) should still work, just writing to the new shared shape instead of the old per-kind methods.

- [ ] **Step 1: Write failing tests**

  Reuse/adapt the existing test file's scenarios (missing-file pass, normal pass with mocked detectors) to assert against the new unified shape and the `asset_scan_entity`-based state instead of the old `*_processed` column checks. Confirm failure first.

- [ ] **Step 2: Implement**

- [ ] **Step 3: Run tests, verify pass**

- [ ] **Step 4: Commit**

---

### Task 5 (Dart): Sweep query update in `LocalPhotoWatcherService`

**Files:**
- Modify: `lib/infrastructure/ml/local_photo_watcher.service.dart`
- Test: add a test file if one doesn't already exist (there wasn't one as of tonight — check whether Task 3/4's work introduced one worth extending, otherwise a lightweight new test file following this codebase's existing `MediumRepositoryContext`-based patterns is appropriate)

**Interfaces:**
- Consumes: `getUnscannedAssetIds(kind)` (or equivalent) from Task 3.
- Produces: `sweepUnlabeledAssets()` (consider renaming to reflect it now covers all three kinds, e.g. `sweepUnscannedAssets()`, if that's clearer — use judgement, but if renamed, update the provider (`local_photo_watcher.provider.dart`) and doc comments referencing the old name) queries the new shape instead of the label-only `getUnlabeledAssetIds()`. Keep tonight's diagnostic logging (`Label sweep: found N unlabeled asset(s)` / `finished enqueueing N`) working — update the wording if the sweep's scope changed (it now covers face/OCR too, not just labels), but don't lose the observability.

- [ ] **Step 1: Write failing tests**

- [ ] **Step 2: Implement**

- [ ] **Step 3: Run tests, verify pass**

- [ ] **Step 4: Commit**

---

### Task 6 (Dart): Simplify `DbSyncService`'s merge — drop backfill, consolidate presence merge, drop date coercion

**Files:**
- Modify: `lib/services/db_sync.service.dart`
- Test: `test/services/db_sync_service_test.dart`

**Interfaces:**
- Consumes: `asset_scan_entity` schema from Task 2; assumes the remote DB being merged already uses ISO-8601 dates (Task 1's PC-side change) — this task removes the phone-side `CASE WHEN typeof(x) = 'integer' ...` coercion entirely per the spec, on the assumption both sides changed together (this plan's Global Constraint: no dual-format bridging).
- Produces: `backfillProcessedFlags()` deleted entirely (nothing left to backfill — this is the main point of the whole redesign). The three near-identical presence-table merge blocks (`asset_face_scan_entity`/`asset_ocr_scan_entity`/`asset_label_scan_entity`, each currently its own `try`/`catch` with its own `INSERT OR IGNORE ... FROM remote.*`) consolidate into one block merging `asset_scan_entity`. `remote_asset_entity`/`remote_exif_entity`/`remote_album_entity`'s `INSERT OR REPLACE ... SELECT` statements drop their per-column `CASE WHEN typeof(...)` date coercion, becoming plain column copies.

- [ ] **Step 1: Write failing tests**

  Update the existing "pull backfills face_processed/ocr_processed/labels_processed..." test and the two backfill-timing regression tests added earlier tonight (`db_sync_service_test.dart`) — these test the *old* mechanism this task deletes, so they need to be replaced with tests asserting the *new* behavior: merging a remote DB (built with the new schema and ISO-8601 dates, matching what Task 1 now produces) correctly populates `asset_scan_entity` and the real-data tables, with no backfill step involved because none is needed. Also add a date-format regression test: a remote DB with ISO-8601 dates merges correctly (this replaces implicit coverage the old integer-coercion path had).

- [ ] **Step 2: Implement**

- [ ] **Step 3: Run tests, verify pass**

- [ ] **Step 4: Commit**

---

### Task 7 (Dart): `SearchHandler` — add OCR text search (revised scope, see below)

**Revision note (discovered mid-execution):** this task's original text assumed
`SearchHandler` already had a checksum-join-based OCR search that just needed
simplifying. It doesn't — that logic exists only in `local_search.repository.dart`,
confirmed dead code (grepped: nothing in `lib/` imports or references
`LocalSearchRepository`). The live `SearchHandler` has never implemented OCR
text search at all; it only searches labels (`asset_label_entity`, already
joined directly to `remote_asset_entity` on `id`) and filenames. Per the
human partner's decision, this task now **adds real OCR search** to
`SearchHandler`, rather than simplifying something that didn't exist.

**Files:**
- Modify: `lib/infrastructure/local_server/handlers/search_handler.dart`
- Test: `test/infrastructure/local_server/handlers/search_handler_test.dart` (exists — use it)

**Interfaces:**
- Consumes: OCR writes are remote-id-keyed as of Task 3 (`OcrMlSchema.writeOcrText`
  writes `asset_fts.asset_id` = remote asset id, gated on a remote id being known).
  `asset_fts` is a real FTS5 virtual table: `CREATE VIRTUAL TABLE asset_fts USING
  fts5(asset_id UNINDEXED, ocr_text, labels, tokenize = 'unicode61')`
  (`lib/infrastructure/ml/ocr_ml_schema.dart`).
- Produces: a new OCR-search step in `SearchHandler._search()`, added alongside
  the existing label-search and filename-search steps (same "collect matching
  remote ids into a set" pattern already used there — see the existing label
  search block for the exact shape to match: try/catch with `_log.warning` on
  failure, filtered to `r.deleted_at IS NULL`, joined to `remote_asset_entity`
  on `id`). Use FTS5 `MATCH` against `asset_fts.ocr_text` (not a `LIKE` scan —
  `asset_fts` is a real FTS5 index, unlike `asset_label_entity` which is a
  plain table) joined directly to `remote_asset_entity.id`, matching how label
  search already resolves ids (no checksum join, no local-id resolution — OCR
  is remote-only, same as labels, per this file's own header comment). Handle
  FTS5 query-syntax errors from arbitrary user input safely (e.g. quote the
  search term as an FTS5 phrase literal rather than passing it raw to `MATCH`)
  so a search containing FTS5 special characters degrades to "no OCR matches"
  rather than throwing.

- [ ] **Step 1: Write a failing test** in `search_handler_test.dart` proving a
  search term matching an asset's `asset_fts.ocr_text` (keyed by remote id)
  returns that asset. Confirm it fails against the current code (no OCR search
  exists yet).

- [ ] **Step 2: Implement**

- [ ] **Step 3: Run `search_handler_test.dart`, verify pass — including the
  existing tests for label/filename search, to confirm no regression.**

- [ ] **Step 4: Commit**

---

### Task 8 (Dart): Full-suite verification

**Files:** none modified — verification only.

**Interfaces:**
- Consumes: everything from Tasks 2–7.

- [ ] **Step 1: Run the full Dart test suite**

  Run: `flutter test`
  Expected: all tests pass, no regressions introduced by any of the above tasks touching shared files.

- [ ] **Step 2: Run static analysis across all touched files**

  Run: `flutter analyze lib/infrastructure/ml/ lib/infrastructure/repositories/asset_face_ml.repository.dart lib/infrastructure/repositories/asset_label.repository.dart lib/services/db_sync.service.dart lib/infrastructure/local_server/handlers/search_handler.dart`
  Expected: no new issues beyond this codebase's existing pre-existing baseline (check against `main` if anything looks new, the same way earlier fixes tonight were verified).

- [ ] **Step 3: Report a summary of what changed and any deviations from the spec/plan encountered along the way, for the human partner to review before deciding how to land this branch.**

---

## Self-Review Notes

- **Spec coverage**: data model (Tasks 2, 3), write path + SearchHandler knock-on (Tasks 3, 4, 5, 7), merge pipeline date normalization (Tasks 1, 6), backfill removal (Task 6), migration/rollout approach (Global Constraints — no bridging code, coordinated cutover across Tasks 1 and 2 together).
- **Placeholder scan**: no code placeholders by design (per this session's explicit instruction to keep the plan generic and code-free) — every task instead states exactly *what* must be true when done (schema shape, query behavior, which behavior changed) so an implementing agent has a concrete target without being handed literal code.
- **Type/name consistency**: `asset_scan_entity(asset_id, kind)` is the same shape referenced in every task that touches it (1, 2, 3, 6). `getUnscannedAssetIds(kind)` (Task 3) is what Task 5's sweep is described as consuming. `mark_scanned(asset_id, kind)` (Task 1) is the Python-side equivalent, independent of the Dart naming.
- **Task ordering**: 1 (Python) is independent and can run in parallel with the Dart tasks up through Task 5; Task 6 logically depends on Task 1 having landed (it assumes ISO-8601 input) even though nothing in the Dart build would catch that dependency automatically — flagged explicitly in Task 6's Interfaces so whoever executes it checks this before removing the coercion.
