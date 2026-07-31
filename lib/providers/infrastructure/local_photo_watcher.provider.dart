import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/infrastructure/ml/local_photo_watcher.service.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/ml_worker.provider.dart';

final localPhotoWatcherServiceProvider = Provider<LocalPhotoWatcherService>((ref) {
  final mlWorker = ref.watch(mlWorkerServiceProvider);
  final db = ref.watch(driftProvider);
  final labelRepo = AssetLabelRepository(db);
  final albumRepo = ref.watch(localAlbumRepository);
  final service = LocalPhotoWatcherService(mlWorker, labelRepo, albumRepo);
  ref.onDispose(service.stop);
  service.start();
  unawaited(service.sweepUnlabeledAssets());
  return service;
});
