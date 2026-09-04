import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/providers/user.provider.dart';

// TODO(unified-model): restored in Task 6/7 — DriftLocalAssetRepository is gone with the old schema.
// final localAssetRepository = Provider<DriftLocalAssetRepository>(
//   (ref) => DriftLocalAssetRepository(ref.watch(driftProvider)),
// );

// TODO(unified-model): restored in Task 6/7 — RemoteAssetRepository is gone with the old schema.
// final remoteAssetRepositoryProvider = Provider<RemoteAssetRepository>(
//   (ref) => RemoteAssetRepository(ref.watch(driftProvider)),
// );

// TODO(unified-model): restored in Task 6/7 — DriftTrashedLocalAssetRepository is gone with the old schema.
// final trashedLocalAssetRepository = Provider<DriftTrashedLocalAssetRepository>(
//   (ref) => DriftTrashedLocalAssetRepository(ref.watch(driftProvider)),
// );

final assetServiceProvider = Provider(
  // TODO(unified-model): restored in Task 6/7 — the asset repositories are gone with the old schema.
  // (ref) => AssetService(
  //   remoteAssetRepository: ref.watch(remoteAssetRepositoryProvider),
  //   localAssetRepository: ref.watch(localAssetRepository),
  // ),
  (ref) => const AssetService(),
);

final placesProvider = FutureProvider<List<(String, String)>>((ref) {
  final assetService = ref.watch(assetServiceProvider);
  final auth = ref.watch(currentUserProvider);

  if (auth == null) {
    return Future.value(const []);
  }

  return assetService.getPlaces(auth.id);
});
