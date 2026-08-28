import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';

void main() {
  group('PermissionApi generated surface', () {
    test('BackgroundDataStatus keeps the ordinal order the native codec relies on', () {
      expect(BackgroundDataStatus.values, [
        BackgroundDataStatus.unrestricted,
        BackgroundDataStatus.restricted,
        BackgroundDataStatus.unknown,
      ]);
      expect(BackgroundDataStatus.unrestricted.index, 0);
      expect(BackgroundDataStatus.restricted.index, 1);
      expect(BackgroundDataStatus.unknown.index, 2);
    });

    test('exposes the four backup-readiness methods with the expected signatures', () {
      final api = PermissionApi();
      expect(api.isIgnoringBatteryOptimizations, isA<Future<bool> Function()>());
      expect(api.requestIgnoreBatteryOptimizations, isA<Future<bool> Function()>());
      expect(api.getBackgroundDataStatus, isA<Future<BackgroundDataStatus> Function()>());
      expect(api.openBackgroundDataSettings, isA<Future<void> Function()>());
    });
  });
}
