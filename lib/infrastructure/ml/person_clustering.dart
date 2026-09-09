import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:uuid/uuid.dart';

/// Incremental face-to-person clustering. See the spec's "Person ids are
/// stable — required, not optional" section
/// (`docs/superpowers/specs/2026-09-03-unified-asset-model-design.md`).
///
/// A `person_id` is minted once and never regenerated: each face is compared
/// against existing person centroids and joins the best match above
/// [cohesionThreshold], or mints a brand-new person when nothing is close
/// enough. `person.is_confirmed` makes an existing face's assignment sticky
/// — once a person is confirmed, later runs may add faces to it but must
/// never move a face already assigned to it, no matter how the embedding
/// compares to other centroids.
class PersonClustering {
  final DatabaseConnectionUser _db;
  final double cohesionThreshold;
  late final VectorStore _vectors;

  PersonClustering(this._db, {this.cohesionThreshold = 0.62}) {
    _vectors = VectorStore(_db);
  }

  Future<String> assignFace(String faceId, Float32List embedding) async {
    final faceRows = await _db.customSelect(
      'SELECT person_id FROM gallery_face WHERE face_id = ?',
      variables: [Variable.withString(faceId)],
    ).get();

    final currentPersonId = faceRows.isEmpty ? '' : faceRows.first.read<String>('person_id');

    if (currentPersonId.isNotEmpty) {
      final personRows = await _db.customSelect(
        'SELECT is_confirmed FROM person WHERE person_id = ?',
        variables: [Variable.withString(currentPersonId)],
      ).get();
      final isConfirmed = personRows.isNotEmpty && personRows.first.read<bool>('is_confirmed');

      if (isConfirmed) {
        // Sticky: an already-assigned, confirmed person's faces are never
        // moved. Return immediately — no recomputation, no centroid update.
        return currentPersonId;
      }
    }

    // Store the raw embedding regardless of where it ends up assigned.
    await _vectors.putFaceEmbedding(faceId, embedding);

    // Candidate persons come from whichever person_ids have a stored
    // centroid in vectors.cluster_centroids, rather than the `person` table
    // directly: that is the table this method actually compares against,
    // it lives in the same attached database as the embeddings it is about
    // to dot-product, and it sidesteps having to reason about a person row
    // that exists without a centroid yet (there shouldn't be one, but this
    // way the query can't be tripped up by it).
    final centroidRows = await _db.customSelect('SELECT person_id, embedding FROM vectors.cluster_centroids').get();

    String? bestPersonId;
    var bestScore = double.negativeInfinity;
    for (final row in centroidRows) {
      final personId = row.read<String>('person_id');
      final bytes = row.read<Uint8List>('embedding');
      final aligned = Uint8List.fromList(bytes);
      final centroid = aligned.buffer.asFloat32List();
      final score = _dot(embedding, centroid);
      if (score > bestScore) {
        bestScore = score;
        bestPersonId = personId;
      }
    }

    String winningPersonId;
    if (bestPersonId != null && bestScore >= cohesionThreshold) {
      winningPersonId = bestPersonId;
    } else {
      winningPersonId = const Uuid().v4();
      await _db.customStatement(
        "INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES (?, '', '', 0)",
        [winningPersonId],
      );
      // A single member's centroid is just its own (already unit-length)
      // embedding — no averaging needed.
      await _vectors.putClusterCentroid(winningPersonId, embedding);
    }

    await _db.customStatement(
      'UPDATE gallery_face SET person_id = ?, has_embedding = 1 WHERE face_id = ?',
      [winningPersonId, faceId],
    );

    // For an existing person that just gained a member, recompute the
    // centroid from every member's embedding rather than folding the new
    // one in incrementally — see Task 11's ambiguity resolution #2.
    if (bestPersonId != null && winningPersonId == bestPersonId) {
      await recomputeCentroid(winningPersonId);
    }

    return winningPersonId;
  }

  /// Rewrites [personId]'s row in `vectors.cluster_centroids` as the
  /// L2-normalised mean of every member face's stored vector, skipping
  /// members whose vector has not landed yet. Public because face-vector
  /// hydration (`FaceVectorHydrationService`) recomputes centroids batch by
  /// batch with exactly this definition — one meaning of "centroid" for both
  /// live clustering and a restore. A person with no member vectors is left
  /// without a centroid rather than given a zero vector.
  Future<void> recomputeCentroid(String personId) async {
    final memberRows = await _db.customSelect(
      'SELECT face_id FROM gallery_face WHERE person_id = ?',
      variables: [Variable.withString(personId)],
    ).get();

    final memberIds = memberRows.map((r) => r.read<String>('face_id')).toList();
    if (memberIds.isEmpty) {
      return;
    }

    Float32List? sum;
    var count = 0;
    for (final faceId in memberIds) {
      final embedding = await _vectors.faceEmbedding(faceId);
      if (embedding.isEmpty) {
        continue;
      }
      sum ??= Float32List(embedding.length);
      for (var i = 0; i < embedding.length; i++) {
        sum[i] += embedding[i];
      }
      count++;
    }

    if (sum == null || count == 0) {
      return;
    }

    for (var i = 0; i < sum.length; i++) {
      sum[i] /= count;
    }

    final norm = sqrt(sum.fold<double>(0, (acc, v) => acc + v * v));
    if (norm > 0) {
      for (var i = 0; i < sum.length; i++) {
        sum[i] /= norm;
      }
    }

    await _vectors.putClusterCentroid(personId, sum);
  }

  double _dot(Float32List a, Float32List b) {
    var sum = 0.0;
    final length = min(a.length, b.length);
    for (var i = 0; i < length; i++) {
      sum += a[i] * b[i];
    }
    return sum;
  }
}
