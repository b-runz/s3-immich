import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/services/log.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:immich_mobile/infrastructure/ml/local_photo_watcher.service.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/logger_db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:immich_mobile/platform/background_worker_lock_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/asset_label.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/drift_backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/ml_worker.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart' show nativeSyncApiProvider;
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/auth.service.dart';
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';
import 'package:immich_mobile/services/s3/s3_service_provider.dart';
import 'package:immich_mobile/services/localization.service.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/utils/debug_print.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class BackgroundWorkerFgService {
  final BackgroundWorkerFgHostApi _foregroundHostApi;

  const BackgroundWorkerFgService(this._foregroundHostApi);

  // TODO: Move this call to native side once old timeline is removed
  Future<void> enable() => _foregroundHostApi.enable();

  Future<void> saveNotificationMessage(String title, String body) =>
      _foregroundHostApi.saveNotificationMessage(title, body);

  Future<void> configure({int? minimumDelaySeconds, bool? requireCharging}) {
    final backup = SettingsRepository.instance.appConfig.backup;
    return _foregroundHostApi.configure(
      BackgroundWorkerSettings(
        minimumDelaySeconds: minimumDelaySeconds ?? backup.triggerDelay,
        requiresCharging: requireCharging ?? backup.requireCharging,
        requiresUnmeteredNetwork: !backup.useCellularForPhotos && !backup.useCellularForVideos,
      ),
    );
  }

  Future<void> disable() => _foregroundHostApi.disable();
}

class BackgroundWorkerBgService extends BackgroundWorkerFlutterApi {
  ProviderContainer? _ref;
  final Drift _drift;
  final DriftLogger _driftLogger;
  final BackgroundWorkerBgHostApi _backgroundHostApi;
  final _cancellationToken = Completer<void>();
  final Logger _logger = Logger('BackgroundWorkerBgService');

  bool _isCleanedUp = false;

  BackgroundWorkerBgService({required this._drift, required this._driftLogger, required S3Service s3Service})
    : _backgroundHostApi = BackgroundWorkerBgHostApi() {
    _ref = ProviderContainer(
      overrides: [driftProvider.overrideWith(driftOverride(_drift)), s3ServiceProvider.overrideWithValue(s3Service)],
    );
    BackgroundWorkerFlutterApi.setUp(this);
  }

  bool get _isBackupEnabled => SettingsRepository.instance.appConfig.backup.enabled;

  Future<void> init() async {
    try {
      await Future.wait(
        [
          loadTranslations(),
          workerManagerPatch.init(dynamicSpawning: true),
          _ref?.read(authServiceProvider).setOpenApiServiceEndpoint(),
          // Initialize the file downloader
          FileDownloader().configure(
            globalConfig: [
              // maxConcurrent: 6, maxConcurrentByHost(server):6, maxConcurrentByGroup: 3
              (Config.holdingQueue, (6, 6, 3)),
              // On Android, if files are larger than 256MB, run in foreground service
              (Config.runInForegroundIfFileLargerThan, 256),
            ],
          ),
          FileDownloader().trackTasksInGroup(kDownloadGroupLivePhoto, markDownloadedComplete: false),
          FileDownloader().trackTasks(),
        ].nonNulls,
      );

      configureFileDownloaderNotifications();

      // Notify the host that the background worker service has been initialized and is ready to use
      unawaited(_backgroundHostApi.onInitialized());
    } catch (error, stack) {
      _logger.severe("Failed to initialize background worker", error, stack);
      unawaited(_backgroundHostApi.close());
    }
  }

  @override
  Future<void> onAndroidUpload(int? maxMinutes) async {
    final hashTimeout = Duration(minutes: _isBackupEnabled ? 3 : 6);
    final backupTimeout = maxMinutes != null ? Duration(minutes: maxMinutes - 1) : null;
    return _backgroundLoop(
      hashTimeout: hashTimeout,
      backupTimeout: backupTimeout,
      debugLabel: 'Android background upload',
    );
  }

