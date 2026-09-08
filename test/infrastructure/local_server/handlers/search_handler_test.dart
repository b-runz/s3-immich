import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/search_handler.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:openapi/api.dart';

void main() {
  late Drift db;
  late AssetWriter writer;
  late SearchHandler handler;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
    handler = SearchHandler(db);
  });

  tearDown(() async {
    await db.close();
  });

  List<dynamic> items(http.Response response) {
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return (json['assets'] as Map<String, dynamic>)['items'] as List<dynamic>;
  }

  group('/search/metadata (free text)', () {
    test('a filename match is found and a non-matching asset is excluded', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c1', name: 'sunrise_beach.jpg', remoteKey: 'remote/c1.jpg'),
      );
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c2', name: 'unrelated.jpg', remoteKey: 'remote/c2.jpg'));

      final response = await handler.handle(
        '/search/metadata',
        'POST',
        MetadataSearchDto(originalFileName: 'sunrise'),
      );

      expect(response.statusCode, 200);
      final results = items(response);
      expect(results, hasLength(1));
      expect(results.single['id'], 'remote/c1.jpg');
      expect(results.single['checksum'], 'c1');
    });

    test('matches label text via SmartSearchDto.query', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c3', name: 'a.jpg', remoteKey: 'remote/c3.jpg'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c4', name: 'b.jpg', remoteKey: 'remote/c4.jpg'));
      await writer.setLabels('c3', [const LabelDraft(text: 'train', confidence: 0.9)]);

      final response = await handler.handle('/search/smart', 'POST', SmartSearchDto(query: 'train'));

      final results = items(response);
      expect(results.map((r) => r['id']), ['remote/c3.jpg']);
    });

    test('an empty query returns an empty result rather than every asset', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c5', remoteKey: 'remote/c5.jpg'));

      final response = await handler.handle('/search/metadata', 'POST', MetadataSearchDto());

      expect(items(response), isEmpty);
    });
  });

  group('/search/smart (person scoped)', () {
    Future<void> insertFace({required String checksum, required String personId}) async {
      await db.customStatement(
        "INSERT INTO gallery_face (face_id, checksum, person_id) VALUES (?, ?, ?)",
        ['face-$checksum', checksum, personId],
      );
    }

    test('personIds alone (no free text) uses AssetQueries.byPerson', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c6', remoteKey: 'remote/c6.jpg'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c7', remoteKey: 'remote/c7.jpg'));
      await insertFace(checksum: 'c6', personId: 'person-1');

      final response = await handler.handle('/search/smart', 'POST', SmartSearchDto(personIds: ['person-1']));

      final results = items(response);
      expect(results.map((r) => r['id']), ['remote/c6.jpg']);
    });

    test('personIds combined with free text intersects both', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c8', name: 'dog.jpg', remoteKey: 'remote/c8.jpg'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c9', name: 'dog.jpg', remoteKey: 'remote/c9.jpg'));
      await insertFace(checksum: 'c8', personId: 'person-2');
      await insertFace(checksum: 'c9', personId: 'person-3');

      final response = await handler.handle(
        '/search/smart',
        'POST',
        SmartSearchDto(query: 'dog', personIds: ['person-2']),
      );

      final results = items(response);
      expect(results.map((r) => r['id']), ['remote/c8.jpg']);
    });
  });

  group('/search/smart (place/GPS)', () {
    // Mirrors Nominatim's real response for "cat" — its top hit is the
    // Catalunya region (a "state"-level administrative boundary), not
    // anything cat-related.
    final catalunyaResponse = jsonEncode([
      {
        "name": "Catalunya",
        "display_name": "Catalunya, España",
        "lat": "41.85",
        "lon": "1.57",
        "boundingbox": ["40.5229822", "42.8615226", "0.1594133", "3.3222508"],
      },
    ]);

    // Mirrors Nominatim's real response for "russia" — native name is
    // Cyrillic, with the English/Danish names only available via namedetails.
    final russiaResponse = jsonEncode([
      {
        "name": "Россия",
        "display_name": "Россия",
        "namedetails": {"name": "Россия", "name:en": "Russia", "name:da": "Rusland"},
        "lat": "64.68",
        "lon": "97.74",
        "boundingbox": ["41.0", "82.0", "19.0", "180.0"],
      },
    ]);

    http.Client mockNominatim(String body) =>
        MockClient((request) async => http.Response(body, 200, headers: {'content-type': 'application/json'}));

    // A cathedral in Barcelona (41.404, 2.175) — inside Catalunya's bbox but
    // with no cat-related label or filename.
    Future<void> insertBarcelonaCathedral() => writer.upsertAsset(
      const GalleryAssetDraft(
        checksum: 'barcelona',
        name: 'PXL_20240529_144648005.jpg',
        remoteKey: 'remote/barcelona.jpg',
        hasLocation: true,
        latitude: 41.404,
        longitude: 2.175,
      ),
    );

    // A church in Moscow (55.75, 37.62) — inside Russia's bbox.
    Future<void> insertMoscowChurch() => writer.upsertAsset(
      const GalleryAssetDraft(
        checksum: 'moscow',
        name: 'IMG_20190722_160031.jpg',
        remoteKey: 'remote/moscow.jpg',
        hasLocation: true,
        latitude: 55.75,
        longitude: 37.62,
      ),
    );

    Future<List<dynamic>> search(String query, http.Client httpClient) async {
      final h = SearchHandler(db, httpClient: httpClient);
      final response = await h.handle('/search/smart', 'POST', SmartSearchDto(query: query));
      return items(response);
    }

    test('"cat" does not surface a Barcelona cathedral via place search', () async {
      await insertBarcelonaCathedral();

      final results = await search('cat', mockNominatim(catalunyaResponse));

      expect(
        results,
        isEmpty,
        reason: 'a photo geotagged in Catalunya should not match "cat" just because Nominatim '
            'resolves the query prefix to the Catalunya region',
      );
    });

    test('exact place name "catalunya" returns an asset geotagged there with no other match', () async {
      await insertBarcelonaCathedral();

      final results = await search('catalunya', mockNominatim(catalunyaResponse));

      expect(results.map((r) => r['id']), ['remote/barcelona.jpg']);
    });

    test('"russia" (English) matches via namedetails even though the native name is Cyrillic', () async {
      await insertMoscowChurch();

      final results = await search('russia', mockNominatim(russiaResponse));

      expect(
        results.map((r) => r['id']),
        ['remote/moscow.jpg'],
        reason: 'name:en from namedetails should match the English query',
      );
    });

    test('"rusland" (Danish) matches the same place via its Danish namedetails name', () async {
      await insertMoscowChurch();

      final results = await search('rusland', mockNominatim(russiaResponse));

      expect(results.map((r) => r['id']), ['remote/moscow.jpg']);
    });

    test('a place match and a text match for the same query are merged without duplicates', () async {
      await insertMoscowChurch();
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'labelled-russia', name: 'stamp.jpg', remoteKey: 'remote/stamp.jpg'),
      );
      await writer.setLabels('labelled-russia', [const LabelDraft(text: 'russia', confidence: 0.9)]);

      // Distinct casing from the other "russia" tests above: `_bboxCache` is
      // keyed by the raw (un-lowercased) query string, so reusing the exact
      // same literal would silently reuse the previous test's cached result
      // instead of exercising this test's own mock client.
      final results = await search('Russia', mockNominatim(russiaResponse));

      expect(results.map((r) => r['id']).toSet(), {'remote/moscow.jpg', 'remote/stamp.jpg'});
    });

    test('a Nominatim error degrades to the text-only results rather than throwing', () async {
      await insertMoscowChurch();
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'labelled-russia', name: 'stamp.jpg', remoteKey: 'remote/stamp.jpg'),
      );
      await writer.setLabels('labelled-russia', [const LabelDraft(text: 'russia', confidence: 0.9)]);

      // Distinct casing again — see the comment above.
      final results = await search('RUSSIA', MockClient((request) async => http.Response('error', 500)));

      expect(results.map((r) => r['id']), ['remote/stamp.jpg']);
    });
  });

  group('/search/suggestions and /search/explore', () {
    test('return an empty list', () async {
      final response = await handler.handle('/search/suggestions', 'GET', null);
      expect(jsonDecode(response.body), []);
    });
  });
}
