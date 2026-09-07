import 'package:drift/drift.dart';
import 'package:flutter/painting.dart' show Rect;
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

class LabelSummary {
  final String label;
  final int assetCount;
  final String? coverAssetId;
  const LabelSummary({required this.label, required this.assetCount, this.coverAssetId});
}

/// The pre-rewrite version of this class read/wrote `asset_label_entity`
/// (an `asset_id`-keyed table, deleted with the old schema — see
/// `docs/superpowers/specs/2026-09-04-repository-api-surface.md`, which
/// requires this class name/public surface to survive unchanged so
/// `lib/providers/**` — `providers/infrastructure/asset_label.provider.dart`,
/// `providers/infrastructure/local_photo_watcher.provider.dart` — and
/// `lib/domain/services/background_worker.service.dart` compile unchanged).
/// Every method below is rewritten against `gallery_label`/`gallery_asset`,
/// keyed by `checksum` rather than `asset_id`. Unlike
/// `AssetFaceMlRepository`/`LocalSearchRepository` (deleted outright this
/// task — see `ml_worker.service.dart`'s and `ml_worker.provider.dart`'s
/// class doc comments), this one is kept: `getUnscannedAssetIds` backs the
/// real production ML-backlog sweep
/// (`docs/superpowers/specs/2026-08-22-ml-background-sweep-design.md`,
/// `LocalPhotoWatcherService.sweepUnscannedAssets`/
/// `background_worker.service.dart`'s `sweepUnscannedMlAssets`), and
/// `getForAsset` backs the asset-detail labels widget
/// (`presentation/widgets/asset_viewer/asset_details/labels_details.widget.dart`)
/// — neither caller can be pointed at `AssetQueries`/`AssetWriter` "just as
/// easily" without duplicating this file's checksum-resolution logic at
/// every call site.
class AssetLabelRepository {
  final Drift _db;
  late final AssetWriter _writer = AssetWriter(_db);

  AssetLabelRepository(this._db);

  /// [assetId] may be a `local_id` or a `remote_key` — callers
  /// (`driftAssetLabelsProvider`) query both candidate ids for an asset that
  /// might only be known by one of them, same as the pre-rewrite version's
  /// "keyed by local or remote id" contract, just resolved to the row's
  /// `checksum` first now that labels live on `gallery_label`, not a
  /// separate `asset_id`-keyed table.
  Future<List<AssetLabel>> getForAsset(String assetId) async {
    final checksum = await _resolveChecksum(assetId);
    if (checksum == null) {
      return [];
    }
    final rows = await _db
        .customSelect(
          'SELECT label, confidence, box_x, box_y, box_width, box_height FROM gallery_label '
          'WHERE checksum = ? ORDER BY confidence DESC',
          variables: [Variable.withString(checksum)],
        )
        .get();
    return rows.map(_rowToLabel).toList();
  }

  Future<List<LabelSummary>> getAllLabels({double minConfidence = 0.7}) async {
    final rows = await _db
        .customSelect(
          '''SELECT label, COUNT(DISTINCT checksum) AS cnt,
             (SELECT checksum FROM gallery_label l2 WHERE l2.label = l.label ORDER BY rowid DESC LIMIT 1) AS cover_checksum
           FROM gallery_label l WHERE confidence >= ? GROUP BY label ORDER BY cnt DESC''',
          variables: [Variable.withReal(minConfidence)],
        )
        .get();

    final summaries = <LabelSummary>[];
    for (final r in rows) {
      final coverChecksum = r.data['cover_checksum'] as String?;
      String? coverAssetId;
      if (coverChecksum != null) {
        final coverRows = await _db
            .customSelect(
              'SELECT remote_key FROM gallery_asset WHERE checksum = ?',
              variables: [Variable.withString(coverChecksum)],
            )
            .get();
        if (coverRows.isNotEmpty) {
          final remoteKey = coverRows.first.data['remote_key'] as String;
          coverAssetId = remoteKey.isEmpty ? null : remoteKey;
        }
      }
      summaries.add(LabelSummary(label: r.data['label'] as String, assetCount: r.data['cnt'] as int, coverAssetId: coverAssetId));
    }
    return summaries;
  }