  @override
  Future<void> onIosUpload(bool isRefresh, int? maxSeconds) async {
    final hashTimeout = isRefresh ? const Duration(seconds: 5) : Duration(minutes: _isBackupEnabled ? 3 : 6);
    final backupTimeout = maxSeconds != null ? Duration(seconds: maxSeconds - 1) : null;
    return _backgroundLoop(hashTimeout: hashTimeout, backupTimeout: backupTimeout, debugLabel: 'iOS background upload');
  }

  Future<void> _sweepUnscannedMlAssets() async {
    if (_isCleanedUp) {
      return;
    }
    try {
      final mlWorker = _ref?.read(mlWorkerServiceProvider);
      final labelRepo = _ref?.read(driftAssetLabelRepositoryProvider);
      if (mlWorker == null || labelRepo == null) {
        return;
      }
      await sweepUnscannedMlAssets(mlWorker, labelRepo);
    } catch (error, stack) {
      _logger.warning('ML sweep failed', error, stack);
    }
  }

  /// Waits for both background sweeps — the ML queue drain and the
  /// face-vector hydration drain — bounded by what is left of the backup
  /// phase's budget. On timeout both are told to stop; each exits after the
  /// item it has in flight, and hydration resumes on the next cycle's kick
  /// from whatever is still missing.
  Future<void> _awaitMlDrain({required Duration? backupTimeout, required Duration cycleElapsed}) async {
    if (_isCleanedUp || backupTimeout == null) {
      return;
    }
    final remaining = backupTimeout - cycleElapsed;
    if (remaining <= Duration.zero) {
      return;
    }
    final mlWorker = (_ref?.exists(mlWorkerServiceProvider) ?? false) ? _ref!.read(mlWorkerServiceProvider) : null;
    final hydration = FaceVectorHydrationService.instance;
    if (mlWorker == null && hydration == null) {
      return;
    }
    final waitSw = Stopwatch()..start();
    var timedOut = false;
    await Future.any([
      Future.wait([
        if (mlWorker != null) mlWorker.awaitIdle(),
        if (hydration != null) hydration.awaitIdle(),
      ]),
      _cancellationToken.future,
    ]).timeout(remaining, onTimeout: () => timedOut = true);
    if (timedOut) {
      await mlWorker?.stop();
      hydration?.stop();
      _logger.warning(
        'ML drain wait timed out after ${waitSw.elapsed.inSeconds}s '
        '(${mlWorker?.queueLength ?? 0} still queued, hydration running: ${hydration?.isRunning ?? false})',
      );
    }
  }

  Future<void> _backgroundLoop({
    required Duration hashTimeout,
    required Duration? backupTimeout,
    required String debugLabel,
  }) async {
    _logger.info(
      '$debugLabel started hashTimeout: ${hashTimeout.inSeconds}s, backupTimeout: ${backupTimeout?.inMinutes ?? '~'}m',
    );
    final sw = Stopwatch()..start();
    try {
      // Kick hydration first so the ML sweep below sees `isRunning` and defers
      // face scans until the vectors have landed (spec §5), and so the drain
      // gets the whole cycle rather than whatever is left after backup.
      // Idempotent; flush()'s own kick on a unioned pull is a no-op if this
      // drain is still running. Not kicked when S3 is unconfigured — the first
      // GET would only throw and end the drain with a misleading warning.
      if (_ref?.read(s3ServiceProvider).isConfigured ?? false) {
        FaceVectorHydrationService.instance?.kick();
      }

      unawaited(_sweepUnscannedMlAssets());

      // Deliberately does NOT gate the backup: there is no Immich server in
      // this fork, so a failed remote sync only means the S3 db.gz snapshot
      // couldn't be merged — usually the flaky DNS a freshly-woken background
      // isolate sees in its first seconds. Photos must still upload, and
      // push()'s own pull-before-push re-merges the remote rows before writing
      // the snapshot back. Upstream returns early here because a stale server
      // view would corrupt its backup decisions; that reasoning doesn't apply
      // to an S3 bucket, and returning early would silently drop a whole cycle
      // of photo backups over a transient lookup failure.
      if (!await _syncAssets(hashTimeout: hashTimeout)) {
        _logger.warning("Remote sync did not complete successfully, backing up anyway");
      }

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

      await _flushGallerySync();

      await _awaitMlDrain(backupTimeout: backupTimeout, cycleElapsed: sw.elapsed);
    } catch (error, stack) {
      _logger.severe("Failed to complete $debugLabel", error, stack);
    } finally {
      sw.stop();
      _logger.info("$debugLabel completed in ${sw.elapsed.inSeconds}s");
      await _cleanup();
    }
  }

