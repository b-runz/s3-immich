import 'package:drift/drift.dart';
import 'package:flutter/painting.dart' show Rect;
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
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
    // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4) - LabelMlSchema was deleted with the old schema.
    // // ignore: discarded_futures
    // LabelMlSchema.ensureSchema(_db);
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

  /// Replaces the labels for [remoteAssetId] and records that a label scan
  /// was attempted (found or not, via the shared asset_scan_entity presence
  /// row, kind='label'). No-op if [remoteAssetId] is null: an asset not yet
  /// uploaded has no remote id to key label data on, so nothing is written
  /// yet — matches face detection's identical wait-for-remote-id behavior
  /// (see the scan-tracking-simplification design doc's "Uniform remote-id
  /// requirement" section). No local-id-keyed partial write to reconcile
  /// later: once the remote id is known, this is called again and writes
  /// everything at once.
  Future<void> replaceLabels(
    List<AssetLabel> labels, {
    String? remoteAssetId,
  }) async {
    if (remoteAssetId == null) {
      return;
    }
    await _db.customStatement('DELETE FROM asset_label_entity WHERE asset_id = ?', [remoteAssetId]);
    for (final l in labels) {
      await _db.customStatement(
        'INSERT INTO asset_label_entity (asset_id, label, source, confidence, bbox_x, bbox_y, bbox_w, bbox_h) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        [remoteAssetId, l.label, l.source.name, l.confidence, l.boundingBox?.left, l.boundingBox?.top, l.boundingBox?.width, l.boundingBox?.height],
      );
    }
    // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4)
    // final labelText = labels.map((l) => l.label).join(' ');
    // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4)
    // await LabelMlSchema.writeLabels(_db, remoteAssetId, labelText);
    // await FaceMlSchema.markScanned(_db, remoteAssetId, 'label');
  }

  /// Local assets that still need a [kind] ('face' | 'ocr' | 'label') scan:
  /// real image files (ML is image-only) whose checksum matches an already
  /// merged `remote_asset_entity` row (i.e. the upload is known to the local
  /// DB) with no `asset_scan_entity` row for [kind] yet, belonging to a
  /// backup-selected album. Because eligibility itself requires a
  /// remote_asset_entity match, this is naturally scoped to backup-selected,
  /// uploaded content — `BackupSelection.none`/`excluded` assets are never
  /// uploaded, so they never gain a matching remote row and are never
  /// eligible; nothing here can go stale, since both tables it reads are
  /// already fully populated as soon as a merge runs. Replaces the old
  /// `getUnlabeledAssetIds()` cached-flag query — see the scan-tracking-
  /// simplification design doc's "'Needs processing' becomes one
  /// parameterized query" section.
  Future<List<String>> getUnscannedAssetIds(String kind) async {
    final rows = await _db.customSelect(
      '''
      SELECT l.id FROM local_asset_entity l
      JOIN remote_asset_entity r ON r.checksum = l.checksum
      WHERE l.type = ?1
        AND NOT EXISTS (
          SELECT 1 FROM asset_scan_entity s WHERE s.asset_id = r.id AND s.kind = ?2
        )
        AND EXISTS (
          SELECT 1 FROM local_album_asset_entity laa
          JOIN local_album_entity la ON la.id = laa.album_id
          WHERE laa.asset_id = l.id AND la.backup_selection = ?3
        )
      ''',
      variables: [
        Variable.withInt(AssetType.image.index),
        Variable.withString(kind),
        Variable.withInt(BackupSelection.selected.index),
      ],
    ).get();
    return rows.map((r) => r.data['id'] as String).toList();
  }

  /// Whether a label scan has already been attempted for [remoteAssetId]
  /// (found or not). Always false if [remoteAssetId] is null — nothing to
  /// look up yet.
  Future<bool> isLabelsProcessed(String? remoteAssetId) async {
    if (remoteAssetId == null) {
      return false;
    }
    // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4)
    // return FaceMlSchema.isScanned(_db, remoteAssetId, 'label');
    throw UnimplementedError('TODO(unified-model): restored in Task 12');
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
