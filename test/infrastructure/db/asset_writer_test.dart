import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:mocktail/mocktail.dart';

Future<List<String>> _matches(Drift db, String match) async {
  final rows = await db
      .customSelect(
        'SELECT checksum FROM gallery_fts JOIN gallery_asset ON gallery_asset.rowid = gallery_fts.rowid '
        'WHERE gallery_fts MATCH ?',
        variables: [Variable.withString(match)],
      )
      .get();
  return rows.map((r) => r.read<String>('checksum')).toList();
}

void main() {
  late Drift db;
  late AssetWriter writer;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<GalleryAssetEntityData> rowFor(String checksum) =>
      (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals(checksum))).getSingle();

  Future<bool> isAlbumMember(String albumId, String checksum) async {
    final rows = await db
        .customSelect(
          'SELECT 1 FROM gallery_album_asset WHERE album_id = ? AND checksum = ?',
          variables: [Variable.withString(albumId), Variable.withString(checksum)],
        )
        .get();
    return rows.isNotEmpty;
  }

  group('upsertAsset', () {
    test('populates every derived column on a fresh checksum', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-b'));
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-a'));

      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'c1',
          name: 'IMG_0001.JPG',
          cameraMake: 'Canon',
          cameraModel: 'EOS R5',
          albumIds: ['album-b', 'album-a'],
        ),
      );

      final row = await rowFor('c1');
      expect(row.nameNormalized, 'img 0001 jpg');
      expect(row.cameraText, 'canon eos r5');
      expect(await isAlbumMember('album-b', 'c1'), isTrue);
      expect(await isAlbumMember('album-a', 'c1'), isTrue);
      expect(row.labelText, '', reason: 'no gallery_label rows exist yet for a brand-new asset');
    });

    test('camera_text folds only the non-empty half when make or model is missing', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1b', cameraModel: 'Pixel 9'));

      final row = await rowFor('c1b');
      expect(row.cameraText, 'pixel 9');
    });

    test('computes month_day from sort_time_utc_ms as the local calendar day', () async {
      final utcMs = DateTime(2024, 3, 15, 12).toUtc().millisecondsSinceEpoch;
      await writer.upsertAsset(GalleryAssetDraft(checksum: 'c1c', sortTimeUtcMs: utcMs));

      final row = await rowFor('c1c');
      expect(row.monthDay, '03-15');
    });
  });

  group('upsertLocal', () {
    test('on an existing checksum changes local_id and leaves other columns untouched', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c2', localId: 'local-old', remoteKey: 'remote-2', backupState: 1),
      );
      await writer.setLabels('c2', [const LabelDraft(text: 'dog', confidence: 0.9)]);

      await writer.upsertLocal('c2', 'local-new');

      final row = await rowFor('c2');
      expect(row.localId, 'local-new');
      expect(row.remoteKey, 'remote-2');
      expect(row.backupState, 1);
      expect(row.labelText, 'dog');
    });

    test('on an unknown checksum inserts a minimal row rather than throwing', () async {
      await writer.upsertLocal('c3', 'local-3');

      final row = await rowFor('c3');
      expect(row.localId, 'local-3');
      expect(row.remoteKey, '');
      expect(row.labelText, '');
    });
  });

  group('setLabels', () {
    test('replaces rather than appends', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c4'));

      await writer.setLabels('c4', [const LabelDraft(text: 'dog', confidence: 0.9)]);
      await writer.setLabels('c4', [const LabelDraft(text: 'cat', confidence: 0.8)]);

      final labels = await (db.select(db.galleryLabelEntity)..where((t) => t.checksum.equals('c4'))).get();
      expect(labels.map((l) => l.label).toList(), ['cat']);

      final row = await rowFor('c4');
      expect(row.labelText, 'cat');
    });

    test('sorts by confidence descending and dedupes folded text, preserving first-seen order', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c4b'));

      await writer.setLabels('c4b', [
        const LabelDraft(text: 'Dog', confidence: 0.5),
        const LabelDraft(text: 'Cat', confidence: 0.9),
        const LabelDraft(text: 'dog', confidence: 0.99), // folds to the same term as 'Dog', but ranks first
      ]);

      final row = await rowFor('c4b');
      expect(row.labelText, 'dog cat');
    });

    test('an empty list clears prior labels and label_text without throwing', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c5'));
      await writer.setLabels('c5', [const LabelDraft(text: 'dog', confidence: 0.9)]);

      await writer.setLabels('c5', []);

      final labels = await (db.select(db.galleryLabelEntity)..where((t) => t.checksum.equals('c5'))).get();
      expect(labels, isEmpty);

      final row = await rowFor('c5');
      expect(row.labelText, '');
    });
  });

  group('setOcr', () {
    test('writes the text verbatim, unfolded', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c6'));

      await writer.setOcr('c6', 'Café Total: \$42');

      final row = await rowFor('c6');
      expect(row.ocrText, 'Café Total: \$42');
    });
  });

  group('markScanned', () {
    test('stamps the right column per kind and leaves the others at zero', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c6b'));
      final at = DateTime.utc(2026, 1, 2, 3, 4, 5);

      await writer.markScanned('c6b', 'face', at: at);

      final row = await rowFor('c6b');
      expect(row.faceScannedAtMs, at.millisecondsSinceEpoch);
      expect(row.ocrScannedAtMs, 0);
      expect(row.labelScannedAtMs, 0);
    });

    test('ocr and label kinds stamp their own column', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c6c'));
      final at = DateTime.utc(2026, 1, 2, 3, 4, 5);

      await writer.markScanned('c6c', 'ocr', at: at);
      await writer.markScanned('c6c', 'label', at: at);

      final row = await rowFor('c6c');
      expect(row.ocrScannedAtMs, at.millisecondsSinceEpoch);
      expect(row.labelScannedAtMs, at.millisecondsSinceEpoch);
      expect(row.faceScannedAtMs, 0);
    });

    test('an unknown checksum is a no-op', () async {
      await writer.markScanned('does-not-exist', 'face');
      // No exception; nothing to assert on since there is no row.
    });

    test('rejects an unknown kind', () {
      expect(() => writer.markScanned('c6b', 'bogus'), throwsArgumentError);
    });
  });

  group('recordBackup', () {
    test('records thumb_key and live_photo_key so a later delete can find them', () async {
      await writer.recordBackup(
        const GalleryAssetDraft(
          checksum: 'c-backup',
          name: 'IMG_backup.jpg',
          remoteKey: 'remote-backup',
          thumbKey: '.thumbs/remote-backup',
          livePhotoKey: 'remote-backup.mov',
        ),
      );

      final row = await rowFor('c-backup');
      expect(row.remoteKey, 'remote-backup');
      expect(row.thumbKey, '.thumbs/remote-backup');
      expect(row.livePhotoKey, 'remote-backup.mov');

      final keys = await writer.deleteAsset('c-backup');
      expect(
        keys,
        {'remote-backup', '.thumbs/remote-backup', 'remote-backup.mov'},
        reason: 'a key recordBackup never stamps onto the row is invisible to deleteAsset and leaks in S3 forever',
      );
    });

    test('an empty thumbKey/livePhotoKey (no thumbnail, not a live photo) leaves those columns empty', () async {
      await writer.recordBackup(const GalleryAssetDraft(checksum: 'c-backup-2', remoteKey: 'remote-backup-2'));

      final row = await rowFor('c-backup-2');
      expect(row.thumbKey, '');
      expect(row.livePhotoKey, '');
    });

    test('does not touch face_sidecar_key set by an earlier write', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c-backup-3', faceSidecarKey: '.faces/remote-backup-3.json.gz'),
      );

      await writer.recordBackup(const GalleryAssetDraft(checksum: 'c-backup-3', remoteKey: 'remote-backup-3'));

      final row = await rowFor('c-backup-3');
      expect(
        row.faceSidecarKey,
        '.faces/remote-backup-3.json.gz',
        reason: 'recordBackup is deliberately narrower than upsertAsset — the face sidecar is recorded later, by '
            'the ML pipeline, not at initial backup time',
      );
    });
  });

  group('deleteAsset', () {
    Future<List<QueryRow>> tombstones() => db.customSelect('SELECT checksum, deleted_at_utc_ms FROM deleted_asset').get();

    test('returns exactly the non-empty S3 keys and removes children and the FTS entry', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'c7',
          name: 'findme',
          remoteKey: 'remote-7',
          thumbKey: '.thumbs/remote-7',
          livePhotoKey: '',
          faceSidecarKey: '.faces/remote-7.json.gz',
        ),
      );
      await db
          .into(db.galleryLabelEntity)
          .insert(GalleryLabelEntityCompanion.insert(checksum: 'c7', label: 'dog'));
      await db.into(db.galleryFaceEntity).insert(GalleryFaceEntityCompanion.insert(faceId: 'face-7', checksum: 'c7'));

      expect(await _matches(db, 'findme'), contains('c7'));

      final keys = await writer.deleteAsset('c7');

      expect(keys, {'remote-7', '.thumbs/remote-7', '.faces/remote-7.json.gz'});

      final labels = await (db.select(db.galleryLabelEntity)..where((t) => t.checksum.equals('c7'))).get();
      expect(labels, isEmpty, reason: 'gallery_label should cascade with the asset row');

      final faces = await (db.select(db.galleryFaceEntity)..where((t) => t.checksum.equals('c7'))).get();
      expect(faces, isEmpty, reason: 'gallery_face should cascade with the asset row');

      expect(
        await _matches(db, 'findme'),
        isNot(contains('c7')),
        reason: 'the AFTER DELETE trigger from Task 3 must fire on this write path, not just on a raw DELETE',
      );
    });

    test('on an unknown checksum returns an empty set and does not throw', () async {
      final keys = await writer.deleteAsset('does-not-exist');
      expect(keys, isEmpty);
    });

    test('leaves a deleted_asset tombstone carrying the checksum and the deletion time', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-tomb', remoteKey: 'remote-tomb'));
      final at = DateTime.utc(2026, 9, 11, 12, 0, 0);

      await writer.deleteAsset('c-tomb', at: at);

      final rows = await tombstones();
      expect(rows, hasLength(1));
      expect(rows.single.read<String>('checksum'), 'c-tomb');
      expect(rows.single.read<int>('deleted_at_utc_ms'), at.millisecondsSinceEpoch);
    });

    test('deleting the same checksum twice keeps one tombstone, stamped with the later time', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-twice', remoteKey: 'remote-twice'));
      await writer.deleteAsset('c-twice', at: DateTime.utc(2026, 9, 1));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-twice', remoteKey: 'remote-twice'));

      await writer.deleteAsset('c-twice', at: DateTime.utc(2026, 9, 11));

      final rows = await tombstones();
      expect(rows, hasLength(1));
      expect(rows.single.read<int>('deleted_at_utc_ms'), DateTime.utc(2026, 9, 11).millisecondsSinceEpoch);
    });

    test('an unknown checksum writes no tombstone', () async {
      await writer.deleteAsset('does-not-exist');

      expect(await tombstones(), isEmpty);
    });
  });

  group('removeAlbumId', () {
    test('drops only the matching row and leaves the others', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-a'));
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-b'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c8', albumIds: ['album-a', 'album-b']));

      await writer.removeAlbumId('c8', 'album-a');

      expect(await isAlbumMember('album-a', 'c8'), isFalse);
      expect(await isAlbumMember('album-b', 'c8'), isTrue);
    });

    test('is a no-op for an unknown checksum', () async {
      await writer.removeAlbumId('does-not-exist', 'album-a');
      // No exception is the assertion; there is no row to inspect.
    });

    test('is a no-op when the asset was never added to that album', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-a'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c9', albumIds: ['album-a']));

      await writer.removeAlbumId('c9', 'album-z');

      expect(await isAlbumMember('album-a', 'c9'), isTrue);
    });
  });

  group('addAlbumId', () {
    test('adds a new row alongside the existing ones', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-a'));
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-b'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c10', albumIds: ['album-a']));

      await writer.addAlbumId('c10', 'album-b');

      expect(await isAlbumMember('album-a', 'c10'), isTrue);
      expect(await isAlbumMember('album-b', 'c10'), isTrue);
    });

    test('adding an id already present is idempotent', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-a'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c11', albumIds: ['album-a']));

      await writer.addAlbumId('c11', 'album-a');

      final rows = await (db.select(
        db.galleryAlbumAssetEntity,
      )..where((t) => t.checksum.equals('c11') & t.albumId.equals('album-a'))).get();
      expect(rows, hasLength(1));
    });

    test('is a no-op for an unknown checksum', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'album-a'));

      await writer.addAlbumId('does-not-exist', 'album-a');

      expect(await isAlbumMember('album-a', 'does-not-exist'), isFalse);
    });
  });

  group('recordImportFailure', () {
    test('a second call for the same local_id increments attempts rather than duplicating the row', () async {
      await writer.recordImportFailure('local-x', 'permission denied');
      await writer.recordImportFailure('local-x', 'still denied');

      final rows = await db.select(db.importFailureEntity).get();
      expect(rows, hasLength(1));
      expect(rows.single.attempts, 2);
      expect(rows.single.reason, 'still denied');
    });
  });

  group('dirty flag', () {
    late MockGallerySyncService sync;

    setUp(() {
      sync = MockGallerySyncService();
      when(() => sync.markDirty()).thenAnswer((_) async {});
      GallerySyncService.instance = sync;
    });

    tearDown(() {
      GallerySyncService.instance = null;
    });

    test('an upsert marks the synced database dirty', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-dirty-1', remoteKey: 'remote/d1.jpg'));

      verify(() => sync.markDirty()).called(greaterThanOrEqualTo(1));
    });

    test('a delete marks the synced database dirty', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-dirty-2', remoteKey: 'remote/d2.jpg'));
      clearInteractions(sync);

      await writer.deleteAsset('c-dirty-2');

      verify(() => sync.markDirty()).called(1);
    });

    test('clearing a local_id marks the synced database dirty', () async {
      await writer.upsertLocal('c-dirty-3', '1000000001');
      clearInteractions(sync);

      await writer.upsertLocal('c-dirty-3', '');

      verify(() => sync.markDirty()).called(1);
    });

    // F4e: markDirty() is fire-and-forget (unawaited). A rejected Future
    // nobody catches becomes an unhandled zone error — which flutter_test's
    // zone turns into a failure for whatever test happens to be running when
    // it surfaces, not necessarily this one. _notifyChanged must swallow it.
    test('a failed markDirty does not surface as an unhandled error', () async {
      when(() => sync.markDirty()).thenAnswer((_) => Future<void>.error(StateError('store write failed')));

      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-dirty-4', remoteKey: 'remote/d4.jpg'));
      // Let the unawaited markDirty()/catchError future actually run.
      await Future<void>.delayed(Duration.zero);
    });
  });
}

class MockGallerySyncService extends Mock implements GallerySyncService {}
