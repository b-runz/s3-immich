import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';

class LocalPhotoWatcherService {
  final MlWorkerService _mlWorker;
  final AssetLabelRepository _labelRepo;
  // TODO(unified-model): restored in Task 6/7 — DriftLocalAlbumRepository went with the old
  // schema, so the watcher cannot scope itself to the backup-selected albums.
  // final DriftLocalAlbumRepository _albumRepo;
  final Logger _log = Logger('LocalPhotoWatcherService');

  final DateTime? _initialCutoff;
  // ignore: unused_field
  DateTime? _lastChecked;
  bool _watching = false;

  // LocalPhotoWatcherService(this._mlWorker, this._labelRepo, this._albumRepo, {DateTime? initialCutoff})
  LocalPhotoWatcherService(this._mlWorker, this._labelRepo, {DateTime? initialCutoff})
      : _initialCutoff = initialCutoff;

  void start() {
    if (_watching) {
      return;
    }
    _watching = true;
    _lastChecked = _initialCutoff ?? DateTime.now();
    PhotoManager.addChangeCallback(_onGalleryChange);
    PhotoManager.startChangeNotify();
  }

  void stop() {
    if (!_watching) {
      return;
    }
    _watching = false;
    PhotoManager.removeChangeCallback(_onGalleryChange);
    PhotoManager.stopChangeNotify();
  }

  static const _scanKinds = ['face', 'ocr', 'label'];

  /// Re-enqueues any backed-up local asset that still needs a face, OCR, or
  /// label scan (e.g. a prior on-device pass failed or never completed) —
  /// the gallery-change watcher below only ever sees assets created after it
  /// started, so without this sweep a failed/missed scan is never retried.
  ///
  /// An asset can be unscanned for more than one kind at once (e.g. both
  /// face and label), but it's only enqueued once: `_handleNewAsset` below
  /// hands the asset to `MlWorkerService`, whose drain loop already
  /// checks/runs all three kinds per enqueued asset (see
  /// `MlWorkerService._drain`), so enqueueing the same id three times would
  /// just requeue the same work pointlessly.
  Future<void> sweepUnscannedAssets() async {
    final ids = <String>{};
    for (final kind in _scanKinds) {
      try {
        ids.addAll(await _labelRepo.getUnscannedAssetIds(kind));
      } catch (e, st) {
        _log.warning('Failed to query unscanned assets for kind $kind', e, st);
      }
    }
    _log.info('Unscanned sweep: found ${ids.length} unscanned asset(s)');
    for (final id in ids) {
      AssetEntity? entity;
      try {
        entity = await AssetEntity.fromId(id);
      } catch (e, st) {
        _log.warning('Failed to resolve asset $id for unscanned sweep', e, st);
        continue;
      }
      if (entity == null) {
        continue;
      }
      await _handleNewAsset(entity);
    }
    _log.info('Unscanned sweep: finished enqueueing ${ids.length} asset(s)');
  }

  Future<void> _onGalleryChange(MethodCall call) async {
    await _processNewPhotos();
  }

  Future<void> _processNewPhotos() async {
    // TODO(unified-model): restored in Task 6/7 — the backup-album scoping below reads DriftLocalAlbumRepository.
    // final since = _lastChecked ?? DateTime.now().subtract(const Duration(minutes: 5));
    // _lastChecked = DateTime.now();
    //
    // // Only ever consider albums you've selected for backup — an asset in
    // // some other album is never going to be uploaded, so there's nothing
    // // for GCV labeling to attach to.
    // // TODO(unified-model): restored in Task 6/7
    // // Set<String> backupAlbumIds;
    // // try {
    // //   final backupAlbums = await _albumRepo.getBackupAlbums();
    // //   backupAlbumIds = backupAlbums.map((a) => a.id).toSet();
    // // } catch (e, st) {
    // //   _log.warning('Failed to load backup album selection', e, st);
    // //   return;
    // // }
    // // if (backupAlbumIds.isEmpty) {
    // //   return;
    // // }
    // throw UnimplementedError('TODO(unified-model): restored in Task 6/7');
    //
    // List<AssetPathEntity> albums;
    // try {
    // albums = await PhotoManager.getAssetPathList(type: RequestType.image);
    // } catch (e, st) {
    // _log.warning('Failed to list photo albums', e, st);
    // return;
    // }
    //
    // for (final album in albums) {
    // if (!backupAlbumIds.contains(album.id)) {
    // continue;
    // }
    // final count = await album.assetCountAsync;
    // if (count == 0) {
    // continue;
    // }
    // final assets = await album.getAssetListRange(start: 0, end: count);
    // for (final entity in assets) {
    // if (!entity.createDateTime.isAfter(since)) {
    // continue;
    // }
    // await _handleNewAsset(entity);
    // }
    // }
    throw UnimplementedError('TODO(unified-model): restored in Task 6/7');
  }

  Future<void> _handleNewAsset(AssetEntity entity) async {
    final File? file;
    try {
      file = await entity.originFile;
    } catch (e, st) {
      _log.warning('Failed to get origin file for ${entity.id}', e, st);
      return;
    }
    if (file == null) {
      return;
    }

    _mlWorker.enqueue(entity.id, file);
    unawaited(_mlWorker.start());
  }
}
