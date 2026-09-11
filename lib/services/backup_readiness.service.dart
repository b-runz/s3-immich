import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:logging/logging.dart';
import 'package:permission_handler/permission_handler.dart';

/// The OS-level settings the app refuses to run without: the three background
/// photo backup depends on, plus [mediaManagement], which lets a delete remove
/// the device copy without Android's per-batch confirmation dialog.
///
/// See docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md for
/// why each one is here and what breaks when it isn't set.
enum BackupRequirement { batteryOptimization, backgroundData, mediaAccess, mediaManagement }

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
      BackupRequirement.mediaManagement: await _checkMediaManagement(),
    });
  }

  /// Shows the one-tap battery-optimization exemption dialog.
  ///
  /// None of the fix methods rethrow: they are called from button handlers on a
  /// page that has no route out, and the caller re-checks afterwards anyway.
  Future<void> fixBatteryOptimization() async {
    try {
      await _permissionApi.requestIgnoreBatteryOptimizations();
    } catch (e, st) {
      _log.warning('battery-optimization request failed', e, st);
    }
  }

  Future<void> fixBackgroundData() async {
    try {
      await _permissionApi.openBackgroundDataSettings();
    } catch (e, st) {
      _log.warning('opening background-data settings failed', e, st);
    }
  }

  Future<void> fixMediaAccess(RequirementState current) async {
    try {
      if (current == RequirementState.permanentlyDenied) {
        await _permissionRepository.openSettings();
        return;
      }
      final result = await _permissionRepository.requestMediaPermission();
      if (mediaStateOf(result.photos, result.videos) != RequirementState.satisfied) {
        // The picker can come back with partial access, or with a denial the OS
        // will not ask about again. Either way the settings screen is the only
        // remaining route to "Allow all".
        await _permissionRepository.openSettings();
      }
    } catch (e, st) {
      _log.warning('media-access request failed', e, st);
    }
  }

  /// `MANAGE_MEDIA` has no in-app request dialog — Android only offers a
  /// settings toggle (`Settings.ACTION_REQUEST_MANAGE_MEDIA`), which this
  /// opens; the page's resume-driven re-check picks up the result.
  Future<void> fixMediaManagement() async {
    try {
      await _permissionRepository.requestManageMediaPermission();
    } catch (e, st) {
      _log.warning('media-management request failed', e, st);
    }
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

  /// Satisfied wherever the permission does not exist (Android <= 11, iOS):
  /// the native delegate answers `false` there forever, which without the
  /// support check would make the gate unpassable on those devices.
  Future<RequirementState> _checkMediaManagement() async {
    try {
      if (!await _permissionRepository.isManageMediaSupported()) {
        return RequirementState.satisfied;
      }
      final granted = await _permissionRepository.hasManageMediaPermission();
      return granted ? RequirementState.satisfied : RequirementState.unsatisfied;
    } catch (e, st) {
      _log.warning('media-management check failed — treating as satisfied', e, st);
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
