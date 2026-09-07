import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/services/local_user.dart';

/// Maps a `gallery_asset` row (`GalleryAssetEntityData`, Drift's generated
/// row class) onto the domain's existing sealed `BaseAsset` hierarchy. This
/// is the only place that decides whether a row becomes a `RemoteAsset` or
/// a `LocalAsset` — see the spec's "Two identity spaces, deliberately"
/// section.
///
/// **The single most important rule in this file:** `RemoteAsset.id` is
/// `row.remoteKey`, never `row.checksum`. The image-loading pipeline
/// presigns `RemoteAsset.id` directly as an S3 object key
/// (`getOriginalUrlForRemoteId`), so putting the checksum there breaks
/// every image load — silently, with no compile error.
///
/// `row.type` and `row.visibility` are already `AssetType` /
/// `AssetVisibility` — the exact domain enums declared in
/// `base_asset.model.dart` (Drift's `intEnum<AssetType>()` /
/// `intEnum<AssetVisibility>()` columns reuse those types directly), so no
/// enum-to-enum translation happens here.
///
/// `createdAt`/`updatedAt`: the schema has three epoch-ms time columns —
/// `sort_time_utc_ms`, `added_at_utc_ms`, `file_modified_utc_ms` — but
/// `BaseAsset` has only two `DateTime` fields. `sort_time_utc_ms` is what
/// `AssetQueries.timeline` orders by, which is exactly the role
/// `BaseAsset.createdAt` played before this rewrite (the old
/// `timeline.repository.dart` ordered by `createdAt` descending), so
/// `createdAt` comes from `sort_time_utc_ms`. `updatedAt` comes from
/// `file_modified_utc_ms`, the closest remaining "last touched" signal.
/// `added_at_utc_ms` (when this device's database first saw the row) has no
/// domain-model equivalent and is not surfaced.
///
/// Gaps — fields the schema carries no column for, filled with a documented
/// default instead of an invented column:
/// - `isEdited` — no column on `gallery_asset`. Always `false`.
/// - `thumbHash` (`RemoteAsset`) — no column. Always `null`.
/// - `stackId` (`RemoteAsset`) — no column. Always `null`.
/// - `adjustmentTime` (`LocalAsset`) — no column. Always `null`.
/// - `row.mimeType` has nowhere to go: `ExifInfo` has no mime-type field, so
///   it is read from the row but dropped, not mapped.
BaseAsset toDomain(GalleryAssetEntityData row) {
  return row.remoteKey.isNotEmpty ? _remoteAssetFrom(row) : toLocalAsset(row);
}

/// Builds a `RemoteAssetExif` straight from one row's flattened EXIF
/// columns — no second query. Its return type is fixed to `RemoteAssetExif`
/// (unlike [toDomain] this does not branch on variant); callers are
/// expected to only invoke it for a row that represents a remote asset.
RemoteAssetExif toDomainWithExif(GalleryAssetEntityData row) {
  return RemoteAssetExif(
    id: row.remoteKey,
    localId: row.localId.isEmpty ? null : row.localId,
    name: row.name,
    ownerId: kLocalUserId,
    checksum: row.checksum.isEmpty ? null : row.checksum,
    type: row.type,
    createdAt: _epochMs(row.sortTimeUtcMs),
    updatedAt: _epochMs(row.fileModifiedUtcMs),
    width: _nullIfZeroI(row.width),
    height: _nullIfZeroI(row.height),
    durationMs: _nullIfZeroI(row.durationMs),
    isFavorite: row.isFavorite,
    thumbHash: null,
    visibility: row.visibility,
    livePhotoVideoId: row.livePhotoKey.isEmpty ? null : row.livePhotoKey,
    stackId: null,
    isEdited: false,
    exifInfo: _exifInfoFrom(row),
  );
}

RemoteAsset _remoteAssetFrom(GalleryAssetEntityData row) {
  return RemoteAsset(
    id: row.remoteKey,
    localId: row.localId.isEmpty ? null : row.localId,
    name: row.name,
    ownerId: kLocalUserId,
    checksum: row.checksum.isEmpty ? null : row.checksum,
    type: row.type,
    createdAt: _epochMs(row.sortTimeUtcMs),
    updatedAt: _epochMs(row.fileModifiedUtcMs),
    width: _nullIfZeroI(row.width),
    height: _nullIfZeroI(row.height),
    durationMs: _nullIfZeroI(row.durationMs),
    isFavorite: row.isFavorite,
    thumbHash: null,
    visibility: row.visibility,
    livePhotoVideoId: row.livePhotoKey.isEmpty ? null : row.livePhotoKey,
    stackId: null,
    isEdited: false,
    deletedAt: null,
  );
}

