import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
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
    await ctx.dispose();
  });

  test('a missing local file is marked processed without invoking any detector', () async {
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

    final row = await ctx.db.customSelect(
      'SELECT face_processed, ocr_processed, labels_processed FROM local_asset_entity WHERE id = ?',
      variables: [Variable.withString(asset.id)],
    ).getSingle();
    expect(row.data['face_processed'], 1);
    expect(row.data['ocr_processed'], 1);
    expect(row.data['labels_processed'], 1);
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
}
