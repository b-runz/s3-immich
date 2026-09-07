import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart' show TimelineMapOptions;
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

typedef MapMarkerSource = Future<List<Marker>> Function(LatLngBounds? bounds);

typedef MapQuery = ({MapMarkerSource markerSource});

/// Builds the map pins ([Marker]s) via [AssetQueries.mapMarkers] — the
/// bounding box a viewer pans/zooms to is pushed into SQL on every call,
/// while the rest of [TimelineMapOptions] (favorites/archived/relativeDays)
/// is captured once per [remote] call and reapplied on each bounds change.
/// [ownerIds] is accepted for call-site compatibility with the pre-rewrite
/// per-user filtering (see `TimelineFactory`'s own `timelineUsers`
/// parameters for the same pattern) but unused: this fork has only one
/// local user, so there is no owner to filter by.
class MapFactory {
  final Drift _drift;
  late final AssetQueries _queries = AssetQueries(_drift);

  MapFactory({required Drift drift}) : _drift = drift;

  MapService remote(List<String> ownerIds, [TimelineMapOptions options = const TimelineMapOptions()]) =>
      MapService((markerSource: (bounds) => _markers(options, bounds)));

  Future<List<Marker>> _markers(TimelineMapOptions options, LatLngBounds? bounds) async {
    final rows = await _queries.mapMarkers(
      bounds: bounds,
      onlyFavorites: options.onlyFavorites,
      includeArchived: options.includeArchived,
      relativeDays: options.relativeDays,
    );

    return rows
        .map((row) => Marker(assetId: row.remoteKey, location: LatLng(row.latitude, row.longitude)))
        .toList(growable: false);
  }
}

class MapService {
  final MapMarkerSource _markerSource;

  MapService(MapQuery query) : _markerSource = query.markerSource;

  Future<List<Marker>> Function(LatLngBounds? bounds) get getMarkers => _markerSource;
}
