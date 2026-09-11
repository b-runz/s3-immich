import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/local_album.service.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:logging/logging.dart';

/// Device-album diffing (`addAlbum`/`removeAlbum`/`updateAlbum`/
/// `checkAddition`/`fullDiff`) is implemented against `local_album.service.dart`'s Task 12.4
/// finding: there is no `local_album`/`local_album_asset` table under this schema at all (see
/// that file's doc comment), so none of these methods have a persisted per-album asset list
/// left to diff against, the way `git show 442babfa:lib/domain/services/local_sync.service.dart`
/// did.
///
/// [sync] and [fullSync] only discover, hash and record assets from albums the user has
/// selected for backup (`BackupSelection.selected`, via [LocalAlbumService.getBackupAlbums]) —
/// mirroring the pre-rewrite `addAlbum`'s own `backupSelection == selected` guard. An album
/// left at `none` or set to `excluded` is never enumerated, never hashed, and never written to
/// `gallery_asset`, exactly as it was before this rewrite: hashing a file is not free (reading
/// every byte of every WhatsApp/Screenshot/Download asset on the device), and a folder the user
/// did not choose to back up must not be touched at all, not merely left unbacked-up.
/// [addAlbum]/[checkAddition]/[fullDiff] reduce to the same one operation — fetch an album's
/// current assets from [NativeSyncApi] and hash-and-record whichever of them this device does
/// not already have a `gallery_asset` row for (see [_hashAndRecordUnknown]) — since there is no
/// cheaper, per-album-scoped signal (like the old `getAssetsCountSince` fast path) left to
/// consult once there is no persisted per-album row count to compare against.
/// [removeAlbum] is the one genuine no-op: there is no `local_album` row to delete, and (per
/// the "S3 is authoritative, the collection only grows" design) a device album disappearing is
/// never itself a reason to remove any `gallery_asset` row.

class LocalSyncService {
  final NativeSyncApi _nativeSyncApi;
  final LocalAlbumService _localAlbumService;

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

  /// [localAlbumService] defaults to one built from the same [_nativeSyncApi] this service
  /// already holds — never a bare `const LocalAlbumService()` (which would construct its own,
  /// unmocked `NativeSyncApi()` internally) — so a test that injects a fake [NativeSyncApi]
  /// here has that fake honored by [getBackupAlbums] too.
  LocalSyncService({
    required this._nativeSyncApi,
    required this._assetMediaRepository,
    required this._permissionRepository,
    required DatabaseConnectionUser drift,
    LocalAlbumService? localAlbumService,
  }) : _drift = drift,
       _localAlbumService = localAlbumService ?? LocalAlbumService(nativeSyncApi: _nativeSyncApi);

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

      final selectedAlbumIds = delta.updates.isEmpty ? const <String>{} : await _selectedAlbumIds();
      final assetAlbums = _assetAlbumsOf(delta);
      final backedUpUpdates = delta.updates
          .where((asset) => (assetAlbums[asset.id] ?? const []).any(selectedAlbumIds.contains))
          .toList();
      await _hashAndRecord(backedUpUpdates);
      await _forgetDeleted(delta.deletes);

