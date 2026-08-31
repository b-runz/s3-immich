# DbSyncService safety Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the remote-DB schema version gate, and make `push()` structurally incapable of replacing the remote DB with a smaller one.

**Architecture:** `_mergeRemoteDb` loses its `PRAGMA remote.user_version` refusal, so every remote DB merges. In exchange, `pull()` stops returning `void` and reports what it actually did plus what the remote claims to hold, and `push()` refuses to upload unless that report proves the local DB is at least as complete as the remote. `.meta/db-status.json` gains an `assetCount` field, written by both the phone and the PC importer, which is what makes the comparison possible without downloading anything.

**Tech Stack:** Dart / Flutter, Drift (SQLite), `mocktail` for test doubles, Python 3 for the PC importer.

**Spec:** `docs/superpowers/specs/2026-08-31-v28-schema-consolidation-design.md` — this plan implements the "Remove the merge gate" and "Push guard" sections only. The schema-consolidation sections are a separate, later plan, and this one must land first: after consolidation the phone stamps `user_version` 28 and pushes 28, so leaving the gate in place would silently block every merge.

## Global Constraints

- Dart formatting is enforced: `mise format` must leave the tree unchanged.
- Analysis is fatal on infos: `dart analyze --fatal-infos` plus `dcm analyze lib --fatal-style --fatal-warnings`, both via `mise analyze`.
- Existing behaviour that must not change: `pull()` still rethrows on failure, still guards against concurrent runs via `_isPulling`, and still advances `StoreKey.dbLastSyncTime` on success.
- The push refusal rule is exact, with no percentage threshold: refuse when the local `remote_asset_entity` count is **strictly less than** the remote `assetCount`. A successful pull-before-push merges every remote row and the merge is purely additive, so `local >= remote` is an invariant on the happy path.
- A missing `assetCount` (status file written by an older tool) must degrade safely, never block all pushes.
- Never use `flutter install`. Build with `flutter build apk --debug` and install with `adb install -r`. ADB lives at `C:\Users\bru\AppData\Local\Android\Sdk\platform-tools\adb.exe`.

---

### Task 1: Remove the merge version gate

**Files:**
- Modify: `lib/services/db_sync.service.dart:21-30` (delete the `_minRemoteSchemaVersion` constant and its doc comment), `lib/services/db_sync.service.dart:190-209` (delete the gate block inside `_mergeRemoteDb`)
- Test: `test/services/db_sync_service_test.dart:440-486` (replace the gate test with its inverse), plus lines `144`, `299`, `401` (drop the now-meaningless `PRAGMA user_version = 30` setup)

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces: `_mergeRemoteDb` merges regardless of the remote DB's `user_version`. No signature changes.

- [ ] **Step 1: Invert the gate test**

Replace the whole test at `test/services/db_sync_service_test.dart:440-486` (the comment block starting `// Regression test for the version-gate finding` through its closing `});`) with this. It is the same fixture, asserting the opposite outcome:

```dart
    // The version gate this replaces silently swallowed merges: a remote DB
    // reporting an old user_version was skipped by a `return`, not a `throw`,
    // so pull() reported success and push() then published a subset over it.
    // See docs/superpowers/specs/2026-08-31-v28-schema-consolidation-design.md.
    // Schema compatibility is now handled operationally (wipe the phone, update
    // S3, pull) rather than by refusing at runtime.
    test('pull merges a remote DB regardless of the user_version it reports', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_any_version_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await remoteDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-any-version', 'a.jpg', 1, 'sum-any', 'owner-1', 0)
      ''');
      // A version that the old gate would have refused outright.
      await remoteDb.customStatement('PRAGMA user_version = 1');
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });

      await localSvc.pull();

      final assets = await localDb.customSelect(
        "SELECT 1 FROM remote_asset_entity WHERE id = 'asset-any-version'",
      ).get();
      expect(assets, isNotEmpty, reason: 'the merge must no longer depend on user_version');

      await localDb.close();
    });
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `flutter test test/services/db_sync_service_test.dart --plain-name "pull merges a remote DB regardless"`

Expected: FAIL. The assertion `expect(assets, isNotEmpty)` fails because the gate at `db_sync.service.dart:202` still returns early for `user_version = 1`.

- [ ] **Step 3: Delete the gate block**

In `lib/services/db_sync.service.dart`, delete lines 190-209 — everything from the comment `// Refuse to merge a stale, pre-redesign remote DB:` through the closing `}` of the `if (remoteSchemaVersion < _minRemoteSchemaVersion) { ... }` block, inclusive, leaving the blank line before the `// Both sides write ISO-8601 text...` comment.

