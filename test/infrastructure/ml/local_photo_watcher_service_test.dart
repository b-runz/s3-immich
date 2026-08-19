import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/infrastructure/ml/local_photo_watcher.service.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';

class MockMlWorkerService extends Mock implements MlWorkerService {}

class MockAssetLabelRepository extends Mock implements AssetLabelRepository {}

class MockDriftLocalAlbumRepository extends Mock implements DriftLocalAlbumRepository {}

void main() {
  setUpAll(() {
    registerFallbackValue(File(''));
  });

  late MockMlWorkerService mlWorker;
  late MockAssetLabelRepository labelRepo;
  late MockDriftLocalAlbumRepository albumRepo;
  late LocalPhotoWatcherService sut;
  late List<LogRecord> records;
  StreamSubscription<LogRecord>? sub;

  setUp(() {
    mlWorker = MockMlWorkerService();
    labelRepo = MockAssetLabelRepository();
    albumRepo = MockDriftLocalAlbumRepository();
    sut = LocalPhotoWatcherService(mlWorker, labelRepo, albumRepo);

    records = [];
    sub = Logger('LocalPhotoWatcherService').onRecord.listen(records.add);
  });

  tearDown(() async {
    await sub?.cancel();
  });

  test('queries all three scan kinds and dedupes an asset id present in more than one', () async {
    when(() => labelRepo.getUnscannedAssetIds('face')).thenAnswer((_) async => ['a', 'b']);
    when(() => labelRepo.getUnscannedAssetIds('ocr')).thenAnswer((_) async => ['b', 'c']);
    when(() => labelRepo.getUnscannedAssetIds('label')).thenAnswer((_) async => ['c', 'd']);

    await sut.sweepUnscannedAssets();

    verify(() => labelRepo.getUnscannedAssetIds('face')).called(1);
    verify(() => labelRepo.getUnscannedAssetIds('ocr')).called(1);
    verify(() => labelRepo.getUnscannedAssetIds('label')).called(1);

    // Union of {a,b} ∪ {b,c} ∪ {c,d} = {a,b,c,d} -- 4 distinct ids, not 6.
    // This is the direct evidence of dedup: sweepUnscannedAssets logs the
    // size of the merged id set, not the sum of the three per-kind lists.
    final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
    expect(infoMessages, contains('Unscanned sweep: found 4 unscanned asset(s)'));
  });

  test('logs a finished-enqueueing line with the deduped count', () async {
    when(() => labelRepo.getUnscannedAssetIds('face')).thenAnswer((_) async => ['a']);
    when(() => labelRepo.getUnscannedAssetIds('ocr')).thenAnswer((_) async => ['a']);
    when(() => labelRepo.getUnscannedAssetIds('label')).thenAnswer((_) async => ['a']);

    await sut.sweepUnscannedAssets();

    final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
    expect(infoMessages, contains('Unscanned sweep: found 1 unscanned asset(s)'));
    expect(infoMessages, contains('Unscanned sweep: finished enqueueing 1 asset(s)'));
  });

  test('a query failure for one kind is logged and does not block the other kinds', () async {
    when(() => labelRepo.getUnscannedAssetIds('face')).thenThrow(Exception('boom'));
    when(() => labelRepo.getUnscannedAssetIds('ocr')).thenAnswer((_) async => ['x']);
    when(() => labelRepo.getUnscannedAssetIds('label')).thenAnswer((_) async => []);

    await sut.sweepUnscannedAssets();

    final warnings = records.where((r) => r.level == Level.WARNING).map((r) => r.message).toList();
    expect(warnings, contains('Failed to query unscanned assets for kind face'));

    final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
    expect(infoMessages, contains('Unscanned sweep: found 1 unscanned asset(s)'));
  });

  test('no assets needing a scan is a quiet, empty sweep', () async {
    when(() => labelRepo.getUnscannedAssetIds(any())).thenAnswer((_) async => []);

    await sut.sweepUnscannedAssets();

    verifyNever(() => mlWorker.enqueue(any(), any()));
    final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
    expect(infoMessages, contains('Unscanned sweep: found 0 unscanned asset(s)'));
  });
}
