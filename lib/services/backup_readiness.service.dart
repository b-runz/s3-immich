import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:logging/logging.dart';
import 'package:permission_handler/permission_handler.dart';

/// The three OS-level settings background photo backup depends on.
///
/// See docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md for
/// why each one is here and what breaks when it isn't set.
enum BackupRequirement { batteryOptimization, backgroundData, mediaAccess }

enum RequirementState {
  satisfied,

  /// Not set, but still fixable in-app (a system dialog or a deep link).
  unsatisfied,

  /// The OS will no longer show a request dialog — only app settings can fix
  /// it. For readiness purposes this is just another flavour of unsatisfied.
  permanentlyDenied,
}

class BackupReadiness {
  final Map<BackupRequirement, RequirementState> states;

  const BackupReadiness(this.states);

  /// A requirement with no recorded state defaults to satisfied, so an
  /// incomplete map can never block the app. Same fuse as the try/catch paths
  /// in [BackupReadinessService].
  RequirementState stateOf(BackupRequirement requirement) => states[requirement] ?? RequirementState.satisfied;

  bool get isReady => BackupRequirement.values.every((r) => stateOf(r) == RequirementState.satisfied);
}

final backupReadinessServiceProvider = Provider<BackupReadinessService>(
  (ref) => BackupReadinessService(ref.watch(permissionApiProvider), ref.watch(permissionRepositoryProvider)),
);

class BackupReadinessService {
  final PermissionApi _permissionApi;
  final IPermissionRepository _permissionRepository;
  final Logger _log = Logger('BackupReadinessService');

  BackupReadinessService(this._permissionApi, this._permissionRepository);

  Future<BackupReadiness> check() async {
    return BackupReadiness({
      BackupRequirement.batteryOptimization: await _checkBatteryOptimization(),
      BackupRequirement.backgroundData: await _checkBackgroundData(),
      BackupRequirement.mediaAccess: await _checkMediaAccess(),
    });
  }

  Future<RequirementState> _checkBatteryOptimization() async {
    try {
      final exempt = await _permissionApi.isIgnoringBatteryOptimizations();
      return exempt ? RequirementState.satisfied : RequirementState.unsatisfied;
    } catch (e, st) {
      _log.warning('battery-optimization check failed — treating as satisfied', e, st);
      return RequirementState.satisfied;
    }
  }

  Future<RequirementState> _checkBackgroundData() async {
    try {
      final status = await _permissionApi.getBackgroundDataStatus();
      if (status == BackgroundDataStatus.restricted) {
        return RequirementState.unsatisfied;
      }
      if (status == BackgroundDataStatus.unknown) {
        _log.warning('background-data status unknown — treating as satisfied');
      }
      return RequirementState.satisfied;
    } catch (e, st) {
      _log.warning('background-data check failed — treating as satisfied', e, st);
      return RequirementState.satisfied;
    }
  }

  Future<RequirementState> _checkMediaAccess() async {
    try {
      final status = await _permissionRepository.getMediaPermissionStatus();
      return mediaStateOf(status.photos, status.videos);
    } catch (e, st) {
      _log.warning('media-access check failed — treating as satisfied', e, st);
      return RequirementState.satisfied;
    }
  }

  /// Android 14's partial "Select photos" access reports
  /// `PermissionStatus.limited`, whose `isGranted` is `false` — so it lands in
  /// [RequirementState.unsatisfied], which is the whole point: partial access
  /// silently breaks backup.
  @visibleForTesting
  RequirementState mediaStateOf(PermissionStatus photos, PermissionStatus videos) {
    if (photos.isGranted && videos.isGranted) {
      return RequirementState.satisfied;
    }
    if (photos.isPermanentlyDenied || videos.isPermanentlyDenied) {
      return RequirementState.permanentlyDenied;
    }
    return RequirementState.unsatisfied;
  }
}
