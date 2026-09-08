import 'dart:async';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_mapper.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/models/albums/album_search.model.dart';
import 'package:immich_mobile/providers/album/album_sort_by_options.provider.dart';
import 'package:immich_mobile/repositories/drift_album_api_repository.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/services/local_user.dart';
import 'package:logging/logging.dart';

/// A fetch-everything limit for the handful of queries below (`getAssets`,
/// `getDateRange`, `deleteAlbum`'s membership cleanup) that must see every
/// member of an album, never a UI-page-sized slice — same reasoning and same
/// constant value as `TimelineService._kFetchAllLimit`
/// (`lib/domain/services/timeline.service.dart`).
const _kFetchAllLimit = 1000000;

/// A `RemoteAlbum` field that has no column on `AlbumEntity`
/// (`lib/infrastructure/db/gallery_schema.dart`) and therefore cannot
/// survive an app restart under this schema — see the class doc comment.
final _unpersistedTimestamp = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

/// Categorizes a heterogeneous asset selection into the candidates that can
/// be added to an album immediately (already on the server) and the local-only
/// candidates that must be uploaded first.
class AlbumAssetCandidates {
  final List<String> remoteAssetIds;
  final List<LocalAsset> localAssetsToUpload;

  const AlbumAssetCandidates({required this.remoteAssetIds, required this.localAssetsToUpload});
}

/// Album CRUD and membership against the unified schema.
///
/// **Metadata.** `AlbumEntity` (`gallery_schema.dart`) is deliberately
/// narrow — `albumId` and `name`, nothing else — so every other `RemoteAlbum`
/// field the pre-rewrite `RemoteAlbumEntity` used to carry (`description`,
/// `createdAt`, `updatedAt`, `thumbnailAssetId`, `isActivityEnabled`,
/// `order`) has no column to persist into. This is a genuine gap between the
/// new schema and what `RemoteAlbum` models, reported rather than worked
/// around with an invented column (out of this task's scope; that file is
/// `gallery_schema.dart`, Task 1/6/7's territory). What each does instead:
/// - `description`/`isActivityEnabled`/`order` reconstruct as a fixed
///   default (`''`/`false`/`AlbumAssetOrder.desc`) on every read — they
///   simply don't survive a restart.
/// - `createdAt`/`updatedAt` reconstruct as [_unpersistedTimestamp] (a fixed
///   sentinel, not "now") so repeated reads of the same album stay `==`
///   rather than drifting on every call — [sortAlbums]' `created`/
///   `lastModified` orderings degenerate to insertion order as a result.
/// - `thumbnailAssetId` is NOT a stored default: it's recomputed on every
///   read from the album's current membership (`_queries.byAlbumId`,
///   first result), so it self-heals if that asset is later removed from
///   the album, matching the *intent* of the pre-rewrite repository's
///   "pick `assetIds.first` if unset" default without needing a column to
///   remember the choice in.
/// - `ownerId`/`ownerName`/`isShared` do not need a column: this fork is
///   single-user (`kLocalUserId`, `lib/services/local_user.dart`), so the
///   owner is always [kLocalUser] and `isShared` is always `false` — see
///   the multi-user sharing methods' own doc comments below.
///
/// **Membership.** `gallery_album_asset`, a join table (see
/// `docs/superpowers/specs/2026-09-08-album-membership-join-table-design.md`),
/// same as `ActionService.removeFromAlbum`'s pattern
/// (`lib/services/action.service.dart`): call the (fake, in-process) "API"
/// first, then use [AssetWriter.addAlbumId]/[AssetWriter.removeAlbumId] —
/// narrow, single-row insert/delete statements — to reflect the change
/// locally. Unlike `ActionService`'s doc comment for `setAlbumCover` (which
/// defers its write entirely to the local server's future `AlbumHandler`,
/// since a second write there would race the same row), album *metadata*
/// here does NOT defer: the pre-rewrite `album_handler.dart` never actually
/// persisted a create/update either (`git show
/// 442babfa:lib/infrastructure/local_server/handlers/album_handler.dart` —
/// `_createAlbum` returned a stub, `_updateAlbum` was a pass-through
/// re-read), so `RemoteAlbumService`'s own `AlbumEntity` write has always
/// been the actual local persistence path for album metadata, not a
/// redundant second writer.
class RemoteAlbumService {
  static final _logger = Logger('RemoteAlbumService');

