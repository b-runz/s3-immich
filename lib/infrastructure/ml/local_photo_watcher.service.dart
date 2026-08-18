import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';

class LocalPhotoWatcherService {
  final MlWorkerService _mlWorker;
  final AssetLabelRepository _labelRepo;
  final DriftLocalAlbumRepository _albumRepo;
  final Logger _log = Logger('LocalPhotoWatcherService');

  final DateTime? _initialCutoff;
  DateTime? _lastChecked;
  bool _watching = false;

  LocalPhotoWatcherService(this._mlWorker, this._labelRepo, this._albumRepo, {DateTime? initialCutoff})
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

  /// Re-enqueues any backed-up local asset whose label pass never completed
  /// (e.g. a prior GCV call failed) — the gallery-change watcher below only
  /// ever sees assets created after it started, so without this sweep a
  /// failed label call is never retried.
  Future<void> sweepUnlabeledAssets() async {
    List<String> ids;
    try {
      ids = await _labelRepo.getUnlabeledAssetIds();
    } catch (e, st) {
      _log.warning('Failed to query unlabeled assets', e, st);
      return;
    }
    _log.info('Label sweep: found ${ids.length} unlabeled asset(s)');
    for (final id in ids) {
      AssetEntity? entity;
      try {
        entity = await AssetEntity.fromId(id);
      } catch (e, st) {
        _log.warning('Failed to resolve asset $id for label sweep', e, st);
        continue;
      }
      if (entity == null) {
        continue;
      }
      await _handleNewAsset(entity);
    }
    _log.info('Label sweep: finished enqueueing ${ids.length} asset(s)');
  }

  Future<void> _onGalleryChange(MethodCall call) async {
    await _processNewPhotos();
  }

  Future<void> _processNewPhotos() async {
    final since = _lastChecked ?? DateTime.now().subtract(const Duration(minutes: 5));
    _lastChecked = DateTime.now();

    // Only ever consider albums you've selected for backup — an asset in
    // some other album is never going to be uploaded, so there's nothing
    // for GCV labeling to attach to.
    Set<String> backupAlbumIds;
    try {
      final backupAlbums = await _albumRepo.getBackupAlbums();
      backupAlbumIds = backupAlbums.map((a) => a.id).toSet();
    } catch (e, st) {
      _log.warning('Failed to load backup album selection', e, st);
      return;
    }
    if (backupAlbumIds.isEmpty) {
      return;
    }

    List<AssetPathEntity> albums;
    try {
      albums = await PhotoManager.getAssetPathList(type: RequestType.image);
    } catch (e, st) {
      _log.warning('Failed to list photo albums', e, st);
      return;
    }

    for (final album in albums) {
      if (!backupAlbumIds.contains(album.id)) {
        continue;
      }
      final count = await album.assetCountAsync;
      if (count == 0) {
        continue;
      }
      final assets = await album.getAssetListRange(start: 0, end: count);
      for (final entity in assets) {
        if (!entity.createDateTime.isAfter(since)) {
          continue;
        }
        await _handleNewAsset(entity);
      }
    }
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