- [ ] **Step 4: Delete the constant**

In the same file, delete lines 21-30: the entire `/// Minimum PRAGMA user_version ...` doc comment and the `static const int _minRemoteSchemaVersion = 30;` line that follows it.

- [ ] **Step 5: Drop the obsolete test setup**

Delete these three now-meaningless lines from `test/services/db_sync_service_test.dart` (they satisfied a gate that no longer exists):

- line 144: `await remoteDb.customStatement('PRAGMA user_version = 30');`
- line 299: `await remoteDb.customStatement('PRAGMA user_version = 30');`
- line 401: `await remoteDb.customStatement('PRAGMA user_version = 30');`

Also delete the stale explanatory comment above the first of them (around line 139) that reads `// PC importer's db_builder.py, so its PRAGMA user_version defaults to ...`. Work bottom-up (401, then 299, then 144) so earlier deletions do not shift the later line numbers.

- [ ] **Step 6: Run the full file to verify it passes**

Run: `flutter test test/services/db_sync_service_test.dart`

Expected: PASS, all tests in the file. The three tests whose `PRAGMA user_version = 30` setup you removed must still pass — they were merging successfully *because* of that line, and now merge because there is no gate at all.

- [ ] **Step 7: Commit**

```bash
git add lib/services/db_sync.service.dart test/services/db_sync_service_test.dart
git commit -m "refactor: drop the remote-DB schema version gate from the merge"
```

---

### Task 2: Report what pull() actually did

**Files:**
- Modify: `lib/services/db_sync.service.dart` — add `PullOutcome` and `PullResult` above `class DbSyncService`, change `pull()`'s signature and its three return points
- Test: `test/services/db_sync_service_test.dart`

**Interfaces:**
- Consumes: Task 1's gate-free `_mergeRemoteDb`.
- Produces:
  - `enum PullOutcome { merged, upToDate, alreadyInProgress, noLocalDb }`
  - `class PullResult` with `final PullOutcome outcome`, `final int? remoteAssetCount`, `final bool remoteStatusFound`, const constructor `PullResult(this.outcome, {this.remoteAssetCount, this.remoteStatusFound = false})`, and `bool get provesLocalIsCurrent`
  - `Future<PullResult> pull()` — was `Future<void> pull()`
  Tasks 3 and 5 depend on all of these names.

- [ ] **Step 1: Write the failing tests**

Add this group to `test/services/db_sync_service_test.dart`, inside the existing `group('DbSyncService', () { ... })`:

```dart
    test('pull reports upToDate and the remote assetCount when nothing changed', () async {
      final sameTime = DateTime.utc(2024, 1, 5, 12);
      await Store.put(StoreKey.dbLastSyncTime, sameTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${sameTime.millisecondsSinceEpoch},"assetCount":7075}',
      );
      when(() => s3.getObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

      final result = await svc.pull();

      expect(result.outcome, PullOutcome.upToDate);
      expect(result.remoteAssetCount, 7075);
      expect(result.remoteStatusFound, isTrue);
      expect(result.provesLocalIsCurrent, isTrue);
    });

    test('pull reports a null assetCount when the status file predates the field', () async {
      final sameTime = DateTime.utc(2024, 1, 5, 12);
      await Store.put(StoreKey.dbLastSyncTime, sameTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${sameTime.millisecondsSinceEpoch}}');
      when(() => s3.getObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

      final result = await svc.pull();

      expect(result.outcome, PullOutcome.upToDate);
      expect(result.remoteAssetCount, isNull);
      expect(result.remoteStatusFound, isTrue);
    });

    test('pull reports remoteStatusFound false when there is no status file at all', () async {
      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));

      final result = await svc.pull();

      expect(result.remoteStatusFound, isFalse);
      expect(result.remoteAssetCount, isNull);
      // This service instance has no Drift db attached, so there was nothing to
      // merge into — distinct from a merge that ran.
      expect(result.outcome, PullOutcome.noLocalDb);
    });

    test('pull reports merged when it downloaded and merged a remote db', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_outcome_merged_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });

      final result = await localSvc.pull();

      expect(result.outcome, PullOutcome.merged);
      expect(result.provesLocalIsCurrent, isTrue);
    });
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/services/db_sync_service_test.dart --plain-name "pull reports"`

