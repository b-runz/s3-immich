import 'dart:async';

import 'package:drift/drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/events.model.dart';
import 'package:immich_mobile/domain/utils/event_stream.dart';
import 'package:immich_mobile/infrastructure/db/text_folding.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';

/// Everything `AssetWriter.upsertAsset` needs, minus the columns it must
/// never take as input: the three derived search-text columns
/// (`name_normalized`, `label_text`, `camera_text` — computed by
/// `upsertAsset` itself), the derived `month_day` column (also computed by
/// `upsertAsset`, from [sortTimeUtcMs]), and the scan-bookkeeping columns
/// (`face_scanned_at_ms`, `ocr_scanned_at_ms`, `label_scanned_at_ms`,
/// `label_model`, `label_failures` — owned by the narrower scan-recording
/// methods, none of which exist yet in this task).
///
/// [albumIds] are raw, opaque ids — `upsertAsset` writes them as-is into
/// `gallery_album_asset` rows, not folded, since folding is for
/// natural-language text and could mangle a UUID-like id.
class GalleryAssetDraft {
  final String checksum;
  final AssetType type;
  final String name;

  final String localId;
  final String remoteKey;
  final String thumbKey;
  final String livePhotoKey;
  final String faceSidecarKey;

  final int width;
  final int height;
  final int durationMs;
  final int orientation;

  final int sortTimeUtcMs;
  final int addedAtUtcMs;
  final int fileModifiedUtcMs;

  final double latitude;
  final double longitude;
  final bool hasLocation;
  final String placeCity;
  final String placeState;
  final String placeCountry;

  final String cameraMake;
  final String cameraModel;
  final String lens;
  final int iso;
  final double fNumber;
  final String exposureTime;
  final double focalLength;
  final int fileSizeBytes;
  final String mimeType;

  final bool isFavorite;
  final AssetVisibility visibility;

  final int backupState;
  final int backedUpAtUtcMs;
  final int backupAttempts;
  final String backupError;

  final String ocrText;

  /// Raw album ids this asset belongs to — written to `gallery_album_asset`
  /// by `upsertAsset`, not a `gallery_asset` column itself.
  final List<String> albumIds;

  const GalleryAssetDraft({
    required this.checksum,
    this.type = AssetType.other,
    this.name = '',
    this.localId = '',
    this.remoteKey = '',
    this.thumbKey = '',
    this.livePhotoKey = '',
    this.faceSidecarKey = '',
    this.width = 0,
    this.height = 0,
    this.durationMs = 0,
    this.orientation = 0,
    this.sortTimeUtcMs = 0,
    this.addedAtUtcMs = 0,
    this.fileModifiedUtcMs = 0,
    this.latitude = 0.0,
    this.longitude = 0.0,
    this.hasLocation = false,
    this.placeCity = '',
    this.placeState = '',
    this.placeCountry = '',
    this.cameraMake = '',
    this.cameraModel = '',
    this.lens = '',
    this.iso = 0,
    this.fNumber = 0.0,
    this.exposureTime = '',
    this.focalLength = 0.0,
    this.fileSizeBytes = 0,
    this.mimeType = '',
    this.isFavorite = false,
    this.visibility = AssetVisibility.timeline,
    this.backupState = 0,
    this.backedUpAtUtcMs = 0,
    this.backupAttempts = 0,
    this.backupError = '',
    this.ocrText = '',
    this.albumIds = const [],
  });
}

/// One label detected on an asset — mirrors `gallery_label`'s own columns.
class LabelDraft {
  final String text;
  final double confidence;
  final double boxX;
  final double boxY;
  final double boxWidth;
  final double boxHeight;

  const LabelDraft({
    required this.text,
    required this.confidence,
    this.boxX = 0.0,
    this.boxY = 0.0,
    this.boxWidth = 0.0,
    this.boxHeight = 0.0,
  });
}

