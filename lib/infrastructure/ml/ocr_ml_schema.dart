import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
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
    // Legacy cached flag, replaced by a plain "is there a scan row?" query
    // against asset_scan_entity — see face_ml_schema.dart's ensureColumns
    // doc comment for why the cache was removed.
    if (colNames.contains('ocr_processed')) {
      await db.customStatement('ALTER TABLE local_asset_entity DROP COLUMN ocr_processed');
    }

    await db.customStatement('''
      CREATE VIRTUAL TABLE IF NOT EXISTS asset_fts USING fts5(
        asset_id UNINDEXED,
        ocr_text,
        labels,
        tokenize = 'unicode61'
      )
    ''');

    // Legacy per-kind presence table, superseded by the shared
    // asset_scan_entity table (kind = 'ocr'), owned by FaceMlSchema.
    await db.customStatement('DROP TABLE IF EXISTS asset_ocr_scan_entity');

    // Guarantees asset_scan_entity exists even when this is the first (or
    // only) schema-ensure method a call site invokes — see
    // FaceMlSchema.ensureScanEntity's doc comment.
    await FaceMlSchema.ensureScanEntity(db);
  }

  /// Writes the OCR result for [assetId] (a *local* asset id): [text] always
  /// lands in `local_asset_entity.ocr_text`, a working copy read back
  /// same-pass by the label step's document classifier.
  ///
  /// The searchable/real-data half — indexing into `asset_fts` and recording
  /// the asset_scan_entity presence row (kind='ocr') — only happens once
  /// [remoteAssetId] is known, keyed by that *remote* id, not [assetId].
  /// This matches face detection's existing wait-for-remote-id behavior (see
  /// the scan-tracking-simplification design doc's "Uniform remote-id
  /// requirement" section): if the photo isn't uploaded yet there is no
  /// remote id to key search/presence data on, so nothing is written for
  /// either — no local-id-keyed partial write to reconcile later.
  static Future<void> writeOcrText(
    Drift db,
    String assetId,
    String text, {
    String? remoteAssetId,
  }) async {
    await db.customStatement(
      'UPDATE local_asset_entity SET ocr_text = ? WHERE id = ?',
      [text, assetId],
    );
    if (remoteAssetId == null) {
      return;
    }
    await db.customStatement('DELETE FROM asset_fts WHERE asset_id = ?', [remoteAssetId]);
    await db.customStatement(
      'INSERT INTO asset_fts(asset_id, ocr_text, labels) VALUES (?, ?, ?)',
      [remoteAssetId, text, ''],
    );
    await FaceMlSchema.markScanned(db, remoteAssetId, 'ocr');
  }
}
