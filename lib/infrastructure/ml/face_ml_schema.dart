import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class FaceMlSchema {
  FaceMlSchema._();

  /// Idempotent: adds has_embedding to asset_face_entity and face_processed
  /// to local_asset_entity if they don't exist yet, attaches the local-only
  /// face-vectors store, and — if this device still has data in the old
  /// face_embedding BLOB column — migrates it into the vector store.
  static Future<void> ensureColumns(DatabaseConnectionUser db, {String? vectorsDbPath}) async {
    final faceCols = await db.customSelect('PRAGMA table_info(asset_face_entity)').get();
    final faceColNames = faceCols.map((r) => r.data['name'] as String).toSet();
    if (!faceColNames.contains('has_embedding')) {
      await db.customStatement(
        'ALTER TABLE asset_face_entity ADD COLUMN has_embedding INTEGER NOT NULL DEFAULT 0 '
        'CHECK (has_embedding IN (0,1))',
      );
    }

    final assetCols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
    final assetColNames = assetCols.map((r) => r.data['name'] as String).toSet();
    if (!assetColNames.contains('face_processed')) {
      await db.customStatement(
        'ALTER TABLE local_asset_entity ADD COLUMN face_processed INTEGER NOT NULL DEFAULT 0',
      );
    }

    // Presence table: one row per remote asset_id means "a face-detection
    // scan was attempted for this image", regardless of outcome. This lets
    // face_processed distinguish "never scanned" (0, no row here) from
    // "scanned, zero faces found" (1) from "scanned, faces found" (2) — a
    // photo a device or the PC importer genuinely found no faces in must not
    // look identical to one that was never scanned at all.
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS asset_face_scan_entity (
        asset_id TEXT PRIMARY KEY
      )
    ''');

    await ensureVectorsAttached(db, vectorsDbPath: vectorsDbPath);

    if (faceColNames.contains('face_embedding')) {
      await _migrateFaceEmbeddingColumn(db);
    }
  }

  /// Idempotent: ATTACHes the local-only face_vectors store (as `vectors`)
  /// on [db] and ensures its table exists. Safe to call multiple times on
  /// the same connection and from multiple call sites (AssetFaceMlRepository,
  /// DbSyncService) — the second call is a no-op.
  static Future<void> ensureVectorsAttached(DatabaseConnectionUser db, {String? vectorsDbPath}) async {
    final attached = await db.customSelect('PRAGMA database_list').get();
    final alreadyAttached = attached.any((r) => r.data['name'] == 'vectors');
    if (!alreadyAttached) {
      final path = vectorsDbPath ?? p.join((await getApplicationDocumentsDirectory()).path, 'face_vectors.sqlite');
      await db.customStatement('ATTACH DATABASE ? AS vectors', [path]);
    }
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS vectors.face_vectors (
        face_id TEXT PRIMARY KEY,
        embedding BLOB NOT NULL
      )
    ''');
  }

  /// One-time migration for devices upgrading from the pre-sidecar schema:
  /// moves face_embedding BLOB data into the vector store, sets the flag,
  /// then nulls (and best-effort drops) the now-unused column.
  static Future<void> _migrateFaceEmbeddingColumn(DatabaseConnectionUser db) async {
    final rows = await db.customSelect(
      'SELECT id, face_embedding FROM asset_face_entity WHERE face_embedding IS NOT NULL',
    ).get();
    for (final row in rows) {
      final id = row.data['id'] as String;
      final blob = row.data['face_embedding'] as Uint8List;
      await db.customStatement(
        'INSERT OR REPLACE INTO vectors.face_vectors (face_id, embedding) VALUES (?, ?)',
        [id, blob],
      );
    }
    await db.customStatement(
      'UPDATE asset_face_entity SET has_embedding = 1 WHERE face_embedding IS NOT NULL',
    );
    await db.customStatement('UPDATE asset_face_entity SET face_embedding = NULL');
    try {
      await db.customStatement('ALTER TABLE asset_face_entity DROP COLUMN face_embedding');
    } catch (_) {
      // Bundled sqlite3 predates DROP COLUMN support — the column stays,
      // permanently NULL, which is still safe: the sync merge and the
      // repository never read or write it again.
    }
    await db.customStatement('VACUUM');
  }
}
