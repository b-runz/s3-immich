// ignore_for_file: constant_identifier_names

import 'dart:async';

import 'package:immich_mobile/infrastructure/repositories/sync_api.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_migration.repository.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:logging/logging.dart';

enum SyncMigrationTask {
  v20260128_ResetExifV1, // EXIF table has incorrect width and height information.
  v20260128_CopyExifWidthHeightToAsset, // Asset table has incorrect width and height for video ratio calculations.
  v20260128_ResetAssetV1, // Asset v2.5.0 has width and height information that were edited assets.
  v20260597_ResetAssetV1AssetV2, // Assets didn't include the uploadedAt column.
}

/// Replaces the pre-rewrite Immich websocket sync-stream protocol (server
/// version check, `SyncApiRepository.streamChanges`, per-entity-type WS
/// batch handlers writing into `remote_asset`/`local_asset`/
/// `trashed_local_asset` via `SyncStreamRepository`,
/// `DriftLocalAssetRepository` and `DriftTrashedLocalAssetRepository`) with
/// the add-only union pull against S3 — see
/// `gallery_sync.service.dart`'s `GallerySyncService.pull`. This fork has no
/// Immich server to stream changes from, so [sync] simply delegates to it.
/// Original implementation: `git show
/// 442babfa:lib/domain/services/sync_stream.service.dart`.
///
/// The `handleWsAsset*` methods below are unreachable in this fork —
/// nothing produces `SyncEntityType` websocket events without a real
/// server — and are already no-ops at the `BackgroundSyncManager` level
/// (`syncWebsocketBatchV1` and friends in `background_sync.dart`). They stay
/// here, also as no-ops, only because [SyncStreamService] is still
/// constructed and [sync] is still called from `migrate_cloud_ids.dart`.
class SyncStreamService {
  final Logger _logger = Logger('SyncStreamService');

  // ignore: unused_field
  final SyncApiRepository _syncApiRepository;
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
    required this._assetMediaRepository,
    required this._permissionRepository,
    required this._syncMigrationRepository,
    required this._api,
    this._cancelChecker,
  });

  bool get isCancelled => _cancelChecker?.call() ?? false;

  Future<bool> sync() async {
    final outcome = await GallerySyncService.instance?.pull();
    final success = outcome == PullOutcome.unioned || outcome == PullOutcome.noRemote;
    if (!success) {
      _logger.warning('sync() pull did not complete successfully: $outcome');
    }
    return success;
  }

  Future<void> handleWsAssetUploadReadyV1Batch(List<dynamic> batchData) async {}

  Future<void> handleWsAssetUploadReadyV2Batch(List<dynamic> batchData) async {}

  Future<void> handleWsAssetEditReadyV1(dynamic data) async {}

  Future<void> handleWsAssetEditReadyV2(dynamic data) async {}
}
