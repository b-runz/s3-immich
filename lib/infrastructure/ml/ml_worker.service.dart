import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:logging/logging.dart';
import 'package:immich_mobile/infrastructure/ml/document_classifier.dart';
import 'package:immich_mobile/infrastructure/ml/face_detector.dart';
import 'package:immich_mobile/infrastructure/ml/face_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/label_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/text_recognizer.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_face_ml.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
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

/// Background ML pipeline. All processing is on-device — no network required.
class MlWorkerService {
  final OnDeviceFaceDetector _faceDetector;
  final OnDeviceFaceEmbedder _embedder;
  final AssetFaceMlRepository _faceRepo;
  final OnDeviceTextRecognizer _textRecognizer;
  final GcvImageLabeler _imageLabeler;
  final AssetLabelRepository _labelRepo;
  final LabelEmbedder _labelEmbedder;
  final Drift _db;
  final S3Service _s3;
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

  MlWorkerService(
    this._faceDetector,
    this._embedder,
    this._faceRepo,
    this._textRecognizer,
    this._imageLabeler,
    this._labelRepo,
    this._labelEmbedder,
    this._db,
    this._s3,
  );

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

        // Resolved once per asset and reused by the face/OCR/label blocks
        // below so each can record a presence-table row (the shared
        // asset_scan_entity, one row per (asset_id, kind)) keyed by the
        // *remote* id when the photo has been uploaded — that's what lets a
        // "scanned, nothing found" result propagate to other devices on the
        // next push(), instead of looking indistinguishable from "never
        // scanned" once it lands on another device.
        String? remoteId;
        try {
          remoteId = await _faceRepo.getRemoteIdForLocal(assetId);
        } catch (e, st) {
          _log.warning('Failed to resolve remote id for $assetId', e, st);
        }

        // The local file can vanish between enqueue and drain (e.g. freed from
        // device storage after backup). Retrying forever would just re-log the
        // same failure on every app start, so mark it done with no results.
        //
        // Critical: this must only ever *record presence* (asset_scan_entity),
        // never touch the real data tables. OcrMlSchema.writeOcrText and
        // AssetLabelRepository.replaceLabels both DELETE the existing
        // asset_fts/asset_label_entity rows for the asset before writing —
        // fine on the normal path (fresh results replace stale ones), but
        // destructive here: an asset re-enqueued after a prior partial failure
        // (e.g. label scan attempted but failed) may already have real
        // OCR/label data from a previous on-device pass or the PC importer,
        // and calling those methods with empty results would wipe it. So this
        // branch calls only the shared presence-marking primitive
        // (FaceMlSchema.markScanned), gated on remoteId != null (nothing
        // uploaded yet means there's no remote id to key a presence row on,
        // same as the normal per-kind path).
        if (!await imageFile.exists()) {
          _log.warning('Local file for $assetId no longer exists; marking ML processed with no results');
          // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4)
          // if (remoteId != null) {
          //   await FaceMlSchema.markScanned(_db, remoteId, 'face');
          //   await FaceMlSchema.markScanned(_db, remoteId, 'ocr');
          //   await FaceMlSchema.markScanned(_db, remoteId, 'label');
          // }
          _progressController.add(MlProgress(assetId: assetId, facesFound: 0, labelsFound: 0, ocrChars: 0));
          _log.info('ML drain: finished $assetId (file missing, no results)');
          await Future.delayed(yieldInterval);
          continue;
        }