Expected: FAIL at compile time — `PullOutcome` is undefined and `pull()` returns `void`, so `result.outcome` does not resolve.

- [ ] **Step 3: Add the result types**

In `lib/services/db_sync.service.dart`, immediately above `class DbSyncService {`, add:

```dart
/// What [DbSyncService.pull] actually did, so [DbSyncService.push] can decide
/// whether the local DB is safe to publish over the remote one.
///
/// The distinction exists because a pull can complete successfully without
/// having merged anything, which is exactly how an empty DB once replaced a
/// 7,075-asset remote: the old schema-version gate refused by returning, not
/// throwing, so `push()` could not tell the difference.
enum PullOutcome {
  /// The remote DB was downloaded and merged into the local DB.
  merged,

  /// The remote was not newer than the last local sync, so nothing was
  /// downloaded. The local DB already contains everything the remote had.
  upToDate,

  /// Another pull was already running; this call did nothing and the local
  /// DB's completeness is unknown to this caller.
  alreadyInProgress,

  /// This service has no local Drift DB attached, so there was nothing to merge
  /// into. Only reachable in tests — [DbSyncService.register] always supplies
  /// one.
  noLocalDb,
}

/// The outcome of a [DbSyncService.pull], plus what the remote status file
/// claimed, so a caller can compare without a second network round trip.
class PullResult {
  final PullOutcome outcome;

  /// `assetCount` from `.meta/db-status.json`, or null when the status file was
  /// missing, unparseable, or written by a tool that predates the field.
  final int? remoteAssetCount;

  /// Whether a status file was fetched and parsed at all. Distinguishes "the
  /// remote has no status file yet" (a fresh bucket) from "the status file
  /// exists but carries no assetCount" (an older writer).
  final bool remoteStatusFound;

  const PullResult(
    this.outcome, {
    this.remoteAssetCount,
    this.remoteStatusFound = false,
  });

  /// True when this pull established that the local DB holds everything the
  /// remote holds. False when the pull did not run to a conclusion.
  bool get provesLocalIsCurrent =>
      outcome == PullOutcome.merged ||
      outcome == PullOutcome.upToDate ||
      outcome == PullOutcome.noLocalDb;
}
```

- [ ] **Step 4: Change pull() to return it**

In `lib/services/db_sync.service.dart`, change the signature at line 115 from `Future<void> pull() async {` to `Future<PullResult> pull() async {`, then update each return point:

The concurrency guard (was `return;`):

```dart
    if (_isPulling) {
      _log.info('pull() skipped — already in progress');
      return const PullResult(PullOutcome.alreadyInProgress);
    }
```

Capture the two new values where the status file is parsed. Replace the body of the status `try` block so it reads:

```dart
      DateTime? remoteModified;
      int? remoteAssetCount;
      bool remoteStatusFound = false;
      try {
        final statusBytes = await _s3Service.getObject(_statusKey);
        final statusJson = utf8.decode(statusBytes is Uint8List
            ? statusBytes
            : Uint8List.fromList(statusBytes));
        final decoded = jsonDecode(statusJson) as Map<String, dynamic>;
        remoteStatusFound = true;
        final ms = decoded['lastModified'];
        if (ms is int) {
          remoteModified = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
        }
        final count = decoded['assetCount'];
        if (count is int) {
          remoteAssetCount = count;
        }
        _log.info('remote lastModified=$remoteModified assetCount=$remoteAssetCount '
            'lastSyncTime=$lastSyncTime');
      } catch (e) {
        _log.warning('status fetch failed', e);
      }
```

The up-to-date branch:

```dart
        await _rehydrateMissingFaceVectors();
        return PullResult(
          PullOutcome.upToDate,
          remoteAssetCount: remoteAssetCount,
          remoteStatusFound: remoteStatusFound,
        );
```

