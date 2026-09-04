// ignore_for_file: constant_identifier_names

import 'dart:async';

import 'package:immich_mobile/infrastructure/repositories/sync_api.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_migration.repository.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:logging/logging.dart';

// TODO(unified-model): restored in Tasks 8-10 — this service wrote the Immich sync stream into
// remote_asset/local_asset/trashed_local_asset via SyncStreamRepository,
// DriftLocalAssetRepository and DriftTrashedLocalAssetRepository, all deleted with the old
// schema. Its replacement is the add-only union pull/push in gallery_sync.service.dart. The
// original implementation is at `git show 442babfa:lib/domain/services/sync_stream.service.dart`.
const _unimplemented = 'TODO(unified-model): restored in Tasks 8-10';

enum SyncMigrationTask {
  v20260128_ResetExifV1, // EXIF table has incorrect width and height information.
  v20260128_CopyExifWidthHeightToAsset, // Asset table has incorrect width and height for video ratio calculations.
  v20260128_ResetAssetV1, // Asset v2.5.0 has width and height information that were edited assets.
  v20260597_ResetAssetV1AssetV2, // Assets didn't include the uploadedAt column.
}

class SyncStreamService {
  // ignore: unused_field
  final Logger _logger = Logger('SyncStreamService');

  // ignore: unused_field
  final SyncApiRepository _syncApiRepository;
  // final SyncStreamRepository _syncStreamRepository;
  // final DriftLocalAssetRepository _localAssetRepository;
  // final DriftTrashedLocalAssetRepository _trashedLocalAssetRepository;
  // ignore: unused_field
  final AssetMediaRepository _assetMediaRepository;
  // ignore: unused_field
  final IPermissionRepository _permissionRepository;
  // ignore: unused_field
  final SyncMigrationRepository _syncMigrationRepository;
  // ignore: unused_field
  final ApiService _api;
  final bool Function()? _cancelChecker;

  SyncStreamService({
    required this._syncApiRepository,
    // required this._syncStreamRepository,
    // required this._localAssetRepository,
    // required this._trashedLocalAssetRepository,
    required this._assetMediaRepository,
    required this._permissionRepository,
    required this._syncMigrationRepository,
    required this._api,
    this._cancelChecker,
  });

  bool get isCancelled => _cancelChecker?.call() ?? false;

  Future<bool> sync() async {
    throw UnimplementedError(_unimplemented);
  }

  Future<void> handleWsAssetUploadReadyV1Batch(List<dynamic> batchData) async {
    throw UnimplementedError(_unimplemented);
  }

  Future<void> handleWsAssetUploadReadyV2Batch(List<dynamic> batchData) async {
    throw UnimplementedError(_unimplemented);
  }

  Future<void> handleWsAssetEditReadyV1(dynamic data) async {
    throw UnimplementedError(_unimplemented);
  }

  Future<void> handleWsAssetEditReadyV2(dynamic data) async {
    throw UnimplementedError(_unimplemented);
  }
}
