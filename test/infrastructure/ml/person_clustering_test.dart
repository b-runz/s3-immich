import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:immich_mobile/infrastructure/ml/person_clustering.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

/// L2-normalizes a list of floats into a unit-length [Float32List].
Float32List _unit(List<double> values) {
  final norm = sqrt(values.fold<double>(0, (sum, v) => sum + v * v));
  return Float32List.fromList(values.map((v) => v / norm).toList());
}

void main() {
  late Drift db;
  late VectorStore vectors;
  late PersonClustering clustering;

  // Two clearly-distinguishable synthetic unit vectors: `vecA`/`vecASimilar`
  // are nearly identical (high dot product, above any reasonable cohesion
  // threshold); `vecOrthogonal` is orthogonal to `vecA` (dot product 0, well
  // below threshold).
  final vecA = _unit([1, 0, 0, 0]);
  final vecASimilar = _unit([0.97, 0.05, 0, 0]);
  final vecOrthogonal = _unit([0, 1, 0, 0]);

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await db.customStatement('PRAGMA foreign_keys = ON');
    vectors = VectorStore(db);
    await vectors.attachVectors();
    clustering = PersonClustering(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertAsset(String checksum) async {
    await db.into(db.galleryAssetEntity).insert(GalleryAssetEntityCompanion.insert(checksum: Value(checksum)));
  }

  /// A face-detection step is assumed to have already created the
  /// `gallery_face` row before clustering runs against it — `assignFace`
  /// only ever UPDATEs this row, never inserts it.
  Future<void> insertFaceRow(String faceId, String checksum, {String personId = ''}) async {
    await db
        .into(db.galleryFaceEntity)
        .insert(
          GalleryFaceEntityCompanion.insert(faceId: faceId, checksum: checksum, personId: Value(personId)),
        );
  }

  test('a face similar to an existing person centroid is assigned that person\'s existing id', () async {
    await insertAsset('c1');
    await insertAsset('c2');
    await insertFaceRow('face-1', 'c1');
    await insertFaceRow('face-2', 'c2');

    final firstId = await clustering.assignFace('face-1', vecA);
    final secondId = await clustering.assignFace('face-2', vecASimilar);

    expect(secondId, equals(firstId));
  });

  test('a dissimilar face mints a genuinely new id', () async {
    await insertAsset('c1');
    await insertAsset('c2');
    await insertFaceRow('face-1', 'c1');
    await insertFaceRow('face-2', 'c2');

    final firstId = await clustering.assignFace('face-1', vecA);
    final secondId = await clustering.assignFace('face-2', vecOrthogonal);

    expect(secondId, isNot(equals(firstId)));
  });

  test('assigning the same faceId and embedding twice is idempotent', () async {
    await insertAsset('c1');
    await insertFaceRow('face-1', 'c1');

    final firstId = await clustering.assignFace('face-1', vecA);
    final secondId = await clustering.assignFace('face-1', vecA);

    expect(secondId, equals(firstId));

    final personRows = await db.select(db.personEntity).get();
    expect(personRows.length, 1, reason: 'no duplicate person should have been minted');

    final faceRows = await (db.select(
      db.galleryFaceEntity,
    )..where((t) => t.faceId.equals('face-1'))).get();
    expect(faceRows.length, 1, reason: 'no duplicate gallery_face row should have been created');
    expect(faceRows.single.personId, firstId);
  });

  test('a full second pass over the same faces produces the same ids as the first', () async {
    // Framing note: a fresh-DB-reset-and-rerun framing is not a meaningful
    // test here, because minting a brand-new person goes through
    // `Uuid().v4()` — a truly random id generator. Resetting every table
    // and rerunning from scratch would (correctly) mint different random
    // strings for "new person" each time, which would make the assertion
    // "same ids" fail for a reason that has nothing to do with clustering
    // correctness.
    //
    // The property the plan actually cares about — "person ids are stable,
    // a scan never rewrites them" — is instead proven by NOT resetting:
    // simulate a scan running twice over an unchanged library by calling
    // `assignFace` for the same faces, in the same order, a second time
    // against the state the first pass left behind. Every face is already
    // assigned after pass one, so pass two never mints a new id — it only
    // exercises the best-match/recompute path — and the ids it returns must
    // be byte-for-byte identical to pass one's, per face.
    await insertAsset('c1');
    await insertAsset('c2');
    await insertAsset('c3');
    await insertFaceRow('face-1', 'c1');
    await insertFaceRow('face-2', 'c2');
    await insertFaceRow('face-3', 'c3');

    final firstPassIds = [
      await clustering.assignFace('face-1', vecA),
      await clustering.assignFace('face-2', vecOrthogonal),
      await clustering.assignFace('face-3', vecASimilar),
    ];

    final secondPassIds = [
      await clustering.assignFace('face-1', vecA),
      await clustering.assignFace('face-2', vecOrthogonal),
      await clustering.assignFace('face-3', vecASimilar),
    ];

    expect(secondPassIds, equals(firstPassIds));
    // And the clustering decision itself is stable across both passes:
    // face-3 (similar to vecA) lands on the same person as face-1 in both.
    expect(firstPassIds[2], equals(firstPassIds[0]));
    expect(secondPassIds[2], equals(secondPassIds[0]));
  });

  test('a confirmed person\'s existing face is never reassigned, even to a wildly dissimilar embedding', () async {
    await insertAsset('c1');
    const confirmedPersonId = 'person-confirmed';
    await db
        .into(db.personEntity)
        .insert(
          PersonEntityCompanion.insert(
            personId: confirmedPersonId,
            name: const Value('Alice'),
            isConfirmed: const Value(true),
          ),
        );
    await vectors.putClusterCentroid(confirmedPersonId, vecA);
    await insertFaceRow('face-1', 'c1', personId: confirmedPersonId);

    final resultId = await clustering.assignFace('face-1', vecOrthogonal);

    expect(resultId, equals(confirmedPersonId));

    final centroidAfter = await vectors.clusterCentroid(confirmedPersonId);
    expect(centroidAfter, equals(vecA), reason: 'no centroid recomputation should have happened for a sticky face');

    final faceRow = await (db.select(
      db.galleryFaceEntity,
    )..where((t) => t.faceId.equals('face-1'))).getSingle();
    expect(faceRow.personId, confirmedPersonId);
  });

  test('assignment updates the centroid to reflect the mean of all members', () async {
    await insertAsset('c1');
    await insertAsset('c2');
    await insertFaceRow('face-1', 'c1');
    await insertFaceRow('face-2', 'c2');

    final personId = await clustering.assignFace('face-1', vecA);
    final centroidAfterFirst = await vectors.clusterCentroid(personId);
    expect(centroidAfterFirst, equals(vecA));

    final secondId = await clustering.assignFace('face-2', vecASimilar);
    expect(secondId, equals(personId));

    final centroidAfterSecond = await vectors.clusterCentroid(personId);
    expect(centroidAfterSecond, isNot(equals(centroidAfterFirst)));

    // The new centroid should be the L2-normalized mean of vecA and
    // vecASimilar.
    final expected = Float32List(vecA.length);
    for (var i = 0; i < vecA.length; i++) {
      expected[i] = (vecA[i] + vecASimilar[i]) / 2;
    }
    final norm = sqrt(expected.fold<double>(0, (sum, v) => sum + v * v));
    for (var i = 0; i < expected.length; i++) {
      expected[i] = expected[i] / norm;
    }

    for (var i = 0; i < expected.length; i++) {
      expect(centroidAfterSecond[i], closeTo(expected[i], 1e-6));
    }
  });

  group('recomputeCentroid', () {
    test('writes the L2-normalised mean of every member vector', () async {
      await insertAsset('c1');
      await insertAsset('c2');
      await db.customStatement("INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES ('p1', '', '', 0)");
      await insertFaceRow('face-1', 'c1', personId: 'p1');
      await insertFaceRow('face-2', 'c2', personId: 'p1');
      await vectors.putFaceEmbedding('face-1', _unit([1, 0, 0, 0]));
      await vectors.putFaceEmbedding('face-2', _unit([0, 1, 0, 0]));

      await clustering.recomputeCentroid('p1');

      final centroid = await vectors.clusterCentroid('p1');
      final expected = _unit([0.5, 0.5, 0, 0]);
      expect(centroid.length, 4);
      for (var i = 0; i < 4; i++) {
        expect(centroid[i], closeTo(expected[i], 1e-6));
      }
    });

    test('skips members with no stored vector yet and averages the rest', () async {
      await insertAsset('c1');
      await insertAsset('c2');
      await db.customStatement("INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES ('p2', '', '', 0)");
      await insertFaceRow('face-has', 'c1', personId: 'p2');
      await insertFaceRow('face-missing', 'c2', personId: 'p2');
      await vectors.putFaceEmbedding('face-has', _unit([0, 0, 1, 0]));

      await clustering.recomputeCentroid('p2');

      final centroid = await vectors.clusterCentroid('p2');
      expect(centroid, equals(_unit([0, 0, 1, 0])));
    });

    test('a person with no member vectors at all leaves no centroid behind', () async {
      await insertAsset('c1');
      await db.customStatement("INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES ('p3', '', '', 0)");
      await insertFaceRow('face-none', 'c1', personId: 'p3');

      await clustering.recomputeCentroid('p3');

      expect(await vectors.clusterCentroid('p3'), isEmpty);
    });
  });
}