  final DriftAlbumApiRepository _albumApiRepository;
  final ForegroundUploadService _uploadService;

  final Drift _drift;
  late final AssetQueries _queries = AssetQueries(_drift);
  late final AssetWriter _writer = AssetWriter(_drift);

  RemoteAlbumService(this._albumApiRepository, this._uploadService, this._drift);

  /// Categorizes a heterogeneous asset selection into already-on-server IDs
  /// and local assets that still need to be uploaded.
  static AlbumAssetCandidates categorizeCandidates(Iterable<BaseAsset> assets) {
    final remoteIds = <String>[];
    final localToUpload = <LocalAsset>[];
    for (final asset in assets) {
      if (asset is RemoteAsset) {
        remoteIds.add(asset.id);
      } else if (asset is LocalAsset) {
        final remoteId = asset.remoteId;
        if (remoteId != null) {
          remoteIds.add(remoteId);
        } else {
          localToUpload.add(asset);
        }
      }
    }
    return AlbumAssetCandidates(remoteAssetIds: remoteIds, localAssetsToUpload: localToUpload);
  }

  Stream<RemoteAlbum?> watchAlbum(String albumId) {
    final query = _drift.albumEntity.select()..where((t) => t.albumId.equals(albumId));
    return query.watchSingleOrNull().asyncMap((row) => row == null ? null : _toDomain(row));
  }

  /// Renders every album at once, so — unlike [get] — this fetches every
  /// album-tagged asset in a single scan via [_allMembersByAlbum] rather
  /// than calling [_toDomain]'s per-album fallback once per row: N albums
  /// used to mean N calls to [AssetQueries.byAlbumId], each one a full
  /// `LIKE` scan over `gallery_asset` (see that method's doc comment), for a
  /// combined cost of N table scans to render one list.
  Future<List<RemoteAlbum>> getAll() async {
    final rows = await _drift.albumEntity.select().get();
    final membersByAlbum = await _allMembersByAlbum();
    return Future.wait(rows.map((row) => _toDomain(row, members: membersByAlbum[row.albumId])));
  }

  Future<RemoteAlbum?> get(String albumId) async {
    final row = await (_drift.albumEntity.select()..where((t) => t.albumId.equals(albumId))).getSingleOrNull();
    return row == null ? null : _toDomain(row);
  }

  Future<List<RemoteAlbum>> sortAlbums(
    List<RemoteAlbum> albums,
    AlbumSortMode sortMode, {
    bool isReverse = false,
  }) async {
    // list of albums sorted ascendingly according to the selected sort mode
    final List<RemoteAlbum> sorted = switch (sortMode) {
      AlbumSortMode.created => albums.sortedBy((album) => album.createdAt),
      AlbumSortMode.title => albums.sortedBy((album) => album.name),
      AlbumSortMode.lastModified => albums.sortedBy((album) => album.updatedAt),
      AlbumSortMode.assetCount => albums.sortedBy((album) => album.assetCount),
      AlbumSortMode.mostRecent => await _sortByAssetDate(albums, aggregation: AssetDateAggregation.end),
      AlbumSortMode.mostOldest => await _sortByAssetDate(albums, aggregation: AssetDateAggregation.start),
    };
    final effectiveOrder = isReverse ? sortMode.defaultOrder.reverse() : sortMode.defaultOrder;

    return (effectiveOrder == SortOrder.asc ? sorted : sorted.reversed).toList();
  }