  @override
  Future<void> cancel() async {
    _logger.warning("Background worker cancelled");
    try {
      await _cleanup();
    } catch (error, stack) {
      dPrint(() => 'Failed to cleanup background worker: $error with stack: $stack');
    }
  }

  Future<void> _cleanup() async {
    await runZonedGuarded(_handleCleanup, (error, stack) {
      dPrint(() => "Error during background worker cleanup: $error, $stack");
    });
  }

  Future<void> _handleCleanup() async {
    // If ref is null, it means the service was never initialized properly
    if (_isCleanedUp || _ref == null) {
      return;
    }

    try {
      _isCleanedUp = true;

      if (_ref?.exists(mlWorkerServiceProvider) ?? false) {
        final mlQueueLength = _ref?.read(mlWorkerServiceProvider).queueLength;
        _logger.info("ML worker queue length at cleanup: $mlQueueLength");
      }

      final backgroundSyncManager = _ref?.read(backgroundSyncProvider);
      final nativeSyncApi = _ref?.read(nativeSyncApiProvider);

      _logger.info("Cleaning up background worker");
      // Alongside the ML worker's stop in _awaitMlDrain: the drain exits after
      // the item in flight, before _drift.close() below pulls the connection.
      FaceVectorHydrationService.instance?.stop();
      if (!_cancellationToken.isCompleted) {
        _cancellationToken.complete();
      }
      final cleanupFutures = [
        nativeSyncApi?.cancelHashing(),
        workerManagerPatch.dispose().catchError((_) async {
          // Discard any errors on the dispose call
          return;
        }),
        LogService.I.dispose(),
        Store.dispose(),

        backgroundSyncManager?.cancel(),
        _drift.optimize(allTables: true),
      ];

      await Future.wait(cleanupFutures.nonNulls);
      await _drift.close();
      await _driftLogger.close();

      _ref?.dispose();
      _ref = null;
    } catch (error, stack) {
      dPrint(() => 'Failed to cleanup background worker: $error with stack: $stack');
    }
  }

  Future<void> _handleBackup() async {
    await runZonedGuarded(
      () async {
        if (_isCleanedUp) {
          return;
        }

        if (!_isBackupEnabled) {
          _logger.info("Backup is disabled. Skipping backup routine");
          return;
        }

        final currentUser = _ref?.read(currentUserProvider);
        if (currentUser == null) {
          _logger.warning("No current user found. Skipping backup from background");
          return;
        }

        if (Platform.isIOS) {
          return _ref?.read(driftBackupProvider.notifier).startBackupWithURLSession(currentUser.id);
        }

        return _ref
            ?.read(foregroundUploadServiceProvider)
            .uploadCandidates(currentUser.id, _cancellationToken, useSequentialUpload: true);
      },
      (error, stack) {
        dPrint(() => "Error in backup zone $error, $stack");
      },
    );
  }

  Future<bool> _syncAssets({Duration? hashTimeout}) async {
    await _ref?.read(backgroundSyncProvider).syncLocal();
    if (_isCleanedUp) {
      return false;
    }

    final isSuccess = await _ref?.read(backgroundSyncProvider).syncRemote() ?? false;
    if (_isCleanedUp) {
      return isSuccess;
    }

    var hashFuture = _ref?.read(backgroundSyncProvider).hashAssets();
    if (hashTimeout != null && hashFuture != null) {
      hashFuture = hashFuture.timeout(
        hashTimeout,
        onTimeout: () {
          // Consume cancellation errors as we want to continue processing
        },
      );
    }

    await hashFuture;
    return isSuccess;
  }

