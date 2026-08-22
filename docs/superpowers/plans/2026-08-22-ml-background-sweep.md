# ML Background Sweep Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the Android/iOS background worker run the existing "unscanned asset" sweep every cycle, so face/OCR/label work killed by isolate teardown (or missed for any other reason) gets picked up on a later cycle instead of being lost until the user happens to open the foreground app.

**Architecture:** Two tasks. Task 1 extracts a small, independently-testable top-level function (`sweepUnscannedMlAssets`) that wires an `MlWorkerService` + `AssetLabelRepository` + `DriftLocalAlbumRepository` into a throwaway `LocalPhotoWatcherService` and calls its already-tested `sweepUnscannedAssets()`. Task 2 wires that function into `BackgroundWorkerBgService._backgroundLoop()`, reading the three dependencies from the background isolate's existing `ProviderContainer` (no new provider overrides needed) and awaiting the sweep before `_syncAssets`/`_handleBackup` run.

**Tech Stack:** Dart/Flutter, Riverpod (`hooks_riverpod` 2.6.1), `flutter_test` + `mocktail` for tests.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-08-22-ml-background-sweep-design.md`.
- No await/timeout added around `MlWorkerService`'s drain loop itself, no change to `_handleCleanup()`'s teardown behavior, no change to the foreground `local_photo_watcher.provider.dart` wiring.
- The new function must not call `LocalPhotoWatcherService.start()` — that registers a `PhotoManager` gallery-change watcher, which is a foreground-only concept.

---

### Task 1: Add a testable `sweepUnscannedMlAssets` helper function

**Files:**
- Modify: `lib/domain/services/background_worker.service.dart` (add a top-level function; imports)
- Test: `test/domain/services/background_worker_service_test.dart` (new file)

**Interfaces:**
- Consumes: `MlWorkerService` (`lib/infrastructure/ml/ml_worker.service.dart`, constructor already in use elsewhere), `AssetLabelRepository` (`lib/infrastructure/repositories/asset_label.repository.dart`), `DriftLocalAlbumRepository` (`lib/infrastructure/repositories/local_album.repository.dart`), `LocalPhotoWatcherService` (`lib/infrastructure/ml/local_photo_watcher.service.dart`) — constructor signature `LocalPhotoWatcherService(MlWorkerService, AssetLabelRepository, DriftLocalAlbumRepository, {DateTime? initialCutoff})`, method `Future<void> sweepUnscannedAssets()`.
- Produces: top-level function `sweepUnscannedMlAssets(MlWorkerService mlWorker, AssetLabelRepository labelRepo, DriftLocalAlbumRepository albumRepo) → Future<void>`, annotated `@visibleForTesting`. Consumed by Task 2.

- [ ] **Step 1: Write the failing test**

Create `test/domain/services/background_worker_service_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';

class MockMlWorkerService extends Mock implements MlWorkerService {}

class MockAssetLabelRepository extends Mock implements AssetLabelRepository {}

class MockDriftLocalAlbumRepository extends Mock implements DriftLocalAlbumRepository {}

