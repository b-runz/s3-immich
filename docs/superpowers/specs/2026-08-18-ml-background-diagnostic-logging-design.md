# ML background-processing diagnostic logging

## Problem

A photo (`PXL_20260814_162602001.jpg`) taken on 2026-08-14 has no labels. Pulling
`immich.sqlite` and `immich_logs.sqlite` from the device (via `adb run-as ... cat`)
and cross-referencing showed this isn't an isolated case: every image asset created
from 2026-08-08 onward has an inconsistent, partial mix of `face_processed` /
`ocr_processed` / `labels_processed` — some fully done, most not, with no clean
date cutoff (e.g. asset `1000010685` at 14:56:58 is fully processed; the very next
asset `1000010686` at 15:01:14 is completely untouched). Before 2026-08-08,
everything is fully labeled (mostly via the PC-side takeout-importer backfill).

Face/OCR/label detection (`MlWorkerService`, `lib/infrastructure/ml/ml_worker.service.dart`)
only runs in the foreground app (driven by `LocalPhotoWatcherService`'s live gallery
watcher and startup sweep) and, per-asset, right after each upload inside
`foreground_upload.service.dart`'s `_backupSingleAsset` (line ~376):

```dart
_mlWorker.enqueue(asset.localId!, file);
unawaited(_mlWorker.start());
```

This same upload code path is shared by the periodic Android background worker
(`BackgroundWorkerBgService._handleBackup()` in `lib/domain/services/background_worker.service.dart`
calls the same `foregroundUploadServiceProvider.uploadCandidates(...)`), and
`mlWorkerServiceProvider`'s only dependencies (`driftProvider`, `s3ServiceProvider`)
are already overridden in the background isolate's `ProviderContainer`
(`background_worker.service.dart:69-72`) — so the enqueue call already fires there
today.

**Working hypothesis:** the `unawaited(_mlWorker.start())` call is fire-and-forget.
In the background worker, as soon as `_handleBackup()`'s awaited future resolves,
`_backgroundLoop`'s `finally` block runs `_cleanup()`, which closes the Drift
connection and disposes the `ProviderContainer` (`_handleCleanup()`,
`background_worker.service.dart:182-219`), and the native side tears down the
background isolate shortly after `onAndroidUpload`/`onIosUpload` returns. Any ML
work still in flight — especially the GCV label call, the slowest step since it's
a network round trip — gets killed mid-asset. This would explain the observed
partial-completion pattern (fast steps like face detection finishing, slower
steps like OCR/labeling not).

This is inferred from static analysis and the DB pattern, not a captured crash
trace — historical logs from Aug 8-14 are gone (`LogService` truncates to
`kLogTruncateLimit` = 2000 rows on every `LogService.create()` call, i.e. every
app open *and* every background-isolate spawn, and the background worker alone
produces ~13 routine log lines/hour, so 2000 rows rolls over in about a week even
before any new logging is added).

## Goal for this round

Confirm or refute the hypothesis with real evidence collected over the next
couple of weeks of normal use (new photos added over time), rather than fixing
based on inference. **Logging only — no behavior change.** The actual fix (if
confirmed) is a separate follow-up.

## Changes

### 1. Raise log retention

`lib/constants/constants.dart`:
```dart
const int kLogTruncateLimit = 2000;
```
Raise to **20,000** — sized for roughly two weeks of routine background-worker
volume (~300 lines/day) plus the new per-asset ML logging added below, with
margin. Reuses the existing `LogRepository`/`DriftLogger` persistence (the same
`immich_logs.sqlite` already pulled via `adb run-as ... cat` to diagnose this).
No other retention mechanism changes — `LogRepository.getAll(limit: 250)` (the
in-app log viewer's default) is unaffected since diagnosis will happen by pulling
the DB directly, not through the in-app viewer.

### 2. Log successful ML steps, not just failures

`lib/infrastructure/ml/ml_worker.service.dart`, `_drain()`:

- At the top of each loop iteration (right after `queue.removeAt(0)`): log info
  with the asset id and `queue.length` (remaining items) — establishes "started
  processing X, N left in queue" as a timeline marker.
- At the bottom of each iteration (next to the existing
  `_progressController.add(...)` call): log info with `facesFound`, `ocrChars`,
  `labelsFound` — establishes "finished processing X" so a clean completion is
  now visible in the log DB and distinguishable from a silent kill (a "started"
  line with no matching "finished" line before the next session's logs begin).

Both use the existing `Logger('MlWorkerService')` instance already in the class —
no new logger, no new plumbing.

### 3. Log the ML queue length at background-worker teardown

`lib/domain/services/background_worker.service.dart`, `_handleCleanup()`: log
info the ML worker's queue length at the moment cleanup begins. Guard with
`_ref?.exists(mlWorkerServiceProvider)` first — if the provider was never read
during this cycle (no candidates were uploaded, so `foreground_upload.service.dart`
never touched `_mlWorker`), reading it now would lazily construct a fresh
`MlWorkerService` for the sole purpose of reporting a trivially-empty queue,
which both wastes work (spins up the face embedder model) and would misleadingly
log `0` on a cycle where ML was never in scope at all. Only read
`.queue.length` when `exists` is true. This is the single most direct piece of
evidence for the hypothesis: a non-zero queue length here, repeated across
cycles, is direct proof of the race; zero every time (when the provider exists)
refutes it.

`MlWorkerService.queue` is already `@visibleForTesting` and public within the
library, so no new API surface is needed — just a read at this one call site.

## Non-goals

- No reordering of face/OCR/label relative to upload.
- No `await`/timeout added around the ML drain — that's the candidate fix,
  deliberately deferred until the logs confirm the failure mode.
- No new database table or logging sink — reuses the existing `LogService` /
  `immich_logs.sqlite` path.
- No change to the foreground live-watcher or sweep behavior.

## Verification

Once deployed, periodically pull `immich.sqlite` + `immich_logs.sqlite` from the
device (as done for this investigation) and check:
- Does every "started processing X" line have a matching "finished processing X"
  line, or do some go missing (proving a mid-flight kill)?
- Is the ML queue length logged at background-cleanup time ever non-zero?
- Does the pattern of missing labels in `local_asset_entity` correlate with
  cycles where the queue was non-zero at cleanup?
