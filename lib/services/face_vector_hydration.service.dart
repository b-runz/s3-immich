import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:minio_new/minio.dart';
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:immich_mobile/infrastructure/ml/person_clustering.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

/// Refills the local, never-uploaded `vectors.face_vectors` table from the
/// bucket's `.faces/{remote_key}.json.gz` sidecars after a restore, and
/// recomputes `vectors.cluster_centroids` from whatever has landed. See
/// `docs/superpowers/specs/2026-09-09-face-vector-hydration-design.md`.
///
/// Why this exists: `gallery_face` rows (box + `has_embedding` flag) travel
/// in `.meta/s3immich.db.gz`, but the 192-float vector per face lives only
/// on the phone. After a wipe the first pull brings in thousands of
/// `has_embedding = 1` rows and no vectors, so `PersonClustering.assignFace`
/// sees zero centroids and mints a new person for every face. This service
/// is the step that closes that gap.
///
/// Pacing mirrors `MlWorkerService`: strictly sequential (one `GET` in
/// flight), [batchSize] assets per selection, [yieldInterval] between items
/// so the shared Drift connection is never monopolised, centroids recomputed
/// once per touched person at the end of each batch. Idempotent and
/// resumable — a kill mid-sweep loses nothing; the next [kick] continues
/// from whatever is still missing.
class FaceVectorHydrationService {
  /// The app-wide instance, set in `main.dart` and in the background
  /// isolate's entrypoint — same precedent as `GallerySyncService.instance`.
  /// Dart statics are per-isolate, so each isolate registers its own.
  static FaceVectorHydrationService? instance;

  @visibleForTesting
  static const int batchSize = 25;

  @visibleForTesting
  static const Duration yieldInterval = Duration(milliseconds: 50);

  /// Circuit breaker. A run of proven-absent sidecars this long means the
  /// bucket or the credentials are more likely wrong than the library is, so
  /// the drain ends rather than clearing `has_embedding` across thousands of
  /// assets and pushing that snapshot to S3.
  @visibleForTesting
  static const int maxConsecutiveAbsences = 10;

  final DatabaseConnectionUser _db;
  final S3Service _s3;
  final VectorStore _vectors;
  final PersonClustering _clustering;
  final Logger _log = Logger('FaceVectorHydrationService');

  bool _running = false;

  /// Set by [stop], cleared by [kick]. Separate from [_running] so `stop()`
  /// cannot make `isRunning` false — and so a `kick()` racing the tail of a
  /// stopping drain cannot start a second one.
  bool _stopRequested = false;

  /// Checksums the selection query would return forever (undecodable
  /// sidecar, sidecar omitting a claimed face id). Held for the
  /// lifetime of the process only — a restart retries them, which is cheap
  /// and correct if the bucket has been repaired since. Nothing is written
  /// to the database for them.
  final Set<String> _skipped = {};

  /// Absences in a row within the current drain, reset by every sidecar that
  /// decodes. Drives [maxConsecutiveAbsences].
  int _consecutiveAbsences = 0;

  FaceVectorHydrationService(this._db, this._s3, {PersonClustering? clustering})
    : _vectors = VectorStore(_db),
      _clustering = clustering ?? PersonClustering(_db);

  /// Whether a drain is in progress — true until the drain has actually
  /// exited, including after a [stop] the drain has not yet noticed.
  /// `MlWorkerService` reads this to defer the face kind of a scan until
  /// hydration has finished.
  bool get isRunning => _running;

  /// Starts a drain unless one is already running. Non-blocking.
  void kick() {
    if (_running) {
      return;
    }
    _running = true;
    _stopRequested = false;
    unawaited(_drain());
  }

  /// Asks the drain to end after the item in flight. Deliberately does not
  /// clear `_running`: only `_drain`'s `finally` does, so a `kick()` between
  /// this call and the drain's exit cannot start a second, overlapping drain.
  void stop() {
    _stopRequested = true;
  }

