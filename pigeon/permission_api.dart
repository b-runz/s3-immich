import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/permission_api.g.dart',
    swiftOut: 'ios/Runner/Permission/PermissionApi.g.swift',
    swiftOptions: SwiftOptions(),
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.permission'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
/// Whether the OS currently lets this app use the network while it is in the
/// background / on a metered connection.
///
/// `unknown` is reported when the platform cannot answer (a future OS change,
/// an OEM oddity, a non-Android platform); the Dart side treats it as
/// satisfied — see the error-handling fuse in
/// docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md.
enum BackgroundDataStatus { unrestricted, restricted, unknown }

@HostApi()
abstract class PermissionApi {
  bool hasManageMediaPermission();

  @async
  bool requestManageMediaPermission();

  @async
  bool manageMediaPermission();

  /// `PowerManager.isIgnoringBatteryOptimizations(packageName)`.
  bool isIgnoringBatteryOptimizations();

  /// Shows the one-tap `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` system
  /// dialog and returns the state *after* the dialog closes. The dialog always
  /// reports `RESULT_CANCELED`, so the result code is ignored and
  /// `isIgnoringBatteryOptimizations()` is re-read instead.
  @async
  bool requestIgnoreBatteryOptimizations();

  /// `ConnectivityManager.getRestrictBackgroundStatus()`.
  BackgroundDataStatus getBackgroundDataStatus();

  /// Opens `ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS` for this
  /// package. Fire-and-forget: there is no activity result to wait on, and the
  /// gate page's resume-driven re-check is what notices the change.
  void openBackgroundDataSettings();
}