  List<RemoteAlbum> searchAlbums(
    List<RemoteAlbum> albums,
    String query,
    String? userId, [
    QuickFilterMode filterMode = QuickFilterMode.all,
  ]) {
    final lowerQuery = query.toLowerCase();
    List<RemoteAlbum> filtered = albums;

    // Apply text search filter
    if (query.isNotEmpty) {
      filtered = filtered
          .where(
            (album) =>
                album.name.toLowerCase().contains(lowerQuery) || album.description.toLowerCase().contains(lowerQuery),
          )
          .toList();
    }

    if (userId != null) {
      switch (filterMode) {
        case QuickFilterMode.myAlbums:
          filtered = filtered.where((album) => album.ownerId == userId).toList();
          break;
        case QuickFilterMode.sharedWithMe:
          filtered = filtered.where((album) => album.ownerId != userId).toList();
          break;
        case QuickFilterMode.all:
          break;
      }
    }

    return filtered;
  }

  Future<RemoteAlbum> createAlbum({
    required String title,
    required UserDto owner,
    required List<String> assetIds,
    String? description,
  }) async {
    final album = await _albumApiRepository.createDriftAlbum(
      title,
      owner,
      description: description,
      assetIds: assetIds,
    );

    await _drift.albumEntity.insertOnConflictUpdate(
      AlbumEntityCompanion(albumId: Value(album.id), name: Value(album.name)),
    );

    return album;
  }

  /// Only [name] survives a restart — see the class doc comment's note on
  /// `AlbumEntity`'s narrow column set. The other fields still round-trip
  /// through the (fake) API call and are reflected in the returned
  /// [RemoteAlbum] for immediate UI feedback (`RemoteAlbumNotifier.updateAlbum`
  /// replaces its in-memory copy with exactly this return value).
  Future<RemoteAlbum> updateAlbum(
    String albumId, {
    String? name,
    String? description,
    String? thumbnailAssetId,
    bool? isActivityEnabled,
    AlbumAssetOrder? order,
  }) async {
    final updatedAlbum = await _albumApiRepository.updateAlbum(
      albumId,
      kLocalUser,
      name: name,
      description: description,
      thumbnailAssetId: thumbnailAssetId,
      isActivityEnabled: isActivityEnabled,
      order: order,
    );

    if (name != null) {
      await (_drift.update(_drift.albumEntity)..where((t) => t.albumId.equals(albumId))).write(
        AlbumEntityCompanion(name: Value(name)),
      );
    }

    return updatedAlbum;
  }

  Future<(DateTime, DateTime)> getDateRange(String albumId) async {
    final members = await _queries.byAlbumId(albumId, limit: _kFetchAllLimit);
    if (members.isEmpty) {
      final now = DateTime.now();
      return (now, now);
    }

    // `byAlbumId` orders by `sort_time_utc_ms DESC`, so the first row is the
    // newest and the last is the oldest.
    return (_epochMs(members.last.sortTimeUtcMs), _epochMs(members.first.sortTimeUtcMs));
  }

  /// Multi-user album sharing — sharing an album with another *server*
  /// account — is permanently dead, not deferred, the same way
  /// `lib/domain/utils/migrate_cloud_ids.dart` (Task 12.3b) and
  /// `providers/infrastructure/stack.provider.dart` (Task 12.3a, deleted
  /// outright) treat their own now-impossible multi-account/multi-device
  /// features. This fork has exactly one user
  /// (`kLocalUserId`, `lib/services/local_user.dart`) and no server for a
  /// second account to exist on — there is no one to share with. Confirmed
  /// dead rather than assumed: every call site
  /// (`lib/presentation/pages/drift_user_selection.page.dart`'s
  /// `driftUsersProvider`) lists *other* rows of `user_entity` to invite,
  /// and `user_entity` only ever contains the single local user in this
  /// fork, so that picker is already permanently empty — this method
  /// returning `const []` changes nothing a user could previously do.
  Future<List<UserDto>> getSharedUsers(String albumId) async {
    return const [];
  }

