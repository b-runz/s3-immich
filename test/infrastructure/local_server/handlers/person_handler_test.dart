import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/person_handler.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;
  late AssetWriter writer;
  late PersonHandler handler;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
    handler = PersonHandler(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertPerson(String personId, {String name = '', String coverFaceId = ''}) {
    return db
        .into(db.personEntity)
        .insert(
          PersonEntityCompanion.insert(personId: personId, name: Value(name), coverFaceId: Value(coverFaceId)),
        );
  }

  Future<void> insertFace(String faceId, String checksum, {required String personId}) {
    return db
        .into(db.galleryFaceEntity)
        .insert(
          GalleryFaceEntityCompanion.insert(faceId: faceId, checksum: checksum, personId: Value(personId)),
        );
  }

  Map<String, dynamic> decode(dynamic response) => jsonDecode(response.body) as Map<String, dynamic>;

  group('GET /people', () {
    test('a person with no cover_face_id gets a thumbnail keyed by their own person_id', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1'));
      await insertFace('face-1', 'c1', personId: 'p1');
      await insertPerson('p1', name: 'Alice', coverFaceId: '');

      final response = await handler.handle('/people', 'GET', null);

      final list = decode(response)['people'] as List<dynamic>;
      expect(list.single['thumbnailPath'], '.thumbs/faces/p1.jpg');
    });

    test(
      'a person migrated with a legacy cover_face_id keeps pointing at the object that was actually uploaded',
      () async {
        // Task 13 migration carried the old face_asset_id verbatim into
        // cover_face_id — for this person it names a different uuid than
        // their own person_id, mirroring real migrated data.
        await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1'));
        await insertFace('face-1', 'c1', personId: 'p1');
        await insertPerson('p1', name: 'Bob', coverFaceId: 'faces/legacy-uuid.jpg');

        final response = await handler.handle('/people', 'GET', null);

        final list = decode(response)['people'] as List<dynamic>;
        expect(list.single['thumbnailPath'], '.thumbs/faces/legacy-uuid.jpg');
      },
    );
  });

  group('PUT /people/:id', () {
    test('the response thumbnailPath honours a migrated cover_face_id', () async {
      await insertPerson('p1', name: '', coverFaceId: 'faces/legacy-uuid.jpg');

      final response = await handler.handle('/people/p1', 'PUT', {'name': 'Alice'});

      expect(decode(response)['thumbnailPath'], '.thumbs/faces/legacy-uuid.jpg');
    });
  });
}