/// The single writer for `gallery_asset` and its children. No other code
/// should write those tables directly — this is a convention, not something
/// enforced at the type level, but every derived search-text column
/// (`name_normalized`, `label_text`, `camera_text`) is computed here and
/// nowhere else, which is what keeps FTS in sync with the text callers
/// actually meant to index.
///
/// See `docs/superpowers/specs/2026-09-03-unified-asset-model-design.md`
/// ("Local discovery — upsert, not insert", "Delete") and the unified-asset-
/// model plan's Task 5 for the exact semantics each method implements.
class AssetWriter {
  final DatabaseConnectionUser _db;

  AssetWriter(this._db);

  /// Full write of every column `upsertAsset` owns: everything on [draft]
  /// plus the three text-derived columns computed from it, plus
  /// `label_text` recomputed from whatever is currently in `gallery_label`
  /// for this checksum (empty if none exist yet). Columns owned exclusively
  /// by narrower methods — the scan-bookkeeping group, and `local_id`'s
  /// upsert-only path — are written from [draft] like any other owned
  /// column; the scan-bookkeeping columns are deliberately absent from
  /// [GalleryAssetDraft] and therefore never touched by the `ON CONFLICT`
  /// clause this builds, so a re-run of `upsertAsset` against an existing
  /// row cannot clobber scan history it knows nothing about.
  Future<void> upsertAsset(GalleryAssetDraft draft) async {
    final labels = await _labelsFor(draft.checksum);
    final cameraWords = [draft.cameraMake, draft.cameraModel].where((s) => s.isNotEmpty).join(' ');

    final columns = <String, Object?>{
      'checksum': draft.checksum,
      'type': draft.type.index,
      'name': draft.name,
      'name_normalized': foldForSearch(draft.name),
      'local_id': draft.localId,
      'remote_key': draft.remoteKey,
      'thumb_key': draft.thumbKey,
      'live_photo_key': draft.livePhotoKey,
      'face_sidecar_key': draft.faceSidecarKey,
      'width': draft.width,
      'height': draft.height,
      'duration_ms': draft.durationMs,
      'orientation': draft.orientation,
      'sort_time_utc_ms': draft.sortTimeUtcMs,
      'added_at_utc_ms': draft.addedAtUtcMs,
      'file_modified_utc_ms': draft.fileModifiedUtcMs,
      'month_day': _monthDayOf(draft.sortTimeUtcMs),
      'latitude': draft.latitude,
      'longitude': draft.longitude,
      'has_location': draft.hasLocation,
      'place_city': draft.placeCity,
      'place_state': draft.placeState,
      'place_country': draft.placeCountry,
      'camera_make': draft.cameraMake,
      'camera_model': draft.cameraModel,
      'lens': draft.lens,
      'iso': draft.iso,
      'f_number': draft.fNumber,
      'exposure_time': draft.exposureTime,
      'focal_length': draft.focalLength,
      'file_size_bytes': draft.fileSizeBytes,
      'mime_type': draft.mimeType,
      'is_favorite': draft.isFavorite,
      'visibility': draft.visibility.index,
      'backup_state': draft.backupState,
      'backed_up_at_utc_ms': draft.backedUpAtUtcMs,
      'backup_attempts': draft.backupAttempts,
      'backup_error': draft.backupError,
      'ocr_text': draft.ocrText,
      'label_text': _computeLabelText(labels),
      'camera_text': foldForSearch(cameraWords),
    };

    await _upsertOwnedColumns(columns);

    for (final albumId in draft.albumIds) {
      await addAlbumId(draft.checksum, albumId);
    }
  }

