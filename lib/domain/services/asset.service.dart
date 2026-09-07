import 'package:drift/drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_mapper.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

/// `RemoteAssetRepository`/`DriftLocalAssetRepository` went with the old
/// schema (Task 0); every read below goes through `AssetQueries`/
/// `asset_mapper.dart` instead, same house style as `ActionService`
/// (`lib/services/action.service.dart`).
///
/// Two methods have no equivalent left at all rather than a straightforward
/// rewire:
/// - [getStack] — `gallery_asset` has no `stack_id` column (see
///   `asset_mapper.dart`'s own note: `stackId` is always `null`), so
///   `asset.stackId == null` is now unconditionally true and this always
///   takes the empty branch. Stacks are gone, not deferred — `stack.provider.dart`
///   was already deleted as dead code in Task 12.3a for the same reason.
/// - [getSourceAlbums] — needs `local_album`/`local_album_asset`, which Task
///   0 deleted outright with nothing recreating them (device-side album
///   membership isn't part of this schema; see the design spec). Task 12.3b
///   already deferred the same "which on-device album is this asset in"
///   lookup pattern (`getRemovalCandidates`'s album exclusions, device-album
///   diffing) to Task 12.4's `local_album.service.dart` — this is the same
///   deferral, not a new one.
///
/// `DriftTrashedLocalAssetRepository`/`trashedLocalAssetRepository`
/// (`lib/providers/infrastructure/asset.provider.dart`) is unrelated to
/// either of the above: it reconciled the **device's own OS-level** trash
/// (`processTrashSnapshot`, iOS shared-album trash diffing — see
/// `git show 442babfa:lib/infrastructure/repositories/trashed_local_asset.repository.dart`),
/// not this app's (nonexistent) trashcan. It was never wired into
/// `AssetService` even before Task 0 (`assetServiceProvider` never passed it
/// to the constructor) and depended entirely on the deleted
/// `local_album`/`local_asset` tables, so it is dead code with nothing
/// referencing it — dropped from `asset.provider.dart` the same way
/// `stack.provider.dart` was dropped in Task 12.3a.
class AssetService {
  final Drift _drift;
  late final AssetQueries _queries = AssetQueries(_drift);
  late final $GalleryAssetEntityTable _assets = $GalleryAssetEntityTable(_drift);

  AssetService(this._drift);

  Future<BaseAsset?> getAsset(BaseAsset asset) async {
    final row = asset is LocalAsset
        ? await _queries.byLocalId(asset.id)
        : await _queries.byRemoteKey((asset as RemoteAsset).id);
    return row == null ? null : toDomain(row);
  }

  /// No reactivity left to watch: `AssetWriter` writes through raw
  /// `customStatement` calls (see `asset_writer.dart`), which Drift never
  /// propagates to a `.watch()` stream regardless of who is listening — the
  /// entire Task 6 read path (`AssetQueries`) is `Future`-based for the same
  /// reason. This wraps the one-shot fetch in a `Stream` purely so callers
  /// written against the old reactive signature keep compiling.
  Stream<BaseAsset?> watchAsset(BaseAsset asset) => getAsset(asset).asStream();

  Future<List<LocalAsset?>> getLocalAssetsByChecksum(String checksum) async {
    final row = await _queries.byChecksum(checksum);
    if (row == null) {
      return const [];
    }
    final asset = toDomain(row);
    // A row with a `remote_key` maps to a `RemoteAsset`, never a
    // `LocalAsset` — see `asset_mapper.dart`. There is no separate
    // "local representation" of a row once it has an S3 key under this
    // schema, so this returns empty rather than a stand-in.
    return asset is LocalAsset ? [asset] : const [];
  }

  Future<RemoteAsset?> getRemoteAssetByChecksum(String checksum) async {
    final row = await _queries.byChecksum(checksum);
    if (row == null) {
      return null;
    }
    final asset = toDomain(row);
    return asset is RemoteAsset ? asset : null;
  }

  Future<RemoteAsset?> getRemoteAsset(String id) async {
    final row = await _queries.byRemoteKey(id);
    if (row == null) {
      return null;
    }
    final asset = toDomain(row);
    return asset is RemoteAsset ? asset : null;
  }

  Future<List<RemoteAsset>> getStack(RemoteAsset asset) async {
    if (asset.stackId == null) {
      return const [];
    }
    return [asset];
  }

  Future<ExifInfo?> getExif(BaseAsset asset) async {
    if (!asset.hasRemote) {
      return null;
    }

    // `hasRemote` is only ever true for a `RemoteAsset` under this schema's
    // mapper — a `LocalAsset`'s `remoteId` is always `null` (see
    // `asset_mapper.dart`) — so the id here is always `asset.id`, not a
    // separately-tracked `remoteId`.
    final id = (asset as RemoteAsset).id;
    final row = await _queries.byRemoteKey(id);
    return row == null ? null : toDomainWithExif(row).exifInfo;
  }

  /// Groups by `place_city` directly on `gallery_asset` — no `remote_exif`
  /// join needed any more, unlike the pre-rewrite
  /// `RemoteAssetRepository.getPlaces`. [userId] is unused: this schema has
  /// no `owner_id` column (single-writer, single-device — see the design
  /// spec), so there is only ever one local user's places.
  Future<List<(String, String)>> getPlaces(String userId) async {
    final rows =
        await (_drift.select(_assets)
              ..where(
                (t) =>
                    t.placeCity.equals('').not() &
                    t.remoteKey.equals('').not() &
                    t.visibility.equalsValue(AssetVisibility.timeline),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.placeCity)]))
            .get();

    final seen = <String>{};
    final places = <(String, String)>[];
    for (final row in rows) {
      if (seen.add(row.placeCity)) {
        places.add((row.placeCity, row.remoteKey));
      }
    }
    return places;
  }

  Future<(int local, int remote)> getAssetCounts() async {
    final local = await _count((t) => t.localId.equals('').not());
    final remote = await _count((t) => t.remoteKey.equals('').not());
    return (local, remote);
  }

  /// Under this schema a row cannot exist in `gallery_asset` without a
  /// checksum already (it is the primary key) — the pre-rewrite
  /// "discovered but not yet hashed" `local_asset_entity` state can't exist
  /// any more (Task 12.3b's rewrite: a photo that fails to hash goes to
  /// `import_failure` instead and is never inserted). So every row with a
  /// `local_id` is, by construction, already hashed; this is the same count
  /// as `getAssetCounts().local`.
  Future<int> getLocalHashedCount() => _count((t) => t.localId.equals('').not());

  /// See the class doc comment — deferred to Task 12.4's
  /// `local_album.service.dart`, same as 12.3b's device-album deferrals.
  Future<List<LocalAlbum>> getSourceAlbums(String localAssetId, {BackupSelection? backupSelection}) async {
    return const [];
  }

  Future<int> _count(Expression<bool> Function($GalleryAssetEntityTable) where) async {
    final countExp = _assets.checksum.count();
    final query = _drift.selectOnly(_assets)
      ..addColumns([countExp])
      ..where(where(_assets));
    final row = await query.getSingle();
    return row.read(countExp) ?? 0;
  }
}