/// Builds a `LocalAsset` straight from one row, regardless of whether
/// `row.remoteKey` is also set — [toDomain] only calls this for a
/// local-only row, but `CleanupService.getRemovalCandidates`
/// (`lib/services/cleanup.service.dart`) needs the same mapping for a row
/// that has BOTH a local and a remote copy (that is the whole point of the
/// method: it only ever selects rows already backed up), so this is public
/// rather than staying private to [toDomain]'s branch.
LocalAsset toLocalAsset(GalleryAssetEntityData row) {
  final livePhotoVideoId = row.livePhotoKey.isEmpty ? null : row.livePhotoKey;
  return LocalAsset(
    id: row.localId,
    remoteId: null,
    name: row.name,
    checksum: row.checksum.isEmpty ? null : row.checksum,
    type: row.type,
    createdAt: _epochMs(row.sortTimeUtcMs),
    updatedAt: _epochMs(row.fileModifiedUtcMs),
    width: _nullIfZeroI(row.width),
    height: _nullIfZeroI(row.height),
    durationMs: _nullIfZeroI(row.durationMs),
    isFavorite: row.isFavorite,
    livePhotoVideoId: livePhotoVideoId,
    orientation: row.orientation,
    playbackStyle: _playbackStyleFor(row, livePhotoVideoId),
    adjustmentTime: null,
    latitude: row.hasLocation ? row.latitude : null,
    longitude: row.hasLocation ? row.longitude : null,
    isEdited: false,
  );
}

/// Mirrors `BaseAsset.playbackStyle`'s own computed logic (video type wins,
/// then a live photo, then an animated image, then a plain image) so a
/// `LocalAsset`'s stored value agrees with what `RemoteAsset`'s inherited
/// getter would compute from the same row's type/live-photo-key/duration.
AssetPlaybackStyle _playbackStyleFor(GalleryAssetEntityData row, String? livePhotoVideoId) {
  if (row.type == AssetType.video) {
    return AssetPlaybackStyle.video;
  }
  if (livePhotoVideoId != null) {
    return AssetPlaybackStyle.livePhoto;
  }
  if (row.type == AssetType.image && row.durationMs > 0) {
    return AssetPlaybackStyle.imageAnimated;
  }
  if (row.type == AssetType.image) {
    return AssetPlaybackStyle.image;
  }
  return AssetPlaybackStyle.unknown;
}

ExifInfo _exifInfoFrom(GalleryAssetEntityData row) {
  return ExifInfo(
    fileSize: _nullIfZeroI(row.fileSizeBytes),
    make: row.cameraMake.isEmpty ? null : row.cameraMake,
    model: row.cameraModel.isEmpty ? null : row.cameraModel,
    lens: row.lens.isEmpty ? null : row.lens,
    iso: _nullIfZeroI(row.iso),
    f: _nullIfZeroD(row.fNumber),
    mm: _nullIfZeroD(row.focalLength),
    exposureSeconds: _exposureSecondsFromText(row.exposureTime),
    city: row.placeCity.isEmpty ? null : row.placeCity,
    state: row.placeState.isEmpty ? null : row.placeState,
    country: row.placeCountry.isEmpty ? null : row.placeCountry,
    latitude: row.hasLocation ? row.latitude : null,
    longitude: row.hasLocation ? row.longitude : null,
  );
}

/// `gallery_asset.exposure_time` is `TEXT` — the same storage shape as the
/// pre-rewrite `remote_exif_entity.exposureTime` column, which held a raw
/// shutter-speed string ("1/125" or "0.5"), NOT a formatted display string
/// like `ExifInfo.exposureTime`'s own getter produces ("1/125 s"). This
/// reuses the same numeric-or-fraction parse the old `ExifDtoConverter`
/// used, so a Task-13-migrated row round-trips into the same
/// `exposureSeconds` value the pre-rewrite app computed.
double? _exposureSecondsFromText(String text) {
  if (text.isEmpty) {
    return null;
  }
  final direct = double.tryParse(text);
  if (direct != null) {
    return direct;
  }
  final parts = text.split('/');
  if (parts.length == 2) {
    final numerator = double.tryParse(parts[0]);
    final denominator = double.tryParse(parts[1]);
    if (numerator != null && denominator != null && denominator != 0) {
      return numerator / denominator;
    }
  }
  return null;
}

DateTime _epochMs(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);

int? _nullIfZeroI(int value) => value == 0 ? null : value;

double? _nullIfZeroD(double value) => value == 0.0 ? null : value;
