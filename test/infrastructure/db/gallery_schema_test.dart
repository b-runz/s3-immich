import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;

  setUp(() {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
  });

  tearDown(() async {
    await db.close();
  });

  group('gallery_asset', () {
    test('an inserted row round-trips every column group', () async {
      await db
          .into(db.galleryAssetEntity)
          .insert(
            GalleryAssetEntityCompanion.insert(
              checksum: const Value('checksum-1'),
              type: const Value(AssetType.image),
              name: const Value('IMG_0001.jpg'),
              nameNormalized: const Value('img 0001 jpg'),
              localId: const Value('local-1'),
              remoteKey: const Value('remote-1'),
              thumbKey: const Value('.thumbs/remote-1'),
              livePhotoKey: const Value('live-1'),
              faceSidecarKey: const Value('.faces/remote-1.json.gz'),
              width: const Value(1920),
              height: const Value(1080),
              durationMs: const Value(0),
              orientation: const Value(1),
              sortTimeUtcMs: const Value(1000),
              addedAtUtcMs: const Value(2000),
              fileModifiedUtcMs: const Value(3000),
              latitude: const Value(51.5),
              longitude: const Value(-0.1),
              hasLocation: const Value(true),
              placeCity: const Value('London'),
              placeState: const Value('England'),
              placeCountry: const Value('UK'),
              cameraMake: const Value('Canon'),
              cameraModel: const Value('EOS R5'),
              lens: const Value('RF 50mm'),
              iso: const Value(100),
              fNumber: const Value(1.8),
              exposureTime: const Value('1/125 s'),
              focalLength: const Value(50.0),
              fileSizeBytes: const Value(4096),
              mimeType: const Value('image/jpeg'),
              isFavorite: const Value(true),
              visibility: const Value(AssetVisibility.timeline),
              backupState: const Value(1),
              backedUpAtUtcMs: const Value(4000),
              backupAttempts: const Value(2),
              backupError: const Value('timed out'),
              faceScannedAtMs: const Value(5000),
              ocrScannedAtMs: const Value(6000),
              labelScannedAtMs: const Value(7000),
              labelModel: const Value('gcv-v1'),
              labelFailures: const Value(0),
              ocrText: const Value('hello world'),
              labelText: const Value('dog beach'),
              cameraText: const Value('canon eos r5'),
            ),
          );

      final row = await (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals('checksum-1'))).getSingle();

      expect(row.checksum, 'checksum-1');
      expect(row.type, AssetType.image);
      expect(row.name, 'IMG_0001.jpg');
      expect(row.nameNormalized, 'img 0001 jpg');
      expect(row.localId, 'local-1');
      expect(row.remoteKey, 'remote-1');
      expect(row.thumbKey, '.thumbs/remote-1');
      expect(row.livePhotoKey, 'live-1');
      expect(row.faceSidecarKey, '.faces/remote-1.json.gz');
      expect(row.width, 1920);
      expect(row.height, 1080);
      expect(row.durationMs, 0);
      expect(row.orientation, 1);
      expect(row.sortTimeUtcMs, 1000);
      expect(row.addedAtUtcMs, 2000);
      expect(row.fileModifiedUtcMs, 3000);
      expect(row.latitude, 51.5);
      expect(row.longitude, -0.1);
      expect(row.hasLocation, isTrue);
      expect(row.placeCity, 'London');
      expect(row.placeState, 'England');
      expect(row.placeCountry, 'UK');
      expect(row.cameraMake, 'Canon');
      expect(row.cameraModel, 'EOS R5');
      expect(row.lens, 'RF 50mm');
      expect(row.iso, 100);
      expect(row.fNumber, 1.8);
      expect(row.exposureTime, '1/125 s');
      expect(row.focalLength, 50.0);
      expect(row.fileSizeBytes, 4096);
      expect(row.mimeType, 'image/jpeg');
      expect(row.isFavorite, isTrue);
      expect(row.visibility, AssetVisibility.timeline);
      expect(row.backupState, 1);
      expect(row.backedUpAtUtcMs, 4000);
      expect(row.backupAttempts, 2);
      expect(row.backupError, 'timed out');
      expect(row.faceScannedAtMs, 5000);
      expect(row.ocrScannedAtMs, 6000);
      expect(row.labelScannedAtMs, 7000);
      expect(row.labelModel, 'gcv-v1');
      expect(row.labelFailures, 0);
      expect(row.ocrText, 'hello world');
      expect(row.labelText, 'dog beach');
      expect(row.cameraText, 'canon eos r5');
    });

    test('omitting optional columns yields sentinel defaults, never null', () async {
      await db
          .into(db.galleryAssetEntity)
          .insert(GalleryAssetEntityCompanion.insert(checksum: const Value('checksum-2')));

      final row = await (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals('checksum-2'))).getSingle();

      expect(row.type, AssetType.other);
      expect(row.name, '');
      expect(row.nameNormalized, '');
      expect(row.localId, '');
      expect(row.remoteKey, '');
      expect(row.thumbKey, '');
      expect(row.livePhotoKey, '');
      expect(row.faceSidecarKey, '');
      expect(row.width, 0);
      expect(row.height, 0);
      expect(row.durationMs, 0);
      expect(row.orientation, 0);
      expect(row.sortTimeUtcMs, 0);
      expect(row.addedAtUtcMs, 0);
      expect(row.fileModifiedUtcMs, 0);
      expect(row.latitude, 0.0);
      expect(row.longitude, 0.0);
      expect(row.hasLocation, isFalse);
      expect(row.placeCity, '');
      expect(row.placeState, '');
      expect(row.placeCountry, '');
      expect(row.cameraMake, '');
      expect(row.cameraModel, '');
      expect(row.lens, '');
      expect(row.iso, 0);
      expect(row.fNumber, 0.0);
      expect(row.exposureTime, '');
      expect(row.focalLength, 0.0);
      expect(row.fileSizeBytes, 0);
      expect(row.mimeType, '');
      expect(row.isFavorite, isFalse);
      expect(row.visibility, AssetVisibility.timeline);
      expect(row.backupState, 0);
      expect(row.backedUpAtUtcMs, 0);
      expect(row.backupAttempts, 0);
      expect(row.backupError, '');
      expect(row.faceScannedAtMs, 0);
      expect(row.ocrScannedAtMs, 0);
      expect(row.labelScannedAtMs, 0);
      expect(row.labelModel, '');
      expect(row.labelFailures, 0);
      expect(row.ocrText, '');
      expect(row.labelText, '');
      expect(row.cameraText, '');
    });

    test('a second row with the same checksum conflicts rather than duplicating', () async {
      await db
          .into(db.galleryAssetEntity)
          .insert(GalleryAssetEntityCompanion.insert(checksum: const Value('dup'), name: const Value('first')));

      await expectLater(
        db
            .into(db.galleryAssetEntity)
            .insert(GalleryAssetEntityCompanion.insert(checksum: const Value('dup'), name: const Value('second'))),
        throwsA(anything),
      );

      final rows = await (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals('dup'))).get();
      expect(rows, hasLength(1));
      expect(rows.single.name, 'first');
    });
  });

  group('gallery_label cascade', () {
    test('a label row is deleted by cascade when its asset is deleted', () async {
      await db.customStatement('PRAGMA foreign_keys = ON');

      await db
          .into(db.galleryAssetEntity)
          .insert(GalleryAssetEntityCompanion.insert(checksum: const Value('with-label')));
      await db
          .into(db.galleryLabelEntity)
          .insert(GalleryLabelEntityCompanion.insert(checksum: 'with-label', label: 'dog'));

      var labels = await db.select(db.galleryLabelEntity).get();
      expect(labels, hasLength(1));

      await (db.delete(db.galleryAssetEntity)..where((t) => t.checksum.equals('with-label'))).go();

      labels = await db.select(db.galleryLabelEntity).get();
      expect(labels, isEmpty);
    });

    test('a face row is deleted by cascade when its asset is deleted', () async {
      await db.customStatement('PRAGMA foreign_keys = ON');

      await db
          .into(db.galleryAssetEntity)
          .insert(GalleryAssetEntityCompanion.insert(checksum: const Value('with-face')));
      await db
          .into(db.galleryFaceEntity)
          .insert(GalleryFaceEntityCompanion.insert(faceId: 'face-1', checksum: 'with-face'));

      var faces = await db.select(db.galleryFaceEntity).get();
      expect(faces, hasLength(1));

      await (db.delete(db.galleryAssetEntity)..where((t) => t.checksum.equals('with-face'))).go();

      faces = await db.select(db.galleryFaceEntity).get();
      expect(faces, isEmpty);
    });
  });

  group('gallery_album_asset', () {
    test('a membership row round-trips', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-1'));
      await db
          .into(db.galleryAssetEntity)
          .insert(GalleryAssetEntityCompanion.insert(checksum: const Value('member-1')));
      await db
          .into(db.galleryAlbumAssetEntity)
          .insert(GalleryAlbumAssetEntityCompanion.insert(albumId: 'album-1', checksum: 'member-1'));

      final row = await (db.select(
        db.galleryAlbumAssetEntity,
      )..where((t) => t.albumId.equals('album-1') & t.checksum.equals('member-1'))).getSingle();

      expect(row.albumId, 'album-1');
      expect(row.checksum, 'member-1');
    });

    test('membership rows are deleted by cascade when their album is deleted', () async {
      await db.customStatement('PRAGMA foreign_keys = ON');

      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-cascade'));
      await db
          .into(db.galleryAssetEntity)
          .insert(GalleryAssetEntityCompanion.insert(checksum: const Value('member-cascade')));
      await db
          .into(db.galleryAlbumAssetEntity)
          .insert(GalleryAlbumAssetEntityCompanion.insert(albumId: 'album-cascade', checksum: 'member-cascade'));

      var members = await db.select(db.galleryAlbumAssetEntity).get();
      expect(members, hasLength(1));

      await (db.delete(db.albumEntity)..where((t) => t.albumId.equals('album-cascade'))).go();

      members = await db.select(db.galleryAlbumAssetEntity).get();
      expect(members, isEmpty);
    });

    test('membership rows are deleted by cascade when their asset is deleted', () async {
      await db.customStatement('PRAGMA foreign_keys = ON');

      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-2'));
      await db
          .into(db.galleryAssetEntity)
          .insert(GalleryAssetEntityCompanion.insert(checksum: const Value('with-membership')));
      await db
          .into(db.galleryAlbumAssetEntity)
          .insert(GalleryAlbumAssetEntityCompanion.insert(albumId: 'album-2', checksum: 'with-membership'));

      var members = await db.select(db.galleryAlbumAssetEntity).get();
      expect(members, hasLength(1));

      await (db.delete(db.galleryAssetEntity)..where((t) => t.checksum.equals('with-membership'))).go();

      members = await db.select(db.galleryAlbumAssetEntity).get();
      expect(members, isEmpty);
    });
  });

  group('person / album / label_embedding / import_failure', () {
    test('person round-trips and defaults isConfirmed to false', () async {
      await db.into(db.personEntity).insert(PersonEntityCompanion.insert(personId: 'p1', name: const Value('Alice')));
      final row = await (db.select(db.personEntity)..where((t) => t.personId.equals('p1'))).getSingle();
      expect(row.name, 'Alice');
      expect(row.isConfirmed, isFalse);
      expect(row.coverFaceId, '');
    });

    test('album round-trips', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'a1', name: const Value('Trip')));
      final row = await (db.select(db.albumEntity)..where((t) => t.albumId.equals('a1'))).getSingle();
      expect(row.name, 'Trip');
    });

    test('label_embedding round-trips', () async {
      await db
          .into(db.labelEmbeddingEntity)
          .insert(LabelEmbeddingEntityCompanion.insert(label: 'dog', embedding: Uint8List.fromList([1, 2, 3])));
      final row = await (db.select(db.labelEmbeddingEntity)..where((t) => t.label.equals('dog'))).getSingle();
      expect(row.embedding, [1, 2, 3]);
      expect(row.model, '');
      expect(row.resolvedAtUtcMs, 0);
    });

    test('import_failure round-trips with attempts defaulting to 1', () async {
      await db
          .into(db.importFailureEntity)
          .insert(ImportFailureEntityCompanion.insert(localId: 'l1', reason: const Value('permission denied')));
      final row = await (db.select(db.importFailureEntity)..where((t) => t.localId.equals('l1'))).getSingle();
      expect(row.reason, 'permission denied');
      expect(row.attempts, 1);
      expect(row.lastTryUtcMs, 0);
    });
  });
}
