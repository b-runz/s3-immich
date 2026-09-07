import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:openapi/api.dart' show QueryParam;
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

/// Handles `/map/markers` from local SQLite via [AssetQueries.mapMarkers] —
/// the same bounding-box-aware query Task 12.4d's `MapFactory` already uses
/// for the interactive map, not a second bounding-box implementation (see
/// [AssetQueries.mapMarkers]'s own doc comment for the exact SQL shape).
///
/// This HTTP route has no bounding-box query parameter at all — mirroring
/// `MapApi.getMapMarkers` (`openapi/lib/api/map_api.dart`), which only ever
/// sends `isFavorite`/`isArchived`/`fileCreatedAfter`/`fileCreatedBefore` —
/// so every call here passes `bounds: null` (unrestricted) to
/// [AssetQueries.mapMarkers]. The live in-app map screen never reaches this
/// handler at all: `providers/infrastructure/map.provider.dart`'s
/// `MapFactory` calls `AssetQueries.mapMarkers` directly, in-process, and is
/// what `presentation/widgets/map/map.state.dart`'s `mapMarkerProvider`
/// actually watches. Tracing `MapApi.getMapMarkers`'s only caller
/// (`services/map.service.dart`) up to its own only caller
/// (`providers/map/map_marker.provider.dart`'s `mapMarkersProvider`) shows
/// *that* provider itself has no reader anywhere in `lib/` — the whole
/// HTTP-backed map path is an orphaned parallel implementation, not the one
/// wired into any screen. Implemented anyway, per this task's file list, so
/// the local-server surface Task 0 deleted is complete and `MapApi` remains
/// usable by any future caller; see the plan's Task 12.5b write-up.
///
/// `fileCreatedAfter`/`fileCreatedBefore` (absolute dates) have no matching
/// filter on [AssetQueries.mapMarkers], which only offers `relativeDays`
/// (relative to now) — a real, documented gap, same "read but not applied"
/// contract `asset_handler.dart`'s class doc comment uses for its own DTO
/// fields with nowhere to go. Harmless in practice: per the trace above,
/// nothing currently calls this route with those parameters set.
class MapHandler {
  final AssetQueries _queries;
  MapHandler(Drift db) : _queries = AssetQueries(db);

  Future<http.Response> handle(String route, String method, List<QueryParam> queryParams) async {
    if (route == '/map/markers' && method == 'GET') {
      return _getMapMarkers(queryParams);
    }
    return http.Response('[]', 200, headers: {'content-type': 'application/json'});
  }

  Future<http.Response> _getMapMarkers(List<QueryParam> queryParams) async {
    final params = {for (final p in queryParams) p.name: p.value};

    final onlyFavorites = params['isFavorite'] == 'true';
    final includeArchived = params['isArchived'] == 'true';

    final rows = await _queries.mapMarkers(onlyFavorites: onlyFavorites, includeArchived: includeArchived);

    final markers = rows
        .map(
          (row) => <String, dynamic>{
            'id': row.remoteKey,
            'lat': row.latitude,
            'lon': row.longitude,
            if (row.placeCity.isNotEmpty) 'city': row.placeCity,
            if (row.placeCountry.isNotEmpty) 'country': row.placeCountry,
            if (row.placeState.isNotEmpty) 'state': row.placeState,
          },
        )
        .toList();

    return http.Response(jsonEncode(markers), 200, headers: {'content-type': 'application/json'});
  }
}
