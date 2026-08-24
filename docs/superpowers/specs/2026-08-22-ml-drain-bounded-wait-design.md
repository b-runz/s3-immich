# Bound the background worker's teardown on the ML drain's remaining budget

## Problem

`docs/superpowers/specs/2026-08-22-ml-background-sweep-design.md` made the
background worker re-run `LocalPhotoWatcherService.sweepUnscannedAssets()`
every cycle, so ML work interrupted by isolate teardown is never permanently
lost — it gets swept again on a later cycle. That shipped and is confirmed
working on-device: two real background cycles each correctly found and
enqueued a 44-asset backlog (`Unscanned sweep: found 44 unscanned asset(s)`).

But neither cycle actually *finished* processing anything. Pulled logs show
why: both cycles completed their upload/hash work in 14–22 seconds and
`_handleCleanup()` tore the isolate down immediately after — even though the
OS had granted up to 19 minutes for the cycle (`backupTimeout: 19m` in the
same log line). The ML drain got only the same ~15–20 seconds the upload
phase happened to take, then was killed. Cold-start cost alone (the face
embedder model reloads fresh every cycle, logged as `mobilefacenet loaded OK`
on every single cycle) eats into that further. Net result: a photo uploaded
by the background worker gets enqueued (either immediately via the upload
path, or next cycle via the sweep) but has essentially no chance to actually
finish within a short cycle — confirmed by zero `ML drain: finished` lines
across both observed cycles, versus a long unbroken streak of them during a
sustained foreground session the same morning.

The sweep alone assumed convergence "over however many cycles it takes" —
which holds only if *some* cycles run long enough to make progress. In
practice, on a device with a steady trickle of single photos rather than
large batches, cycles are consistently short, and the backlog doesn't
shrink.

## The fix: use the budget that's already granted, don't manufacture new risk

The original diagnostic-logging round's spec rejected "await the drain with
a timeout" specifically because an *unbounded* wait could push total
execution past what the OS granted, trading "ML killed mid-asset" for
"cleanup itself killed mid-close." That risk is real for an unbounded wait,
but not for a wait bounded by time the OS already promised and that is
currently going unused. Today's cycles used roughly 2% of their granted
window before tearing down. Waiting for the ML drain up to whatever remains
of that same window costs nothing beyond what was already budgeted, and
`_handleCleanup()` keeps exactly the safety margin it already has today (see
below) — it doesn't get any less time than before.

## Change

### 1. `MlWorkerService.awaitIdle()`

`lib/infrastructure/ml/ml_worker.service.dart`: add a method that completes
once the drain loop has fully exited (queue empty, nothing mid-flight) or
immediately if nothing is running:

```dart
Future<void> awaitIdle() async {
  while (_running) {
    await Future.delayed(const Duration(milliseconds: 100));
  }
}
```

`_running` is the same field `start()`/`_drain()`/`stop()` already use — this
adds no new state, just a poll on the existing one. (Polling at 100ms
matches the granularity already used elsewhere in this class, e.g. the
50ms `yieldInterval` between drain iterations.)

### 2. Bounded wait in `BackgroundWorkerBgService._backgroundLoop()`

`lib/domain/services/background_worker.service.dart`: after `backupFuture`
resolves (upload phase done), before the method's `finally` runs
`_cleanup()`, wait for the ML drain to catch up — bounded by however much of
the *backup phase's own* granted budget remains.

Why "backup phase's own budget" and not total cycle time: `backupTimeout`
(`Duration(minutes: maxMinutes - 1)` on Android, `Duration(seconds:
maxSeconds - 1)` on iOS) is already used today to bound `_handleBackup()`
itself — its `Timer(backupTimeout, ...)` starts counting when
`_handleBackup()` is *called*, not from cycle start. The `- 1` already
reserves margin for `_handleCleanup()` to run before the OS's real deadline.
Reusing that same reference point means the ML wait draws only from time
backup didn't use, and `_handleCleanup()` keeps precisely the margin it has
today — no new margin needed, none removed.

