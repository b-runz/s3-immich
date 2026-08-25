# DB Sync Diagnostic Logging Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give `DbSyncService.push()`/`pull()` a persistent, queryable log trail (matching the rest of the app's `Logger`-based diagnostics) instead of `print()` statements that vanish once the app isn't attached to a debugger — so a future device-log pull can show *why* the S3 `db.gz` snapshot goes stale, instead of leaving it a mystery.

**Architecture:** One file, `lib/services/db_sync.service.dart`. Task 1 converts every existing `print('[DbSync] ...')` call (all inside `pull()`, `_mergeRemoteDb()`, `_rehydrateMissingFaceVectors()`) to a `Logger('DbSyncService')` call at the matching severity — a mechanical, behavior-preserving swap. Task 2 adds logging to `push()`, which currently has *no* logging at all, and — while doing so — wraps its previously-unguarded `_s3Service.uploadFileGzipped(...)` call in a try/catch that logs the failure and returns early, preserving today's actual behavior (no `dbLastSyncTime` update on a failed upload) but making that failure visible instead of silently swallowed by an uncaught `unawaited()` error at the call site.

**Tech Stack:** Dart/Flutter, `package:logging` (`Logger`), `flutter_test` + `mocktail` for tests.

**Spec:** none — classified as a Bounded task during brainstorming (a well-scoped diagnostic-logging change to an existing, fully-readable flow) and approved in-chat rather than via a separate design doc. This plan is the durable record of that approved design.

## Global Constraints

- Diagnostic logging only. The only actual behavior change is turning the *currently-unguarded* `uploadFileGzipped(...)` call in `push()` into a guarded one that logs-and-returns on failure — which preserves today's real behavior (no `dbLastSyncTime` update on failure) rather than changing it; today that failure just propagates as an uncaught async error from `push()`'s `unawaited()` call site instead.
- Do not add retry logic, throttling/debouncing of `push()`, or any change to *when* `push()`/`pull()` are called (`foreground_upload.service.dart:369`, `background_sync.dart:166`, `s3_setup.page.dart:102` all stay untouched).
- Do not change `_mergeRemoteDb()`'s or `_rehydrateMissingFaceVectors()`'s merge logic — only the logging calls inside their existing `catch`/informational branches.
- Reuse the existing `package:logging` `Logger` class, matching the pattern already used elsewhere in this codebase (e.g. `Logger('MlWorkerService')`, `Logger('BackgroundWorkerBgService')`) — one `Logger('DbSyncService')` field, no new logging plumbing.
- Drop the redundant `[DbSync] ` message prefix when converting — the persisted log's `logger` column already records `'DbSyncService'`, matching how other services in this codebase don't echo their own class name inside the message text.

---

### Task 1: Convert `pull()`/`_mergeRemoteDb()`/`_rehydrateMissingFaceVectors()`'s `print()` calls to `Logger`

**Files:**
- Modify: `lib/services/db_sync.service.dart` (add `Logger` import + field; convert 15 `print()` call sites across `pull()` (lines 64-115), `_mergeRemoteDb()` (lines 144-153, 271-325), and `_rehydrateMissingFaceVectors()` (lines 371-376) — see exact before/after below)
- Test: `test/services/db_sync_service_test.dart` (add one smoke test)

**Interfaces:**
- Consumes: nothing new.
- Produces: `DbSyncService._log` (a `Logger('DbSyncService')` field), consumed by Task 2.

- [ ] **Step 1: Write the failing test**

Add to `test/services/db_sync_service_test.dart`, inside the `group('DbSyncService', ...)` block (add the import `import 'package:logging/logging.dart';` alongside the existing imports at the top of the file):

```dart
    test('pull logs its start and completion so a real device shows why a sync did or did not happen', () async {
      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));

      await svc.pull();

      final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
      expect(infoMessages, contains('pull() started, configured=true'));
      expect(infoMessages, contains('pull() finished'));
    });
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `flutter test test/services/db_sync_service_test.dart -n "pull logs its start"`
Expected: FAIL — no log records are emitted yet, since `pull()` still uses `print()` (no `Logger` exists on `DbSyncService`), so the `infoMessages` list is empty and both `contains(...)` assertions fail.

- [ ] **Step 3: Add the `Logger` field**

In `lib/services/db_sync.service.dart`, add the import (alphabetically, after the existing `drift` import):

```dart
import 'package:logging/logging.dart';
```

Add the field directly below the existing `_isPulling` field (around line 32):

```dart
  bool _isPulling = false;
  final Logger _log = Logger('DbSyncService');