        // Each kind shares the same outer shape — skip if already scanned or
        // if there's no remote id yet, otherwise run the kind-specific action
        // and record that a scan was attempted (found or not). Face's action
        // is a lot more involved than OCR/label's (crop upload, person
        // matching, sidecar upload), so it's kept as its own closure rather
        // than forced into a shared body — only the gate/skip shape is shared.
        try {
          await _runIfUnscanned('face', remoteId, (rid) async {
            final faces = await _faceDetector.detect(imageFile);
            await _embedder.ensureReady();
            for (final bbox in faces) {
              final personId = const Uuid().v4();
              Uint8List? cropBytes;
              try {
                cropBytes = await _cropFace(imageFile, bbox);
              } catch (e) {
                _log.warning('Face crop failed', e);
              }
              final faceId = await _faceRepo.insertFace(assetId: rid, normBoundingBox: bbox);
              if (_embedder.isAvailable && cropBytes != null) {
                final embedding = await _embedder.embed(cropBytes);
                final (assignedId, created) = await _faceRepo.assignOrCreatePerson(
                  faceId: faceId,
                  embedding: embedding,
                  remoteAssetId: rid,
                  personId: personId,
                );
                if (created) {
                  final cropKey = 'faces/$assignedId.jpg';
                  try {
                    await _s3.putObject('.thumbs/$cropKey', cropBytes, contentType: 'image/jpeg');
                    await _faceRepo.setPersonThumbnail(assignedId, cropKey);
                  } catch (e) {
                    _log.warning('Face crop upload failed for $assignedId', e);
                  }
                }
              } else {
                String? uploadedCropKey;
                if (cropBytes != null) {
                  final cropKey = 'faces/$personId.jpg';
                  try {
                    await _s3.putObject('.thumbs/$cropKey', cropBytes, contentType: 'image/jpeg');
                    uploadedCropKey = cropKey;
                  } catch (e) {
                    _log.warning('Face crop upload failed for $personId', e);
                  }
                }
                await _faceRepo.createPersonForFace(
                  faceId: faceId,
                  remoteAssetId: rid,
                  faceThumbnailKey: uploadedCropKey,
                  personId: personId,
                );
              }
            }
            if (_embedder.isAvailable && faces.isNotEmpty) {
              try {
                final sidecarFaces = await _faceRepo.getEmbeddingsForSidecar(rid);
                if (sidecarFaces.isNotEmpty) {
                  final gzipped = gzip.encode(utf8.encode(jsonEncode(sidecarFaces)));
                  await _s3.putObject('.faces/$rid.json.gz', gzipped, contentType: 'application/json');
                }
              } catch (e) {
                _log.warning('Face sidecar upload failed for $rid', e);
              }
            }
            await _faceRepo.markFaceProcessed(rid);
            facesFound = faces.length;
          });
          // If remoteId is null the photo isn't uploaded yet — _runIfUnscanned
          // skips entirely, so no scan row is recorded and the upload service
          // re-enqueues it after backup completes.
        } catch (e, st) {
          _log.warning('Face detection failed for $assetId', e, st);
        }

        try {
          await _runIfUnscanned('ocr', remoteId, (rid) async {
            freshOcrText = await _textRecognizer.recognize(imageFile);
            // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4)
            // await OcrMlSchema.writeOcrText(_db, assetId, freshOcrText!, remoteAssetId: rid);
            ocrChars = freshOcrText!.length;
          });
        } catch (e, st) {
          _log.warning('OCR failed for $assetId', e, st);
        }

        try {
          await _runIfUnscanned('label', remoteId, (rid) async {
            final mlLabels = await _imageLabeler.label(imageFile);
            final ocrText = freshOcrText ?? await _readOcrText(assetId);
            final docLabels = DocumentClassifier.classify(ocrText ?? '');
            final allLabels = [...mlLabels, ...docLabels];
            await _labelRepo.replaceLabels(allLabels, remoteAssetId: rid);
            labelsFound = allLabels.length;
            unawaited(_labelEmbedder.resolve(allLabels.map((l) => l.label)));
          });
        } catch (e, st) {
          _log.warning('Image labeling failed for $assetId', e, st);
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

  /// Crops the image to the face region (with padding) and encodes as JPEG.
  /// Returns null if decoding or encoding fails.
  Future<Uint8List?> _cropFace(File imageFile, ui.Rect normBbox) async {
    try {
      final bytes = await imageFile.readAsBytes();
      final full = await compute(img.decodeImage, bytes);
      if (full == null) return null;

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
  /// resolved [remoteId] yet (nothing uploaded to key a presence row on) or
  /// if a scan of [kind] has already been attempted for it, regardless of
  /// outcome. [action] receives the non-null remote id so callers don't need
  /// their own null check.
  Future<void> _runIfUnscanned(String kind, String? remoteId, Future<void> Function(String remoteId) action) async {
    if (remoteId == null) {
      return;
    }
    // TODO(unified-model): restored in Task 12 (tables land in Tasks 1/3/4)
    // if (await FaceMlSchema.isScanned(_db, remoteId, kind)) {
    //   return;
    // }
    // await action(remoteId);
    throw UnimplementedError('TODO(unified-model): restored in Task 12');
  }

  Future<String?> _readOcrText(String assetId) async {
    final rows = await _db
        .customSelect('SELECT ocr_text FROM local_asset_entity WHERE id = ?', variables: [Variable.withString(assetId)])
        .get();
    if (rows.isEmpty) return null;
    return rows.first.data['ocr_text'] as String?;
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