void main() {
  late MockMlWorkerService mlWorker;
  late MockAssetLabelRepository labelRepo;
  late MockDriftLocalAlbumRepository albumRepo;

  setUp(() {
    mlWorker = MockMlWorkerService();
    labelRepo = MockAssetLabelRepository();
    albumRepo = MockDriftLocalAlbumRepository();
    when(() => labelRepo.getUnscannedAssetIds(any())).thenAnswer((_) async => []);
  });

  test('sweepUnscannedMlAssets queries all three scan kinds via the given dependencies', () async {
    await sweepUnscannedMlAssets(mlWorker, labelRepo, albumRepo);

    verify(() => labelRepo.getUnscannedAssetIds('face')).called(1);
    verify(() => labelRepo.getUnscannedAssetIds('ocr')).called(1);
    verify(() => labelRepo.getUnscannedAssetIds('label')).called(1);
  });
}
```

One test, not two: this proves the wrapper builds a real `LocalPhotoWatcherService` from exactly the three given dependencies and calls its real `sweepUnscannedAssets()` (which queries all three kinds through `labelRepo`) rather than being a no-op or wiring the args in the wrong order — that's the failure mode worth guarding, since `LocalPhotoWatcherService`'s constructor takes `mlWorker`/`labelRepo`/`albumRepo` positionally and a swap wouldn't be caught by the type checker. A second test asserting that a returned unscanned id actually reaches `mlWorker.enqueue(...)` was considered and dropped: that leg of `sweepUnscannedAssets()` resolves the id via `AssetEntity.fromId` (a `photo_manager` platform-channel call with no test harness here), which is exactly why `local_photo_watcher_service_test.dart` itself never asserts on the enqueue call in its non-empty-id cases either — only on the empty-list case, which this task doesn't need to re-cover.

- [ ] **Step 2: Run tests to verify they fail**

Run: `flutter test test/domain/services/background_worker_service_test.dart`
Expected: FAIL — compile error, `sweepUnscannedMlAssets` is not defined in `background_worker.service.dart` yet.

- [ ] **Step 3: Add the imports and the function**

In `lib/domain/services/background_worker.service.dart`, add to the imports (alphabetical with the existing `infrastructure/` imports, near `db.repository.dart`):

```dart
import 'package:immich_mobile/infrastructure/ml/local_photo_watcher.service.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
```

At the bottom of the file, after the closing brace of `BackgroundWorkerLockService` and before the `backgroundSyncNativeEntrypoint` function, add:

```dart
/// Feeds any asset still missing a face/OCR/label scan (per
/// [AssetLabelRepository.getUnscannedAssetIds], regardless of why it's
/// missing — never attempted, or killed mid-flight by a prior isolate
/// teardown) into [mlWorker] via a throwaway [LocalPhotoWatcherService].
/// Deliberately does not call [LocalPhotoWatcherService.start] — that
/// registers a PhotoManager gallery-change watcher, which has nothing to
/// watch for in a background isolate that tears down at the end of this
/// cycle.
@visibleForTesting
Future<void> sweepUnscannedMlAssets(
  MlWorkerService mlWorker,
  AssetLabelRepository labelRepo,
  DriftLocalAlbumRepository albumRepo,
) {
  return LocalPhotoWatcherService(mlWorker, labelRepo, albumRepo).sweepUnscannedAssets();
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/domain/services/background_worker_service_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/domain/services/background_worker.service.dart test/domain/services/background_worker_service_test.dart
git commit -m "feat: add sweepUnscannedMlAssets helper for background-worker ML backlog recovery"
```

---

### Task 2: Call the sweep from `BackgroundWorkerBgService`'s cycle

**Files:**
- Modify: `lib/domain/services/background_worker.service.dart` (`_backgroundLoop()`, plus a new private method; imports)

**Interfaces:**
- Consumes: `sweepUnscannedMlAssets` (from Task 1), `mlWorkerServiceProvider` (`lib/providers/infrastructure/ml_worker.provider.dart`, already imported), `driftProvider` (`lib/providers/infrastructure/db.provider.dart`, already imported), `localAlbumRepository` (`Provider<DriftLocalAlbumRepository>`, `lib/providers/infrastructure/album.provider.dart` — new import), `AssetLabelRepository(Drift)` constructor.
- Produces: nothing new consumed elsewhere — this is the top-level wiring, the last piece of the plan.

**No automated test for this task**, for the same reason `_handleCleanup()`'s queue-length logging (prior diagnostic round, Task 3) had none: `BackgroundWorkerBgService`'s constructor calls `BackgroundWorkerBgHostApi()`, a Pigeon-generated host API requiring a live platform channel, and there's no existing mock/harness for it. The logic worth testing (the sweep itself, and the wiring in `sweepUnscannedMlAssets`) is already covered by Task 1 and by `test/infrastructure/ml/local_photo_watcher_service_test.dart`; this task is a thin, code-reviewed pass-through plus on-device verification.

- [ ] **Step 1: Add the import**

In `lib/domain/services/background_worker.service.dart`, add to the imports (alphabetical with the existing `providers/` imports, before `background_sync.provider.dart`):

```dart
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
```

- [ ] **Step 2: Add the private wrapper method**

In `lib/domain/services/background_worker.service.dart`, inside the `BackgroundWorkerBgService` class, add a new method (placed just above `_backgroundLoop`):

```dart
  Future<void> _sweepUnscannedMlAssets() async {
    final mlWorker = _ref?.read(mlWorkerServiceProvider);
    final db = _ref?.read(driftProvider);
    final albumRepo = _ref?.read(localAlbumRepository);
    if (mlWorker == null || db == null || albumRepo == null) {
      return;
    }
    await sweepUnscannedMlAssets(mlWorker, AssetLabelRepository(db), albumRepo);
  }
```

- [ ] **Step 3: Call it at the top of `_backgroundLoop`**

In `lib/domain/services/background_worker.service.dart`, `_backgroundLoop()` currently reads:

```dart
    final sw = Stopwatch()..start();
    try {
      if (!await _syncAssets(hashTimeout: hashTimeout)) {
        _logger.warning("Remote sync did not complete successfully, skipping backup");
        return;
      }
```

Change to:

```dart
    final sw = Stopwatch()..start();
    try {
      await _sweepUnscannedMlAssets();

      if (!await _syncAssets(hashTimeout: hashTimeout)) {
        _logger.warning("Remote sync did not complete successfully, skipping backup");
        return;
      }
```

This runs before `_syncAssets`/`_handleBackup` so the ML queue is populated with the full outstanding backlog as early as possible in the cycle — giving `MlWorkerService`'s drain loop (started once any upload later calls `_mlWorker.start()`, a no-op if already running) the longest possible window before this cycle's `_cleanup()` runs. A sweep failure is caught by the existing outer `catch (error, stack)` in `_backgroundLoop` (unreachable in practice — `sweepUnscannedAssets()` already catches and logs every internal failure mode per-kind and per-asset — but no special-casing is added here since none is needed).

- [ ] **Step 4: Run static analysis**

Run: `flutter analyze lib/domain/services/background_worker.service.dart`
Expected: no new warnings.

- [ ] **Step 5: Run the full test suite for this file and its neighbors**

Run: `flutter test test/domain/services/background_worker_service_test.dart test/infrastructure/ml/local_photo_watcher_service_test.dart test/infrastructure/ml/ml_worker_service_test.dart`
Expected: PASS — confirms Task 1's new test still passes and neither of the two services this change touches indirectly regressed.

- [ ] **Step 6: Commit**

```bash
git add lib/domain/services/background_worker.service.dart
git commit -m "feat: sweep unscanned ML assets at the start of each background-worker cycle"
```

- [ ] **Step 7: Deploy and observe on the real device**

Build and install: `flutter build apk --debug` then `adb install -r build/app/outputs/flutter-apk/app-debug.apk` (the `-r` flag preserves app data).

After at least one background upload cycle has run, pull the log DB the same way used to diagnose the original issue:
```bash
adb exec-out "run-as app.alextran.immich.debug cat /data/data/app.alextran.immich.debug/app_flutter/immich_logs.sqlite" > /tmp/immich_logs_verify.sqlite
```
Then query for the sweep's own log lines (already emitted by the existing `LocalPhotoWatcherService.sweepUnscannedAssets()` logging — no new logging was added in this plan) alongside the background-worker markers added in the prior diagnostic round:
```bash
sqlite3 /tmp/immich_logs_verify.sqlite "SELECT created_at, logger, message FROM logger_messages WHERE message LIKE 'Unscanned sweep:%' OR message LIKE 'ML drain:%' OR message LIKE 'ML worker queue length%' ORDER BY id;"
```
Confirm an `Unscanned sweep: found N unscanned asset(s)` line now appears near the start of each background cycle (not only at foreground app launch), and that across several cycles the count of assets missing labels in `local_asset_entity` trends down rather than staying flat.

---

## Self-Review Notes

- **Spec coverage:** "Add a sweep call to `BackgroundWorkerBgService`'s cycle" (spec's Change section) → Task 2. The testable extraction called for implicitly by the spec's Verification section ("a new/updated test for `_sweepUnscannedMlAssets` if it can be isolated from the rest of `BackgroundWorkerBgService`'s platform-channel constructor") → Task 1, which is exactly that isolation. "Deliberately not calling `.start()`" (spec) → documented in Task 1's docstring and enforced by the implementation calling only `sweepUnscannedAssets()`. Non-goals (no drain-loop await/timeout, no foreground-provider change, no new persistence) — none of the two tasks touch those areas.
- **Placeholder scan:** no TBD/TODO, no described-but-not-shown steps.
- **Type consistency:** `sweepUnscannedMlAssets(MlWorkerService, AssetLabelRepository, DriftLocalAlbumRepository)` (Task 1's produced signature) is called with exactly those three positional args, in that order, in Task 2's `_sweepUnscannedMlAssets()`. `_ref?.read(localAlbumRepository)` (Task 2) matches the provider name and `DriftLocalAlbumRepository` return type already declared in `lib/providers/infrastructure/album.provider.dart:14-16`.
