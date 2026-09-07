import 'package:drift/drift.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/db/asset_mapper.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';

final cleanupServiceProvider = Provider<CleanupService>((ref) {
  return CleanupService(ref.watch(assetMediaRepositoryProvider), ref.watch(driftProvider), ref.watch(nativeSyncApiProvider));
});

class RemovalCandidatesResult {
  /// `List<LocalAsset>`, not `BaseAsset` — `free_up_space_settings.dart`'s
  /// `_showAssetsPreview` (outside this task's scope) is typed against
  /// `LocalAsset` specifically, matching the pre-rewrite shape
  /// (`git show 442babfa:lib/infrastructure/repositories/local_asset.repository.dart`'s own
  /// `RemovalCandidatesResult`). A candidate row always has `remote_key` set too (that is what
  /// makes it safe to delete locally) but is mapped via `asset_mapper.dart`'s `toLocalAsset`
  /// rather than `toDomain`, which would otherwise read the non-empty `remote_key` and return a
  /// `RemoteAsset` instead.
  final List<LocalAsset> assets;
  final int totalBytes;

  const RemovalCandidatesResult({required this.assets, required this.totalBytes});
}

class CleanupService {
  static final int _deleteBatchSize = CurrentPlatform.isAndroid ? 2000 : 10000;

  final AssetMediaRepository _assetMediaRepository;

  /// See `AssetQueries`/`AssetWriter`'s own house style: built lazily from
  /// the same `Drift` connection this service already holds.
  final DatabaseConnectionUser _drift;
  late final $GalleryAssetEntityTable _assets = $GalleryAssetEntityTable(_drift as GeneratedDatabase);

  /// Only needed for [getRemovalCandidates]'s `keepAlbumIds`/iOS-shared-album exclusion — see
  /// that method's doc comment. Every other method here is untouched by device-album
  /// membership.
  final NativeSyncApi _nativeSyncApi;

  CleanupService(this._assetMediaRepository, this._drift, this._nativeSyncApi);

  /// Mirrors the pre-rewrite `DriftLocalAssetRepository.getRemovalCandidates`
  /// (`git show 442babfa:lib/infrastructure/repositories/local_asset.repository.dart`), adapted
  /// to a schema where a "local asset with a remote backup" is not a join across two tables
  /// but a single `gallery_asset` row that has both `local_id` and `remote_key` set — exactly
  /// the rows this schema treats as already safe to free device storage for.
  ///
  /// `userId`/"deletedAt IS NULL" from the pre-rewrite query are both moot under this schema:
  /// this fork is single-user (see `kLocalUserId`, `asset_mapper.dart`) so every row already
  /// belongs to the one user, and a row can no longer be soft-deleted — if it exists, it is not
  /// deleted. `keepFavorites` and the file size read directly off `is_favorite`/
  /// `file_size_bytes`, both now columns on the row itself rather than a separate
  /// remote-asset/remote-exif join.
  ///
  /// `keepAlbumIds`/iOS-shared-album exclusion have no join table to filter through any more
  /// (`local_album.service.dart`'s doc comment): both are the FORWARD direction (a handful of
  /// known album ids -> their member local ids), which `NativeSyncApi.getAssetIdsForAlbum` can
  /// still answer directly, unlike the reverse per-asset lookup `LocalAlbumService.getSourceAlbums`
  /// only accepts for a single asset. Silently dropping these two filters instead would let the
  /// storage-cleanup feature delete photos the user explicitly asked to keep (e.g. WhatsApp
  /// media) — an actual data-loss risk, which is why they are implemented here rather than
  /// left as a deferral.
  Future<RemovalCandidatesResult> getRemovalCandidates(
    String userId,
    DateTime cutoffDate, {
    AssetKeepType keepMediaType = AssetKeepType.none,
    bool keepFavorites = true,
    Set<String> keepAlbumIds = const {},
  }) async {
    final excludedLocalIds = await _excludedLocalIds(keepAlbumIds);

    final query = _drift.select(_assets)
      ..where((a) => a.localId.equals('').not() & a.remoteKey.equals('').not())
      ..where((a) => a.sortTimeUtcMs.isSmallerOrEqualValue(cutoffDate.toUtc().millisecondsSinceEpoch));

    if (excludedLocalIds.isNotEmpty) {
      query.where((a) => a.localId.isNotIn(excludedLocalIds));
    }

    if (keepMediaType == AssetKeepType.photosOnly) {
      // Keep photos = delete only videos
      query.where((a) => a.type.equalsValue(AssetType.video));
    } else if (keepMediaType == AssetKeepType.videosOnly) {
      // Keep videos = delete only photos
      query.where((a) => a.type.equalsValue(AssetType.image));
    }

    if (keepFavorites) {
      query.where((a) => a.isFavorite.equals(false));
    }

    final rows = await query.get();
    final assets = rows.map(toLocalAsset).toList();
    final totalBytes = rows.fold<int>(0, (sum, row) => sum + row.fileSizeBytes);

    return RemovalCandidatesResult(assets: assets, totalBytes: totalBytes);
  }

  /// The union of `keepAlbumIds`' members and every iOS shared ("cloud") album's members —
  /// both read straight off the platform, once per album, since there is no join table left to
  /// query them from in bulk. Bounded by device album count, never by asset count.
  Future<Set<String>> _excludedLocalIds(Set<String> keepAlbumIds) async {
    final albumIds = {...keepAlbumIds};

    if (CurrentPlatform.isIOS) {
      final deviceAlbums = await _nativeSyncApi.getAlbums();
      albumIds.addAll(deviceAlbums.where((a) => a.isCloud).map((a) => a.id));
    }

    if (albumIds.isEmpty) {
      return {};
    }

    final excluded = <String>{};
    for (final albumId in albumIds) {
      excluded.addAll(await _nativeSyncApi.getAssetIdsForAlbum(albumId));
    }
    return excluded;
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
