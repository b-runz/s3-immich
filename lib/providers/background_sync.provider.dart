import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/utils/background_sync.dart';
import 'package:immich_mobile/domain/utils/remote_sync_failure_tracker.dart';
import 'package:immich_mobile/providers/backup/drift_backup.provider.dart';
import 'package:immich_mobile/providers/sync_status.provider.dart';

final remoteSyncFailureTrackerProvider = Provider<RemoteSyncFailureTracker>(
  (ref) => RemoteSyncFailureTracker(const StoreRemoteSyncFailureStore()),
);

final backgroundSyncProvider = Provider<BackgroundSyncManager>((ref) {
  final syncStatusNotifier = ref.read(syncStatusProvider.notifier);
  final failureTracker = ref.read(remoteSyncFailureTrackerProvider);

  // One transient failure must not light the backup badge; only a streak of
  // failed pulls does (see [RemoteSyncFailureTracker]). The error is therefore
  // *not* cleared when a pull starts — it stays until a pull succeeds — or the
  // backup page, which pulls on open, would hide the very error it was opened
  // to show.
  void recordRemoteSyncResult(bool success) {
    final failing = failureTracker.record(success);
    final backupProvider = ref.read(driftBackupProvider.notifier);
    if (backupProvider.mounted) {
      backupProvider.updateError(failing ? BackupError.syncFailed : BackupError.none);
    }
  }

  final manager = BackgroundSyncManager(
    onRemoteSyncStart: syncStatusNotifier.startRemoteSync,
    onRemoteSyncComplete: (isSuccess) {
      syncStatusNotifier.completeRemoteSync();
      recordRemoteSyncResult(isSuccess == true);
    },
    onRemoteSyncError: (error) {
      syncStatusNotifier.errorRemoteSync(error);
      recordRemoteSyncResult(false);
    },
    onLocalSyncStart: syncStatusNotifier.startLocalSync,
    onLocalSyncComplete: syncStatusNotifier.completeLocalSync,
    onLocalSyncError: syncStatusNotifier.errorLocalSync,
    onHashingStart: syncStatusNotifier.startHashJob,
    onHashingComplete: syncStatusNotifier.completeHashJob,
    onHashingError: syncStatusNotifier.errorHashJob,
    onCloudIdSyncStart: syncStatusNotifier.startCloudIdSync,
    onCloudIdSyncComplete: syncStatusNotifier.completeCloudIdSync,
    onCloudIdSyncError: syncStatusNotifier.errorCloudIdSync,
  );
  ref.onDispose(manager.cancel);
  return manager;
});
