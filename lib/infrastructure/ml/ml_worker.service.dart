import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:logging/logging.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/ml/document_classifier.dart';
import 'package:immich_mobile/infrastructure/ml/face_detector.dart';
import 'package:immich_mobile/infrastructure/ml/face_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/label_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/person_clustering.dart';
import 'package:immich_mobile/infrastructure/ml/text_recognizer.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';
import 'package:uuid/uuid.dart';

class MlProgress {
  final String assetId;
  final int facesFound;
  final int labelsFound;
  final int ocrChars;

  const MlProgress({
    required this.assetId,
    required this.facesFound,
    required this.labelsFound,
    required this.ocrChars,
  });
}

/// Background ML pipeline. All processing is on-device — no network required
/// beyond the optional GCV labeling / Gemini embedding calls.
///
/// Writes go straight through the unified model's own writers rather than
/// the pre-rewrite `AssetFaceMlRepository`/`AssetLabelRepository` (both
/// deleted in this task — see the class doc comments left behind at
/// `lib/infrastructure/repositories/asset_label.repository.dart` for why one
/// survived and one didn't): labels through [AssetWriter.setLabels], OCR
/// through [AssetWriter.setOcr], and face assignment through
/// [PersonClustering.assignFace], which owns storing the embedding
/// (`VectorStore`) and updating `gallery_face`/`person` itself — this class
/// only creates the `gallery_face` row up front (there is no
/// `AssetWriter`/`PersonClustering` method for that; `assignFace` expects
/// the row to already exist) and never duplicates what `assignFace` does
/// after that.
class MlWorkerService {
  final OnDeviceFaceDetector _faceDetector;
  final OnDeviceFaceEmbedder _embedder;
  final OnDeviceTextRecognizer _textRecognizer;
  final GcvImageLabeler _imageLabeler;
  final LabelEmbedder _labelEmbedder;
  final Drift _db;
  final S3Service _s3;
  final AssetQueries _queries;
  final AssetWriter _writer;
  final PersonClustering _clustering;
  final Logger _log = Logger('MlWorkerService');

  @visibleForTesting
  final List<(String assetId, File imageFile)> queue = [];

  /// Safe to read from production code (unlike [queue], which is
  /// test-only) — used by the background worker to log how many items are
  /// still pending when it begins tearing down.
  int get queueLength => queue.length;

  bool _running = false;
  final _progressController = StreamController<MlProgress>.broadcast();

  // Paced between queue items so a large backlog doesn't monopolize the
  // single shared Drift connection (`shareAcrossIsolates: true`) and starve
  // latency-sensitive interactive queries — e.g. search — that share it.
  @visibleForTesting
  static const yieldInterval = Duration(milliseconds: 50);

  // Square crop, coordinates scaled into this space before storage —
  // `gallery_face.image_width`/`image_height` record this same scale, the
  // same convention the pre-rewrite `asset_face_entity` used.
  static const _coordScale = 10000;

  MlWorkerService(
    this._faceDetector,
    this._embedder,
    this._textRecognizer,
    this._imageLabeler,
    this._labelEmbedder,
    this._db,
    this._s3,
  ) : _queries = AssetQueries(_db),
      _writer = AssetWriter(_db),
      _clustering = PersonClustering(_db);

  Stream<MlProgress> get progress => _progressController.stream;

  void enqueue(String assetId, File imageFile) {
    queue.add((assetId, imageFile));
  }

  /// Starts draining the queue in the background. No-op if already running.
  Future<void> start() async {
    if (_running) {
      return;
    }
    _running = true;
    unawaited(_drain());
  }

  Future<void> stop() async {
    _running = false;
  }

