# Album Membership Join Table Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Tasks describe exact files, exact method/field/table names, and exact expected behavior in prose — write the actual test and implementation code yourself from that description and from the full SQL/code already worked out in the design doc; no implementation is pre-written here beyond short, exact identifiers needed for precision.

**Goal:** Replace `gallery_asset.album_tokens` (a space-joined string column, read via an unindexed `LIKE` scan) with a real `gallery_album_asset(album_id, checksum)` join table with foreign keys, per `docs/superpowers/specs/2026-09-08-album-membership-join-table-design.md`. This also corrects the not-yet-executed Task 13 migration mapping in `docs/superpowers/plans/2026-09-04-unified-asset-model.md` (Phase 6) so that when that migration and its Task 14 device-verification gate eventually run, they produce the corrected schema on the first try instead of needing a second correction pass.

**Architecture:** See the design doc for full rationale and exact SQL. In short: a new `GalleryAlbumAssetEntity` table (composite PK `(albumId, checksum)`, FKs cascading to both `album` and `gallery_asset`) replaces the `album_tokens` column and its `gallery_fts` wiring. `AssetWriter.addAlbumId`/`removeAlbumId` become single-row statements against the new table instead of read-recompute-write string surgery. `AssetQueries.byAlbumId` becomes an indexed join instead of a full-table scan; a new `AssetQueries.searchWithAlbum` mirrors the existing `searchWithPerson` shape for the (currently unused) "search text within an album" case. `remote_album.service.dart`'s call sites (`getAll`, `_sortByAssetDate`, `_toDomain`) are unchanged — only the two methods that touch storage (`_allMembersByAlbum`, `_membersFor`) get new SQL.

**Tech Stack:** Dart/Flutter, Drift (generated entities — this schema is `schemaVersion => 1`, still pre-release, so this is an initial-design change to the table set, not a migration step), `mocktail`/`flutter_test`.

## Global Constraints

- **Update, 2026-09-08 (post-write):** The master plan's Task 13 (old schema → unified schema) and Task 14 (device wipe + reimport verification) have now **actually run** against the real bucket and the real device. Production is on the unified schema — `gallery_asset`, `album_tokens` and all — as of this migration. This changes the situation this plan was originally written against: it is no longer true that "no devices are running the unified-asset-model schema in production." The schema this plan changes is now live, populated, real data, not a not-yet-shipped table set. See Task 9 (new) for what this means for rollout: a second, narrower migration — album membership only — plus another device wipe/reimport, not a fresh-install-only change.
- Spec: `docs/superpowers/specs/2026-09-08-album-membership-join-table-design.md`. Follow its exact SQL/code shapes; this plan does not repeat them.
- **No new Drift schema entry.** `Drift.schemaVersion` stays `1` and Task 1 must NOT add a `MigrationStrategy` step (no `onUpgrade`, no `from1To2`, no versioned snapshot under a `drift_schemas/` directory — none exists for this database today, and this plan must not introduce one). The entire unified-asset-model redesign — everything from Task 0 of the master plan through this album join-table change — is one single Drift schema definition, edited in place, not a sequence of incremental migrations. `gallery_schema.dart`/`db.repository.dart` should read exactly as if `gallery_album_asset` (and no `album_tokens`) had been the design from the very first commit of this redesign. Reconciling a real device's *already-on-disk* old-shaped file with this new single definition is Task 10's job (wipe + reimport), not a migration step in code.
- This plan's app-side code change (Tasks 1–6) is safe to implement and merge independently of Task 9 — the code is correct against a freshly-created database either way. Task 9 (the production rollout) should not start until Tasks 1–6 are merged, since the freshly-wiped phone in Task 9 needs to install a build that already has the new schema/query code.
- Do not reintroduce `album_tokens` anywhere, including in `gallery_fts`'s virtual table columns or its triggers.
- `buildMatchExpression`'s `albumId` parameter is retired, not kept as a deprecated no-op — it has exactly one caller today (`timeline.service.dart`'s `remoteAlbum` origin, Task 4), and that caller is being rewritten to not need it.

---

### Task 1: Schema — `gallery_album_asset` table, drop `album_tokens`

**Files:**
- Modify: `lib/infrastructure/db/gallery_schema.dart` (add `GalleryAlbumAssetEntity`; remove `albumTokens` from `GalleryAssetEntity`)
- Modify: `lib/infrastructure/repositories/db.repository.dart` (add `GalleryAlbumAssetEntity` to the `@DriftDatabase(tables: [...])` list)
- Modify: `lib/infrastructure/db/gallery_fts.dart` (drop `album_tokens` from the virtual table definition and all three triggers)
- Regenerated by tooling (do not hand-edit): `lib/infrastructure/db/gallery_schema.drift.dart`
- Test: `test/infrastructure/db/gallery_schema_test.dart`, `test/infrastructure/db/gallery_fts_test.dart`

