import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/providers/infrastructure/store.provider.dart';
import 'package:immich_mobile/repositories/drift_album_api_repository.dart';
import 'package:logging/logging.dart';

// TODO(unified-model): restored in Task 6/7 — every method of this service reads and writes
// through DriftLocalAlbumRepository / DriftRemoteAlbumRepository, both deleted with the old
// schema. The bodies are commented out rather than faked; the originals are at
// `git show 442babfa:lib/domain/services/sync_linked_album.service.dart`.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

final syncLinkedAlbumServiceProvider = Provider(
  // (ref) => SyncLinkedAlbumService(
  //   ref.watch(localAlbumRepository),
  //   ref.watch(remoteAlbumRepository),
  //   ref.watch(driftAlbumApiRepositoryProvider),
  //   ref.watch(storeServiceProvider),
  // ),
  (ref) => SyncLinkedAlbumService(ref.watch(driftAlbumApiRepositoryProvider), ref.watch(storeServiceProvider)),
);

class SyncLinkedAlbumService {
  // final DriftLocalAlbumRepository _localAlbumRepository;
  // final DriftRemoteAlbumRepository _remoteAlbumRepository;
  // ignore: unused_field
  final DriftAlbumApiRepository _albumApiRepository;
  // ignore: unused_field
  final StoreService _storeService;

  // SyncLinkedAlbumService(
  //   this._localAlbumRepository,
  //   this._remoteAlbumRepository,
  //   this._albumApiRepository,
  //   this._storeService,
  // );
  SyncLinkedAlbumService(this._albumApiRepository, this._storeService);

  final _log = Logger("SyncLinkedAlbumService");

  Future<void> syncLinkedAlbums(String userId) async {
    _log.fine('syncLinkedAlbums is unavailable until the unified asset model lands');
    throw UnimplementedError(_unimplemented);
  }

  Future<void> manageLinkedAlbums(List<LocalAlbum> localAlbums, String ownerId) async {
    _log.fine('manageLinkedAlbums is unavailable until the unified asset model lands');
    throw UnimplementedError(_unimplemented);
  }
}
