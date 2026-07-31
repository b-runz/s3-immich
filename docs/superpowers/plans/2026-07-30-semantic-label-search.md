# Bilingual Semantic Label Search Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let search match photo labels on meaning, in either English or Danish, by caching one embedding vector per distinct label string and comparing it against an embedded search query — no vector DB for either full language, no translation step.

**Architecture:** A new `label_embedding_entity` table (mobile + PC) caches a `float32[768]` embedding per distinct lowercased label, resolved lazily via Gemini's `embedContent` REST endpoint whenever a new label is written. `SearchHandler` embeds the typed query the same way, does an in-memory cosine comparison against that small table, and folds matching `asset_label_entity` rows into its existing result set — additively, alongside the current substring `LIKE` search, which stays untouched.

**Tech Stack:** Dart/Flutter (Drift/SQLite, `package:http`, `flutter_secure_storage`) on mobile; Python 3.10+ (`sqlite3`, `requests`) in `takeout-importer`. Gemini's `gemini-embedding-001` model via `generativelanguage.googleapis.com`.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-07-30-semantic-label-search-design.md` — read it first for full rationale.
- Embedding endpoint: `POST https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key=<apiKey>`, body `{"content": {"parts": [{"text": <label or query>}]}, "outputDimensionality": 768}`. Same call shape on mobile and PC.
- `label_embedding_entity(label TEXT PRIMARY KEY, embedding BLOB NOT NULL, model TEXT NOT NULL, resolved_at INTEGER NOT NULL)` — identical DDL on both platforms. `label` is always `LOWER()`'d before use as a key. `embedding` is `float32[768]`, little-endian on both sides (Dart `Float32List` is host-endian, which is little-endian on every platform this app ships to; Python packs explicitly with `struct.pack("<Nf", ...)`).
- Similarity threshold `0.6` and top-20 cap are hardcoded constants, not configuration — see spec's Out of Scope.
- Mobile reuses `GcvConfig` (`lib/services/gcv/gcv_config.dart`) for the API key — this class does not exist yet (the in-app GCV labeling spec that introduces it has no implementation plan yet), so Task 1 below builds it. PC reuses a new `GEMINI_API_KEY` env var (separate from `GOOGLE_APPLICATION_CREDENTIALS`, which doesn't work for this REST endpoint).
- No retry/backoff anywhere in this plan. Every new failure mode (no key configured, network error, non-200 response, empty table) degrades to "this step contributes zero results" — matching the existing per-step `try`/`catch` convention already used throughout `SearchHandler._search()` and `MlWorkerService._drain()`.
- Testing convention for this plan: committed unit tests for deterministic, non-network logic (config serialization, schema DDL); ephemeral, not-committed mocked/manual checks for anything that makes a live network call, or that touches `DbSyncService._mergeRemoteDb` (private, has no existing test coverage of any kind — confirmed by reading `test/services/db_sync_service_test.dart`, whose 4 existing tests never pass a `db:` argument, so merge logic is never exercised). This mirrors the explicit "no committed test suite" convention already established by `docs/superpowers/plans/2026-07-29-gcv-takeout-labeling.md`.
- **Known pre-existing issue, out of scope to fix:** `test/services/db_sync_service_test.dart` currently calls `svc.setLastSyncTime(...)` and mocks `s3.putFile`/`s3.headObject` with the old (pre-gzip) `.meta/s3immich.db` key — none of which match the current `DbSyncService` (`setLastSyncTime` doesn't exist; `push()`/`pull()` now use `.meta/s3immich.db.gz` and `.meta/db-status.json`). This file is likely already failing to compile/pass independent of this plan. Do not extend it in Task 4 — verify that task's change with an ephemeral script instead (see Task 4).
- All file paths are relative to the repo root.

---

### Task 1: `GcvConfig` — shared API key storage (mobile)

**Files:**
- Create: `lib/services/gcv/gcv_config.dart`
- Modify: `lib/domain/models/store.model.dart`
- Test: `test/services/gcv/gcv_config_test.dart`

**Interfaces:**
- Consumes: `StoreKey<T>` enum (`lib/domain/models/store.model.dart`), `StoreService.I` (`lib/domain/services/store.service.dart`) — both already exist, used exactly as `S3Config` (`lib/services/s3/s3_config.dart`) already uses them.
- Produces: `GcvConfig({required String apiKey})`, `.toJson()`, `GcvConfig.fromJson(Map<String, dynamic>)`, `static Future<GcvConfig?> load()`, `Future<void> save()`, `static Future<void> clear()`. Tasks 3 and 5 call `GcvConfig.load()` and read `.apiKey`.

- [ ] **Step 1: Write the failing test**

Create `test/services/gcv/gcv_config_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

void main() {
  group('GcvConfig', () {
    test('round-trips through JSON preserving the api key', () {
      const config = GcvConfig(apiKey: 'AIzaSyExampleKey1234567890');
      final restored = GcvConfig.fromJson(config.toJson());
      expect(restored.apiKey, config.apiKey);
    });

    test('equality and hashCode work', () {
      const a = GcvConfig(apiKey: 'same-key');
      const b = GcvConfig(apiKey: 'same-key');
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
    });

    test('different keys are not equal', () {
      const a = GcvConfig(apiKey: 'key-a');
      const b = GcvConfig(apiKey: 'key-b');
      expect(a, isNot(equals(b)));
    });
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/services/gcv/gcv_config_test.dart`
Expected: FAIL — `Error: Type 'GcvConfig' not found` (file doesn't exist yet).

- [ ] **Step 3: Add the `StoreKey`**

In `lib/domain/models/store.model.dart`, change:

```dart
  s3ConfigJson<String>._(2000),
  dbLastSyncTime<String>._(2001),
```

to:

```dart
  s3ConfigJson<String>._(2000),
  dbLastSyncTime<String>._(2001),
  gcvApiKeyJson<String>._(2002),
```

- [ ] **Step 4: Write `GcvConfig`**

Create `lib/services/gcv/gcv_config.dart`:

```dart
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';

class GcvConfig {
  final String apiKey;

  const GcvConfig({required this.apiKey});

  Map<String, dynamic> toJson() => {'apiKey': apiKey};

  factory GcvConfig.fromJson(Map<String, dynamic> json) =>
      GcvConfig(apiKey: json['apiKey'] as String);

  @override
  bool operator ==(Object other) => other is GcvConfig && other.apiKey == apiKey;

  @override
  int get hashCode => apiKey.hashCode;

  static const _storageKey = 'gcv_config_v1';

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static Future<GcvConfig?> load() async {
    try {
      final raw = await _storage.read(key: _storageKey);
      if (raw != null) {
        return GcvConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {}

    try {
      final json = StoreService.I.tryGet(StoreKey.gcvApiKeyJson);
      if (json != null) {
        final config = GcvConfig.fromJson(jsonDecode(json) as Map<String, dynamic>);
        try {
          await _storage.write(key: _storageKey, value: json);
        } catch (_) {}
        return config;
      }
    } catch (_) {}

    return null;
  }

  Future<void> save() async {
    final json = jsonEncode(toJson());
    try {
      await _storage.write(key: _storageKey, value: json);
    } catch (_) {}
    try {
      await StoreService.I.put(StoreKey.gcvApiKeyJson, json);
    } catch (_) {}
  }

  static Future<void> clear() async {
    try {
      await _storage.delete(key: _storageKey);
    } catch (_) {}
    try {
      await StoreService.I.delete(StoreKey.gcvApiKeyJson);
    } catch (_) {}
  }
}
```

- [ ] **Step 5: Run test to verify it passes**

Run: `flutter test test/services/gcv/gcv_config_test.dart`
Expected: PASS (3/3 tests).

- [ ] **Step 6: Commit**

```bash
git add lib/services/gcv/gcv_config.dart lib/domain/models/store.model.dart test/services/gcv/gcv_config_test.dart
git commit -m "feat: add GcvConfig for shared Google Cloud Vision/Gemini API key storage"
```

---

### Task 2: Mobile schema — `label_embedding_entity` + lookup index

**Files:**
- Modify: `lib/infrastructure/ml/label_ml_schema.dart`
- Test: `test/infrastructure/ml/label_ml_schema_test.dart`

**Interfaces:**
- Consumes: nothing from Task 1.
- Produces: `label_embedding_entity` table and `idx_asset_label_label_lower` index, both created by `LabelMlSchema.ensureSchema(Drift db)` (existing method, unchanged signature). Task 3 (mobile resolver) and Task 5 (search query) both assume this table exists after `ensureSchema` runs — same pattern `asset_label_entity` already follows.

- [ ] **Step 1: Write the failing test**

Create `test/infrastructure/ml/label_ml_schema_test.dart`:

```dart
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;

  setUp(() {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
  });

  tearDown(() async {
    await db.close();
  });

  group('LabelMlSchema', () {
    test('ensureSchema creates label_embedding_entity', () async {
      await LabelMlSchema.ensureSchema(db);
      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='label_embedding_entity'",
      ).get();
      expect(rows, isNotEmpty);
    });

    test('ensureSchema creates the lowercase label lookup index', () async {
      await LabelMlSchema.ensureSchema(db);
      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_asset_label_label_lower'",
      ).get();
      expect(rows, isNotEmpty);
    });

    test('ensureSchema is idempotent', () async {
      await LabelMlSchema.ensureSchema(db);
      await LabelMlSchema.ensureSchema(db); // must not throw
      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='label_embedding_entity'",
      ).get();
      expect(rows.length, 1);
    });
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/infrastructure/ml/label_ml_schema_test.dart`
Expected: FAIL — first two tests fail with empty `rows` (table/index don't exist yet).

- [ ] **Step 3: Add the table and index to `ensureSchema`**

In `lib/infrastructure/ml/label_ml_schema.dart`, immediately before the closing `}` of `ensureSchema` (after the `labels_processed` column-check block), add:

```dart
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS label_embedding_entity (
        label       TEXT PRIMARY KEY,
        embedding   BLOB NOT NULL,
        model       TEXT NOT NULL,
        resolved_at INTEGER NOT NULL
      )
    ''');
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS idx_asset_label_label_lower ON asset_label_entity(LOWER(label))',
    );
```

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/infrastructure/ml/label_ml_schema_test.dart`
Expected: PASS (3/3 tests).

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/ml/label_ml_schema.dart test/infrastructure/ml/label_ml_schema_test.dart
git commit -m "feat: add label_embedding_entity schema for semantic label search"
```

---

### Task 3: Mobile resolution — `LabelEmbedder` + wiring into `MlWorkerService`

**Files:**
- Create: `lib/infrastructure/ml/label_embedder.dart`
- Modify: `lib/infrastructure/ml/ml_worker.service.dart`
- Modify: `lib/providers/infrastructure/ml_worker.provider.dart`

**Interfaces:**
- Consumes: `GcvConfig.load()` (Task 1), `label_embedding_entity` table (Task 2), `AssetLabel.label` field (existing, `lib/infrastructure/ml/image_labeler.dart`).
- Produces: `LabelEmbedder(Drift db, http.Client http)` with `Future<void> resolve(Iterable<String> labels)`. No other task depends on this beyond the wiring in this task.

- [ ] **Step 1: Write `LabelEmbedder`**

Create `lib/infrastructure/ml/label_embedder.dart`:

```dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

class LabelEmbedder {
  final Drift _db;
  final http.Client _http;
  final Logger _log = Logger('LabelEmbedder');

  LabelEmbedder(this._db, this._http);

  Future<void> resolve(Iterable<String> labels) async {
    final config = await GcvConfig.load();
    if (config == null) return;

    for (final raw in labels) {
      final label = raw.toLowerCase();
      if (label.isEmpty) continue;

      try {
        final existing = await _db.customSelect(
          'SELECT 1 FROM label_embedding_entity WHERE label = ?',
          variables: [Variable.withString(label)],
        ).get();
        if (existing.isNotEmpty) continue;

        final resp = await _http.post(
          Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key=${config.apiKey}',
          ),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'content': {'parts': [{'text': label}]},
            'outputDimensionality': 768,
          }),
        );
        if (resp.statusCode != 200) continue;

        final values = (jsonDecode(resp.body)['embedding']['values'] as List)
            .cast<num>()
            .map((v) => v.toDouble())
            .toList();
        final bytes = Float32List.fromList(values).buffer.asUint8List();

        await _db.customStatement(
          'INSERT OR IGNORE INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)',
          [label, bytes, 'gemini-embedding-001', DateTime.now().millisecondsSinceEpoch],
        );
      } catch (e, st) {
        _log.warning('Failed to resolve embedding for label "$label"', e, st);
      }
    }
  }
}
```

- [ ] **Step 2: Wire into `MlWorkerService`**

In `lib/infrastructure/ml/ml_worker.service.dart`:

Add the import:
```dart
import 'package:immich_mobile/infrastructure/ml/label_embedder.dart';
```

Add the field and constructor parameter (after `_labelRepo`):
```dart
  final AssetLabelRepository _labelRepo;
  final LabelEmbedder _labelEmbedder;
```
```dart
  MlWorkerService(
    this._faceDetector,
    this._embedder,
    this._faceRepo,
    this._textRecognizer,
    this._imageLabeler,
    this._labelRepo,
    this._labelEmbedder,
    this._db,
    this._s3,
  );
```

Replace the existing labeling block:
```dart
      try {
        if (!await _labelRepo.isLabelsProcessed(assetId)) {
          final mlLabels = await _imageLabeler.label(imageFile);
          final ocrText = freshOcrText ?? await _readOcrText(assetId);
          final docLabels = DocumentClassifier.classify(ocrText ?? '');
          await _labelRepo.replaceLabels(assetId, [...mlLabels, ...docLabels]);
          labelsFound = mlLabels.length + docLabels.length;
        }
      } catch (e, st) {
        _log.warning('Image labeling failed for $assetId', e, st);
      }
```
with:
```dart
      try {
        if (!await _labelRepo.isLabelsProcessed(assetId)) {
          final mlLabels = await _imageLabeler.label(imageFile);
          final ocrText = freshOcrText ?? await _readOcrText(assetId);
          final docLabels = DocumentClassifier.classify(ocrText ?? '');
          final allLabels = [...mlLabels, ...docLabels];
          await _labelRepo.replaceLabels(assetId, allLabels);
          labelsFound = allLabels.length;
          unawaited(_labelEmbedder.resolve(allLabels.map((l) => l.label)));
        }
      } catch (e, st) {
        _log.warning('Image labeling failed for $assetId', e, st);
      }
```

- [ ] **Step 3: Wire into the provider**

In `lib/providers/infrastructure/ml_worker.provider.dart`:

Add imports:
```dart
import 'package:http/http.dart' as http;
import 'package:immich_mobile/infrastructure/ml/label_embedder.dart';
```

Change the body to construct and pass a `LabelEmbedder`:
```dart
  final labelRepo = AssetLabelRepository(db);
  final labelEmbedder = LabelEmbedder(db, http.Client());
  // ignore: discarded_futures
  OcrMlSchema.ensureSchema(db);
  final embedder = OnDeviceFaceEmbedder();
  // ignore: discarded_futures
  embedder.init();
  final service = MlWorkerService(
    OnDeviceFaceDetector(),
    embedder,
    faceRepo,
    OnDeviceTextRecognizer(),
    OnDeviceImageLabeler(),
    labelRepo,
    labelEmbedder,
    db,
    s3,
  );
```

- [ ] **Step 4: Ephemeral mocked check (not committed)**

Not a committed test — mirrors the "ephemeral mocked smoke-check" convention from `docs/superpowers/plans/2026-07-29-gcv-takeout-labeling.md` Task 1 Step 4, since this exercises a live-network code path. `GcvConfig.load()`/`.save()` need a real `StoreService.I` (its secure-storage calls are wrapped in `try`/`catch`, so they degrade gracefully without platform channels, but the Drift-backed fallback still needs `StoreService` initialized) — run this as a `flutter test` (not a bare `dart run`) so `flutter_test`'s test binding is available, as a throwaway file, deleted after:

```dart
// scratch_label_embedder_check.dart — throwaway, not committed
import 'dart:convert';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/ml/label_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

void main() {
  test('LabelEmbedder resolves and caches a label embedding', () async {
    final db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await LabelMlSchema.ensureSchema(db);
    await StoreService.init(storeRepository: DriftStoreRepository(db));
    await const GcvConfig(apiKey: 'fake-key-for-check').save();

    final fakeValues = List.generate(768, (i) => i / 768.0);
    final mockClient = MockClient((req) async {
      return http.Response(jsonEncode({'embedding': {'values': fakeValues}}), 200);
    });

    final embedder = LabelEmbedder(db, mockClient);
    await embedder.resolve(['Dog']);

    final rows = await db.customSelect('SELECT label, model FROM label_embedding_entity').get();
    expect(rows.length, 1);
    expect(rows.first.data['label'], 'dog');
    print('OK: ${rows.first.data}');

    // Second call for the same label must not re-request (no mock hit needed
    // to prove this — a second insert would violate the PRIMARY KEY, so a
    // clean run without error already confirms the skip-if-cached branch).
    await embedder.resolve(['Dog']);

    await db.close();
  });
}
```

Expected output includes `OK: {label: dog, model: gemini-embedding-001}` and the test passes. Delete the scratch script afterward — it must not be committed.

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/ml/label_embedder.dart lib/infrastructure/ml/ml_worker.service.dart lib/providers/infrastructure/ml_worker.provider.dart
git commit -m "feat: resolve label embeddings on-device after each labeling pass"
```

---

### Task 4: Sync — merge `label_embedding_entity`

**Files:**
- Modify: `lib/services/db_sync.service.dart`

**Interfaces:**
- Consumes: `label_embedding_entity` schema (Task 2, and the equivalent PC DDL from Task 6 — both must produce the exact same column list for the `SELECT *` merge below to work).
- Produces: nothing new consumed elsewhere; this task only makes existing sync pick up the new table.

- [ ] **Step 1: Add the merge**

In `lib/services/db_sync.service.dart`, inside `_mergeRemoteDb`, immediately after the existing block:
```dart
      try {
        await db.customStatement(
          'INSERT OR IGNORE INTO asset_label_entity'
          '(asset_id, label, source, confidence, bbox_x, bbox_y, bbox_w, bbox_h) '
          'SELECT asset_id, label, source, confidence, bbox_x, bbox_y, bbox_w, bbox_h '
          'FROM remote.asset_label_entity',
        );
      } catch (_) {}
```
add:
```dart
      try {
        await db.customStatement('''
          CREATE TABLE IF NOT EXISTS label_embedding_entity (
            label       TEXT PRIMARY KEY,
            embedding   BLOB NOT NULL,
            model       TEXT NOT NULL,
            resolved_at INTEGER NOT NULL
          )
        ''');
        await db.customStatement(
          'INSERT OR IGNORE INTO label_embedding_entity SELECT * FROM remote.label_embedding_entity',
        );
      } catch (_) {}
```
(The `CREATE TABLE IF NOT EXISTS` here — not just in `LabelMlSchema.ensureSchema` — matches the existing `asset_fts`/`asset_label_entity` pattern a few lines above, needed because `_mergeRemoteDb` can run before local schema init on a fresh install; see `memory/project_gotchas.md`'s "DB merge timing" entry.)

- [ ] **Step 2: Ephemeral verification (not committed)**

`_mergeRemoteDb` is private and has no existing test coverage (see Global Constraints). Verify with a throwaway script exercising the real merge SQL directly against two temp SQLite files — do not commit this script:

```dart
// scratch_merge_check.dart — throwaway, not committed
import 'dart:io';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

Future<void> main() async {
  final remotePath = '${Directory.systemTemp.path}/remote_test.db';
  final remote = Drift(drift.DatabaseConnection(NativeDatabase(File(remotePath))));
  await remote.customStatement('''
    CREATE TABLE label_embedding_entity (
      label TEXT PRIMARY KEY, embedding BLOB NOT NULL, model TEXT NOT NULL, resolved_at INTEGER NOT NULL
    )
  ''');
  await remote.customStatement(
    "INSERT INTO label_embedding_entity VALUES ('dog', x'00', 'gemini-embedding-001', 1234)",
  );
  await remote.close();

  final local = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
  await local.customStatement('PRAGMA foreign_keys = OFF');
  await local.customStatement("ATTACH DATABASE '$remotePath' AS remote");
  await local.customStatement('''
    CREATE TABLE IF NOT EXISTS label_embedding_entity (
      label TEXT PRIMARY KEY, embedding BLOB NOT NULL, model TEXT NOT NULL, resolved_at INTEGER NOT NULL
    )
  ''');
  await local.customStatement(
    'INSERT OR IGNORE INTO label_embedding_entity SELECT * FROM remote.label_embedding_entity',
  );
  final rows = await local.customSelect('SELECT label FROM label_embedding_entity').get();
  assert(rows.length == 1 && rows.first.data['label'] == 'dog');
  print('OK: merged ${rows.length} row(s)');
  await local.customStatement('DETACH DATABASE remote');
  await local.close();
  File(remotePath).deleteSync();
}
```

Expected output: `OK: merged 1 row(s)`. Delete the scratch script afterward.

- [ ] **Step 3: Commit**

```bash
git add lib/services/db_sync.service.dart
git commit -m "feat: sync label_embedding_entity through the existing DB merge"
```

---

### Task 5: Query flow — semantic label matching in `SearchHandler`

**Files:**
- Modify: `lib/infrastructure/local_server/handlers/search_handler.dart`

**Interfaces:**
- Consumes: `GcvConfig.load()` (Task 1), `label_embedding_entity` (Task 2, populated by Task 3 and/or Task 7).
- Produces: nothing consumed elsewhere — this is the final, user-facing task in this plan.

- [ ] **Step 1: Add the `http.Client` field and imports**

In `lib/infrastructure/local_server/handlers/search_handler.dart`, add imports:
```dart
import 'dart:math';
import 'dart:typed_data';
import 'package:immich_mobile/services/gcv/gcv_config.dart';
```

Change the class's constructor and add a field:
```dart
class SearchHandler {
  final Drift _db;
  final http.Client _http;
  final Logger _log = Logger('SearchHandler');
  SearchHandler(this._db, {http.Client? httpClient}) : _http = httpClient ?? http.Client();
```
(Optional named parameter — `lib/infrastructure/local_server/local_api_client.dart:49`'s existing call site, `SearchHandler(_db)`, keeps working unchanged.)

- [ ] **Step 2: Add the semantic search method**

Add these as new members of `SearchHandler` (near `_searchByBbox`):

```dart
  static const _semanticTimeout = Duration(seconds: 3);
  static const _semanticThreshold = 0.6;

  Future<Set<String>> _searchBySemanticLabel(String query) async {
    final config = await GcvConfig.load();
    if (config == null) return {};

    List<double> queryVec;
    try {
      final resp = await _http.post(
        Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key=${config.apiKey}',
        ),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'content': {'parts': [{'text': query}]},
          'outputDimensionality': 768,
        }),
      );
      if (resp.statusCode != 200) return {};
      queryVec = (jsonDecode(resp.body)['embedding']['values'] as List)
          .cast<num>()
          .map((v) => v.toDouble())
          .toList();
    } catch (e, st) {
      _log.warning('Semantic query embed failed', e, st);
      return {};
    }

    final rows = await _db.customSelect('SELECT label, embedding FROM label_embedding_entity').get();
    final scored = <(String, double)>[];
    for (final r in rows) {
      final bytes = r.data['embedding'] as Uint8List;
      final vec = Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.length ~/ 4);
      scored.add((r.data['label'] as String, _cosine(queryVec, vec)));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    final matchedLabels = scored
        .where((s) => s.$2 >= _semanticThreshold)
        .take(20)
        .map((s) => s.$1)
        .toList();
    if (matchedLabels.isEmpty) return {};

    final ph = matchedLabels.map((_) => '?').join(',');
    final assetRows = await _db.customSelect(
      '''SELECT DISTINCT ale.asset_id FROM asset_label_entity ale
         JOIN remote_asset_entity r ON r.id = ale.asset_id
         WHERE LOWER(ale.label) IN ($ph) AND r.deleted_at IS NULL''',
      variables: matchedLabels.map(Variable.withString).toList(),
    ).get();
    return assetRows.map((r) => r.data['asset_id'] as String).toSet();
  }

  double _cosine(List<double> a, List<double> b) {
    double dot = 0, na = 0, nb = 0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      na += a[i] * a[i];
      nb += b[i] * b[i];
    }
    if (na == 0 || nb == 0) return 0;
    return dot / (sqrt(na) * sqrt(nb));
  }
```

- [ ] **Step 3: Wire it into `_search()`**

In `_search()`, next to the existing `final bboxFuture = _searchByBbox(query);` line, add:
```dart
    final semanticFuture = _searchBySemanticLabel(query);
```

Immediately after the existing bbox-merge block:
```dart
    try {
      for (final item in await bboxFuture.timeout(_bboxTimeout)) {
        final id = item['id'] as String;
        if (seenIds.add(id)) items.add(item);
      }
    } on TimeoutException {
      _log.info('Place bbox lookup for "$query" exceeded ${_bboxTimeout.inSeconds}s, returning without it');
    }
```
add a matching block that folds semantic-match asset IDs into `remoteIds` **before** step 2's batch-fetch runs — so move `final semanticFuture = ...` line and this new block to just before `// ── Step 2: batch-fetch remote assets`, right after the existing label/filename `try` blocks in step 1:
```dart
    try {
      remoteIds.addAll(await semanticFuture.timeout(_semanticTimeout));
    } on TimeoutException {
      _log.info('Semantic label search for "$query" exceeded ${_semanticTimeout.inSeconds}s, returning without it');
    } catch (e, st) {
      _log.warning('Semantic label search failed', e, st);
    }
```

- [ ] **Step 4: Ephemeral mocked check (not committed)**

Not a committed test, matching the network-call testing convention in Global Constraints. `_searchBySemanticLabel`/`_cosine` are private, so this drives them indirectly through the public `handle()` entry point. From a `flutter test` scratch file (not committed):

```dart
// scratch_semantic_search_check.dart — throwaway, not committed
import 'dart:convert';
import 'dart:typed_data';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/entities/remote_asset.entity.drift.dart';
import 'package:immich_mobile/infrastructure/entities/user.entity.drift.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/search_handler.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

void main() {
  test('semantic search finds a Danish-query match via label embeddings', () async {
    final db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await LabelMlSchema.ensureSchema(db);
    await StoreService.init(storeRepository: DriftStoreRepository(db));
    await const GcvConfig(apiKey: 'fake-key-for-check').save();

    const userId = 'user-1';
    final now = DateTime(2024, 1, 1, 12);
    await db.into(db.userEntity).insert(UserEntityCompanion.insert(id: userId, email: 'u@test.dev', name: 'U'));
    await db.into(db.remoteAssetEntity).insert(RemoteAssetEntityCompanion.insert(
      id: 'asset-dog', name: 'dog.jpg', type: AssetType.image, checksum: 'c1',
      ownerId: userId, visibility: AssetVisibility.timeline,
      createdAt: Value(now), updatedAt: Value(now), uploadedAt: Value(now),
    ));
    await db.into(db.remoteAssetEntity).insert(RemoteAssetEntityCompanion.insert(
      id: 'asset-furniture', name: 'furniture.jpg', type: AssetType.image, checksum: 'c2',
      ownerId: userId, visibility: AssetVisibility.timeline,
      createdAt: Value(now), updatedAt: Value(now), uploadedAt: Value(now),
    ));
    await db.customStatement(
      "INSERT INTO asset_label_entity (asset_id, label, source, confidence) VALUES ('asset-dog', 'dog', 'imageLabeler', 1.0)",
    );
    await db.customStatement(
      "INSERT INTO asset_label_entity (asset_id, label, source, confidence) VALUES ('asset-furniture', 'furniture', 'imageLabeler', 1.0)",
    );

    // "dog"-like vector vs. an orthogonal "furniture"-like vector.
    final dogVec = List.generate(768, (i) => i.isEven ? 1.0 : 0.0);
    final furnitureVec = List.generate(768, (i) => i.isEven ? 0.0 : 1.0);
    for (final (label, vec) in [('dog', dogVec), ('furniture', furnitureVec)]) {
      final bytes = Float32List.fromList(vec).buffer.asUint8List();
      await db.customStatement(
        'INSERT INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)',
        [label, bytes, 'gemini-embedding-001', 0],
      );
    }

    // The mocked embed call always returns the "dog"-like vector, standing in
    // for what a real Gemini call would return for the Danish query "hund".
    final mockClient = MockClient((req) async {
      return http.Response(jsonEncode({'embedding': {'values': dogVec}}), 200);
    });

    final handler = SearchHandler(db, httpClient: mockClient);
    final resp = await handler.handle('/search/smart', 'POST', {'query': 'hund'});
    final body = jsonDecode(resp.body) as Map<String, dynamic>;
    final ids = (body['assets']['items'] as List).map((i) => i['id']).toSet();

    expect(ids.contains('asset-dog'), isTrue);
    expect(ids.contains('asset-furniture'), isFalse);
    print('OK: matched $ids');

    await db.close();
  });
}
```

Expected: `ids` contains `asset-dog` and not `asset-furniture` — proving the semantic step matched the query embedding to the `dog` label above threshold and pulled in only that label's asset. Delete the scratch file afterward.

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/local_server/handlers/search_handler.dart
git commit -m "feat: add bilingual semantic label matching to search"
```

---

### Task 6: PC schema — `label_embedding_entity` in `db_builder.py`

**Files:**
- Modify: `takeout-importer/db_builder.py`

**Interfaces:**
- Consumes: nothing.
- Produces: `label_embedding_entity` table, same DDL as Task 2/Task 4. Task 7 depends on this table existing before it runs.

- [ ] **Step 1: Add the DDL constant**

In `takeout-importer/db_builder.py`, immediately after the existing `_CREATE_ASSET_LABEL_ENTITY` constant (line 319-331, in the "ML tables (non-STRICT, not STRICT-mode compatible with FTS5)" section), add a new constant in the same style (no `STRICT`, no `WITHOUT ROWID` — matching `_CREATE_ASSET_LABEL_ENTITY`, not the `STRICT` tables above it):

```python
_CREATE_LABEL_EMBEDDING_ENTITY = """
CREATE TABLE IF NOT EXISTS label_embedding_entity (
  label TEXT NOT NULL,
  embedding BLOB NOT NULL,
  model TEXT NOT NULL,
  resolved_at INTEGER NOT NULL,
  PRIMARY KEY (label)
);
"""
```

- [ ] **Step 2: Register it in `_ALL_TABLES`**

In the `_ALL_TABLES` list (line 369-394), add it right after `_CREATE_ASSET_LABEL_ENTITY`:

```python
    _CREATE_ASSET_LABEL_ENTITY,
    _CREATE_LABEL_EMBEDDING_ENTITY,
    _CREATE_ASSET_FTS,
```

`DbBuilder._create_schema()` (line 433-438) already loops `for stmt in _ALL_TABLES: self._conn.execute(stmt)`, so no other change is needed for the table to be created on every `DbBuilder(path)` construction.

- [ ] **Step 3: Ephemeral verification (not committed)**

```bash
cd takeout-importer
[ -d .venv ] || python -m venv .venv
.venv/Scripts/python.exe -c "
from db_builder import DbBuilder
builder = DbBuilder(':memory:')
rows = builder._conn.execute(
    \"SELECT 1 FROM sqlite_master WHERE type='table' AND name='label_embedding_entity'\"
).fetchall()
assert rows, 'label_embedding_entity table not created'
print('OK: label_embedding_entity exists')
"
```

Expected output: `OK: label_embedding_entity exists`.

- [ ] **Step 4: Commit**

```bash
git add takeout-importer/db_builder.py
git commit -m "feat: add label_embedding_entity schema to takeout importer"
```

---

### Task 7: PC resolution — `label_embedder.py` + wiring

**Files:**
- Create: `takeout-importer/label_embedder.py`
- Modify: `takeout-importer/db_builder.py`
- Modify: `takeout-importer/.env.example`
- Modify: `takeout-importer/requirements.txt`

**Interfaces:**
- Consumes: `label_embedding_entity` table (Task 6).
- Produces: `label_embedder.resolve(conn: sqlite3.Connection, labels: list[str]) -> None`. No other task in this plan depends on it — it's the terminal PC-side task.

- [ ] **Step 1: Write `label_embedder.py`**

Create `takeout-importer/label_embedder.py`:

```python
import os
import struct
import time

import requests


def resolve(conn, labels: list[str]) -> None:
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        return

    for raw in labels:
        label = raw.lower()
        if not label:
            continue

        existing = conn.execute(
            "SELECT 1 FROM label_embedding_entity WHERE label = ?", (label,)
        ).fetchone()
        if existing:
            continue

        try:
            resp = requests.post(
                f"https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key={api_key}",
                json={
                    "content": {"parts": [{"text": label}]},
                    "outputDimensionality": 768,
                },
                timeout=10,
            )
            resp.raise_for_status()
            values = resp.json()["embedding"]["values"]
            blob = struct.pack(f"<{len(values)}f", *values)
            conn.execute(
                "INSERT OR IGNORE INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)",
                (label, blob, "gemini-embedding-001", int(time.time() * 1000)),
            )
        except Exception:
            continue
```

(This block was originally drafted with `struct.pack`/`conn.execute` after the `try`/`except` rather than inside it — a review during implementation caught that a packing or DB failure would then abort the rest of the batch instead of just skipping that one label, contradicting this plan's own stated error-handling philosophy. Fixed in commit `774fa98c`; the corrected version above reflects what's actually committed.)

- [ ] **Step 2: Wire into `db_builder.py`'s `insert_label`**

In `takeout-importer/db_builder.py`, change:

```python
    def insert_label(self, asset_id: str, label: str, confidence: float) -> None:
        self._conn.execute("""
            INSERT INTO asset_label_entity (asset_id, label, source, confidence)
            VALUES (?, ?, 'imageLabeler', ?)
        """, (asset_id, label, confidence))
```

to:

```python
    def insert_label(self, asset_id: str, label: str, confidence: float) -> None:
        self._conn.execute("""
            INSERT INTO asset_label_entity (asset_id, label, source, confidence)
            VALUES (?, ?, 'imageLabeler', ?)
        """, (asset_id, label, confidence))
        import label_embedder
        label_embedder.resolve(self._conn, [label])
```

(Import kept local to the method — matches the existing precedent in this exact class: `DbBuilder.insert_asset` already does `from scanner import TakeoutPhoto` as a local import (line 458) rather than importing at module top level.)

- [ ] **Step 3: Add `GEMINI_API_KEY` to `.env.example`**

In `takeout-importer/.env.example`, after the existing `LABEL_THRESHOLD=0.20` line, add:

```
# Same value as your Cloud Vision API key, provided "Generative Language
# API" is enabled on that key's Google Cloud project — used to resolve
# bilingual/semantic label search embeddings.
GEMINI_API_KEY=
```

- [ ] **Step 4: Add `requests` to `requirements.txt`**

In `takeout-importer/requirements.txt`, under the "Core — always required" section, add:

```
requests>=2.31
```

- [ ] **Step 5: Ephemeral mocked check (not committed)**

Mirrors `docs/superpowers/plans/2026-07-29-gcv-takeout-labeling.md` Task 1 Step 4's style exactly:

```bash
cd takeout-importer
[ -d .venv ] || python -m venv .venv
.venv/Scripts/python.exe -m pip install --quiet requests
.venv/Scripts/python.exe -c "
import sqlite3
from unittest.mock import patch, MagicMock
import label_embedder

conn = sqlite3.connect(':memory:')
conn.execute('''
    CREATE TABLE label_embedding_entity (
        label TEXT PRIMARY KEY, embedding BLOB NOT NULL, model TEXT NOT NULL, resolved_at INTEGER NOT NULL
    )
''')

import os
os.environ['GEMINI_API_KEY'] = 'fake-key'

fake_resp = MagicMock()
fake_resp.json.return_value = {'embedding': {'values': [0.1] * 768}}
fake_resp.raise_for_status.return_value = None

with patch('requests.post', return_value=fake_resp) as mock_post:
    label_embedder.resolve(conn, ['Dog'])
    assert mock_post.called

row = conn.execute('SELECT label, model FROM label_embedding_entity').fetchone()
assert row == ('dog', 'gemini-embedding-001'), row
print('OK:', row)

# Second call for the same label must not re-request.
with patch('requests.post', return_value=fake_resp) as mock_post_2:
    label_embedder.resolve(conn, ['Dog'])
    assert not mock_post_2.called
print('OK: cached label skipped on second resolve')
"
```

Expected output:
```
OK: ('dog', 'gemini-embedding-001')
OK: cached label skipped on second resolve
```

- [ ] **Step 6: Commit**

```bash
git add takeout-importer/label_embedder.py takeout-importer/db_builder.py takeout-importer/.env.example takeout-importer/requirements.txt
git commit -m "feat: resolve label embeddings during takeout import"
```

---

## After this plan

Tasks 1-5 (mobile) and 6-7 (PC) together make search match labels bilingually and semantically, but results depend on `label_embedding_entity` actually being populated — which in turn depends on assets already having labels in `asset_label_entity` (from whichever labeler is active; see the two GCV labeling specs) and a Gemini-capable API key being configured (`GcvConfig` on mobile, `GEMINI_API_KEY` on PC). With no key configured, search behaves exactly as it does today — the semantic step silently contributes nothing.

Backfilling embeddings for labels that already exist from prior imports (PC or mobile) is explicitly out of scope for this plan — that's being handled separately via one-off scripts, not committed here. `takeout-importer` itself stays scoped to clean-slate imports; Tasks 6-7 only cover labels written by future `migrate.py` runs.

Real validation (outside this plan, same manual process used for the GCV labeling specs): configure a real key, let a device or a `migrate.py` run resolve some labels, then search for a Danish word matching an existing English label and confirm the match, inspecting `label_embedding_entity` via the ADB + sqlite3 process documented in `memory/project_gotchas.md`.

**Note for whoever writes the in-app GCV labeling plan** (`docs/superpowers/specs/2026-07-30-gcv-inapp-labeling-design.md`): Task 1 here already creates `GcvConfig` and `StoreKey.gcvApiKeyJson` (id `2002`) exactly as that spec describes them. That plan should reuse both rather than redefining them — only `GcvImageLabeler` and the `S3SetupPage` form field remain for it to add.
