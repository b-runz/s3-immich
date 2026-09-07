import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:logging/logging.dart';

/// Device-album diffing (`addAlbum`/`removeAlbum`/`updateAlbum`/
/// `checkAddition`/`fullDiff`) needs `LocalAlbumService`'s persistence for
/// `LocalAlbum`/`BackupSelection` — that is Task 12.4's file
/// (`domain/services/local_album.service.dart`), which still throws
/// `UnimplementedError` for every method, so there is nothing yet for this
/// class to read or write album metadata through. Pre-rewrite shape for all
/// of it is at `git show 442babfa:lib/domain/services/local_sync.service.dart`.
///
/// This is a real capability gap (browsing/filtering by device album doesn't
/// work until 12.4 lands), but it does NOT block backup or asset discovery:
/// `ForegroundUploadService.getBackupCandidates`'s doc comment establishes
/// that the backup queue is flat (`backup_state = 0`, unscoped by device
/// album) under this schema, so [sync] and [fullSync] below — which ARE
/// implemented — are sufficient to discover, hash and record every local
/// photo regardless of which device folder it is in.
/// `BackupAlbumNotifier.selectAlbum` (`providers/backup/backup_album.provider.dart`)
/// already treats [addAlbum] as best-effort and swallows this exception.
const _albumDiffingDeferred = 'TODO(unified-model): restored in Task 12.4';

class LocalSyncService {
  final NativeSyncApi _nativeSyncApi;

  /// Unused now that the Android "move to OS trash on delete" feature
  /// (`_syncTrashedAssets`/`processTrashedAssets` below) is gone — see that
  /// method's doc comment. Kept as a required constructor parameter only
  /// because `providers/infrastructure/sync.provider.dart` (outside this
  /// task's file list) constructs this class with it.
  // ignore: unused_field
  final AssetMediaRepository _assetMediaRepository;
  // ignore: unused_field
  final IPermissionRepository _permissionRepository;

  /// See `AssetQueries`/`AssetWriter`'s own house style (and
  /// `ForegroundUploadService`'s precedent): built lazily from the same
  /// `Drift` connection this service already holds.
  final DatabaseConnectionUser _drift;
  late final AssetQueries _queries = AssetQueries(_drift);
  late final AssetWriter _writer = AssetWriter(_drift);

  final Logger _log = Logger("DeviceSyncService");

  LocalSyncService({
    required this._nativeSyncApi,
    required this._assetMediaRepository,
    required this._permissionRepository,
    required DatabaseConnectionUser drift,
  }) : _drift = drift;

  Future<void> sync({bool full = false}) async {
    final stopwatch = Stopwatch()..start();
    try {
      if (full || await _nativeSyncApi.shouldFullSync()) {
        _log.fine("Full sync request from ${full ? "user" : "native"}");
        return await fullSync();
      }

      final delta = await _nativeSyncApi.getMediaChanges();
      if (!delta.hasChanges) {
        _log.fine("No media changes detected. Skipping sync");
        return;
      }

      _log.fine("Delta updated: ${delta.updates.length}");
      _log.fine("Delta deleted: ${delta.deletes.length}");

      await _hashAndRecord(delta.updates);
      await _forgetDeleted(delta.deletes);

      await _nativeSyncApi.checkpointSync();
    } catch (e, s) {
      _log.severe("Error performing device sync", e, s);
    } finally {
      stopwatch.stop();
      _log.info("Device sync took - ${stopwatch.elapsedMilliseconds}ms");
    }
  }

  /// A from-scratch discovery pass: every asset in every device album,
  /// deduplicated by id, run through the same [_hashAndRecord] pipeline
  /// [sync]'s delta path uses. Unlike the pre-rewrite `fullSync`
  /// (`git show 442babfa:lib/domain/services/local_sync.service.dart`), this
  /// does not persist `LocalAlbum` metadata at all — see
  /// `_albumDiffingDeferred`'s doc comment — it only needs
  /// `NativeSyncApi.getAlbums`/`getAssetsForAlbum` as a way to enumerate
  /// every device photo, since there is no per-album backup gate left to
  /// honor.
  Future<void> fullSync() async {
    final stopwatch = Stopwatch()..start();
    try {
      final deviceAlbums = await _nativeSyncApi.getAlbums();
      final seenIds = <String>{};
      final allAssets = <PlatformAsset>[];

      for (final album in deviceAlbums) {
        if (album.assetCount <= 0) {
          continue;
        }
        final assets = await _nativeSyncApi.getAssetsForAlbum(album.id);
        for (final asset in assets) {
          if (seenIds.add(asset.id)) {
            allAssets.add(asset);
          }
        }
      }

      await _hashAndRecord(allAssets);
      await _nativeSyncApi.checkpointSync();
    } catch (e, s) {
      _log.severe("Error performing full device sync", e, s);
    } finally {
      stopwatch.stop();
      _log.info("Full device sync took - ${stopwatch.elapsedMilliseconds}ms");
    }
  }