And the tail of the successful path, replacing the final `await Store.put(StoreKey.dbLastSyncTime, ...)` line with:

```dart
      bool merged = false;
      _log.info('downloading $_remoteKey …');
      if (_db != null) {
        final tempPath = '$_dbPath.remote_tmp';
        await _s3Service.downloadAndDecompress(_remoteKey, tempPath);
        _log.info('download complete, merging …');
        await _mergeRemoteDb(tempPath);
        await File(tempPath).delete();
        _log.info('merge complete');
        merged = true;
      }
      final newSyncTime = remoteModified ?? DateTime.now().toUtc();
      await Store.put(StoreKey.dbLastSyncTime, newSyncTime.toIso8601String());
      return PullResult(
        merged ? PullOutcome.merged : PullOutcome.noLocalDb,
        remoteAssetCount: remoteAssetCount,
        remoteStatusFound: remoteStatusFound,
      );
```

Note the `bool merged = false;` declaration replaces nothing — insert it just before the existing `_log.info('downloading $_remoteKey …');` line. Leave the `catch`/`rethrow` and the `finally` block untouched: `pull()` still throws on real failure.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `flutter test test/services/db_sync_service_test.dart`

Expected: PASS, whole file. `push()` still calls `await pull();` and simply ignores the returned value, so no other call site needs changing yet.

- [ ] **Step 6: Commit**

```bash
git add lib/services/db_sync.service.dart test/services/db_sync_service_test.dart
git commit -m "feat: pull() reports its outcome and the remote asset count"
```

---

### Task 3: Abort the push when pull-before-push fails

**Files:**
- Modify: `lib/services/db_sync.service.dart:83-96` (the `push()` preamble)
- Test: `test/services/db_sync_service_test.dart`

**Interfaces:**
- Consumes: `PullResult`, `PullOutcome`, `provesLocalIsCurrent` from Task 2.
- Produces: `push()` returns without uploading when the pull threw or reported `alreadyInProgress`. No signature change.

- [ ] **Step 1: Write the failing tests**

Add to the same group:

```dart
    test('push refuses to upload when pull-before-push throws', () async {
      // downloadAndDecompress throwing makes pull() rethrow, which is the
      // network-blip case: before this guard, push() logged a warning and
      // uploaded anyway, publishing a DB that had merged nothing.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.downloadAndDecompress(any(), any())).thenThrow(Exception('connection reset'));
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
      verifyNever(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')));
    });

    test('push still uploads on the normal path', () async {
      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await svc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
    });
```

- [ ] **Step 2: Run the tests to verify the first fails**

Run: `flutter test test/services/db_sync_service_test.dart --plain-name "push refuses to upload when pull-before-push throws"`

Expected: FAIL — `verifyNever(uploadFileGzipped)` fails because `push()` currently catches the exception, logs `pull-before-push failed`, and continues to the upload.

- [ ] **Step 3: Make the failure fatal to the push**

In `lib/services/db_sync.service.dart`, replace the `push()` preamble (lines 84-90) with:

```dart
    _log.info('push() started');
    // Pull first so the local DB is a superset of the remote, then refuse to
    // upload if that did not actually happen. The refusal is the point: a pull
    // that throws leaves the local DB an unknown subset, and uploading it
    // anyway is how an empty DB replaced 7,075 assets on 2026-08-31.
    final PullResult pullResult;
    try {
      pullResult = await pull();
    } catch (e, st) {
      _log.severe('push() aborted — pull-before-push failed, refusing to upload', e, st);
      return;
    }
    if (!pullResult.provesLocalIsCurrent) {
      _log.severe('push() aborted — pull-before-push did not complete '
          '(${pullResult.outcome.name}), refusing to upload');
      return;
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/services/db_sync_service_test.dart`

Expected: PASS, whole file. Note the pre-existing test `push uploads the gzip-compressed db to the remote key and writes a status file` still passes: its `getObject` stub throws, but that exception is caught *inside* `pull()`, so `pull()` returns normally with `PullOutcome.noLocalDb`, which `provesLocalIsCurrent` accepts.

- [ ] **Step 5: Commit**

```bash
git add lib/services/db_sync.service.dart test/services/db_sync_service_test.dart
git commit -m "fix: abort push() when pull-before-push does not complete"
```

---

