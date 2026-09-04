import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_mapper.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/services/local_user.dart';

/// Builds a fully-populated `GalleryAssetEntityData` with the schema's own
/// sentinel defaults (empty string / zero / false), so each test only
/// overrides the columns it cares about. This constructs the generated row
/// class directly — no DB connection — because [toDomain] and
/// [toDomainWithExif] are pure functions of a row.
GalleryAssetEntityData row({
  String checksum = 'default-checksum',
  AssetType type = AssetType.image,
  String name = 'IMG_0001.jpg',
  String nameNormalized = 'img 0001 jpg',
  String localId = '',
  String remoteKey = '',
  String thumbKey = '',
  String livePhotoKey = '',
  String faceSidecarKey = '',
  int width = 0,
  int height = 0,
  int durationMs = 0,
  int orientation = 0,
  int sortTimeUtcMs = 0,
  int addedAtUtcMs = 0,
  int fileModifiedUtcMs = 0,
  double latitude = 0.0,
  double longitude = 0.0,
  bool hasLocation = false,
  String placeCity = '',
  String placeState = '',
  String placeCountry = '',
  String cameraMake = '',
  String cameraModel = '',
  String lens = '',
  int iso = 0,
  double fNumber = 0.0,
  String exposureTime = '',
  double focalLength = 0.0,
  int fileSizeBytes = 0,
  String mimeType = '',
  bool isFavorite = false,
  AssetVisibility visibility = AssetVisibility.timeline,
  int backupState = 0,
  int backedUpAtUtcMs = 0,
  int backupAttempts = 0,
  String backupError = '',
  int faceScannedAtMs = 0,
  int ocrScannedAtMs = 0,
  int labelScannedAtMs = 0,
  String labelModel = '',
  int labelFailures = 0,
  String ocrText = '',
  String labelText = '',
  String cameraText = '',
  String albumTokens = '',
}) {
  return GalleryAssetEntityData(
    checksum: checksum,
    type: type,
    name: name,
    nameNormalized: nameNormalized,
    localId: localId,
    remoteKey: remoteKey,
    thumbKey: thumbKey,
    livePhotoKey: livePhotoKey,
    faceSidecarKey: faceSidecarKey,
    width: width,
    height: height,
    durationMs: durationMs,
    orientation: orientation,
    sortTimeUtcMs: sortTimeUtcMs,
    addedAtUtcMs: addedAtUtcMs,
    fileModifiedUtcMs: fileModifiedUtcMs,
    latitude: latitude,
    longitude: longitude,
    hasLocation: hasLocation,
    placeCity: placeCity,
    placeState: placeState,
    placeCountry: placeCountry,
    cameraMake: cameraMake,
    cameraModel: cameraModel,
    lens: lens,
    iso: iso,
    fNumber: fNumber,
    exposureTime: exposureTime,
    focalLength: focalLength,
    fileSizeBytes: fileSizeBytes,
    mimeType: mimeType,
    isFavorite: isFavorite,
    visibility: visibility,
    backupState: backupState,
    backedUpAtUtcMs: backedUpAtUtcMs,
    backupAttempts: backupAttempts,
    backupError: backupError,
    faceScannedAtMs: faceScannedAtMs,
    ocrScannedAtMs: ocrScannedAtMs,
    labelScannedAtMs: labelScannedAtMs,
    labelModel: labelModel,
    labelFailures: labelFailures,
    ocrText: ocrText,
    labelText: labelText,
    cameraText: cameraText,
    albumTokens: albumTokens,
  );
}