  /// Waits for the main per-item drain loop to finish processing (queue empty,
  /// no item being actively dequeued/processed) or returns immediately if
  /// nothing is running. Does NOT wait for detached fire-and-forget work
  /// spawned during processing — specifically, does not track
  /// `unawaited(_labelEmbedder.resolve(...))` calls that make network requests
  /// and database writes. Callers should not assume literally nothing is still
  /// touching the database when this returns.
  /// Used by the background worker and test teardown to wait for outstanding
  /// queued ML work before tearing down, bounded by caller-supplied timeout.
  Future<void> awaitIdle() async {
    while (_running) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> _drain() async {
    try {
      while (_running && queue.isNotEmpty) {
        final (assetId, imageFile) = queue.removeAt(0);
        _log.info('ML drain: processing $assetId (${queue.length} left in queue)');
        int facesFound = 0, labelsFound = 0, ocrChars = 0;
        String? freshOcrText;
        // Set by any of the three scan actions below that actually ran, so
        // the database push schedule learns this asset's row changed — see
        // the markDirty call after the scans.
        var wroteScan = false;

        // Resolved once per asset and reused by the face/OCR/label blocks
        // below: the row this checksum's scan writes are keyed by, and the
        // gate for whether there's a remote_key yet to key a "scanned"
        // timestamp on (mirrors the pre-rewrite remote-id requirement — see
        // `_runIfUnscanned`'s doc comment).
        GalleryAssetEntityData? row;
        try {
          row = await _queries.byLocalId(assetId);
        } catch (e, st) {
          _log.warning('Failed to resolve gallery_asset row for $assetId', e, st);
        }

        // The local file can vanish between enqueue and drain (e.g. freed from
        // device storage after backup). Retrying forever would just re-log the
        // same failure on every app start, so mark it done with no results.
        if (!await imageFile.exists()) {
          _log.warning('Local file for $assetId no longer exists; marking ML processed with no results');
          if (row != null && row.remoteKey.isNotEmpty) {
            await _writer.markScanned(row.checksum, 'face');
            await _writer.markScanned(row.checksum, 'ocr');
            await _writer.markScanned(row.checksum, 'label');
          }
          _progressController.add(MlProgress(assetId: assetId, facesFound: 0, labelsFound: 0, ocrChars: 0));
          _log.info('ML drain: finished $assetId (file missing, no results)');
          await Future.delayed(yieldInterval);
          continue;
        }

        // Each kind shares the same outer shape — skip if already scanned or
        // if there's no remote_key yet, otherwise run the kind-specific action
        // and record that a scan was attempted (found or not). Face's action
        // is a lot more involved than OCR/label's (crop upload, person
        // matching, sidecar upload), so it's kept as its own closure rather
        // than forced into a shared body — only the gate/skip shape is shared.
        try {
          await _runIfUnscanned('face', row, (r) async {
            // While face-vector hydration is refilling `vectors` after a
            // restore, `assignFace` would compare against an incomplete
            // centroid set and could mint a permanent duplicate person. Defer
            // the face kind only: `face_scanned_at_ms` stays 0, so the
            // unscanned sweep re-enqueues this asset once hydration is done.
            // OCR and labels proceed. Inside the closure so _runIfUnscanned's
            // own gates (row present, remote key, not already scanned) decide
            // first — otherwise the log fires for scans that were never
            // going to run.
            if (FaceVectorHydrationService.instance?.isRunning ?? false) {
              _log.info('ML drain: deferring face scan for $assetId while face vectors hydrate');
              return;
            }
            wroteScan = true;
            final faces = await _faceDetector.detect(imageFile);
            await _embedder.ensureReady();
            for (final bbox in faces) {
              await _detectAndAssignFace(r, bbox, imageFile);
            }
            if (_embedder.isAvailable && faces.isNotEmpty) {
              await _uploadFaceSidecar(r);
            }
            await _writer.markScanned(r.checksum, 'face');
            facesFound = faces.length;
          });
          // If row/remote_key is missing the photo isn't uploaded yet —
          // _runIfUnscanned skips entirely, so no scan row is recorded and
          // the upload service re-enqueues it after backup completes.
        } catch (e, st) {
          _log.warning('Face detection failed for $assetId', e, st);
        }

        try {
          await _runIfUnscanned('ocr', row, (r) async {
            wroteScan = true;
            freshOcrText = await _textRecognizer.recognize(imageFile);
            await _writer.setOcr(r.checksum, freshOcrText!);
            await _writer.markScanned(r.checksum, 'ocr');
            ocrChars = freshOcrText!.length;
          });
        } catch (e, st) {
          _log.warning('OCR failed for $assetId', e, st);
        }

        try {
          await _runIfUnscanned('label', row, (r) async {
            wroteScan = true;
            final mlLabels = await _imageLabeler.label(imageFile);
            final ocrText = freshOcrText ?? r.ocrText;
            final docLabels = DocumentClassifier.classify(ocrText);
            final allLabels = [...mlLabels, ...docLabels];
            await _writer.setLabels(r.checksum, allLabels.map(_toLabelDraft).toList());
            await _writer.markScanned(r.checksum, 'label');
            labelsFound = allLabels.length;
            unawaited(_labelEmbedder.resolve(allLabels.map((l) => l.label)));
          });
        } catch (e, st) {
          _log.warning('Image labeling failed for $assetId', e, st);
        }

        if (wroteScan) {
          // Faces, OCR text and labels live only in the database, so they
          // reach S3 solely through the next `.meta/s3immich.db.gz` push.
          // Same bundled cadence as the upload service's own call: the
          // background worker's scheduled flush does the actual upload.
          await GallerySyncService.instance?.markDirty();
        }
        _progressController.add(
          MlProgress(assetId: assetId, facesFound: facesFound, labelsFound: labelsFound, ocrChars: ocrChars),
        );
        _log.info('ML drain: finished $assetId (faces=$facesFound ocrChars=$ocrChars labels=$labelsFound)');
        await Future.delayed(yieldInterval);
      }
    } finally {
      _running = false;
    }
  }

  /// Creates the `gallery_face` row for one detected [bbox] on [row], then —
  /// if an embedding can be produced — hands it to
  /// [PersonClustering.assignFace], which does the actual matching/creation
  /// and stores the embedding. Uploads the face crop as the person's
  /// canonical thumbnail (`faces/$personId.jpg`, per
  /// `DriftPeopleService._toDriftPerson`'s doc comment — the read side
  /// always constructs this key from `person_id`, there is no thumbnail-key
  /// column to write back) only when [PersonClustering.assignFace] actually
  /// minted a brand-new person: uploading on every match would clobber an
  /// existing person's thumbnail with whichever face happened to be
  /// processed last. A snapshot of the person ids that existed *before*
  /// calling [PersonClustering.assignFace] is how "brand new" is detected —
  /// `assignFace` itself only returns the winning id, not whether it was
  /// freshly minted.
  Future<void> _detectAndAssignFace(GalleryAssetEntityData row, ui.Rect bbox, File imageFile) async {
    final faceId = const Uuid().v4();
    await _db.customStatement(
      '''INSERT INTO gallery_face
         (face_id, checksum, person_id, image_width, image_height,
          bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2, has_embedding)
         VALUES (?, ?, '', ?, ?, ?, ?, ?, ?, 0)''',
      [
        faceId,
        row.checksum,
        _coordScale,
        _coordScale,
        (bbox.left * _coordScale).round(),
        (bbox.top * _coordScale).round(),
        (bbox.right * _coordScale).round(),
        (bbox.bottom * _coordScale).round(),
      ],
    );

    Uint8List? cropBytes;
    try {
      cropBytes = await _cropFace(imageFile, bbox);
    } catch (e) {
      _log.warning('Face crop failed', e);
    }

    if (_embedder.isAvailable && cropBytes != null) {
      final embedding = await _embedder.embed(cropBytes);
      final existingBefore = await _knownPersonIds();
      final personId = await _clustering.assignFace(faceId, embedding);
      if (!existingBefore.contains(personId)) {
        await _uploadFaceThumbnail(personId, cropBytes);
      }
      return;
    }

    // No embedding available: nothing to cluster against, so this face
    // becomes its own brand-new, unclustered person — mirrors the
    // pre-rewrite `createPersonForFace` fallback.
    final personId = const Uuid().v4();
    await _db.customStatement(
      "INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES (?, '', '', 0)",
      [personId],
    );
    await _db.customStatement('UPDATE gallery_face SET person_id = ? WHERE face_id = ?', [personId, faceId]);
    if (cropBytes != null) {
      await _uploadFaceThumbnail(personId, cropBytes);
    }
  }

  Future<Set<String>> _knownPersonIds() async {
    final rows = await _db.customSelect('SELECT person_id FROM person').get();
    return rows.map((r) => r.read<String>('person_id')).toSet();
  }

  Future<void> _uploadFaceThumbnail(String personId, Uint8List cropBytes) async {
    try {
      await _s3.putObject('.thumbs/faces/$personId.jpg', cropBytes, contentType: 'image/jpeg');
    } catch (e) {
      _log.warning('Face crop upload failed for $personId', e);
    }
  }

  /// Every embedded face on [row], for `.faces/{remote_key}.json.gz` — the
  /// pre-rewrite `AssetFaceMlRepository.getEmbeddingsForSidecar` query,
  /// re-keyed by `checksum` (the new FK on `gallery_face`) instead of
  /// `asset_id`.
  ///
  /// Stamps `face_sidecar_key` onto the row via [AssetWriter.updateFields]
  /// once the upload actually succeeds — `AssetWriter.deleteAsset` only ever
  /// deletes the S3 keys it finds already stored on the row, so an object
  /// this uploads but never records here would outlive the asset it belongs
  /// to, orphaned in the bucket forever with nothing left that knows to
  /// clean it up.
  Future<void> _uploadFaceSidecar(GalleryAssetEntityData row) async {
    try {
      final rows = await _db
          .customSelect(
            '''SELECT f.face_id AS face_id, v.embedding AS embedding
               FROM gallery_face f
               JOIN vectors.face_vectors v ON v.face_id = f.face_id
               WHERE f.checksum = ?''',
            variables: [Variable.withString(row.checksum)],
          )
          .get();
      if (rows.isEmpty) {
        return;
      }
      final sidecarFaces = rows.map((r) {
        final blob = r.data['embedding'] as Uint8List;
        final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
        return {'faceId': r.data['face_id'] as String, 'embedding': floats.toList()};
      }).toList();
      final gzipped = gzip.encode(utf8.encode(jsonEncode(sidecarFaces)));
      final sidecarKey = '.faces/${row.remoteKey}.json.gz';
      await _s3.putObject(sidecarKey, gzipped, contentType: 'application/json');
      await _writer.updateFields(row.checksum, {'face_sidecar_key': sidecarKey});
    } catch (e) {
      _log.warning('Face sidecar upload failed for ${row.remoteKey}', e);
    }
  }

  LabelDraft _toLabelDraft(AssetLabel label) => LabelDraft(
    text: label.label,
    confidence: label.confidence,
    boxX: label.boundingBox?.left ?? 0.0,
    boxY: label.boundingBox?.top ?? 0.0,
    boxWidth: label.boundingBox?.width ?? 0.0,
    boxHeight: label.boundingBox?.height ?? 0.0,
  );

  /// Crops the image to the face region (with padding) and encodes as JPEG.
  /// Returns null if decoding or encoding fails.
  Future<Uint8List?> _cropFace(File imageFile, ui.Rect normBbox) async {
    try {
      final bytes = await imageFile.readAsBytes();
      final full = await compute(img.decodeImage, bytes);
      if (full == null) {
        return null;
      }

      final iw = full.width.toDouble();
      final ih = full.height.toDouble();

      // Square crop centred on face with 20% padding
      final cx = (normBbox.left + normBbox.right) / 2;
      final cy = (normBbox.top + normBbox.bottom) / 2;
      final half = max(normBbox.width, normBbox.height) / 2 * 1.4;
      final x1 = ((cx - half) * iw).clamp(0.0, iw - 1).round();
      final y1 = ((cy - half) * ih).clamp(0.0, ih - 1).round();
      final x2 = ((cx + half) * iw).clamp(0.0, iw).round();
      final y2 = ((cy + half) * ih).clamp(0.0, ih).round();

      final cropped = img.copyCrop(full, x: x1, y: y1, width: x2 - x1, height: y2 - y1);
      final resized = img.copyResize(cropped, width: 256, height: 256);
      return Uint8List.fromList(img.encodeJpg(resized, quality: 85));
    } catch (e) {
      _log.warning('Face crop failed', e);
      return null;
    }
  }

  /// Shared "check processed, maybe scan, mark processed" shape for all
  /// three kinds ('face' | 'ocr' | 'label'): skips [action] if there's no
  /// resolved [row]/`remote_key` yet (nothing uploaded to key a scan
  /// timestamp on) or if a scan of [kind] has already been attempted for it
  /// (its `*_scanned_at_ms` column is non-zero), regardless of outcome.
  /// [action] receives the non-null row so callers don't need their own null
  /// check.
  Future<void> _runIfUnscanned(
    String kind,
    GalleryAssetEntityData? row,
    Future<void> Function(GalleryAssetEntityData row) action,
  ) async {
    if (row == null || row.remoteKey.isEmpty) {
      return;
    }
    final alreadyScanned = switch (kind) {
      'face' => row.faceScannedAtMs != 0,
      'ocr' => row.ocrScannedAtMs != 0,
      'label' => row.labelScannedAtMs != 0,
      _ => true,
    };
    if (alreadyScanned) {
      return;
    }
    await action(row);
  }

  Future<void> dispose() async {
    _running = false;
    await _faceDetector.close();
    await _embedder.close();
    await _textRecognizer.close();
    await _imageLabeler.close();
    await _progressController.close();
  }
}
