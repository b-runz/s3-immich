import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';

// TODO(unified-model): restored in Task 6/7 — every method below reads through
// RemoteAssetRepository / DriftLocalAssetRepository, which were deleted with the old schema.
// The signatures are kept so callers still compile; the bodies come back with the new
// repositories. Original bodies are preserved as comments beside each throw.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

class AssetService {
  // final RemoteAssetRepository _remoteAssetRepository;
  // final DriftLocalAssetRepository _localAssetRepository;

  // const AssetService({required this._remoteAssetRepository, required this._localAssetRepository});
  const AssetService();

  Future<BaseAsset?> getAsset(BaseAsset asset) {
    // final id = asset is LocalAsset ? asset.id : (asset as RemoteAsset).id;
    // return asset is LocalAsset ? _localAssetRepository.get(id) : _remoteAssetRepository.get(id);
    throw UnimplementedError(_unimplemented);
  }

  Stream<BaseAsset?> watchAsset(BaseAsset asset) {
    // final id = asset is LocalAsset ? asset.id : (asset as RemoteAsset).id;
    // return asset is LocalAsset ? _localAssetRepository.watch(id) : _remoteAssetRepository.watch(id);
    throw UnimplementedError(_unimplemented);
  }

  Future<List<LocalAsset?>> getLocalAssetsByChecksum(String checksum) {
    // return _localAssetRepository.getByChecksum(checksum);
    throw UnimplementedError(_unimplemented);
  }

  Future<RemoteAsset?> getRemoteAssetByChecksum(String checksum) {
    // return _remoteAssetRepository.getByChecksum(checksum);
    throw UnimplementedError(_unimplemented);
  }

  Future<RemoteAsset?> getRemoteAsset(String id) {
    // return _remoteAssetRepository.get(id);
    throw UnimplementedError(_unimplemented);
  }

  Future<List<RemoteAsset>> getStack(RemoteAsset asset) async {
    // if (asset.stackId == null) {
    //   return const [];
    // }
    //
    // final stack = await _remoteAssetRepository.getStackChildren(asset);
    // // Include the primary asset in the stack as the first item
    // return [asset, ...stack];
    throw UnimplementedError(_unimplemented);
  }

  Future<ExifInfo?> getExif(BaseAsset asset) async {
    // if (!asset.hasRemote) {
    //   return null;
    // }
    //
    // final id = asset is LocalAsset ? asset.remoteId! : (asset as RemoteAsset).id;
    // return _remoteAssetRepository.getExif(id);
    throw UnimplementedError(_unimplemented);
  }

  Future<List<(String, String)>> getPlaces(String userId) {
    // return _remoteAssetRepository.getPlaces(userId);
    throw UnimplementedError(_unimplemented);
  }

  Future<(int local, int remote)> getAssetCounts() async {
    // return (await _localAssetRepository.getCount(), await _remoteAssetRepository.getCount());
    throw UnimplementedError(_unimplemented);
  }

  Future<int> getLocalHashedCount() {
    // return _localAssetRepository.getHashedCount();
    throw UnimplementedError(_unimplemented);
  }

  Future<List<LocalAlbum>> getSourceAlbums(String localAssetId, {BackupSelection? backupSelection}) {
    // return _localAssetRepository.getSourceAlbums(localAssetId, backupSelection: backupSelection);
    throw UnimplementedError(_unimplemented);
  }
}