  /// See [getSharedUsers] — same dead feature, same reasoning. `null` is the
  /// correct "no such membership" answer for a fork where nobody but the
  /// owner is ever a member.
  Future<AlbumUserRole?> getUserRole(String albumId, String userId) async {
    return null;
  }

  Future<List<RemoteAsset>> getAssets(String albumId) async {
    final rows = await _queries.byAlbumId(albumId, limit: _kFetchAllLimit);
    return rows.map(toDomain).whereType<RemoteAsset>().toList();
  }

  Future<int> addAssets({required String albumId, required List<String> assetIds}) async {
    final album = await _albumApiRepository.addAssets(albumId, assetIds);

    for (final remoteId in album.added) {
      final row = await _queries.byRemoteKey(remoteId);
      if (row != null) {
        await _writer.addAlbumId(row.checksum, albumId);
      }
    }

    return album.added.length;
  }

  /// !TODO The name here is not clear as we have addAssets method above,
  /// which is only add remote assets to album, for the next PR, we will allow
  /// adding local assets from album from the timeline as well with this flow.
  /// So saving that for the next refactor
  Future<int> addAssetsToAlbum({
    required String albumId,
    required UserDto uploader,
    required AlbumAssetCandidates candidates,
    UploadCallbacks uploadCallbacks = const UploadCallbacks(),
    Completer<void>? cancelToken,
  }) async {
    int addedCount = 0;
    if (candidates.remoteAssetIds.isNotEmpty) {
      addedCount += await addAssets(albumId: albumId, assetIds: candidates.remoteAssetIds);
    }
    if (candidates.localAssetsToUpload.isNotEmpty) {
      addedCount += await _uploadAndAddLocals(
        albumId,
        uploader,
        candidates.localAssetsToUpload,
        uploadCallbacks,
        cancelToken,
      );
    }
    return addedCount;
  }

  Future<int> _uploadAndAddLocals(
    String albumId,
    UserDto uploader,
    List<LocalAsset> localAssets,
    UploadCallbacks userCallbacks,
    Completer<void>? cancelToken,
  ) async {
    int addedCount = 0;
    final pendingAdds = <Future<void>>[];
    final localById = {for (final a in localAssets) a.id: a};

    final wrappedCallbacks = UploadCallbacks(
      onProgress: (localId, filename, bytes, totalBytes) => _runUploadCallback(
        'Upload progress callback failed for $localId',
        () => userCallbacks.onProgress?.call(localId, filename, bytes, totalBytes),
      ),
      onICloudProgress: (localId, progress) => _runUploadCallback(
        'iCloud progress callback failed for $localId',
        () => userCallbacks.onICloudProgress?.call(localId, progress),
      ),
      onError: (localId, errorMessage) => _runUploadCallback(
        'Upload error callback failed for $localId',
        () => userCallbacks.onError?.call(localId, errorMessage),
      ),
      onSuccess: (localId, remoteId) {
        _runUploadCallback(
          'Upload success callback failed for $localId',
          () => userCallbacks.onSuccess?.call(localId, remoteId),
        );
        final source = localById[localId];
        if (source == null) {
          _logger.warning('Upload success for $localId but source LocalAsset missing; skipping album link');
          return;
        }
        pendingAdds.add(
          linkUploadedAssetToAlbum(albumId, remoteId, uploader, source)
              .then<void>((added) {
                addedCount += added;
              })
              .catchError((Object error, StackTrace stack) {
                _logger.warning('Failed to add uploaded asset $remoteId to album $albumId', error, stack);
              }),
        );
      },
    );

    await _uploadService.uploadManual(localAssets, ownerId: uploader.id, callbacks: wrappedCallbacks, cancelToken: cancelToken);
    await Future.wait(pendingAdds);
    return addedCount;
  }

  void _runUploadCallback(String message, void Function() callback) {
    try {
      callback();
    } catch (error, stack) {
      _logger.warning(message, error, stack);
    }
  }