  /// Replaces the labels for [remoteAssetId] (a `remote_key`) via
  /// [AssetWriter.setLabels] and records that a label scan was attempted
  /// (found or not) via [AssetWriter.markScanned]. No-op if [remoteAssetId]
  /// is null: an asset not yet uploaded has no remote id, matching OCR/face's
  /// identical wait-for-remote-id behavior (see the scan-tracking-
  /// simplification design doc's "Uniform remote-id requirement" section).
  Future<void> replaceLabels(List<AssetLabel> labels, {String? remoteAssetId}) async {
    if (remoteAssetId == null) {
      return;
    }
    final checksum = await _resolveChecksum(remoteAssetId);
    if (checksum == null) {
      return;
    }
    await _writer.setLabels(
      checksum,
      labels
          .map(
            (l) => LabelDraft(
              text: l.label,
              confidence: l.confidence,
              boxX: l.boundingBox?.left ?? 0.0,
              boxY: l.boundingBox?.top ?? 0.0,
              boxWidth: l.boundingBox?.width ?? 0.0,
              boxHeight: l.boundingBox?.height ?? 0.0,
            ),
          )
          .toList(),
    );
    await _writer.markScanned(checksum, 'label');
  }

  /// Local assets that still need a [kind] ('face' | 'ocr' | 'label') scan:
  /// real image files (ML is image-only) that have been uploaded
  /// (`remote_key != ''`) with no `<kind>_scanned_at_ms` recorded yet.
  ///
  /// Unlike the pre-rewrite version, this is NOT scoped to a backup-selected
  /// album: under this schema the backup queue is flat
  /// (`AssetQueries.backupQueue`/`scanQueue` are both unconditional on
  /// `gallery_asset`, unscoped by device album), and
  /// `local_photo_watcher.service.dart`'s own `_processNewPhotos` already
  /// dropped the same album-selection filter for the identical reason — see
  /// its doc comment. There is no longer a `local_album_asset_entity`/
  /// `local_album_entity` join to keep in step with that decision.
  Future<List<String>> getUnscannedAssetIds(String kind) async {
    final column = switch (kind) {
      'face' => 'face_scanned_at_ms',
      'ocr' => 'ocr_scanned_at_ms',
      'label' => 'label_scanned_at_ms',
      _ => throw ArgumentError.value(kind, 'kind', 'must be one of: face, ocr, label'),
    };
    final rows = await _db.customSelect(
      "SELECT local_id FROM gallery_asset WHERE type = 1 AND local_id != '' AND remote_key != '' AND $column = 0",
    ).get();
    return rows.map((r) => r.data['local_id'] as String).toList();
  }

  /// Whether a label scan has already been attempted for [remoteAssetId]
  /// (found or not). Always false if [remoteAssetId] is null — nothing to
  /// look up yet.
  Future<bool> isLabelsProcessed(String? remoteAssetId) async {
    if (remoteAssetId == null) {
      return false;
    }
    final rows = await _db.customSelect(
      'SELECT label_scanned_at_ms FROM gallery_asset WHERE remote_key = ?',
      variables: [Variable.withString(remoteAssetId)],
    ).get();
    if (rows.isEmpty) {
      return false;
    }
    return (rows.first.data['label_scanned_at_ms'] as int) != 0;
  }

  /// Resolves an id that may be a `local_id` or a `remote_key` (or already a
  /// `checksum`, for callers that already have one) to the row's `checksum`
  /// — every write/read against `gallery_label` is keyed by `checksum`, not
  /// by either identity column.
  Future<String?> _resolveChecksum(String id) async {
    final rows = await _db
        .customSelect(
          'SELECT checksum FROM gallery_asset WHERE local_id = ? OR remote_key = ? OR checksum = ? LIMIT 1',
          variables: [Variable.withString(id), Variable.withString(id), Variable.withString(id)],
        )
        .get();
    return rows.isEmpty ? null : rows.first.data['checksum'] as String;
  }

  /// `gallery_label` has no `source` column — Task 5's `LabelDraft` folds ML
  /// labels and document-classifier labels into one undifferentiated set
  /// (see `asset_writer.dart`'s `LabelDraft`). Every row reported back here
  /// defaults to [LabelSource.imageLabeler]; the original source is not
  /// recoverable once stored, a real (small) information loss versus the
  /// pre-rewrite schema.
  AssetLabel _rowToLabel(QueryRow r) {
    final bx = r.data['box_x'] as double?;
    final by = r.data['box_y'] as double?;
    final bw = r.data['box_width'] as double?;
    final bh = r.data['box_height'] as double?;
    return AssetLabel(
      label: r.data['label'] as String,
      confidence: r.data['confidence'] as double,
      source: LabelSource.imageLabeler,
      boundingBox: (bx != null && by != null && bw != null && bh != null && (bx != 0 || by != 0 || bw != 0 || bh != 0))
          ? Rect.fromLTWH(bx, by, bw, bh)
          : null,
    );
  }
}