  /// Completes once no drain is running. Same 100 ms poll as
  /// `MlWorkerService.awaitIdle`, for tests and for the background worker's
  /// bounded teardown.
  Future<void> awaitIdle() async {
    while (_running) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> _drain() async {
    try {
      _log.info('Face vector hydration: drain started');
      _consecutiveAbsences = 0;

      final missing = await _vectors.countAssetsMissingVectors();
      _log.info('Face vector hydration: $missing asset(s) missing vectors');
      // Faces flagged embedded whose sidecar upload failed after assignFace
      // set the flag. The selection query excludes them, so this count is the
      // only report of them; once per drain, not once per row.
      final keyless = await _vectors.countAssetsWithoutSidecarKey();
      if (keyless != 0) {
        _log.warning(
          'Face vector hydration: $keyless asset(s) have embedded faces but no face_sidecar_key; '
          'they cannot be hydrated',
        );
      }

      var batches = 0;
      while (!_stopRequested) {
        final batch = await _selectBatch();
        if (batch.isEmpty) {
          break;
        }
        batches++;
        _log.info('Face vector hydration: batch $batches, ${batch.length} asset(s) missing vectors');
        final keepGoing = await _processBatch(batch);
        if (!keepGoing) {
          break;
        }
      }
    } catch (e, st) {
      _log.warning('Face vector hydration: drain aborted by an unexpected error', e, st);
    } finally {
      _running = false;
      _log.info('Face vector hydration: drain finished');
    }
  }

  /// One selection, over-fetched by the skip count so the skipped rows the
  /// query cannot know about do not crowd out real work, then filtered.
  Future<List<(String checksum, String faceSidecarKey)>> _selectBatch() async {
    final rows = await _vectors.assetsMissingVectors(batchSize + _skipped.length);
    return rows.where((r) => !_skipped.contains(r.$1)).take(batchSize).toList();
  }

  /// Returns `false` when the drain must end (a non-absence S3 failure, a
  /// [stop] mid-batch, or [maxConsecutiveAbsences] absences in a row).
  /// Centroids for every person touched so far in this
  /// batch are recomputed on every exit path, so a sweep cut short still
  /// leaves a better match target than none.
  Future<bool> _processBatch(List<(String checksum, String faceSidecarKey)> batch) async {
    final touchedPersons = <String>{};
    var keepGoing = true;
    try {
      for (final (checksum, sidecarKey) in batch) {
        if (_stopRequested) {
          keepGoing = false;
          break;
        }
        final outcome = await _hydrateAsset(checksum, sidecarKey, touchedPersons);
        if (outcome == _AssetOutcome.endDrain) {
          keepGoing = false;
          break;
        }
        if (outcome == _AssetOutcome.absent) {
          _consecutiveAbsences++;
          if (_consecutiveAbsences >= maxConsecutiveAbsences) {
            _log.severe(
              'Face vector hydration: $maxConsecutiveAbsences consecutive absent sidecars; '
              'ending this drain in case the bucket or credentials are wrong',
            );
            keepGoing = false;
            break;
          }
        } else if (outcome == _AssetOutcome.next) {
          _consecutiveAbsences = 0;
        }
        // Only pace behind work that actually hit the network; a skip costs
        // nothing to yield for and would just slow the batch down.
        if (outcome == _AssetOutcome.next || outcome == _AssetOutcome.absent) {
          await Future<void>.delayed(yieldInterval);
        }
      }
    } finally {
      for (final personId in touchedPersons) {
        try {
          await _clustering.recomputeCentroid(personId);
        } catch (e, st) {
          _log.warning('Face vector hydration: centroid recompute failed for $personId', e, st);
        }
      }
      if (touchedPersons.isNotEmpty) {
        _log.info('Face vector hydration: recomputed ${touchedPersons.length} centroid(s)');
      }
    }
    return keepGoing;
  }

  Future<_AssetOutcome> _hydrateAsset(String checksum, String sidecarKey, Set<String> touchedPersons) async {
    List<int>? bytes;
    try {
      bytes = await _s3.getObject(sidecarKey);
    } on MinioS3Error catch (e, st) {
      if (_isObjectAbsent(e)) {
        bytes = null;
      } else {
        _log.warning('Face vector hydration: fetching $sidecarKey failed; ending this drain', e, st);
        return _AssetOutcome.endDrain;
      }
    } catch (e, st) {
      _log.warning('Face vector hydration: fetching $sidecarKey failed; ending this drain', e, st);
      return _AssetOutcome.endDrain;
    }

    if (bytes == null) {
      await _markAbsent(checksum, sidecarKey);
      return _AssetOutcome.absent;
    }

    Map<String, Float32List> sidecar;
    try {
      sidecar = _decodeSidecar(bytes);
    } catch (e) {
      _skip(checksum, 'sidecar $sidecarKey could not be decoded: $e');
      return _AssetOutcome.skipped;
    }

    final claimed = await _db
        .customSelect(
          'SELECT face_id, person_id FROM gallery_face WHERE checksum = ? AND has_embedding = 1',
          variables: [Variable.withString(checksum)],
        )
        .get();

    // Check the whole asset before writing any of it: if the sidecar omits a
    // face the row claims is embedded, the two writers disagree and the asset
    // is left exactly as it was — no vector, no centroid, no flag change.
    final missing = claimed.map((r) => r.read<String>('face_id')).where((id) => !sidecar.containsKey(id)).toList();
    if (missing.isNotEmpty) {
      _skip(checksum, 'sidecar $sidecarKey omits ${missing.length} face id(s) the row claims are embedded');
      return _AssetOutcome.skipped;
    }

    for (final row in claimed) {
      final faceId = row.read<String>('face_id');
      await _vectors.putFaceEmbedding(faceId, sidecar[faceId]!);
      final personId = row.read<String>('person_id');
      if (personId.isNotEmpty) {
        touchedPersons.add(personId);
      }
    }
    return _AssetOutcome.next;
  }

  /// The bucket has shown `has_embedding = 1` to be false for every face on
  /// this asset that does not already have a local vector: correct the flag on
  /// those, so the asset is never re-selected, and let the correction ride the
  /// next bundled push. Faces keep their person and box; they are not
  /// rescanned (`face_scanned_at_ms` is already set).
  Future<void> _markAbsent(String checksum, String sidecarKey) async {
    _log.warning('Face vector hydration: $sidecarKey is absent from the bucket; clearing has_embedding for $checksum');
    // A face that already has a local vector is not disproven by the sidecar
    // being gone — the vector is the thing the flag claims exists.
    await _db.customStatement(
      'UPDATE gallery_face SET has_embedding = 0 WHERE checksum = ? '
      'AND NOT EXISTS (SELECT 1 FROM vectors.face_vectors v WHERE v.face_id = gallery_face.face_id)',
      [checksum],
    );
    await GallerySyncService.instance?.markDirty();
  }

  /// Only a bare 404 or `NoSuchKey` proves *this object* is absent. `NoSuchBucket`
  /// and every 403 (`AccessDenied`, `InvalidAccessKeyId`, `SignatureDoesNotMatch`)
  /// describe the bucket or the credentials, not the object — treating them as
  /// absence would clear `has_embedding` across the whole library on a stale key
  /// and push that snapshot to S3. Deliberately narrower than
  /// `S3Service.tryGetObject` and `GallerySyncService.handleFetchFailure`.
  static bool _isObjectAbsent(MinioS3Error e) {
    final status = e.response?.statusCode;
    final code = e.error?.code;
    if (code == 'NoSuchBucket') {
      return false;
    }
    return status == 404 || code == 'NoSuchKey';
  }

  void _skip(String checksum, String reason) {
    if (_skipped.add(checksum)) {
      _log.warning('Face vector hydration: skipping $checksum for this process: $reason');
    }
  }

  /// Inverse of `MlWorkerService._uploadFaceSidecar`'s encoding: gzip →
  /// UTF-8 → JSON list of `{"faceId", "embedding": [floats]}`. Throws on any
  /// shape it does not recognise; the caller turns that into a skip.
  static Map<String, Float32List> _decodeSidecar(List<int> bytes) {
    final decoded = jsonDecode(utf8.decode(gzip.decode(bytes)));
    if (decoded is! List) {
      throw const FormatException('sidecar root is not a list');
    }
    final result = <String, Float32List>{};
    for (final entry in decoded) {
      if (entry is! Map) {
        throw const FormatException('sidecar entry is not an object');
      }
      final faceId = entry['faceId'];
      final embedding = entry['embedding'];
      if (faceId is! String || embedding is! List) {
        throw const FormatException('sidecar entry lacks faceId/embedding');
      }
      result[faceId] = Float32List.fromList(embedding.map((v) => (v as num).toDouble()).toList());
    }
    return result;
  }
}

enum _AssetOutcome { next, absent, skipped, endDrain }