  /// Links a freshly-uploaded asset to an album. Unlike the pre-rewrite
  /// version, there is no placeholder row to upsert first: by the time an
  /// upload's `onSuccess` callback fires, `ForegroundUploadService` has
  /// already called `AssetWriter.recordBackup` for this checksum (see its
  /// doc comment), which is what set `remote_key` to [remoteId] in the
  /// first place — the row this looks up by [AssetQueries.byRemoteKey] is
  /// therefore already there. No join table exists to insert into either
  /// (see the class doc comment), so this is just the API call plus
  /// [AssetWriter.addAlbumId].
  Future<int> linkUploadedAssetToAlbum(String albumId, String remoteId, UserDto uploader, LocalAsset source) async {
    final result = await _albumApiRepository.addAssets(albumId, [remoteId]);
    if (result.added.isEmpty) {
      return 0;
    }

    final row = await _queries.byRemoteKey(remoteId);
    if (row == null) {
      _logger.warning('Uploaded asset $remoteId has no gallery_asset row yet; skipping album link');
      return 0;
    }

    await _writer.addAlbumId(row.checksum, albumId);
    return result.added.length;
  }

  /// Deletes the album's metadata row. `gallery_album_asset.album_id` carries
  /// an `onDelete: cascade` FK back to `album` (Task 1 of
  /// `docs/superpowers/specs/2026-09-08-album-membership-join-table-design.md`),
  /// so the delete below already drops every membership row for [albumId] —
  /// no manual per-member cleanup loop needed.
  Future<void> deleteAlbum(String albumId) async {
    await _albumApiRepository.deleteAlbum(albumId);

    await _drift.albumEntity.deleteWhere((t) => t.albumId.equals(albumId));
  }

  /// See [getSharedUsers]'s doc comment — dead multi-user feature, safe
  /// no-op.
  Future<void> addUsers({required String albumId, required List<String> userIds}) async {}

  /// See [getSharedUsers]'s doc comment — dead multi-user feature, safe
  /// no-op.
  Future<void> removeUser(String albumId, {required String userId}) async {}

  /// See [getSharedUsers]'s doc comment — an "activity" (comment) feed is
  /// itself a multi-user feature with no one but the owner to post to in
  /// this fork, so there is nothing for this toggle to enable. Safe no-op;
  /// `RemoteAlbum.isActivityEnabled` always reconstructs as `false` (see the
  /// class doc comment).
  Future<void> setActivityStatus(String albumId, bool enabled) async {}

  Future<int> getCount() {
    return _drift.managers.albumEntity.count();
  }

  /// Not part of this task's Step 3/4 (`_allMembersByAlbum`/`deleteAlbum`),
  /// but a third `album_tokens`-backed read in this same file the design
  /// doc's "no call-site changes" note didn't account for — left as-is it
  /// wouldn't compile (`GalleryAssetEntityData` has no `albumTokens` getter
  /// since Task 1 dropped the column), so it's fixed here too, against
  /// `gallery_album_asset` directly since `AssetQueries` has no
  /// "albums for checksum" query to call instead.
  Future<List<RemoteAlbum>> getAlbumsContainingAsset(String assetId) async {
    final row = await _queries.byRemoteKey(assetId);
    if (row == null) {
      return [];
    }

    final albumIdRows = await _drift
        .customSelect(
          'SELECT album_id FROM gallery_album_asset WHERE checksum = ?',
          variables: [Variable.withString(row.checksum)],
        )
        .get();

    final albums = <RemoteAlbum>[];
    for (final albumIdRow in albumIdRows) {
      final album = await get(albumIdRow.read<String>('album_id'));
      if (album != null) {
        albums.add(album);
      }
    }
    return albums;
  }

