# ML Drain Bounded Wait Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the Android/iOS background worker actually wait for queued ML work (face/OCR/label detection) to finish before tearing down, bounded by whatever time is left of the backup phase's own already-granted budget — so a background cycle has a real chance to complete at least some processing instead of always being killed within seconds of starting.

**Architecture:** Two tasks. Task 1 adds `MlWorkerService.awaitIdle()`, a small poll on the existing `_running` flag that completes once the drain loop has fully exited. Task 2 adds a private `BackgroundWorkerBgService._awaitMlDrain(...)` that computes the backup phase's remaining time budget and calls `awaitIdle()` bounded by it, wired in right after `backupFuture` resolves in `_backgroundLoop()`.

**Tech Stack:** Dart/Flutter, Riverpod (`hooks_riverpod` 2.6.1), `flutter_test` + `mocktail` for tests.

**Spec:** `docs/superpowers/specs/2026-08-22-ml-drain-bounded-wait-design.md`

## Global Constraints

- FIFO ordering of `MlWorkerService.queue` is untouched — no reordering, no prioritization of newer assets.
- The sweep added in the prior round (`BackgroundWorkerBgService._sweepUnscannedMlAssets()`, called via `unawaited(...)`) is untouched.
- `_handleCleanup()` itself is untouched — same close/dispose sequence, same existing `ML worker queue length at cleanup` log line.
- When `backupTimeout` is `null` (no budget info from native side), skip the wait entirely — do not default to some fixed cap.
- No retry-limiting/backoff for permanently-failing assets — out of scope, a separate follow-up.

---

### Task 1: Add `MlWorkerService.awaitIdle()`

**Files:**
- Modify: `lib/infrastructure/ml/ml_worker.service.dart` (add a method near `start()`/`stop()`, around line 96)
- Test: `test/infrastructure/ml/ml_worker_service_test.dart`

**Interfaces:**
- Consumes: `MlWorkerService._running` (existing private field, already used by `start()`/`_drain()`/`stop()`), `MlWorkerService.queue` (existing `@visibleForTesting` field).
- Produces: `MlWorkerService.awaitIdle() → Future<void>`, a public (not `@visibleForTesting` — this is production API, consumed by Task 2) method that completes once the drain loop has fully exited (queue empty, nothing mid-flight) or immediately if nothing is running. Consumed by Task 2.

- [ ] **Step 1: Write the failing tests**

Add to `test/infrastructure/ml/ml_worker_service_test.dart`, alongside the existing tests (e.g. after the `'pauses between queue items...'` test):

```dart
  test('awaitIdle completes immediately when nothing is running', () async {
    await sut.awaitIdle().timeout(const Duration(seconds: 1));
  });

  test('awaitIdle blocks until the drain loop has fully finished, not just until the queue looks momentarily empty', () async {
    final asset1 = await ctx.newLocalAsset(checksum: 'idle-1');
    final asset2 = await ctx.newLocalAsset(checksum: 'idle-2');
    final missingFile1 = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}_1.jpg');
    final missingFile2 = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}_2.jpg');

    sut.enqueue(asset1.id, missingFile1);
    sut.enqueue(asset2.id, missingFile2);
    await sut.start();

    final sw = Stopwatch()..start();
    await sut.awaitIdle().timeout(const Duration(seconds: 5));

    // Two queued items means at least one yieldInterval pause happens
    // between them before the drain loop exits — a broken awaitIdle()
    // that returned immediately (without actually polling _running)
    // would complete in near-zero time and fail this bound.
    expect(sw.elapsed, greaterThanOrEqualTo(MlWorkerService.yieldInterval));
    expect(sut.queue, isEmpty);
  });
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `flutter test test/infrastructure/ml/ml_worker_service_test.dart`
Expected: FAIL — compile error, `awaitIdle` is not defined on `MlWorkerService` yet.

- [ ] **Step 3: Add the method**

In `lib/infrastructure/ml/ml_worker.service.dart`, directly below the existing `stop()` method (around line 98):

```dart

  /// Completes once the drain loop has fully finished processing (queue
  /// empty, nothing mid-flight) or immediately if nothing is running.
  /// Used by the background worker to wait for outstanding ML work before
  /// tearing down, bounded by its own caller-supplied timeout.
  Future<void> awaitIdle() async {
    while (_running) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
  }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/infrastructure/ml/ml_worker_service_test.dart`
Expected: PASS — all tests, including the two new ones.

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/ml/ml_worker.service.dart test/infrastructure/ml/ml_worker_service_test.dart
git commit -m "feat: add MlWorkerService.awaitIdle() for bounded background-worker waits"
```

---

### Task 2: Bound the background worker's teardown on the ML drain's remaining budget

**Files:**
- Modify: `lib/domain/services/background_worker.service.dart` (`_backgroundLoop()`, plus a new private method)

**Interfaces:**
- Consumes: `MlWorkerService.awaitIdle()` (from Task 1), `MlWorkerService.queueLength` (existing getter), `mlWorkerServiceProvider` (existing, already imported), `_ref?.exists(...)` (existing Riverpod API, already used in `_handleCleanup()`).
- Produces: nothing new consumed elsewhere — this is the last piece of the plan.

**No automated test for this task**, same reason as the sweep wiring in the prior round: `BackgroundWorkerBgService`'s constructor needs a live platform channel with no existing test harness. The logic worth testing (`awaitIdle()`) is already covered by Task 1. Verified by code review, `flutter analyze`, and on-device log capture.

- [ ] **Step 1: Track backup-phase elapsed time and call the new wait**

In `lib/domain/services/background_worker.service.dart`, `_backgroundLoop()` currently reads (around lines 168-182):