  /// The checksum-during-discovery rule itself (see the design spec's
  /// Identity section): every asset native reports as new/changed is hashed
  /// right here, before anything is written to `gallery_asset` — there is no
  /// "insert a row with a null checksum, backfill the hash in a later pass"
  /// step under this schema, because `gallery_asset.checksum` is the primary
  /// key and a row cannot exist without one in the first place. Structurally
  /// different from the pre-rewrite flow, not a rename of it: `git show
  /// 442babfa:lib/domain/services/local_sync.service.dart`'s
  /// `PlatformToLocalAsset.toLocalAsset()` built a `LocalAsset(checksum:
  /// null, ...)` right here and handed it to
  /// `_localAlbumRepository.upsert(...)`, which inserted a `local_asset_entity`
  /// row with that null checksum; a *separate* class, `HashService`
  /// (dispatched later, independently, from `background_sync.dart`), read
  /// that row back out by id, hashed it, and updated the same row in place.
  /// That two-phase shape is gone: this method hashes first and only ever
  /// calls a writer once the hash is known.
  ///
  /// A hash that comes back non-null gets a minimal
  /// `AssetWriter.upsertLocal` row (checksum + local_id only — see that
  /// method's doc comment for why it deliberately stays this narrow, and why
  /// that narrowness is exactly what makes it safe to call on a re-sync of
  /// an asset that might already be backed up: it never touches any other
  /// column). A hash that fails outright calls
  /// `AssetWriter.recordImportFailure` instead — the diagnostic path the
  /// design spec calls for ("a photo that cannot be hashed... must not be
  /// silent").
  ///
  /// `allowNetworkAccess: true` unconditionally: the pre-rewrite
  /// `HashService._processBatch` only allowed a network fetch (e.g. to
  /// materialize an iCloud-only original before hashing it) when the asset's
  /// device album had `backupSelection == BackupSelection.selected` — under
  /// this schema the backup queue is flat (see `_albumDiffingDeferred`'s doc
  /// comment) so every local photo is a backup candidate, and there is no
  /// narrower gate left to condition this on.
  ///
  /// Batches at `kBatchHashFileLimit`, mirroring the pre-rewrite
  /// `HashService._hashAssets`'s batching — the native call itself
  /// (`NativeSyncApi.hashAssets`) is unchanged, only *when* it runs moved
  /// from a separate later pass into this discovery step.
  Future<void> _hashAndRecord(List<PlatformAsset> assets) async {
    if (assets.isEmpty) {
      return;
    }

    for (var i = 0; i < assets.length; i += kBatchHashFileLimit) {
      final batch = assets.sublist(i, min(i + kBatchHashFileLimit, assets.length));
      final results = await _nativeSyncApi.hashAssets(batch.map((a) => a.id).toList(), allowNetworkAccess: true);

      for (final result in results) {
        if (result.hash != null) {
          await _writer.upsertLocal(result.hash!, result.assetId);
        } else {
          _log.warning("Failed to hash local asset ${result.assetId}: ${result.error ?? "unknown"}");
          await _writer.recordImportFailure(result.assetId, result.error ?? "unknown");
        }
      }
    }
  }

  /// A device-reported deletion doesn't necessarily mean the photo is gone
  /// for good: S3 is authoritative (design spec's "Sync — S3 is
  /// authoritative, the collection only grows") so a photo that has already
  /// been backed up keeps its `gallery_asset` row and its S3 objects
  /// untouched — only its `local_id` is now stale. There is no
  /// `AssetWriter` method that clears just that one column (`upsertLocal`
  /// only ever *sets* it, per its own doc comment), and adding one is
  /// `asset_writer.dart` surface outside this file's scope, so a row with a
  /// remote backup is deliberately left alone rather than reached into
  /// directly. A photo that was never backed up (`remote_key` empty) has
  /// nothing else referencing it once the device copy is gone, so its row
  /// is removed outright via `AssetWriter.deleteAsset`.
  Future<void> _forgetDeleted(List<String> localIds) async {
    for (final localId in localIds) {
      final row = await _queries.byLocalId(localId);
      if (row != null && row.remoteKey.isEmpty) {
        await _writer.deleteAsset(row.checksum);
      }
    }
  }

  Future<void> addAlbum(LocalAlbum album) async {
    throw UnimplementedError(_albumDiffingDeferred);
  }

  Future<void> removeAlbum(LocalAlbum a) async {
    throw UnimplementedError(_albumDiffingDeferred);
  }

  FutureOr<bool> updateAlbum(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    throw UnimplementedError(_albumDiffingDeferred);
  }

  Future<bool> checkAddition(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    throw UnimplementedError(_albumDiffingDeferred);
  }

  Future<bool> fullDiff(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    throw UnimplementedError(_albumDiffingDeferred);
  }

  /// The Android "manage local media" trash sync (move a device photo to the
  /// OS trash instead of hard-deleting it, and restore it if the matching
  /// remote asset comes back) read and wrote `trashed_local_asset_entity`.
  /// Task 0 deleted that table with no restoration task anywhere in the
  /// unified-asset-model plan (`docs/superpowers/plans/2026-09-04-unified-asset-model.md`
  /// only ever mentions `trashed_local_asset` in Task 0's delete list) — and
  /// the design spec's Non-Goals section rules out soft delete/trash/restore
  /// generally. So this is permanently dead, not deferred: a documented
  /// no-op, the same way `action.service.dart` made trash-restore a no-op in
  /// Task 12.3a.
  Future<void> processTrashedAssets(Map<String, List<PlatformAsset>> trashedAssetMap) async {
    return;
  }
}