  /// Mirrors the pre-rewrite `getSortedAlbumIds`' shape: albums that have at
  /// least one asset are sorted ascending by that asset date, and albums
  /// with none are appended afterwards in their original relative order
  /// (there is no date to sort them by) rather than being interleaved via a
  /// `DateTime.now()` stand-in.
  Future<List<RemoteAlbum>> _sortByAssetDate(
    List<RemoteAlbum> albums, {
    required AssetDateAggregation aggregation,
  }) async {
    if (albums.isEmpty) {
      return [];
    }

    final membersByAlbum = await _allMembersByAlbum();
    final withDate = <(RemoteAlbum, int)>[];
    final empty = <RemoteAlbum>[];

    for (final album in albums) {
      final members = membersByAlbum[album.id] ?? const [];
      if (members.isEmpty) {
        empty.add(album);
        continue;
      }
      // Ordered newest-first, same as `AssetQueries.byAlbumId`: first = newest (`end`), last = oldest (`start`).
      final ms = aggregation == AssetDateAggregation.start ? members.last.sortTimeUtcMs : members.first.sortTimeUtcMs;
      withDate.add((album, ms));
    }

    withDate.sort((a, b) => a.$2.compareTo(b.$2));

    return [...withDate.map((e) => e.$1), ...empty];
  }

  /// [members] lets a batch caller ([getAll]) pass in the row's slice of an
  /// already-fetched [_allMembersByAlbum] map instead of triggering another
  /// [AssetQueries.byAlbumId] scan; a single-album caller ([get],
  /// [watchAlbum]) omits it and this falls back to fetching just that one
  /// album's members, which is the right-sized query when only one album is
  /// needed.
  Future<RemoteAlbum> _toDomain(AlbumEntityData row, {List<_AlbumMember>? members}) async {
    final resolved = members ?? await _membersFor(row.albumId);
    return RemoteAlbum(
      id: row.albumId,
      name: row.name,
      ownerId: kLocalUserId,
      ownerName: kLocalUser.name,
      description: '',
      createdAt: _unpersistedTimestamp,
      updatedAt: _unpersistedTimestamp,
      thumbnailAssetId: resolved.isEmpty ? null : resolved.first.remoteKey,
      isActivityEnabled: false,
      order: AlbumAssetOrder.desc,
      assetCount: resolved.length,
      isShared: false,
    );
  }

  Future<List<_AlbumMember>> _membersFor(String albumId) async {
    final rows = await _queries.byAlbumId(albumId, limit: _kFetchAllLimit);
    return rows.map((r) => _AlbumMember(remoteKey: r.remoteKey, sortTimeUtcMs: r.sortTimeUtcMs)).toList();
  }

  /// One indexed join across every membership row, bucketed by album id in
  /// Dart — the batched alternative to calling [AssetQueries.byAlbumId] once
  /// per album. Unlike the `album_tokens` era this replaces, each row now
  /// belongs to exactly one `album_id` (a `gallery_album_asset` row is a
  /// single membership, not a space-joined list), so a single asset can
  /// still land in more than one bucket, just via more than one row rather
  /// than one row naming more than one album. Ordered `sort_time_utc_ms DESC`
  /// up front so each bucket comes out newest-first without a separate
  /// per-album sort, matching `byAlbumId`'s own ordering.
  Future<Map<String, List<_AlbumMember>>> _allMembersByAlbum() async {
    final rows = await _drift
        .customSelect(
          'SELECT m.album_id, a.remote_key, a.sort_time_utc_ms FROM gallery_album_asset m '
          'JOIN gallery_asset a ON a.checksum = m.checksum ORDER BY a.sort_time_utc_ms DESC',
        )
        .get();

    final byAlbum = <String, List<_AlbumMember>>{};
    for (final row in rows) {
      final member = _AlbumMember(
        remoteKey: row.read<String>('remote_key'),
        sortTimeUtcMs: row.read<int>('sort_time_utc_ms'),
      );
      (byAlbum[row.read<String>('album_id')] ??= []).add(member);
    }
    return byAlbum;
  }
}

class _AlbumMember {
  final String remoteKey;
  final int sortTimeUtcMs;
  const _AlbumMember({required this.remoteKey, required this.sortTimeUtcMs});
}

DateTime _epochMs(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
