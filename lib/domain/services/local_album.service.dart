import 'dart:convert';

import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/utils/datetime_helpers.dart';

/// Sort keys for [LocalAlbumService.getAll] — previously declared by the deleted
/// `DriftLocalAlbumRepository` (`git show 442babfa:lib/infrastructure/repositories/local_album.repository.dart`).
/// Re-declared here since this is the only class left that has any use for them.
enum SortLocalAlbumsBy { id, backupSelection, isIosSharedAlbum, name, assetCount, newestAsset }

/// Device-side ("local") albums have no table under the unified schema — Task 0 deleted
/// `local_album_entity`/`local_album_asset_entity` with nothing recreating them. This isn't an
/// oversight to fill in: `AssetService.getSourceAlbums`'s doc comment
/// (`lib/domain/services/asset.service.dart`) already establishes, for the exact same
/// "which on-device album is this asset in" question, that device-side album *membership*
/// isn't part of this schema at all, and `gallery_schema.dart` has no local-album table to
/// confirm it — `AlbumEntity`/`album_tokens` are S3/remote albums only (Task 12.4b's
/// concern), not this app's device-local folders.
///
/// So this service never persists membership: every read of "what albums exist" or "what's in
/// this album" goes straight at [NativeSyncApi] — the same platform channel
/// `LocalSyncService` already uses — so it is always exactly what the OS reports right now,
/// never a stale cache. [getSourceAlbums] is the one place this shows a real, deliberate cost:
/// with no reverse index left, it asks the platform once per device album whether a single
/// asset is a current member. That is fine for the single-asset lookup
/// `driftCandidateBackupAlbumInfoProvider` uses it for (bounded by device album count, not
/// asset count) and would not be if any caller looped it over many assets — there is no such
/// caller.
///
/// [LocalAlbum.backupSelection] (the user's choice of which albums to back up or exclude) and
/// [LocalAlbum.linkedRemoteAlbumId] (a local-to-remote album link), by contrast, are genuine
/// app state, not device state — there is nothing on the platform side to query them from. They
/// still need to survive a restart: the design spec's "UI contract is behavioural, not
/// structural" section rules out a user's backup-album selections silently resetting on every
/// launch as exactly the kind of user-visible regression this rewrite must not introduce, even
/// though (per `LocalSyncService`'s own doc comment) the backup queue itself is flat now and no
/// longer gated by this selection. With no schema table available for them (adding one is
/// outside this task's file list) they are persisted as one JSON blob under a single new
/// `StoreKey<String>` (`StoreKey.localAlbumPrefsJson`, `lib/domain/models/store.model.dart`) —
/// `Store` is already this codebase's established "reach a service from anywhere, no DI"
/// singleton (`GallerySyncService.instance`'s doc comment calls out the same precedent), which
/// matters here specifically because `providers/infrastructure/album.provider.dart`
/// (Task 12.4b's file, not this one's) constructs this class with the bare
/// `const LocalAlbumService()` it already used before this task — the default (`const`,
/// zero-argument) constructor call has to keep compiling unchanged.
class LocalAlbumService {
  /// [nativeSyncApi] is `null` in every real call site (constructing a fresh [NativeSyncApi]
  /// per call, via [_nativeSyncApi], is what keeps this a zero-argument `const`-constructible
  /// class — see the class doc comment) and exists solely so tests can inject a mock without
  /// touching the platform channel.
  const LocalAlbumService({NativeSyncApi? nativeSyncApi}) : _injectedNativeSyncApi = nativeSyncApi;

  final NativeSyncApi? _injectedNativeSyncApi;

  NativeSyncApi get _nativeSyncApi => _injectedNativeSyncApi ?? NativeSyncApi();

