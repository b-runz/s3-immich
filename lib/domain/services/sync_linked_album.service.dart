import 'package:drift/drift.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/local_album.service.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/store.provider.dart';
import 'package:logging/logging.dart';

final syncLinkedAlbumServiceProvider = Provider(
  (ref) => SyncLinkedAlbumService(
    ref.watch(localAlbumServiceProvider),
    ref.watch(remoteAlbumServiceProvider),
    ref.watch(storeServiceProvider),
    ref.watch(driftProvider),
  ),
);

/// Keeps a user's backup-selected local albums linked to a matching remote
/// album, creating one if none exists yet. Rewired against
/// [LocalAlbumService]/[RemoteAlbumService] (both real objects again as of
/// Task 12.4a/12.4b) rather than the deleted `DriftLocalAlbumRepository`/
/// `DriftRemoteAlbumRepository` this used before Task 0
/// (`git show 442babfa:lib/domain/services/sync_linked_album.service.dart`).
/// Unlike the pre-rewrite version, there is no direct
/// `DriftAlbumApiRepository` dependency here any more — every API call this
/// service used to make itself (`createDriftAlbum`, `addAssets`) now goes
/// through [RemoteAlbumService] instead, which owns that repository.
class SyncLinkedAlbumService {
  final LocalAlbumService _localAlbumService;
  final RemoteAlbumService _remoteAlbumService;
  final StoreService _storeService;

  /// See `AssetQueries`/`AssetWriter`'s own house style: built lazily from
  /// the same `Drift` connection this service holds, same precedent
  /// `ActionService`/`RemoteAlbumService` already follow.
  final Drift _drift;
  late final AssetQueries _queries = AssetQueries(_drift);

  /// Same direct-`NativeSyncApi` pattern `LocalAlbumService`/
  /// `CleanupService` already use for device-album membership — there is no
  /// persisted local-album-membership table under this schema (see
  /// `LocalAlbumService`'s class doc comment) to query instead.
  final NativeSyncApi _nativeSyncApi;

  SyncLinkedAlbumService(
    this._localAlbumService,
    this._remoteAlbumService,
    this._storeService,
    this._drift, {
    NativeSyncApi? nativeSyncApi,
  }) : _nativeSyncApi = nativeSyncApi ?? NativeSyncApi();

  final _log = Logger("SyncLinkedAlbumService");

  Future<void> syncLinkedAlbums(String userId) async {
    final selectedAlbums = await _localAlbumService.getBackupAlbums();

    await Future.wait(
      selectedAlbums.map((localAlbum) async {
        final linkedRemoteAlbumId = localAlbum.linkedRemoteAlbumId;
        if (linkedRemoteAlbumId == null) {
          _log.warning("No linked remote album ID found for local album: ${localAlbum.name}");
          return;
        }

        final remoteAlbum = await _remoteAlbumService.get(linkedRemoteAlbumId);
        if (remoteAlbum == null) {
          _log.warning("Linked remote album not found for ID: $linkedRemoteAlbumId");
          return;
        }

        // get assets that are uploaded but not in the remote album
        final assetIds = await _getLinkedAssetIds(localAlbum.id, linkedRemoteAlbumId);
        _log.fine("Syncing ${assetIds.length} assets to remote album: ${remoteAlbum.name}");
        if (assetIds.isNotEmpty) {
          await _remoteAlbumService.addAssets(albumId: remoteAlbum.id, assetIds: assetIds);
        }
      }),
    );
  }

  Future<void> manageLinkedAlbums(List<LocalAlbum> localAlbums, String ownerId) async {
    try {
      for (final album in localAlbums) {
        await _processLocalAlbum(album, ownerId);
      }
    } catch (error, stackTrace) {
      _log.severe("Error managing linked albums", error, stackTrace);
    }
  }

  /// Processes a single local album to ensure proper linking with remote albums
  Future<void> _processLocalAlbum(LocalAlbum localAlbum, String ownerId) {
    final hasLinkedRemoteAlbum = localAlbum.linkedRemoteAlbumId != null;

    if (hasLinkedRemoteAlbum) {
      return _handleLinkedAlbum(localAlbum);
    } else {
      return _handleUnlinkedAlbum(localAlbum, ownerId);
    }
  }

