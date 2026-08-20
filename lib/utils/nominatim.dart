import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

final _log = Logger('Nominatim');

class NominatimPlace {
  const NominatimPlace({
    required this.displayName,
    required this.lat,
    required this.lon,
    this.name,
    this.nameEn,
    this.nameDa,
    this.country,
    this.boundingBox,
    this.geojson,
  });

  factory NominatimPlace.fromJson(Map<String, dynamic> json) {
    List<double>? bbox;
    final raw = json['boundingbox'];
    if (raw is List && raw.length == 4) {
      bbox = raw.map((e) => double.parse(e.toString())).toList();
    }
    final namedetails = json['namedetails'] as Map<String, dynamic>?;
    final address = json['address'] as Map<String, dynamic>?;
    return NominatimPlace(
      displayName: json['display_name'] as String,
      name: json['name'] as String?,
      nameEn: namedetails?['name:en'] as String?,
      nameDa: namedetails?['name:da'] as String?,
      country: address?['country'] as String?,
      lat: double.parse(json['lat'] as String),
      lon: double.parse(json['lon'] as String),
      boundingBox: bbox,
      geojson: json['geojson'] as Map<String, dynamic>?,
    );
  }

  final String displayName;

  // The place's own name in whatever language Nominatim's index considers
  // its native/default name (e.g. "Россия" for Russia, without an explicit
  // accept-language request) — distinct from [displayName], which appends
  // administrative context (e.g. "Catalunya, España").
  final String? name;

  // English/Danish names from Nominatim's `namedetails` (requires
  // `namedetails=1` on the request), matching this app's bilingual scope —
  // see `_translateSourceLanguage` in search_handler.dart. [name] alone isn't
  // enough to recognise a query as "the user searched for this place": it's
  // typically in the place's native script/language regardless of what
  // language the user typed in (e.g. "russia" would need to match against
  // "Россия"), so an English or Danish query needs these instead.
  final String? nameEn;
  final String? nameDa;

  // The place's country in English, e.g. "Spain", "Russia" — only populated
  // when [searchNominatim] was called with addressDetails: true and
  // acceptLanguage: 'en'. Used to disambiguate same-named places in "did you
  // mean" suggestions (see SearchHandler.placeSuggestions).
  final String? country;

  /// Whether [query] (trimmed, case-insensitive) names this place exactly —
  /// in its native name or its English/Danish name — as opposed to merely
  /// prefix-matching it the way Nominatim's own search does (e.g. "cat"
  /// prefix-matches "Catalonia"/"Catalonien" but doesn't name it exactly).
  bool matchesExactName(String query) {
    final normalized = query.trim().toLowerCase();
    for (final candidate in [name, nameEn, nameDa]) {
      if (candidate != null && candidate.trim().toLowerCase() == normalized) return true;
    }
    return false;
  }

  final double lat;
  final double lon;

  // [southLat, northLat, westLon, eastLon]
  final List<double>? boundingBox;

  // Raw GeoJSON Polygon/MultiPolygon geometry, when Nominatim was asked for
  // polygon_geojson=1 and the place has an area (rather than being a bare
  // point, e.g. a POI or a place with no known boundary).
  final Map<String, dynamic>? geojson;

  /// Whether ([lat], [lon]) falls within this place's polygon boundary.
  ///
  /// Returns null when there's no polygon geometry to test against (a
  /// point-like result, or [geojson] wasn't requested/available) — callers
  /// should fall back to [boundingBox] in that case.
  ///
  /// A plain rectangular [boundingBox] check breaks down for countries whose
  /// territory crosses the antimeridian (Russia, Fiji, USA w/ Alaska, ...):
  /// Nominatim reports the bbox longitude range as the full -180..180, since
  /// the shape touches both edges of the map. That turns "search for Russia"
  /// into "any longitude, latitude 41-82", which happens to cover most of
  /// populated Canada too. Testing against the actual polygon rings (which
  /// Nominatim splits at the antimeridian into separate pieces) doesn't have
  /// that failure mode.
  bool? containsPoint(double lat, double lon) {
    final gj = geojson;
    if (gj == null) return null;

    final coordinates = gj['coordinates'];
    switch (gj['type']) {
      case 'Polygon':
        if (coordinates is! List) return null;
        return _pointInPolygonRings(lat, lon, coordinates);
      case 'MultiPolygon':
        if (coordinates is! List) return null;
        for (final polygon in coordinates) {
          if (polygon is List && _pointInPolygonRings(lat, lon, polygon)) {
            return true;
          }
        }
        return false;
      default:
        // Point, LineString, etc. — no area to test containment against.
        return null;
    }
  }

