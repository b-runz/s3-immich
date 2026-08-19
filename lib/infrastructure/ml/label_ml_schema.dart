import 'package:drift/drift.dart';
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

class LabelMlSchema {
  LabelMlSchema._();

  static Future<void> ensureSchema(Drift db) async {
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS asset_label_entity (
        id         INTEGER PRIMARY KEY AUTOINCREMENT,
        asset_id   TEXT NOT NULL,
        label      TEXT NOT NULL,
        source     TEXT NOT NULL,
        confidence REAL NOT NULL,
        bbox_x     REAL,
        bbox_y     REAL,
        bbox_w     REAL,
        bbox_h     REAL
      )
    ''');
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS idx_asset_label_asset ON asset_label_entity(asset_id)',
    );
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS idx_asset_label_label ON asset_label_entity(label)',
    );

    // One-time cleanup: earlier versions of the remote-DB merge had no
    // uniqueness constraint here, so repeat merges silently duplicated every
    // label row. Dedupe before adding the index — SQLite refuses to create a
    // UNIQUE index over data that already violates it.
    final hasDedupIndex = await db.customSelect(
      "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_asset_label_dedup'",
    ).get();
    if (hasDedupIndex.isEmpty) {
      await db.customStatement('''
        DELETE FROM asset_label_entity
        WHERE id NOT IN (
          SELECT MIN(id) FROM asset_label_entity
          GROUP BY asset_id, label, source, confidence
        )
      ''');
      await db.customStatement(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_asset_label_dedup '
        'ON asset_label_entity(asset_id, label, source, confidence)',
      );
    }

    // Legacy cached flag, replaced by a plain "is there a scan row?" query
    // against asset_scan_entity — see face_ml_schema.dart's ensureColumns
    // doc comment for why the cache was removed.
    final cols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
    final colNames = cols.map((r) => r.data['name'] as String).toSet();
    if (colNames.contains('labels_processed')) {
      await db.customStatement('ALTER TABLE local_asset_entity DROP COLUMN labels_processed');
    }

    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS label_embedding_entity (
        label       TEXT PRIMARY KEY,
        embedding   BLOB NOT NULL,
        model       TEXT NOT NULL,
        resolved_at INTEGER NOT NULL
      )
    ''');
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS idx_asset_label_label_lower ON asset_label_entity(LOWER(label))',
    );

    // Guarantees asset_scan_entity exists even when this is the first (or
    // only) schema-ensure method a call site invokes — see
    // FaceMlSchema.ensureScanEntity's doc comment. Must run before the
    // migration below, which copies into asset_scan_entity.
    await FaceMlSchema.ensureScanEntity(db);

    // One-time migration, not dual-format support: preserves this device's
    // scan history before the legacy per-kind table is dropped — see
    // FaceMlSchema.migrateLegacyScanTable's doc comment for why. Superseded
    // by the shared asset_scan_entity table (kind = 'label').
    await FaceMlSchema.migrateLegacyScanTable(db, 'asset_label_scan_entity', 'label');
    await db.customStatement('DROP TABLE IF EXISTS asset_label_scan_entity');
  }

  static Future<void> writeLabels(Drift db, String assetId, String labelText) async {
    final tables = await db.customSelect(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_fts'",
    ).get();
    if (tables.isEmpty) {
      return;
    }

    await db.customStatement('UPDATE asset_fts SET labels = ? WHERE asset_id = ?', [labelText, assetId]);
    final existing = await db.customSelect(
      'SELECT rowid FROM asset_fts WHERE asset_id = ?',
      variables: [Variable.withString(assetId)],
    ).get();
    if (existing.isEmpty) {
      await db.customStatement(
        'INSERT INTO asset_fts(asset_id, ocr_text, labels) VALUES (?, ?, ?)',
        [assetId, '', labelText],
      );
    }
  }
}