### Task 4: Publish assetCount in db-status.json

**Files:**
- Modify: `lib/services/db_sync.service.dart` — add a `_localAssetCount()` helper, use it when building the status JSON in `push()`
- Test: `test/services/db_sync_service_test.dart`

**Interfaces:**
- Consumes: Task 3's `push()`.
- Produces: `Future<int?> _localAssetCount()` — row count of the local `remote_asset_entity`, or null when `_db` is null. Task 5 depends on this helper. `.meta/db-status.json` now carries `{"lastModified":<ms>,"assetCount":<n>}`.

- [ ] **Step 1: Write the failing test**

```dart
    test('push writes the local asset count into the status file', () async {
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      for (final id in ['a1', 'a2', 'a3']) {
        await localDb.customStatement('''
          INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
          VALUES ('$id', '$id.jpg', 1, 'sum-$id', 'owner-1', 0)
        ''');
      }
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      // No status file, so pull() falls through to the download branch. Seed an
      // empty-but-valid remote db there so the merge completes and push()
      // proceeds to write the status file we are asserting on.
      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      final captured = verify(
        () => s3.putObject('.meta/db-status.json', captureAny(), contentType: 'application/json'),
      ).captured.single as Uint8List;
      final decoded = jsonDecode(utf8.decode(captured)) as Map<String, dynamic>;
      expect(decoded['assetCount'], 3);
      expect(decoded['lastModified'], isA<int>());
    });
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `flutter test test/services/db_sync_service_test.dart --plain-name "push writes the local asset count"`

Expected: FAIL — `expect(decoded['assetCount'], 3)` gets `null`, because `push()` still writes only `{"lastModified":$ms}`.

- [ ] **Step 3: Add the count helper**

In `lib/services/db_sync.service.dart`, add as a private method of `DbSyncService`, directly above `Future<void> push()`:

```dart
  /// Row count of the local `remote_asset_entity`, or null when this service
  /// has no Drift DB attached (test-only — [register] always supplies one).
  Future<int?> _localAssetCount() async {
    final db = _db;
    if (db == null) return null;
    try {
      final rows = await db.customSelect('SELECT COUNT(*) AS c FROM remote_asset_entity').get();
      return rows.isEmpty ? 0 : (rows.first.data['c'] as int? ?? 0);
    } catch (e, st) {
      _log.warning('could not count local remote_asset_entity rows', e, st);
      return null;
    }
  }
```

- [ ] **Step 4: Write the count into the status file**

In `push()`, replace the status-file `try` block body (lines 102-108 of the original, the `final ms = ...` through the `putObject` call) with:

```dart
      final ms = now.millisecondsSinceEpoch;
      final localCount = await _localAssetCount();
      // assetCount lets another device's push() compare without downloading the
      // DB. Omitted rather than guessed when the count is unavailable; readers
      // treat a missing field as unknown.
      final statusJson = utf8.encode(localCount == null
          ? '{"lastModified":$ms}'
          : '{"lastModified":$ms,"assetCount":$localCount}');
      await _s3Service.putObject(
        _statusKey,
        Uint8List.fromList(statusJson),
        contentType: 'application/json',
      );
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `flutter test test/services/db_sync_service_test.dart`

Expected: PASS, whole file.

- [ ] **Step 6: Commit**

```bash
git add lib/services/db_sync.service.dart test/services/db_sync_service_test.dart
git commit -m "feat: publish assetCount in .meta/db-status.json"
```

---

### Task 5: Refuse to shrink the remote DB

**Files:**
- Modify: `lib/services/db_sync.service.dart` — add the count comparison to `push()` between the pull guard and the upload
- Test: `test/services/db_sync_service_test.dart`

**Interfaces:**
- Consumes: `PullResult.remoteAssetCount` and `PullResult.remoteStatusFound` (Task 2), `_localAssetCount()` (Task 4), the pull guard (Task 3).
- Produces: `push()` returns without uploading when the local count is below the remote's. No signature change. This is the last task in the Dart half.

- [ ] **Step 1: Write the failing tests**