  /// The bundled upload point: "one upload after a backup batch drains" (see
  /// the unified-asset-model spec's "Upload cadence — bundled" section).
  /// [GallerySyncService.flush] only uploads if [GallerySyncService.markDirty]
  /// was called since the last successful push — by this or an earlier
  /// cycle's backup, a foreground upload, or an ML pass; the flag is
  /// persisted in `Store` — *and* at least [GallerySyncService.pushInterval]
  /// (six hours) has passed since that push. With the hourly cycle that means
  /// at most four database uploads a day, and a cycle with nothing new costs
  /// a pull, not a wasted upload of the ~19 MB gzipped database. This runs
  /// before `_awaitMlDrain` on purpose: the drain may use up the rest of the
  /// cycle's time budget, and the ML results it writes are picked up by the
  /// next due flush through the persisted dirty flag.
  Future<void> _flushGallerySync() async {
    if (_isCleanedUp) {
      return;
    }
    try {
      await GallerySyncService.instance?.flush();
    } catch (error, stack) {
      _logger.warning('Bundled gallery sync flush failed', error, stack);
    }
  }
}

class BackgroundWorkerLockService {
  final BackgroundWorkerLockApi _hostApi;
  const BackgroundWorkerLockService(this._hostApi);

  Future<void> lock() async {
    if (CurrentPlatform.isAndroid) {
      return _hostApi.lock();
    }
  }

  Future<void> unlock() async {
    if (CurrentPlatform.isAndroid) {
      return _hostApi.unlock();
    }
  }
}

/// Feeds any asset still missing a face/OCR/label scan (per
/// [AssetLabelRepository.getUnscannedAssetIds], regardless of why it's
/// missing — never attempted, or killed mid-flight by a prior isolate
/// teardown) into [mlWorker] via a throwaway [LocalPhotoWatcherService].
/// Deliberately does not call [LocalPhotoWatcherService.start] — that
/// registers a PhotoManager gallery-change watcher, which has nothing to
/// watch for in a background isolate that tears down at the end of this
/// cycle.
///
/// This is the actual production code path, invoked from
/// [BackgroundWorkerBgService._sweepUnscannedMlAssets] on every background
/// cycle. It's a top-level function — rather than a private method on
/// [BackgroundWorkerBgService] — solely so it can be unit-tested directly,
/// without going through that class's platform-channel-dependent
/// constructor; [visibleForTesting] here is about that extraction, not
/// about this being a test-only helper.
@visibleForTesting
Future<void> sweepUnscannedMlAssets(MlWorkerService mlWorker, AssetLabelRepository labelRepo) {
  return LocalPhotoWatcherService(mlWorker, labelRepo).sweepUnscannedAssets();
}

/// Native entry invoked from the background worker. If renaming or moving this to a different
/// library, make sure to update the entry points and URI in native workers as well
@pragma('vm:entry-point')
Future<void> backgroundSyncNativeEntrypoint() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();

  final (drift, logDB) = await Bootstrap.initDomain(shouldBufferLogs: false, listenStoreUpdates: false);
  final s3Service = S3Service();
  await s3Service.loadFromStorage();
  // This isolate runs in its own FlutterEngine and never executes main(), so it
  // has to construct and register its own GallerySyncService — Dart statics
  // are per-isolate (see GallerySyncService.instance's own doc comment).
  // Without this, every background backup uploads the photo and silently
  // skips the db.gz push. Mirrors main.dart's construction exactly (same
  // documents-directory-relative localDbPath).
  final documentsDir = await getApplicationDocumentsDirectory();
  // Same face_vectors.sqlite main.dart attaches. Without this, every
  // `PersonClustering.assignFace` in this isolate failed on a missing
  // `vectors.cluster_centroids` table and was swallowed by the "Face
  // detection failed" catch — no face scanned in the background ever stored
  // its vector — and hydration could not run here either.
  await VectorStore(drift).attachVectors(path: p.join(documentsDir.path, 'face_vectors.sqlite'));
  FaceVectorHydrationService.instance = FaceVectorHydrationService(drift, s3Service);
  GallerySyncService.instance = GallerySyncService(
    drift,
    s3Service,
    localDbPath: p.join(documentsDir.path, 'immich.sqlite'),
    schedule: const StorePushScheduleStore(),
  );
  await BackgroundWorkerBgService(drift: drift, driftLogger: logDB, s3Service: s3Service).init();
}
