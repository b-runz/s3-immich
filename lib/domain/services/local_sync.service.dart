import 'dart:async';

import 'package:collection/collection.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/utils/datetime_helpers.dart';
import 'package:logging/logging.dart';

// TODO(unified-model): restored in Task 6/7 — every step of the local sync reads and writes
// DriftLocalAlbumRepository / DriftLocalAssetRepository / DriftTrashedLocalAssetRepository (and
// the TrashedAsset record they declared), all deleted with the old schema. The public method
// shapes are kept so callers compile; the implementations are at
// `git show 442babfa:lib/domain/services/local_sync.service.dart`.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

class LocalSyncService {
  // final DriftLocalAlbumRepository _localAlbumRepository;
  // final DriftLocalAssetRepository _localAssetRepository;
  // ignore: unused_field
  final NativeSyncApi _nativeSyncApi;
  // final DriftTrashedLocalAssetRepository _trashedLocalAssetRepository;
  // ignore: unused_field
  final AssetMediaRepository _assetMediaRepository;
  // ignore: unused_field
  final IPermissionRepository _permissionRepository;
  // ignore: unused_field
  final Logger _log = Logger("DeviceSyncService");

  LocalSyncService({
    // required this._localAlbumRepository,
    // required this._localAssetRepository,
    required this._nativeSyncApi,
    // required this._trashedLocalAssetRepository,
    required this._assetMediaRepository,
    required this._permissionRepository,
  });

  Future<void> sync({bool full = false}) async {
    throw UnimplementedError(_unimplemented);
  }

  Future<void> fullSync() async {
    throw UnimplementedError(_unimplemented);
  }

  Future<void> addAlbum(LocalAlbum album) async {
    throw UnimplementedError(_unimplemented);
  }

  Future<void> removeAlbum(LocalAlbum a) async {
    throw UnimplementedError(_unimplemented);
  }

  FutureOr<bool> updateAlbum(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    throw UnimplementedError(_unimplemented);
  }

  Future<bool> checkAddition(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    throw UnimplementedError(_unimplemented);
  }

  Future<bool> fullDiff(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    throw UnimplementedError(_unimplemented);
  }

  Future<void> processTrashedAssets(Map<String, List<PlatformAsset>> trashedAssetMap) async {
    throw UnimplementedError(_unimplemented);
  }
}

// extension on Iterable<PlatformAlbum> {
//   List<LocalAlbum> toLocalAlbums() {
//     return map(
//       (e) => LocalAlbum(
//         id: e.id,
//         name: e.name,
//         updatedAt: tryFromSecondsSinceEpoch(e.updatedAt, isUtc: true) ?? DateTime.timestamp(),
//         assetCount: e.assetCount,
//         isIosSharedAlbum: e.isCloud,
//       ),
//     ).toList();
//   }
// }
//
// extension on Iterable<PlatformAsset> {
//   List<LocalAsset> toLocalAssets() {
//     return map((e) => e.toLocalAsset()).toList();
//   }
//
//   Iterable<TrashedAsset> toTrashedAssets(String albumId) {
//     return map((e) => (albumId: albumId, asset: e.toLocalAsset()));
//   }
// }

extension PlatformToLocalAsset on PlatformAsset {
  LocalAsset toLocalAsset() => LocalAsset(
    id: id,
    name: name,
    checksum: null,
    type: AssetType.values.elementAtOrNull(type) ?? AssetType.other,
    createdAt: tryFromSecondsSinceEpoch(createdAt, isUtc: true) ?? DateTime.timestamp(),
    updatedAt: tryFromSecondsSinceEpoch(updatedAt, isUtc: true) ?? DateTime.timestamp(),
    width: width,
    height: height,
    durationMs: durationMs,
    isFavorite: isFavorite,
    orientation: orientation,
    playbackStyle: _toPlaybackStyle(playbackStyle),
    adjustmentTime: tryFromSecondsSinceEpoch(adjustmentTime, isUtc: true),
    latitude: latitude,
    longitude: longitude,
    isEdited: false,
  );
}

AssetPlaybackStyle _toPlaybackStyle(PlatformAssetPlaybackStyle style) => switch (style) {
  PlatformAssetPlaybackStyle.unknown => AssetPlaybackStyle.unknown,
  PlatformAssetPlaybackStyle.image => AssetPlaybackStyle.image,
  PlatformAssetPlaybackStyle.video => AssetPlaybackStyle.video,
  PlatformAssetPlaybackStyle.imageAnimated => AssetPlaybackStyle.imageAnimated,
  PlatformAssetPlaybackStyle.livePhoto => AssetPlaybackStyle.livePhoto,
  PlatformAssetPlaybackStyle.videoLooping => AssetPlaybackStyle.videoLooping,
};
