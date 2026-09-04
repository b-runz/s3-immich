import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/hash.service.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/domain/services/sync_stream.service.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_api.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_migration.repository.dart';
import 'package:immich_mobile/providers/api.provider.dart';
import 'package:immich_mobile/providers/infrastructure/cancel.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';

final syncMigrationRepositoryProvider = Provider((ref) => SyncMigrationRepository(ref.watch(driftProvider)));

final syncStreamServiceProvider = Provider(
  // TODO(unified-model): restored in Tasks 8-10 — SyncStreamRepository, DriftLocalAssetRepository
  // and DriftTrashedLocalAssetRepository were deleted with the old schema.
  //   syncStreamRepository: ref.watch(syncStreamRepositoryProvider),
  //   localAssetRepository: ref.watch(localAssetRepository),
  //   trashedLocalAssetRepository: ref.watch(trashedLocalAssetRepository),
  (ref) => SyncStreamService(
    syncApiRepository: ref.watch(syncApiRepositoryProvider),
    assetMediaRepository: ref.watch(assetMediaRepositoryProvider),
    permissionRepository: ref.watch(permissionRepositoryProvider),
    syncMigrationRepository: ref.watch(syncMigrationRepositoryProvider),
    api: ref.watch(apiServiceProvider),
    cancelChecker: ref.watch(cancellationProvider),
  ),
);

final syncApiRepositoryProvider = Provider((ref) => SyncApiRepository(ref.watch(apiServiceProvider)));

// TODO(unified-model): restored in Tasks 8-10 — SyncStreamRepository went with the old schema.
// final syncStreamRepositoryProvider = Provider((ref) => SyncStreamRepository(ref.watch(driftProvider)));

final localSyncServiceProvider = Provider(
  // TODO(unified-model): restored in Task 6/7 — the local album/asset repositories are gone.
  //   localAlbumRepository: ref.watch(localAlbumRepository),
  //   localAssetRepository: ref.watch(localAssetRepository),
  //   trashedLocalAssetRepository: ref.watch(trashedLocalAssetRepository),
  (ref) => LocalSyncService(
    assetMediaRepository: ref.watch(assetMediaRepositoryProvider),
    permissionRepository: ref.watch(permissionRepositoryProvider),
    nativeSyncApi: ref.watch(nativeSyncApiProvider),
  ),
);

final hashServiceProvider = Provider(
  // TODO(unified-model): restored in Task 6/7 — the local album/asset repositories are gone.
  //   localAlbumRepository: ref.watch(localAlbumRepository),
  //   localAssetRepository: ref.watch(localAssetRepository),
  //   trashedLocalAssetRepository: ref.watch(trashedLocalAssetRepository),
  (ref) => HashService(nativeSyncApi: ref.watch(nativeSyncApiProvider)),
);
