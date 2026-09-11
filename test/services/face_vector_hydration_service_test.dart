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
// `Error` is minio's XML error element; imported with a prefix because the
// bare name would shadow `dart:core`'s `Error`.
import 'package:minio_new/models.dart' as minio;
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

  /// Person ids whose recompute throws instead of running, so the batch's
  /// resilience to one bad person can be tested.
  final Set<String> failFor = {};

  SpyPersonClustering(super.db);

  @override
  Future<void> recomputeCentroid(String personId) {
    recomputed.add(personId);
    if (failFor.contains(personId)) {
      throw StateError('recompute deliberately failed for $personId');
    }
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

  Future<void> run() async {
    sut.kick();
    await sut.awaitIdle();
  }

  Future<bool> hasEmbeddingFlag(String faceId) async {
    final rows = await db
        .customSelect('SELECT has_embedding FROM gallery_face WHERE face_id = ?', variables: [Variable.withString(faceId)])
        .get();
    return rows.single.read<bool>('has_embedding');
  }

  List<String> warnings() => records.where((r) => r.level == Level.WARNING).map((r) => r.message).toList();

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
      when(() => s3.getObject('.faces/a.json.gz')).thenAnswer((_) async => _sidecar({'f1': v1, 'f2': v2}));
      when(() => s3.getObject('.faces/b.json.gz')).thenAnswer((_) async => _sidecar({'f3': v3}));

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
      when(() => s3.getObject('.faces/a.json.gz')).thenAnswer((_) async => _sidecar({'f1': _unit([1, 0, 0, 0])}));
      when(() => s3.getObject('.faces/b.json.gz')).thenAnswer((_) async => _sidecar({'f2': _unit([0, 1, 0, 0])}));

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
      when(() => s3.getObject('.faces/a.json.gz')).thenAnswer((_) async => _sidecar({'f1': v1}));
      // b's sidecar omits f2: f2 stays missing (and b goes to the skip set — Task 4).
      when(() => s3.getObject('.faces/b.json.gz')).thenAnswer((_) async => _sidecar({}));

      await run();

      expect(await vectors.clusterCentroid('p1'), equals(v1));
    });

    test('with nothing missing, kick() makes no S3 call and finishes', () async {
      await insertAsset('a', sidecarKey: '.faces/a.json.gz');
      await insertFace('f1', 'a');
      await vectors.putFaceEmbedding('f1', _unit([1, 0, 0, 0]));

      await run();

      verifyNever(() => s3.getObject(any()));
      expect(sut.isRunning, isFalse);
    });

    test('kick() while a drain is running is a no-op, and stop() ends the drain', () async {
      await insertPerson('p1');
      var fetches = 0;
      for (var i = 0; i < 5; i++) {
        await insertAsset('a$i', sidecarKey: '.faces/a$i.json.gz', sortTime: i);
        await insertFace('f$i', 'a$i', personId: 'p1');
        when(() => s3.getObject('.faces/a$i.json.gz')).thenAnswer((_) async {
          fetches++;
          return _sidecar({'f$i': _unit([1, 0, 0, 0])});
        });
      }

      sut.kick();
      expect(sut.isRunning, isTrue);
      sut.kick(); // second kick must not start a second drain
      sut.stop();
      // stop() only asks; the drain is still running, and isRunning must say
      // so, or a kick() here would start a second, overlapping drain.
      expect(sut.isRunning, isTrue);
      await sut.awaitIdle();
      expect(sut.isRunning, isFalse);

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
        when(() => s3.getObject(key)).thenAnswer((_) async {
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

    test('a failing centroid recompute is logged and the other persons in the batch are still recomputed', () async {
      await insertPerson('p-bad');
      await insertPerson('p-good');
      await insertAsset('bad', sidecarKey: '.faces/bad.json.gz', sortTime: 2);
      await insertAsset('good', sidecarKey: '.faces/good.json.gz', sortTime: 1);
      await insertFace('f-bad', 'bad', personId: 'p-bad');
      await insertFace('f-good', 'good', personId: 'p-good');
      final good = _unit([0, 1, 0, 0]);
      when(() => s3.getObject('.faces/bad.json.gz')).thenAnswer((_) async => _sidecar({'f-bad': _unit([1, 0, 0, 0])}));
      when(() => s3.getObject('.faces/good.json.gz')).thenAnswer((_) async => _sidecar({'f-good': good}));
      clustering.failFor.add('p-bad');

      await run();

      expect(await vectors.clusterCentroid('p-good'), isNotEmpty);
      expect(warnings().any((m) => m.contains('p-bad')), isTrue);
      expect(sut.isRunning, isFalse);
    });
  });

  group('failure semantics', () {
    test('404 clears has_embedding for that asset, marks dirty, and the other asset still hydrates', () async {
      await insertPerson('p1');
      await insertAsset('gone', sidecarKey: '.faces/gone.json.gz', sortTime: 2);
      await insertAsset('ok', sidecarKey: '.faces/ok.json.gz', sortTime: 1);
      await insertFace('f-gone-1', 'gone', personId: 'p1');
      await insertFace('f-gone-2', 'gone', personId: 'p1');
      await insertFace('f-ok', 'ok', personId: 'p1');
      // f-gone-1 already has its vector locally, so the sidecar's absence
      // disproves nothing about it.
      await vectors.putFaceEmbedding('f-gone-1', _unit([0, 0, 1, 0]));
      when(
        () => s3.getObject('.faces/gone.json.gz'),
      ).thenThrow(MinioS3Error('Not Found', null, MinioResponse.bytes(Uint8List(0), 404)));
      when(() => s3.getObject('.faces/ok.json.gz')).thenAnswer((_) async => _sidecar({'f-ok': _unit([1, 0, 0, 0])}));
      // The insertAsset fixtures above went through AssetWriter, which itself
      // marks dirty on every write (spec 2026-09-11 §6) — clear that noise so
      // the verify below counts only the drain's own markDirty call.
      clearInteractions(sync);

      await run();

      expect(await hasEmbeddingFlag('f-gone-1'), isTrue, reason: 'it has a vector; only faces without one are cleared');
      expect(await hasEmbeddingFlag('f-gone-2'), isFalse);
      expect(await hasEmbeddingFlag('f-ok'), isTrue);
      expect(await vectors.faceEmbedding('f-ok'), isNotEmpty);
      verify(() => sync.markDirty()).called(1);
      expect(await vectors.assetsMissingVectors(10), isEmpty);

      // A second kick has nothing to select: no further S3 traffic.
      clearInteractions(s3);
      await run();
      verifyNever(() => s3.getObject(any()));
    });

    test('403 ends the drain and writes nothing', () async {
      await insertAsset('forbidden', sidecarKey: '.faces/forbidden.json.gz');
      await insertFace('f-forbidden', 'forbidden');
      when(
        () => s3.getObject('.faces/forbidden.json.gz'),
      ).thenThrow(MinioS3Error('Forbidden', null, MinioResponse.bytes(Uint8List(0), 403)));
      // insertAsset went through AssetWriter, which marks dirty on every
      // write (spec 2026-09-11 §6) — clear that noise before the verifyNever.
      clearInteractions(sync);

      await run();

      // A 403 describes the credentials, not the object: clearing the flag
      // here would wipe has_embedding across the whole library on a stale key.
      expect(await hasEmbeddingFlag('f-forbidden'), isTrue);
      verifyNever(() => sync.markDirty());
      expect(warnings().any((m) => m.contains('ending this drain')), isTrue);
    });

    test('NoSuchBucket ends the drain and writes nothing', () async {
      await insertAsset('nobucket', sidecarKey: '.faces/nobucket.json.gz');
      await insertFace('f-nobucket', 'nobucket');
      // Note the 404 status: the S3 error code must win over it, because the
      // bucket being gone says nothing about this one object.
      when(() => s3.getObject('.faces/nobucket.json.gz')).thenThrow(
        MinioS3Error('NoSuchBucket', minio.Error('NoSuchBucket', null, null, null), MinioResponse.bytes(Uint8List(0), 404)),
      );
      // insertAsset went through AssetWriter, which marks dirty on every
      // write (spec 2026-09-11 §6) — clear that noise before the verifyNever.
      clearInteractions(sync);

      await run();

      expect(await hasEmbeddingFlag('f-nobucket'), isTrue);
      verifyNever(() => sync.markDirty());
      expect(warnings().any((m) => m.contains('ending this drain')), isTrue);
    });

    test('ten consecutive absences trip the breaker', () async {
      for (var i = 0; i < 12; i++) {
        await insertAsset('c$i', sidecarKey: '.faces/c$i.json.gz', sortTime: 12 - i);
        await insertFace('f$i', 'c$i');
        when(
          () => s3.getObject('.faces/c$i.json.gz'),
        ).thenThrow(MinioS3Error('Not Found', null, MinioResponse.bytes(Uint8List(0), 404)));
      }

      await run();

      var cleared = 0;
      for (var i = 0; i < 12; i++) {
        if (!await hasEmbeddingFlag('f$i')) {
          cleared++;
        }
      }
      expect(cleared, FaceVectorHydrationService.maxConsecutiveAbsences);
      expect(records.any((r) => r.level == Level.SEVERE), isTrue);
      verify(() => s3.getObject(any())).called(FaceVectorHydrationService.maxConsecutiveAbsences);

      // The remaining two still have has_embedding = 1, so the next drain
      // selects them again and finishes the correction.
      await run();

      for (var i = 0; i < 12; i++) {
        expect(await hasEmbeddingFlag('f$i'), isFalse);
      }
    });

    test('a non-absence S3 error leaves state untouched, ends the drain, and a later kick resumes', () async {
      await insertPerson('p1');
      await insertAsset('first', sidecarKey: '.faces/first.json.gz', sortTime: 2);
      await insertAsset('second', sidecarKey: '.faces/second.json.gz', sortTime: 1);
      await insertFace('f-first', 'first', personId: 'p1');
      await insertFace('f-second', 'second', personId: 'p1');
      when(
        () => s3.getObject('.faces/first.json.gz'),
      ).thenThrow(MinioS3Error('Service Unavailable', null, MinioResponse.bytes(Uint8List(0), 503)));
      when(() => s3.getObject('.faces/second.json.gz')).thenAnswer((_) async => _sidecar({'f-second': _unit([0, 1, 0, 0])}));
      // insertAsset went through AssetWriter, which marks dirty on every
      // write (spec 2026-09-11 §6) — clear that noise before the verifyNever.
      clearInteractions(sync);

      await run();

      expect(await vectors.faceEmbedding('f-first'), isEmpty);
      expect(await vectors.faceEmbedding('f-second'), isEmpty, reason: 'the drain ends before the second asset');
      expect(await hasEmbeddingFlag('f-first'), isTrue);
      verifyNever(() => sync.markDirty());
      verifyNever(() => s3.getObject('.faces/second.json.gz'));
      expect(warnings().any((m) => m.contains('ending this drain')), isTrue);

      // S3 recovers.
      when(() => s3.getObject('.faces/first.json.gz')).thenAnswer((_) async => _sidecar({'f-first': _unit([1, 0, 0, 0])}));
      await run();

      expect(await vectors.faceEmbedding('f-first'), isNotEmpty);
      expect(await vectors.faceEmbedding('f-second'), isNotEmpty);
    });

    test('a plain network exception (no HTTP status) also ends the drain without touching rows', () async {
      await insertAsset('net', sidecarKey: '.faces/net.json.gz');
      await insertFace('f-net', 'net');
      when(() => s3.getObject('.faces/net.json.gz')).thenThrow(const SocketException('offline'));
      // insertAsset went through AssetWriter, which marks dirty on every
      // write (spec 2026-09-11 §6) — clear that noise before the verifyNever.
      clearInteractions(sync);

      await run();

      expect(await vectors.faceEmbedding('f-net'), isEmpty);
      expect(await hasEmbeddingFlag('f-net'), isTrue);
      verifyNever(() => sync.markDirty());
      expect(sut.isRunning, isFalse);
    });
  });

  group('skip set', () {
    test('an asset with an empty face_sidecar_key is never fetched and is counted once per drain at warning', () async {
      await insertAsset('nokey', sidecarKey: '');
      await insertFace('f-nokey', 'nokey');

      await run();
      await run();

      verifyNever(() => s3.getObject(any()));
      expect(await hasEmbeddingFlag('f-nokey'), isTrue);
      // The count is reported per drain, not per process: two drains, two lines.
      expect(warnings().where((m) => m.contains('no face_sidecar_key')).length, 2);
    });

    test('a sidecar omitting a claimed face id is fetched once, nothing is written for that asset, and it is not re-selected', () async {
      await insertPerson('p1');
      await insertAsset('partial', sidecarKey: '.faces/partial.json.gz');
      await insertFace('f-present', 'partial', personId: 'p1');
      await insertFace('f-absent', 'partial', personId: 'p1');
      final v = _unit([1, 0, 0, 0]);
      when(() => s3.getObject('.faces/partial.json.gz')).thenAnswer((_) async => _sidecar({'f-present': v}));
      // insertAsset went through AssetWriter, which marks dirty on every
      // write (spec 2026-09-11 §6) — clear that noise before the verifyNever.
      clearInteractions(sync);

      await run();
      await run();

      verify(() => s3.getObject('.faces/partial.json.gz')).called(1);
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
      when(() => s3.getObject('.faces/bad.json.gz')).thenAnswer((_) async => [1, 2, 3, 4]);
      when(() => s3.getObject('.faces/good.json.gz')).thenAnswer((_) async => _sidecar({'f-good': _unit([1, 0, 0, 0])}));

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
      when(() => s3.getObject('.faces/extra.json.gz')).thenAnswer(
        (_) async => _sidecar({'f-known': _unit([1, 0, 0, 0]), 'f-unknown': _unit([0, 1, 0, 0])}),
      );

      await run();

      expect(await vectors.faceEmbedding('f-known'), isNotEmpty);
      expect(await vectors.faceEmbedding('f-unknown'), isEmpty);
      expect(warnings(), isEmpty);
    });
  });
}
