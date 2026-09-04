import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:uuid/uuid.dart';

// Top-level so compute() can send it to a background isolate.
// args = [List<String> personIds, List<Uint8List> blobs, Float32List query]
// returns [String? matchedPersonId, double minDistance]
List<Object?> _nearestNeighbourCompute(List<Object?> args) {
  final personIds = args[0] as List<String>;
  final blobs = args[1] as List<Uint8List>;
  final query = args[2] as Float32List;

  String? matchedPersonId;
  double minDistance = double.infinity;

  for (int i = 0; i < personIds.length; i++) {
    final blob = blobs[i];
    final candidate = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
    double dot = 0.0;
    for (int j = 0; j < query.length; j++) {
      dot += query[j] * candidate[j];
    }
    final distance = (1.0 - dot).clamp(0.0, 2.0);
    if (distance < minDistance) {
      minDistance = distance;
      matchedPersonId = personIds[i];
    }
  }
  return [matchedPersonId, minDistance];
}

class AssetFaceMlRepository {
  static const int _coordScale = 10000;
  final Drift _db;

  AssetFaceMlRepository(this._db, {String? vectorsDbPath}) {
    // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4) - FaceMlSchema was deleted with the old schema; the face columns and the attached
    // vector store are created by ensureFts/attachVectors in the new model.
    // // ignore: discarded_futures
    // FaceMlSchema.ensureColumns(_db, vectorsDbPath: vectorsDbPath);
  }

  /// Resolves a local photo_manager ID to the S3 key in remote_asset_entity.
  /// Returns null if the photo hasn't been uploaded yet.
  Future<String?> getRemoteIdForLocal(String localId) async {
    final rows = await _db.customSelect(
      '''SELECT r.id FROM remote_asset_entity r
         JOIN local_asset_entity l ON l.checksum = r.checksum
         WHERE l.id = ?''',
      variables: [Variable.withString(localId)],
    ).get();
    return rows.isEmpty ? null : rows.first.data['id'] as String;
  }

  Future<String> insertFace({
    required String assetId,
    required Rect normBoundingBox,
  }) async {
    final id = const Uuid().v4();
    await _db.customStatement(
      '''INSERT OR IGNORE INTO asset_face_entity
         (id, asset_id, person_id, image_width, image_height,
          bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
          source_type, is_visible)
         VALUES (?, ?, NULL, ?, ?, ?, ?, ?, ?, 'ml_kit', 1)''',
      [
        id, assetId, _coordScale, _coordScale,
        (normBoundingBox.left * _coordScale).round(),
        (normBoundingBox.top * _coordScale).round(),
        (normBoundingBox.right * _coordScale).round(),
        (normBoundingBox.bottom * _coordScale).round(),
      ],
    );
    return id;
  }

  /// Creates a person linked to the given face and returns the new person ID.
  /// [faceThumbnailKey] is the S3 sub-key for the pre-cropped face image
  /// (e.g. 'faces/{personId}.jpg'). Falls back to [remoteAssetId] if null,
  /// which causes the full photo thumbnail to be used as the person thumbnail.
  Future<String> createPersonForFace({
    required String faceId,
    required String remoteAssetId,
    String? faceThumbnailKey,
    String? personId,
  }) async {
    final id = personId ?? const Uuid().v4();
    final thumbKey = faceThumbnailKey ?? remoteAssetId;
    await _db.customStatement(
      '''INSERT INTO person_entity
         (id, owner_id, name, face_asset_id, is_favorite, is_hidden)
         VALUES (?, 'local-user', '', ?, 0, 0)''',
      [id, thumbKey],
    );
    await _db.customStatement(
      'UPDATE asset_face_entity SET person_id = ? WHERE id = ?',
      [id, faceId],
    );
    return id;
  }

