# Scan-tracking data model and merge-pipeline simplification

## Problem

Tonight's debugging session (see `docs/superpowers/specs/2026-08-18-ml-background-diagnostic-logging-design.md`
and the two follow-up fixes on the `ml-background-diagnostic-logging` branch)
uncovered two real bugs, both rooted in the same architectural pattern: face,
OCR, and label "have I already scanned this?" state is tracked as a **cached
flag** (`local_asset_entity.face_processed`/`ocr_processed`/`labels_processed`,
a 0/1/2 enum) that has to be kept in sync with the **actual data** (presence
tables + real result tables) via an explicit backfill step. Every time the
cache and the real data could get out of sync — a checksum arriving after the
backfill already ran, a presence row missing because an older PC-importer run
predates presence-table tracking — the app either re-did expensive GCV work
it didn't need to, or silently skipped work it should have done.

The fix is to stop caching. "Processed" should be a fact computed from data
that already exists, not a flag that has to be told twice.

This spec also folds in a second complexity source unrelated to tonight's
bugs but requested as part of the same simplification pass: the generic
`_mergeRemoteDb` entity merge (assets, exif, albums) repeats an 8-times-over
`CASE WHEN typeof(x) = 'integer' THEN <convert> ELSE x END` date-coercion
pattern, because the PC importer writes epoch-ms integers while the phone's
own schema stores ISO-8601 text. That dual-format situation has already
caused one real incident (the 2026-06-17 corruption referenced in the
Aug-6 commit message, where a raw epoch value landing in the wrong shape
slipped past the `typeof()` guard).

## Goals

- Replace three near-identical presence tables and three `*_processed` enum
  columns with one generic presence table and zero cached flags.
- Make "needs on-device scanning" a plain query with no synchronization step
  required, ever.
- Normalize the PC↔phone date format at the source (Python) instead of
  sniffing types on every merge.
- Reduce the total number of near-duplicated SQL blocks in
  `db_sync.service.dart`, `ml_worker.service.dart`, and the three ML
  repositories.

## Non-goals

- Preserving the ability to merge from an *old-format* remote DB. This is a
  single-user, single-device-family app (one phone, one PC importer, one S3
  bucket) — there is no fleet of other installs to stay compatible with. This
  is a coordinated cutover: the PC importer regenerates its export DB under
  the new schema, and the phone's local DB migrates its schema, in the same
  release. No dual-format bridging code.
- Changing `pull()`'s own orchestration (status-timestamp skip check,
  `ATTACH`/`DETACH`, the re-entrancy guard) — that logic is unrelated to the
  scan-tracking/date-format complexity this spec targets.
- Reworking `remote_album_asset_entity`/`remote_album_user_entity`/
  `store_entity` merge logic beyond the date-format change — they're
  already simple `INSERT OR REPLACE`/`INSERT OR IGNORE` with no backfill step.

## New data model

### One presence table instead of three

```sql
CREATE TABLE asset_scan_entity (
  asset_id TEXT NOT NULL,  -- remote asset id (S3 key)
  kind     TEXT NOT NULL,  -- 'face' | 'ocr' | 'label'
  PRIMARY KEY (asset_id, kind)
)
```
Replaces `asset_face_scan_entity`, `asset_ocr_scan_entity`,
`asset_label_scan_entity` on both the phone (`face_ml_schema.dart`,
`ocr_ml_schema.dart`, `label_ml_schema.dart` each currently `CREATE TABLE IF
NOT EXISTS` their own) and the PC importer (`db_builder.py`).

### Delete the cached flags entirely

Remove from the phone's `local_asset_entity` Drift schema and from the PC's
dead schema stub (`takeout-importer/db_builder.py`'s `local_asset_entity`,
which is declared but never written to by `migrate.py` — confirmed by
grep, so no importer changes needed there beyond deleting the column):
- `face_processed`
- `ocr_processed`
- `labels_processed`

Along with:
- The `ensureColumns`/`ensureSchema` `ALTER TABLE ADD COLUMN` idempotent-setup
  code for these three columns (in `face_ml_schema.dart`, `ocr_ml_schema.dart`,
  `label_ml_schema.dart`).
- `DbSyncService.backfillProcessedFlags()` in its entirety (added earlier
  tonight specifically to patch the cached-flag synchronization problem this
  spec removes the need for).
- The `_isFaceProcessed`/`isLabelsProcessed`-style per-kind methods in
  `asset_face_ml.repository.dart` / `asset_label.repository.dart` /
  `ml_worker.service.dart`'s `_isOcrProcessed`.

