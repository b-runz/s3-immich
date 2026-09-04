import 'package:hooks_riverpod/hooks_riverpod.dart';

typedef TrashedAssetsCount = ({int total, int hashed});

final trashedAssetsCountProvider = StreamProvider<TrashedAssetsCount>((ref) {
  // TODO(unified-model): restored in Task 6/7 - DriftTrashedLocalAssetRepository went with the old schema.
  // final repo = ref.watch(trashedLocalAssetRepository);
  // final total$ = repo.watchCount();
  // final hashed$ = repo.watchHashedCount();
  // return StreamZip<int>([total$, hashed$]).map((values) => (total: values[0], hashed: values[1]));
  throw UnimplementedError('TODO(unified-model): restored in Task 6/7');
});
