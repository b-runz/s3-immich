import 'package:immich_mobile/domain/models/map.model.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

typedef MapMarkerSource = Future<List<Marker>> Function(LatLngBounds? bounds);

typedef MapQuery = ({MapMarkerSource markerSource});

// TODO(unified-model): restored in Task 6/7 — DriftMapRepository and TimelineMapOptions went
// with the old schema, so MapFactory has no query source to build a MapService from.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

class MapFactory {
  // final DriftMapRepository _mapRepository;

  // const MapFactory({required this._mapRepository});
  const MapFactory();

  // MapService remote(List<String> ownerIds, TimelineMapOptions options) =>
  //     MapService(_mapRepository.remote(ownerIds, options));
  MapService remote(List<String> ownerIds) => throw UnimplementedError(_unimplemented);
}

class MapService {
  final MapMarkerSource _markerSource;

  MapService(MapQuery query) : _markerSource = query.markerSource;

  Future<List<Marker>> Function(LatLngBounds? bounds) get getMarkers => _markerSource;
}
