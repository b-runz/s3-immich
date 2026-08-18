# ML Background Diagnostic Logging Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add persistent, long-retention logging around `MlWorkerService`'s per-asset drain loop and the background worker's teardown sequence, so real on-device usage over the next couple of weeks can confirm or refute the suspected cause of missing face/OCR/label data on photos added since 2026-08-08 (a fire-and-forget ML drain racing the background isolate's teardown).

**Architecture:** No behavior changes. Three independent, additive changes: (1) raise the log DB's retention cap so weeks of history survive the existing per-launch truncation, (2) add INFO-level start/finish log lines around each asset processed by `MlWorkerService._drain()` (today only failures are logged, so a clean run and a killed run currently look identical), (3) log the ML worker's queue length at the moment the background worker begins teardown, guarded so it never creates a queue that wasn't already in use.

**Tech Stack:** Dart/Flutter, `package:logging` (`Logger`), Riverpod (`hooks_riverpod` 2.6.1), Drift (existing `immich_logs.sqlite` via `LogRepository`/`DriftLogger`), `flutter_test` + `mocktail` for tests.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-08-18-ml-background-diagnostic-logging-design.md`.
- Logging only — no `await`/timeout added around the ML drain, no reordering of face/OCR/label relative to upload, no new database table or logging sink.
- Reuse the existing `Logger('MlWorkerService')` and `Logger('BackgroundWorkerBgService')` instances already present in each class — do not create new loggers.
- `MlWorkerService.queue` is `@visibleForTesting`; production code (the background worker) must not read it directly (triggers `invalid_use_of_visible_for_testing_member`). Add a plain getter for production use instead.

---

### Task 1: Raise log retention limit

**Files:**
- Modify: `lib/constants/constants.dart:6`
- Test: `test/domain/services/log_service_test.dart` (existing test, no changes needed — verify it still passes)

**Interfaces:**
- Consumes: nothing new.
- Produces: `kLogTruncateLimit` (existing `int` constant), now `20000` instead of `2000`. Consumed unchanged by `lib/domain/services/log.service.dart:60` (`await logRepository.truncate(limit: kLogTruncateLimit)`).

- [ ] **Step 1: Confirm the existing retention test still targets the constant (not a hardcoded number)**

Read `test/domain/services/log_service_test.dart:56-59`:
```dart
test('Truncates the existing logs on init', () {
  final limit = verify(() => mockLogRepo.truncate(limit: captureAny(named: 'limit'))).captured.firstOrNull as int?;
  expect(limit, kLogTruncateLimit);
});
```
This already asserts against the constant symbolically, so changing the constant's value cannot break this test — no test edit required. This step is just confirming that before touching the constant.

- [ ] **Step 2: Change the constant**

In `lib/constants/constants.dart`, change:
```dart
const int kLogTruncateLimit = 2000;
```
to:
```dart
const int kLogTruncateLimit = 20000;
```

- [ ] **Step 3: Run the existing log service test to confirm nothing broke**

Run: `flutter test test/domain/services/log_service_test.dart`
Expected: PASS (all existing tests, including "Truncates the existing logs on init").

- [ ] **Step 4: Commit**

```bash
git add lib/constants/constants.dart
git commit -m "chore: raise log retention to ~2 weeks for ML diagnostic logging"
```

---

### Task 2: Add start/finish logging and a public queue-length getter to MlWorkerService

**Files:**
- Modify: `lib/infrastructure/ml/ml_worker.service.dart:88-222` (the `_drain()` method and the `queue` field declaration around line 52)
- Test: `test/infrastructure/ml/ml_worker_service_test.dart`

**Interfaces:**
- Consumes: `Logger('MlWorkerService')` (already a field: `_log`, `ml_worker.service.dart:49`), `_progressController.add(...)` (existing, unchanged).
- Produces: `MlWorkerService.queueLength` (new `int` getter, not `@visibleForTesting` — safe to read from production code). Log messages (exact text asserted by tests below):
  - `'ML drain: processing $assetId ($remaining left in queue)'` — emitted once per iteration, right after the item is dequeued.
  - `'ML drain: finished $assetId (file missing, no results)'` — emitted on the missing-local-file path.
  - `'ML drain: finished $assetId (faces=$facesFound ocrChars=$ocrChars labels=$labelsFound)'` — emitted on the normal-processing path.

- [ ] **Step 1: Write the failing tests**

Add to `test/infrastructure/ml/ml_worker_service_test.dart` (add the `logging` import at the top: `import 'package:logging/logging.dart';`, alongside the existing imports):

```dart
test('logs a start and finish line for a missing-file pass', () async {
  final asset = await ctx.newLocalAsset(checksum: 'log-missing');
  final missingFile = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}.jpg');

  final records = <LogRecord>[];
  final sub = Logger('MlWorkerService').onRecord.listen(records.add);
  addTearDown(sub.cancel);

  sut.enqueue(asset.id, missingFile);
  await sut.start();
  await Future.doWhile(() async {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    return sut.queue.isNotEmpty;
  });

  final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
  expect(infoMessages, contains('ML drain: processing ${asset.id} (0 left in queue)'));
  expect(infoMessages, contains('ML drain: finished ${asset.id} (file missing, no results)'));
  expect(sut.queueLength, 0);
});