  /// Records a successful S3 upload: the identity columns the upload just
  /// confirmed (`local_id`, `name`/`name_normalized`, `type`, `width`,
  /// `height`, `duration_ms`, `is_favorite`, location), every object key the
  /// upload actually wrote (`remote_key`, `thumb_key`, `live_photo_key`), and
  /// backup bookkeeping (`backup_state`, `backed_up_at_utc_ms`) — nothing
  /// else. Mirrors the pre-rewrite `DriftBackupRepository.markAsBackedUp`,
  /// which only ever wrote a `remote_asset_entity`/`remote_exif_entity` row
  /// with this same narrow column set (see `git show 442babfa:lib/infrastructure/repositories/backup.repository.dart`).
  ///
  /// **`thumb_key`/`live_photo_key` must be recorded here, not left at their
  /// empty default:** `AssetWriter.deleteAsset` only ever deletes the S3 keys
  /// it finds already stored on the row — a key the upload wrote to S3 but
  /// never stamped back onto `gallery_asset` is invisible to delete and
  /// leaks forever. [draft] should carry `''` for either field only when
  /// that particular upload genuinely never happened (no thumbnail data, not
  /// a live photo), never merely because the caller forgot to pass it.
  ///
  /// Deliberately narrower than [upsertAsset]: a full [upsertAsset] call
  /// would overwrite `ocr_text`/`camera_text`/`face_sidecar_key`/scan
  /// bookkeeping with [GalleryAssetDraft]'s defaults, silently erasing
  /// anything a scan or local-discovery write already recorded for this
  /// checksum. `face_sidecar_key` is deliberately absent from this method's
  /// own column set for the same reason: the face sidecar is uploaded later,
  /// by the ML pipeline once faces are known (see
  /// `MlWorkerService._uploadFaceSidecar`, which records it via
  /// [updateFields] instead), not at initial backup time. Only the columns
  /// actually passed on [draft] that this method lists are touched — same
  /// `_upsertOwnedColumns` helper [upsertAsset] uses, just with a smaller
  /// column set.
  Future<void> recordBackup(GalleryAssetDraft draft) async {
    final columns = <String, Object?>{
      'checksum': draft.checksum,
      'local_id': draft.localId,
      'name': draft.name,
      'name_normalized': foldForSearch(draft.name),
      'type': draft.type.index,
      'remote_key': draft.remoteKey,
      'thumb_key': draft.thumbKey,
      'live_photo_key': draft.livePhotoKey,
      'width': draft.width,
      'height': draft.height,
      'duration_ms': draft.durationMs,
      'is_favorite': draft.isFavorite,
      'visibility': draft.visibility.index,
      'latitude': draft.latitude,
      'longitude': draft.longitude,
      'has_location': draft.hasLocation,
      'backup_state': draft.backupState,
      'backed_up_at_utc_ms': draft.backedUpAtUtcMs,
    };

    await _upsertOwnedColumns(columns);
  }

  /// `ON CONFLICT(checksum) DO UPDATE SET local_id = excluded.local_id` and
  /// nothing else — an insert-only statement would leave a restored row
  /// carrying the previous device's `local_id`, pointing at nothing.
  /// Inserting for an unknown checksum succeeds with a minimal row (every
  /// other column at its schema default): local discovery may be the first
  /// time this checksum has ever been seen.
  Future<void> upsertLocal(String checksum, String localId) async {
    await _db.customStatement(
      'INSERT INTO gallery_asset (checksum, local_id) VALUES (?, ?) '
      'ON CONFLICT(checksum) DO UPDATE SET local_id = excluded.local_id',
      [checksum, localId],
    );
    _notifyChanged();
  }

  /// [LocalSyncService._hashAndRecord]'s entry point for a freshly-hashed local
  /// photo: unlike bare [upsertLocal], [draft] carries the name/dimensions/
  /// dates/favorite/orientation the platform already handed over at discovery
  /// time (see `PlatformAsset`), so a genuinely new checksum is never left
  /// sitting in the timeline with a blank name and an epoch-zero
  /// (1970-01-01) date until the asset finishes uploading and [recordBackup]
  /// eventually fills those columns in.
  ///
  /// A checksum this device already has a row for — matched against a
  /// migrated or previously-backed-up remote asset — only ever gets its
  /// `local_id` touched, via [upsertLocal], exactly as before: that row's
  /// existing name/dates/labels/scan history came from the richer remote
  /// side and must never be clobbered by [draft]'s locally-known values.
  Future<void> upsertLocalDiscovered(String checksum, GalleryAssetDraft draft) async {
    final existing = await _db
        .customSelect('SELECT 1 FROM gallery_asset WHERE checksum = ?', variables: [Variable.withString(checksum)])
        .getSingleOrNull();

    if (existing != null) {
      await upsertLocal(checksum, draft.localId);
      return;
    }

    await upsertAsset(draft);
  }

