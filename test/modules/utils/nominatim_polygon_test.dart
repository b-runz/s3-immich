/// Unit tests for NominatimPlace.containsPoint — pure geometry, no network.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/utils/nominatim.dart';

NominatimPlace _place(Map<String, dynamic>? geojson) {
  return NominatimPlace.fromJson({
    'display_name': 'test',
    'lat': '0',
    'lon': '0',
    'geojson': geojson,
  });
}

void main() {
  group('containsPoint', () {
    test('returns null when there is no polygon geometry', () {
      final place = _place(null);
      expect(place.containsPoint(0, 0), isNull);
    });

    test('returns true for a point inside a simple square Polygon', () {
      final place = _place({
        'type': 'Polygon',
        'coordinates': [
          [
            [-10.0, -10.0],
            [10.0, -10.0],
            [10.0, 10.0],
            [-10.0, 10.0],
            [-10.0, -10.0],
          ],
        ],
      });
      expect(place.containsPoint(0, 0), isTrue);
    });

    test('returns false for a point outside a simple square Polygon', () {
      final place = _place({
        'type': 'Polygon',
        'coordinates': [
          [
            [-10.0, -10.0],
            [10.0, -10.0],
            [10.0, 10.0],
            [-10.0, 10.0],
            [-10.0, -10.0],
          ],
        ],
      });
      expect(place.containsPoint(50, 50), isFalse);
    });

    test('excludes points inside a hole', () {
      final place = _place({
        'type': 'Polygon',
        'coordinates': [
          [
            [-10.0, -10.0],
            [10.0, -10.0],
            [10.0, 10.0],
            [-10.0, 10.0],
            [-10.0, -10.0],
          ],
          [
            [-2.0, -2.0],
            [2.0, -2.0],
            [2.0, 2.0],
            [-2.0, 2.0],
            [-2.0, -2.0],
          ],
        ],
      });
      // Inside the outer ring but inside the hole too.
      expect(place.containsPoint(0, 0), isFalse);
      // Inside the outer ring, outside the hole.
      expect(place.containsPoint(5, 5), isTrue);
    });

    test('MultiPolygon matches a point inside any constituent polygon', () {
      final place = _place({
        'type': 'MultiPolygon',
        'coordinates': [
          [
            [
              [-10.0, -10.0],
              [-5.0, -10.0],
              [-5.0, -5.0],
              [-10.0, -5.0],
              [-10.0, -10.0],
            ],
          ],
          [
            [
              [5.0, 5.0],
              [10.0, 5.0],
              [10.0, 10.0],
              [5.0, 10.0],
              [5.0, 5.0],
            ],
          ],
        ],
      });
      expect(place.containsPoint(-7, -7), isTrue);
      expect(place.containsPoint(7, 7), isTrue);
      expect(place.containsPoint(0, 0), isFalse);
    });

    test(
      'antimeridian-crossing country (Russia-shaped) does not match a point in its bbox '
      'latitude band on the opposite side of the world (Canada) — regression for the '
      'bbox-based search matching Canada photos on a "russia" query',
      () {
        // Two constituent polygons, like Nominatim would return for Russia:
        // a huge western piece (Kaliningrad ~19E to just under 180E) and a
        // small sliver east of the antimeridian (~-180 to -169, Chukotka).
        // The naive bounding box for this shape is lat[41,82] lon[-180,180]
        // (the whole world's longitude), which is what let a Canadian point
        // in that latitude band match. The polygon test must reject it.
        final russiaShaped = _place({
          'type': 'MultiPolygon',
          'coordinates': [
            [
              [
                [19.0, 41.0],
                [179.9, 41.0],
                [179.9, 82.0],
                [19.0, 82.0],
                [19.0, 41.0],
              ],
            ],
            [
              [
                [-180.0, 41.0],
                [-169.0, 41.0],
                [-169.0, 82.0],
                [-180.0, 82.0],
                [-180.0, 41.0],
              ],
            ],
          ],
        });

        // Ottawa, Canada — inside the old whole-world-longitude bbox's
        // latitude band, but nowhere near either real polygon piece.
        expect(russiaShaped.containsPoint(45.4, -75.7), isFalse);

        // Moscow — inside the western piece.
        expect(russiaShaped.containsPoint(55.75, 37.6), isTrue);

        // A point actually inside the Chukotka sliver, east of the
        // antimeridian.
        expect(russiaShaped.containsPoint(66.0, -175.0), isTrue);
      },
    );
  });

  group('NominatimPlace.fromJson geojson parsing', () {
    test('parses a geojson polygon field when present', () {
      final place = NominatimPlace.fromJson({
        'display_name': 'test',
        'lat': '0',
        'lon': '0',
        'geojson': {
          'type': 'Polygon',
          'coordinates': [
            [
              [-1.0, -1.0],
              [1.0, -1.0],
              [1.0, 1.0],
              [-1.0, 1.0],
              [-1.0, -1.0],
            ],
          ],
        },
      });
      expect(place.geojson, isNotNull);
      expect(place.containsPoint(0, 0), isTrue);
    });

    test('geojson is null when absent from the response', () {
      final place = NominatimPlace.fromJson({'display_name': 'test', 'lat': '0', 'lon': '0'});
      expect(place.geojson, isNull);
    });
  });
}