### "Needs processing" becomes one parameterized query

```sql
SELECT l.id FROM local_asset_entity l
JOIN remote_asset_entity r ON r.checksum = l.checksum
WHERE l.type = 1  -- image
  AND NOT EXISTS (
    SELECT 1 FROM asset_scan_entity s WHERE s.asset_id = r.id AND s.kind = ?
  )
  AND EXISTS (
    SELECT 1 FROM local_album_asset_entity laa
    JOIN local_album_entity la ON la.id = laa.album_id
    WHERE laa.asset_id = l.id AND la.backup_selection = 0
  )
```
One method (e.g. `AssetLabelRepository.getUnscannedAssetIds(String kind)`)
replaces the current `getUnlabeledAssetIds()` plus the equivalent ad hoc
per-kind checks scattered across the face/OCR paths.

Because this reads `remote_asset_entity` and `asset_scan_entity` directly —
both already fully populated as soon as a merge runs — there is nothing to
go stale and nothing to backfill. A checksum computed five minutes from now
makes previously-ineligible rows eligible on the very next query, with no
separate step required.

## Write path changes

### Uniform remote-id requirement

Today only face detection requires a remote id before it runs (face crops
upload to S3 under a path keyed by it); OCR and label detection run
pre-upload and write results keyed by the *local* id, only opportunistically
recording remote-id-keyed presence if upload has already happened. Once
"processed" is computed via `remote_asset_entity` join (above), that
inconsistency stops working by construction — a local-id-keyed OCR/label
write would never be found by the query. So: **OCR and label scanning also
wait for a remote id**, matching face's existing behavior. This was
discussed and accepted earlier in this session (order relative to upload
doesn't matter, only that everything still runs and completes).

Practical effect: `MlWorkerService._drain()` resolves `remoteId` once per
asset (already does this today) and, if null, skips all three kinds for that
pass — no partial local-id-keyed writes. Since the sweep's eligibility query
above already requires a `remote_asset_entity` match, not-yet-uploaded assets
are never enqueued by the sweep in the first place; the live per-upload
enqueue (`foreground_upload.service.dart`, right after `markAsBackedUp`)
already has the remote id in hand by the time it enqueues, so this doesn't
change when photos taken today get their metadata — only removes the local-id
partial-write branch as a case that can happen at all.

### One write helper replaces three

Each detector's post-scan step (found or not):
1. Write the real result rows if any were found (`asset_face_entity` /
   `asset_fts.ocr_text` / `asset_label_entity`), keyed by `remoteId` in all
   three cases now.
2. `INSERT OR IGNORE INTO asset_scan_entity (asset_id, kind) VALUES (?, ?)`.

This replaces `AssetFaceMlRepository.markFaceProcessed(assetId, found:,
remoteAssetId:)`, `AssetLabelRepository.replaceLabels(assetId, labels,
remoteAssetId:)`'s presence-writing half, and `OcrMlSchema.writeOcrText`'s
presence-writing half with one shared shape. (The "write the real result
rows" half stays specific to each kind — only the presence bookkeeping
unifies.)

### `SearchHandler` simplification (knock-on effect)

`lib/infrastructure/local_server/handlers/search_handler.dart`'s OCR search
currently resolves `asset_fts.asset_id` (a local/photo_manager id) back to a
remote id via a checksum join, because on-device OCR writes are local-id-keyed
today. Once OCR writes are remote-id-keyed (this spec), OCR search can join
`asset_fts` directly to `remote_asset_entity` on `id`, the same way label
search already does — removing the checksum-join branch and its local-id
resolution path entirely.

## Merge pipeline: date-format normalization

**Change**: the PC importer (`takeout-importer/db_builder.py` and
`migrate.py`) writes every date column (`remote_asset_entity`:
`created_at`/`updated_at`/`deleted_at`/`uploaded_at`/`local_date_time`;
`remote_exif_entity.date_time_original`; `remote_album_entity`:
`created_at`/`updated_at`) as ISO-8601 text
(`strftime('%Y-%m-%dT%H:%M:%S.000Z', ...)` at write time, or Python
`datetime.isoformat()` equivalent formatted to match), instead of epoch-ms
`INTEGER`. One shared Python formatting helper, used everywhere a date is
currently written as `now_ms`/epoch-ms.

**Result**: `db_sync.service.dart`'s `_mergeRemoteDb` drops the `CASE WHEN
typeof(x) = 'integer' THEN strftime(...) ELSE x END` wrapper from all ~8
columns across `remote_asset_entity`, `remote_exif_entity`, and
`remote_album_entity` — those `INSERT OR REPLACE ... SELECT` statements
become plain column-to-column copies.

Since this is a coordinated cutover (see Non-goals), there's no need to keep
the `typeof()` sniffing around "just in case" an old-format DB shows up —
the PC importer is regenerating its export under the new format as part of
this same change.

## Migration / rollout

This is a breaking, coordinated change, not a backward-compatible one:

1. **PC side**: `db_builder.py`/`migrate.py` regenerate the export DB under
   the new schema (one `asset_scan_entity` table, ISO-8601 dates, no dead
   `local_asset_entity.face_processed` column) and push it to S3.
2. **Phone side**: the local Drift schema drops the three `*_processed`
   columns and three old presence tables, creates `asset_scan_entity`, and
   the merge/write/query code above ships in the same release. Column/table
   removal follows the same idempotent, check-then-act convention the
   `ensureSchema`/`ensureColumns` methods already use for additive changes
   (e.g. `PRAGMA table_info` to check before acting) — `ALTER TABLE ... DROP
   COLUMN` is safe here since the bundled `sqlite3_flutter_libs` version is
   confirmed well above the 3.35 minimum that added it (the on-device DB
   pulled earlier tonight reports "last written using SQLite version
   3053000").
3. The next `pull()` on the phone merges the new-format remote DB into the
   new-format local schema — no bridging logic needed since both sides
   change together.

Existing on-device data (already-matched faces, already-uploaded assets,
existing `asset_face_entity`/`asset_label_entity`/`asset_fts` rows) is
unaffected — only the *_processed columns and old presence tables are
dropped; the real result tables and their remote-id keying for
face/label already carry over unchanged.

## Files touched

**Phone (Dart)**:
- `lib/infrastructure/ml/face_ml_schema.dart`,
  `lib/infrastructure/ml/ocr_ml_schema.dart`,
  `lib/infrastructure/ml/label_ml_schema.dart` — schema consolidation,
  drop `*_processed` column setup, create `asset_scan_entity`.
- `lib/infrastructure/repositories/asset_face_ml.repository.dart`,
  `lib/infrastructure/repositories/asset_label.repository.dart` — replace
  per-kind processed-check/mark methods with the shared query/write shape.
- `lib/infrastructure/ml/ml_worker.service.dart` — `_drain()`'s per-kind
  logic collapses to one shape for all three kinds.
- `lib/infrastructure/ml/local_photo_watcher.service.dart` — sweep uses
  the new `getUnscannedAssetIds(kind)` query.
- `lib/services/db_sync.service.dart` — delete
  `backfillProcessedFlags()`, consolidate the three presence-table merge
  blocks into one, drop date `CASE WHEN` coercion.
- `lib/infrastructure/local_server/handlers/search_handler.dart` — OCR
  search joins directly on remote id, no checksum-join branch.
- Corresponding test files: `test/infrastructure/ml/*_test.dart`,
  `test/infrastructure/repositories/asset_label_repository_test.dart`,
  `test/infrastructure/repositories/asset_face_ml_repository_test.dart`,
  `test/services/db_sync_service_test.dart`.

**PC (Python)**:
- `takeout-importer/db_builder.py` — consolidate the three
  `_CREATE_ASSET_*_SCAN_ENTITY` schemas into one `asset_scan_entity`, drop
  the dead `local_asset_entity.face_processed` column, add the shared
  ISO-8601 date-formatting helper.
- `takeout-importer/migrate.py` — `mark_face_scanned`/`mark_ocr_scanned`/
  `mark_label_scanned` collapse into one `mark_scanned(asset_id, kind)`;
  use the new date helper wherever `now_ms` is currently written.
- `takeout-importer/tests/test_db_builder.py` and any migrate.py tests —
  update for the new schema/format.

## Self-review notes

- Placeholder scan: none.
- Internal consistency: the "wait for remote id" write-path decision (write
  path section) and the eligibility query (data model section) agree — both
  require a `remote_asset_entity` match.
- Scope: this is sub-project 1 of 2 (per the decomposition agreed in
  conversation); the second sub-project (generic entity merge beyond dates —
  already mostly covered here since dates were the main complexity there)
  is folded in, since the date-format fix was the substantive part of that
  second sub-project. What's left unaddressed (ATTACH/DETACH ceremony, FK
  toggle, dedup-index cleanup) is explicitly called out as a non-goal.