  /// Replaces every `gallery_label` row for [checksum] — even with an empty
  /// [labels], which is the "scanned, found nothing" case — and recomputes
  /// `gallery_asset.label_text` from the new set via the same helper
  /// `upsertAsset` uses, so there is exactly one place that turns a label
  /// list into `label_text`.
  Future<void> setLabels(String checksum, List<LabelDraft> labels) async {
    await _db.transaction(() async {
      await _db.customStatement('DELETE FROM gallery_label WHERE checksum = ?', [checksum]);

      for (final label in labels) {
        await _db.customStatement(
          'INSERT INTO gallery_label (checksum, label, confidence, box_x, box_y, box_width, box_height) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
          [checksum, label.text, label.confidence, label.boxX, label.boxY, label.boxWidth, label.boxHeight],
        );
      }

      await _db.customStatement('UPDATE gallery_asset SET label_text = ? WHERE checksum = ?', [
        _computeLabelText(labels),
        checksum,
      ]);
    });
    _notifyChanged();
  }

  /// OCR text is stored exactly as given — unfolded. FTS5's `unicode61`
  /// tokenizer already normalises for matching, so folding here would only
  /// lose casing/accents a caller might want back for display or snippets.
  Future<void> setOcr(String checksum, String text) async {
    await _db.customStatement('UPDATE gallery_asset SET ocr_text = ? WHERE checksum = ?', [text, checksum]);
    _notifyChanged();
  }

