import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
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

  group('/search/suggestions and /search/explore', () {
    test('return an empty list', () async {
      final response = await handler.handle('/search/suggestions', 'GET', null);
      expect(jsonDecode(response.body), []);
    });
  });
}
