import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_mapper.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';
import 'package:openapi/api.dart' as openapi;

const _jsonHeaders = {'content-type': 'application/json'};

/// The HTTP-shaped `/assets/*` surface `LocalApiClient` dispatches to
/// in-process. `LocalApiClient.invokeAPI` overrides the base `ApiClient`
/// method entirely, so the base class's `serializeAsync(body)` step
/// (`openapi/lib/api_client.dart`) never runs: [body] arrives here as the
/// actual generated DTO instance (`AssetBulkDeleteDto`, `AssetBulkUpdateDto`,
/// ...) the repository built, never a JSON string or a decoded `Map`. Every
/// route below that reads a body checks for that DTO type directly.
///
/// Grepping every caller of `AssetsApi`/`AssetApiRepository`
/// (`lib/repositories/asset_api.repository.dart`) shows three routes
/// actually matter in this app:
///
/// - `GET /assets/{id}` — `AssetApiRepository.getAssetMIMEType` (via
///   `AssetsApi.getAssetInfo`), which reads `originalMimeType` off the
///   response.
/// - `DELETE /assets` — `AssetApiRepository.delete`, called from
///   `ActionService.deleteRemoteAndLocal`/`trash` for a hard delete.
/// - `PUT /assets` — `AssetApiRepository.updateFavorite`/`updateVisibility`/
///   `updateLocation`/`updateDateTime`, called from `ActionService`'s
///   favorite/unfavorite, archive/unArchive/moveToLockFolder/
///   removeFromLockFolder, `updateLocation`, and `updateDateTime` — i.e. the
///   favorite star, the archive/lock actions, and the location/date-time
///   editors in the asset-details UI. None of these callers read the
///   response body (`Future<void>`), so the response shape here can stay
///   minimal, but the write itself is real: `AssetWriter.updateFields`.
///
/// Everything else `AssetsApi` exposes (`PUT /assets/{id}`, `POST
/// /assets/{id}/edits`, `DELETE /assets/{id}/edits`,
/// `/assets/{id}/thumbnail`, `/assets/{id}/original`, `/assets/statistics`,
/// `/assets/copy`, `/assets/jobs`, `/assets/bulk-upload-check`,
/// `/assets/{id}/metadata`, `/assets/{id}/ocr`) has NO caller anywhere in
/// `lib/` — thumbnail/original bytes never reach this handler at all,
/// `RemoteImageRequest`
/// (`lib/infrastructure/loaders/remote_image_request.dart`) fetches them
/// straight from S3 — so those routes get a harmless no-op response rather
/// than invented persistence.
///
/// `id` in every `/assets/{id}...` route is a `remote_key`
/// (`RemoteAsset.id`, see `asset_mapper.dart`), which is an S3 key and may
/// contain `/`. So the id is never "the second path segment" — it's
/// everything after `/assets/` with a known trailing subresource (if any)
/// stripped off the end.
class AssetHandler {
  final AssetQueries _queries;
  final AssetWriter _writer;
  final S3Service _s3;

  AssetHandler(Drift db, this._s3) : _queries = AssetQueries(db), _writer = AssetWriter(db);

  /// Trailing path segments that mark a URL as "not asset CRUD" even though
  /// it lives under `/assets/{id}/...` — see the class doc comment for why
  /// none of these have a real caller today. Recognizing them here (instead
  /// of only ever reading `segments[1]` the way the pre-rewrite handler did)
  /// keeps a call like `DELETE /assets/{id}/edits` from being misread as
  /// "delete the asset whose id is everything up to the last `/`" — the old
  /// per-segment approach could not tell those apart once `id` itself
  /// contains slashes.
  static const _knownSubresources = ['thumbnail', 'original', 'edits', 'metadata', 'ocr', 'video'];

