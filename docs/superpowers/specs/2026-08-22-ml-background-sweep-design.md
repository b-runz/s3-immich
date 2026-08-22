# Sweep unscanned ML assets from the background worker

## Problem

`docs/superpowers/specs/2026-08-18-ml-background-diagnostic-logging-design.md` added
diagnostic logging to confirm a hypothesis: `MlWorkerService.start()` is
fire-and-forget (`unawaited(_drain())`), so the Android background worker's
`_handleBackup()` future resolves as soon as uploads finish, and
`_handleCleanup()` tears down the Drift connection and `ProviderContainer`
(and the OS soon kills the isolate) while ML work for recently-uploaded
assets is still running — killing it mid-asset.

That hypothesis is now confirmed with real on-device evidence pulled from
`immich_logs.sqlite`:

```
2026-08-20T20:44:07 MlWorkerService       ML drain: processing 1000010815 (0 left in queue)
2026-08-20T20:44:10 BackgroundWorkerBgService ML worker queue length at cleanup: 0
[no "finished 1000010815" line ever appears]

2026-08-21T01:53:13 MlWorkerService       ML drain: processing 1000010832 (0 left in queue)
2026-08-21T01:53:29 BackgroundWorkerBgService ML worker queue length at cleanup: 1
[no "finished 1000010832" line ever appears]
```

Both cycles show a "processing" line with no matching "finished" line before
cleanup runs, and the second shows a non-zero queue length at cleanup — the
exact signature the diagnostic spec said would prove the race.

## Why the fix isn't "wait longer before cleanup"

The natural-seeming fix — await the ML queue draining (with some timeout)
before `_handleCleanup()` runs — was considered and rejected. The GCV label
call is a network round trip, queue depths in the dozens were observed after
a normal upload batch, and the background worker's execution window is
capped by the OS (Android WorkManager / iOS BGTaskScheduler grant a bounded
slice of background time per invocation). Waiting longer just trades "ML
killed mid-asset" for "cleanup itself killed mid-close" once the OS revokes
the remaining time, and doesn't help at all with backlogs that don't fit in
one cycle's window regardless of how long we wait.

## The actual gap: the sweep never runs in the background

Every scan write (`FaceMlSchema.markScanned`, called via
`AssetFaceMlRepository.markFaceProcessed`, `OcrMlSchema.writeOcrText`, and
`AssetLabelRepository.replaceLabels`) happens only at the *end* of a
successful pass. An asset killed mid-flight (network call in progress,
isolate torn down) is correctly left with no `asset_scan_entity` row for
that kind — the persistence layer already treats "started but not finished"
identically to "never started". `LocalPhotoWatcherService.sweepUnscannedAssets()`
already exists specifically to find and re-enqueue exactly this state
(`getUnscannedAssetIds` per kind), and is already exercised via
`local_photo_watcher.provider.dart:18` — but that provider is only ever read
by the **foreground** app. A device that backs up mostly through the
background worker (app rarely opened) never runs the sweep at all, so
interrupted ML work for it is never retried by anything.

Because both fresh mid-cycle kills and older stragglers look identical in DB
state (no scan row), a single fix closes both gaps: run the same sweep from
the background worker too. Each periodic background invocation becomes
another opportunity to make forward progress on the backlog — no timing
guarantee needed, convergence happens over however many cycles it takes.

## Change

`lib/domain/services/background_worker.service.dart`, `_backgroundLoop()`:
at the very top (before `_syncAssets`), await a new private helper that
builds a `LocalPhotoWatcherService` from providers already available in the
background isolate's `ProviderContainer` (`mlWorkerServiceProvider`,
`driftProvider`, `localAlbumRepository` — no new overrides needed) and calls
`sweepUnscannedAssets()` on it directly:

```dart
Future<void> _sweepUnscannedMlAssets() async {
  final mlWorker = _ref?.read(mlWorkerServiceProvider);
  final db = _ref?.read(driftProvider);
  final albumRepo = _ref?.read(localAlbumRepository);
  if (mlWorker == null || db == null || albumRepo == null) {
    return;
  }
  final watcher = LocalPhotoWatcherService(mlWorker, AssetLabelRepository(db), albumRepo);
  await watcher.sweepUnscannedAssets();
}
```

Called and awaited (sweep itself is just DB queries + `enqueue()` calls, no
ML computation) before `_syncAssets`/`_handleBackup`, so the ML queue is
populated with the full outstanding backlog as early as possible in the
cycle, giving `MlWorkerService`'s already-running drain loop (started via
whichever upload later calls `_mlWorker.start()`, a no-op if already
running) the longest possible window to make progress before this cycle's
cleanup runs.

Deliberately **not** calling `.start()` on the constructed
`LocalPhotoWatcherService` — that registers a `PhotoManager` gallery-change
watcher, a foreground-only concept with nothing to watch for in a background
isolate that tears down at the end of this cycle. Only `sweepUnscannedAssets()`
is used.

No changes to `MlWorkerService`, `_handleCleanup()`, or the existing
diagnostic logging from the prior round — that logging remains valuable for
confirming the backlog actually shrinks across cycles after this ships.

## Non-goals

- No await/timeout around the ML drain loop itself before cleanup — the
  sweep makes that unnecessary (see rejection rationale above).
- No change to the foreground live-watcher (`local_photo_watcher.provider.dart`)
  or its own startup sweep — unaffected, still works as today.
- No new persistence, no new provider overrides, no new table.
- No change to how `_handleBackup()`/`uploadCandidates()` enqueue ML work
  per-asset — that path is untouched; the sweep is an additive, independent
  source of enqueued work.

## Verification

No existing test file covers `BackgroundWorkerBgService` (constructor needs
a live platform channel; same limitation noted in the diagnostic-logging
plan's Task 3). Verify by:

- A new/updated test for `_sweepUnscannedMlAssets` if it can be isolated
  from the rest of `BackgroundWorkerBgService`'s platform-channel
  constructor — otherwise, code review plus the existing coverage on
  `LocalPhotoWatcherService.sweepUnscannedAssets()` itself.
- `flutter analyze` on the touched file.
- On-device: after deploying, pull `immich_logs.sqlite` after a background
  cycle and confirm an `Unscanned sweep: found N unscanned asset(s)` line
  (from the existing log statement in `sweepUnscannedAssets()`) now appears
  tagged `BackgroundWorkerBgService`-adjacent in time, and that the count of
  assets missing labels in `local_asset_entity` trends down across
  subsequent cycles rather than only shrinking when the foreground app is
  opened.
