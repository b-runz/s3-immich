import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;
  late VectorStore store;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    store = VectorStore(db);
    await store.attachVectors();
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertAsset(String checksum) async {
    await db.into(db.galleryAssetEntity).insert(GalleryAssetEntityCompanion.insert(checksum: Value(checksum)));
  }

  Future<void> insertFace({
    required String faceId,
    required String checksum,
    String personId = '',
    bool hasEmbedding = false,
  }) async {
    await db
        .into(db.galleryFaceEntity)
        .insert(
          GalleryFaceEntityCompanion.insert(
            faceId: faceId,
            checksum: checksum,
            personId: Value(personId),
            hasEmbedding: Value(hasEmbedding),
          ),
        );
  }

  group('face embeddings', () {
    test('a stored face embedding round-trips', () async {
      final embedding = Float32List.fromList([0.1, 0.2, 0.3, -0.4]);

      await store.putFaceEmbedding('face-1', embedding);
      final result = await store.faceEmbedding('face-1');

      expect(result, equals(embedding));
    });

    test('an absent face embedding returns an empty Float32List, not an error', () async {
      final result = await store.faceEmbedding('does-not-exist');

      expect(result, isA<Float32List>());
      expect(result, isEmpty);
    });
  });

  group('cluster centroids', () {
    test('a stored cluster centroid round-trips', () async {
      final embedding = Float32List.fromList([1.0, -1.0, 0.5]);

      await store.putClusterCentroid('person-1', embedding);
      final result = await store.clusterCentroid('person-1');

      expect(result, equals(embedding));
    });

    test('an absent cluster centroid returns an empty Float32List, not an error', () async {
      final result = await store.clusterCentroid('does-not-exist');

      expect(result, isA<Float32List>());
      expect(result, isEmpty);
    });
  });

  group('missingFaceIds', () {
    test('returns exactly the has_embedding faces with no vector row', () async {
      await insertAsset('c1');

      // has_embedding = 1, no vector row -> missing.
      await insertFace(faceId: 'face-missing', checksum: 'c1', hasEmbedding: true);

      // has_embedding = 0, no vector row -> not missing, even though it also has no vector.
      await insertFace(faceId: 'face-unflagged', checksum: 'c1', hasEmbedding: false);

      // has_embedding = 1, has a vector row -> not missing.
      await insertFace(faceId: 'face-complete', checksum: 'c1', hasEmbedding: true);
      await store.putFaceEmbedding('face-complete', Float32List.fromList([1, 2, 3]));

      final missing = await store.missingFaceIds(10);

      expect(missing, contains('face-missing'));
      expect(missing, isNot(contains('face-unflagged')));
      expect(missing, isNot(contains('face-complete')));
    });
  });

  group('attachVectors', () {
    test('calling it twice does not throw and does not lose data', () async {
      await store.putFaceEmbedding('face-1', Float32List.fromList([9, 9, 9]));

      await store.attachVectors();
      await store.attachVectors();

      final result = await store.faceEmbedding('face-1');
      expect(result, equals(Float32List.fromList([9, 9, 9])));
    });
  });

  group('cross-database join', () {
    test('a raw join from gallery_face to vectors.face_vectors returns rows', () async {
      await insertAsset('c-join');
      await insertFace(faceId: 'face-join', checksum: 'c-join', personId: 'person-join', hasEmbedding: true);
      await store.putFaceEmbedding('face-join', Float32List.fromList([1, 2]));

      final rows = await db
          .customSelect(
            'SELECT f.face_id AS face_id FROM gallery_face f '
            'JOIN vectors.face_vectors v ON v.face_id = f.face_id '
            'WHERE f.person_id = ?',
            variables: [Variable.withString('person-join')],
          )
          .get();

      expect(rows.map((r) => r.read<String>('face_id')), contains('face-join'));
    });
  });
}