**Interfaces:**
- Produces: `$GalleryAlbumAssetEntityTable`, `GalleryAlbumAssetEntityData`, `GalleryAlbumAssetEntityCompanion` (generated) — consumed by Tasks 2, 3, 5.
- Removes: `GalleryAssetEntityData.albumTokens` and the `album_tokens` FTS column — every remaining reference across the codebase must be found and updated (this task only removes the column; Tasks 2–6 update the call sites that used it).

**Do not add a migration step for this.** Edit `GalleryAssetEntity`/`GalleryAlbumAssetEntity`/`db.repository.dart` in place and leave `schemaVersion => 1` and the `migration` getter's `beforeOpen`-only body untouched — no `onCreate`, no `onUpgrade`, no new schema-version constant. See the Global Constraints note above: this whole database is treated as one Drift schema definition, and reconciling an already-on-disk device is Task 10's job, not this one's.

- [ ] **Step 1: Add `GalleryAlbumAssetEntity`**

  In `gallery_schema.dart`, add the table exactly as specified in the design doc §1: composite primary key `{albumId, checksum}`, both columns `.references(...)` with `onDelete: KeyAction.cascade` (to `AlbumEntity`/`GalleryAssetEntity` respectively), plus the `@TableIndex.sql(...)` index on `checksum` named `idx_album_asset_checksum`. Give it a doc comment explaining it replaces `album_tokens` and why (album ids are stable, unlike person ids — see the design doc's rationale section) so a future reader doesn't wonder why albums get a join table but people already had one via `gallery_face`.

- [ ] **Step 2: Remove `album_tokens` from `GalleryAssetEntity`**

  Delete the `albumTokens` column declaration and its "search text" doc comment reference to it.

- [ ] **Step 3: Register the new table**

  Add `GalleryAlbumAssetEntity` to the `tables: [...]` list in `db.repository.dart`'s `@DriftDatabase` annotation, after `AlbumEntity`.

- [ ] **Step 4: Update `gallery_fts.dart`**

  Remove `album_tokens` from the `CREATE VIRTUAL TABLE` column list and from all three triggers' column lists and `VALUES` clauses (`gallery_fts_ai`, `gallery_fts_ad`, `gallery_fts_au`) — four columns become five... i.e. five become four, matching the design doc §1.

- [ ] **Step 5: Regenerate Drift code**

  Run the project's code-generation command (check `mise.toml`/`Makefile`/README for the exact invocation already used elsewhere in this repo — likely `dart run build_runner build --delete-conflicting-outputs`). Confirm `git diff` touches only `gallery_schema.drift.dart` and shows the new table's generated classes plus the removed `albumTokens` field — nothing else.

- [ ] **Step 6: Update existing schema/FTS tests**

  In `gallery_schema_test.dart`: remove the `albumTokens: Value('a1 a2')` seed and the two `expect(row.albumTokens, ...)` assertions (lines ~70, 121, 175 as of this writing) — replace with equivalent coverage seeding/reading `gallery_album_asset` rows directly if that file's existing structure calls for it (match its existing style for other tables like `gallery_face`). Confirm `gallery_fts_test.dart` needs no changes (it doesn't reference `album_tokens` today).

- [ ] **Step 7: Run tests, verify pass**

  Run: `flutter test test/infrastructure/db/gallery_schema_test.dart test/infrastructure/db/gallery_fts_test.dart`
  Expected: PASS.

- [ ] **Step 8: Commit**

  Commit message: `feat: replace album_tokens with a gallery_album_asset join table`.

---

### Task 2: `AssetWriter` — rewrite `addAlbumId`/`removeAlbumId`, update `upsertAsset`

**Files:**
- Modify: `lib/infrastructure/db/asset_writer.dart`
- Test: `test/infrastructure/db/asset_writer_test.dart`

**Interfaces:**
- Consumes: `GalleryAlbumAssetEntity` from Task 1.
- Produces: no signature changes to `addAlbumId(String checksum, String albumId)`, `removeAlbumId(String checksum, String albumId)`, or `upsertAsset(GalleryAssetDraft draft)` — only their internal storage changes.

