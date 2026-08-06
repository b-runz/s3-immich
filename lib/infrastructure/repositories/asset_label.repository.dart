import 'package:drift/drift.dart';
import 'package:flutter/painting.dart' show Rect;
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

class LabelSummary {
  final String label;
  final int assetCount;
  final String? coverAssetId;
  const LabelSummary({required this.label, required this.assetCount, this.coverAssetId});
}

class AssetLabelRepository {
  final Drift _db;

  AssetLabelRepository(this._db) {
    // ignore: discarded_futures
    LabelMlSchema.ensureSchema(_db);
  }

  Future<List<AssetLabel>> getForAsset(String assetId) async {
    final rows = await _db.customSelect(
      'SELECT label, source, confidence, bbox_x, bbox_y, bbox_w, bbox_h FROM asset_label_entity WHERE asset_id = ? ORDER BY confidence DESC',
      variables: [Variable.withString(assetId)],
    ).get();
    return rows.map(_rowToLabel).toList();
  }

  Future<List<LabelSummary>> getAllLabels({double minConfidence = 0.7}) async {
    final rows = await _db.customSelect(
      '''SELECT label, COUNT(DISTINCT asset_id) AS cnt,
           (SELECT asset_id FROM asset_label_entity l2 WHERE l2.label = l.label ORDER BY rowid DESC LIMIT 1) AS cover_id
         FROM asset_label_entity l WHERE confidence >= ? GROUP BY label ORDER BY cnt DESC''',
      variables: [Variable.withReal(minConfidence)],
    ).get();
    return rows.map((r) => LabelSummary(
      label: r.data['label'] as String,
      assetCount: r.data['cnt'] as int,
      coverAssetId: r.data['cover_id'] as String?,
    )).toList();
  }

  /// Replaces the labels for [assetId] (a *local* asset id). Sets
  /// `labels_processed` to 2 if [labels] is non-empty (something was found)
  /// or 1 if the scan ran but found nothing — both count as "processed",
  /// only 0 means "never scanned". If [remoteAssetId] is known, also records
  /// a presence row keyed by the *remote* id so this scan result propagates
  /// to other devices on next sync.
  Future<void> replaceLabels(
    String assetId,
    List<AssetLabel> labels, {
    String? remoteAssetId,
  }) async {
    await _db.customStatement('DELETE FROM asset_label_entity WHERE asset_id = ?', [assetId]);
    for (final l in labels) {
      await _db.customStatement(
        'INSERT INTO asset_label_entity (asset_id, label, source, confidence, bbox_x, bbox_y, bbox_w, bbox_h) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        [assetId, l.label, l.source.name, l.confidence, l.boundingBox?.left, l.boundingBox?.top, l.boundingBox?.width, l.boundingBox?.height],
      );
    }
    await _db.customStatement(
      'UPDATE local_asset_entity SET labels_processed = ? WHERE id = ?',
      [labels.isNotEmpty ? 2 : 1, assetId],
    );
    final labelText = labels.map((l) => l.label).join(' ');
    await LabelMlSchema.writeLabels(_db, assetId, labelText);
    if (remoteAssetId != null) {
      await _db.customStatement(
        'INSERT OR IGNORE INTO asset_label_scan_entity (asset_id) VALUES (?)',
        [remoteAssetId],
      );
    }
  }

  /// Assets with `labels_processed = 0` that have a checksum. `DbSyncService
  /// ._mergeRemoteDb` already flips `labels_processed` to 1 or 2 on pull for
  /// any local asset an offline bulk-tagging tool has covered (matched by
  /// checksum), so this flag is the single source of truth for "needs
  /// labeling" — same convention as `face_processed`. The checksum
  /// requirement scopes this to backup-selected content: `HashService`
  /// only computes a checksum for assets in backup-selected albums, so an
  /// asset with none was never selected for backup and is out of scope for
  /// labeling (and everything else this app does) entirely.
  /// Only assets that are actual backup candidates: real image files (ML is
  /// image-only), with a computed checksum, belonging to a backup-selected
  /// album. `BackupSelection.none`/`excluded` assets are never uploaded, so
  /// there's nothing for on-device ML to attach results to — re-sweeping them
  /// would just re-open the same never-eligible files on every app start.
  Future<List<String>> getUnlabeledAssetIds() async {
    final rows = await _db.customSelect(
      '''
      SELECT lae.id FROM local_asset_entity lae
      WHERE lae.labels_processed = 0
        AND lae.type = ?1
        AND lae.checksum IS NOT NULL AND lae.checksum != ''
        AND EXISTS (
          SELECT 1 FROM local_album_asset_entity laa
          INNER JOIN local_album_entity la ON la.id = laa.album_id
          WHERE laa.asset_id = lae.id AND la.backup_selection = ?2
        )
      ''',
      variables: [Variable.withInt(AssetType.image.index), Variable.withInt(BackupSelection.selected.index)],
    ).get();
    return rows.map((r) => r.data['id'] as String).toList();
  }

  Future<bool> isLabelsProcessed(String assetId) async {
    final rows = await _db.customSelect(
      'SELECT labels_processed FROM local_asset_entity WHERE id = ?',
      variables: [Variable.withString(assetId)],
    ).get();
    if (rows.isEmpty) {
      return false;
    }
    return (rows.first.data['labels_processed'] as int? ?? 0) != 0;
  }

  AssetLabel _rowToLabel(QueryRow r) {
    final bx = r.data['bbox_x'] as double?;
    final by = r.data['bbox_y'] as double?;
    final bw = r.data['bbox_w'] as double?;
    final bh = r.data['bbox_h'] as double?;
    return AssetLabel(
      label: r.data['label'] as String,
      confidence: r.data['confidence'] as double,
      source: LabelSource.values.firstWhere(
        (s) => s.name == r.data['source'] as String,
        orElse: () => LabelSource.imageLabeler,
      ),
      boundingBox: (bx != null && by != null && bw != null && bh != null)
          ? Rect.fromLTWH(bx, by, bw, bh) : null,
    );
  }
}
