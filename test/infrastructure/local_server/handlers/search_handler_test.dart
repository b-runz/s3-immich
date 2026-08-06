import 'dart:convert';
import 'dart:typed_data';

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
import 'package:immich_mobile/services/gcv/gcv_config.dart';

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

  Uint8List floatBlob(List<double> values) => Float32List.fromList(values).buffer.asUint8List();

  // Mocks both the Cloud Translation endpoint and the Gemini embedding
  // endpoint, returning a different fixed vector depending on whether the
  // embedded text is [untranslated] or its translation [translated]. Each
  // test must use a query/translation pair no earlier test has already used
  // — SearchHandler's embedding and translation caches are static, so a
  // repeated word would silently return a previous test's cached vector
  // instead of hitting this mock.
  http.Client mockTranslateAndEmbed({
    required String untranslated,
    required String translated,
    required List<double> untranslatedEmbedding,
    required List<double> translatedEmbedding,
  }) => MockClient((request) async {
    if (request.url.host == 'translation.googleapis.com') {
      return http.Response(
        jsonEncode({
          'data': {
            'translations': [
              {'translatedText': translated},
            ],
          },
        }),
        200,
      );
    }
    if (request.url.host == 'generativelanguage.googleapis.com') {
      final requestBody = jsonDecode(request.body) as Map<String, dynamic>;
      final text = ((requestBody['content'] as Map)['parts'] as List).first['text'] as String;
      final values = text == untranslated ? untranslatedEmbedding : translatedEmbedding;
      return http.Response(jsonEncode({'embedding': {'values': values}}), 200);
    }
    return http.Response('[]', 404);
  });

  test('"kat" (Danish, untranslated) surfaces its English-translation "did you mean" suggestion', () async {
    // The "Cat" label's stored embedding sits at [1, 0, 0]. Embedding the
    // untranslated Danish query "kat" lands at [0, 1, 0] (cosine similarity
    // 0, below the suggestion threshold), while embedding its English
    // translation "cat" lands exactly on the label's vector (cosine 1).
    await db.customStatement(
      'INSERT INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)',
      ['Cat', floatBlob([1, 0, 0]), 'gemini-embedding-001', 0],
    );

    final handler = SearchHandler(
      db,
      httpClient: mockTranslateAndEmbed(
        untranslated: 'kat',
        translated: 'cat',
        untranslatedEmbedding: [0, 1, 0],
        translatedEmbedding: [1, 0, 0],
      ),
      loadConfig: () async => const GcvConfig(apiKey: 'test-key'),
    );

    final suggestions = await handler.semanticSuggestions('kat');

    expect(
      suggestions,
      contains('Cat'),
      reason: 'the untranslated query embeds nothing like the label, but its English translation ("cat") does — '
          'suggestions should reuse the same bilingual path as the deterministic search above it',
    );
  });

  test('the pass with the closer neighbour wins outright, discarding the other pass\'s own above-threshold match', () async {
    // "Dog" sits at [1, 0, 0], "Doghouse" at [0, 1, 0]. The untranslated
    // query "hund" embeds to [0, 0.8, 0.6] — a decent, above-threshold match
    // for "Doghouse" (cosine 0.8) but nothing like "Dog" (cosine 0). Its
    // translation "dog" embeds exactly onto "Dog" (cosine 1) — a closer
    // neighbour than the untranslated pass found anywhere. The translated
    // pass should win outright: "Doghouse" must not leak through just
    // because it separately cleared the threshold in the losing pass.
    await db.customStatement(
      'INSERT INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)',
      ['Dog', floatBlob([1, 0, 0]), 'gemini-embedding-001', 0],
    );
    await db.customStatement(
      'INSERT INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)',
      ['Doghouse', floatBlob([0, 1, 0]), 'gemini-embedding-001', 0],
    );

    final handler = SearchHandler(
      db,
      httpClient: mockTranslateAndEmbed(
        untranslated: 'hund',
        translated: 'dog',
        untranslatedEmbedding: [0, 0.8, 0.6],
        translatedEmbedding: [1, 0, 0],
      ),
      loadConfig: () async => const GcvConfig(apiKey: 'test-key'),
    );

    final suggestions = await handler.semanticSuggestions('hund');

    expect(
      suggestions,
      equals(['Dog']),
      reason: 'the translated pass found a closer neighbour (cosine 1.0) than the untranslated pass did anywhere '
          '(its best was 0.8), so the translated pass should win outright rather than being merged label-by-label',
    );
  });
}