```dart
    test('push refuses to upload when the local DB holds fewer assets than the remote', () async {
      // The exact 2026-08-31 wipe: a freshly installed app whose pull reported
      // success but merged nothing, about to publish its empty DB.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${syncTime.millisecondsSinceEpoch},"assetCount":7075}',
      );
      when(() => s3.getObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
    });

    test('push uploads when the local count matches the remote count', () async {
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await localDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('a1', 'a1.jpg', 1, 'sum-a1', 'owner-1', 0)
      ''');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${syncTime.millisecondsSinceEpoch},"assetCount":1}',
      );
      when(() => s3.getObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
    });

    test('push refuses an empty local DB when a remote status file exists without assetCount', () async {
      // Older writer: no assetCount to compare against, but a status file
      // proves a remote DB exists, so an empty local DB must not replace it.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${syncTime.millisecondsSinceEpoch}}');
      when(() => s3.getObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
    });

    test('push allows an empty local DB when the bucket has no status file at all', () async {
      // Bootstrapping a fresh bucket: nothing to overwrite, so nothing to guard.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
    });
```

- [ ] **Step 2: Run the tests to verify the refusals fail**

Run: `flutter test test/services/db_sync_service_test.dart --plain-name "push refuses"`

Expected: FAIL on both refusal tests — `verifyNever(uploadFileGzipped)` fails because `push()` has no count comparison yet. The two "allows/uploads" tests should already pass.

- [ ] **Step 3: Add the comparison**

In `push()`, insert directly after the `if (!pullResult.provesLocalIsCurrent) { ... }` block from Task 3 and before the upload `try`:

```dart
    // Refuse to publish a DB smaller than what is already on S3. A successful
    // pull-before-push merges every remote row and the merge is additive, so
    // local >= remote is an invariant here; a violation means the merge did not
    // do what it claimed. No percentage threshold — the invariant is exact.
    final localCount = await _localAssetCount();
    if (localCount != null) {
      final remoteCount = pullResult.remoteAssetCount;
      if (remoteCount != null && localCount < remoteCount) {
        _log.severe('push() aborted — local remote_asset_entity count $localCount is below '
            'the remote assetCount $remoteCount; refusing to shrink $_remoteKey');
        return;
      }
      // No assetCount to compare against (status file written by an older
      // tool): fall back to refusing an empty local DB, but only when a status
      // file exists at all — a bucket with none is being bootstrapped.
      if (remoteCount == null && pullResult.remoteStatusFound && localCount == 0) {
        _log.severe('push() aborted — local DB has no assets and the remote status file '
            'carries no assetCount to compare against; refusing to overwrite $_remoteKey');
        return;
      }
    }
```

- [ ] **Step 4: Run the whole file to verify it passes**

Run: `flutter test test/services/db_sync_service_test.dart`

Expected: PASS, all tests.

- [ ] **Step 5: Run the full suite and the linters**

Run: `flutter test` then `mise analyze` then `mise format`

Expected: full suite green (was 1041 passing / 1 skipped before this plan, plus the tests added here); `dart analyze --fatal-infos` and `dcm analyze` clean; `dart format --set-exit-if-changed` reports no changes.

- [ ] **Step 6: Commit**

```bash
git add lib/services/db_sync.service.dart test/services/db_sync_service_test.dart
git commit -m "feat: refuse a push that would shrink the remote DB"
```

---

### Task 6: PC importer publishes assetCount

**Files:**
- Modify: `takeout-importer/db_builder.py` (add a `status_payload` helper), `takeout-importer/migrate.py:321-322` (use it)
- Test: `takeout-importer/tests/test_db_builder.py`

**Interfaces:**
- Consumes: the `db-status.json` format from Task 4.
- Produces: `db_builder.status_payload(asset_count: int | None = None, now_ms: int | None = None) -> bytes` — UTF-8 JSON bytes with `lastModified` and, when `asset_count` is not None, `assetCount`.

- [ ] **Step 1: Write the failing test**

The file is `unittest`-style (a `unittest.TestCase` subclass, with an
`if __name__ == "__main__": unittest.main()` guard at the end). Add a new test class
**immediately before that guard**, and extend the module's import line
`from db_builder import DbBuilder, iso8601_from_epoch_ms` to also import `json` at the top
alongside the existing `import os` / `import re` / `import sys` block:

```python
class StatusPayloadTest(unittest.TestCase):
    def test_includes_asset_count_when_known(self):
        payload = json.loads(status_payload(asset_count=7075, now_ms=1788164967329))
        self.assertEqual(payload, {"lastModified": 1788164967329, "assetCount": 7075})

    def test_omits_asset_count_when_unknown(self):
        # Omitted, not zero: the phone treats a missing assetCount as unknown
        # and falls back to refusing an empty push, whereas an explicit 0 would
        # read as "the remote legitimately holds nothing" and let one through.
        payload = json.loads(status_payload(now_ms=1788164967329))
        self.assertEqual(payload, {"lastModified": 1788164967329})
        self.assertNotIn("assetCount", payload)

    def test_defaults_last_modified_to_now(self):
        before = int(time.time() * 1000)
        payload = json.loads(status_payload(asset_count=1))
        after = int(time.time() * 1000)
        self.assertGreaterEqual(payload["lastModified"], before)
        self.assertLessEqual(payload["lastModified"], after)
```

That needs three additions to the module's imports: `import json`, `import time`, and
`status_payload` on the `from db_builder import ...` line, which becomes:

```python
from db_builder import DbBuilder, iso8601_from_epoch_ms, status_payload
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd takeout-importer && python tests/test_db_builder.py StatusPayloadTest -v`

Expected: FAIL with `ImportError: cannot import name 'status_payload' from 'db_builder'`.

(The test file inserts the importer directory on `sys.path` itself and has a `unittest.main()`
guard, so running it as a script works without pytest being installed. `python` — not
`python3` — is the interpreter on this machine.)

- [ ] **Step 3: Add the helper**

In `takeout-importer/db_builder.py`, add near `set_schema_version` (which is the other "metadata about the built DB" helper, so it belongs beside it):

```python
def status_payload(asset_count: int | None = None, now_ms: int | None = None) -> bytes:
    """Builds the .meta/db-status.json body.

    `assetCount` lets the phone's DbSyncService.push() refuse to replace the
    remote DB with a smaller one without downloading it first. It is omitted
    rather than defaulted to 0 when unknown: the phone reads a missing field as
    "unknown" and falls back to refusing an empty push, while an explicit 0
    would read as "the remote legitimately holds nothing" and let one through.
    """
    import json
    import time

    payload: dict[str, int] = {
        "lastModified": int(time.time() * 1000) if now_ms is None else now_ms,
    }
    if asset_count is not None:
        payload["assetCount"] = asset_count
    return json.dumps(payload).encode()
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd takeout-importer && python tests/test_db_builder.py StatusPayloadTest -v`

Expected: PASS, 3 tests.

- [ ] **Step 5: Use it in the importer**

In `takeout-importer/migrate.py`, replace line 321:

```python
    status = _json.dumps({"lastModified": int(time.time() * 1000)}).encode()
```

with:

```python
    status = status_payload(asset_count=len(asset_list))
```

and extend the existing import on line 34 so it reads:

```python
from db_builder import DbBuilder, album_id_for, insert_ocr_text, status_payload
```

`asset_list` is already in scope — the very next `print` after this block uses `len(asset_list)`.

- [ ] **Step 6: Run the importer test suite**

Run: `cd takeout-importer && python tests/test_db_builder.py -v` then
`python tests/test_face_sidecar.py -v`

Expected: PASS, all tests in both files. If `_json` or `time` becomes unused in `migrate.py` as a result, leave them — both are used elsewhere in the file; verify with `grep -n "_json\.\|time\." migrate.py` before removing anything.

- [ ] **Step 7: Commit**

```bash
git add takeout-importer/db_builder.py takeout-importer/migrate.py takeout-importer/tests/test_db_builder.py
git commit -m "feat: importer publishes assetCount in db-status.json"
```

---

### Task 7: Stop the importer claiming a version nobody reads