  /// Records that a [kind] ('face' | 'ocr' | 'label') scan completed for
  /// [checksum] — the scan-bookkeeping counterpart to [setLabels]/[setOcr],
  /// which write the scan's *content* but never touch the `*_scanned_at_ms`
  /// columns themselves (see [GalleryAssetDraft]'s doc comment for why those
  /// columns are deliberately absent from the draft [upsertAsset] takes). A
  /// plain `UPDATE`, same shape as [setOcr]: an unknown [checksum] is a
  /// no-op. [at] defaults to now and is a parameter only so a test can pin
  /// it, mirroring [AssetQueries.onThisDay]'s `today` parameter.
  ///
  /// GAP: `label_failures`/`label_model` (the retry-count and
  /// which-model-scanned columns `idx_asset_label_scan` and
  /// `AssetQueries.scanQueue` are built around) are out of scope here — this
  /// method only ever stamps the timestamp, never touches either column, so
  /// both stay at their schema default forever until a later task wires up
  /// retry tracking.
  Future<void> markScanned(String checksum, String kind, {DateTime? at}) async {
    final column = switch (kind) {
      'face' => 'face_scanned_at_ms',
      'ocr' => 'ocr_scanned_at_ms',
      'label' => 'label_scanned_at_ms',
      _ => throw ArgumentError.value(kind, 'kind', 'must be one of: face, ocr, label'),
    };
    final ms = (at ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    await _db.customStatement('UPDATE gallery_asset SET $column = ? WHERE checksum = ?', [ms, checksum]);
    _notifyChanged();
  }

  /// Reads the four S3 key columns off the row before deleting it — children
  /// cascade via FK and the FTS row goes via the Task 3 trigger — and
  /// returns the non-empty keys the caller must delete from S3. An unknown
  /// checksum returns an empty set rather than throwing.
  ///
  /// Also writes the `deleted_asset` tombstone in the same transaction, so
  /// `GallerySyncService.pull()`'s union cannot re-adopt the row from a
  /// remote snapshot that still lists it (spec 2026-09-11 §2). This is the
  /// single choke point every removal goes through — the in-app delete, the
  /// 404 path, and local sync forgetting a vanished never-backed-up file —
  /// so none of them need to know tombstones exist. [at] defaults to now and
  /// is a parameter only so a test can pin it, mirroring [markScanned].
  Future<Set<String>> deleteAsset(String checksum, {DateTime? at}) async {
    final rows = await _db
        .customSelect(
          'SELECT remote_key, thumb_key, live_photo_key, face_sidecar_key FROM gallery_asset WHERE checksum = ?',
          variables: [Variable.withString(checksum)],
        )
        .get();

    if (rows.isEmpty) {
      return {};
    }

    final row = rows.first;
    final keys = <String>{
      row.read<String>('remote_key'),
      row.read<String>('thumb_key'),
      row.read<String>('live_photo_key'),
      row.read<String>('face_sidecar_key'),
    }..removeWhere((key) => key.isEmpty);

    final deletedAtMs = (at ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    await _db.transaction(() async {
      await _db.customStatement('DELETE FROM gallery_asset WHERE checksum = ?', [checksum]);
      await _db.customStatement(
        'INSERT OR REPLACE INTO deleted_asset (checksum, deleted_at_utc_ms) VALUES (?, ?)',
        [checksum, deletedAtMs],
      );
    });
    _notifyChanged();

    return keys;
  }

  /// Removes the `gallery_album_asset` row for ([albumId], [checksum]) — a
  /// plain single-row `DELETE` against the join table (see
  /// `docs/superpowers/specs/2026-09-08-album-membership-join-table-design.md`
  /// §2). A zero-row match — an unknown [checksum], or an [albumId] the
  /// asset was never added to — is already a no-op with no branching needed.
  Future<void> removeAlbumId(String checksum, String albumId) async {
    await _db.customStatement('DELETE FROM gallery_album_asset WHERE album_id = ? AND checksum = ?', [
      albumId,
      checksum,
    ]);
    _notifyChanged();
  }

  /// Adds a `gallery_album_asset` row for ([albumId], [checksum]) — the
  /// write-side counterpart to [removeAlbumId]. `INSERT OR IGNORE` makes
  /// re-adding an already-present id a no-op via the composite primary key.
  ///
  /// The `WHERE EXISTS` guards are deliberate, not the plain `INSERT OR
  /// IGNORE ... VALUES (?, ?)` the design doc sketches: `OR IGNORE` only
  /// suppresses a `UNIQUE`/PK conflict, not a foreign-key violation (verified
  /// against this project's SQLite — `INSERT OR IGNORE` into a table with a
  /// FK still raises `SQLITE_CONSTRAINT_FOREIGNKEY` for a parent row that
  /// doesn't exist). Both `checksum` and `album_id` carry a cascading FK, so
  /// without this guard an unknown [checksum] — the exact case this method
  /// must no-op for — would throw instead.
  Future<void> addAlbumId(String checksum, String albumId) async {
    await _db.customStatement(
      'INSERT OR IGNORE INTO gallery_album_asset (album_id, checksum) '
      'SELECT ?, ? WHERE EXISTS (SELECT 1 FROM gallery_asset WHERE checksum = ?) '
      'AND EXISTS (SELECT 1 FROM album WHERE album_id = ?)',
      [albumId, checksum, checksum, albumId],
    );
    _notifyChanged();
  }

  /// The `PUT /assets` write path (`asset_handler.dart`'s bulk-update
  /// route): applies a partial update where only the columns actually
  /// present in [fields] are touched, keyed by [checksum] (looked up by the
  /// caller via `AssetQueries.byRemoteKey` first, since the wire id is a
  /// `remote_key`, not a checksum). Unlike [upsertAsset]/[recordBackup] this
  /// is a plain `UPDATE`, never an `INSERT ... ON CONFLICT`: a bulk field
  /// edit only ever targets assets that already exist, so an unknown
  /// [checksum] is a no-op (zero rows match the `WHERE`) rather than
  /// inserting a sparse new row. An empty [fields] is also a no-op — no
  /// statement is issued at all. The one column this method derives rather
  /// than copies is `month_day`: whenever [fields] carries a
  /// `sort_time_utc_ms`, the matching `month_day` is recomputed and written
  /// alongside it, keeping the two in lockstep exactly as [upsertAsset] does
  /// (a date edit that left `month_day` stale would silently break
  /// `AssetQueries.onThisDay` for that asset).
  Future<void> updateFields(String checksum, Map<String, Object?> fields) async {
    if (fields.isEmpty) {
      return;
    }

    final updates = Map<String, Object?>.of(fields);
    final sortTimeUtcMs = updates['sort_time_utc_ms'];
    if (sortTimeUtcMs is int) {
      updates['month_day'] = _monthDayOf(sortTimeUtcMs);
    }

    final setClause = updates.keys.map((name) => '$name = ?').join(', ');
    await _db.customStatement('UPDATE gallery_asset SET $setClause WHERE checksum = ?', [
      ...updates.values,
      checksum,
    ]);
    _notifyChanged();
  }

  /// `gallery_asset` has no involvement — this is the diagnostic
  /// `import_failure` table only. A second failure for the same [localId]
  /// increments `attempts` and refreshes the reason/timestamp rather than
  /// duplicating the row.
  Future<void> recordImportFailure(String localId, String reason) async {
    await _db.customStatement(
      'INSERT INTO import_failure (local_id, reason, attempts, last_try_utc_ms) VALUES (?, ?, 1, ?) '
      'ON CONFLICT(local_id) DO UPDATE SET '
      'reason = excluded.reason, attempts = attempts + 1, last_try_utc_ms = excluded.last_try_utc_ms',
      [localId, reason, DateTime.now().millisecondsSinceEpoch],
    );
  }

  Future<List<LabelDraft>> _labelsFor(String checksum) async {
    final rows = await _db
        .customSelect(
          'SELECT label, confidence, box_x, box_y, box_width, box_height FROM gallery_label WHERE checksum = ?',
          variables: [Variable.withString(checksum)],
        )
        .get();

    return rows
        .map(
          (row) => LabelDraft(
            text: row.read<String>('label'),
            confidence: row.read<double>('confidence'),
            boxX: row.read<double>('box_x'),
            boxY: row.read<double>('box_y'),
            boxWidth: row.read<double>('box_width'),
            boxHeight: row.read<double>('box_height'),
          ),
        )
        .toList();
  }

  /// The one place that turns a label list into `label_text`: sort by
  /// confidence descending, fold each label's text, drop duplicates
  /// (keeping the first occurrence after sorting), and join with a single
  /// space. Shared by `upsertAsset` (recomputing from existing rows) and
  /// `setLabels` (recomputing from the replacement set).
  String _computeLabelText(List<LabelDraft> labels) {
    final sorted = [...labels]..sort((a, b) => b.confidence.compareTo(a.confidence));

    final seen = <String>{};
    final folded = <String>[];
    for (final label in sorted) {
      final term = foldForSearch(label.text);
      if (seen.add(term)) {
        folded.add(term);
      }
    }

    return folded.join(' ');
  }

  /// `'MM-DD'` of the local calendar day [utcMs] falls on — the same value
  /// `AssetQueries.onThisDay`'s `strftime('%m-%d', ..., 'localtime')` used to
  /// recompute on every call. Computed once here, at write time, so the query
  /// can match it with a plain `=` against an indexed column instead.
  String _monthDayOf(int utcMs) {
    final local = DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true).toLocal();
    return '${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  Future<void> _upsertOwnedColumns(Map<String, Object?> columns) async {
    final names = columns.keys.toList();
    final placeholders = List.filled(names.length, '?').join(', ');
    final updateSet = names.where((name) => name != 'checksum').map((name) => '$name = excluded.$name').join(', ');

    await _db.customStatement(
      'INSERT INTO gallery_asset (${names.join(', ')}) VALUES ($placeholders) '
      'ON CONFLICT(checksum) DO UPDATE SET $updateSet',
      columns.values.toList(),
    );
    _notifyChanged();
  }

  /// The one signal every `TimelineFactory` query re-fetches on — see
  /// `GalleryDataChangedEvent`'s doc comment for why this exists at all: none of
  /// this class's writes are visible to a Drift `.watch()` stream on their own.
  ///
  /// Also the one place every local mutation, add or delete, marks the synced
  /// database dirty so it rides the next due `GallerySyncService.flush()`
  /// (spec 2026-09-11 §6; rewrite rule 5). `pull()` does not write through
  /// this class, so a pull that changes nothing does not dirty the database.
  /// `instance` is null in unit tests that do not set it, making this a no-op
  /// there; `markDirty` itself is guarded so this is cheap when already dirty.
  void _notifyChanged() {
    EventStream.shared.emit(const GalleryDataChangedEvent());
    final sync = GallerySyncService.instance;
    if (sync != null) {
      // Best-effort: a Store write failure must not become an unhandled
      // zone error; the next mutation retries.
      unawaited(sync.markDirty().catchError((_) {}));
    }
  }
}
