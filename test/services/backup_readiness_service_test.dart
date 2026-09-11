import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:permission_handler/permission_handler.dart';

class MockPermissionApi extends Mock implements PermissionApi {}

class MockPermissionRepository extends Mock implements IPermissionRepository {}

void main() {
  late MockPermissionApi api;
  late MockPermissionRepository permissions;
  late BackupReadinessService sut;

  /// Every requirement satisfied. Individual tests re-stub the one they care
  /// about, so a test only ever states the condition it is actually about.
  void stubAllSatisfied() {
    when(() => api.isIgnoringBatteryOptimizations()).thenAnswer((_) async => true);
    when(() => api.getBackgroundDataStatus()).thenAnswer((_) async => BackgroundDataStatus.unrestricted);
    when(() => permissions.getMediaPermissionStatus()).thenAnswer(
      (_) async => (photos: PermissionStatus.granted, videos: PermissionStatus.granted),
    );
    when(() => permissions.isManageMediaSupported()).thenAnswer((_) async => true);
    when(() => permissions.hasManageMediaPermission()).thenAnswer((_) async => true);
  }

  setUp(() {
    api = MockPermissionApi();
    permissions = MockPermissionRepository();
    sut = BackupReadinessService(api, permissions);
    stubAllSatisfied();
  });

  group('BackupReadinessService.fixMediaManagement', () {
    test('opens the system Media management screen and swallows failures', () async {
      when(() => permissions.requestManageMediaPermission()).thenAnswer((_) async => true);
      await sut.fixMediaManagement();
      verify(() => permissions.requestManageMediaPermission()).called(1);

      when(() => permissions.requestManageMediaPermission()).thenThrow(Exception('no activity'));
      await expectLater(sut.fixMediaManagement(), completes);
    });
  });

  group('BackupReadinessService.check', () {
    test('reports ready when all four requirements are satisfied', () async {
      final readiness = await sut.check();

      expect(readiness.isReady, isTrue);
      expect(readiness.stateOf(BackupRequirement.batteryOptimization), RequirementState.satisfied);
      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.satisfied);
      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.satisfied);
      expect(readiness.stateOf(BackupRequirement.mediaManagement), RequirementState.satisfied);
    });

    // MANAGE_MEDIA: without it every trash of a merged asset puts Android's
    // own confirmation dialog in front of the device-copy removal
    // (`ActionService.trash` -> `MediaStore.createTrashRequest`); with it the
    // same call is silent. Added 2026-09-10 next to the other OS settings
    // rather than as a one-off startup prompt.
    test('blocks when Media management is supported but not granted', () async {
      when(() => permissions.hasManageMediaPermission()).thenAnswer((_) async => false);

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.mediaManagement), RequirementState.unsatisfied);
    });

    test('treats Media management as satisfied where the OS has no such permission', () async {
      // Android 11 and below, and iOS: MediaStore.canManageMedia does not exist,
      // so the delegate would answer false forever and brick the gate.
      when(() => permissions.isManageMediaSupported()).thenAnswer((_) async => false);
      when(() => permissions.hasManageMediaPermission()).thenAnswer((_) async => false);

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.mediaManagement), RequirementState.satisfied);
      verifyNever(() => permissions.hasManageMediaPermission());
    });

    test('treats a thrown Media management check as satisfied and logs a warning', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => permissions.hasManageMediaPermission()).thenThrow(Exception('channel-error'));

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.mediaManagement), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('media-management check failed — treating as satisfied'),
      );
    });

    test('blocks when the app is not exempt from battery optimization', () async {
      when(() => api.isIgnoringBatteryOptimizations()).thenAnswer((_) async => false);

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.batteryOptimization), RequirementState.unsatisfied);
      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.satisfied);
    });

    test('blocks when background data is restricted', () async {
      when(() => api.getBackgroundDataStatus()).thenAnswer((_) async => BackgroundDataStatus.restricted);

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.unsatisfied);
    });

    test('treats an unknown background-data status as satisfied and logs a warning', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.getBackgroundDataStatus()).thenAnswer((_) async => BackgroundDataStatus.unknown);

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('background-data status unknown — treating as satisfied'),
      );
    });

    test('blocks on Android 14 partial "Select photos" access', () async {
      // The load-bearing case: partial access silently breaks backup because the
      // scanner only ever sees the hand-picked photos. PermissionStatus.limited
      // must NOT count as satisfied, unlike GalleryPermissionNotifier.hasPermission.
      when(() => permissions.getMediaPermissionStatus()).thenAnswer(
        (_) async => (photos: PermissionStatus.limited, videos: PermissionStatus.limited),
      );

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.unsatisfied);
    });

    test('blocks when only one of photos/videos is granted', () async {
      when(() => permissions.getMediaPermissionStatus()).thenAnswer(
        (_) async => (photos: PermissionStatus.granted, videos: PermissionStatus.denied),
      );

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.unsatisfied);
    });

    test('reports permanentlyDenied when either media permission is permanently denied', () async {
      when(() => permissions.getMediaPermissionStatus()).thenAnswer(
        (_) async => (photos: PermissionStatus.permanentlyDenied, videos: PermissionStatus.granted),
      );

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.permanentlyDenied);
    });

    test('treats a thrown battery-optimization call as satisfied and logs a warning', () async {
      // The fuse: a broken platform call must not brick the app behind a gate
      // with no bypass. "I could not find out" is satisfied; "I found out and it
      // was bad" is not.
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.isIgnoringBatteryOptimizations()).thenThrow(Exception('channel-error'));

      final readiness = await sut.check();

      expect(readiness.isReady, isTrue);
      expect(readiness.stateOf(BackupRequirement.batteryOptimization), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('battery-optimization check failed — treating as satisfied'),
      );
    });

    test('treats a thrown background-data call as satisfied and logs a warning', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.getBackgroundDataStatus()).thenThrow(Exception('channel-error'));

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('background-data check failed — treating as satisfied'),
      );
    });

    test('treats a thrown media-status read as satisfied and logs a warning', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => permissions.getMediaPermissionStatus()).thenThrow(Exception('plugin missing'));

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('media-access check failed — treating as satisfied'),
      );
    });

    test('one failing requirement does not stop the other two from being read', () async {
      when(() => api.isIgnoringBatteryOptimizations()).thenThrow(Exception('channel-error'));
      when(() => api.getBackgroundDataStatus()).thenAnswer((_) async => BackgroundDataStatus.restricted);

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.unsatisfied);
      verify(() => permissions.getMediaPermissionStatus()).called(1);
    });
  });

  group('BackupReadinessService fix actions', () {
    test('fixBatteryOptimization shows the system exemption dialog', () async {
      when(() => api.requestIgnoreBatteryOptimizations()).thenAnswer((_) async => true);

      await sut.fixBatteryOptimization();

      verify(() => api.requestIgnoreBatteryOptimizations()).called(1);
    });

    test('fixBatteryOptimization swallows and logs a platform failure', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.requestIgnoreBatteryOptimizations()).thenThrow(Exception('NO_ACTIVITY'));

      // Must not rethrow: the page calls this from a button handler and then
      // re-checks; an escaping error would take the gate page down with it.
      await sut.fixBatteryOptimization();

      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('battery-optimization request failed'),
      );
    });

    test('fixBackgroundData opens the background-data settings screen', () async {
      when(() => api.openBackgroundDataSettings()).thenAnswer((_) async {});

      await sut.fixBackgroundData();

      verify(() => api.openBackgroundDataSettings()).called(1);
    });

    test('fixBackgroundData swallows and logs a platform failure', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.openBackgroundDataSettings()).thenThrow(Exception('ACTIVITY_LAUNCH_FAILED'));

      await sut.fixBackgroundData();

      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('opening background-data settings failed'),
      );
    });

    test('fixMediaAccess requests the permission when it is still requestable', () async {
      when(() => permissions.requestMediaPermission()).thenAnswer(
        (_) async => (photos: PermissionStatus.granted, videos: PermissionStatus.granted),
      );
      when(() => permissions.openSettings()).thenAnswer((_) async => true);

      await sut.fixMediaAccess(RequirementState.unsatisfied);

      verify(() => permissions.requestMediaPermission()).called(1);
      verifyNever(() => permissions.openSettings());
    });

    test('fixMediaAccess goes straight to app settings when permanently denied', () async {
      when(() => permissions.openSettings()).thenAnswer((_) async => true);

      await sut.fixMediaAccess(RequirementState.permanentlyDenied);

      verify(() => permissions.openSettings()).called(1);
      verifyNever(() => permissions.requestMediaPermission());
    });

    test('fixMediaAccess falls back to app settings when the request yields only partial access', () async {
      // Tapping "Select photos" in the picker leaves the user still blocked with
      // no obvious next step, so escalate to the settings screen where "Allow
      // all" exists.
      when(() => permissions.requestMediaPermission()).thenAnswer(
        (_) async => (photos: PermissionStatus.limited, videos: PermissionStatus.limited),
      );
      when(() => permissions.openSettings()).thenAnswer((_) async => true);

      await sut.fixMediaAccess(RequirementState.unsatisfied);

      verify(() => permissions.requestMediaPermission()).called(1);
      verify(() => permissions.openSettings()).called(1);
    });

    test('fixMediaAccess swallows and logs a platform failure', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => permissions.requestMediaPermission()).thenThrow(Exception('plugin missing'));

      await sut.fixMediaAccess(RequirementState.unsatisfied);

      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('media-access request failed'),
      );
    });
  });

  group('BackupReadiness', () {
    test('a missing entry defaults to satisfied so a partial map can never block', () {
      const readiness = BackupReadiness({BackupRequirement.mediaAccess: RequirementState.satisfied});

      expect(readiness.stateOf(BackupRequirement.batteryOptimization), RequirementState.satisfied);
      expect(readiness.isReady, isTrue);
    });

    test('is not ready when any single requirement is unsatisfied', () {
      const readiness = BackupReadiness({
        BackupRequirement.batteryOptimization: RequirementState.satisfied,
        BackupRequirement.backgroundData: RequirementState.satisfied,
        BackupRequirement.mediaAccess: RequirementState.permanentlyDenied,
      });

      expect(readiness.isReady, isFalse);
    });
  });
}