  static bool _pointInPolygonRings(double lat, double lon, List<dynamic> rings) {
    if (rings.isEmpty || rings.first is! List) return false;
    if (!_pointInRing(lat, lon, rings.first as List)) return false;
    // Remaining rings are holes: inside any of them means outside the polygon.
    for (var i = 1; i < rings.length; i++) {
      final hole = rings[i];
      if (hole is List && _pointInRing(lat, lon, hole)) return false;
    }
    return true;
  }

  /// Ray-casting point-in-polygon test. [ring] is a list of [lon, lat] pairs.
  /// Assumes the ring doesn't itself cross the antimeridian — true for
  /// Nominatim's output, which splits multi-part shapes into separate rings
  /// exactly to avoid that.
  static bool _pointInRing(double lat, double lon, List<dynamic> ring) {
    var inside = false;
    for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      final pi = ring[i] as List;
      final pj = ring[j] as List;
      final xi = (pi[0] as num).toDouble();
      final yi = (pi[1] as num).toDouble();
      final xj = (pj[0] as num).toDouble();
      final yj = (pj[1] as num).toDouble();

      final crosses = (yi > lat) != (yj > lat);
      if (crosses && lon < (xj - xi) * (lat - yi) / (yj - yi) + xi) {
        inside = !inside;
      }
    }
    return inside;
  }
}

/// Searches Nominatim (OpenStreetMap) for places matching [query].
///
/// Pass a custom [client] for testing; otherwise a one-shot client is used.
///
/// [addressDetails] and [acceptLanguage] are off by default so the
/// auto-search path's request (and therefore its results) stay unchanged —
/// only SearchHandler.placeSuggestions opts into them, to get an English
/// country name for disambiguating same-named places.
Future<List<NominatimPlace>> searchNominatim(
  String query, {
  http.Client? client,
  bool addressDetails = false,
  String? acceptLanguage,
}) async {
  final ownClient = client == null;
  final c = client ?? http.Client();
  try {
    final uri = Uri.https(
      'nominatim.openstreetmap.org',
      '/search',
      {
        'q': query,
        'format': 'json',
        'limit': '5',
        'polygon_geojson': '1',
        // Fetches per-language name variants (name:en, name:da, ...) so
        // callers can recognise a query as exactly naming a place regardless
        // of which of this app's two languages the user typed it in — see
        // [NominatimPlace.matchesExactName].
        'namedetails': '1',
        // Simplification tolerance in degrees (~1.1km at the equator). Large
        // countries can otherwise return tens of thousands of polygon
        // points, which is both a slow parse and overkill for "is this
        // photo's GPS point in this country" — a ~1km border fuzz is a
        // non-issue for that.
        'polygon_threshold': '0.01',
        if (addressDetails) 'addressdetails': '1',
        if (acceptLanguage != null) 'accept-language': acceptLanguage,
      },
    );
    final response = await c
        .get(
          uri,
          headers: {'User-Agent': 'immich-mobile/1.0 (https://github.com/immich-app/immich)'},
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return [];
    final body = jsonDecode(response.body);
    if (body is! List) return [];
    return body
        .whereType<Map<String, dynamic>>()
        .map(NominatimPlace.fromJson)
        .toList();
  } on TimeoutException {
    _log.warning('Nominatim request timed out for query "$query"');
    return [];
  } finally {
    if (ownClient) c.close();
  }
}
