# v28 schema consolidation — design

**Date:** 2026-08-31
**Status:** approved design, not yet implemented

## Problem

The fork's schema is split across two mechanisms that do not know about each other.

Drift owns the upstream tables and reports `schemaVersion => 28`
(`lib/infrastructure/repositories/db.repository.dart:101`). Everything the fork added is
created imperatively at runtime by `lib/infrastructure/ml/{face,label,ocr}_ml_schema.dart`,
invoked from six call sites on every startup. `drift_schemas/main/drift_schema_v28.json`
contains none of it — not `asset_label_entity`, `asset_scan_entity`, `label_embedding_entity`,
`asset_fts`, `asset_face_entity.has_embedding`, nor `local_asset_entity.ocr_text`.

A second consequence: `PRAGMA user_version` has two independent authorities writing different
meanings into the same field. Drift writes "table shape of the app's own DB"
(`db.repository.dart:82`, value 28). The PC importer writes "wire format of the remote DB"
(`takeout-importer/db_builder.py:477`, value 30). They started aligned at 28 in `ce1645f5` and
diverged twice — `c5795569` (28 → 29) and `ae389d60` (29 → 30) — because both format changes
were applied imperatively and so never advanced Drift's counter.

That divergence caused real data loss on 2026-08-31. `DbSyncService.push()` opens with `pull()`
under the comment *"Always merge remote rows first so we never overwrite S3 with a subset"* —
the correct guard. But `_mergeRemoteDb`'s version gate refuses by `return`, not `throw`, so
when the freshly installed release build pulled a remote DB stamped 28, the merge silently did
nothing, `pull()` reported success, and `push()` uploaded an empty DB over 7,075 assets.
Recovery required hand-stamping a device snapshot to 30.

## Goals

- v28 is the fork's single, honest schema baseline: one migration, `from27To28`, contains every
  fork schema change.
- Drift owns all main-DB schema. No runtime `CREATE TABLE` / `ALTER TABLE` for schema purposes.
- `pull()` merges unconditionally. No version gate.
- `push()` cannot upload a DB that would shrink the remote.

## Non-goals

- Supporting devices in the field on older shapes. There is one device; it gets wiped.
- Backward compatibility with old-format remote DBs. The two stale `.meta/backups/*20260806*`
  objects (`user_version` 28, no `asset_scan_entity`) are not restorable after this change and
  are not intended to be.
- Changing the merge's additive semantics, its lack of a transaction wrapper, or the five
  `SELECT *` copies beyond what "Column identity" requires.

## Decisions

1. **Move the real DDL into Drift**, rather than only aligning the version numbers.
2. **Wipe app data** to reach the new v28 shape. A device already stamped 28 never runs
   `onUpgrade` (28 → 28 is a no-op), so redefining v28 cannot reach it any other way. This is
   the trap already documented inline in `from27To28` for the `assetCount` column.
3. **No merge gate at all.** Operationally: if the phone schema changes, wipe the phone, update
   S3, then pull. A merge is always assumed possible.
4. **Both halves of the push guard** (see below).

## Design

### Bring the fork schema into Drift

New entity declarations under `lib/infrastructure/entities/`, following the existing
`@TableIndex.sql` convention. Each declaration must generate DDL equivalent to what the
imperative path produces today:

| current DDL (imperative) | becomes |
| --- | --- |
| `asset_label_entity(id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id TEXT NOT NULL, label TEXT NOT NULL, source TEXT NOT NULL, confidence REAL NOT NULL, bbox_x REAL, bbox_y REAL, bbox_w REAL, bbox_h REAL)` | Drift table; `id` as `integer().autoIncrement()`; four `@TableIndex.sql` entries — `idx_asset_label_asset`, `idx_asset_label_label`, `idx_asset_label_label_lower` on `LOWER(label)`, and unique `idx_asset_label_dedup(asset_id, label, source, confidence)` |
| `asset_scan_entity(asset_id TEXT NOT NULL, kind TEXT NOT NULL, PRIMARY KEY (asset_id, kind))` | Drift table with composite primary key; keeps a rowid (not `WITHOUT ROWID`) |
| `label_embedding_entity(label TEXT PRIMARY KEY, embedding BLOB NOT NULL, model TEXT NOT NULL, resolved_at INTEGER NOT NULL)` | Drift table; `label` as primary key |
| `ALTER TABLE asset_face_entity ADD COLUMN has_embedding INTEGER NOT NULL DEFAULT 0 CHECK (has_embedding IN (0,1))` | plain `boolean().withDefault(const Constant(false))` column on the existing `AssetFaceEntity`; Drift's `BoolColumn` emits the same `CHECK (... IN (0, 1))` |
| `ALTER TABLE local_asset_entity ADD COLUMN ocr_text TEXT` | nullable `text()` column on the existing `LocalAssetEntity` |

Two things stay outside Drift deliberately:

- **`asset_fts`** — an FTS5 virtual table cannot be a Drift `Table` class. Its
  `CREATE VIRTUAL TABLE IF NOT EXISTS asset_fts USING fts5(asset_id UNINDEXED, ocr_text,
  labels, tokenize = 'unicode61')` moves into the migration and `onCreate` path so exactly one
  place owns it.
- **`vectors.face_vectors`** — lives in a separate attached sidecar DB, outside the main
  schema. `FaceMlSchema.ensureVectorsAttached` and the vector-store helpers survive unchanged.

### `from27To28` becomes the one big migration

Extend the existing step with `createTable` for the three new entities, the four label indexes,
the raw `asset_fts` create, and `addColumn` for `has_embedding` and `ocr_text`. The
`sourceDeviceId`, `assetCount` and `remoteAlbumEntity` rebuild steps already present stay.

Redefining v28 rather than adding v29 means `drift_schemas/main/drift_schema_v28.json` and
`test/drift/main/generated/schema_v28.dart` are regenerated — a committed snapshot is
rewritten. That is inherent in the goal and is accepted.

### Delete the imperative layer

Remove the schema-creating code from `{face,label,ocr}_ml_schema.dart` and the six call sites:
`asset_face_ml.repository.dart:41`, `asset_label.repository.dart:22`,
`local_search.repository.dart:20` and `:22`, `ml_worker.provider.dart:22`,
`db_sync.service.dart:183`.

Also now dead, and deleted rather than ported — these are one-time upgrade paths for shapes no
device will ever again be in, because the device is wiped:

- `migrateLegacyScanTable` and the drops of `asset_{face,ocr,label}_scan_entity`
- `_migrateFaceEmbeddingColumn` and the `face_embedding` column drop
- the `face_processed` / `ocr_processed` / `labels_processed` column drops

Read/write helpers that are not schema management stay: `isScanned`, `markScanned`,
`writeLabels`, `writeOcrText`, `ensureVectorsAttached`.

`_mergeRemoteDb` sheds its own bootstrapping too — the `CREATE TABLE IF NOT EXISTS` for
`asset_fts` and `asset_label_entity`, the one-time dedup cleanup with its
`idx_asset_label_dedup` creation, and the `ensureScanEntity` call. The schema is guaranteed by
Drift before any merge runs.

### Remove the merge gate

Delete `_minRemoteSchemaVersion` and the version block in `_mergeRemoteDb`. Delete the gate
test in `test/services/db_sync_service_test.dart` and the three now-pointless
`PRAGMA user_version = 30` setup lines (144, 299, 401).

`takeout-importer/db_builder.py`: `set_schema_version` default 30 → 28, and its
coordinated-bump protocol doc comment removed. It still stamps, so a generated file remains
self-describing, but nothing reads the value.

### Push guard

Two independent protections, because they catch different failures.

**Blocking pull.** `pull()` reports whether a merge actually happened, and `push()` refuses to
upload unless it did. Today a thrown `pull()` is caught, logged as a warning, and execution
falls through to the upload regardless — so a network blip mid-pull is sufficient to publish a
subset. Removing the gate fixes the silent-skip path; this fixes the throw-and-continue path.

**Absolute count check.** `.meta/db-status.json` gains an `assetCount` field beside
`lastModified`. `push()` compares the local `remote_asset_entity` count against it and refuses
to upload when the local count is **strictly less than** the remote's.

No percentage threshold or fudge factor: a successful pull-before-push merges every remote row
into the local DB, and the merge is purely additive, so local ≥ remote is an invariant on the
happy path. Any violation means the merge did not do what it claimed, which is exactly the
condition worth refusing on. A local count of zero is refused whenever the remote is non-zero,
which falls out of the same rule.

This second check is what protects the wipe-then-repull workflow, where a freshly wiped phone
has zero assets *and* a legitimately successful pull, so the blocking-pull check alone would
let it through.

Coordination: every writer of `db-status.json` must emit `assetCount` — the phone's `push()`,
the PC importer, and `~/spare-source/s3-test/restore_phone_backup.py`. Readers must treat a
missing `assetCount` as unknown and fall back to the zero-check alone, so a file written by an
older tool degrades safely rather than blocking all pushes.

## Column identity — the load-bearing constraint

The Drift declarations must reproduce the existing column names, order and types exactly.

`_mergeRemoteDb` copies `asset_scan_entity`, `label_embedding_entity`,
`remote_album_asset_entity`, `remote_album_user_entity` and `store_entity` with
`INSERT OR IGNORE ... SELECT *`, which is positional. Identical column order is what allows the
DB currently on S3 — and the recovered device snapshot — to merge into a freshly wiped phone.
With the gate gone there is nothing left to detect a mismatch: the merge is additive, is not
wrapped in a transaction, and its face and scan blocks catch-and-continue, so wrong column
alignment would be written silently and surface much later as corrupt data.

This is the single highest-risk part of the change and is covered by an explicit test.

