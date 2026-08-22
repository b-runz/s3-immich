import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';

class MockMlWorkerService extends Mock implements MlWorkerService {}

class MockAssetLabelRepository extends Mock implements AssetLabelRepository {}

class MockDriftLocalAlbumRepository extends Mock implements DriftLocalAlbumRepository {}

void main() {
  late MockMlWorkerService mlWorker;
  late MockAssetLabelRepository labelRepo;
  late MockDriftLocalAlbumRepository albumRepo;

  setUp(() {
    mlWorker = MockMlWorkerService();
    labelRepo = MockAssetLabelRepository();
    albumRepo = MockDriftLocalAlbumRepository();
    when(() => labelRepo.getUnscannedAssetIds(any())).thenAnswer((_) async => []);
  });

  test('sweepUnscannedMlAssets queries all three scan kinds via the given dependencies', () async {
    await sweepUnscannedMlAssets(mlWorker, labelRepo, albumRepo);

    verify(() => labelRepo.getUnscannedAssetIds('face')).called(1);
    verify(() => labelRepo.getUnscannedAssetIds('ocr')).called(1);
    verify(() => labelRepo.getUnscannedAssetIds('label')).called(1);
  });
}
