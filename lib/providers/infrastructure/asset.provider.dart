import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';

// `RemoteAssetRepository`/`DriftLocalAssetRepository` went with the old
// schema (Task 0); `AssetService` now reads through `AssetQueries` directly
// (see `asset.service.dart`), so there is nothing left to wrap in a provider
// here.
//
// `DriftTrashedLocalAssetRepository`/`trashedLocalAssetRepository` is
// dropped outright, not restored: it reconciled the device's own OS-level
// trash against the deleted `local_album`/`local_asset` tables, and was
// never actually passed to `AssetService`'s constructor even before Task 0
// — dead wiring, same as `stack.provider.dart` (deleted in Task 12.3a). See
// `asset.service.dart`'s class doc comment for the full finding.

final assetServiceProvider = Provider((ref) => AssetService(ref.watch(driftProvider)));

final placesProvider = FutureProvider<List<(String, String)>>((ref) {
  final assetService = ref.watch(assetServiceProvider);
  final auth = ref.watch(currentUserProvider);

  if (auth == null) {
    return Future.value(const []);
  }

  return assetService.getPlaces(auth.id);
});
