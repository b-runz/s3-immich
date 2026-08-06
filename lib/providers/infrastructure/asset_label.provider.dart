import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

final driftAssetLabelRepositoryProvider = Provider<AssetLabelRepository>(
  (ref) => AssetLabelRepository(ref.watch(driftProvider)),
);

// Labels may be keyed by the local asset id (scanned on-device) or the
// remote asset id (merged in from a PC-imported tagging tool without id
// remapping - see AssetLabelRepository.replaceLabels), so both candidate
// ids are queried and merged.
final driftAssetLabelsProvider = FutureProvider.family<List<AssetLabel>, (String? localId, String? remoteId)>((
  ref,
  ids,
) async {
  final repo = ref.watch(driftAssetLabelRepositoryProvider);
  final (localId, remoteId) = ids;

  final byLabel = <String, AssetLabel>{};
  for (final id in {localId, remoteId}.nonNulls) {
    for (final label in await repo.getForAsset(id)) {
      final existing = byLabel[label.label];
      if (existing == null || label.confidence > existing.confidence) {
        byLabel[label.label] = label;
      }
    }
  }

  final labels = byLabel.values.toList()..sort((a, b) => b.confidence.compareTo(a.confidence));
  return labels;
});
