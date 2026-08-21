import 'dart:math';

import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';

class MediumFactory {
  final Drift _db;

  const MediumFactory(Drift db) : _db = db;

  LocalAlbum localAlbum({
    String? id,
    String? name,
    DateTime? updatedAt,
    int? assetCount,
    BackupSelection? backupSelection,
    bool? isIosSharedAlbum,
  }) {
    final random = Random();

    return LocalAlbum(
      id: id ?? '${random.nextInt(1000000)}',
      name: name ?? 'Album ${random.nextInt(1000000)}',
      updatedAt: updatedAt ?? DateTime.fromMillisecondsSinceEpoch(random.nextInt(1000000000)),
      assetCount: assetCount ?? random.nextInt(100),
      backupSelection: backupSelection ?? BackupSelection.none,
      isIosSharedAlbum: isIosSharedAlbum ?? false,
    );
  }

  LocalAsset localAsset({
    String? id,
    String? name,
    String? checksum,
    AssetType? type,
    DateTime? createdAt,
    DateTime? updatedAt,
    int? width,
    int? height,
    int? durationMs,
    bool? isFavorite,
    int? orientation,
    AssetPlaybackStyle? playbackStyle,
    DateTime? adjustmentTime,
    double? latitude,
    double? longitude,
    bool? isEdited,
  }) {
    final random = Random();

    return LocalAsset(
      id: id ?? '${random.nextInt(1000000)}',
      name: name ?? 'Asset ${random.nextInt(1000000)}.jpg',
      checksum: checksum,
      type: type ?? AssetType.image,
      createdAt: createdAt ?? DateTime.fromMillisecondsSinceEpoch(random.nextInt(1000000000)),
      updatedAt: updatedAt ?? DateTime.fromMillisecondsSinceEpoch(random.nextInt(1000000000)),
      width: width ?? random.nextInt(4000),
      height: height ?? random.nextInt(4000),
      durationMs: durationMs,
      isFavorite: isFavorite ?? false,
      orientation: orientation ?? 0,
      playbackStyle: playbackStyle ?? AssetPlaybackStyle.image,
      adjustmentTime: adjustmentTime,
      latitude: latitude,
      longitude: longitude,
      isEdited: isEdited ?? false,
    );
  }

  T getRepository<T>() {
    switch (T) {
      case const (DriftLocalAlbumRepository):
        return DriftLocalAlbumRepository(_db) as T;
      default:
        throw Exception('Unknown repository: $T');
    }
  }
}
