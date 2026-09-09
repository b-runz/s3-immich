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

  Future<void> insertAssetWithKey(String checksum, {required String faceSidecarKey, int sortTimeUtcMs = 0}) async {
    await db
        .into(db.galleryAssetEntity)
        .insert(
          GalleryAssetEntityCompanion.insert(
            checksum: Value(checksum),
            faceSidecarKey: Value(faceSidecarKey),
            sortTimeUtcMs: Value(sortTimeUtcMs),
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

  group('assetsMissingVectors', () {
    test('returns one (checksum, face_sidecar_key) pair per asset with an embedded face lacking a vector', () async {
      await insertAssetWithKey('c-missing', faceSidecarKey: '.faces/a.json.gz');
      await insertFace(faceId: 'f1', checksum: 'c-missing', hasEmbedding: true);
      await insertFace(faceId: 'f2', checksum: 'c-missing', hasEmbedding: true);

      await insertAssetWithKey('c-complete', faceSidecarKey: '.faces/b.json.gz');
      await insertFace(faceId: 'f3', checksum: 'c-complete', hasEmbedding: true);
      await store.putFaceEmbedding('f3', Float32List.fromList([1, 2, 3]));

      await insertAssetWithKey('c-unflagged', faceSidecarKey: '.faces/c.json.gz');
      await insertFace(faceId: 'f4', checksum: 'c-unflagged', hasEmbedding: false);

      final rows = await store.assetsMissingVectors(10);

      // Two missing faces on one asset still yield exactly one row for it.
      expect(rows, [('c-missing', '.faces/a.json.gz')]);
      expect(await store.countAssetsMissingVectors(), rows.length);
    });

    test('orders newest sort_time_utc_ms first and honours the limit', () async {
      await insertAssetWithKey('old', faceSidecarKey: '.faces/old.json.gz', sortTimeUtcMs: 1000);
      await insertFace(faceId: 'f-old', checksum: 'old', hasEmbedding: true);
      await insertAssetWithKey('mid', faceSidecarKey: '.faces/mid.json.gz', sortTimeUtcMs: 2000);
      await insertFace(faceId: 'f-mid', checksum: 'mid', hasEmbedding: true);
      await insertAssetWithKey('new', faceSidecarKey: '.faces/new.json.gz', sortTimeUtcMs: 3000);
      await insertFace(faceId: 'f-new', checksum: 'new', hasEmbedding: true);

      final rows = await store.assetsMissingVectors(2);

      expect(rows.map((r) => r.$1).toList(), ['new', 'mid']);
    });

    test('an asset with an empty face_sidecar_key is excluded and counted separately', () async {
      await insertAssetWithKey('no-key', faceSidecarKey: '');
      await insertFace(faceId: 'f-nokey', checksum: 'no-key', hasEmbedding: true);

      final rows = await store.assetsMissingVectors(10);

      // Nothing to fetch for it, so it must not crowd out real work; the
      // drain reports the count once instead of walking these rows.
      expect(rows, isEmpty);
      expect(await store.countAssetsMissingVectors(), 0);
      expect(await store.countAssetsWithoutSidecarKey(), 1);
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
