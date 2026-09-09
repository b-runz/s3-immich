# Face-Vector Hydration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** After a restore, a phone paces its way through every `.faces/*.json.gz` sidecar the bucket holds for faces it knows about, fills the local `vectors.face_vectors` table, and recomputes a centroid for every touched person, so new faces of seeded people join those people instead of minting duplicates.

**Architecture:** A new `FaceVectorHydrationService` (`lib/services/face_vector_hydration.service.dart`) owns a sequential, batched drain (25 assets per batch, one `GET` in flight, 50 ms yield between items) built on `VectorStore.assetsMissingVectors(limit)` and `PersonClustering.recomputeCentroid(personId)`. It is kicked from `GallerySyncService._pull()` on a `unioned` outcome, from `main.dart` at startup, and from the background isolate after its pull. `MlWorkerService` defers the face kind of a scan while a drain is running. The background isolate additionally gains the `attachVectors` call it has always been missing.

**Tech Stack:** Dart/Flutter, Drift (`DatabaseConnectionUser`, raw SQL via `customSelect`/`customStatement`), `minio_new` (`MinioS3Error`, `MinioResponse`), `logging`, `flutter_test` + `mocktail`.

**Spec:** `docs/superpowers/specs/2026-09-09-face-vector-hydration-design.md`

## Global Constraints

