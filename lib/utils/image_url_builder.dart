import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:openapi/api.dart';

// Returns the S3 object key for the asset's original file.
// RemoteImageRequest presigns this key before fetching.
String getOriginalUrlForRemoteId(final String id, {bool edited = true}) {
  return id;
}

// Returns the S3 object key for the requested asset media size.
// RemoteImageRequest presigns this key before fetching.
//
// This fork only ever uploads two derivatives: the original and a small
// `.thumbs/` thumbnail — there is no separate "preview"/"fullsize" file.
// Any size other than `thumbnail` must therefore resolve to the original,
// or callers requesting a higher-quality "preview" than the thumbnail
// (e.g. the asset viewer's progressive load) would silently get the same
// tiny thumbnail back and never see the full-resolution image.
String getThumbnailUrlForRemoteId(
  final String id, {
  AssetMediaSize type = AssetMediaSize.thumbnail,
  bool edited = true,
  String? thumbhash,
}) {
  if (type != AssetMediaSize.thumbnail) {
    return getOriginalUrlForRemoteId(id, edited: edited);
  }
  return '.thumbs/$id';
}

String getPlaybackUrlForRemoteId(final String id) {
  return '${Store.get(StoreKey.serverEndpoint)}/assets/$id/video/playback?';
}

String getFaceThumbnailUrl(final String? faceAssetId) {
  if (faceAssetId == null || faceAssetId.isEmpty) {
    return '';
  }
  return '.thumbs/$faceAssetId';
}
