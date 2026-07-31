import 'dart:typed_data';
import 'dart:ui';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_face_ml.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;
  late AssetFaceMlRepository repo;

  setUp(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
    await db.customStatement('PRAGMA foreign_keys = OFF');
    repo = AssetFaceMlRepository(db, vectorsDbPath: ':memory:');
    // The constructor fires FaceMlSchema.ensureColumns as a discarded
    // future (matches existing behaviour); give it a tick to finish.
    await Future.delayed(Duration.zero);
  });

  tearDown(() async {
    await db.close();
  });

  test('assignOrCreatePerson stores the vector in the local store and flags has_embedding', () async {
    final faceId = await repo.insertFace(
      assetId: 'asset-1',
      normBoundingBox: const Rect.fromLTRB(0.1, 0.1, 0.5, 0.5),
    );

    final (personId, created) = await repo.assignOrCreatePerson(
      faceId: faceId,
      embedding: Float32List.fromList([1.0, 0.0]),
      remoteAssetId: 'asset-1',
      personId: 'person-1',
    );

    expect(created, isTrue);
    expect(personId, 'person-1');

    final flag = await db.customSelect(
      'SELECT has_embedding FROM asset_face_entity WHERE id = ?',
      variables: [drift.Variable.withString(faceId)],
    ).getSingle();
    expect(flag.data['has_embedding'], 1);

    final stored = await db.customSelect(
      'SELECT embedding FROM vectors.face_vectors WHERE face_id = ?',
      variables: [drift.Variable.withString(faceId)],
    ).getSingle();
    final blob = stored.data['embedding'] as Uint8List;
    final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
    expect(floats, equals([1.0, 0.0]));
  });

  test('assignOrCreatePerson matches an existing person within the threshold', () async {
    final firstFace = await repo.insertFace(
      assetId: 'asset-1',
      normBoundingBox: const Rect.fromLTRB(0.1, 0.1, 0.5, 0.5),
    );
    await repo.assignOrCreatePerson(
      faceId: firstFace,
      embedding: Float32List.fromList([1.0, 0.0]),
      remoteAssetId: 'asset-1',
      personId: 'person-1',
    );

    final secondFace = await repo.insertFace(
      assetId: 'asset-2',
      normBoundingBox: const Rect.fromLTRB(0.2, 0.2, 0.6, 0.6),
    );
    final (personId, created) = await repo.assignOrCreatePerson(
      faceId: secondFace,
      embedding: Float32List.fromList([0.99, 0.14]), // dot=0.99 -> distance 0.01 < 0.40
      remoteAssetId: 'asset-2',
      personId: 'person-2',
    );

    expect(created, isFalse);
    expect(personId, 'person-1');
  });

  test('getEmbeddingsForSidecar returns every embedded face for that image only', () async {
    final face1 = await repo.insertFace(
      assetId: 'asset-1',
      normBoundingBox: const Rect.fromLTRB(0.1, 0.1, 0.5, 0.5),
    );
    final face2 = await repo.insertFace(
      assetId: 'asset-1',
      normBoundingBox: const Rect.fromLTRB(0.2, 0.2, 0.6, 0.6),
    );
    final otherAssetFace = await repo.insertFace(
      assetId: 'asset-2',
      normBoundingBox: const Rect.fromLTRB(0.3, 0.3, 0.7, 0.7),
    );
    await repo.assignOrCreatePerson(
      faceId: face1, embedding: Float32List.fromList([1.0, 0.0]),
      remoteAssetId: 'asset-1', personId: 'person-1',
    );
    await repo.assignOrCreatePerson(
      faceId: face2, embedding: Float32List.fromList([0.0, 1.0]),
      remoteAssetId: 'asset-1', personId: 'person-2',
    );
    await repo.assignOrCreatePerson(
      faceId: otherAssetFace, embedding: Float32List.fromList([0.5, 0.5]),
      remoteAssetId: 'asset-2', personId: 'person-3',
    );

    final faces = await repo.getEmbeddingsForSidecar('asset-1');

    expect(faces.map((f) => f['faceId']).toSet(), {face1, face2});
  });
}