## Testing

Test-first, per the project's normal workflow.

1. **Shape-equivalence test.** Build a DB the old way (imperative `ensureSchema` path, as of
   the current commit) and a DB the new way (`onCreate` from the Drift declarations), then
   assert `PRAGMA table_info` matches for every affected table — name, order, type,
   nullability, default — plus matching `sqlite_master` index definitions. This is the guard
   for "Column identity" and must be written before any declaration is added.
2. **Migration test.** v27 → v28 via `from27To28` produces the same shape as `onCreate`.
   Drift's generated `schema_v27.dart` / `schema_v28.dart` helpers support this directly.
3. **Real-data merge test.** Merge the recovered snapshot
   (`~/spare-source/db-recovery-2026-08-31/immich-device-snapshot-quiesced.sqlite` — 7,075
   assets, 60,955 labels, 20,131 scan rows) into a fresh new-schema DB and assert the counts
   land intact. End-to-end proof that the wiped-phone rollout will work.
4. **Push guard tests.** Upload is refused when the pull did not merge; refused when the local
   count is strictly below the remote `assetCount` (including the zero-local case); allowed
   when local equals or exceeds it; and allowed — falling back to the zero-check — when
   `assetCount` is absent from `db-status.json`.
5. The existing `db_sync_service_test.dart` suite must pass with the gate removed.

## Regeneration and rollout

1. `mise migration` (`drift_dev make-migrations`), then `mise codegen`.
2. Full suite green (`mise test`), then `mise analyze` and `mise format`.
3. Build and install; wipe app data on both `app.alextran.immich` and
   `app.alextran.immich.debug`.
4. **Re-enter the S3 credentials by hand.** Both copies of the config die with the app data and
   the restore path is circular (see Risks). Nothing below can happen until this is done.
5. Confirm S3 `.meta/s3immich.db.gz` still merges — it should, given "Column identity" — and
   that the timeline repopulates to 7,075 assets.
6. `.meta/db-status.json` gains `assetCount` on the next push.

Before step 3, take a fresh device snapshot **and** record the S3 endpoint, bucket, region and
key pair. The credentials are also in `~/spare-source/s3-test/.env`, which is the practical
fallback. The DB backups in `~/spare-source/db-recovery-2026-08-31/` (two byte-identical pulls,
sha1 `357eebaa`, plus the pre-overwrite S3 archive) remain the data fallback.

## Risks

- **Column drift between the old and new definitions** breaks the merge silently. Mitigated by
  test 1, which must be written first and must fail before the declarations exist.
- **Rewriting the v28 snapshot** means a checkout of an older commit disagrees with the
  regenerated JSON about what v28 is. Accepted; the fork has one device and no other consumers.
- **The wipe destroys the S3 config, and it cannot self-heal.** `S3Config` is dual-written on
  every `save()`: primary in `FlutterSecureStorage` (`s3_config_v1`, Android
  `encryptedSharedPreferences: true` to avoid per-entry Keystore keys), secondary in the Drift
  DB as `store_entity` row `StoreKey.s3ConfigJson`. That dual write exists to survive a
  secure-storage invalidation, where the DB is still present — *not* an app-data wipe, which
  destroys both copies simultaneously. The `store_entity` restore inside `_mergeRemoteDb` is
  then unreachable: pulling the DB that holds the config requires the config. **Record the S3
  credentials before wiping and re-enter them by hand afterwards**, before expecting any pull.
- **`asset_fts` stays imperative**, so it remains the one piece of main-DB schema Drift does not
  describe. It is created in exactly one place instead of three, which is the achievable
  improvement short of moving to a `.drift` file.
- **S3 credentials travel inside the backup, and this is accepted unchanged.** `S3Config.toJson`
  serialises `accessKey` and `secretKey` as plain JSON into `store_entity` row
  `StoreKey.s3ConfigJson`, and `push()` uploads the whole DB file, so `.meta/s3immich.db.gz` —
  and every copy of it, including the objects under `.meta/backups/`, the working DBs in
  `~/spare-source/s3-test/`, and the recovery snapshots in
  `~/spare-source/db-recovery-2026-08-31/` — contains live keys. `_mergeRemoteDb` reads the row
  back deliberately via `INSERT OR IGNORE INTO store_entity ... WHERE id = <s3ConfigJson>`.

  Recovery value is marginal: the only scenario the *uploaded* copy serves is "DB lost, secure
  storage intact", where it merely re-establishes redundancy that primary storage already
  provides. The local Drift copy — which is what actually protects against secure-storage
  invalidation — works without the upload.

  Decision (2026-08-31): left as is, and keys not rotated. The bucket is private with a single
  holder. The available fix, if this is revisited, is to move the secondary config copy into the
  local-only attached sidecar DB (the `vectors.face_vectors` pattern, never uploaded) and delete
  the `store_entity` restore line from the merge — no per-push cost, and it would shrink the
  merge further.