```dart
      final backupFuture = _handleBackup();
      Timer? cancelTimer;
      if (backupTimeout != null) {
        cancelTimer = Timer(backupTimeout, () {
          if (!_cancellationToken.isCompleted) {
            _logger.warning("$debugLabel timed out after ${backupTimeout.inMinutes}m, cancelling backup");
            _cancellationToken.complete();
          }
        });
      }
      try {
        await backupFuture;
      } finally {
        cancelTimer?.cancel();
      }
```

Change to:

```dart
      final backupFuture = _handleBackup();
      final backupSw = Stopwatch()..start();
      Timer? cancelTimer;
      if (backupTimeout != null) {
        cancelTimer = Timer(backupTimeout, () {
          if (!_cancellationToken.isCompleted) {
            _logger.warning("$debugLabel timed out after ${backupTimeout.inMinutes}m, cancelling backup");
            _cancellationToken.complete();
          }
        });
      }
      try {
        await backupFuture;
      } finally {
        cancelTimer?.cancel();
      }

      await _awaitMlDrain(backupTimeout: backupTimeout, backupElapsed: backupSw.elapsed);
```

(`backupSw` starts alongside `backupFuture` so it measures the same "since backup started" reference point that `cancelTimer`'s `backupTimeout` already uses — not time since cycle start.)

- [ ] **Step 2: Add the `_awaitMlDrain` method**

In `lib/domain/services/background_worker.service.dart`, add a new method just above `_backgroundLoop`:

```dart
  Future<void> _awaitMlDrain({required Duration? backupTimeout, required Duration backupElapsed}) async {
    if (backupTimeout == null) {
      return;
    }
    final remaining = backupTimeout - backupElapsed;
    if (remaining <= Duration.zero) {
      return;
    }
    if (!(_ref?.exists(mlWorkerServiceProvider) ?? false)) {
      return;
    }
    final mlWorker = _ref!.read(mlWorkerServiceProvider);
    _logger.info('Waiting up to ${remaining.inSeconds}s for ML drain to catch up');
    final waitSw = Stopwatch()..start();
    await mlWorker.awaitIdle().timeout(remaining, onTimeout: () {});
    _logger.info(
      mlWorker.queueLength == 0
          ? 'ML drain caught up after ${waitSw.elapsed.inSeconds}s'
          : 'ML drain wait timed out after ${waitSw.elapsed.inSeconds}s (${mlWorker.queueLength} still queued)',
    );
  }
```

This mirrors the existing `_ref?.exists(mlWorkerServiceProvider)` guard already used in `_handleCleanup()` (don't lazily construct `MlWorkerService`, which spins up the face embedder model, just to wait on a provider nothing touched this cycle).

- [ ] **Step 3: Run static analysis**

Run: `flutter analyze lib/domain/services/background_worker.service.dart`
Expected: no new warnings.

- [ ] **Step 4: Run the full test suite for this file and its neighbors**

Run: `flutter test test/domain/services/background_worker_service_test.dart test/infrastructure/ml/local_photo_watcher_service_test.dart test/infrastructure/ml/ml_worker_service_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/domain/services/background_worker.service.dart
git commit -m "feat: bound background-worker teardown on the ML drain's remaining budget"
```

- [ ] **Step 6: Deploy and observe on the real device**

Build and install: `flutter build apk --debug` then `adb install -r build/app/outputs/flutter-apk/app-debug.apk` (the `-r` flag preserves app data).

After at least one background upload cycle has run, pull the log DB:
```bash
adb exec-out "run-as app.alextran.immich.debug cat /data/data/app.alextran.immich.debug/app_flutter/immich_logs.sqlite" > /tmp/immich_logs_verify.sqlite
```
Then query for the new lines alongside the existing ML/sweep markers:
```bash
sqlite3 /tmp/immich_logs_verify.sqlite "SELECT created_at, logger, message FROM logger_messages WHERE message LIKE 'Waiting up to%' OR message LIKE 'ML drain caught up%' OR message LIKE 'ML drain wait timed out%' OR message LIKE 'ML drain:%' OR message LIKE 'ML worker queue length%' OR message LIKE 'Unscanned sweep:%' ORDER BY id;"
```
Confirm: a `Waiting up to Xs for ML drain to catch up` line appears near the end of each cycle's upload phase; at least one `ML drain: finished` line now appears bracketed within that same cycle (something that did not happen in any cycle observed before this change); and `ML worker queue length at cleanup` trends toward 0 across consecutive cycles rather than staying flat.

---

## Self-Review Notes

- **Spec coverage:** `MlWorkerService.awaitIdle()` (spec §1) → Task 1. The bounded wait in `_backgroundLoop()`, including the backup-phase-relative elapsed tracking and the `exists()` guard (spec §2) → Task 2. Non-goals (no FIFO reordering, no `backupTimeout`/`hashTimeout` computation change, no minimum wait when `backupTimeout` is null, no retry-limiting) — none of the two tasks touch those areas; Task 2's `_awaitMlDrain` explicitly returns early when `backupTimeout == null`.
- **Placeholder scan:** no TBD/TODO, no described-but-not-shown steps.
- **Type consistency:** `awaitIdle()` (Task 1, no parameters, returns `Future<void>`) is called with no arguments in Task 2's `_awaitMlDrain`, matching exactly. `mlWorker.queueLength` (Task 2) matches the existing getter's name and type (`int`). `_awaitMlDrain`'s named parameters (`backupTimeout: Duration?`, `backupElapsed: Duration`) match exactly between its declaration and its one call site in `_backgroundLoop()`.
