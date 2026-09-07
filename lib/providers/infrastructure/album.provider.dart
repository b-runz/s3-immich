import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/local_album.service.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/remote_album.provider.dart';
import 'package:immich_mobile/repositories/drift_album_api_repository.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';

// `LocalAlbumService` has no persisted local-album repository under this schema — see its own
// class doc comment (`lib/domain/services/local_album.service.dart`). Every read goes straight at
// the platform (`NativeSyncApi`), so the zero-argument `const` constructor is all that's needed
// here; there is nothing left to inject.
final localAlbumServiceProvider = Provider<LocalAlbumService>((ref) => const LocalAlbumService());

final localAlbumProvider = FutureProvider<List<LocalAlbum>>(
  (ref) => const LocalAlbumService().getAll(sortBy: {SortLocalAlbumsBy.newestAsset})
      // Only albums with backupSelection == selected have tracked local_album_asset_entity rows
      // to show in the Library tab; assetCount now reflects the native device photo count
      // regardless of tracking, so filtering on it alone would surface albums that open empty.
      .then((albums) => albums.where((album) => album.backupSelection == BackupSelection.selected).toList()),
);

final localAlbumThumbnailProvider = FutureProvider.family<LocalAsset?, String>(
  (ref, albumId) => const LocalAlbumService().getThumbnail(albumId),
);

final remoteAlbumServiceProvider = Provider<RemoteAlbumService>(
  (ref) => RemoteAlbumService(
    ref.watch(driftAlbumApiRepositoryProvider),
    ref.watch(foregroundUploadServiceProvider),
    ref.watch(driftProvider),
  ),
);

final remoteAlbumProvider = NotifierProvider<RemoteAlbumNotifier, RemoteAlbumState>(
  RemoteAlbumNotifier.new,
  dependencies: [remoteAlbumServiceProvider],
);

final albumsContainingAssetProvider = FutureProvider.family<List<RemoteAlbum>, String>(
  (ref, assetId) => ref.watch(remoteAlbumServiceProvider).getAlbumsContainingAsset(assetId),
);