**Files:**
- Modify: `takeout-importer/db_builder.py:431-440` (`set_schema_version`'s default and doc comment), `takeout-importer/db_builder.py:477` (the call site)
- Test: `takeout-importer/tests/test_db_builder.py:82-93` (rewrite the test that asserts 30)

**Interfaces:**
- Consumes: Task 1's removal of the gate — nothing reads `PRAGMA user_version` any more.
- Produces: `set_schema_version(conn, version: int = 28)`. Generated DBs report 28, matching Drift's `schemaVersion`, so the two authorities that write this field stop disagreeing.

- [ ] **Step 1: Rewrite the version test**

Replace the whole test at `takeout-importer/tests/test_db_builder.py:82-93` — the method
`test_schema_version_bumped_for_the_breaking_scan_tracking_format_change` including its six-line
comment — with:

```python
    def test_schema_version_matches_the_phones_drift_schema_version(self):
        # The importer and the phone both stamp PRAGMA user_version, and they
        # used to disagree: Drift wrote 28 (its own schemaVersion) while this
        # builder wrote 30 (a separate "wire format" counter). Nothing reads the
        # field any more — the phone's merge gate that did was removed — so the
        # two writers now agree on one number instead of drifting apart again.
        # See docs/superpowers/specs/2026-08-31-v28-schema-consolidation-design.md.
        db = DbBuilder(":memory:")
        version = db.conn().execute("PRAGMA user_version").fetchone()[0]
        self.assertEqual(version, 28)
        db.close()
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd takeout-importer && python tests/test_db_builder.py DbBuilderFaceSchemaTest.test_schema_version_matches_the_phones_drift_schema_version -v`

Expected: FAIL with `AssertionError: 30 != 28`.

- [ ] **Step 3: Change the default and the call site**

In `takeout-importer/db_builder.py`, replace the `set_schema_version` signature and its entire
docstring (lines 431-440) with:

```python
def set_schema_version(conn: sqlite3.Connection, version: int = 28) -> None:
    """Stamps the generated DB's PRAGMA user_version to match the phone's Drift
    schemaVersion.

    Nothing reads this value. It used to be a coordinated handshake: the phone's
    DbSyncService refused to merge a remote DB reporting less than its own
    minimum, so this counter had to be bumped on every phone-incompatible format
    change. That gate was removed on 2026-08-31 — it refused by returning rather
    than throwing, so a refusal looked like a successful pull and let push()
    publish an empty DB over 7,075 assets. Schema compatibility is now handled
    operationally: wipe the phone, update S3, pull. The field is kept only so a
    generated file is self-describing; keep it equal to Drift's schemaVersion.
    """
    conn.execute(f"PRAGMA user_version = {version}")
```

Then update the call site at line 477 from `set_schema_version(self._conn, 30)` to
`set_schema_version(self._conn)` — letting the default apply, so there is one place holding
the number instead of two.

- [ ] **Step 4: Run the importer tests to verify they pass**

Run: `cd takeout-importer && python tests/test_db_builder.py -v` then
`python tests/test_face_sidecar.py -v`

Expected: PASS, all tests in both files.

- [ ] **Step 5: Commit**

```bash
git add takeout-importer/db_builder.py takeout-importer/tests/test_db_builder.py
git commit -m "refactor: importer stamps user_version 28 to match Drift"
```

---

## Verification on the device

Not a task — do this after Task 6, before considering the plan done.

- [ ] Build and install: `flutter build apk --debug` then
      `C:\Users\bru\AppData\Local\Android\Sdk\platform-tools\adb.exe install -r build/app/outputs/flutter-apk/app-debug.apk`.
      Never `flutter install` — it has reinstalled a stale cached APK and wiped app data before.
- [ ] Watch the log through a continuous capture, not periodic dumps (this device's
      logcat ring buffer evicts within seconds):
      `adb logcat -G 16M`, then `adb logcat -s flutter -v time` to a file.
- [ ] Confirm a normal sync still pushes: expect `push() started` followed by no
      `push() aborted` line, and check that `.meta/db-status.json` now contains
      `assetCount` (currently 7075).
- [ ] Confirm the guard fires. With the app's data intact, this cannot be triggered
      safely on the real bucket — rely on the Task 5 unit tests for the refusal paths
      rather than manufacturing an empty DB against live S3.

## Notes for the executor

- `~/spare-source/s3-test/restore_phone_backup.py` also writes `.meta/db-status.json` and is
  outside this repo. It writes no `assetCount`, which now means "unknown" — safe by design, but
  after a restore with that script the next phone push will refuse if the local DB is empty.
  That is the intended behaviour. Mention it to the user rather than editing that file.
- The current `.meta/db-status.json` in the bucket carries no `assetCount`. The first phone push
  after this lands will add it.
