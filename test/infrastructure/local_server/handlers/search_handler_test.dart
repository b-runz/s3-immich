import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/entities/remote_asset.entity.drift.dart';
import 'package:immich_mobile/infrastructure/entities/user.entity.drift.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/search_handler.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;

  setUp(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await LabelMlSchema.ensureSchema(db);
  });

  tearDown(() async {
    await db.close();
  });

  // Mirrors Nominatim's real response for "cat" — its top hit is the
  // Catalunya region (a "state"-level administrative boundary), not
  // anything cat-related.
  final catalunyaResponse = jsonEncode([
    {
      "place_id": 1,
      "licence": "x",
      "osm_type": "relation",
      "osm_id": 1,
      "lat": "41.85",
      "lon": "1.57",
      "category": "boundary",
      "type": "administrative",
      "place_rank": 8,
      "importance": 0.76,
      "addresstype": "state",
      "name": "Catalunya",
      "display_name": "Catalunya, España",
      "boundingbox": ["40.5229822", "42.8615226", "0.1594133", "3.3222508"],
    },
  ]);

  // Mirrors Nominatim's real response for "russia" — native name is
  // Cyrillic, with the English/Danish names only available via namedetails.
  final russiaResponse = jsonEncode([
    {
      "place_id": 2,
      "licence": "x",
      "osm_type": "relation",
      "osm_id": 2,
      "lat": "64.68",
      "lon": "97.74",
      "category": "boundary",
      "type": "administrative",
      "place_rank": 4,
      "importance": 0.93,
      "addresstype": "country",
      "name": "Россия",
      "display_name": "Россия",
      "namedetails": {"name": "Россия", "name:en": "Russia", "name:da": "Rusland"},
      "boundingbox": ["41.0", "82.0", "19.0", "180.0"],
    },
  ]);

  http.Client mockNominatimFor(String host, String body) =>
      MockClient((request) async {
    final headers = {'content-type': 'application/json; charset=utf-8'};
    return request.url.host == host ? http.Response(body, 200, headers: headers) : http.Response('[]', 404, headers: headers);
  });

  http.Client mockNominatim() => mockNominatimFor('nominatim.openstreetmap.org', catalunyaResponse);

  // A cathedral in Barcelona (41.404, 2.175) — inside Catalunya's bbox but
  // with no cat-related label.
  Future<void> insertBarcelonaCathedral() async {
    await db
        .into(db.userEntity)
        .insert(UserEntityCompanion.insert(id: 'user-1', email: 'user-1@test.dev', name: 'User 1'));
    await db
        .into(db.remoteAssetEntity)
        .insert(
          RemoteAssetEntityCompanion.insert(
            id: 'asset-1',
            name: 'PXL_20240529_144648005.jpg',
            type: AssetType.image,
            checksum: 'checksum-1',
            ownerId: 'user-1',
            visibility: AssetVisibility.timeline,
            createdAt: drift.Value(DateTime(2024, 5, 29)),
            updatedAt: drift.Value(DateTime(2024, 5, 29)),
          ),
        );
    await db.customStatement(
      'INSERT INTO remote_exif_entity (asset_id, latitude, longitude) VALUES (?, ?, ?)',
      ['asset-1', 41.404, 2.175],
    );
    await db.customStatement(
      "INSERT INTO asset_label_entity (asset_id, label, source, confidence) VALUES (?, 'Cathedral', 'ml', 0.9)",
      ['asset-1'],
    );
  }

  // A church in Moscow (55.75, 37.62) — inside Russia's bbox.
  Future<void> insertMoscowChurch() async {
    await db
        .into(db.userEntity)
        .insert(UserEntityCompanion.insert(id: 'user-1', email: 'user-1@test.dev', name: 'User 1'));
    await db
        .into(db.remoteAssetEntity)
        .insert(
          RemoteAssetEntityCompanion.insert(
            id: 'asset-2',
            name: 'IMG_20190722_160031.jpg',
            type: AssetType.image,
            checksum: 'checksum-2',
            ownerId: 'user-1',
            visibility: AssetVisibility.timeline,
            createdAt: drift.Value(DateTime(2019, 7, 22)),
            updatedAt: drift.Value(DateTime(2019, 7, 22)),
          ),
        );
    await db.customStatement(
      'INSERT INTO remote_exif_entity (asset_id, latitude, longitude) VALUES (?, ?, ?)',
      ['asset-2', 55.75, 37.62],
    );
    await db.customStatement(
      "INSERT INTO asset_label_entity (asset_id, label, source, confidence) VALUES (?, 'Church', 'ml', 0.9)",
      ['asset-2'],
    );
  }

  Future<Map<String, dynamic>> search(String query, {http.Client? httpClient}) async {
    final handler = SearchHandler(db, httpClient: httpClient);
    final response = await handler.handle('/search/smart', 'POST', {'query': query});
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  test('"cat" does not surface a Barcelona cathedral via place search', () async {
    await insertBarcelonaCathedral();
    final body = await search('cat', httpClient: mockNominatim());
    final items = (body['assets'] as Map<String, dynamic>)['items'] as List;
    expect(items, isEmpty, reason: 'a photo geotagged in Catalunya should not match "cat" just because Nominatim '
        'resolves the query prefix to the Catalunya region');
  });

  test('exact place name "catalunya" still returns assets geotagged there', () async {
    await insertBarcelonaCathedral();
    final body = await search('catalunya', httpClient: mockNominatim());
    final items = (body['assets'] as Map<String, dynamic>)['items'] as List;
    expect(items, hasLength(1));
    expect(items.first['id'], 'asset-1');
  });

  test('"russia" (English) still matches via namedetails even though the native name is Cyrillic', () async {
    await insertMoscowChurch();
    final body = await search('russia', httpClient: mockNominatimFor('nominatim.openstreetmap.org', russiaResponse));
    final items = (body['assets'] as Map<String, dynamic>)['items'] as List;
    expect(items, hasLength(1), reason: 'name:en from namedetails should match the English query');
    expect(items.first['id'], 'asset-2');
  });

  test('"rusland" (Danish) matches the same place via its Danish namedetails name', () async {
    await insertMoscowChurch();
    final body = await search(
      'rusland',
      httpClient: mockNominatimFor('nominatim.openstreetmap.org', russiaResponse),
    );
    final items = (body['assets'] as Map<String, dynamic>)['items'] as List;
    expect(items, hasLength(1), reason: 'name:da from namedetails should match the Danish query');
    expect(items.first['id'], 'asset-2');
  });
}
