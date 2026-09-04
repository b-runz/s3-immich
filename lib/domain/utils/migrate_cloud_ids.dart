import 'package:hooks_riverpod/hooks_riverpod.dart';

// TODO(unified-model): restored in Task 6/7 — this iOS-only migration reads and writes
// local_asset_entity, remote_asset_entity and remote_asset_cloud_id_entity directly, plus
// DriftLocalAlbumRepository, all deleted with the old schema. The whole implementation is at
// `git show 442babfa:lib/domain/utils/migrate_cloud_ids.dart`.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

Future<void> syncCloudIds(ProviderContainer ref) async {
  throw UnimplementedError(_unimplemented);
}