```

- [ ] **Step 4: Convert every `print()` call in `pull()`**

Replace `pull()`'s body (currently lines 63-117) — every `print(...)` becomes a `_log` call at the noted level, with the `[DbSync] ` prefix dropped and the same interpolated content:

```dart
  Future<void> pull() async {
    if (_isPulling) {
      _log.info('pull() skipped — already in progress');
      return;
    }
    _isPulling = true;
    _log.info('pull() started, configured=${_s3Service.isConfigured}');
    try {
      final lastSyncStr = Store.tryGet(StoreKey.dbLastSyncTime);
      final lastSyncTime = lastSyncStr != null ? DateTime.parse(lastSyncStr) : null;

      DateTime? remoteModified;
      try {
        final statusBytes = await _s3Service.getObject(_statusKey);
        final statusJson = utf8.decode(statusBytes is Uint8List
            ? statusBytes
            : Uint8List.fromList(statusBytes));
        final decoded = jsonDecode(statusJson) as Map<String, dynamic>;
        final ms = decoded['lastModified'];
        if (ms is int) {
          remoteModified = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
        }
        _log.info('remote lastModified=$remoteModified lastSyncTime=$lastSyncTime');
      } catch (e) {
        _log.warning('status fetch failed', e);
      }

      if (remoteModified != null &&
          lastSyncTime != null &&
          !remoteModified.isAfter(lastSyncTime)) {
        _log.info('already up-to-date, skipping download');
        // A prior pull()/push() may have advanced dbLastSyncTime even though
        // the face-vector rehydration failed transiently (e.g. a network
        // blip) — retry it independently of the download gate, since it's a
        // cheap, purely-local-DB-driven check with no remote DB involved.
        await _rehydrateMissingFaceVectors();
        return;
      }

      _log.info('downloading $_remoteKey …');
      if (_db != null) {
        final tempPath = '$_dbPath.remote_tmp';
        await _s3Service.downloadAndDecompress(_remoteKey, tempPath);
        _log.info('download complete, merging …');
        await _mergeRemoteDb(tempPath);
        await File(tempPath).delete();
        _log.info('merge complete');
      }
      final newSyncTime = remoteModified ?? DateTime.now().toUtc();
      await Store.put(StoreKey.dbLastSyncTime, newSyncTime.toIso8601String());
    } catch (e, st) {
      _log.severe('pull() FAILED', e, st);
      rethrow;
    } finally {
      _isPulling = false;
      _log.info('pull() finished');
    }
  }
```

- [ ] **Step 5: Convert every `print()` call in `_mergeRemoteDb()`**

In `lib/services/db_sync.service.dart`, `_mergeRemoteDb()`:

Replace (around line 143-146):
```dart
      } catch (e, st) {
        print('[DbSync] failed to read remote DB schema version, skipping merge: $e\n$st');
        return;
      }
```
with:
```dart
      } catch (e, st) {
        _log.warning('failed to read remote DB schema version, skipping merge', e, st);
        return;
      }
```

Replace (around line 147-153):
```dart
      if (remoteSchemaVersion < _minRemoteSchemaVersion) {
        print(
          '[DbSync] remote DB schema version $remoteSchemaVersion is older than the minimum '
          'required $_minRemoteSchemaVersion (pre scan-tracking-simplification format) — '
          'skipping merge',
        );
        return;
      }
```
with:
```dart
      if (remoteSchemaVersion < _minRemoteSchemaVersion) {
        _log.info(
          'remote DB schema version $remoteSchemaVersion is older than the minimum '
          'required $_minRemoteSchemaVersion (pre scan-tracking-simplification format) — '
          'skipping merge',
        );
        return;
      }
```

Replace (around line 270-272):
```dart
      } catch (e, st) {
        print('[DbSync] label merge block failed: $e\n$st');
      }
```
with:
```dart
      } catch (e, st) {
        _log.warning('label merge block failed', e, st);
      }
```

Replace (around line 285-287):
```dart
      } catch (e, st) {
        print('[DbSync] label embedding merge block failed: $e\n$st');
      }
