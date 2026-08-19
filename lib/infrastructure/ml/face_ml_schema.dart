import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class FaceMlSchema {
  FaceMlSchema._();

  /// Idempotent: adds has_embedding to asset_face_entity if it doesn't exist
  /// yet, drops the legacy face_processed column and asset_face_scan_entity
  /// presence table if a pre-upgrade device still has them, ensures the
  /// shared asset_scan_entity presence table exists, attaches the local-only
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

    // Legacy cached flag, replaced by a plain "is there a scan row?" query
    // against asset_scan_entity — "processed" is now a fact computed from
    // data that already exists, not a flag that has to be kept in sync.
    final assetCols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
    final assetColNames = assetCols.map((r) => r.data['name'] as String).toSet();
    if (assetColNames.contains('face_processed')) {
      await db.customStatement('ALTER TABLE local_asset_entity DROP COLUMN face_processed');
    }

    // asset_scan_entity must exist before the migration below can copy into
    // it, and before the legacy table is dropped.
    await ensureScanEntity(db);

    // One-time migration, not dual-format support: every asset this device
    // already scanned (recorded in the legacy per-kind table) must survive
    // the drop below, or the sweep will silently re-run real (paid, for
    // labels) scans for this device's entire previously-scanned library on
    // first upgrade — see the scan-tracking-simplification final-review
    // finding on this. Superseded by the shared asset_scan_entity table
    // (kind = 'face').
    await migrateLegacyScanTable(db, 'asset_face_scan_entity', 'face');
    await db.customStatement('DROP TABLE IF EXISTS asset_face_scan_entity');

    await ensureVectorsAttached(db, vectorsDbPath: vectorsDbPath);

    if (faceColNames.contains('face_embedding')) {
      await _migrateFaceEmbeddingColumn(db);
    }
  }

  /// Idempotent: creates the shared asset_scan_entity presence table — one
  /// row per (asset_id, kind) means "a scan of that kind was attempted for
  /// this remote asset", regardless of outcome. Replaces the old
  /// asset_face_scan_entity/asset_ocr_scan_entity/asset_label_scan_entity
  /// tables (one per kind).
  ///
  /// Owned here rather than duplicated in ocr_ml_schema.dart/
  /// label_ml_schema.dart: this is the one schema-ensure method that already
  /// runs unconditionally on every DbSyncService merge (see
  /// db_sync.service.dart), so it's the most reliable single place for the
  /// CREATE TABLE statement to live. OcrMlSchema.ensureSchema and
  /// LabelMlSchema.ensureSchema both call this too (it's a cheap, fully
  /// idempotent no-op on the second+ call) so the table exists regardless of
  /// which of the three ensureSchema/ensureColumns methods a call site
  /// happens to invoke first.
  static Future<void> ensureScanEntity(DatabaseConnectionUser db) async {
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS asset_scan_entity (
        asset_id TEXT NOT NULL,
        kind     TEXT NOT NULL,
        PRIMARY KEY (asset_id, kind)
      )
    ''');
  }

  /// Shared read half of the asset_scan_entity presence check: has a scan of
  /// [kind] ('face' | 'ocr' | 'label') been attempted for [remoteAssetId],
  /// regardless of outcome? Used identically by AssetFaceMlRepository,
  /// AssetLabelRepository, and OcrMlSchema — see the scan-tracking-
  /// simplification design doc's "One write helper replaces three" section.
  /// Kept here (rather than duplicated three times) because this file is
  /// already the one all three depend on, directly or transitively, for the
  /// table's existence via [ensureScanEntity].
  static Future<bool> isScanned(DatabaseConnectionUser db, String remoteAssetId, String kind) async {
    final rows = await db.customSelect(
      'SELECT 1 FROM asset_scan_entity WHERE asset_id = ? AND kind = ?',
      variables: [Variable.withString(remoteAssetId), Variable.withString(kind)],
    ).get();
    return rows.isNotEmpty;
  }

  /// Shared write half: records that a scan of [kind] was attempted for
  /// [remoteAssetId] — found or not, both count as "processed". Idempotent.
  static Future<void> markScanned(DatabaseConnectionUser db, String remoteAssetId, String kind) async {
    await db.customStatement(
      'INSERT OR IGNORE INTO asset_scan_entity (asset_id, kind) VALUES (?, ?)',
      [remoteAssetId, kind],
    );
  }

  /// One-time migration for devices upgrading from the old per-kind presence
  /// tables (asset_face_scan_entity / asset_ocr_scan_entity /
  /// asset_label_scan_entity — one row per asset_id, no kind column): copies
  /// their rows into the shared asset_scan_entity table (asset_id, [kind])
  /// before [legacyTable] is dropped, so a device's own scan history for
  /// that kind survives the upgrade instead of silently disappearing. A
  /// dropped, never-migrated table would mean the sweep re-enqueues and
  /// re-runs every real (paid, for GCV labels) scan this device already did
  /// — exactly the redundant work this whole redesign was built to avoid.
  ///
  /// This is preserving data through a one-time schema change, not
  /// bridging two ongoing formats: nothing here changes normal read/write
  /// behavior, and it's a no-op (via `INSERT OR IGNORE`) on every call after
  /// the first, including on databases that never had [legacyTable] at all.
  ///
  /// Requires asset_scan_entity to already exist — callers must call
  /// [ensureScanEntity] first.
  static Future<void> migrateLegacyScanTable(
    DatabaseConnectionUser db,
    String legacyTable,
    String kind,
  ) async {
    final tables = await db.customSelect(
      "SELECT 1 FROM sqlite_master WHERE type='table' AND name = ?",
      variables: [Variable.withString(legacyTable)],
    ).get();
    if (tables.isEmpty) {
      return;
    }
    await db.customStatement(
      'INSERT OR IGNORE INTO asset_scan_entity (asset_id, kind) '
      'SELECT asset_id, ? FROM $legacyTable',
      [kind],
    );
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
