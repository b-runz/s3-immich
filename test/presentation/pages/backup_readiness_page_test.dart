import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/presentation/pages/backup_readiness.page.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../widget_tester_extensions.dart';

class MockBackupReadinessService extends Mock implements BackupReadinessService {}

/// Nothing satisfied. Every test here deliberately stays *not ready*: the
/// navigate-on-ready path needs a real router, so it is verified on device
/// (Task 6) rather than here.
const _allBlocked = BackupReadiness({
  BackupRequirement.batteryOptimization: RequirementState.unsatisfied,
  BackupRequirement.backgroundData: RequirementState.unsatisfied,
  BackupRequirement.mediaAccess: RequirementState.unsatisfied,
  BackupRequirement.mediaManagement: RequirementState.unsatisfied,
});

void main() {
  late MockBackupReadinessService service;

  setUpAll(() {
    // fixMediaAccess takes a non-nullable enum, so mocktail's any() needs a
    // fallback instance to hand around while matching.
    registerFallbackValue(RequirementState.unsatisfied);
  });

  setUp(() {
    service = MockBackupReadinessService();
    when(() => service.check()).thenAnswer((_) async => _allBlocked);
    when(() => service.fixBatteryOptimization()).thenAnswer((_) async {});
    when(() => service.fixBackgroundData()).thenAnswer((_) async {});
    when(() => service.fixMediaAccess(any())).thenAnswer((_) async {});
    when(() => service.fixMediaManagement()).thenAnswer((_) async {});
  });

  Future<void> pumpPage(WidgetTester tester) async {
    // Four rows no longer fit the default 800x600 test viewport, and a ListView
    // never builds children that far below the fold — so the row-count
    // assertions need a phone-shaped surface.
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpConsumerWidget(
      const BackupReadinessPage(),
      overrides: [backupReadinessServiceProvider.overrideWithValue(service)],
    );
    await tester.pumpAndSettle();
  }

  group('BackupReadinessPage', () {
    testWidgets('renders one row per requirement, each with its why-line', (tester) async {
      await pumpPage(tester);

      expect(find.text('Battery optimisation exemption'), findsOneWidget);
      expect(find.text('Unrestricted background data'), findsOneWidget);
      expect(find.text('Full photo & video access'), findsOneWidget);
      expect(find.text('Media management'), findsOneWidget);
      expect(
        find.textContaining('every upload fails with a DNS error'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Fix'), findsNWidgets(4));
    });

    testWidgets('shows no Fix button for a requirement that is already satisfied', (tester) async {
      when(() => service.check()).thenAnswer(
        (_) async => const BackupReadiness({
          BackupRequirement.batteryOptimization: RequirementState.satisfied,
          BackupRequirement.backgroundData: RequirementState.unsatisfied,
          BackupRequirement.mediaAccess: RequirementState.unsatisfied,
          BackupRequirement.mediaManagement: RequirementState.unsatisfied,
        }),
      );

      await pumpPage(tester);

      expect(find.widgetWithText(FilledButton, 'Fix'), findsNWidgets(3));
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsNWidgets(3));
    });

    testWidgets('the Media management Fix button dispatches to fixMediaManagement', (tester) async {
      await pumpPage(tester);

      // The fourth row is below the fold in the default 800x600 test viewport.
      final fix = find.widgetWithText(FilledButton, 'Fix').at(3);
      await tester.ensureVisible(fix);
      await tester.pumpAndSettle();
      await tester.tap(fix);
      await tester.pumpAndSettle();

      verify(() => service.fixMediaManagement()).called(1);
    });

    testWidgets('the background-data Fix button dispatches to fixBackgroundData', (tester) async {
      await pumpPage(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Fix').at(1));
      await tester.pumpAndSettle();

      verify(() => service.fixBackgroundData()).called(1);
      verifyNever(() => service.fixBatteryOptimization());
    });

    testWidgets('the media Fix button passes the row\'s current state through', (tester) async {
      when(() => service.check()).thenAnswer(
        (_) async => const BackupReadiness({
          BackupRequirement.batteryOptimization: RequirementState.unsatisfied,
          BackupRequirement.backgroundData: RequirementState.unsatisfied,
          BackupRequirement.mediaAccess: RequirementState.permanentlyDenied,
        }),
      );

      await pumpPage(tester);

      // The third row is below the fold in the default 800x600 test viewport.
      final mediaFix = find.widgetWithText(FilledButton, 'Fix').at(2);
      await tester.ensureVisible(mediaFix);
      await tester.pumpAndSettle();
      await tester.tap(mediaFix);
      await tester.pumpAndSettle();

      verify(() => service.fixMediaAccess(RequirementState.permanentlyDenied)).called(1);
    });

    testWidgets('re-checks on resume, because every Fix leaves for a Settings screen', (tester) async {
      await pumpPage(tester);
      verify(() => service.check()).called(1);

      // Flutter asserts legal lifecycle transitions, so walk the full documented
      // path out and back rather than jumping straight to resumed. Driving it
      // through the binding also proves the page registered its observer.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      verify(() => service.check()).called(1);
    });
  });
}