  Future<List<LocalAlbum>> getAll({Set<SortLocalAlbumsBy> sortBy = const {}}) async {
    final deviceAlbums = await _nativeSyncApi.getAlbums();
    final prefs = _readPrefs();
    final albums = deviceAlbums.map((a) => _toLocalAlbum(a, prefs[a.id])).toList();
    _sort(albums, sortBy);
    return albums;
  }

  /// Mirrors the pre-rewrite repository's "most recently created asset in the album" pick, but
  /// there is no persisted, already-sorted `local_asset_entity` to query: this fetches the
  /// album's current assets from the platform and picks the newest by `createdAt` itself.
  Future<LocalAsset?> getThumbnail(String albumId) async {
    final assets = await _nativeSyncApi.getAssetsForAlbum(albumId);
    if (assets.isEmpty) {
      return null;
    }

    var newest = assets.first;
    for (final asset in assets.skip(1)) {
      if ((asset.createdAt ?? 0) > (newest.createdAt ?? 0)) {
        newest = asset;
      }
    }
    return _toLocalAsset(newest);
  }

  Future<void> update(LocalAlbum album) async {
    final prefs = _readPrefs();
    prefs[album.id] = (backupSelection: album.backupSelection, linkedRemoteAlbumId: album.linkedRemoteAlbumId);
    await _writePrefs(prefs);
  }

  Future<int> getCount() async => (await _nativeSyncApi.getAlbums()).length;

  Future<void> unlinkRemoteAlbum(String id) async {
    final prefs = _readPrefs();
    final existing = prefs[id];
    if (existing == null) {
      return;
    }
    prefs[id] = (backupSelection: existing.backupSelection, linkedRemoteAlbumId: null);
    await _writePrefs(prefs);
  }

  Future<void> linkRemoteAlbum(String localAlbumId, String remoteAlbumId) async {
    final prefs = _readPrefs();
    final existing = prefs[localAlbumId];
    prefs[localAlbumId] = (
      backupSelection: existing?.backupSelection ?? BackupSelection.none,
      linkedRemoteAlbumId: remoteAlbumId,
    );
    await _writePrefs(prefs);
  }

  Future<List<LocalAlbum>> getBackupAlbums() async {
    final albums = await getAll();
    return albums.where((a) => a.backupSelection == BackupSelection.selected).toList();
  }

  /// See the class doc comment's note on [getSourceAlbums]'s cost. Mirrors the pre-rewrite
  /// `DriftLocalAssetRepository.getSourceAlbums`'s `backupSelection` filter and
  /// name-ascending order (`git show 442babfa:lib/infrastructure/repositories/local_asset.repository.dart`).
  Future<List<LocalAlbum>> getSourceAlbums(String localAssetId, {BackupSelection? backupSelection}) async {
    final albums = await getAll();
    final matches = <LocalAlbum>[];
    for (final album in albums) {
      if (backupSelection != null && album.backupSelection != backupSelection) {
        continue;
      }
      final memberIds = await _nativeSyncApi.getAssetIdsForAlbum(album.id);
      if (memberIds.contains(localAssetId)) {
        matches.add(album);
      }
    }
    matches.sort((a, b) => a.name.compareTo(b.name));
    return matches;
  }

  void _sort(List<LocalAlbum> albums, Set<SortLocalAlbumsBy> sortBy) {
    if (sortBy.isEmpty) {
      return;
    }

    albums.sort((a, b) {
      for (final sort in sortBy) {
        final cmp = switch (sort) {
          SortLocalAlbumsBy.id => a.id.compareTo(b.id),
          SortLocalAlbumsBy.backupSelection => a.backupSelection.index.compareTo(b.backupSelection.index),
          SortLocalAlbumsBy.isIosSharedAlbum => (a.isIosSharedAlbum == b.isIosSharedAlbum)
              ? 0
              : (a.isIosSharedAlbum ? 1 : -1),
          SortLocalAlbumsBy.name => a.name.compareTo(b.name),
          SortLocalAlbumsBy.assetCount => b.assetCount.compareTo(a.assetCount),
          SortLocalAlbumsBy.newestAsset => b.updatedAt.compareTo(a.updatedAt),
        };
        if (cmp != 0) {
          return cmp;
        }
      }
      return 0;
    });
  }