Concretely: track backup-phase elapsed time with its own `Stopwatch`
(started alongside `backupFuture`), and after `backupFuture` resolves:

```dart
final remaining = backupTimeout == null ? null : backupTimeout - backupSw.elapsed;
if (remaining != null && remaining > Duration.zero && (_ref?.exists(mlWorkerServiceProvider) ?? false)) {
  final mlWorker = _ref!.read(mlWorkerServiceProvider);
  _logger.info('Waiting up to ${remaining.inSeconds}s for ML drain to catch up');
  final sw = Stopwatch()..start();
  await mlWorker.awaitIdle().timeout(remaining, onTimeout: () {});
  _logger.info(
    mlWorker.queueLength == 0
        ? 'ML drain caught up after ${sw.elapsed.inSeconds}s'
        : 'ML drain wait timed out after ${sw.elapsed.inSeconds}s (${mlWorker.queueLength} still queued)',
  );
}
```

- `backupTimeout == null` (no budget info from native side): skip the wait
  entirely, same caution already applied to `hashTimeout` elsewhere in this
  file (`_syncAssets`'s `hashFuture.timeout(...)` is likewise only applied
  `if (hashTimeout != null ...)`).
- The `_ref?.exists(mlWorkerServiceProvider)` guard is the same one
  `_handleCleanup()` already uses for its queue-length log, for the same
  reason: don't lazily construct `MlWorkerService` (spinning up the face
  embedder) just to wait on a provider nothing touched this cycle.
- `mlWorker.queueLength` only reflects items not yet dequeued (the
  in-flight item, if any, has already been removed from `queue` — same
  caveat as the existing cleanup-time log), so the "timed out" log message
  is a lower bound on what's still outstanding, not exact. That's an
  existing, accepted limitation of the diagnostic logging, not something
  this change needs to fix.

### Nothing else changes

- FIFO ordering of the drain queue is untouched (explicitly out of scope —
  a freshly-uploaded asset still queues behind existing stragglers).
- The sweep (`_sweepUnscannedMlAssets()`, unawaited) is untouched.
- `_handleCleanup()` itself is untouched — same close/dispose sequence,
  same existing `ML worker queue length at cleanup` log.
- No change to the foreground path, `MlWorkerService._drain()`'s internals,
  or `_isCleanedUp` handling added in the previous round.

## Non-goals

- No prioritization of freshly-uploaded assets ahead of older stragglers in
  the queue — explicitly deferred; FIFO stays.
- No change to how `backupTimeout`/`hashTimeout` are computed from
  `maxMinutes`/`maxSeconds` — reused as-is.
- No guaranteed minimum wait when `backupTimeout` is null — skipped, not
  defaulted to some fixed cap.
- No retry-limiting/backoff for assets that permanently fail ML processing
  (GCV quota/auth errors, corrupt files) — a pre-existing gap called out in
  the previous round's final review, still a separate follow-up.

## Verification

`MlWorkerService.awaitIdle()` is directly unit-testable (start a drain with
a known queue, assert `awaitIdle()` doesn't complete until it empties).

The `_backgroundLoop()` wiring has the same limitation as prior rounds —
`BackgroundWorkerBgService`'s constructor needs a live platform channel with
no existing test harness — so it's verified by code review plus on-device
log capture:

- Pull `immich_logs.sqlite` after a background cycle and confirm the new
  `Waiting up to Xs for ML drain to catch up` / `ML drain caught up after
  Xs` (or `timed out after Xs`) lines appear.
- Confirm at least one `ML drain: finished` line now appears within a
  background-worker cycle (bracketed by that cycle's own start/"completed
  in Xs" lines), which has not happened in any cycle observed so far.
- Confirm `ML worker queue length at cleanup` trends toward 0 across
  consecutive cycles for a device with a small, steady trickle of new
  photos (the exact scenario that showed zero progress before this change).
