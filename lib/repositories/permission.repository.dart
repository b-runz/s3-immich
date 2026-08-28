import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:permission_handler/permission_handler.dart';

final permissionRepositoryProvider = Provider((ref) {
  return PermissionRepository(ref.watch(permissionApiProvider));
});

class PermissionRepository implements IPermissionRepository {
  final PermissionApi _permissionApi;

  const PermissionRepository(this._permissionApi);

  @override
  Future<bool> hasLocationWhenInUsePermission() {
    return Permission.locationWhenInUse.isGranted;
  }

  @override
  Future<bool> requestLocationWhenInUsePermission() async {
    final result = await Permission.locationWhenInUse.request();
    return result.isGranted;
  }

  @override
  Future<bool> hasLocationAlwaysPermission() {
    return Permission.locationAlways.isGranted;
  }

  @override
  Future<bool> requestLocationAlwaysPermission() async {
    final result = await Permission.locationAlways.request();
    return result.isGranted;
  }

  @override
  Future<bool> openSettings() {
    return openAppSettings();
  }

  @override
  Future<bool> hasManageMediaPermission() {
    return _permissionApi.hasManageMediaPermission();
  }

  @override
  Future<bool> requestManageMediaPermission() {
    return _permissionApi.requestManageMediaPermission();
  }

  @override
  Future<bool> manageMediaPermission() {
    return _permissionApi.manageMediaPermission();
  }

  @override
  Future<({PermissionStatus photos, PermissionStatus videos})> getMediaPermissionStatus() async {
    if (!Platform.isAndroid) {
      final photos = await Permission.photos.status;
      return (photos: photos, videos: photos);
    }
    if ((await DeviceInfoPlugin().androidInfo).version.sdkInt <= 32) {
      final storage = await Permission.storage.status;
      return (photos: storage, videos: storage);
    }
    return (photos: await Permission.photos.status, videos: await Permission.videos.status);
  }

  @override
  Future<({PermissionStatus photos, PermissionStatus videos})> requestMediaPermission() async {
    if (!Platform.isAndroid) {
      final photos = await Permission.photos.request();
      return (photos: photos, videos: photos);
    }
    if ((await DeviceInfoPlugin().androidInfo).version.sdkInt <= 32) {
      final storage = await Permission.storage.request();
      return (photos: storage, videos: storage);
    }
    return (photos: await Permission.photos.request(), videos: await Permission.videos.request());
  }
}

abstract interface class IPermissionRepository {
  Future<bool> hasLocationWhenInUsePermission();
  Future<bool> requestLocationWhenInUsePermission();
  Future<bool> hasLocationAlwaysPermission();
  Future<bool> requestLocationAlwaysPermission();
  Future<bool> openSettings();
  Future<bool> hasManageMediaPermission();
  Future<bool> requestManageMediaPermission();
  Future<bool> manageMediaPermission();

  /// The raw, *uncollapsed* media-permission statuses.
  ///
  /// Deliberately not routed through `GalleryPermissionNotifier`: that notifier
  /// rewrites Android 14's partial "Select photos" access
  /// (`PermissionStatus.limited`) to `PermissionStatus.granted` before it
  /// reaches its state, which would make the backup-readiness gate's stricter
  /// rule dead code. See
  /// docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md.
  ///
  /// On Android <= 32 both fields carry `Permission.storage`'s status, mirroring
  /// the sdkInt branch in `GalleryPermissionNotifier`.
  Future<({PermissionStatus photos, PermissionStatus videos})> getMediaPermissionStatus();

  /// Requests media access and returns the raw resulting statuses. Same
  /// caveats as [getMediaPermissionStatus].
  Future<({PermissionStatus photos, PermissionStatus videos})> requestMediaPermission();
}