      await _nativeSyncApi.checkpointSync();
    } catch (e, s) {
      _log.severe("Error performing device sync", e, s);
    } finally {
      stopwatch.stop();
      _log.info("Device sync took - ${stopwatch.elapsedMilliseconds}ms");
    }
  }

  /// A from-scratch discovery pass: every asset in every device album the user has selected
  /// for backup (`BackupSelection.selected`), deduplicated by id, run through the same
  /// [_hashAndRecord] pipeline [sync]'s delta path uses. Unlike the pre-rewrite `fullSync`
  /// (`git show 442babfa:lib/domain/services/local_sync.service.dart`), this does not persist
  /// `LocalAlbum` metadata at all — see `_albumDiffingDeferred`'s doc comment — it only needs
  /// `NativeSyncApi.getAssetsForAlbum` as a way to enumerate the photos in each selected album.
  /// An album at `none` or `excluded` is skipped outright — never even asked for its asset
  /// list — so it is never hashed and never written to `gallery_asset`.
  Future<void> fullSync() async {
    final stopwatch = Stopwatch()..start();
    try {
      final backupAlbums = await _localAlbumService.getBackupAlbums();
      final seenIds = <String>{};
      final allAssets = <PlatformAsset>[];

      for (final album in backupAlbums) {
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
      if (backupAlbums.isNotEmpty) {
        await _forgetLocalCopiesNotIn(seenIds);
      }
      await _nativeSyncApi.checkpointSync();
    } catch (e, s) {
      _log.severe("Error performing full device sync", e, s);
    } finally {
      stopwatch.stop();
      _log.info("Full device sync took - ${stopwatch.elapsedMilliseconds}ms");
    }
  }

  /// Reads `SyncDelta.assetAlbums` the way the Pigeon codec actually delivers it.
  ///
  /// The generated `SyncDelta.decode` does not build a `Map<String, List<String>>`: it wraps
  /// the codec's `Map<Object?, Object?>` — whose values are `List<Object?>` — in a lazy
  /// `.cast<String, List<String>>()`. Every `[]`/`entries` access on that wrapper then runs
  /// `value as List<String>` and throws a `List<Object?>`-is-not-a-`List<String>` TypeError
  /// (the exact text the device logged). Indexing `delta.assetAlbums` directly therefore failed on every real
  /// device delta (only a hand-built `SyncDelta(...)` literal, as in tests, ever worked), which
  /// made [sync] log "Error performing device sync" on every background cycle, never reach
  /// `checkpointSync`, and never record a freshly taken photo — so it never uploaded either.
  ///
  /// Re-casting to `Map<String, Object?>` goes back to the wrapper's underlying source map
  /// (Dart's `CastMap.cast` re-wraps the source, it does not nest), so the values come out as
  /// whatever list the codec built and each element is cast individually via `List.cast`,
  /// which is element-wise and safe for a `List<Object?>` of strings.
  static Map<String, List<String>> _assetAlbumsOf(SyncDelta delta) {
    final raw = delta.assetAlbums.cast<String, Object?>();
    return {
      for (final entry in raw.entries)
        entry.key: switch (entry.value) {
          final List<Object?> albums => albums.cast<String>(),
          _ => const <String>[],
        },
    };
  }

  /// The set of device album ids the user has selected for backup — [sync]'s delta path uses
  /// this to filter `SyncDelta.assetAlbums` down to changes in a backed-up album, the same
  /// selection [fullSync] enumerates directly via [LocalAlbumService.getBackupAlbums].
  Future<Set<String>> _selectedAlbumIds() async {
    final albums = await _localAlbumService.getBackupAlbums();
    return albums.map((a) => a.id).toSet();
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
  /// A hash that comes back non-null gets recorded via
  /// `AssetWriter.upsertLocalDiscovered`, built from this same [PlatformAsset]
  /// (name, dimensions, dates, favorite, orientation) — not the bare
  /// `AssetWriter.upsertLocal` (checksum + local_id only) this used to call
  /// directly, which left a genuinely new local photo sitting in the
  /// timeline with a blank name and an epoch-zero (1970-01-01) date until it
  /// finished uploading. `upsertLocalDiscovered` still only ever touches
  /// `local_id` for a checksum this device already has a row for — see its
  /// own doc comment — so a richer migrated/remote row is never clobbered by
  /// this locally-known metadata. A hash that fails outright calls
  /// `AssetWriter.recordImportFailure` instead — the diagnostic path the
  /// design spec calls for ("a photo that cannot be hashed... must not be
  /// silent").
  ///
  /// `allowNetworkAccess: true` unconditionally: the pre-rewrite
  /// `HashService._processBatch` only allowed a network fetch (e.g. to
  /// materialize an iCloud-only original before hashing it) when the asset's
  /// device album had `backupSelection == BackupSelection.selected` — every
  /// asset [sync]/[fullSync] ever hand this method has already passed that
  /// same selected-album gate (see the class doc comment), so there is no
  /// narrower condition left to check here.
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
      final byId = {for (final asset in batch) asset.id: asset};
      final results = await _nativeSyncApi.hashAssets(batch.map((a) => a.id).toList(), allowNetworkAccess: true);

      for (final result in results) {
        if (result.hash != null) {
          final asset = byId[result.assetId];
          if (asset == null) {
            await _writer.upsertLocal(result.hash!, result.assetId);
          } else {
            await _writer.upsertLocalDiscovered(result.hash!, _draftFor(asset, result.hash!));
          }
        } else {
          _log.warning("Failed to hash local asset ${result.assetId}: ${result.error ?? "unknown"}");
          await _writer.recordImportFailure(result.assetId, result.error ?? "unknown");
        }
      }
    }
  }

  /// [PlatformAsset.createdAt]/[PlatformAsset.updatedAt] are epoch *seconds*
  /// (see `LocalAlbumService._toLocalAsset`'s own `tryFromSecondsSinceEpoch`
  /// use of the same fields) — `gallery_asset`'s `sort_time_utc_ms`/
  /// `file_modified_utc_ms` are epoch milliseconds, so both are scaled by
  /// 1000 here. A `null` `updatedAt` falls back to `createdAt`, matching
  /// `LocalAlbumService`'s own fallback for the same gap.
  GalleryAssetDraft _draftFor(PlatformAsset asset, String checksum) {
    final hasLocation = asset.latitude != null && asset.longitude != null;
    return GalleryAssetDraft(
      checksum: checksum,
      type: AssetType.values.elementAtOrNull(asset.type) ?? AssetType.other,
      name: asset.name,
      localId: asset.id,
      width: asset.width ?? 0,
      height: asset.height ?? 0,
      durationMs: asset.durationMs,
      orientation: asset.orientation,
      sortTimeUtcMs: (asset.createdAt ?? 0) * 1000,
      fileModifiedUtcMs: (asset.updatedAt ?? asset.createdAt ?? 0) * 1000,
      latitude: asset.latitude ?? 0.0,
      longitude: asset.longitude ?? 0.0,
      hasLocation: hasLocation,
      isFavorite: asset.isFavorite,
    );
  }

  /// A device-reported deletion doesn't necessarily mean the photo is gone
  /// for good: S3 is authoritative (design spec's "Sync — S3 is
  /// authoritative, the collection only grows") so a photo that has already
  /// been backed up keeps its `gallery_asset` row and its S3 objects
  /// untouched — only its `local_id` is now stale, and that column is
  /// cleared. A photo that was never backed up (`remote_key` empty) has
  /// nothing else referencing it once the device copy is gone, so its row
  /// is removed outright via `AssetWriter.deleteAsset`.
  Future<void> _forgetDeleted(List<String> localIds) async {
    for (final localId in localIds) {
      final row = await _queries.byLocalId(localId);
      if (row != null) {
        await _forgetLocalCopy(row);
      }
    }
  }

  /// [fullSync]'s counterpart to [_forgetDeleted]: every row whose `local_id`
  /// is not among the ids the device just enumerated across the selected
  /// backup albums. Two sources of such rows, both seen on 2026-09-10: the
  /// device copy was deleted while the app was not watching (another
  /// gallery app, or Android emptying its trash), and a row re-adopted from
  /// an older `.meta/s3immich.db.gz` snapshot by `GallerySyncService.pull`'s
  /// union after this phone had deleted the asset.
  ///
  /// Why a stale `local_id` matters — it is not merely untidy: the image
  /// provider takes the device path for any row that has one, that load
  /// fails with no fallback to S3, so the row never reaches the 404 that
  /// rule 7 (`GallerySyncService.handleFetchFailure`) removes rows on. Left
  /// alone, such a ghost row is a blank tile that survives every launch and
  /// rides along in the next DB push. Clearing the id sends it down the S3
  /// path instead, where the 404 (or, for an asset that still exists in the
  /// bucket, the real thumbnail) does the right thing. Only called when at
  /// least one album was enumerated — see the caller.
  Future<void> _forgetLocalCopiesNotIn(Set<String> presentLocalIds) async {
    for (final row in await _queries.withLocalId()) {
      if (!presentLocalIds.contains(row.localId)) {
        await _forgetLocalCopy(row);
      }
    }
  }

  Future<void> _forgetLocalCopy(GalleryAssetEntityData row) async {
    if (row.remoteKey.isEmpty) {
      await _writer.deleteAsset(row.checksum);
    } else {
      await _writer.upsertLocal(row.checksum, '');
    }
  }

  /// On-demand catch-up for one album, called by `BackupAlbumNotifier.selectAlbum` right after
  /// the user selects it for backup — see the class doc comment for why this no longer needs
  /// [LocalAlbum.backupSelection] to gate anything.
  Future<void> addAlbum(LocalAlbum album) async {
    try {
      _log.fine("Adding device album ${album.name}");
      if (album.assetCount > 0 && album.backupSelection == BackupSelection.selected) {
        final assets = await _nativeSyncApi.getAssetsForAlbum(album.id);
        await _hashAndRecordUnknown(assets);
      }
      _log.fine("Successfully added device album ${album.name}");
    } catch (e, s) {
      _log.warning("Error while adding device album", e, s);
    }
  }

  /// See the class doc comment: there is no `local_album` row left to delete, and a device
  /// album disappearing is never itself a reason to remove a `gallery_asset` row.
  Future<void> removeAlbum(LocalAlbum a) async {
    _log.fine("Device album ${a.name} removed on-device; nothing to do — see class doc comment");
  }

  /// See the class doc comment. `dbAlbum`/`deviceAlbum` are both plain values here — there is
  /// no repository read behind `dbAlbum` any more — so "has this album changed" can only be
  /// asked of the one signal both still carry: `assetCount`.
  FutureOr<bool> updateAlbum(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    try {
      _log.fine("Syncing device album ${dbAlbum.name}");

      if (deviceAlbum.assetCount == dbAlbum.assetCount) {
        _log.fine("Device album ${dbAlbum.name} has not changed. Skipping sync.");
        return false;
      }

      _log.fine("Device album ${dbAlbum.name} has changed. Syncing...");
      if (await checkAddition(dbAlbum, deviceAlbum)) {
        _log.fine("Fast synced device album ${dbAlbum.name}");
        return true;
      }

      return await fullDiff(dbAlbum, deviceAlbum);
    } catch (e, s) {
      _log.warning("Error while diff device album", e, s);
    }
    return true;
  }

  /// The pre-rewrite fast path only fetched and persisted assets added since `dbAlbum`'s last
  /// sync (`NativeSyncApi.getAssetsCountSince`); there is no persisted per-album row count left
  /// to compute that delta against, so this fetches the album's current assets outright and
  /// relies on [_hashAndRecordUnknown] to skip whichever ones this device already has a row
  /// for — cheaper than the old count-since check would be to reimplement without its backing
  /// table, and idempotent either way.
  @visibleForTesting
  Future<bool> checkAddition(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    try {
      if (deviceAlbum.assetCount <= dbAlbum.assetCount) {
        _log.fine("Local album has modifications. Proceeding to full sync");
        return false;
      }

      final assets = await _nativeSyncApi.getAssetsForAlbum(deviceAlbum.id);
      await _hashAndRecordUnknown(assets);
      return true;
    } catch (e, s) {
      _log.warning("Error on fast syncing local album: ${dbAlbum.name}", e, s);
    }
    return false;
  }

  /// The pre-rewrite full path diffed the device's asset list against a persisted
  /// `local_album_asset_entity` snapshot to find adds/removes. With nothing persisted to diff
  /// against, this fetches every current asset in the album and hands it to
  /// [_hashAndRecordUnknown] — there is no equivalent "remove" half any more, since (per the
  /// class doc comment) a device album no longer losing an asset from its own tracked list is
  /// not itself a reason to touch `gallery_asset`.
  @visibleForTesting
  Future<bool> fullDiff(LocalAlbum dbAlbum, LocalAlbum deviceAlbum) async {
    try {
      final assets = deviceAlbum.assetCount > 0
          ? await _nativeSyncApi.getAssetsForAlbum(deviceAlbum.id)
          : <PlatformAsset>[];
      await _hashAndRecordUnknown(assets);
      return true;
    } catch (e, s) {
      _log.warning("Error on full syncing local album: ${dbAlbum.name}", e, s);
    }
    return true;
  }

  /// Filters out whichever of [assets] this device already has a `gallery_asset` row for (by
  /// `local_id`) before handing the rest to [_hashAndRecord] — the closest equivalent left to
  /// the pre-rewrite per-album incremental sync now that there is no persisted per-album asset
  /// list to diff against directly (see the class doc comment). Re-hashing an already-known
  /// asset would not be incorrect (`AssetWriter.upsertLocal` is a narrow, idempotent write) but
  /// would defeat the entire point of these methods being called on-demand for responsiveness
  /// rather than waiting for the next full [sync]/[fullSync] pass.
  Future<void> _hashAndRecordUnknown(List<PlatformAsset> assets) async {
    final unknown = <PlatformAsset>[];
    for (final asset in assets) {
      final existing = await _queries.byLocalId(asset.id);
      if (existing == null) {
        unknown.add(asset);
      }
    }
    await _hashAndRecord(unknown);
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
