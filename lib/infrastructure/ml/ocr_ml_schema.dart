import 'package:drift/drift.dart';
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

    // Guarantees asset_scan_entity exists even when this is the first (or
    // only) schema-ensure method a call site invokes — see
    // FaceMlSchema.ensureScanEntity's doc comment. Must run before the
    // migration below, which copies into asset_scan_entity.
    await FaceMlSchema.ensureScanEntity(db);

    // One-time migration, not dual-format support: preserves this device's
    // scan history before the legacy per-kind table is dropped — see
    // FaceMlSchema.migrateLegacyScanTable's doc comment for why. Superseded
    // by the shared asset_scan_entity table (kind = 'ocr').
    await FaceMlSchema.migrateLegacyScanTable(db, 'asset_ocr_scan_entity', 'ocr');
    await db.customStatement('DROP TABLE IF EXISTS asset_ocr_scan_entity');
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
    // Update in place if a row already exists — preserving whatever the
    // `labels` column already holds (PC-merged label text, or a prior
    // on-device label pass) — and only INSERT a fresh row (labels='') when
    // none exists yet. Mirrors LabelMlSchema.writeLabels' update-or-insert
    // shape for the same reason: a DELETE+INSERT here would wipe the other
    // column every time this one runs.
    await db.customStatement('UPDATE asset_fts SET ocr_text = ? WHERE asset_id = ?', [text, remoteAssetId]);
    final existing = await db.customSelect(
      'SELECT rowid FROM asset_fts WHERE asset_id = ?',
      variables: [Variable.withString(remoteAssetId)],
    ).get();
    if (existing.isEmpty) {
      await db.customStatement(
        'INSERT INTO asset_fts(asset_id, ocr_text, labels) VALUES (?, ?, ?)',
        [remoteAssetId, text, ''],
      );
    }
    await FaceMlSchema.markScanned(db, remoteAssetId, 'ocr');
  }
}