  Future<http.Response> handle(String route, String method, Object? body) async {
    if (route == '/assets') {
      if (method == 'DELETE') {
        return _bulkDelete(body);
      }
      if (method == 'PUT') {
        return _bulkUpdate(body);
      }
      return http.Response('[]', 200, headers: _jsonHeaders);
    }

    if (!route.startsWith('/assets/')) {
      return http.Response('{}', 200, headers: _jsonHeaders);
    }

    final rest = route.substring('/assets/'.length);
    if (rest.isEmpty) {
      return http.Response('{}', 200, headers: _jsonHeaders);
    }

    final isSubresource = _knownSubresources.any((s) => rest == s || rest.endsWith('/$s'));
    if (isSubresource) {
      // No caller reaches any of these today — see the class doc comment —
      // so this is a harmless stub, never asset CRUD.
      return http.Response('{}', 200, headers: _jsonHeaders);
    }

    final id = rest;
    switch (method) {
      case 'GET':
        return _getAsset(id);
      case 'PUT':
        // No-op update, matching the pre-rewrite handler: `AssetWriter` has
        // no generic per-field setter for description/rating, and no caller
        // reads anything from this response besides the asset shape itself.
        return _getAsset(id);
      case 'DELETE':
        return _deleteOne(id);
      default:
        return http.Response('{}', 200, headers: _jsonHeaders);
    }
  }

  Future<http.Response> _getAsset(String id) async {
    final row = await _queries.byRemoteKey(id);
    if (row == null) {
      return http.Response('{}', 404, headers: _jsonHeaders);
    }
    return http.Response(jsonEncode(_toJson(row)), 200, headers: _jsonHeaders);
  }

  Future<http.Response> _deleteOne(String id) async {
    await _deleteByRemoteKey(id);
    return http.Response('{}', 200, headers: _jsonHeaders);
  }

  Future<http.Response> _bulkDelete(Object? body) async {
    if (body is openapi.AssetBulkDeleteDto) {
      for (final id in body.ids) {
        await _deleteByRemoteKey(id);
      }
    }
    return http.Response('{}', 200, headers: _jsonHeaders);
  }

  /// The real write behind `PUT /assets` — see the class doc comment for
  /// which four `AssetBulkUpdateDto` fields have a caller
  /// (`isFavorite`/`visibility`/`latitude`+`longitude`/`dateTimeOriginal`).
  /// `description`/`rating`/`timeZone`/`duplicateId`/`dateTimeRelative` are
  /// part of the DTO but have no caller in this app, so they are read but
  /// intentionally not applied.
  Future<http.Response> _bulkUpdate(Object? body) async {
    if (body is openapi.AssetBulkUpdateDto) {
      for (final id in body.ids) {
        await _applyBulkUpdate(id, body);
      }
    }
    return http.Response('[]', 200, headers: _jsonHeaders);
  }

  Future<void> _applyBulkUpdate(String remoteKey, openapi.AssetBulkUpdateDto update) async {
    final row = await _queries.byRemoteKey(remoteKey);
    if (row == null) {
      return;
    }

    final fields = <String, Object?>{};
    if (update.isFavorite != null) {
      fields['is_favorite'] = update.isFavorite;
    }
    if (update.visibility != null) {
      fields['visibility'] = _visibilityIndexFromApi(update.visibility!);
    }
    if (update.latitude != null && update.longitude != null) {
      fields['latitude'] = update.latitude!.toDouble();
      fields['longitude'] = update.longitude!.toDouble();
      fields['has_location'] = true;
    }
    if (update.dateTimeOriginal != null) {
      final parsed = DateTime.tryParse(update.dateTimeOriginal!);
      if (parsed != null) {
        fields['sort_time_utc_ms'] = parsed.toUtc().millisecondsSinceEpoch;
      }
    }

    if (fields.isNotEmpty) {
      await _writer.updateFields(row.checksum, fields);
    }
  }

  /// Maps the openapi `AssetVisibility` DTO enum to the domain
  /// `AssetVisibility` enum's storage index — the same index
  /// `intEnum<AssetVisibility>()` persists in the `visibility` column, so
  /// this must agree with [_visibilityString]'s reverse mapping.
  int _visibilityIndexFromApi(openapi.AssetVisibility v) {
    switch (v.value) {
      case 'archive':
        return AssetVisibility.archive.index;
      case 'hidden':
        return AssetVisibility.hidden.index;
      case 'locked':
        return AssetVisibility.locked.index;
      case 'timeline':
      default:
        return AssetVisibility.timeline.index;
    }
  }

