import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

class OcrMlSchema {
  OcrMlSchema._();

  static Future<void> ensureSchema(Drift db) async {
    final cols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
    final colNames = cols.map((r) => r.data['name'] as String).toSet();

    if (!colNames.contains('ocr_text')) {
      await db.customStatement(
        'ALTER TABLE local_asset_entity ADD COLUMN ocr_text TEXT',
      );
    }
    if (!colNames.contains('ocr_processed')) {
      await db.customStatement(
        'ALTER TABLE local_asset_entity ADD COLUMN ocr_processed INTEGER NOT NULL DEFAULT 0',
      );
    }

    await db.customStatement('''
      CREATE VIRTUAL TABLE IF NOT EXISTS asset_fts USING fts5(
        asset_id UNINDEXED,
        ocr_text,
        labels,
        tokenize = 'unicode61'
      )
    ''');

    // Presence table: one row per remote asset_id means "an OCR scan was
    // attempted for this image", regardless of outcome — same convention as
    // asset_face_scan_entity (see face_ml_schema.dart). Distinguishes
    // "never scanned" (ocr_processed = 0) from "scanned, no text found" (1)
    // from "scanned, text found" (2).
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS asset_ocr_scan_entity (
        asset_id TEXT PRIMARY KEY
      )
    ''');
  }

  /// Writes the OCR result for [assetId] (a *local* asset id). Sets
  /// `ocr_processed` to 2 if [text] is non-empty (something was found) or 1
  /// if the scan ran but found nothing — both count as "processed", only 0
  /// means "never scanned". If [remoteAssetId] is known (the photo has been
  /// uploaded), also records a presence row keyed by the *remote* id so this
  /// scan result propagates to other devices on next sync.
  static Future<void> writeOcrText(
    Drift db,
    String assetId,
    String text, {
    String? remoteAssetId,
  }) async {
    final found = text.trim().isNotEmpty;
    await db.customStatement(
      'UPDATE local_asset_entity SET ocr_text = ?, ocr_processed = ? WHERE id = ?',
      [text, found ? 2 : 1, assetId],
    );
    await db.customStatement('DELETE FROM asset_fts WHERE asset_id = ?', [assetId]);
    await db.customStatement(
      'INSERT INTO asset_fts(asset_id, ocr_text, labels) VALUES (?, ?, ?)',
      [assetId, text, ''],
    );
    if (remoteAssetId != null) {
      await db.customStatement(
        'INSERT OR IGNORE INTO asset_ocr_scan_entity (asset_id) VALUES (?)',
        [remoteAssetId],
      );
    }
  }
}
