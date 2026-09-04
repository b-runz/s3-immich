import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';

// TODO(unified-model): restored in Task 6/7 — DriftLocalAlbumRepository (and the
// SortLocalAlbumsBy enum it declared) went with the old schema. Signatures are kept so
// callers compile; the `sortBy` parameter comes back with the repository.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

class LocalAlbumService {
  // final DriftLocalAlbumRepository _repository;

  // const LocalAlbumService(this._repository);
  const LocalAlbumService();

  // Future<List<LocalAlbum>> getAll({Set<SortLocalAlbumsBy> sortBy = const {}}) {
  //   return _repository.getAll(sortBy: sortBy);
  // }
  Future<List<LocalAlbum>> getAll() {
    throw UnimplementedError(_unimplemented);
  }

  Future<LocalAsset?> getThumbnail(String albumId) {
    // return _repository.getThumbnail(albumId);
    throw UnimplementedError(_unimplemented);
  }

  Future<void> update(LocalAlbum album) {
    // return _repository.upsert(album);
    throw UnimplementedError(_unimplemented);
  }

  Future<int> getCount() {
    // return _repository.getCount();
    throw UnimplementedError(_unimplemented);
  }

  Future<void> unlinkRemoteAlbum(String id) async {
    // return _repository.unlinkRemoteAlbum(id);
    throw UnimplementedError(_unimplemented);
  }

  Future<void> linkRemoteAlbum(String localAlbumId, String remoteAlbumId) async {
    // return _repository.linkRemoteAlbum(localAlbumId, remoteAlbumId);
    throw UnimplementedError(_unimplemented);
  }

  Future<List<LocalAlbum>> getBackupAlbums() {
    // return _repository.getBackupAlbums();
    throw UnimplementedError(_unimplemented);
  }
}