  LocalAlbum _toLocalAlbum(PlatformAlbum album, _AlbumPrefs? pref) {
    return LocalAlbum(
      id: album.id,
      name: album.name,
      updatedAt: tryFromSecondsSinceEpoch(album.updatedAt, isUtc: true) ?? DateTime.timestamp(),
      assetCount: album.assetCount,
      isIosSharedAlbum: album.isCloud,
      backupSelection: pref?.backupSelection ?? BackupSelection.none,
      linkedRemoteAlbumId: pref?.linkedRemoteAlbumId,
    );
  }

  LocalAsset _toLocalAsset(PlatformAsset asset) {
    return LocalAsset(
      id: asset.id,
      name: asset.name,
      checksum: null,
      type: AssetType.values.elementAtOrNull(asset.type) ?? AssetType.other,
      createdAt: tryFromSecondsSinceEpoch(asset.createdAt, isUtc: true) ?? DateTime.timestamp(),
      updatedAt: tryFromSecondsSinceEpoch(asset.updatedAt, isUtc: true) ?? DateTime.timestamp(),
      width: asset.width,
      height: asset.height,
      durationMs: asset.durationMs,
      isFavorite: asset.isFavorite,
      orientation: asset.orientation,
      playbackStyle: _toPlaybackStyle(asset.playbackStyle),
      adjustmentTime: tryFromSecondsSinceEpoch(asset.adjustmentTime, isUtc: true),
      latitude: asset.latitude,
      longitude: asset.longitude,
      isEdited: false,
    );
  }

  static AssetPlaybackStyle _toPlaybackStyle(PlatformAssetPlaybackStyle style) => switch (style) {
    PlatformAssetPlaybackStyle.unknown => AssetPlaybackStyle.unknown,
    PlatformAssetPlaybackStyle.image => AssetPlaybackStyle.image,
    PlatformAssetPlaybackStyle.video => AssetPlaybackStyle.video,
    PlatformAssetPlaybackStyle.imageAnimated => AssetPlaybackStyle.imageAnimated,
    PlatformAssetPlaybackStyle.livePhoto => AssetPlaybackStyle.livePhoto,
    PlatformAssetPlaybackStyle.videoLooping => AssetPlaybackStyle.videoLooping,
  };

  Map<String, _AlbumPrefs> _readPrefs() {
    final raw = Store.tryGet(StoreKey.localAlbumPrefsJson);
    if (raw == null || raw.isEmpty) {
      return {};
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return {};
      }

      final result = <String, _AlbumPrefs>{};
      for (final entry in decoded.entries) {
        final albumId = entry.key;
        final value = entry.value;
        if (albumId is! String || value is! Map) {
          continue;
        }
        final selectionName = value['backupSelection'];
        final selection = selectionName is String
            ? BackupSelection.values.firstWhere((s) => s.name == selectionName, orElse: () => BackupSelection.none)
            : BackupSelection.none;
        result[albumId] = (
          backupSelection: selection,
          linkedRemoteAlbumId: value['linkedRemoteAlbumId'] as String?,
        );
      }
      return result;
    } on FormatException {
      return {};
    }
  }

  Future<void> _writePrefs(Map<String, _AlbumPrefs> prefs) async {
    final encoded = jsonEncode(
      prefs.map(
        (albumId, pref) => MapEntry(albumId, {
          'backupSelection': pref.backupSelection.name,
          'linkedRemoteAlbumId': pref.linkedRemoteAlbumId,
        }),
      ),
    );
    await Store.put(StoreKey.localAlbumPrefsJson, encoded);
  }
}

typedef _AlbumPrefs = ({BackupSelection backupSelection, String? linkedRemoteAlbumId});
