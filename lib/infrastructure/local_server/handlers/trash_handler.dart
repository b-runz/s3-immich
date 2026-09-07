import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

const _jsonHeaders = {'content-type': 'application/json'};

/// This fork has no trashcan — see the design spec's Non-Goals. `gallery_asset`
/// carries no `deleted_at` column and `AssetWriter.deleteAsset`
/// (`lib/infrastructure/db/asset_writer.dart`) is a hard delete with nothing
/// upstream of it that ever marks a row "trashed" instead of removing it.
/// So every route here answers as if the trash is permanently empty and
/// every trash action already succeeded — there is no database state to
/// read or change, which is why [_db] is unused (kept only so
/// `LocalApiClient`'s call site matches every other handler's shape).
///
/// Real callers, from `AssetApiRepository`
/// (`lib/repositories/asset_api.repository.dart`): `restoreTrash` ->
/// `POST /trash/restore/assets`, `emptyTrash` -> `POST /trash/empty`,
/// `restoreAllTrash` -> `POST /trash/restore`. `GET /trash` has no generated
/// client method today, but is handled the same way for API-shape
/// completeness in case a future listing call reaches this handler.
class TrashHandler {
  // ignore: unused_field
  final Drift _db;
  TrashHandler(this._db);

  Future<http.Response> handle(String route, String method, Object? body) async {
    if (route == '/trash' && method == 'GET') {
      return http.Response(
        jsonEncode({'items': const [], 'nextPage': null, 'total': 0, 'hasNextPage': false}),
        200,
        headers: _jsonHeaders,
      );
    }

    if (method == 'POST' &&
        (route == '/trash/empty' || route == '/trash/restore' || route == '/trash/restore/assets')) {
      // TrashResponseDto shape: {'count': int}. Always 0 — nothing was ever
      // in the trash to empty or restore under this schema.
      return http.Response(jsonEncode({'count': 0}), 200, headers: _jsonHeaders);
    }

    return http.Response('{}', 200, headers: _jsonHeaders);
  }
}
