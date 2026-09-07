import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Permanently dead, not deferred. `git show
/// 442babfa:lib/domain/utils/migrate_cloud_ids.dart` mapped this device's
/// iOS `cloudId`s onto `remote_asset_cloud_id_entity` and then pushed them to
/// a remote Immich *server* as asset metadata (`AssetsApi.updateAssetMetadata`)
/// so the official Immich mobile app could dedupe against this fork's
/// uploads. Task 0 deleted `remote_asset_cloud_id` (entity + repository)
/// along with the rest of the old asset schema, and
/// `docs/superpowers/plans/2026-09-04-unified-asset-model.md` never mentions
/// `remote_asset_cloud_id` again afterwards — it is not in this task's file
/// list, nor Task 12.4's, nor anywhere else in the plan. There is no future
/// task that restores it.
///
/// This function is kept as a no-op purely so
/// `domain/utils/background_sync.dart`'s `syncCloudIds()` (Task 12.2,
/// already resolved, outside this task's scope) keeps compiling and calling
/// it stays harmless.
Future<void> syncCloudIds(ProviderContainer ref) async {
  return;
}
