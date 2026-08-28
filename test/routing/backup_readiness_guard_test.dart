import 'package:auto_route/auto_route.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/routing/backup_readiness_guard.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';
import 'package:mocktail/mocktail.dart';

class MockBackupReadinessService extends Mock implements BackupReadinessService {}

class MockNavigationResolver extends Mock implements NavigationResolver {}

class MockStackRouter extends Mock implements StackRouter {}

/// Exposes the container's own [Ref] so the guard can be built exactly as
/// `router.dart` builds it (`BackupReadinessGuard(ref)`).
final _refProvider = Provider<Ref>((ref) => ref);

const _ready = BackupReadiness({
  BackupRequirement.batteryOptimization: RequirementState.satisfied,
  BackupRequirement.backgroundData: RequirementState.satisfied,
  BackupRequirement.mediaAccess: RequirementState.satisfied,
});

const _blocked = BackupReadiness({
  BackupRequirement.batteryOptimization: RequirementState.satisfied,
  BackupRequirement.backgroundData: RequirementState.unsatisfied,
  BackupRequirement.mediaAccess: RequirementState.satisfied,
});

void main() {
  late MockBackupReadinessService service;
  late MockNavigationResolver resolver;
  late MockStackRouter router;
  late ProviderContainer container;
  late BackupReadinessGuard sut;

  setUpAll(() {
    registerFallbackValue(const BackupReadinessRoute());
  });

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    service = MockBackupReadinessService();
    resolver = MockNavigationResolver();
    router = MockStackRouter();
    when(() => resolver.next(any())).thenReturn(null);
    when(() => router.push(any())).thenAnswer((_) async => null);
    container = ProviderContainer(
      overrides: [backupReadinessServiceProvider.overrideWithValue(service)],
    );
    sut = BackupReadinessGuard(container.read(_refProvider));
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    container.dispose();
  });

  group('BackupReadinessGuard', () {
    test('lets navigation through when every requirement is satisfied', () async {
      when(() => service.check()).thenAnswer((_) async => _ready);

      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      verify(() => resolver.next(true)).called(1);
      verifyNever(() => router.push(any()));
    });

    test('blocks navigation and pushes the gate page when a requirement is unsatisfied', () async {
      when(() => service.check()).thenAnswer((_) async => _blocked);

      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      verify(() => resolver.next(false)).called(1);
      verify(() => router.push(any())).called(1);
    });

    test('latches once ready, so later navigations make no platform calls at all', () async {
      when(() => service.check()).thenAnswer((_) async => _ready);

      sut.onNavigation(resolver, router);
      await pumpEventQueue();
      sut.onNavigation(resolver, router);
      await pumpEventQueue();
      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      // Without the latch this guard would re-run three Pigeon round trips on
      // every single route push in the app.
      verify(() => service.check()).called(1);
      verify(() => resolver.next(true)).called(3);
    });

    test('does not latch while still blocked', () async {
      when(() => service.check()).thenAnswer((_) async => _blocked);

      sut.onNavigation(resolver, router);
      await pumpEventQueue();
      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      verify(() => service.check()).called(2);
    });

    test('is inert on iOS — resolves true without touching the service', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      verify(() => resolver.next(true)).called(1);
      verifyNever(() => service.check());
    });
  });
}
