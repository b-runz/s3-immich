import 'dart:convert';

import 'package:drift/drift.dart' hide Column;
import 'package:http/http.dart' as http;
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

/// Handles `/albums/*` against the unified schema's `album` table (metadata)
/// plus `gallery_asset.album_tokens` (membership, via
/// [AssetQueries.byAlbumId] — no join table exists under this schema, see
/// `lib/domain/services/remote_album.service.dart`'s class doc comment).
///
/// This handler must NOT construct `RemoteAlbumService` (or its
/// `DriftAlbumApiRepository`): that service is the CALLER of this local
/// "server" (its `_albumApiRepository` holds an `AlbumsApi` that ultimately
/// invokes `LocalApiClient.invokeAPI`, which routes `/albums/*` right back
/// here) — instantiating it from inside the handler it calls would recurse.
/// So this reads/writes `album`/`gallery_asset` directly, the same way
/// `asset_handler.dart` goes straight at `AssetQueries`/`AssetWriter` rather
/// than through `AssetApiRepository`.
///
/// `_createAlbum`/`_updateAlbum` are unchanged from the pre-rewrite handler
/// (`git show 442babfa:lib/infrastructure/local_server/handlers/album_handler.dart`):
/// a stub create response and a pass-through re-read. Per
/// `RemoteAlbumService`'s own class doc comment, this was *never* the real
/// persistence path for album metadata even before Task 0 — `_createAlbum`
/// returned a stub and `_updateAlbum` was already a pass-through — the
/// actual local write happens in `RemoteAlbumService.createAlbum`/
/// `updateAlbum` via `_drift.albumEntity` directly, after this stub
/// response comes back. Restoring that exact old shape here, not inventing
/// new persistence this task wasn't asked for.
class AlbumHandler {
  final Drift _db;
  final AssetQueries _queries;

  AlbumHandler(this._db) : _queries = AssetQueries(_db);

  Future<http.Response> handle(String route, String method, Object? body) async {
    final segments = route.split('/').where((s) => s.isNotEmpty).toList();
    // segments[0] == 'albums'

    if (segments.length == 1) {
      if (method == 'GET') {
        return await _listAlbums();
      }
      if (method == 'POST') {
        return await _createAlbum(body);
      }
      return http.Response('[]', 200);
    }

    final id = segments[1];

    switch (method) {
      case 'GET':
        return await _getAlbum(id);
      case 'PATCH':
        return await _updateAlbum(id, body);
      case 'DELETE':
        return await _deleteAlbum(id);
      default:
        return http.Response('{}', 200);
    }
  }

  Future<http.Response> _listAlbums() async {
    final albums = await _db.albumEntity.select().get();
    final json = albums.map(_rowToJson).toList();
    return http.Response(jsonEncode(json), 200, headers: {'content-type': 'application/json'});
  }

  Future<http.Response> _getAlbum(String id) async {
    final row = await (_db.albumEntity.select()..where((t) => t.albumId.equals(id))).getSingleOrNull();
    if (row == null) {
      return http.Response('{}', 404);
    }

    final members = await _queries.byAlbumId(id, limit: 1000000);

    final albumJson = _rowToJson(row);
    albumJson['assetCount'] = members.length;
    return http.Response(jsonEncode(albumJson), 200, headers: {'content-type': 'application/json'});
  }

  Future<http.Response> _createAlbum(Object? body) async {
    // No-op: return empty album stub — see the class doc comment for why
    // this handler never persists album metadata itself.
    final now = DateTime.now().toUtc().toIso8601String();
    return http.Response(
      jsonEncode({
        'albumName': 'New Album',
        'albumThumbnailAssetId': null,
        'albumUsers': [],
        'assetCount': 0,
        'contributorCounts': [],
        'createdAt': now,
        'description': '',
        'hasSharedLink': false,
        'id': 'new-album-stub',
        'isActivityEnabled': true,
        'shared': false,
        'updatedAt': now,
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  Future<http.Response> _updateAlbum(String id, Object? body) async {
    return await _getAlbum(id);
  }

  Future<http.Response> _deleteAlbum(String id) async {
    await (_db.albumEntity.delete()..where((t) => t.albumId.equals(id))).go();
    return http.Response('{}', 200);
  }

  Map<String, dynamic> _rowToJson(AlbumEntityData row) {
    return {
      'albumName': row.name,
      'albumThumbnailAssetId': null,
      'albumUsers': [],
      'assetCount': 0,
      'contributorCounts': [],
      'createdAt': _unpersistedTimestamp,
      'description': '',
      'hasSharedLink': false,
      'id': row.albumId,
      'isActivityEnabled': false,
      'order': 'desc',
      'shared': false,
      'updatedAt': _unpersistedTimestamp,
    };
  }

  // `AlbumEntity` carries only `albumId`/`name` (see
  // `remote_album.service.dart`'s class doc comment) — there is no real
  // created/updated timestamp to report, so this handler uses the same fixed
  // sentinel `RemoteAlbumService`/`DriftPeopleService` use for a model field
  // with nothing to back it, rather than a fresh `DateTime.now()` that would
  // make repeated reads of the same album compare unequal.
  static final _unpersistedTimestamp = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true).toIso8601String();
}
