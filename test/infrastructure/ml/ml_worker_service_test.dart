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
