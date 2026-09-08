import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/domain/services/people.service.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';

void main() {
  late Drift db;
  late AssetWriter writer;
  late MockPersonApiRepository personApi;
  late DriftPeopleService service;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
    personApi = MockPersonApiRepository();
    // updateName's tests only exercise the `name:`-only call shape
    // `DriftPeopleService.updateName` actually makes; a stub with a
    // `birthday:` matcher too would not match that narrower invocation.
    when(
      () => personApi.update(any(), name: any(named: 'name')),
    ).thenAnswer((_) async => const PersonDto(id: '', isHidden: false, name: '', thumbnailPath: ''));
    service = DriftPeopleService(db, personApi);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertPerson(String personId, {String name = '', String coverFaceId = '', bool isConfirmed = false}) {
    return db
        .into(db.personEntity)
        .insert(
          PersonEntityCompanion.insert(
            personId: personId,
            name: Value(name),
            coverFaceId: Value(coverFaceId),
            isConfirmed: Value(isConfirmed),
          ),
        );
  }

  Future<void> insertFace(
    String faceId,
    String checksum, {
    String personId = '',
    int x1 = 0,
    int y1 = 0,
    int x2 = 0,
    int y2 = 0,
  }) {
    return db
        .into(db.galleryFaceEntity)
        .insert(
          GalleryFaceEntityCompanion.insert(
            faceId: faceId,
            checksum: checksum,
            personId: Value(personId),
            boundingBoxX1: Value(x1),
            boundingBoxY1: Value(y1),
            boundingBoxX2: Value(x2),
            boundingBoxY2: Value(y2),
          ),
        );
  }

  Future<PersonEntityData> personRow(String personId) =>
      (db.select(db.personEntity)..where((t) => t.personId.equals(personId))).getSingle();

  group('updateName', () {
    test('sets name and marks the person confirmed when the new name is non-empty', () async {
      await insertPerson('p1', name: '', isConfirmed: false);

      final result = await service.updateName('p1', 'Alice');

      expect(result, 1);
      final row = await personRow('p1');
      expect(row.name, 'Alice');
      expect(row.isConfirmed, isTrue);
    });

    test('clearing a name to empty leaves an unconfirmed person unconfirmed', () async {
      await insertPerson('p2', name: 'Bob', isConfirmed: false);

      final result = await service.updateName('p2', '');

      expect(result, 1);
      final row = await personRow('p2');
      expect(row.name, '');
      expect(row.isConfirmed, isFalse);
    });

    test('clearing a name to empty does not un-confirm an already-confirmed person', () async {
      await insertPerson('p3', name: 'Carol', isConfirmed: true);

      final result = await service.updateName('p3', '');

      expect(result, 1);
      final row = await personRow('p3');
      expect(row.name, '');
      expect(row.isConfirmed, isTrue);
    });
  });

  group('getAllPeople', () {
    test('a person with no cover_face_id gets faceAssetId derived from their own person_id', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1'));
      await insertFace('face-1', 'c1', personId: 'p1', x1: 10, y1: 20, x2: 30, y2: 40);
      await insertPerson('p1', name: 'Alice', coverFaceId: '', isConfirmed: true);

      final people = await service.getAllPeople();

      expect(people, hasLength(1));
      final person = people.single;
      expect(person.id, 'p1');
      expect(person.name, 'Alice');
      expect(person.faceAssetId, 'faces/p1.jpg');
    });

    test(
      'a person migrated with a legacy cover_face_id keeps pointing at the object that was actually uploaded',
      () async {
        // Task 13 migration carried the old face_asset_id verbatim into
        // cover_face_id — for this person it names a different uuid than
        // their own person_id, mirroring real migrated data. Recomputing
        // faceAssetId from person_id instead would 404 against S3 and show
        // a blank avatar even though a crop genuinely exists.
        await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1'));
        await insertFace('face-1', 'c1', personId: 'p1');
        await insertPerson('p1', name: 'Bob', coverFaceId: 'faces/legacy-uuid.jpg');

        final people = await service.getAllPeople();

        expect(people.single.faceAssetId, 'faces/legacy-uuid.jpg');
      },
    );

    test('the cover face\'s bounding box still joins off cover_face_id when it names a real face_id', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1'));
      await insertFace('face-1', 'c1', personId: 'p1', x1: 10, y1: 20, x2: 30, y2: 40);
      await insertPerson('p1', name: 'Alice', coverFaceId: 'face-1', isConfirmed: true);

      final people = await service.getAllPeople();

      final person = people.single;
      expect(person.faceBboxX1, 10);
      expect(person.faceBboxY1, 20);
      expect(person.faceBboxX2, 30);
      expect(person.faceBboxY2, 40);
    });

    test('excludes a person whose only asset is not on the timeline (e.g. archived)', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1', visibility: AssetVisibility.archive),
      );
      await insertFace('face-1', 'c1', personId: 'p1');
      await insertPerson('p1', name: 'Archived Only');

      final people = await service.getAllPeople();

      expect(people, isEmpty);
    });

    test('a person with at least one timeline asset still shows even if another face is archived', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1'));
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c2', remoteKey: 'r2', visibility: AssetVisibility.archive),
      );
      await insertFace('face-1', 'c1', personId: 'p1');
      await insertFace('face-2', 'c2', personId: 'p1');
      await insertPerson('p1', name: 'Alice');

      final people = await service.getAllPeople();

      expect(people.map((p) => p.id), ['p1']);
    });
  });

  group('watchAllPeople', () {
    test('emits an initial snapshot matching getAllPeople', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1'));
      await insertFace('face-1', 'c1', personId: 'p1');
      await insertPerson('p1', name: 'Alice');

      final people = await service.watchAllPeople().first;

      expect(people.map((p) => p.id), ['p1']);
    });
  });

  group('getAssetPeople', () {
    test('returns the distinct people appearing in that asset\'s faces', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'asset-1'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c2', remoteKey: 'asset-2'));
      // p1 has two faces on the same asset — proves DISTINCT collapses them.
      await insertFace('face-1', 'c1', personId: 'p1');
      await insertFace('face-2', 'c1', personId: 'p1');
      await insertFace('face-3', 'c1', personId: 'p2');
      await insertFace('face-4', 'c2', personId: 'p3');
      await insertPerson('p1', name: 'Alice');
      await insertPerson('p2', name: 'Bob');
      await insertPerson('p3', name: 'Carol');

      final people = await service.getAssetPeople('asset-1');

      expect(people.map((p) => p.id).toSet(), {'p1', 'p2'});
    });

    test('an asset with no faces returns no people', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'asset-1'));

      final people = await service.getAssetPeople('asset-1');

      expect(people, isEmpty);
    });
  });
}