- [ ] **Step 1: Update failing tests first**

  In `asset_writer_test.dart`, update the existing `addAlbumId`/`removeAlbumId` groups (~lines 221–268) and the `upsertAsset` album-seed assertion (~line 53) to assert against `gallery_album_asset` rows (e.g. a helper querying `SELECT 1 FROM gallery_album_asset WHERE album_id = ? AND checksum = ?`) instead of `row.albumTokens`. Keep the same behavioral cases: adding twice is idempotent, removing something never added is a no-op, an unknown checksum is a no-op for both. Add one new case: adding an id via `upsertAsset(draft: GalleryAssetDraft(albumIds: [...]))` produces one `gallery_album_asset` row per id (replaces the old "folds into `album_tokens`" assertion).

- [ ] **Step 2: Run tests, verify they fail**

  Run: `flutter test test/infrastructure/db/asset_writer_test.dart`
  Expected: FAIL (compile error against the now-removed `albumTokens` field is an acceptable "fails for the right reason" signal, same as precedent in this repo's other plans).

- [ ] **Step 3: Implement**

  Per the design doc §2: rewrite `addAlbumId` as `INSERT OR IGNORE INTO gallery_album_asset (album_id, checksum) VALUES (?, ?)`; rewrite `removeAlbumId` as `DELETE FROM gallery_album_asset WHERE album_id = ? AND checksum = ?`. Both keep calling `_notifyChanged()` exactly as today. In `upsertAsset`, after the existing `_upsertOwnedColumns(columns)` call, insert one `gallery_album_asset` row per id in `draft.albumIds` (reuse `addAlbumId`'s statement, or a single multi-row `INSERT OR IGNORE` — either is fine as long as it's inside the same logical operation). Remove the `'album_tokens': draft.albumIds.join(' ')` entry from `columns` (and the `cameraWords`-adjacent computation is unaffected).

- [ ] **Step 4: Run tests, verify pass**

  Run: `flutter test test/infrastructure/db/asset_writer_test.dart`
  Expected: PASS.

- [ ] **Step 5: Commit**

  Commit message: `refactor: point AssetWriter's album membership methods at gallery_album_asset`.

---

### Task 3: `AssetQueries` — indexed `byAlbumId`, new `searchWithAlbum`, retire `buildMatchExpression`'s `albumId`

**Files:**
- Modify: `lib/infrastructure/db/asset_queries.dart`
- Test: `test/infrastructure/db/asset_queries_test.dart`

**Interfaces:**
- Produces: `AssetQueries.searchWithAlbum({required String match, required String albumId, int limit})` — new, mirrors `searchWithPerson`'s signature shape.
- Removes: `buildMatchExpression`'s `albumId` named parameter.
- `byAlbumId(String albumId, {int limit})`'s signature is unchanged; only its SQL and correctness properties change (see below).

- [ ] **Step 1: Update failing tests first**

  In `asset_queries_test.dart`'s `byAlbumId` group (~lines 183–223): keep the "returns only members, newest first, excludes a non-member" and "unknown album id returns empty" cases unchanged in intent, but seed membership via `writer.addAlbumId` (or `GalleryAssetDraft.albumIds`) exactly as today — no change needed here since the writer's public API is unchanged (Task 2). **Delete** the "hyphenated UUID" and "prefix collision" test cases (~lines 194–214) — per the design doc's Testing section, an `=` comparison has neither failure mode, so there's nothing left to guard against. In the `buildMatchExpression` test group, delete the `albumId`-only and the three-way `freeText`+`albumId`+`name` cases (~lines 488, 498) and add a `searchWithAlbum` test group mirroring `searchWithPerson`'s existing tests (intersection of an FTS match and album membership; an album match with no text match; an empty album returns nothing).

- [ ] **Step 2: Run tests, verify they fail**

  Run: `flutter test test/infrastructure/db/asset_queries_test.dart`
  Expected: FAIL — `byAlbumId` still does the LIKE scan (so the kept tests should already pass; only the new `searchWithAlbum` tests fail, since the method doesn't exist yet — a compile error here is expected).

- [ ] **Step 3: Implement `byAlbumId`**

  Per the design doc §3: `SELECT a.* FROM gallery_asset a JOIN gallery_album_asset m ON m.checksum = a.checksum WHERE m.album_id = ? ORDER BY a.sort_time_utc_ms DESC LIMIT ?`. Update the method's doc comment — the "token-boundary-padded LIKE" rationale is gone; replace it with a short note that this is now a plain indexed join, and that the UUID/prefix-collision concerns the old doc comment described no longer apply.

- [ ] **Step 4: Implement `searchWithAlbum`**

  Per the design doc §3, mirroring `searchWithPerson`'s shape exactly but with `gallery_album_asset`/`album_id` in place of `gallery_face`/`person_id`.

- [ ] **Step 5: Retire `buildMatchExpression`'s `albumId` parameter**

  Remove the `albumId` parameter and its clause-building `if` block. Update the function's doc comment to remove the now-false claim that it builds `album_tokens : <id>` clauses.

- [ ] **Step 6: Run tests, verify pass**

  Run: `flutter test test/infrastructure/db/asset_queries_test.dart`
  Expected: PASS.

- [ ] **Step 7: Commit**

  Commit message: `refactor: rewrite AssetQueries.byAlbumId as an indexed join, add searchWithAlbum`.

---

### Task 4: `timeline.service.dart` — `remoteAlbum` origin calls `byAlbumId` directly

**Files:**
- Modify: `lib/domain/services/timeline.service.dart`

**Interfaces:** No signature changes — `TimelineFactory.remoteAlbum({required String albumId})` is unchanged; only its internal `fetchAll` closure changes.

- [ ] **Step 1: Implement**

  Per the design doc §4: change `remoteAlbum`'s `fetchAll` from `() => _queries.search(match: buildMatchExpression(albumId: albumId), limit: _kFetchAllLimit)` to `() => _queries.byAlbumId(albumId, limit: _kFetchAllLimit)`.

- [ ] **Step 2: Confirm no other caller of `buildMatchExpression` still passes `albumId`**

  Run: `grep -rn "buildMatchExpression" lib/` (or the Grep tool) and confirm the only remaining callers pass `freeText`/`name` only (`search_handler.dart`'s two call sites, per this plan's own investigation — confirm nothing else appeared since).

- [ ] **Step 3: Run the full analyzer**

  Run: `flutter analyze lib/domain/services/timeline.service.dart lib/infrastructure/db/asset_queries.dart`
  Expected: no errors — confirms Task 3's parameter removal didn't strand a caller anywhere.

- [ ] **Step 4: Commit**

  Commit message: `refactor: browse an album's timeline via byAlbumId, not an FTS MATCH on album_tokens`.

---

### Task 5: `remote_album.service.dart` — storage swap, cascade cleanup, and its first tests

**Files:**
- Modify: `lib/domain/services/remote_album.service.dart`
- New test: `test/domain/services/remote_album_service_test.dart` (this file does not exist yet)

**Interfaces:** No public signature changes anywhere in this file.

- [ ] **Step 1: Write the new test file first**

  Follow `test/domain/services/people_service_test.dart`'s harness pattern (in-memory `Drift`/`NativeDatabase`, `ensureFts`, `PRAGMA foreign_keys = ON`) plus a `MockDriftAlbumApiRepository` (already exists in `test/infrastructure/repository.mock.dart`) and a locally-declared `MockForegroundUploadService` (mocktail `Mock` implementing `ForegroundUploadService` — neither `getAll`/`get`/`sortAlbums`/`deleteAlbum` calls into either mock, so no stubbing is needed for these cases). Cover:
  1. `getAll()` returns each album's correct `assetCount` and `thumbnailAssetId` (newest member's `remote_key`) for two albums with overlapping and non-overlapping members, seeded via `AssetWriter.upsertAsset(... albumIds: [...])`.
  2. `getAll()` returns an album with `assetCount: 0` and `thumbnailAssetId: null` for an album with no members.
  3. `sortAlbums(..., AlbumSortMode.mostRecent)`/`mostOldest` orders correctly against member dates, including an empty-member album sorting after all dated ones (per `_sortByAssetDate`'s existing "empties last" behavior).
  4. `deleteAlbum` removes the album's `gallery_album_asset` rows (via cascade — assert no rows remain for that `album_id` afterward) without needing its own cleanup loop.
  5. A row belonging to two albums appears correctly in both albums' `getAll()` results (the "one row, more than one bucket" case `_allMembersByAlbum`'s doc comment describes).

- [ ] **Step 2: Run tests, verify they fail or don't compile**

  Run: `flutter test test/domain/services/remote_album_service_test.dart`
  Expected: FAIL — `_allMembersByAlbum` and `byAlbumId` are still `album_tokens`-backed (Tasks 1–3 land before this step reaches implementation, so by this point they should actually PASS already for tests 1–3 and 5, since the storage swap from Tasks 1–3 already changed the underlying behavior; test 4 is the one that should still fail, since `deleteAlbum`'s manual loop hasn't been removed yet — confirm this matches what you observe, and adjust the step order if Tasks 1–3 already made this file compile against the new schema before this task starts).

- [ ] **Step 3: Update `_allMembersByAlbum`**

  Per the design doc §5: `SELECT m.album_id, a.remote_key, a.sort_time_utc_ms FROM gallery_album_asset m JOIN gallery_asset a ON a.checksum = m.checksum ORDER BY a.sort_time_utc_ms DESC`. Keep the bucketing loop as is, except each row now belongs to exactly one `album_id` (not a space-split list) — remove the token-splitting inner loop, replace with a single `(byAlbum[row.read<String>('album_id')] ??= []).add(member)`.

- [ ] **Step 4: Simplify `deleteAlbum`**

  Remove the `final members = await _queries.byAlbumId(...)` fetch and the `for (final row in members) { await _writer.removeAlbumId(...) }` loop — the `AlbumEntity` delete's cascade (Task 1) now does this. Keep the `_albumApiRepository.deleteAlbum(albumId)` call and the final `_drift.albumEntity.deleteWhere(...)` unchanged.

- [ ] **Step 5: Run tests, verify pass**

  Run: `flutter test test/domain/services/remote_album_service_test.dart`
  Expected: PASS, all five cases.

- [ ] **Step 6: Commit**

  Commit message: `refactor: back remote_album.service.dart's member aggregation with gallery_album_asset; drop deleteAlbum's manual cleanup`.

---

### Task 6: `gallery_sync.service.dart` — union `gallery_album_asset`

**Files:**
- Modify: `lib/services/gallery_sync.service.dart`
- Test: `test/services/gallery_sync_pull_test.dart`

**Interfaces:** No signature changes — only `_unionedTables`'s contents change.

- [ ] **Step 1: Write a failing test first**

  In `gallery_sync_pull_test.dart`, following its existing `seedRemote`/`AssetWriter`-based fixture pattern, add a test: seed a remote fixture with one asset and one `addAlbumId` membership row, run `pull()`, then assert the local `gallery_album_asset` table contains that row after the union (query it directly via `localDb.customSelect(...)`, matching how other tables are checked in this file's existing tests).

- [ ] **Step 2: Run test, verify it fails**

  Run: `flutter test test/services/gallery_sync_pull_test.dart`
  Expected: FAIL — `gallery_album_asset` isn't in `_unionedTables` yet, so the row never gets unioned in.

- [ ] **Step 3: Implement**

  Add `'gallery_album_asset'` to `_unionedTables`, after `'album'` and `'gallery_asset'` (per the design doc §6 — both its FK targets must already exist locally before this table's rows are inserted).

- [ ] **Step 4: Run test, verify it passes**

  Run: `flutter test test/services/gallery_sync_pull_test.dart`
  Expected: PASS. Also run `flutter test test/services/gallery_sync_push_test.dart test/services/gallery_sync_absence_test.dart` to confirm no regression.

- [ ] **Step 5: Commit**

  Commit message: `fix: union gallery_album_asset rows on pull, not just album and gallery_asset`.

---

### Task 7: Correct the master plan's Task 13 mapping (for the record)

**Files:**
- Modify: `docs/superpowers/plans/2026-09-04-unified-asset-model.md` (Phase 6, Task 13 only — do not touch Task 14, which is already schema-agnostic and needs no change)

**Note: Task 13 has already run against production**, using the *old* (`album_tokens`-folding) mapping — see the Global Constraints update above. This task is no longer "the last chance before real data goes through it"; it's a documentation correction so the plan doc accurately describes the schema going forward, and so nobody re-reads Task 13 later and re-derives the now-superseded folding approach. The actual data fix for what already shipped is Task 9, not this one.

- [ ] **Step 1: Update the mapping table row**

  Replace the row `| remote_album_asset_entity | folded into each member asset's gallery_asset.album_tokens | a space-joined list of album ids, not a join table... |` with: `| remote_album_asset_entity(assetId, albumId) | gallery_album_asset(checksum, album_id) | assetId resolved to checksum via the same asset-id-remapping join every other per-asset migration step uses; one source row → one destination row |`.

- [ ] **Step 2: Rewrite the "Album membership is a fold, not a row-for-row copy" trap paragraph**

  This paragraph currently warns that a row-for-row copy would be *wrong* (because the old design had no `album_tokens` column to copy into). That warning is now backwards: with `gallery_album_asset`, a row-for-row copy is exactly correct, and a *fold* would be wrong (there's no string column to fold into anymore). Rewrite the paragraph to say so, keeping the same "this is real user data, losing it silently is the worst failure here" framing intact — only the mechanism changes, not the stakes.

- [ ] **Step 3: Replace the verification check**

  Replace the `SUM(LENGTH(album_tokens) - LENGTH(REPLACE(album_tokens, ' ', '')) + 1) FILTER (...)` token-count proxy with a plain row-count check: `SELECT COUNT(*) FROM gallery_album_asset` equals the source's `remote_album_asset_entity` row count. Note in the same bullet that this is simpler than what it replaces, not just different — matching the design doc's Testing section framing.

- [ ] **Step 4: Cross-check the rest of the master plan for stray `album_tokens` references**

  Run: `grep -n "album_tokens" docs/superpowers/plans/2026-09-04-unified-asset-model.md` and fix any other mention this task didn't already cover (e.g. earlier phases' schema descriptions, if any reference the column by name outside Task 13).

- [ ] **Step 5: Commit**

  Commit message: `docs: correct Task 13's album migration mapping for the gallery_album_asset join table`.

---

### Task 8: Full regression pass

No code changes — this is the gate before considering the join-table redesign complete.

- [ ] **Step 1: Run the full test suite**

  Run: `flutter test` (or this repo's `mise test` if that's the established wrapper — check for a `mise.toml`/`Makefile` target before assuming).
  Expected: PASS, no regressions anywhere (not just the files this plan touched — `local_sync.service.dart`, `people.service.dart`, and others already have unrelated in-flight changes on this branch per `git status`; confirm this plan's changes don't interact badly with them).

- [ ] **Step 2: Run static analysis**

  Run: `flutter analyze` (or `mise analyze`).
  Expected: clean — in particular, confirm nothing still references `GalleryAssetEntityData.albumTokens` or `buildMatchExpression`'s removed `albumId` parameter anywhere (presentation layer, other services, dev/debug pages).

- [ ] **Step 3: Grep for any remaining `album_tokens` string literal**

  Run: `grep -rn "album_tokens" lib/ test/` and confirm the only hits left are historical/comment references to the *old* design being replaced (e.g. inside this plan's own commit history context, or comments explicitly contrasting old vs. new) — no live code or SQL should still name the column.

---

### Task 9: One-off production migration — album entries, plus `month_day` backfill, in the S3 db

**Bundled with:** `docs/superpowers/plans/2026-09-08-onthisday-month-day-column.md` (a separate, independently-authored plan adding a precomputed, indexed `month_day` column so `AssetQueries.onThisDay` stops doing a full-table `strftime` scan). That plan's own three tasks are app-side code only and carry no production-migration task of their own. Rather than wipe the phone and transform the S3 db twice, this task performs **both** schema fixes' production-side data migration in the same pass: the app-side code for both must be merged first (this plan's Tasks 1–6, and the onthisday plan's Tasks 1–2) before this step runs.

**Files:** A new one-off script, outside both repos — same convention as the master plan's Task 13 (`C:\Users\bru\spare-source\s3-schema-migration\`, alongside its existing `migrate.py`/README, not folded into it). Do not add this logic to `takeout-importer/` (see the "no one-off scripts" project convention) or to the app repo.

**Why this is narrower than Task 13:** Task 13 built the *entire* unified schema from the old pre-unified schema, and it already ran. Production's `.meta/s3immich.db.gz` is already `gallery_asset`/`gallery_label`/`gallery_face`/`person`/`album` shaped — what's wrong with it is (a) album membership is still a folded `album_tokens` string instead of `gallery_album_asset` rows, and (b) every existing row has no `month_day` value (that column doesn't exist yet in the shipped schema, and `AssetWriter.upsertAsset` only computes it going forward, on a write — it has no way to backfill rows that already exist). This migration touches both pieces on a database that is *already* in the target family of schemas, not translate from an unrelated old schema.

The job, in order:

- [ ] **Step 1: Pull and back up**

  Download `.meta/s3immich.db.gz`, decompress it. Back it up twice before writing anything, same as Task 13 did: locally to `s3-schema-migration/backup/s3immich-pre-album-join-<UTC timestamp>.db`, and to the bucket as `.meta/backup/s3immich-pre-album-join-<UTC timestamp>.db.gz`.

- [ ] **Step 2: Add the new table**

  Run the `CREATE TABLE gallery_album_asset (...)` DDL from the design doc §1 (composite PK, both FKs, the `checksum` index) against the downloaded copy.

- [ ] **Step 3: Unfold `album_tokens` into rows**

  For every `gallery_asset` row with a non-empty `album_tokens`, split on spaces and `INSERT INTO gallery_album_asset (album_id, checksum) VALUES (?, ?)` once per id. This is the exact inverse of the fold Task 13 did — a token-count check (the same formula Task 13's verification used) against the pre-migration `album_tokens` data should equal the post-migration `gallery_album_asset` row count, which doubles as this migration's own verification.

- [ ] **Step 4: Drop `album_tokens` and update `gallery_fts`**

  Drop the `album_tokens` column from `gallery_asset` (SQLite's `ALTER TABLE ... DROP COLUMN`, available since 3.35). Rebuild the `gallery_fts` virtual table and its three triggers to the four-column shape from Task 1/design doc §1 (drop and recreate is simplest — FTS5 content is derived from `gallery_asset`, so a `INSERT INTO gallery_fts(gallery_fts) VALUES ('rebuild')` after recreating the table with the new column list repopulates it from the content table).

- [ ] **Step 4a: Add and backfill `month_day`**

  Per `docs/superpowers/plans/2026-09-08-onthisday-month-day-column.md` Task 1: `ALTER TABLE gallery_asset ADD COLUMN month_day TEXT NOT NULL DEFAULT ''` and create `idx_asset_month_day` on `(visibility, month_day)`. Then, for every row, compute `month_day` from `sort_time_utc_ms` using the exact same rule `AssetWriter._monthDayOf` uses (local calendar day of the UTC timestamp, `'MM-DD'`) and `UPDATE gallery_asset SET month_day = ? WHERE checksum = ?` — SQLite has no timezone-aware `strftime('localtime')` equivalent that's guaranteed to match Dart's `DateTime.toLocal()` on the migration host, so compute the value in the migration script's own host language (Python `datetime`, converting from UTC to local same as the app does), not in SQL. Verify: `SELECT COUNT(*) FROM gallery_asset WHERE month_day = ''` is 0 afterward.

- [ ] **Step 5: Verify, then upload**

  Row-count check from Step 3. `SELECT COUNT(*) FROM gallery_asset WHERE month_day = ''` is 0 (Step 4a). `PRAGMA integrity_check` returns `ok`. Spot-check: pick one album with known members, confirm `gallery_album_asset` lists exactly those members' checksums; pick one asset with a known date, confirm its `month_day` matches. Confirm `SELECT * FROM gallery_asset LIMIT 1` no longer has an `album_tokens` column and does have `month_day`. **Column-order check (added after a same-day cross-session finding on the onthisday plan):** run `PRAGMA table_info(gallery_asset)` against the migrated db and compare its column ordering to a fresh-install ordering from the current `GalleryAssetEntity` Dart declaration (e.g. dump `PRAGMA table_info` from an in-memory Drift db created via `onCreate`). They must match exactly. This matters because `gallery_sync.service.dart`'s union merge (`INSERT OR IGNORE INTO gallery_asset SELECT * FROM remote.gallery_asset`) is purely positional, not column-name-matched — `ALTER TABLE ... ADD COLUMN` (Step 4a) always appends at the physical end of the table, while a fresh install's `CREATE TABLE` follows the Dart entity's declared column order; if those two orders ever diverge (as they would have for `month_day`, which the onthisday plan originally declared mid-table), every column after the divergence point would silently receive the wrong value on the next pull, with no error. Abort and do not upload if this check fails.

  **Index check (same cross-session finding, follow-up commit `50f38988`):** confirm `idx_asset_month_day` actually exists post-migration (e.g. `SELECT name FROM sqlite_master WHERE type='index' AND name='idx_asset_month_day'`) — that commit fixed a case where the index annotation existed in the Dart entity but was silently never materialized in the generated schema, so don't assume the index is real without checking.

  Only after all three checks pass, gzip and upload to `.meta/s3immich.db.gz`, and update `.meta/db-status.json`.

- [ ] **Step 6: Run `--dry-run` first, same as Task 13's convention**

  Default to producing the transformed local file and printing the verification report without uploading; require an explicit `--apply` flag to write to the bucket.

---

### Task 10: Wipe the phone db and let it reimport

**Files:** none — manual verification, mirroring the master plan's Task 14 pattern.

This step exists because there is no in-app Drift migration path from the phone's current on-disk schema (still `album_tokens`-shaped and without `month_day`, from the Task 13/14 rollout) to the code from Tasks 1–6 plus the onthisday plan's Tasks 1–2 (which expects `gallery_album_asset`/`month_day` and no `album_tokens` column) — that mismatch would otherwise surface as `no such table: gallery_album_asset` the first time the new code runs against the old on-disk file. Wiping and reimporting sidesteps writing and testing a real `ALTER TABLE`/backfill migration step for a single-device fork, consistent with how this repo already handled the equivalent situation in `docs/superpowers/plans/2026-08-21-scope-local-sync-to-selected-albums.md`'s Task 7.

- [ ] **Step 1: Confirm Task 9's upload succeeded** — re-download `.meta/s3immich.db.gz` and spot-check it has `gallery_album_asset` populated, `month_day` populated on every row, no `album_tokens` column, and (per Task 9 Step 5's column-order check) a `PRAGMA table_info(gallery_asset)` ordering that matches a fresh `onCreate` build from the app code actually being installed in Step 2 — independent of what the phone will do.
- [ ] **Step 2: Build and install** the app with Tasks 1–6's changes AND `docs/superpowers/plans/2026-09-08-onthisday-month-day-column.md`'s Tasks 1–2, including that plan's `monthDay`-column-position fix (declared last in `GalleryAssetEntity`, matching what `ALTER TABLE ADD COLUMN` produces — see that plan's own fix, landed in response to a cross-session review finding) — both must be merged into the same build; installing only one half against the Task 9-migrated db (which now has both schema changes) would leave the app's code out of sync with the data it's reading.
- [ ] **Step 3: Wipe app data** so the phone starts from an empty on-disk database — Drift's `onCreate` then builds the *current* entity set (with `gallery_album_asset`/`month_day`, without `album_tokens`) fresh, with nothing to migrate in place.
- [ ] **Step 4: Launch. Confirm the first `pull()` unions in the Task 9-migrated database** — timeline populates, and at least one album opens and shows its correct members.
- [ ] **Step 5: Confirm local re-sync reattaches device-local state** — the checks Task 14 already established (thumbnails load, an album opens, a person opens, taking a new photo uploads and re-triggers `push()`) still hold; nothing here should re-trigger paid ML re-scanning (same "scan queue not churning" check as Task 14).
- [ ] **Step 6: Only after all of the above**, consider this plan complete.

---

## Self-Review Notes

- **Spec coverage:** Design doc §1 (schema) → Task 1. §2 (`AssetWriter`) → Task 2. §3 (`AssetQueries`) → Task 3. §4 (`timeline.service.dart`) → Task 4. §5 (`remote_album.service.dart`) → Task 5. §6 (sync) → Task 6. §7 (migration mapping) → Task 7. The design doc's "Out of scope" items (a `GROUP BY` aggregate replacing the fetch-all-then-reduce approach; any UI change) are correctly not tasks here.
- **User's explicit ask covered:** "finish the fix by migrating the S3 db and wiping the phone db, letting it reimport" is now Tasks 9–10 — a *second*, narrower migration than the master plan's Task 13, because Task 13/14 already ran (with the old `album_tokens` mapping) by the time this instruction was given. Task 7 was written before that was known and is kept as a for-the-record documentation fix (Task 13's mapping should describe the current design even though it's not what actually shipped), while Task 9 is the real data fix and Task 10 is the actual device wipe/reimport this plan needed to add. Both stay manual, verified, fail-closed steps against real production data — consistent with this repo's house style elsewhere (see `docs/superpowers/specs/2026-09-01-bucket-deletion-reconciliation-design.md`).
- **Schema versioning:** `Drift.schemaVersion` stays `1` in code (`lib/infrastructure/repositories/db.repository.dart:71`) — Tasks 1–6 don't add a Drift migration step. This is deliberately *not* the same reasoning as the original draft of this plan (which assumed no device had the unified schema yet); now that real on-disk phone data exists in the old `album_tokens` shape, Task 10's wipe-and-reimport is what actually reconciles the phone's schema with the new code, not a version-agnostic fresh install.
- **Type/signature consistency:** every public method this plan touches (`AssetWriter.addAlbumId`/`removeAlbumId`/`upsertAsset`, `AssetQueries.byAlbumId`, `TimelineFactory.remoteAlbum`, every `RemoteAlbumService` method) keeps its existing signature; only `buildMatchExpression` loses a parameter, and Task 4 explicitly re-checks for stranded callers.
- **Test-first discipline:** every task with code changes writes/updates a failing test before implementing, per this repo's established plan convention — Task 5 additionally has to create its test file from scratch, since `remote_album.service.dart` has no test coverage today.
