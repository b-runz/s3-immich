import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/infrastructure/ml/face_detector.dart';
import 'package:immich_mobile/infrastructure/ml/face_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/label_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/ml/text_recognizer.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/services/s3/s3_service_provider.dart';

final mlWorkerServiceProvider = Provider<MlWorkerService>((ref) {
  final db = ref.watch(driftProvider);
  final s3 = ref.watch(s3ServiceProvider);
  final labelEmbedder = LabelEmbedder(db, http.Client());
  final embedder = OnDeviceFaceEmbedder();
  // ignore: discarded_futures
  embedder.init();
  final service = MlWorkerService(
    OnDeviceFaceDetector(),
    embedder,
    OnDeviceTextRecognizer(),
    GcvImageLabeler(),
    labelEmbedder,
    db,
    s3,
  );
  ref.onDispose(() => service.dispose());
  return service;
});