test('logs a start and finish line with result counts for a normal pass', () async {
  final asset = await ctx.newLocalAsset(checksum: 'log-normal');
  final tempDir = await Directory.systemTemp.createTemp('ml_worker_log_test');
  addTearDown(() => tempDir.delete(recursive: true));
  final file = File('${tempDir.path}/photo.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF]);

  when(() => textRecognizer.recognize(any())).thenAnswer((_) async => 'hello world');
  when(() => imageLabeler.label(any())).thenAnswer((_) async => []);
  when(() => labelEmbedder.resolve(any())).thenAnswer((_) async {});

  final records = <LogRecord>[];
  final sub = Logger('MlWorkerService').onRecord.listen(records.add);
  addTearDown(sub.cancel);

  sut.enqueue(asset.id, file);
  await sut.start();
  await Future.doWhile(() async {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    return sut.queue.isNotEmpty;
  });

  final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
  expect(infoMessages, contains('ML drain: processing ${asset.id} (0 left in queue)'));
  expect(infoMessages, contains('ML drain: finished ${asset.id} (faces=0 ocrChars=11 labels=0)'));
  expect(sut.queueLength, 0);
});
```

Note: `asset.id` in both tests resolves via `AssetFaceMlRepository.getRemoteIdForLocal` to `null` (no matching `remote_asset_entity` row was created), so the face-detection block is skipped internally and `facesFound` stays `0` — this is why the expected message hardcodes `faces=0`. `'hello world'.length == 11`, matching the hardcoded `ocrChars=11`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `flutter test test/infrastructure/ml/ml_worker_service_test.dart`
Expected: FAIL — both new tests fail (no matching log messages found, since `_drain()` doesn't emit them yet); likely also a compile error on `sut.queueLength` since that getter doesn't exist yet.

- [ ] **Step 3: Add the `queueLength` getter**

In `lib/infrastructure/ml/ml_worker.service.dart`, near the existing `queue` field (around line 52):
```dart
  @visibleForTesting
  final List<(String assetId, File imageFile)> queue = [];
```
add directly below it:
```dart

  /// Safe to read from production code (unlike [queue], which is
  /// test-only) — used by the background worker to log how many items are
  /// still pending when it begins tearing down.
  int get queueLength => queue.length;
```

- [ ] **Step 4: Add the logging calls in `_drain()`**

In `lib/infrastructure/ml/ml_worker.service.dart`, inside `_drain()`:

Right after the line `final (assetId, imageFile) = queue.removeAt(0);` (around line 90), add:
```dart
      _log.info('ML drain: processing $assetId (${queue.length} left in queue)');
```

In the missing-file branch, right after the existing `_progressController.add(MlProgress(assetId: assetId, facesFound: 0, labelsFound: 0, ocrChars: 0));` line and before `continue;` (around line 116-117), add:
```dart
        _log.info('ML drain: finished $assetId (file missing, no results)');
```

At the end of the normal path, right after the existing:
```dart
      _progressController.add(MlProgress(
        assetId: assetId,
        facesFound: facesFound,
        labelsFound: labelsFound,
        ocrChars: ocrChars,
      ));
```
add:
```dart
      _log.info('ML drain: finished $assetId (faces=$facesFound ocrChars=$ocrChars labels=$labelsFound)');
```

- [ ] **Step 5: Run tests to verify they pass**

Run: `flutter test test/infrastructure/ml/ml_worker_service_test.dart`
Expected: PASS — all three tests (the pre-existing one plus the two new ones).

- [ ] **Step 6: Commit**

```bash
git add lib/infrastructure/ml/ml_worker.service.dart test/infrastructure/ml/ml_worker_service_test.dart
git commit -m "feat: log start/finish of each MlWorkerService drain iteration"
```

---

### Task 3: Log ML worker queue length at background-worker cleanup

**Files:**
- Modify: `lib/domain/services/background_worker.service.dart` (`_handleCleanup()`, currently lines 182-219, plus its imports)

**Interfaces:**
- Consumes: `MlWorkerService.queueLength` (from Task 2), `mlWorkerServiceProvider` (`lib/providers/infrastructure/ml_worker.provider.dart`), `ProviderContainer.exists` (Riverpod 2.6.1 API — confirmed available via `hooks_riverpod: ^2.6.1` in `pubspec.yaml`).
- Produces: log line `'ML worker queue length at cleanup: $mlQueueLength'`, only emitted when the provider was already constructed this cycle.

**No automated test for this task.** `BackgroundWorkerBgService` has no existing test file — its constructor calls `BackgroundWorkerBgHostApi()` (a Pigeon-generated host API requiring a live platform channel) and `BackgroundWorkerFlutterApi.setUp(this)`, and there's no existing mock/harness for either. Building one from scratch is out of scope for a two-line diagnostic addition to a class with zero prior coverage — verify by code review (Step 1 below) and by real on-device log capture after deployment (Step 3 below), which is the actual point of this change.

- [ ] **Step 1: Add the import and the guarded log line**

In `lib/domain/services/background_worker.service.dart`, add to the imports (alphabetical with the existing `providers/` imports, near `background_sync.provider.dart`):
```dart
import 'package:immich_mobile/providers/infrastructure/ml_worker.provider.dart';
```

In `_handleCleanup()`, the method currently reads:
```dart
  Future<void> _handleCleanup() async {
    // If ref is null, it means the service was never initialized properly
    if (_isCleanedUp || _ref == null) {
      return;
    }

    try {
      _isCleanedUp = true;
      final backgroundSyncManager = _ref?.read(backgroundSyncProvider);
      final nativeSyncApi = _ref?.read(nativeSyncApiProvider);

      _logger.info("Cleaning up background worker");
```
Change the body inside the `try` block to:
```dart
    try {
      _isCleanedUp = true;

      if (_ref?.exists(mlWorkerServiceProvider) ?? false) {
        final mlQueueLength = _ref?.read(mlWorkerServiceProvider).queueLength;
        _logger.info("ML worker queue length at cleanup: $mlQueueLength");
      }

      final backgroundSyncManager = _ref?.read(backgroundSyncProvider);
      final nativeSyncApi = _ref?.read(nativeSyncApiProvider);

      _logger.info("Cleaning up background worker");
```
(Everything after `_logger.info("Cleaning up background worker");` is unchanged.)

The `exists` guard matters: if no candidates were uploaded this cycle, `foreground_upload.service.dart` never touched `mlWorkerServiceProvider`, so reading it now would lazily construct a fresh `MlWorkerService` (spinning up the face-embedder model) just to report a trivially-empty queue — wasted work and a misleading `0` on a cycle where ML was never in scope.

- [ ] **Step 2: Run static analysis to confirm no lint/type errors**

Run: `flutter analyze lib/domain/services/background_worker.service.dart lib/infrastructure/ml/ml_worker.service.dart`
Expected: no new warnings (in particular, no `invalid_use_of_visible_for_testing_member` — that's exactly what the `queueLength` getter from Task 2 avoids).

- [ ] **Step 3: Commit**

```bash
git add lib/domain/services/background_worker.service.dart
git commit -m "feat: log ML worker queue length when background worker tears down"
```

- [ ] **Step 4: Deploy and observe on the real device**

Build and install: `flutter build apk --debug` then `adb install -r build/app/outputs/flutter-apk/app-debug.apk` (the `-r` flag preserves app data — do not use plain `flutter install`, which has previously reinstalled a stale cached APK or wiped app data via an uninstall+reinstall).

After at least one real background upload cycle has run (check `adb logcat -s flutter` or wait for the next scheduled cycle — cycles have been observed roughly hourly in this app's logs), pull both DBs the same way used to diagnose this issue:
```bash
adb exec-out "run-as app.alextran.immich.debug cat /data/data/app.alextran.immich.debug/app_flutter/immich_logs.sqlite" > /tmp/immich_logs.sqlite
```
Then query for the new lines:
```bash
sqlite3 /tmp/immich_logs.sqlite "SELECT created_at, logger, message FROM logger_messages WHERE message LIKE 'ML drain:%' OR message LIKE 'ML worker queue length%' ORDER BY id;"
```
Confirm every `'ML drain: processing X'` line has a matching `'ML drain: finished X'` line, and note whether `'ML worker queue length at cleanup'` is ever non-zero — this is the direct evidence needed to confirm or refute the hypothesis in `docs/superpowers/specs/2026-08-18-ml-background-diagnostic-logging-design.md` before scoping the follow-up fix.

---

## Self-Review Notes

- **Spec coverage:** Retention bump (spec §1) → Task 1. Success/finish logging in `_drain()` (spec §2) → Task 2. Queue-length-at-cleanup logging with the `exists` guard (spec §3) → Task 3. Non-goals (no reordering, no await/timeout, no new table) are respected — none of the three tasks touch upload ordering or add synchronization.
- **Placeholder scan:** no TBD/TODO; the "no automated test" note in Task 3 states the concrete reason and gives a concrete manual-verification procedure rather than skipping verification.
- **Type consistency:** `queueLength` (Task 2) is the exact name consumed in Task 3; `mlWorkerServiceProvider` (Task 3) matches the existing provider name in `lib/providers/infrastructure/ml_worker.provider.dart:15`; log message formats in Task 2's implementation steps match exactly what Task 2's tests assert.
