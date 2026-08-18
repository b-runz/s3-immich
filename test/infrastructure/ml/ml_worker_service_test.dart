import 'dart:io';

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
    final asset = await ctx.newLocalAsset(checksum: 'log-normal');
    final tempDir = await Directory.systemTemp.createTemp('ml_worker_log_test');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/photo.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF]);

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
}
