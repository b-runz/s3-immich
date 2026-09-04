import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/local_album.service.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/providers/infrastructure/remote_album.provider.dart';
import 'package:immich_mobile/repositories/drift_album_api_repository.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';

// TODO(unified-model): restored in Task 6/7 — DriftLocalAlbumRepository went with the old schema.
// final localAlbumRepository = Provider<DriftLocalAlbumRepository>(
//   (ref) => DriftLocalAlbumRepository(ref.watch(driftProvider)),
// );

final localAlbumServiceProvider = Provider<LocalAlbumService>(
  // TODO(unified-model): restored in Task 6/7 — LocalAlbumService no longer holds a repository.
  // (ref) => LocalAlbumService(ref.watch(localAlbumRepository)),
  (ref) => const LocalAlbumService(),
);

final localAlbumProvider = FutureProvider<List<LocalAlbum>>(
  // TODO(unified-model): restored in Task 6/7 — SortLocalAlbumsBy was declared by the deleted
  // local album repository, so `getAll` has lost its `sortBy` argument until it comes back.
  // (ref) => LocalAlbumService(ref.watch(localAlbumRepository))
  //     .getAll(sortBy: {SortLocalAlbumsBy.newestAsset})
  (ref) =>
      const LocalAlbumService().getAll()
      // Only albums with backupSelection == selected have tracked local_album_asset_entity rows
      // to show in the Library tab; assetCount now reflects the native device photo count
      // regardless of tracking, so filtering on it alone would surface albums that open empty.
      .then((albums) => albums.where((album) => album.backupSelection == BackupSelection.selected).toList()),
);

final localAlbumThumbnailProvider = FutureProvider.family<LocalAsset?, String>(
  // TODO(unified-model): restored in Task 6/7 — LocalAlbumService no longer holds a repository.
  // (ref, albumId) => LocalAlbumService(ref.watch(localAlbumRepository)).getThumbnail(albumId),
  (ref, albumId) => const LocalAlbumService().getThumbnail(albumId),
);

// TODO(unified-model): restored in Task 6/7 — DriftRemoteAlbumRepository went with the old schema.
// final remoteAlbumRepository = Provider<DriftRemoteAlbumRepository>(
//   (ref) => DriftRemoteAlbumRepository(ref.watch(driftProvider)),
// );

final remoteAlbumServiceProvider = Provider<RemoteAlbumService>(
  // TODO(unified-model): restored in Task 6/7 — RemoteAlbumService no longer holds a repository.
  // (ref) => RemoteAlbumService(
  //   ref.watch(remoteAlbumRepository),
  //   ref.watch(driftAlbumApiRepositoryProvider),
  //   ref.watch(foregroundUploadServiceProvider),
  // ),
  // dependencies: [remoteAlbumRepository],
  (ref) => RemoteAlbumService(ref.watch(driftAlbumApiRepositoryProvider), ref.watch(foregroundUploadServiceProvider)),
);

final remoteAlbumProvider = NotifierProvider<RemoteAlbumNotifier, RemoteAlbumState>(
  RemoteAlbumNotifier.new,
  dependencies: [remoteAlbumServiceProvider],
);

final albumsContainingAssetProvider = FutureProvider.family<List<RemoteAlbum>, String>(
  (ref, assetId) => ref.watch(remoteAlbumServiceProvider).getAlbumsContainingAsset(assetId),
);
