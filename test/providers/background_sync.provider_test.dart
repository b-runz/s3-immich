import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/utils/remote_sync_failure_tracker.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/drift_backup.provider.dart';
import 'package:immich_mobile/services/background_upload.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:mocktail/mocktail.dart';

class MockGallerySyncService extends Mock implements GallerySyncService {}

class MockForegroundUploadService extends Mock implements ForegroundUploadService {}

class MockBackgroundUploadService extends Mock implements BackgroundUploadService {}

void main() {
  late MockGallerySyncService sync;
  late ProviderContainer container;

  setUp(() {
    sync = MockGallerySyncService();
    GallerySyncService.instance = sync;
    container = ProviderContainer(
      overrides: [
        foregroundUploadServiceProvider.overrideWithValue(MockForegroundUploadService()),
        backgroundUploadServiceProvider.overrideWithValue(MockBackgroundUploadService()),
        remoteSyncFailureTrackerProvider.overrideWithValue(RemoteSyncFailureTracker(InMemoryRemoteSyncFailureStore())),
      ],
    );
    // Keep the notifier alive for the whole test, as the app's widget tree does.
    container.listen(driftBackupProvider, (_, __) {});
  });

  tearDown(() {
    container.dispose();
    GallerySyncService.instance = null;
  });

  BackupError error() => container.read(driftBackupProvider).error;

  Future<void> pullReturning(PullOutcome outcome) {
    when(() => sync.pull()).thenAnswer((_) async => outcome);
    return container.read(backgroundSyncProvider).syncRemote();
  }

  test('two failed pulls in a row leave the backup error clear', () async {
    await pullReturning(PullOutcome.failed);
    await pullReturning(PullOutcome.failed);
    expect(error(), BackupError.none);
  });

  test('three failed pulls in a row set the backup error', () async {
    for (var i = 0; i < 3; i++) {
      await pullReturning(PullOutcome.failed);
    }
    expect(error(), BackupError.syncFailed);
  });

  test('a lit error survives the start of the next pull and clears when it succeeds', () async {
    for (var i = 0; i < 3; i++) {
      await pullReturning(PullOutcome.failed);
    }
    final completer = Completer<PullOutcome>();
    when(() => sync.pull()).thenAnswer((_) => completer.future);
    final inFlight = container.read(backgroundSyncProvider).syncRemote();
    await Future<void>.delayed(Duration.zero);
    expect(error(), BackupError.syncFailed, reason: 'starting a pull must not hide the error');

    completer.complete(PullOutcome.unioned);
    await inFlight;
    expect(error(), BackupError.none);
  });

  test('a successful pull between failures breaks the streak', () async {
    await pullReturning(PullOutcome.failed);
    await pullReturning(PullOutcome.failed);
    await pullReturning(PullOutcome.noRemote);
    await pullReturning(PullOutcome.failed);
    await pullReturning(PullOutcome.failed);
    expect(error(), BackupError.none);
  });
}
