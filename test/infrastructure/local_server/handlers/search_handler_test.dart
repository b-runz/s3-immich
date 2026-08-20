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
import 'package:immich_mobile/infrastructure/ml/ocr_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

void main() {
  late Drift db;

  setUp(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await LabelMlSchema.ensureSchema(db);
    await OcrMlSchema.ensureSchema(db);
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

  final guggenheimResponse = jsonEncode([
    {
      "name": "Guggenheim Museum",
      "namedetails": {"name:en": "Guggenheim Museum"},
      "address": {"country": "United States"},
      "lat": "40.7830",
      "lon": "-73.9590",
      "display_name": "Guggenheim Museum, New York, United States",
      "boundingbox": ["40.78", "40.79", "-73.96", "-73.95"],
    },
    {
      "name": "Guggenheim",
      "address": {"country": "Australia"},
      "lat": "-33.68",
      "lon": "151.22",
      "display_name": "Guggenheim, Terrey Hills, Australia",
      "boundingbox": ["-33.69", "-33.67", "151.21", "151.23"],
    },
    {
      "name": "Guggenheim",
      "address": {"country": "United States"},
      "lat": "44.32",
      "lon": "-74.13",
      "display_name": "Guggenheim, Franklin County, United States",
      "boundingbox": ["44.31", "44.33", "-74.14", "-74.12"],
    },
    {
      "name": "Bilboko Guggenheim museoa",
      "namedetails": {"name:en": "Guggenheim Museum Bilbao"},
      "address": {"country": "Spain"},
      "lat": "43.2688",
      "lon": "-2.9340",
      "display_name": "Bilboko Guggenheim museoa, Bilbao, Spain",
      "boundingbox": ["43.26", "43.27", "-2.94", "-2.93"],
    },
    {
      "name": "Guggenheim",
      "address": {"country": "Russia"},
      "lat": "59.93",
      "lon": "30.33",
      "display_name": "Guggenheim, Saint Petersburg, Russia",
      "boundingbox": ["59.92", "59.94", "30.32", "30.34"],
    },
  ]);

  test('placeSuggestions dedupes same-named candidates and adds a country qualifier', () async {
    final handler = SearchHandler(db, httpClient: mockNominatimFor('nominatim.openstreetmap.org', guggenheimResponse));

    final suggestions = await handler.placeSuggestions('guggenheim');

    expect(
      suggestions,
      equals([
        ('Guggenheim Museum (United States)', 'Guggenheim Museum'),
        ('Guggenheim Museum Bilbao (Spain)', 'Guggenheim Museum Bilbao'),
      ]),
      reason: 'the three candidates literally named "Guggenheim" (Australia footpath, rural-NY service road, '
          'St. Petersburg bar) all case-insensitively equal the query itself, and matchesExactName() is '
          'case-insensitive too, so re-suggesting the bare query would produce a dead-end chip that resubmits '
          'to the exact same result the deterministic auto-search path already reaches for this query',
    );
  });

  test('placeSuggestions filters out a candidate that case-insensitively equals the query itself', () async {
    final selfMatchResponse = jsonEncode([
      {
        "name": "Denmark",
        "address": {"country": "Denmark"},
        "lat": "56.26",
        "lon": "9.50",
        "display_name": "Denmark",
        "boundingbox": ["54.5", "57.9", "8.0", "15.5"],
      },
    ]);
    final handler = SearchHandler(db, httpClient: mockNominatimFor('nominatim.openstreetmap.org', selfMatchResponse));

    final suggestions = await handler.placeSuggestions('denmark');

    expect(
      suggestions,
      isEmpty,
      reason: 'the only candidate is named exactly "Denmark", case-insensitively identical to the query "denmark" '
          'the user already typed — suggesting it back would be a no-op tap',
    );
  });

  test('placeSuggestions skips the network entirely for a too-short query', () async {
    final handler = SearchHandler(
      db,
      httpClient: MockClient((request) async => throw Exception('should not be called for a 2-char query')),
    );

    final suggestions = await handler.placeSuggestions('ca');

    expect(suggestions, isEmpty);
  });

  test('placeSuggestions returns an empty list, never throws, when Nominatim errors', () async {
    final handler = SearchHandler(
      db,
      httpClient: MockClient((request) async => http.Response('Internal Server Error', 500)),
    );

    final suggestions = await handler.placeSuggestions('guggenheim');

    expect(suggestions, isEmpty);
  });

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

  // A photographed receipt with OCR text indexed into asset_fts, keyed by the
  // remote id — mirrors what OcrMlSchema.writeOcrText produces once an
  // asset's remote id is known.
  Future<void> insertReceiptWithOcrText(String ocrText) async {
    await db
        .into(db.userEntity)
        .insert(UserEntityCompanion.insert(id: 'user-1', email: 'user-1@test.dev', name: 'User 1'));
    await db
        .into(db.remoteAssetEntity)
        .insert(
          RemoteAssetEntityCompanion.insert(
            id: 'asset-3',
            name: 'receipt.jpg',
            type: AssetType.image,
            checksum: 'checksum-3',
            ownerId: 'user-1',
            visibility: AssetVisibility.timeline,
            createdAt: drift.Value(DateTime(2023, 1, 1)),
            updatedAt: drift.Value(DateTime(2023, 1, 1)),
          ),
        );
    await db.customStatement(
      "INSERT INTO asset_fts(asset_id, ocr_text, labels) VALUES (?, ?, '')",
      ['asset-3', ocrText],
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

  test('a search term matching asset_fts.ocr_text (keyed by remote id) returns that asset', () async {
    await insertReceiptWithOcrText('Total: 42.00 Coffee Shop Receipt');
    final body = await search('coffee', httpClient: mockNominatimFor('nominatim.openstreetmap.org', '[]'));
    final items = (body['assets'] as Map<String, dynamic>)['items'] as List;
    expect(items, hasLength(1));
    expect(items.first['id'], 'asset-3');
  });

  test('a search term containing FTS5 special characters does not throw and yields no OCR matches', () async {
    await insertReceiptWithOcrText('Total: 42.00 Coffee Shop Receipt');
    // '"' alone is invalid FTS5 query syntax when passed raw to MATCH — it must
    // be escaped/quoted safely rather than throwing an uncaught fts5 syntax error.
    final body = await search('"hello', httpClient: mockNominatimFor('nominatim.openstreetmap.org', '[]'));
    final items = (body['assets'] as Map<String, dynamic>)['items'] as List;
    expect(items, isEmpty);
  });

  test('a legitimate OCR match still succeeds when the query contains an FTS5 special character (hyphen)', () async {
    // Proves the phrase-escaping doesn't just fall back to "no results" for any
    // special character — a query that legitimately contains one (unlike a bare
    // stray quote) still finds its match once safely quoted as an FTS5 phrase.
    await insertReceiptWithOcrText('Invoice for e-commerce order #4471');
    final body = await search('e-commerce', httpClient: mockNominatimFor('nominatim.openstreetmap.org', '[]'));
    final items = (body['assets'] as Map<String, dynamic>)['items'] as List;
    expect(items, hasLength(1));
    expect(items.first['id'], 'asset-3');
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