  /// Handles albums that are already linked to a remote album
  Future<void> _handleLinkedAlbum(LocalAlbum localAlbum) async {
    final remoteAlbumId = localAlbum.linkedRemoteAlbumId!;
    final remoteAlbum = await _remoteAlbumService.get(remoteAlbumId);

    final remoteAlbumExists = remoteAlbum != null;
    if (!remoteAlbumExists) {
      return _localAlbumService.unlinkRemoteAlbum(localAlbum.id);
    }
  }

  /// Handles albums that are not linked to any remote album
  Future<void> _handleUnlinkedAlbum(LocalAlbum localAlbum, String ownerId) async {
    final existingRemoteAlbum = await _findRemoteAlbumByName(localAlbum.name);

    if (existingRemoteAlbum != null) {
      return _linkToExistingRemoteAlbum(localAlbum, existingRemoteAlbum);
    } else {
      return _createAndLinkNewRemoteAlbum(localAlbum);
    }
  }

  /// The deleted `DriftRemoteAlbumRepository.getByName` ran a single
  /// targeted query; `RemoteAlbumService` (Task 12.4b) does not restore it
  /// since nothing else needs a by-name lookup, so this reuses `getAll()`
  /// and searches client-side. This runs once per backup-selected local
  /// album that isn't linked yet, not in a hot loop.
  Future<RemoteAlbum?> _findRemoteAlbumByName(String name) async {
    final albums = await _remoteAlbumService.getAll();
    for (final album in albums) {
      if (album.name == name) {
        return album;
      }
    }
    return null;
  }

  /// Links a local album to an existing remote album
  Future<void> _linkToExistingRemoteAlbum(LocalAlbum localAlbum, RemoteAlbum existingRemoteAlbum) {
    return _localAlbumService.linkRemoteAlbum(localAlbum.id, existingRemoteAlbum.id);
  }

  /// Creates a new remote album and links it to the local album
  Future<void> _createAndLinkNewRemoteAlbum(LocalAlbum localAlbum) async {
    final newRemoteAlbum = await _remoteAlbumService.createAlbum(
      title: localAlbum.name,
      owner: _storeService.get(StoreKey.currentUser),
      assetIds: const [],
    );
    return _localAlbumService.linkRemoteAlbum(localAlbum.id, newRemoteAlbum.id);
  }

  /// Local asset ids that are members of [localAlbumId], have already been
  /// uploaded (a `gallery_asset` row exists with a non-empty `remote_key`),
  /// and are NOT already members of [remoteAlbumId] (no `gallery_album_asset`
  /// row for that pair yet) — the same three-part filter the deleted
  /// `DriftRemoteAlbumRepository.getLinkedAssetIds` ran as one SQL join,
  /// rewritten as `NativeSyncApi` (device membership; see the field doc
  /// comment above) plus a per-id `AssetQueries.byLocalId` lookup, since
  /// there is no persisted local-album-membership table left to join
  /// against on this side.
  ///
  /// Not part of the album-membership-join-table plan's own task list
  /// (`docs/superpowers/specs/2026-09-08-album-membership-join-table-design.md`
  /// only names `remote_album.service.dart`'s two storage-touching spots) —
  /// this was a third, missed `album_tokens` reader that stopped compiling
  /// the moment Task 1 dropped the column, discovered only because Task 5's
  /// test harness transitively imports this file
  /// (`ForegroundUploadService` -> `platform.provider.dart` ->
  /// `background_worker.service.dart` -> `auth.service.dart` ->
  /// `background_sync.dart` -> `sync_linked_album.dart` -> here). Fixed
  /// in-line rather than left broken since it sits on a real production path
  /// (`syncLinkedAlbumServiceProvider`), not dead code.
  Future<List<String>> _getLinkedAssetIds(String localAlbumId, String remoteAlbumId) async {
    final localIds = await _nativeSyncApi.getAssetIdsForAlbum(localAlbumId);

    final linkedAssetIds = <String>[];
    for (final localId in localIds) {
      final row = await _queries.byLocalId(localId);
      if (row == null || row.remoteKey.isEmpty) {
        continue;
      }

      final existingMembership = await _drift
          .customSelect(
            'SELECT 1 FROM gallery_album_asset WHERE album_id = ? AND checksum = ? LIMIT 1',
            variables: [Variable.withString(remoteAlbumId), Variable.withString(row.checksum)],
          )
          .getSingleOrNull();
      if (existingMembership != null) {
        continue;
      }

      linkedAssetIds.add(row.remoteKey);
    }
    return linkedAssetIds;
  }
}