void main() {
  group('toDomain — variant selection (T7: the single most important rule)', () {
    test('a non-empty remote_key maps to a RemoteAsset whose .id is remote_key, NOT checksum', () {
      final r = row(checksum: 'abc123checksum', remoteKey: '2024/01/01/photo.jpg');

      final asset = toDomain(r);

      expect(asset, isA<RemoteAsset>());
      final remote = asset as RemoteAsset;
      expect(remote.id, '2024/01/01/photo.jpg');
      expect(remote.id, isNot(equals('abc123checksum')));
      expect(remote.checksum, 'abc123checksum');
    });

    test('remote_key empty and a non-empty local_id maps to a LocalAsset whose .id is local_id, NOT checksum', () {
      final r = row(checksum: 'xyz789checksum', remoteKey: '', localId: 'photo-manager-id-42');

      final asset = toDomain(r);

      expect(asset, isA<LocalAsset>());
      final local = asset as LocalAsset;
      expect(local.id, 'photo-manager-id-42');
      expect(local.id, isNot(equals('xyz789checksum')));
      expect(local.remoteId, isNull);
    });

    test('both remote_key and local_id present maps to a RemoteAsset carrying localAssetId', () {
      final r = row(checksum: 'both-checksum', remoteKey: 'remote/key.jpg', localId: 'local-42');

      final asset = toDomain(r);

      expect(asset, isA<RemoteAsset>());
      final remote = asset as RemoteAsset;
      expect(remote.id, 'remote/key.jpg');
      expect(remote.localAssetId, 'local-42');
    });
  });

  group('constants the mapper supplies', () {
    test('deletedAt is always null on a RemoteAsset, regardless of row contents', () {
      final remote = toDomain(row(remoteKey: 'r1')) as RemoteAsset;
      expect(remote.deletedAt, isNull);
    });

    test('ownerId on a mapped RemoteAsset equals kLocalUserId', () {
      final remote = toDomain(row(remoteKey: 'r1')) as RemoteAsset;
      expect(remote.ownerId, kLocalUserId);
    });
  });

  group('sentinel-to-null mapping', () {
    test('width 0 maps to null; a non-zero width passes through as the int value', () {
      final zero = toDomain(row(remoteKey: 'r1', width: 0));
      final nonZero = toDomain(row(remoteKey: 'r1', width: 1200));

      expect(zero.width, isNull);
      expect(nonZero.width, 1200);
    });

    test('height 0 maps to null; non-zero passes through', () {
      final zero = toDomain(row(remoteKey: 'r1', height: 0));
      final nonZero = toDomain(row(remoteKey: 'r1', height: 800));

      expect(zero.height, isNull);
      expect(nonZero.height, 800);
    });

    test('empty live_photo_key maps to null livePhotoVideoId; non-empty passes through', () {
      final empty = toDomain(row(remoteKey: 'r1', livePhotoKey: ''));
      final present = toDomain(row(remoteKey: 'r1', livePhotoKey: 'video-key.mov'));

      expect(empty.livePhotoVideoId, isNull);
      expect(present.livePhotoVideoId, 'video-key.mov');
    });

    test('empty checksum maps to null (defensive; never actually empty since it is the PK)', () {
      // Constructing directly with an empty checksum is only possible in a test —
      // the real PK constraint on gallery_asset would reject it.
      final asset = toDomain(row(checksum: '', remoteKey: 'r1'));
      expect(asset.checksum, isNull);
    });
  });

  group('toDomainWithExif', () {
    test('populates ExifInfo from the row exif columns', () {
      final r = row(
        remoteKey: 'r1',
        cameraMake: 'Canon',
        cameraModel: 'EOS R5',
        iso: 400,
        placeCity: 'Springfield',
        latitude: 12.34,
        longitude: 56.78,
        hasLocation: true,
      );

      final asset = toDomainWithExif(r);

      expect(asset.exifInfo.make, 'Canon');
      expect(asset.exifInfo.model, 'EOS R5');
      expect(asset.exifInfo.iso, 400);
      expect(asset.exifInfo.city, 'Springfield');
      expect(asset.exifInfo.latitude, 12.34);
      expect(asset.exifInfo.longitude, 56.78);
    });

    test('a missing location (has_location false) yields null lat/long in ExifInfo', () {
      final r = row(remoteKey: 'r1', latitude: 12.34, longitude: 56.78, hasLocation: false);

      final asset = toDomainWithExif(r);

      expect(asset.exifInfo.latitude, isNull);
      expect(asset.exifInfo.longitude, isNull);
    });

    test('exposure_time is parsed from a fraction string into exposureSeconds', () {
      final asset = toDomainWithExif(row(remoteKey: 'r1', exposureTime: '1/125'));
      expect(asset.exifInfo.exposureSeconds, closeTo(1 / 125, 1e-9));
    });

    test('exposure_time is parsed from a plain numeric string into exposureSeconds', () {
      final asset = toDomainWithExif(row(remoteKey: 'r1', exposureTime: '0.5'));
      expect(asset.exifInfo.exposureSeconds, closeTo(0.5, 1e-9));
    });

    test('empty exposure_time yields a null exposureSeconds', () {
      final asset = toDomainWithExif(row(remoteKey: 'r1', exposureTime: ''));
      expect(asset.exifInfo.exposureSeconds, isNull);
    });
  });
}
