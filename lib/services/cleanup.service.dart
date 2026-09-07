import 'package:drift/drift.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';

final cleanupServiceProvider = Provider<CleanupService>((ref) {
  return CleanupService(ref.watch(assetMediaRepositoryProvider), ref.watch(driftProvider));
});

/// `getRemovalCandidates`'s `keepAlbumIds` and iOS-shared-album exclusion
/// (`git show 442babfa:lib/infrastructure/repositories/local_asset.repository.dart`)
/// both filter by LOCAL device album membership, via the deleted
/// `local_album_asset_entity` join table. `AssetWriter.upsertAsset`'s
/// `album_tokens` column has no equivalent populated for local device
/// albums yet — whether/how it gets one is Task 12.4's design question
/// (`domain/services/local_album.service.dart`). Silently dropping these two
/// filters instead of deferring the whole method would let the
/// storage-cleanup feature delete photos the user explicitly asked to keep
/// (e.g. WhatsApp media) — an actual data-loss risk, not a cosmetic gap —
/// so this stays unimplemented rather than shipping a version that ignores
/// `keepAlbumIds`.
const _removalCandidatesDeferred = 'TODO(unified-model): restored in Task 12.4';

class RemovalCandidatesResult {
  final List<BaseAsset> assets;
  final int totalBytes;

  const RemovalCandidatesResult({required this.assets, required this.totalBytes});
}

class CleanupService {
  static final int _deleteBatchSize = CurrentPlatform.isAndroid ? 2000 : 10000;

  final AssetMediaRepository _assetMediaRepository;

  /// See `AssetQueries`/`AssetWriter`'s own house style: built lazily from
  /// the same `Drift` connection this service already holds.
  final DatabaseConnectionUser _drift;

  CleanupService(this._assetMediaRepository, this._drift);

  Future<RemovalCandidatesResult> getRemovalCandidates(
    String userId,
    DateTime cutoffDate, {
    AssetKeepType keepMediaType = AssetKeepType.none,
    bool keepFavorites = true,
    Set<String> keepAlbumIds = const {},
  }) {
    throw UnimplementedError(_removalCandidatesDeferred);
  }

  Future<int> deleteLocalAssets(List<String> localIds) async {
    if (localIds.isEmpty) {
      return 0;
    }

    int deletedCount = 0;

    for (int index = 0; index < localIds.length; index += _deleteBatchSize) {
      final end = index + _deleteBatchSize < localIds.length ? index + _deleteBatchSize : localIds.length;
      final batch = localIds.sublist(index, end);

      final deletedIds = await _assetMediaRepository.deleteAll(batch);
      if (deletedIds.isNotEmpty) {
        await _forgetLocal(deletedIds);
        deletedCount += deletedIds.length;
      }
    }

    return deletedCount;
  }

  /// A device-local delete after `AssetMediaRepository.deleteAll` succeeds
  /// means the file is gone from the device but not necessarily from the
  /// asset model: every id `deleteLocalAssets` is called with here is meant
  /// to come from `getRemovalCandidates`, which only ever selects
  /// already-backed-up assets in the first place — freeing device storage
  /// for a photo with no remote copy would be data loss, not cleanup. So the
  /// row's local presence is cleared (`local_id = ''`) rather than the row
  /// being deleted outright — the same distinction `AssetWriter.upsertLocal`'s
  /// doc comment draws, just in reverse. No `AssetWriter` method clears
  /// `local_id` (`upsertLocal` only ever sets it) and adding one is
  /// `asset_writer.dart` surface outside this file's scope, so this goes
  /// straight at the injected connection — `local_id` is the only column
  /// touched, the same single-column narrowness the convention asks for even
  /// though it bypasses `AssetWriter` itself.
  Future<void> _forgetLocal(List<String> localIds) async {
    if (localIds.isEmpty) {
      return;
    }

    final placeholders = List.filled(localIds.length, '?').join(', ');
    await _drift.customStatement(
      "UPDATE gallery_asset SET local_id = '' WHERE local_id IN ($placeholders)",
      localIds,
    );
  }

  /// Returns album IDs that should be kept by default (e.g., messaging app albums)
  Set<String> getDefaultKeepAlbumIds(List<(String id, String name)> albums) {
    const messagingApps = ['whatsapp', 'telegram', 'signal', 'messenger', 'viber', 'wechat', 'line'];

    final toKeep = <String>{};
    for (final (id, name) in albums) {
      final albumName = name.toLowerCase();
      if (messagingApps.any((app) => albumName.contains(app))) {
        toKeep.add(id);
      }
    }
    return toKeep;
  }
}
