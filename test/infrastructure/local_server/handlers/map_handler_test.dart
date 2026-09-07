import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/map_handler.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:openapi/api.dart' hide AssetVisibility;

void main() {
  late Drift db;
  late AssetWriter writer;
  late MapHandler handler;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
    handler = MapHandler(db);
  });

  tearDown(() async {
    await db.close();
  });

  List<dynamic> markersFrom(dynamic response) => jsonDecode(response.body) as List<dynamic>;

  group('GET /map/markers', () {
    test('includes an asset with location and a remote_key, excludes one without either', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'c1',
          remoteKey: 'remote/c1.jpg',
          latitude: 48.8566,
          longitude: 2.3522,
          hasLocation: true,
          placeCity: 'Paris',
          placeCountry: 'France',
        ),
      );
      // No location at all.
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c2', remoteKey: 'remote/c2.jpg'));
      // Has location but never backed up (empty remote_key) — mapMarkers requires remote_key != ''.
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c3', latitude: 10.0, longitude: 10.0, hasLocation: true),
      );

      final response = await handler.handle('/map/markers', 'GET', const []);

      expect(response.statusCode, 200);
      final markers = markersFrom(response);
      expect(markers, hasLength(1));
      expect(markers.single['id'], 'remote/c1.jpg');
      expect(markers.single['lat'], 48.8566);
      expect(markers.single['lon'], 2.3522);
      expect(markers.single['city'], 'Paris');
      expect(markers.single['country'], 'France');
    });

    test('isFavorite=true restricts to favorited assets', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'c4',
          remoteKey: 'remote/c4.jpg',
          latitude: 1.0,
          longitude: 1.0,
          hasLocation: true,
          isFavorite: true,
        ),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c5', remoteKey: 'remote/c5.jpg', latitude: 2.0, longitude: 2.0, hasLocation: true),
      );

      final response = await handler.handle('/map/markers', 'GET', const [QueryParam('isFavorite', 'true')]);

      final markers = markersFrom(response);
      expect(markers.map((m) => m['id']), ['remote/c4.jpg']);
    });

    test('isArchived=true includes archived assets, default excludes them', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'c6',
          remoteKey: 'remote/c6.jpg',
          latitude: 3.0,
          longitude: 3.0,
          hasLocation: true,
          visibility: AssetVisibility.archive,
        ),
      );

      final withoutArchived = await handler.handle('/map/markers', 'GET', const []);
      expect(markersFrom(withoutArchived), isEmpty);

      final withArchived = await handler.handle('/map/markers', 'GET', const [QueryParam('isArchived', 'true')]);
      expect(markersFrom(withArchived).map((m) => m['id']), ['remote/c6.jpg']);
    });

    test('an unrecognized route returns an empty JSON array', () async {
      final response = await handler.handle('/map/style.json', 'GET', const []);
      expect(jsonDecode(response.body), []);
    });
  });
}