  /// Looks the asset up by its `remote_key`, deletes the `gallery_asset` row
  /// via `AssetWriter.deleteAsset` (checksum-keyed — children cascade, FTS
  /// follows the Task 3 trigger), then deletes exactly the non-empty S3 keys
  /// that call returned. No bucket listing, no extension guessing: every
  /// key an asset could own is already a column on its own row.
  Future<void> _deleteByRemoteKey(String remoteKey) async {
    final row = await _queries.byRemoteKey(remoteKey);
    if (row == null) {
      return;
    }
    final keys = await _writer.deleteAsset(row.checksum);
    if (!_s3.isConfigured) {
      return;
    }
    for (final key in keys) {
      await _s3.deleteObject(key).catchError((_) {});
    }
  }

  Map<String, dynamic> _toJson(GalleryAssetEntityData row) {
    final asset = toDomainWithExif(row);
    final exifJson = _exifJson(asset.exifInfo);

    return {
      'checksum': asset.checksum ?? '',
      'createdAt': asset.createdAt.toUtc().toIso8601String(),
      'duration': asset.durationMs,
      'exifInfo': exifJson,
      'fileCreatedAt': asset.createdAt.toUtc().toIso8601String(),
      'fileModifiedAt': asset.updatedAt.toUtc().toIso8601String(),
      'hasMetadata': exifJson != null,
      'height': asset.height,
      'id': asset.id,
      'isArchived': asset.visibility == AssetVisibility.archive,
      'isEdited': asset.isEdited,
      'isFavorite': asset.isFavorite,
      'isOffline': false,
      'isTrashed': asset.isTrashed,
      'libraryId': null,
      'livePhotoVideoId': asset.livePhotoVideoId,
      'localDateTime': asset.createdAt.toUtc().toIso8601String(),
      'originalFileName': asset.name,
      if (row.mimeType.isNotEmpty) 'originalMimeType': row.mimeType,
      'originalPath': asset.name,
      'ownerId': asset.ownerId,
      'people': const [],
      'tags': const [],
      'thumbhash': asset.thumbHash,
      'type': _typeString(asset.type),
      'updatedAt': asset.updatedAt.toUtc().toIso8601String(),
      'visibility': _visibilityString(asset.visibility),
      'width': asset.width,
    };
  }

  /// `null` when [info] carries nothing an `ExifResponseDto` would show —
  /// `AssetResponseDto.exifInfo` is optional, and a row with no real EXIF
  /// data (a bare local-discovery upsert with no scan/upload having run
  /// yet) shouldn't claim `hasMetadata: true`.
  Map<String, dynamic>? _exifJson(ExifInfo info) {
    final json = <String, dynamic>{};
    if (info.city != null) {
      json['city'] = info.city;
    }
    if (info.country != null) {
      json['country'] = info.country;
    }
    if (info.state != null) {
      json['state'] = info.state;
    }
    if (info.make != null) {
      json['make'] = info.make;
    }
    if (info.model != null) {
      json['model'] = info.model;
    }
    if (info.lens != null) {
      json['lensModel'] = info.lens;
    }
    if (info.iso != null) {
      json['iso'] = info.iso;
    }
    if (info.f != null) {
      json['fNumber'] = info.f;
    }
    if (info.mm != null) {
      json['focalLength'] = info.mm;
    }
    if (info.fileSize != null) {
      json['fileSizeInByte'] = info.fileSize;
    }
    if (info.latitude != null) {
      json['latitude'] = info.latitude;
    }
    if (info.longitude != null) {
      json['longitude'] = info.longitude;
    }
    if (info.exposureTime.isNotEmpty) {
      json['exposureTime'] = info.exposureTime;
    }
    return json.isEmpty ? null : json;
  }

  /// domain `AssetVisibility` enum: timeline, hidden, archive, locked —
  /// mirrors the openapi `AssetVisibility` DTO's string values exactly.
  String _visibilityString(AssetVisibility v) {
    switch (v) {
      case AssetVisibility.timeline:
        return 'timeline';
      case AssetVisibility.hidden:
        return 'hidden';
      case AssetVisibility.archive:
        return 'archive';
      case AssetVisibility.locked:
        return 'locked';
    }
  }

  /// domain `AssetType` enum: other, image, video, audio — mirrors the
  /// openapi `AssetTypeEnum` DTO's string values exactly.
  String _typeString(AssetType t) {
    switch (t) {
      case AssetType.image:
        return 'IMAGE';
      case AssetType.video:
        return 'VIDEO';
      case AssetType.audio:
        return 'AUDIO';
      case AssetType.other:
        return 'OTHER';
    }
  }
}
