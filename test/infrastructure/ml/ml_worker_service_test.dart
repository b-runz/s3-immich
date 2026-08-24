import 'dart:io';
import 'dart:ui' show Rect;

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/infrastructure/ml/face_detector.dart';
import 'package:immich_mobile/infrastructure/ml/face_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/label_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/ml/ocr_ml_schema.dart';
import 'package:immich_mobile/infrastructure/ml/text_recognizer.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_face_ml.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

import '../../medium/repository_context.dart';

class MockOnDeviceFaceDetector extends Mock implements OnDeviceFaceDetector {}

class MockOnDeviceFaceEmbedder extends Mock implements OnDeviceFaceEmbedder {}

class MockOnDeviceTextRecognizer extends Mock implements OnDeviceTextRecognizer {}

class MockGcvImageLabeler extends Mock implements GcvImageLabeler {}

class MockLabelEmbedder extends Mock implements LabelEmbedder {}

class MockS3Service extends Mock implements S3Service {}

void main() {
  setUpAll(() {
    registerFallbackValue(File(''));
  });

  late MediumRepositoryContext ctx;
  late MlWorkerService sut;
  late MockOnDeviceFaceDetector faceDetector;
  late MockOnDeviceFaceEmbedder embedder;
  late MockOnDeviceTextRecognizer textRecognizer;
  late MockGcvImageLabeler imageLabeler;
  late MockLabelEmbedder labelEmbedder;
  late MockS3Service s3;

  setUp(() async {
    ctx = MediumRepositoryContext();
    await FaceMlSchema.ensureColumns(ctx.db, vectorsDbPath: ':memory:');
    await LabelMlSchema.ensureSchema(ctx.db);
    await OcrMlSchema.ensureSchema(ctx.db);

    faceDetector = MockOnDeviceFaceDetector();
    embedder = MockOnDeviceFaceEmbedder();
    textRecognizer = MockOnDeviceTextRecognizer();
    imageLabeler = MockGcvImageLabeler();
    labelEmbedder = MockLabelEmbedder();
    s3 = MockS3Service();

    sut = MlWorkerService(
      faceDetector,
      embedder,
      AssetFaceMlRepository(ctx.db),
      textRecognizer,
      imageLabeler,
      AssetLabelRepository(ctx.db),
      labelEmbedder,
      ctx.db,
      s3,
    );
  });

  tearDown(() async {
    await sut.awaitIdle();
    // awaitIdle() only tracks MlWorkerService's own drain loop. It does not
    // cover the schema-migration calls that AssetFaceMlRepository and
    // AssetLabelRepository fire off from their own constructors above (both
    // marked `// ignore: discarded_futures`, per
    // asset_face_ml.repository.dart:41 and asset_label.repository.dart:22) —
    // those are unawaited by design and unrelated to the ML queue this
    // service drains. Empirically, without this delay, `flutter test` on
    // this file fails almost every run (reproduced 3/3 clean runs) with
    // "Bad state: Can't re-open a database after closing it" thrown from
    // inside one of those discarded futures — it loses the race against
    // ctx.dispose() below closing the in-memory sqlite connection out from
    // under it, and the resulting unhandled async error surfaces attributed
    // to whichever test happens to be running when it settles. This is a
    // different mechanism than the previous comment here claimed (that one
    // blamed unawaited(_labelEmbedder.resolve(...)), which in this test file
    // is a trivial mocked no-op with no real delay to wait out). Give the
    // discarded schema calls time to finish before the connection closes.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await ctx.dispose();
  });

  test('a missing local file is marked processed without invoking any detector', () async {
    // A remote asset with the matching checksum is required: under the new
    // asset_scan_entity model, "processed" is recorded keyed by the *remote*
    // id, and all three kinds no-op when there's no remote id to key on.
    final user = await ctx.newUser();
    final remote = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'abc');
    final asset = await ctx.newLocalAsset(checksum: 'abc');
    final missingFile = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}.jpg');
    expect(await missingFile.exists(), isFalse);

    sut.enqueue(asset.id, missingFile);
    await sut.start();
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return sut.queue.isNotEmpty;
    });

    verifyNever(() => faceDetector.detect(any()));
    verifyNever(() => textRecognizer.recognize(any()));
    verifyNever(() => imageLabeler.label(any()));

    final rows = await ctx.db
        .customSelect(
          'SELECT kind FROM asset_scan_entity WHERE asset_id = ?',
          variables: [Variable.withString(remote.id)],
        )
        .get();
    final kinds = rows.map((r) => r.data['kind'] as String).toSet();
    expect(kinds, {'face', 'ocr', 'label'});
  });

  test('a missing local file does not wipe real label/OCR data already recorded for its remote asset '
      '— regression for the destructive writeOcrText/replaceLabels calls this branch used to make', () async {
    // Seed real data for the remote asset, as if a prior pass (by this
    // device or the PC importer) had already found something, but that
    // pass's other kind(s) hadn't been attempted yet (or had failed) — the
    // exact case the sweep re-enqueues to retry.
    final user = await ctx.newUser();
    final remote = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'has-real-data');
    final asset = await ctx.newLocalAsset(checksum: 'has-real-data');
    await ctx.db.customStatement(
      "INSERT INTO asset_label_entity (asset_id, label, source, confidence) VALUES (?, 'cat', 'imageLabeler', 0.9)",
      [remote.id],
    );
    await ctx.db.customStatement(
      "INSERT INTO asset_fts (asset_id, ocr_text, labels) VALUES (?, 'hello world', 'cat')",
      [remote.id],
    );

    final missingFile = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}.jpg');
    expect(await missingFile.exists(), isFalse);

    sut.enqueue(asset.id, missingFile);
    await sut.start();
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return sut.queue.isNotEmpty;
    });

    final labelRows = await ctx.db
        .customSelect(
          'SELECT label FROM asset_label_entity WHERE asset_id = ?',
          variables: [Variable.withString(remote.id)],
        )
        .get();
    expect(labelRows.map((r) => r.data['label'] as String), contains('cat'));

    final ftsRow = await ctx.db
        .customSelect(
          'SELECT ocr_text, labels FROM asset_fts WHERE asset_id = ?',
          variables: [Variable.withString(remote.id)],
        )
        .getSingle();
    expect(ftsRow.data['ocr_text'], 'hello world');
    expect(ftsRow.data['labels'], 'cat');

    // Presence is still recorded even though the real data was untouched.
    final scanKinds = await ctx.db
        .customSelect(
          'SELECT kind FROM asset_scan_entity WHERE asset_id = ?',
          variables: [Variable.withString(remote.id)],
        )
        .get();
    expect(scanKinds.map((r) => r.data['kind'] as String).toSet(), {'face', 'ocr', 'label'});
  });

  test('a missing local file with no remote id yet records no scan rows', () async {
    // Without an uploaded counterpart there's no remote id to key a
    // presence row on, so nothing should be written for any kind — this is
    // the "wait for upload" behavior OCR/label now share with face.
    final asset = await ctx.newLocalAsset(checksum: 'no-remote-yet');
    final missingFile = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}.jpg');

    sut.enqueue(asset.id, missingFile);
    await sut.start();
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return sut.queue.isNotEmpty;
    });

    final rows = await ctx.db.customSelect('SELECT kind FROM asset_scan_entity').get();
    expect(rows, isEmpty);
  });

  test('logs a start and finish line for a missing-file pass', () async {
    final asset = await ctx.newLocalAsset(checksum: 'log-missing');
    final missingFile = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}.jpg');

    final records = <LogRecord>[];
    final sub = Logger('MlWorkerService').onRecord.listen(records.add);
    addTearDown(sub.cancel);

    sut.enqueue(asset.id, missingFile);
    await sut.start();
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return sut.queue.isNotEmpty;
    });

    final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
    expect(infoMessages, contains('ML drain: processing ${asset.id} (0 left in queue)'));
    expect(infoMessages, contains('ML drain: finished ${asset.id} (file missing, no results)'));
    expect(sut.queueLength, 0);
  });

  test('logs a start and finish line with result counts for a normal pass', () async {
    // A matching remote asset is required: all three kinds now wait for a
    // resolved remote id before scanning (face already did; OCR/label now
    // do too), so a "normal pass" that actually runs the detectors needs an
    // uploaded counterpart.
    final user = await ctx.newUser();
    await ctx.newRemoteAsset(ownerId: user.id, checksum: 'log-normal');
    final asset = await ctx.newLocalAsset(checksum: 'log-normal');
    final tempDir = await Directory.systemTemp.createTemp('ml_worker_log_test');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/photo.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF]);

    when(() => faceDetector.detect(any())).thenAnswer((_) async => <Rect>[]);
    when(() => embedder.ensureReady()).thenAnswer((_) async {});
    when(() => embedder.isAvailable).thenReturn(false);
    when(() => textRecognizer.recognize(any())).thenAnswer((_) async => 'hello world');
    when(() => imageLabeler.label(any())).thenAnswer((_) async => []);
    when(() => labelEmbedder.resolve(any())).thenAnswer((_) async {});

    final records = <LogRecord>[];
    final sub = Logger('MlWorkerService').onRecord.listen(records.add);
    addTearDown(sub.cancel);

    sut.enqueue(asset.id, file);
    await sut.start();
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return sut.queue.isNotEmpty;
    });

    final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
    expect(infoMessages, contains('ML drain: processing ${asset.id} (0 left in queue)'));
    expect(infoMessages, contains('ML drain: finished ${asset.id} (faces=0 ocrChars=11 labels=0)'));
    expect(sut.queueLength, 0);
  });

  test('pauses between queue items instead of draining a backlog in one uninterrupted burst', () async {
    final asset1 = await ctx.newLocalAsset(checksum: 'a1');
    final asset2 = await ctx.newLocalAsset(checksum: 'a2');
    final missingFile1 = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}_1.jpg');
    final missingFile2 = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}_2.jpg');

    final progressTimestamps = <DateTime>[];
    sut.progress.listen((_) => progressTimestamps.add(DateTime.now()));

    sut.enqueue(asset1.id, missingFile1);
    sut.enqueue(asset2.id, missingFile2);
    await sut.start();
    // Poll on the progress stream, not `queue.isEmpty` — the queue empties
    // as soon as the last item is dequeued, before its DB writes (and the
    // trailing yield) actually finish, which would let tearDown close the
    // database out from under a still-running _drain().
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return progressTimestamps.length < 2;
    });

    expect(progressTimestamps.length, 2);
    expect(
      progressTimestamps[1].difference(progressTimestamps[0]),
      greaterThanOrEqualTo(MlWorkerService.yieldInterval),
    );
  });

  test('awaitIdle completes immediately when nothing is running', () async {
    await sut.awaitIdle().timeout(const Duration(seconds: 1));
  });

  test(
    'awaitIdle blocks until the drain loop has fully finished, not just until the queue looks momentarily empty',
    () async {
      final asset1 = await ctx.newLocalAsset(checksum: 'idle-1');
      final asset2 = await ctx.newLocalAsset(checksum: 'idle-2');
      final missingFile1 = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}_1.jpg');
      final missingFile2 = File('/nonexistent/path/${DateTime.now().microsecondsSinceEpoch}_2.jpg');

      final events = <MlProgress>[];
      final sub = sut.progress.listen(events.add);
      addTearDown(sub.cancel);

      sut.enqueue(asset1.id, missingFile1);
      sut.enqueue(asset2.id, missingFile2);
      await sut.start();

      await sut.awaitIdle().timeout(const Duration(seconds: 5));

      // progress fires once per item, only after that item's processing is
      // fully done (right before ml_worker.service.dart's trailing per-item
      // yield) — a broken awaitIdle() that returned before the drain loop
      // truly finished would observe fewer than 2 events here, even though
      // sut.queue would already look empty.
      expect(events, hasLength(2));
      expect(sut.queue, isEmpty);
    },
  );
}