```
with:
```dart
      } catch (e, st) {
        _log.warning('label embedding merge block failed', e, st);
      }
```

Replace (around line 310-312):
```dart
      } catch (e, st) {
        print('[DbSync] face merge block failed: $e\n$st');
      }
```
with:
```dart
      } catch (e, st) {
        _log.warning('face merge block failed', e, st);
      }
```

Replace (around line 323-325):
```dart
      } catch (e, st) {
        print('[DbSync] scan-presence merge block failed: $e\n$st');
      }
```
with:
```dart
      } catch (e, st) {
        _log.warning('scan-presence merge block failed', e, st);
      }
```

- [ ] **Step 6: Convert every `print()` call in `_rehydrateMissingFaceVectors()`**

Replace (around line 370-372):
```dart
        } catch (e) {
          print('[DbSync] face sidecar rehydration failed for $assetId: $e');
        }
```
with:
```dart
        } catch (e) {
          _log.warning('face sidecar rehydration failed for $assetId', e);
        }
```

Replace (around line 374-376):
```dart
    } catch (e, st) {
      print('[DbSync] face vector rehydration failed: $e\n$st');
    }
```
with:
```dart
    } catch (e, st) {
      _log.warning('face vector rehydration failed', e, st);
    }
```

- [ ] **Step 7: Run the test to verify it passes**

Run: `flutter test test/services/db_sync_service_test.dart`
Expected: PASS — all existing tests (unaffected by this conversion) plus the new smoke test.

- [ ] **Step 8: Commit**

```bash
git add lib/services/db_sync.service.dart test/services/db_sync_service_test.dart
git commit -m "feat: convert DbSyncService's print() diagnostics to a persisted Logger"
```

---

### Task 2: Add logging to `push()`, including a guarded, logged upload failure

**Files:**
- Modify: `lib/services/db_sync.service.dart` (`push()`, currently lines 42-61)
- Test: `test/services/db_sync_service_test.dart`

**Interfaces:**
- Consumes: `DbSyncService._log` (from Task 1).
- Produces: nothing new consumed elsewhere — this is the last piece of the plan.

- [ ] **Step 1: Write the failing tests**

Add to `test/services/db_sync_service_test.dart`, inside the `group('DbSyncService', ...)` block, near the existing `'push uploads the gzip-compressed db...'` test:

```dart
    test('push logs and stops before writing the status file when the gzip upload itself fails', () async {
      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.uploadFileGzipped(any(), any())).thenThrow(Exception('connection reset'));

      await svc.push();

      // push()'s *own* dbLastSyncTime write (right after a successful upload)
      // must not run — but note the internal `await pull();` call above it
      // writes dbLastSyncTime unconditionally on its own success path (see
      // db_sync.service.dart's pull(), which does so even with no `db` set),
      // so this test cannot assert dbLastSyncTime stayed null. The reliable
      // signal that push() stopped where it should is that it never reaches
      // the status-file write, which only happens after a successful upload.
      verifyNever(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')));

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(severeMessages, contains('push() failed to upload db.gz'));
    });

    test('push logs a warning and still proceeds when the pull-before-push step fails', () async {
      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      // An unparseable stored sync time makes pull()'s own DateTime.parse
      // throw, which is not caught internally and propagates out of pull() —
      // that's what push()'s own catch (e, st) around `await pull();` (Step 3
      // below) is there to catch. (A malformed-JSON *status* object would not
      // work for this test: pull()'s inner try/catch around the status fetch
      // only logs a warning and continues — it doesn't rethrow — so pull()
      // would complete normally rather than throwing.)
      await Store.put(StoreKey.dbLastSyncTime, 'not-a-valid-timestamp');
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(
        () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
      ).thenAnswer((_) async {});

      await svc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);

      final warnings = records.where((r) => r.level == Level.WARNING).map((r) => r.message).toList();
      expect(warnings, contains('pull-before-push failed'));
    });

    test('push logs a completion line on the happy path', () async {
      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(
        () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
      ).thenAnswer((_) async {});

      await svc.push();

      final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
      expect(infoMessages, contains('push() started'));
      expect(infoMessages.any((m) => m.startsWith('push() completed, dbLastSyncTime=')), isTrue);
    });
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/services/db_sync_service_test.dart -n "push logs"`
Expected: FAIL — every `records`-based assertion fails (empty lists, since `push()` has no logging at all yet). The first test fails even more fundamentally today: `push()` currently has no guard around `uploadFileGzipped`, so the thrown exception propagates straight out of `push()`, uncaught by the test's `await svc.push();` — the test fails with an uncaught exception rather than reaching its assertions at all. That failure mode is itself expected at this RED stage.

- [ ] **Step 3: Rewrite `push()`**

Replace `push()`'s current body (lines 42-61) with:

```dart
  Future<void> push() async {
    _log.info('push() started');
    // Always merge remote rows first so we never overwrite S3 with a subset.
    try {
      await pull();
    } catch (e, st) {
      _log.warning('pull-before-push failed', e, st);
    }
    try {
      await _s3Service.uploadFileGzipped(_remoteKey, _dbPath);
    } catch (e, st) {
      _log.severe('push() failed to upload db.gz', e, st);
      return;
    }
    final now = DateTime.now().toUtc();
    await Store.put(StoreKey.dbLastSyncTime, now.toIso8601String());
    // Write locale-independent status file so pull() on any locale can compare
    // timestamps without relying on the minio Last-Modified DateFormat parser.
    try {
      final ms = now.millisecondsSinceEpoch;
      final statusJson = utf8.encode('{"lastModified":$ms}');
      await _s3Service.putObject(
        _statusKey,
        Uint8List.fromList(statusJson),
        contentType: 'application/json',
      );
    } catch (e, st) {
      _log.warning('push() status file write failed (db.gz itself uploaded OK)', e, st);
    }
    _log.info('push() completed, dbLastSyncTime=$now');
  }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/services/db_sync_service_test.dart`
Expected: PASS — the full file (existing tests plus all new ones from Task 1 and Task 2).

- [ ] **Step 5: Run static analysis**

Run: `flutter analyze lib/services/db_sync.service.dart`
Expected: no new warnings.

- [ ] **Step 6: Commit**

```bash
git add lib/services/db_sync.service.dart test/services/db_sync_service_test.dart
git commit -m "feat: log push() failures instead of letting them fail silently"
```

- [ ] **Step 7: Deploy and observe on the real device**

Build and install: `flutter build apk --debug` then `adb install -r build/app/outputs/flutter-apk/app-debug.apk` (the `-r` flag preserves app data).

After at least one more asset upload cycle has run, pull the log DB:
```bash
adb exec-out "run-as app.alextran.immich.debug cat /data/data/app.alextran.immich.debug/app_flutter/immich_logs.sqlite" > /tmp/immich_logs_dbsync_verify.sqlite
```
Then query for the new lines:
```bash
sqlite3 /tmp/immich_logs_dbsync_verify.sqlite "SELECT created_at, level, logger, message FROM logger_messages WHERE logger = 'DbSyncService' ORDER BY id;"
```
Confirm every `push() started` line either reaches `push() completed, dbLastSyncTime=...` or is followed by a `SEVERE`/`WARNING` line explaining exactly why it didn't — this is the direct evidence needed to resolve the mystery: whether the stale `db.gz` traces back to a real upload failure (S3 flakiness — look for `push() failed to upload db.gz` with the underlying error), or to the push never running to completion at all (an isolate teardown killing it mid-flight — look for a `push() started` with no matching `completed`/`failed` line before the next session's logs begin, the same "started with no finished" signature used earlier in this investigation for the ML drain).

---

## Self-Review Notes

- **Coverage of the approved design:** "Convert pull()'s existing print() calls" → Task 1. "Add new logging to push()'s own steps" + "wrap uploadFileGzipped in try/catch, log-and-return on failure, preserving today's no-update-on-failure behavior" → Task 2. "Drop the redundant [DbSync] prefix" → applied in every replacement in both tasks. Global Constraints (no retry/throttling changes, no call-site changes, no merge-logic changes) — neither task touches those areas.
- **Placeholder scan:** no TBD/TODO, no described-but-not-shown steps.
- **Type consistency:** `_log` (`Logger('DbSyncService')`, added in Task 1) is used identically in Task 2's rewritten `push()` — same field, no re-declaration. Both tasks' new tests subscribe to `Logger('DbSyncService').onRecord`, matching the exact logger name the field uses.