  /// Records that a face-detection scan was attempted for [remoteAssetId] —
  /// found or not, both count as "processed" via the shared asset_scan_entity
  /// presence row (kind='face'). No-op if [remoteAssetId] is null: an asset
  /// not yet uploaded has no remote id to key a presence row on, so there is
  /// nothing to record yet (matches OCR/label's identical wait-for-remote-id
  /// behavior — see the scan-tracking-simplification design doc).
  Future<void> markFaceProcessed(String? remoteAssetId) async {
    if (remoteAssetId == null) {
      return;
    }
    // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4)
    // await FaceMlSchema.markScanned(_db, remoteAssetId, 'face');
  }

  /// Whether a face-detection scan has already been attempted for
  /// [remoteAssetId] (found or not). Always false if [remoteAssetId] is
  /// null — nothing to look up yet.
  Future<bool> isFaceProcessed(String? remoteAssetId) async {
    if (remoteAssetId == null) {
      return false;
    }
    // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4)
    // return FaceMlSchema.isScanned(_db, remoteAssetId, 'face');
    throw UnimplementedError('TODO(unified-model): restored in Task 12');
  }

  /// Returns `(personId, created)` where `created` is false if merged into an
  /// existing person.
  Future<(String, bool)> assignOrCreatePerson({
    required String faceId,
    required Float32List embedding,
    required String remoteAssetId,
    required String personId,
    double threshold = 0.40,
  }) async {
    final rows = await _db.customSelect('''
      SELECT f.person_id, v.embedding
      FROM asset_face_entity f
      JOIN vectors.face_vectors v ON v.face_id = f.id
      WHERE f.person_id IS NOT NULL
    ''').get();

    final personIds = rows.map((r) => r.data['person_id'] as String).toList();
    final blobs = rows.map((r) => r.data['embedding'] as Uint8List).toList();
    final result = await compute(_nearestNeighbourCompute, [personIds, blobs, embedding]);
    final matchedPersonId = result[0] as String?;
    final minDistance = result[1] as double;

    await _db.customStatement(
      'INSERT OR REPLACE INTO vectors.face_vectors (face_id, embedding) VALUES (?, ?)',
      [faceId, embedding.buffer.asUint8List()],
    );
    await _db.customStatement(
      'UPDATE asset_face_entity SET has_embedding = 1 WHERE id = ?',
      [faceId],
    );

    if (minDistance < threshold && matchedPersonId != null) {
      await _db.customStatement(
        'UPDATE asset_face_entity SET person_id = ? WHERE id = ?',
        [matchedPersonId, faceId],
      );
      return (matchedPersonId, false);
    }

    await createPersonForFace(
      faceId: faceId,
      remoteAssetId: remoteAssetId,
      personId: personId,
    );
    return (personId, true);
  }

  Future<void> setPersonThumbnail(String personId, String cropKey) async {
    await _db.customStatement(
      'UPDATE person_entity SET face_asset_id = ? WHERE id = ?',
      [cropKey, personId],
    );
  }

  Future<List<Map<String, dynamic>>> getFacesForAsset(String assetId) async {
    final rows = await _db.customSelect(
      '''SELECT f.id, f.bounding_box_x1, f.bounding_box_y1,
                f.bounding_box_x2, f.bounding_box_y2,
                f.image_width, f.image_height,
                p.id as person_id, p.name as person_name
         FROM asset_face_entity f
         LEFT JOIN person_entity p ON f.person_id = p.id
         WHERE f.asset_id = ? AND f.is_visible = 1 AND f.deleted_at IS NULL''',
      variables: [Variable.withString(assetId)],
    ).get();
    return rows.map((r) => r.data).toList();
  }

  /// Every embedded face detected in [assetId], for building that image's
  /// `.faces/{assetId}.json.gz` sidecar.
  Future<List<Map<String, dynamic>>> getEmbeddingsForSidecar(String assetId) async {
    final rows = await _db.customSelect(
      '''SELECT f.id AS face_id, v.embedding AS embedding
         FROM asset_face_entity f
         JOIN vectors.face_vectors v ON v.face_id = f.id
         WHERE f.asset_id = ?''',
      variables: [Variable.withString(assetId)],
    ).get();
    return rows.map((r) {
      final blob = r.data['embedding'] as Uint8List;
      final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
      return {'faceId': r.data['face_id'] as String, 'embedding': floats.toList()};
    }).toList();
  }
}
