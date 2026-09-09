import 'dart:typed_data';

import 'package:drift/drift.dart';

/// The attached face/person embedding store — `vectors.face_vectors` and
/// `vectors.cluster_centroids`, in a separate ATTACHed database rather than
/// columns on `gallery_face`.
///
/// Why separate: mobilefacenet emits 192 float32 = 768 B/face; a fully
/// scanned ~7k-asset library is roughly 10k faces ≈ 7.7 MB of incompressible
/// data that would otherwise ride in every upload of `gallery_asset`.
/// Keeping it out costs one `ATTACH` and changes no query — cluster search
/// stays a plain cross-database join against `gallery_face`. See
/// `docs/superpowers/specs/2026-09-03-unified-asset-model-design.md`, the
/// "Faces: `.faces/*.json.gz` in the bucket, a queryable table on the phone"
/// section.
///
/// Normalizing embeddings to unit length is NOT this class's job — that
/// happens wherever they are produced. This store keeps and returns exactly
/// what it is given.
class VectorStore {
  final DatabaseConnectionUser _db;

  VectorStore(this._db);

  /// Idempotent: ATTACHes `vectors` (an in-memory database when [path] is
  /// null — what tests use; a real file path is later, production, wiring)
  /// and creates its tables if missing. Safe to call more than once on the
  /// same connection: re-running `ATTACH` on an already-attached schema name
  /// throws, so this checks `PRAGMA database_list` first.
  Future<void> attachVectors({String? path}) async {
    final databases = await _db.customSelect('PRAGMA database_list').get();
    final alreadyAttached = databases.any((row) => row.read<String>('name') == 'vectors');

    if (!alreadyAttached) {
      await _db.customStatement('ATTACH DATABASE ? AS vectors', [path ?? ':memory:']);
    }

    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS vectors.face_vectors (
        face_id TEXT PRIMARY KEY,
        embedding BLOB NOT NULL
      );
    ''');
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS vectors.cluster_centroids (
        person_id TEXT PRIMARY KEY,
        embedding BLOB NOT NULL
      );
    ''');
  }

  Future<Float32List> faceEmbedding(String faceId) => _embedding('vectors.face_vectors', 'face_id', faceId);

  Future<void> putFaceEmbedding(String faceId, Float32List embedding) =>
      _putEmbedding('vectors.face_vectors', 'face_id', faceId, embedding);

  Future<Float32List> clusterCentroid(String personId) =>
      _embedding('vectors.cluster_centroids', 'person_id', personId);

  Future<void> putClusterCentroid(String personId, Float32List embedding) =>
      _putEmbedding('vectors.cluster_centroids', 'person_id', personId, embedding);

  /// Faces flagged `has_embedding = 1` in `gallery_face` with no matching row
  /// in `vectors.face_vectors` — a genuine cross-database query, which is
  /// exactly what `ATTACH` is for.
  Future<List<String>> missingFaceIds(int limit) async {
    final rows = await _db.customSelect(
      '''
      SELECT f.face_id AS face_id FROM gallery_face f
       WHERE f.has_embedding = 1
         AND NOT EXISTS (SELECT 1 FROM vectors.face_vectors v WHERE v.face_id = f.face_id)
       LIMIT ?
      ''',
      variables: [Variable.withInt(limit)],
    ).get();
    return rows.map((r) => r.read<String>('face_id')).toList();
  }

  /// The per-asset selection the hydration drain works from: every
  /// `gallery_asset` with at least one `gallery_face` flagged
  /// `has_embedding = 1` that has no row in `vectors.face_vectors`, newest
  /// first, one row per asset regardless of how many faces are missing.
  /// Returns the row's own `face_sidecar_key` rather than deriving it from
  /// `remote_key`: both writers stamp the column only once the object is
  /// actually in the bucket, so the column is the truth about what exists.
  /// Rows with no key at all are excluded here — there is nothing to fetch
  /// for them — and counted by [countAssetsWithoutSidecarKey] instead. See
  /// `docs/superpowers/specs/2026-09-09-face-vector-hydration-design.md`,
  /// section 2.
  Future<List<(String checksum, String faceSidecarKey)>> assetsMissingVectors(int limit) async {
    final rows = await _db.customSelect(
      '''
      SELECT a.checksum AS checksum, a.face_sidecar_key AS face_sidecar_key
        FROM gallery_asset a
       WHERE a.face_sidecar_key != ''
         AND EXISTS (
               SELECT 1 FROM gallery_face f
                WHERE f.checksum = a.checksum
                  AND f.has_embedding = 1
                  AND NOT EXISTS (SELECT 1 FROM vectors.face_vectors v WHERE v.face_id = f.face_id))
       ORDER BY a.sort_time_utc_ms DESC
       LIMIT ?
      ''',
      variables: [Variable.withInt(limit)],
    ).get();
    return rows.map((r) => (r.read<String>('checksum'), r.read<String>('face_sidecar_key'))).toList();
  }

  /// How many assets [assetsMissingVectors] would still hand out, unlimited —
  /// so the hydration drain can log the remaining total once per drain.
  Future<int> countAssetsMissingVectors() async {
    final rows = await _db.customSelect('''
      SELECT COUNT(*) AS n FROM gallery_asset a
       WHERE a.face_sidecar_key != ''
         AND EXISTS (
               SELECT 1 FROM gallery_face f
                WHERE f.checksum = a.checksum
                  AND f.has_embedding = 1
                  AND NOT EXISTS (SELECT 1 FROM vectors.face_vectors v WHERE v.face_id = f.face_id))
      ''').get();
    return rows.single.read<int>('n');
  }

  /// How many assets have a face flagged embedded but no `face_sidecar_key` —
  /// a sidecar upload that failed after `assignFace` set the flag. Hydration
  /// cannot fetch these; it logs the count once per drain instead of walking them.
  Future<int> countAssetsWithoutSidecarKey() async {
    final rows = await _db.customSelect('''
      SELECT COUNT(*) AS n FROM gallery_asset a
       WHERE a.face_sidecar_key = ''
         AND EXISTS (SELECT 1 FROM gallery_face f WHERE f.checksum = a.checksum AND f.has_embedding = 1)
      ''').get();
    return rows.single.read<int>('n');
  }

  Future<Float32List> _embedding(String table, String idColumn, String id) async {
    final rows = await _db.customSelect(
      'SELECT embedding FROM $table WHERE $idColumn = ?',
      variables: [Variable.withString(id)],
    ).get();
    if (rows.isEmpty) {
      return Float32List(0);
    }

    // A BLOB column's bytes are not guaranteed to be word-aligned, so a
    // zero-copy Float32List.view over them can throw. Copy into a fresh,
    // aligned buffer first.
    final bytes = rows.first.read<Uint8List>('embedding');
    final aligned = Uint8List.fromList(bytes);
    return aligned.buffer.asFloat32List();
  }

  Future<void> _putEmbedding(String table, String idColumn, String id, Float32List embedding) async {
    final bytes = Uint8List.view(embedding.buffer, embedding.offsetInBytes, embedding.lengthInBytes);
    await _db.customStatement(
      'INSERT INTO $table ($idColumn, embedding) VALUES (?, ?) '
      'ON CONFLICT($idColumn) DO UPDATE SET embedding = excluded.embedding',
      [id, bytes],
    );
  }
}