- `batchSize = 25` assets per selection; `yieldInterval = Duration(milliseconds: 50)` between items (the ML worker's constant). Strictly one S3 `GET` in flight at a time.
- Sidecar format is unchanged: gzipped JSON `[{"faceId": "...", "embedding": [floats]}]` at `gallery_asset.face_sidecar_key`. The key is always read off the row, never derived from `remote_key`.
- Selection query is per asset, newest first: `ORDER BY a.sort_time_utc_ms DESC LIMIT ?`.
- Failure semantics: 404 family and 403 → `UPDATE gallery_face SET has_embedding = 0 WHERE checksum = ?` plus `GallerySyncService.instance?.markDirty()`. Any other S3 throw → log at `warning`, end the drain, touch nothing. Decode failures, `face_sidecar_key = ''`, and a sidecar omitting a claimed face id → in-memory `_skipped` set, logged once at `warning`, nothing written to the database.
- Centroids are recomputed on the phone only, once per distinct touched person at the end of each batch, via the same `recomputeCentroid` that `assignFace` uses. Never read from S3 or the remote database.
- `kick()` is non-blocking and idempotent; `stop()` clears the running flag and the drain exits after the item in flight; `isRunning` and `awaitIdle()` (100 ms poll) mirror `MlWorkerService`.
- The hydration service is not folded into `GallerySyncService` or `MlWorkerService`.
- `is_confirmed` plays no part in hydration.
- Non-goals (do not implement): re-clustering, sidecar format changes, per-person lazy fetch, restoring centroids from S3, auto-merging people, rescanning absent-sidecar faces, any progress UI.
- No `git fetch`/`pull`/`push` to origin from this machine (no SSH key). Commit locally only.
- Never run two `flutter test` invocations concurrently (Windows `sqlite3.dll` contention).
- `flutter analyze` must be clean after every task (`unawaited_futures` is a warning in this repo: wrap fire-and-forget futures in `unawaited(...)`).

---

### Task 1: `VectorStore.assetsMissingVectors(limit)`

**Files:**
- Modify: `lib/infrastructure/db/vector_store.dart` (add a method directly below `missingFaceIds`, around line 76)
- Test: `test/infrastructure/db/vector_store_test.dart`

**Interfaces:**
- Consumes: the existing `vectors.face_vectors` table and `gallery_face`/`gallery_asset` schema.
- Produces: `Future<List<(String checksum, String faceSidecarKey)>> assetsMissingVectors(int limit)` on `VectorStore`. Consumed by Task 3.

- [ ] **Step 1: Write the failing tests**

Add a new group to `test/infrastructure/db/vector_store_test.dart`, after the `missingFaceIds` group. The file already has `insertAsset(checksum)` and `insertFace(...)` helpers; add an `insertAssetWithKey` helper next to `insertAsset` because the existing one cannot set `face_sidecar_key` or `sort_time_utc_ms`:

```dart
  Future<void> insertAssetWithKey(String checksum, {required String faceSidecarKey, int sortTimeUtcMs = 0}) async {
    await db
        .into(db.galleryAssetEntity)
        .insert(
          GalleryAssetEntityCompanion.insert(
            checksum: Value(checksum),
            faceSidecarKey: Value(faceSidecarKey),
            sortTimeUtcMs: Value(sortTimeUtcMs),
          ),
        );
  }
```

Then the group:

```dart
  group('assetsMissingVectors', () {
    test('returns one (checksum, face_sidecar_key) pair per asset with an embedded face lacking a vector', () async {
      await insertAssetWithKey('c-missing', faceSidecarKey: '.faces/a.json.gz');
      await insertFace(faceId: 'f1', checksum: 'c-missing', hasEmbedding: true);
      await insertFace(faceId: 'f2', checksum: 'c-missing', hasEmbedding: true);

      await insertAssetWithKey('c-complete', faceSidecarKey: '.faces/b.json.gz');
      await insertFace(faceId: 'f3', checksum: 'c-complete', hasEmbedding: true);
      await store.putFaceEmbedding('f3', Float32List.fromList([1, 2, 3]));

      await insertAssetWithKey('c-unflagged', faceSidecarKey: '.faces/c.json.gz');
      await insertFace(faceId: 'f4', checksum: 'c-unflagged', hasEmbedding: false);

      final rows = await store.assetsMissingVectors(10);

      // Two missing faces on one asset still yield exactly one row for it.
      expect(rows, [('c-missing', '.faces/a.json.gz')]);
    });

    test('orders newest sort_time_utc_ms first and honours the limit', () async {
      await insertAssetWithKey('old', faceSidecarKey: '.faces/old.json.gz', sortTimeUtcMs: 1000);
      await insertFace(faceId: 'f-old', checksum: 'old', hasEmbedding: true);
      await insertAssetWithKey('mid', faceSidecarKey: '.faces/mid.json.gz', sortTimeUtcMs: 2000);
      await insertFace(faceId: 'f-mid', checksum: 'mid', hasEmbedding: true);
      await insertAssetWithKey('new', faceSidecarKey: '.faces/new.json.gz', sortTimeUtcMs: 3000);
      await insertFace(faceId: 'f-new', checksum: 'new', hasEmbedding: true);

      final rows = await store.assetsMissingVectors(2);

      expect(rows.map((r) => r.$1).toList(), ['new', 'mid']);
    });

    test('an asset with an empty face_sidecar_key is still returned — the caller decides what to do with it', () async {
      await insertAssetWithKey('no-key', faceSidecarKey: '');
      await insertFace(faceId: 'f-nokey', checksum: 'no-key', hasEmbedding: true);

      final rows = await store.assetsMissingVectors(10);

      expect(rows, [('no-key', '')]);
    });
  });
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/infrastructure/db/vector_store_test.dart`
Expected: FAIL to compile — `assetsMissingVectors` is not defined on `VectorStore`.

- [ ] **Step 3: Add the method**

In `lib/infrastructure/db/vector_store.dart`, directly below `missingFaceIds`:

```dart
  /// The per-asset selection the hydration drain works from: every
  /// `gallery_asset` with at least one `gallery_face` flagged
  /// `has_embedding = 1` that has no row in `vectors.face_vectors`, newest
  /// first, one row per asset regardless of how many faces are missing.
  /// Returns the row's own `face_sidecar_key` (possibly `''`) rather than
  /// deriving it from `remote_key`: both writers stamp the column only once
  /// the object is actually in the bucket, so the column is the truth about
  /// what exists. See
  /// `docs/superpowers/specs/2026-09-09-face-vector-hydration-design.md`,
  /// section 2.
  Future<List<(String checksum, String faceSidecarKey)>> assetsMissingVectors(int limit) async {
    final rows = await _db.customSelect(
      '''
      SELECT a.checksum AS checksum, a.face_sidecar_key AS face_sidecar_key
        FROM gallery_asset a
       WHERE EXISTS (
               SELECT 1 FROM gallery_face f
                WHERE f.checksum = a.checksum
                  AND f.has_embedding = 1
                  AND NOT EXISTS (SELECT 1 FROM vectors.face_vectors v WHERE v.face_id = f.face_id))
       ORDER BY a.sort_time_utc_ms DESC
       LIMIT ?
      ''',
      variables: [Variable.withInt(limit)],
    ).get();
    return rows.map((r) => (r.read<String>('checksum'), r.read<String>('face_sidecar_key'))).toList();
  }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/infrastructure/db/vector_store_test.dart`
Expected: PASS, all groups.

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/db/vector_store.dart test/infrastructure/db/vector_store_test.dart
git commit -m "feat(db): VectorStore.assetsMissingVectors selects assets whose embedded faces lack vectors

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 2: Make `PersonClustering.recomputeCentroid` public

**Files:**
- Modify: `lib/infrastructure/ml/person_clustering.dart` (rename `_recomputeCentroid` → `recomputeCentroid`, lines ~101 and ~107)
- Test: `test/infrastructure/ml/person_clustering_test.dart`

**Interfaces:**
- Consumes: nothing new.
- Produces: `Future<void> recomputeCentroid(String personId)` on `PersonClustering`. Body unchanged: mean of every member face's stored vector, skipping members with no vector, L2-normalised, written via `VectorStore.putClusterCentroid`. Consumed by Task 3.

- [ ] **Step 1: Write the failing tests**

Add to `test/infrastructure/ml/person_clustering_test.dart`, at the end of `main()` before its closing brace. The file already defines `_unit(...)`, `insertAsset`, `insertFaceRow`, `vectors`, `clustering`:

```dart
  group('recomputeCentroid', () {
    test('writes the L2-normalised mean of every member vector', () async {
      await insertAsset('c1');
      await insertAsset('c2');
      await db.customStatement("INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES ('p1', '', '', 0)");
      await insertFaceRow('face-1', 'c1', personId: 'p1');
      await insertFaceRow('face-2', 'c2', personId: 'p1');
      await vectors.putFaceEmbedding('face-1', _unit([1, 0, 0, 0]));
      await vectors.putFaceEmbedding('face-2', _unit([0, 1, 0, 0]));

      await clustering.recomputeCentroid('p1');

      final centroid = await vectors.clusterCentroid('p1');
      final expected = _unit([0.5, 0.5, 0, 0]);
      expect(centroid.length, 4);
      for (var i = 0; i < 4; i++) {
        expect(centroid[i], closeTo(expected[i], 1e-6));
      }
    });

    test('skips members with no stored vector yet and averages the rest', () async {
      await insertAsset('c1');
      await insertAsset('c2');
      await db.customStatement("INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES ('p2', '', '', 0)");
      await insertFaceRow('face-has', 'c1', personId: 'p2');
      await insertFaceRow('face-missing', 'c2', personId: 'p2');
      await vectors.putFaceEmbedding('face-has', _unit([0, 0, 1, 0]));

      await clustering.recomputeCentroid('p2');

      final centroid = await vectors.clusterCentroid('p2');
      expect(centroid, equals(_unit([0, 0, 1, 0])));
    });

    test('a person with no member vectors at all leaves no centroid behind', () async {
      await insertAsset('c1');
      await db.customStatement("INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES ('p3', '', '', 0)");
      await insertFaceRow('face-none', 'c1', personId: 'p3');

      await clustering.recomputeCentroid('p3');

      expect(await vectors.clusterCentroid('p3'), isEmpty);
    });
  });
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/infrastructure/ml/person_clustering_test.dart`
Expected: FAIL to compile — `recomputeCentroid` is not defined (only the private `_recomputeCentroid` exists).

- [ ] **Step 3: Rename the method**

In `lib/infrastructure/ml/person_clustering.dart`:

Replace the call inside `assignFace`:

```dart
    if (bestPersonId != null && winningPersonId == bestPersonId) {
      await _recomputeCentroid(winningPersonId);
    }
```

with:

```dart
    if (bestPersonId != null && winningPersonId == bestPersonId) {
      await recomputeCentroid(winningPersonId);
    }
```

Replace the definition line `Future<void> _recomputeCentroid(String personId) async {` and give it a doc comment:

```dart
  /// Rewrites [personId]'s row in `vectors.cluster_centroids` as the
  /// L2-normalised mean of every member face's stored vector, skipping
  /// members whose vector has not landed yet. Public because face-vector
  /// hydration (`FaceVectorHydrationService`) recomputes centroids batch by
  /// batch with exactly this definition — one meaning of "centroid" for both
  /// live clustering and a restore. A person with no member vectors is left
  /// without a centroid rather than given a zero vector.
  Future<void> recomputeCentroid(String personId) async {
```

The body is unchanged.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/infrastructure/ml/person_clustering_test.dart`
Expected: PASS, including the existing `assignFace` tests.

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/ml/person_clustering.dart test/infrastructure/ml/person_clustering_test.dart
git commit -m "refactor(ml): expose PersonClustering.recomputeCentroid for hydration

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 3: `FaceVectorHydrationService` — happy path, batching, idempotence

**Files:**
- Create: `lib/services/face_vector_hydration.service.dart`
- Test: `test/services/face_vector_hydration_service_test.dart`

**Interfaces:**
- Consumes: `VectorStore.assetsMissingVectors(int limit)` (Task 1), `VectorStore.putFaceEmbedding(String, Float32List)`, `PersonClustering.recomputeCentroid(String personId)` (Task 2), `S3Service.tryGetObject(String key) → Future<List<int>?>`, `GallerySyncService.instance?.markDirty()`.
- Produces:
  - `class FaceVectorHydrationService` with `static FaceVectorHydrationService? instance;`
  - constructor `FaceVectorHydrationService(DatabaseConnectionUser db, S3Service s3, {PersonClustering? clustering})` (the optional `clustering` exists so a test can inject a spy).
  - `static const int batchSize = 25;` and `static const Duration yieldInterval = Duration(milliseconds: 50);` (both `@visibleForTesting`).
  - `void kick()`, `void stop()`, `bool get isRunning`, `Future<void> awaitIdle()`.
  - Consumed by Tasks 4, 5, 6, 7.

The full service, including the failure branches, is written here; Task 4 adds the tests that pin down the failure semantics and adjusts the code if any of them expose a defect. This keeps one coherent class instead of a rewrite between tasks.

- [ ] **Step 1: Write the failing tests**

Create `test/services/face_vector_hydration_service_test.dart`:

```dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:minio_new/minio.dart';
import 'package:minio_new/src/minio_client.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:immich_mobile/infrastructure/ml/person_clustering.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

class MockS3Service extends Mock implements S3Service {}

class MockGallerySyncService extends Mock implements GallerySyncService {}

/// Records every `recomputeCentroid` call and then performs it for real, so
/// the batch tests can count recomputes without losing the centroid itself.
class SpyPersonClustering extends PersonClustering {
  final List<String> recomputed = [];

  SpyPersonClustering(DatabaseConnectionUser db) : super(db);

  @override
  Future<void> recomputeCentroid(String personId) {
    recomputed.add(personId);
    return super.recomputeCentroid(personId);
  }
}

/// L2-normalises into a unit-length [Float32List] — same helper shape as
/// `person_clustering_test.dart`.
Float32List _unit(List<double> values) {
  final norm = sqrt(values.fold<double>(0, (sum, v) => sum + v * v));
  return Float32List.fromList(values.map((v) => v / norm).toList());
}

/// Builds a sidecar exactly the way `MlWorkerService._uploadFaceSidecar`
/// does: gzipped JSON `[{"faceId": ..., "embedding": [floats]}]`.
List<int> _sidecar(Map<String, Float32List> faces) {
  final json = faces.entries.map((e) => {'faceId': e.key, 'embedding': e.value.toList()}).toList();
  return gzip.encode(utf8.encode(jsonEncode(json)));
}

void main() {
  late Drift db;
  late VectorStore vectors;
  late SpyPersonClustering clustering;
  late MockS3Service s3;
  late MockGallerySyncService sync;
  late FaceVectorHydrationService sut;
  late List<LogRecord> records;
  StreamSubscription<LogRecord>? logSub;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    vectors = VectorStore(db);
    await vectors.attachVectors();
    clustering = SpyPersonClustering(db);
    s3 = MockS3Service();
    sync = MockGallerySyncService();
    when(() => sync.markDirty()).thenAnswer((_) async {});
    GallerySyncService.instance = sync;
    sut = FaceVectorHydrationService(db, s3, clustering: clustering);

    records = [];
    logSub = Logger('FaceVectorHydrationService').onRecord.listen(records.add);
  });

  tearDown(() async {
    sut.stop();
    await sut.awaitIdle();
    GallerySyncService.instance = null;
    await logSub?.cancel();
    await db.close();
  });

  Future<void> insertAsset(String checksum, {String sidecarKey = '', int sortTime = 0}) => AssetWriter(
    db,
  ).upsertAsset(GalleryAssetDraft(checksum: checksum, faceSidecarKey: sidecarKey, sortTimeUtcMs: sortTime));

  Future<void> insertPerson(String personId) => db.customStatement(
    "INSERT INTO person (person_id, name, cover_face_id, is_confirmed) VALUES (?, '', '', 0)",
    [personId],
  );

  Future<void> insertFace(String faceId, String checksum, {String personId = '', bool hasEmbedding = true}) => db
      .into(db.galleryFaceEntity)
      .insert(
        GalleryFaceEntityCompanion.insert(
          faceId: faceId,
          checksum: checksum,
          personId: Value(personId),
          hasEmbedding: Value(hasEmbedding),
        ),
      );

  Future<bool> hasEmbeddingFlag(String faceId) async {
    final rows = await db
        .customSelect('SELECT has_embedding FROM gallery_face WHERE face_id = ?', variables: [Variable.withString(faceId)])
        .get();
    return rows.single.read<bool>('has_embedding');
  }

  List<String> warnings() => records.where((r) => r.level == Level.WARNING).map((r) => r.message).toList();

  Future<void> run() async {
    sut.kick();
    await sut.awaitIdle();
  }

  group('happy path', () {
    test('vectors land for every embedded face across assets, byte-equal to the sidecar', () async {
      final v1 = _unit([1, 0, 0, 0]);
      final v2 = _unit([0, 1, 0, 0]);
      final v3 = _unit([0, 0, 1, 0]);
      await insertPerson('p1');
      await insertAsset('a', sidecarKey: '.faces/a.json.gz', sortTime: 2);
      await insertAsset('b', sidecarKey: '.faces/b.json.gz', sortTime: 1);
      await insertFace('f1', 'a', personId: 'p1');
      await insertFace('f2', 'a', personId: 'p1');
      await insertFace('f3', 'b', personId: 'p1');
      when(() => s3.tryGetObject('.faces/a.json.gz')).thenAnswer((_) async => _sidecar({'f1': v1, 'f2': v2}));
      when(() => s3.tryGetObject('.faces/b.json.gz')).thenAnswer((_) async => _sidecar({'f3': v3}));

      await run();

      expect(await vectors.faceEmbedding('f1'), equals(v1));
      expect(await vectors.faceEmbedding('f2'), equals(v2));
      expect(await vectors.faceEmbedding('f3'), equals(v3));
      expect(await vectors.assetsMissingVectors(10), isEmpty);
      expect(sut.isRunning, isFalse);
    });

    test('centroid is the normalised mean of the hydrated members', () async {
      await insertPerson('p1');
      await insertAsset('a', sidecarKey: '.faces/a.json.gz');
      await insertAsset('b', sidecarKey: '.faces/b.json.gz');
      await insertFace('f1', 'a', personId: 'p1');
      await insertFace('f2', 'b', personId: 'p1');
      when(() => s3.tryGetObject('.faces/a.json.gz')).thenAnswer((_) async => _sidecar({'f1': _unit([1, 0, 0, 0])}));
      when(() => s3.tryGetObject('.faces/b.json.gz')).thenAnswer((_) async => _sidecar({'f2': _unit([0, 1, 0, 0])}));

      await run();

      final centroid = await vectors.clusterCentroid('p1');
      final expected = _unit([0.5, 0.5, 0, 0]);
      expect(centroid.length, 4);
      for (var i = 0; i < 4; i++) {
        expect(centroid[i], closeTo(expected[i], 1e-6));
      }
    });

    test('a person with one hydrated and one still-missing member gets the mean of the one that landed', () async {
      await insertPerson('p1');
      await insertAsset('a', sidecarKey: '.faces/a.json.gz');
      await insertAsset('b', sidecarKey: '.faces/b.json.gz');
      await insertFace('f1', 'a', personId: 'p1');
      await insertFace('f2', 'b', personId: 'p1');
      final v1 = _unit([1, 0, 0, 0]);
      when(() => s3.tryGetObject('.faces/a.json.gz')).thenAnswer((_) async => _sidecar({'f1': v1}));
      // b's sidecar omits f2: f2 stays missing (and b goes to the skip set — Task 4).
      when(() => s3.tryGetObject('.faces/b.json.gz')).thenAnswer((_) async => _sidecar({}));

      await run();

      expect(await vectors.clusterCentroid('p1'), equals(v1));
    });

    test('with nothing missing, kick() makes no S3 call and finishes', () async {
      await insertAsset('a', sidecarKey: '.faces/a.json.gz');
      await insertFace('f1', 'a');
      await vectors.putFaceEmbedding('f1', _unit([1, 0, 0, 0]));

      await run();

      verifyNever(() => s3.tryGetObject(any()));
      expect(sut.isRunning, isFalse);
    });

    test('kick() while a drain is running is a no-op, and stop() ends the drain', () async {
      await insertPerson('p1');
      var fetches = 0;
      for (var i = 0; i < 5; i++) {
        await insertAsset('a$i', sidecarKey: '.faces/a$i.json.gz', sortTime: i);
        await insertFace('f$i', 'a$i', personId: 'p1');
        when(() => s3.tryGetObject('.faces/a$i.json.gz')).thenAnswer((_) async {
          fetches++;
          return _sidecar({'f$i': _unit([1, 0, 0, 0])});
        });
      }

      sut.kick();
      expect(sut.isRunning, isTrue);
      sut.kick(); // second kick must not start a second drain
      sut.stop();
      await sut.awaitIdle();

      // At most the item in flight completed after stop(): far fewer than all five.
      final landed = <String>[];
      for (var i = 0; i < 5; i++) {
        if ((await vectors.faceEmbedding('f$i')).isNotEmpty) {
          landed.add('f$i');
        }
      }
      expect(landed.length, lessThan(5));
      // A counter, not verify(...).called(lessThan(5)): mocktail's verify fails
      // outright on zero matching calls, and zero is the expected outcome here.
      expect(fetches, lessThan(5));
    });
  });

  group('batching', () {
    test('60 assets: one GET in flight at a time, one recompute per touched person per batch, all land', () async {
      await insertPerson('p1');
      await insertPerson('p2');
      var inFlight = 0;
      var maxInFlight = 0;
      for (var i = 0; i < 60; i++) {
        final checksum = 'c$i';
        final key = '.faces/c$i.json.gz';
        final personId = i.isEven ? 'p1' : 'p2';
        await insertAsset(checksum, sidecarKey: key, sortTime: i);
        await insertFace('f$i', checksum, personId: personId);
        when(() => s3.tryGetObject(key)).thenAnswer((_) async {
          inFlight++;
          maxInFlight = max(maxInFlight, inFlight);
          await Future<void>.delayed(const Duration(milliseconds: 2));
          inFlight--;
          return _sidecar({'f$i': _unit([1, 0, 0, 0])});
        });
      }

      await run();

      expect(maxInFlight, 1);
      expect(await vectors.assetsMissingVectors(100), isEmpty);
      // 60 assets / batchSize 25 = 3 batches (25, 25, 10); each batch touches both
      // people once → 6 recomputes, not 60.
      expect(FaceVectorHydrationService.batchSize, 25);
      expect(clustering.recomputed.length, 6);
      expect(clustering.recomputed.where((p) => p == 'p1').length, 3);
      expect(clustering.recomputed.where((p) => p == 'p2').length, 3);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/services/face_vector_hydration_service_test.dart`
Expected: FAIL to compile — `package:immich_mobile/services/face_vector_hydration.service.dart` does not exist.

- [ ] **Step 3: Create the service**

Create `lib/services/face_vector_hydration.service.dart`:

```dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

  final DatabaseConnectionUser _db;
  final S3Service _s3;
  final VectorStore _vectors;
  final PersonClustering _clustering;
  final Logger _log = Logger('FaceVectorHydrationService');

  bool _running = false;

  /// Checksums the selection query would return forever (no sidecar key,
  /// undecodable sidecar, sidecar omitting a claimed face id). Held for the
  /// lifetime of the process only — a restart retries them, which is cheap
  /// and correct if the bucket has been repaired since. Nothing is written
  /// to the database for them.
  final Set<String> _skipped = {};

  FaceVectorHydrationService(this._db, this._s3, {PersonClustering? clustering})
    : _vectors = VectorStore(_db),
      _clustering = clustering ?? PersonClustering(_db);

  /// Whether a drain is in progress. `MlWorkerService` reads this to defer
  /// the face kind of a scan until hydration has finished.
  bool get isRunning => _running;

  /// Starts a drain unless one is already running. Non-blocking.
  void kick() {
    if (_running) {
      return;
    }
    _running = true;
    unawaited(_drain());
  }

  /// Asks the drain to end after the item in flight.
  void stop() {
    _running = false;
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
      var batches = 0;
      while (_running) {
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

  /// Returns `false` when the drain must end (a non-absence S3 failure or a
  /// [stop] mid-batch). Centroids for every person touched so far in this
  /// batch are recomputed on every exit path, so a sweep cut short still
  /// leaves a better match target than none.
  Future<bool> _processBatch(List<(String checksum, String faceSidecarKey)> batch) async {
    final touchedPersons = <String>{};
    var keepGoing = true;
    try {
      for (final (checksum, sidecarKey) in batch) {
        if (!_running) {
          keepGoing = false;
          break;
        }
        final outcome = await _hydrateAsset(checksum, sidecarKey, touchedPersons);
        if (outcome == _AssetOutcome.endDrain) {
          keepGoing = false;
          break;
        }
        await Future<void>.delayed(yieldInterval);
      }
    } finally {
      for (final personId in touchedPersons) {
        await _clustering.recomputeCentroid(personId);
      }
      if (touchedPersons.isNotEmpty) {
        _log.info('Face vector hydration: recomputed ${touchedPersons.length} centroid(s)');
      }
    }
    return keepGoing;
  }

  Future<_AssetOutcome> _hydrateAsset(String checksum, String sidecarKey, Set<String> touchedPersons) async {
    if (sidecarKey.isEmpty) {
      _skip(checksum, 'has faces flagged embedded but no face_sidecar_key');
      return _AssetOutcome.next;
    }

    List<int>? bytes;
    try {
      bytes = await _s3.tryGetObject(sidecarKey);
    } on MinioS3Error catch (e, st) {
      // tryGetObject already maps the 404 family to null; 403 is the one
      // extra code that counts as proven absence here, matching
      // GallerySyncService.handleFetchFailure's contract.
      if (e.response?.statusCode == 403) {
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
      return _AssetOutcome.next;
    }

    Map<String, Float32List> sidecar;
    try {
      sidecar = _decodeSidecar(bytes);
    } catch (e) {
      _skip(checksum, 'sidecar $sidecarKey could not be decoded: $e');
      return _AssetOutcome.next;
    }

    final claimed = await _db
        .customSelect(
          'SELECT face_id, person_id FROM gallery_face WHERE checksum = ? AND has_embedding = 1',
          variables: [Variable.withString(checksum)],
        )
        .get();

    final missing = <String>[];
    for (final row in claimed) {
      final faceId = row.read<String>('face_id');
      final embedding = sidecar[faceId];
      if (embedding == null) {
        missing.add(faceId);
        continue;
      }
      await _vectors.putFaceEmbedding(faceId, embedding);
      final personId = row.read<String>('person_id');
      if (personId.isNotEmpty) {
        touchedPersons.add(personId);
      }
    }

    if (missing.isNotEmpty) {
      _skip(checksum, 'sidecar $sidecarKey omits ${missing.length} face id(s) the row claims are embedded');
    }
    return _AssetOutcome.next;
  }

  /// The bucket has shown `has_embedding = 1` to be false for every face on
  /// this asset: correct the flag so the asset is never re-selected, and let
  /// the correction ride the next bundled push. Faces keep their person and
  /// box; they are not rescanned (`face_scanned_at_ms` is already set).
  Future<void> _markAbsent(String checksum, String sidecarKey) async {
    _log.warning('Face vector hydration: $sidecarKey is absent from the bucket; clearing has_embedding for $checksum');
    await _db.customStatement('UPDATE gallery_face SET has_embedding = 0 WHERE checksum = ?', [checksum]);
    await GallerySyncService.instance?.markDirty();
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

enum _AssetOutcome { next, endDrain }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/services/face_vector_hydration_service_test.dart`
Expected: PASS, both groups. If the "kick() while running" test is flaky because all five items land before `stop()` takes effect, it is not — `stop()` is called synchronously after `kick()` before the first `await` in `_drain` has resolved, so at most the batch selection and one item can complete.

- [ ] **Step 5: Run the analyzer**

Run: `flutter analyze lib/services/face_vector_hydration.service.dart test/services/face_vector_hydration_service_test.dart`
Expected: `No issues found!`

- [ ] **Step 6: Commit**

```bash
git add lib/services/face_vector_hydration.service.dart test/services/face_vector_hydration_service_test.dart
git commit -m "feat(faces): paced FaceVectorHydrationService refills vectors from .faces sidecars

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 4: Failure semantics and the skip set

**Files:**
- Modify: `lib/services/face_vector_hydration.service.dart` (only if a test below exposes a defect)
- Test: `test/services/face_vector_hydration_service_test.dart`

**Interfaces:**
- Consumes: everything Task 3 produced; `MinioS3Error(String message, [Error? error, MinioResponse? response])` and `MinioResponse.bytes(Uint8List body, int statusCode)` from `minio_new`.
- Produces: nothing new. Pins the behaviour Tasks 5–7 rely on.

- [ ] **Step 1: Write the failing tests**

Add a new group to `test/services/face_vector_hydration_service_test.dart`, after the `batching` group:

```dart
  group('failure semantics', () {
    test('404 clears has_embedding for that asset, marks dirty, and the other asset still hydrates', () async {
      await insertPerson('p1');
      await insertAsset('gone', sidecarKey: '.faces/gone.json.gz', sortTime: 2);
      await insertAsset('ok', sidecarKey: '.faces/ok.json.gz', sortTime: 1);
      await insertFace('f-gone-1', 'gone', personId: 'p1');
      await insertFace('f-gone-2', 'gone', personId: 'p1');
      await insertFace('f-ok', 'ok', personId: 'p1');
      when(() => s3.tryGetObject('.faces/gone.json.gz')).thenAnswer((_) async => null);
      when(() => s3.tryGetObject('.faces/ok.json.gz')).thenAnswer((_) async => _sidecar({'f-ok': _unit([1, 0, 0, 0])}));

      await run();

      expect(await hasEmbeddingFlag('f-gone-1'), isFalse);
      expect(await hasEmbeddingFlag('f-gone-2'), isFalse);
      expect(await hasEmbeddingFlag('f-ok'), isTrue);
      expect(await vectors.faceEmbedding('f-ok'), isNotEmpty);
      verify(() => sync.markDirty()).called(1);
      expect(await vectors.assetsMissingVectors(10), isEmpty);

      // A second kick has nothing to select: no further S3 traffic.
      clearInteractions(s3);
      await run();
      verifyNever(() => s3.tryGetObject(any()));
    });

    test('403 is treated exactly like 404', () async {
      await insertAsset('forbidden', sidecarKey: '.faces/forbidden.json.gz');
      await insertFace('f-forbidden', 'forbidden');
      when(
        () => s3.tryGetObject('.faces/forbidden.json.gz'),
      ).thenThrow(MinioS3Error('Forbidden', null, MinioResponse.bytes(Uint8List(0), 403)));

      await run();

      expect(await hasEmbeddingFlag('f-forbidden'), isFalse);
      verify(() => sync.markDirty()).called(1);
    });

    test('a non-absence S3 error leaves state untouched, ends the drain, and a later kick resumes', () async {
      await insertPerson('p1');
      await insertAsset('first', sidecarKey: '.faces/first.json.gz', sortTime: 2);
      await insertAsset('second', sidecarKey: '.faces/second.json.gz', sortTime: 1);
      await insertFace('f-first', 'first', personId: 'p1');
      await insertFace('f-second', 'second', personId: 'p1');
      when(
        () => s3.tryGetObject('.faces/first.json.gz'),
      ).thenThrow(MinioS3Error('Service Unavailable', null, MinioResponse.bytes(Uint8List(0), 503)));
      when(() => s3.tryGetObject('.faces/second.json.gz')).thenAnswer((_) async => _sidecar({'f-second': _unit([0, 1, 0, 0])}));

      await run();

      expect(await vectors.faceEmbedding('f-first'), isEmpty);
      expect(await vectors.faceEmbedding('f-second'), isEmpty, reason: 'the drain ends before the second asset');
      expect(await hasEmbeddingFlag('f-first'), isTrue);
      verifyNever(() => sync.markDirty());
      verifyNever(() => s3.tryGetObject('.faces/second.json.gz'));
      expect(warnings().any((m) => m.contains('ending this drain')), isTrue);

      // S3 recovers.
      when(() => s3.tryGetObject('.faces/first.json.gz')).thenAnswer((_) async => _sidecar({'f-first': _unit([1, 0, 0, 0])}));
      await run();

      expect(await vectors.faceEmbedding('f-first'), isNotEmpty);
      expect(await vectors.faceEmbedding('f-second'), isNotEmpty);
    });

    test('a plain network exception (no HTTP status) also ends the drain without touching rows', () async {
      await insertAsset('net', sidecarKey: '.faces/net.json.gz');
      await insertFace('f-net', 'net');
      when(() => s3.tryGetObject('.faces/net.json.gz')).thenThrow(const SocketException('offline'));

      await run();

      expect(await vectors.faceEmbedding('f-net'), isEmpty);
      expect(await hasEmbeddingFlag('f-net'), isTrue);
      verifyNever(() => sync.markDirty());
      expect(sut.isRunning, isFalse);
    });
  });

  group('skip set', () {
    test('an asset with an empty face_sidecar_key is logged once and never fetched or re-selected', () async {
      await insertAsset('nokey', sidecarKey: '');
      await insertFace('f-nokey', 'nokey');

      await run();
      await run();

      verifyNever(() => s3.tryGetObject(any()));
      expect(await hasEmbeddingFlag('f-nokey'), isTrue);
      expect(warnings().where((m) => m.contains('skipping nokey')).length, 1);
    });

    test('a sidecar omitting a claimed face id is fetched once, nothing is written for that asset, and it is not re-selected', () async {
      await insertPerson('p1');
      await insertAsset('partial', sidecarKey: '.faces/partial.json.gz');
      await insertFace('f-present', 'partial', personId: 'p1');
      await insertFace('f-absent', 'partial', personId: 'p1');
      final v = _unit([1, 0, 0, 0]);
      when(() => s3.tryGetObject('.faces/partial.json.gz')).thenAnswer((_) async => _sidecar({'f-present': v}));

      await run();
      await run();

      verify(() => s3.tryGetObject('.faces/partial.json.gz')).called(1);
      // The two writers disagree about this asset, so the whole asset is left
      // alone — the face the sidecar does carry is not written either (spec §2:
      // "Nothing is written to the database for them").
      expect(await vectors.faceEmbedding('f-present'), isEmpty);
      expect(await vectors.faceEmbedding('f-absent'), isEmpty);
      expect(await hasEmbeddingFlag('f-present'), isTrue);
      expect(await hasEmbeddingFlag('f-absent'), isTrue, reason: 'rows are left alone for a human to look at');
      expect(await vectors.clusterCentroid('p1'), isEmpty, reason: 'no vector landed, so no centroid was touched');
      verifyNever(() => sync.markDirty());
      expect(clustering.recomputed, isEmpty);
      expect(warnings().where((m) => m.contains('skipping partial')).length, 1);
    });

    test('a sidecar that is not valid gzip is skipped and the drain continues to the next asset', () async {
      await insertPerson('p1');
      await insertAsset('bad', sidecarKey: '.faces/bad.json.gz', sortTime: 2);
      await insertAsset('good', sidecarKey: '.faces/good.json.gz', sortTime: 1);
      await insertFace('f-bad', 'bad', personId: 'p1');
      await insertFace('f-good', 'good', personId: 'p1');
      when(() => s3.tryGetObject('.faces/bad.json.gz')).thenAnswer((_) async => [1, 2, 3, 4]);
      when(() => s3.tryGetObject('.faces/good.json.gz')).thenAnswer((_) async => _sidecar({'f-good': _unit([1, 0, 0, 0])}));

      await run();

      expect(await vectors.faceEmbedding('f-bad'), isEmpty);
      expect(await vectors.faceEmbedding('f-good'), isNotEmpty);
      expect(await hasEmbeddingFlag('f-bad'), isTrue);
      expect(warnings().where((m) => m.contains('skipping bad')).length, 1);
    });

    test('a sidecar face id gallery_face does not know is ignored', () async {
      await insertPerson('p1');
      await insertAsset('extra', sidecarKey: '.faces/extra.json.gz');
      await insertFace('f-known', 'extra', personId: 'p1');
      when(() => s3.tryGetObject('.faces/extra.json.gz')).thenAnswer(
        (_) async => _sidecar({'f-known': _unit([1, 0, 0, 0]), 'f-unknown': _unit([0, 1, 0, 0])}),
      );

      await run();

      expect(await vectors.faceEmbedding('f-known'), isNotEmpty);
      expect(await vectors.faceEmbedding('f-unknown'), isEmpty);
      expect(warnings(), isEmpty);
    });
  });
```

- [ ] **Step 2: Run the tests to verify which fail**

Run: `flutter test test/services/face_vector_hydration_service_test.dart`
Expected: the "sidecar omitting a claimed face id" test FAILS — Task 3's `_hydrateAsset` writes the faces the sidecar does contain before noticing one is missing. Every other new test PASSES against Task 3's code.

- [ ] **Step 3: Make the partial-sidecar path write nothing**

In `lib/services/face_vector_hydration.service.dart`, replace the block in `_hydrateAsset` that runs from `final claimed = await _db` to the method's final `return _AssetOutcome.next;` with:

```dart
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
      return _AssetOutcome.next;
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
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/services/face_vector_hydration_service_test.dart`
Expected: PASS, all groups. If any other test fails, fix the branch in `_hydrateAsset` / `_markAbsent` / `_skip` so the test's stated behaviour holds; do not weaken the test.

- [ ] **Step 5: Commit**

```bash
git add test/services/face_vector_hydration_service_test.dart lib/services/face_vector_hydration.service.dart
git commit -m "fix(faces): pin hydration failure semantics; write nothing for a sidecar that omits a claimed face

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 5: `GallerySyncService._pull()` kicks hydration on `unioned`

**Files:**
- Modify: `lib/services/gallery_sync.service.dart` (`_pull()`, the `EventStream.shared.emit(...)` line, ~line 222; add one import)
- Test: `test/services/gallery_sync_pull_test.dart`

**Interfaces:**
- Consumes: `FaceVectorHydrationService.instance` and `kick()` (Task 3).
- Produces: nothing new.

- [ ] **Step 1: Write the failing tests**

In `test/services/gallery_sync_pull_test.dart`, add the import:

```dart
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
```

Add a mock class next to `MockS3Service`:

```dart
class MockFaceVectorHydrationService extends Mock implements FaceVectorHydrationService {}
```

In `setUp`, after `s3 = MockS3Service();`, register the fake instance; in `tearDown`, clear it:

```dart
    hydration = MockFaceVectorHydrationService();
    when(() => hydration.kick()).thenReturn(null);
    FaceVectorHydrationService.instance = hydration;
```

```dart
    FaceVectorHydrationService.instance = null;
```

and declare `late MockFaceVectorHydrationService hydration;` alongside the other `late` fields.

Add these tests at the end of `main()`:

```dart
  test('a unioned pull kicks face-vector hydration exactly once', () async {
    final fixture = await seedRemote((w) => w.upsertAsset(const GalleryAssetDraft(checksum: 'h1')));
    mockDownloadFrom(fixture);

    final outcome = await service.pull();

    expect(outcome, PullOutcome.unioned);
    verify(() => hydration.kick()).called(1);
  });

  test('a noRemote pull does not kick hydration', () async {
    final response = MinioResponse.bytes(Uint8List(0), 404);
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenThrow(MinioS3Error('Not Found', null, response));

    final outcome = await service.pull();

    expect(outcome, PullOutcome.noRemote);
    verifyNever(() => hydration.kick());
  });

  test('a failed pull does not kick hydration', () async {
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenThrow(const SocketException('network blip'));

    final outcome = await service.pull();

    expect(outcome, PullOutcome.failed);
    verifyNever(() => hydration.kick());
  });
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/services/gallery_sync_pull_test.dart`
Expected: the first new test FAILS with `No matching calls` for `hydration.kick()`; the other two pass (nothing calls kick yet). Existing tests still pass.

- [ ] **Step 3: Add the kick**

In `lib/services/gallery_sync.service.dart`, add the import (alphabetical among the `immich_mobile` imports):

```dart
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
```

In `_pull()`, replace:

```dart
        EventStream.shared.emit(const GalleryDataChangedEvent());
        return PullOutcome.unioned;
```

with:

```dart
        EventStream.shared.emit(const GalleryDataChangedEvent());
        // The union may have adopted `gallery_face` rows flagged embedded
        // whose vectors live only in `.faces/*.json.gz`. Hydration is a
        // separate, paced sweep — non-blocking, idempotent — so pull()'s
        // contract stays "download, union, return". Not kicked on noRemote
        // (nothing to hydrate) or failed.
        FaceVectorHydrationService.instance?.kick();
        return PullOutcome.unioned;
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/services/gallery_sync_pull_test.dart test/services/gallery_sync_push_test.dart test/services/gallery_sync_absence_test.dart`
Expected: PASS. (The push and absence tests never set `FaceVectorHydrationService.instance`, so the `?.kick()` is a no-op there.)

- [ ] **Step 5: Commit**

```bash
git add lib/services/gallery_sync.service.dart test/services/gallery_sync_pull_test.dart
git commit -m "feat(sync): kick face-vector hydration after a unioned pull

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 6: `MlWorkerService` defers the face kind while hydration runs

**Files:**
- Modify: `lib/infrastructure/ml/ml_worker.service.dart` (the face block in `_drain`, ~lines 160–180; add one import)
- Create: `test/infrastructure/ml/ml_worker_service_test.dart`

**Interfaces:**
- Consumes: `FaceVectorHydrationService.instance?.isRunning` (Task 3).
- Produces: nothing new.

- [ ] **Step 1: Write the failing tests**

Create `test/infrastructure/ml/ml_worker_service_test.dart`. There is no existing test for `MlWorkerService` on this branch (the old one died with the Immich schema), so this file also gives the class a harness on the unified model:

```dart
import 'dart:io';
import 'dart:ui' show Rect;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:immich_mobile/infrastructure/ml/face_detector.dart';
import 'package:immich_mobile/infrastructure/ml/face_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/label_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/ml/text_recognizer.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

class MockOnDeviceFaceDetector extends Mock implements OnDeviceFaceDetector {}

class MockOnDeviceFaceEmbedder extends Mock implements OnDeviceFaceEmbedder {}

class MockOnDeviceTextRecognizer extends Mock implements OnDeviceTextRecognizer {}

class MockGcvImageLabeler extends Mock implements GcvImageLabeler {}

class MockLabelEmbedder extends Mock implements LabelEmbedder {}

class MockS3Service extends Mock implements S3Service {}

class MockFaceVectorHydrationService extends Mock implements FaceVectorHydrationService {}

void main() {
  setUpAll(() {
    registerFallbackValue(File(''));
    registerFallbackValue(<String>[]);
  });

  late Directory tempDir;
  late File photo;
  late Drift db;
  late MockOnDeviceFaceDetector faceDetector;
  late MockOnDeviceFaceEmbedder embedder;
  late MockOnDeviceTextRecognizer textRecognizer;
  late MockGcvImageLabeler imageLabeler;
  late MockLabelEmbedder labelEmbedder;
  late MockS3Service s3;
  late MockFaceVectorHydrationService hydration;
  late MlWorkerService sut;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ml_worker_service_test_');
    // The drain checks `imageFile.exists()` before scanning; the detectors
    // are mocked, so the bytes never matter — only that the file is there.
    photo = File(p.join(tempDir.path, 'photo.jpg'))..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);

    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    await VectorStore(db).attachVectors();

    faceDetector = MockOnDeviceFaceDetector();
    embedder = MockOnDeviceFaceEmbedder();
    textRecognizer = MockOnDeviceTextRecognizer();
    imageLabeler = MockGcvImageLabeler();
    labelEmbedder = MockLabelEmbedder();
    s3 = MockS3Service();
    hydration = MockFaceVectorHydrationService();

    when(() => faceDetector.detect(any())).thenAnswer((_) async => <Rect>[]);
    when(() => embedder.ensureReady()).thenAnswer((_) async {});
    when(() => embedder.isAvailable).thenReturn(false);
    when(() => textRecognizer.recognize(any())).thenAnswer((_) async => 'some text');
    when(() => imageLabeler.label(any())).thenAnswer((_) async => <AssetLabel>[]);
    when(() => labelEmbedder.resolve(any())).thenAnswer((_) async {});

    sut = MlWorkerService(faceDetector, embedder, textRecognizer, imageLabeler, labelEmbedder, db, s3);
  });

  tearDown(() async {
    await sut.stop();
    await sut.awaitIdle();
    FaceVectorHydrationService.instance = null;
    await db.close();
    await tempDir.delete(recursive: true);
  });

  Future<GalleryAssetEntityData> seedUploadedAsset(String checksum, String localId) async {
    await AssetWriter(db).upsertAsset(GalleryAssetDraft(checksum: checksum, localId: localId, remoteKey: 'photos/$checksum.jpg'));
    return (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals(checksum))).getSingle();
  }

  Future<GalleryAssetEntityData> rowFor(String checksum) =>
      (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals(checksum))).getSingle();

  Future<void> drainOne(String localId) async {
    sut.enqueue(localId, photo);
    await sut.start();
    await sut.awaitIdle();
  }

  test('with no hydration running, all three kinds scan and stamp their timestamps', () async {
    await seedUploadedAsset('c1', 'local-1');

    await drainOne('local-1');

    final row = await rowFor('c1');
    expect(row.faceScannedAtMs, isNot(0));
    expect(row.ocrScannedAtMs, isNot(0));
    expect(row.labelScannedAtMs, isNot(0));
    verify(() => faceDetector.detect(any())).called(1);
  });

  test('while hydration is running, the face kind is deferred but OCR and labels still run', () async {
    when(() => hydration.isRunning).thenReturn(true);
    FaceVectorHydrationService.instance = hydration;
    await seedUploadedAsset('c2', 'local-2');

    await drainOne('local-2');

    final row = await rowFor('c2');
    expect(row.faceScannedAtMs, 0, reason: 'left unscanned so the unscanned sweep re-enqueues it later');
    expect(row.ocrScannedAtMs, isNot(0));
    expect(row.labelScannedAtMs, isNot(0));
    expect(row.ocrText, 'some text');
    verifyNever(() => faceDetector.detect(any()));
  });

  test('once hydration has finished, the deferred face kind runs on the next enqueue', () async {
    when(() => hydration.isRunning).thenReturn(true);
    FaceVectorHydrationService.instance = hydration;
    await seedUploadedAsset('c3', 'local-3');
    await drainOne('local-3');
    expect((await rowFor('c3')).faceScannedAtMs, 0);

    when(() => hydration.isRunning).thenReturn(false);
    await drainOne('local-3');

    expect((await rowFor('c3')).faceScannedAtMs, isNot(0));
    verify(() => faceDetector.detect(any())).called(1);
  });
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/infrastructure/ml/ml_worker_service_test.dart`
Expected: the first test PASSES (baseline harness); the second and third FAIL — `faceScannedAtMs` is non-zero because nothing defers the face kind yet, and `faceDetector.detect` was called.

- [ ] **Step 3: Add the gate**

In `lib/infrastructure/ml/ml_worker.service.dart`, add the import (alphabetical among the `immich_mobile/services` imports):

```dart
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
```

In `_drain`, replace the face block:

```dart
        try {
          await _runIfUnscanned('face', row, (r) async {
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
```

with:

```dart
        // While face-vector hydration is refilling `vectors` after a restore,
        // `assignFace` would compare against an incomplete centroid set and
        // could mint a permanent duplicate person. Defer the face kind only:
        // `face_scanned_at_ms` stays 0, so the unscanned sweep re-enqueues
        // this asset once hydration is done. OCR and labels proceed.
        if (FaceVectorHydrationService.instance?.isRunning ?? false) {
          _log.info('ML drain: deferring face scan for $assetId while face vectors hydrate');
        } else {
          try {
            await _runIfUnscanned('face', row, (r) async {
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
        }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/infrastructure/ml/ml_worker_service_test.dart test/infrastructure/ml/local_photo_watcher_service_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/ml/ml_worker.service.dart test/infrastructure/ml/ml_worker_service_test.dart
git commit -m "feat(ml): defer face scans while face-vector hydration is running

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 7: Wire the service into `main.dart` and the background isolate

**Files:**
- Modify: `lib/main.dart` (~lines 103–118)
- Modify: `lib/domain/services/background_worker.service.dart` (`_awaitMlDrain`, `_backgroundLoop`, `_handleCleanup`, `backgroundSyncNativeEntrypoint`)

**Interfaces:**
- Consumes: `FaceVectorHydrationService` (constructor, `instance`, `kick()`, `stop()`, `awaitIdle()`), `VectorStore.attachVectors({String? path})`.
- Produces: nothing new. Last piece of the plan.

**No automated test for this task**: `BackgroundWorkerBgService`'s constructor needs a live platform channel and `main()` is not unit-testable; same situation as the ML sweep and bounded-wait wiring in `docs/superpowers/plans/2026-08-22-ml-drain-bounded-wait.md`. Verified by `flutter analyze`, code review, and on-device logs (Step 6).

- [ ] **Step 1: Register and kick in `main.dart`**

Add the import (alphabetical among the `immich_mobile/services` imports):

```dart
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
```

Replace:

```dart
    await ensureFts(drift);
    await VectorStore(drift).attachVectors(path: p.join(documentsDir.path, 'face_vectors.sqlite'));

    final gallerySyncService = GallerySyncService(
      drift,
      s3Service,
      localDbPath: p.join(documentsDir.path, 'immich.sqlite'),
      schedule: const StorePushScheduleStore(),
    );
    GallerySyncService.instance = gallerySyncService;

    print('[main] S3 configured=${s3Service.isConfigured}, documentsPath=${documentsDir.path}');
    if (s3Service.isConfigured) {
      unawaited(_startupPull(gallerySyncService));
    } else {
```

with:

```dart
    await ensureFts(drift);
    await VectorStore(drift).attachVectors(path: p.join(documentsDir.path, 'face_vectors.sqlite'));
    FaceVectorHydrationService.instance = FaceVectorHydrationService(drift, s3Service);

    final gallerySyncService = GallerySyncService(
      drift,
      s3Service,
      localDbPath: p.join(documentsDir.path, 'immich.sqlite'),
      schedule: const StorePushScheduleStore(),
    );
    GallerySyncService.instance = gallerySyncService;

    print('[main] S3 configured=${s3Service.isConfigured}, documentsPath=${documentsDir.path}');
    if (s3Service.isConfigured) {
      // Resume any sweep a previous app kill interrupted without waiting for
      // the pull's network round-trip; a unioned pull kicks again (no-op if
      // this drain is still running).
      FaceVectorHydrationService.instance!.kick();
      unawaited(_startupPull(gallerySyncService));
    } else {
```

- [ ] **Step 2: Attach `vectors` and register the service in the background entrypoint**

In `lib/domain/services/background_worker.service.dart`, add two imports (alphabetical):

```dart
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
```

In `backgroundSyncNativeEntrypoint`, replace:

```dart
  final documentsDir = await getApplicationDocumentsDirectory();
  GallerySyncService.instance = GallerySyncService(
    drift,
    s3Service,
    localDbPath: p.join(documentsDir.path, 'immich.sqlite'),
    schedule: const StorePushScheduleStore(),
  );
  await BackgroundWorkerBgService(drift: drift, driftLogger: logDB, s3Service: s3Service).init();
```

with:

```dart
  final documentsDir = await getApplicationDocumentsDirectory();
  // Same face_vectors.sqlite main.dart attaches. Without this, every
  // `PersonClustering.assignFace` in this isolate failed on a missing
  // `vectors.cluster_centroids` table and was swallowed by the "Face
  // detection failed" catch — no face scanned in the background ever stored
  // its vector — and hydration could not run here either.
  await VectorStore(drift).attachVectors(path: p.join(documentsDir.path, 'face_vectors.sqlite'));
  FaceVectorHydrationService.instance = FaceVectorHydrationService(drift, s3Service);
  GallerySyncService.instance = GallerySyncService(
    drift,
    s3Service,
    localDbPath: p.join(documentsDir.path, 'immich.sqlite'),
    schedule: const StorePushScheduleStore(),
  );
  await BackgroundWorkerBgService(drift: drift, driftLogger: logDB, s3Service: s3Service).init();
```

- [ ] **Step 3: Kick after the cycle's pull, and bound the wait**

In `_backgroundLoop`, replace:

```dart
      await _flushGallerySync();

      await _awaitMlDrain(backupTimeout: backupTimeout, cycleElapsed: sw.elapsed);
```

with:

```dart
      await _flushGallerySync();

      // flush()'s pull already kicks on a unioned outcome; this covers a
      // sweep left unfinished by an earlier cycle when this cycle's pull
      // had nothing new. No-op if a drain is already running.
      if (!_isCleanedUp) {
        FaceVectorHydrationService.instance?.kick();
      }

      await _awaitMlDrain(backupTimeout: backupTimeout, cycleElapsed: sw.elapsed);
```

Replace the whole `_awaitMlDrain` method:

```dart
  Future<void> _awaitMlDrain({required Duration? backupTimeout, required Duration cycleElapsed}) async {
    if (_isCleanedUp || backupTimeout == null) {
      return;
    }
    final remaining = backupTimeout - cycleElapsed;
    if (remaining <= Duration.zero) {
      return;
    }
    if (!(_ref?.exists(mlWorkerServiceProvider) ?? false)) {
      return;
    }
    final mlWorker = _ref!.read(mlWorkerServiceProvider);
    final waitSw = Stopwatch()..start();
    var timedOut = false;
    await Future.any([
      mlWorker.awaitIdle(),
      _cancellationToken.future,
    ]).timeout(remaining, onTimeout: () => timedOut = true);
    if (timedOut) {
      await mlWorker.stop();
      _logger.warning(
        'ML drain wait timed out after ${waitSw.elapsed.inSeconds}s (${mlWorker.queueLength} still queued)',
      );
    }
  }
```

with:

```dart
  /// Waits for both background sweeps — the ML queue drain and the
  /// face-vector hydration drain — bounded by what is left of the backup
  /// phase's budget. On timeout both are told to stop; each exits after the
  /// item it has in flight, and hydration resumes on the next cycle's kick
  /// from whatever is still missing.
  Future<void> _awaitMlDrain({required Duration? backupTimeout, required Duration cycleElapsed}) async {
    if (_isCleanedUp || backupTimeout == null) {
      return;
    }
    final remaining = backupTimeout - cycleElapsed;
    if (remaining <= Duration.zero) {
      return;
    }
    final mlWorker = (_ref?.exists(mlWorkerServiceProvider) ?? false) ? _ref!.read(mlWorkerServiceProvider) : null;
    final hydration = FaceVectorHydrationService.instance;
    if (mlWorker == null && hydration == null) {
      return;
    }
    final waitSw = Stopwatch()..start();
    var timedOut = false;
    await Future.any([
      Future.wait([
        if (mlWorker != null) mlWorker.awaitIdle(),
        if (hydration != null) hydration.awaitIdle(),
      ]),
      _cancellationToken.future,
    ]).timeout(remaining, onTimeout: () => timedOut = true);
    if (timedOut) {
      await mlWorker?.stop();
      hydration?.stop();
      _logger.warning(
        'ML drain wait timed out after ${waitSw.elapsed.inSeconds}s '
        '(${mlWorker?.queueLength ?? 0} still queued, hydration running: ${hydration?.isRunning ?? false})',
      );
    }
  }
```

In `_handleCleanup`, replace:

```dart
      _logger.info("Cleaning up background worker");
      if (!_cancellationToken.isCompleted) {
        _cancellationToken.complete();
      }
```

with:

```dart
      _logger.info("Cleaning up background worker");
      // Alongside the ML worker's stop in _awaitMlDrain: the drain exits after
      // the item in flight, before _drift.close() below pulls the connection.
      FaceVectorHydrationService.instance?.stop();
      if (!_cancellationToken.isCompleted) {
        _cancellationToken.complete();
      }
```

- [ ] **Step 4: Analyze and run the full suite**

Run: `flutter analyze`
Expected: `No issues found!`

Run: `flutter test`
Expected: all green. Never run this concurrently with another `flutter test`.

- [ ] **Step 5: Commit**

```bash
git add lib/main.dart lib/domain/services/background_worker.service.dart
git commit -m "feat(faces): wire face-vector hydration into startup and the background isolate

The background isolate now also ATTACHes face_vectors.sqlite, which it
never did: every assignFace there failed on a missing vectors table.

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

- [ ] **Step 6: Flip the spec status and commit**

In `docs/superpowers/specs/2026-09-09-face-vector-hydration-design.md`, change line 3 from:

```
**Status:** design, not yet implemented
```

to:

```
**Status:** implemented 2026-09-09 (plan: `docs/superpowers/plans/2026-09-09-face-vector-hydration.md`)
```

```bash
git add docs/superpowers/specs/2026-09-09-face-vector-hydration-design.md docs/superpowers/plans/2026-09-09-face-vector-hydration.md
git commit -m "docs: mark face-vector hydration implemented; add its plan

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

- [ ] **Step 7: On-device verification (manual, after the user's next restore)**

Not part of the automated gate; recorded here so it is not forgotten. Pull `immich_logs.sqlite` from the device (ADB is at `C:\Users\bru\AppData\Local\Android\Sdk\platform-tools\adb.exe`) and confirm:

- `Face vector hydration: drain started` after the first `unioned` pull.
- `Face vector hydration: batch N, M asset(s) missing vectors` lines with `M` at 25 until the tail, then a `drain finished` line.
- A newly taken photo of a seeded person attaches to that person (its `gallery_face.person_id` equals the seeded person's id) rather than minting a new row in `person`.

---

## Self-review notes

- **Spec coverage.** §1 service, `instance`, `kick`/`stop`/`isRunning`/`awaitIdle`, pacing constants → Task 3. §1 kick sites → Tasks 5 (pull), 7 (`main.dart`, background loop, cleanup). §1 prerequisite `attachVectors` in the background isolate → Task 7 Step 2. §2 query → Task 1; skip set → Tasks 3/4. §3 failure semantics → Tasks 3/4 (404 via `null`, 403 via `MinioS3Error` status, other throws end the drain, decode → skip, unknown face ids ignored). §4 `recomputeCentroid` public, once per touched person per batch → Tasks 2/3. §5 face-scan deferral → Task 6. §6 needs no code beyond the prerequisite. §8 non-goals are listed under Global Constraints. Testing section: every listed test has a task (vectors land, centroid, absence, network error, bounded batch, skip set, idempotent, pull outcomes, face-scan deferral).
- **Type consistency.** `assetsMissingVectors(int) → Future<List<(String, String)>>` used identically in Tasks 1 and 3. `recomputeCentroid(String personId) → Future<void>` in Tasks 2, 3 (spy override). `FaceVectorHydrationService(db, s3, {clustering})`, `kick()`/`stop()` return `void`, `isRunning` is a `bool` getter, `awaitIdle()` returns `Future<void>` — consistent across Tasks 3–7 and the mocktail stubs (`when(() => hydration.kick()).thenReturn(null)`, `when(() => hydration.isRunning).thenReturn(true)`).
