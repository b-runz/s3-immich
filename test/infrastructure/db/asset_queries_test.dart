import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

void main() {
  late Drift db;
  late AssetWriter writer;
  late AssetQueries queries;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
    queries = AssetQueries(db);
  });

  tearDown(() async {
    await db.close();
  });

  List<String> checksums(List<GalleryAssetEntityData> rows) => rows.map((r) => r.checksum).toList();

  group('timeline', () {
    test('orders newest first and honours limit/offset', () async {
      for (final entry in [('t1', 100), ('t2', 200), ('t3', 300), ('t4', 400), ('t5', 500)]) {
        await writer.upsertAsset(GalleryAssetDraft(checksum: entry.$1, sortTimeUtcMs: entry.$2));
      }

      final firstPage = await queries.timeline(limit: 3);
      expect(checksums(firstPage), ['t5', 't4', 't3']);

      final secondPage = await queries.timeline(limit: 2, offset: 3);
      expect(checksums(secondPage), ['t2', 't1']);
    });

    test('excludes an asset whose visibility is not timeline', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'visible', sortTimeUtcMs: 10));
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'archived', sortTimeUtcMs: 20, visibility: AssetVisibility.archive),
      );

      final rows = await queries.timeline(limit: 200);

      expect(checksums(rows), contains('visible'));
      expect(checksums(rows), isNot(contains('archived')));
    });
  });

  group('search', () {
    test('a bare free-text match finds a photo by its ocr_text', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'ocr1', ocrText: 'invoice total forty dollars'));

      final rows = await queries.search(match: buildMatchExpression(freeText: 'invoice'));

      expect(checksums(rows), contains('ocr1'));
    });

    test('a bare free-text match finds a photo by its label_text', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'label1'));
      await writer.setLabels('label1', [const LabelDraft(text: 'mountain', confidence: 0.9)]);

      final rows = await queries.search(match: buildMatchExpression(freeText: 'mountain'));

      expect(checksums(rows), contains('label1'));
    });

    test('excludes an asset whose visibility is not timeline', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'searchable', ocrText: 'findme'));
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'hidden-one', ocrText: 'findme', visibility: AssetVisibility.hidden),
      );

      final rows = await queries.search(match: buildMatchExpression(freeText: 'findme'));

      expect(checksums(rows), contains('searchable'));
      expect(checksums(rows), isNot(contains('hidden-one')));
    });
  });

  group('byPerson', () {
    test('returns only the photos linked via gallery_face.person_id', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'p1-photo', sortTimeUtcMs: 10));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'p2-photo', sortTimeUtcMs: 20));
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(faceId: 'face-1', checksum: 'p1-photo', personId: const Value('p1')),
          );
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(faceId: 'face-2', checksum: 'p2-photo', personId: const Value('p2')),
          );

      final rows = await queries.byPerson('p1');

      expect(checksums(rows), ['p1-photo']);
    });

    test('an asset with two gallery_face rows for the same person appears once, not duplicated', () async {
      // Two detections of the same person on one photo (e.g. duplicate/burst
      // detection) must not multiply that photo in the person's timeline.
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'group-photo', sortTimeUtcMs: 10));
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(
              faceId: 'face-1',
              checksum: 'group-photo',
              personId: const Value('p1'),
            ),
          );
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(
              faceId: 'face-2',
              checksum: 'group-photo',
              personId: const Value('p1'),
            ),
          );

      final rows = await queries.byPerson('p1');

      expect(checksums(rows), ['group-photo']);
    });
  });

  group('searchWithPerson', () {
    test('returns only the asset matching both the text and the person', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'both', ocrText: 'beach sunset'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'wrong-person', ocrText: 'beach sunset'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'right-person-wrong-text', ocrText: 'mountains'));

      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(faceId: 'face-both', checksum: 'both', personId: const Value('px')),
          );
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(
              faceId: 'face-wrong-person',
              checksum: 'wrong-person',
              personId: const Value('py'),
            ),
          );
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(
              faceId: 'face-right-person',
              checksum: 'right-person-wrong-text',
              personId: const Value('px'),
            ),
          );

      final rows = await queries.searchWithPerson(match: buildMatchExpression(freeText: 'beach'), personId: 'px');

      expect(checksums(rows), ['both']);
    });
  });

  group('byAlbumId', () {
    test('returns only members, newest first, and excludes a non-member', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'alb1'));
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'alb2'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'a1', sortTimeUtcMs: 10, albumIds: ['alb1']));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'a2', sortTimeUtcMs: 20, albumIds: ['alb1']));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'a3', sortTimeUtcMs: 30, albumIds: ['alb2']));

      final rows = await queries.byAlbumId('alb1');

      expect(checksums(rows), ['a2', 'a1']);
    });

    test('an unknown album id returns an empty list', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'alb1'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'z1', albumIds: ['alb1']));

      final rows = await queries.byAlbumId('does-not-exist');

      expect(rows, isEmpty);
    });
  });

  group('searchWithAlbum', () {
    test('returns only the asset matching both the text and the album', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'albX'));
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'albY'));
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'both', ocrText: 'beach sunset', albumIds: ['albX']),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'wrong-album', ocrText: 'beach sunset', albumIds: ['albY']),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'right-album-wrong-text', ocrText: 'mountains', albumIds: ['albX']),
      );

      final rows = await queries.searchWithAlbum(match: buildMatchExpression(freeText: 'beach'), albumId: 'albX');

      expect(checksums(rows), ['both']);
    });

    test('an album match with no text match returns nothing', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'albX'));
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'member-no-text-match', ocrText: 'mountains', albumIds: ['albX']),
      );

      final rows = await queries.searchWithAlbum(match: buildMatchExpression(freeText: 'beach'), albumId: 'albX');

      expect(rows, isEmpty);
    });

    test('an empty album returns nothing even when the text matches elsewhere', () async {
      await db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: 'empty-album'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'not-a-member', ocrText: 'beach sunset'));

      final rows = await queries.searchWithAlbum(
        match: buildMatchExpression(freeText: 'beach'),
        albumId: 'empty-album',
      );

      expect(rows, isEmpty);
    });
  });

  group('backupQueue', () {
    test('returns only backup_state = 0 rows', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'not-backed-up', sortTimeUtcMs: 10, backupState: 0));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'backed-up', sortTimeUtcMs: 20, backupState: 1));

      final rows = await queries.backupQueue(limit: 200);

      expect(checksums(rows), contains('not-backed-up'));
      expect(checksums(rows), isNot(contains('backed-up')));
    });
  });

  group('scanQueue', () {
    test('excludes an asset already at the failure limit', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'needs-scan'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'gave-up'));
      await db.customStatement('UPDATE gallery_asset SET label_failures = 3 WHERE checksum = ?', ['gave-up']);

      final rows = await queries.scanQueue(limit: 200);

      expect(checksums(rows), contains('needs-scan'));
      expect(checksums(rows), isNot(contains('gave-up')));
    });

    test('excludes an asset already scanned', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'already-scanned'));
      await db.customStatement('UPDATE gallery_asset SET label_scanned_at_ms = 1 WHERE checksum = ?', [
        'already-scanned',
      ]);

      final rows = await queries.scanQueue(limit: 200);

      expect(checksums(rows), isNot(contains('already-scanned')));
    });
  });

  group('mapMarkers', () {
    test('excludes an asset outside the bounding box and includes one inside', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'inside',
          remoteKey: 'remote-inside',
          hasLocation: true,
          latitude: 5,
          longitude: 5,
        ),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'outside',
          remoteKey: 'remote-outside',
          hasLocation: true,
          latitude: 50,
          longitude: 50,
        ),
      );

      final rows = await queries.mapMarkers(
        bounds: LatLngBounds(southwest: const LatLng(0, 0), northeast: const LatLng(10, 10)),
      );

      expect(checksums(rows), ['inside']);
    });

    test('a null bounds returns every located, backed-up asset unrestricted', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'far', remoteKey: 'remote-far', hasLocation: true, latitude: -80, longitude: 170),
      );

      final rows = await queries.mapMarkers();

      expect(checksums(rows), contains('far'));
    });

    test('excludes an asset with no location even inside the bounding box', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'no-location', remoteKey: 'remote-no-location'));

      final rows = await queries.mapMarkers(
        bounds: LatLngBounds(southwest: const LatLng(-90, -180), northeast: const LatLng(90, 180)),
      );

      expect(checksums(rows), isNot(contains('no-location')));
    });

    test('excludes a located asset with no remote_key — a marker id must presign as an S3 key', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'not-backed-up', hasLocation: true, latitude: 5, longitude: 5),
      );

      final rows = await queries.mapMarkers(
        bounds: LatLngBounds(southwest: const LatLng(0, 0), northeast: const LatLng(10, 10)),
      );

      expect(checksums(rows), isNot(contains('not-backed-up')));
    });

    test('onlyFavorites excludes a non-favorite located asset', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'fav',
          remoteKey: 'remote-fav',
          hasLocation: true,
          latitude: 5,
          longitude: 5,
          isFavorite: true,
        ),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'not-fav',
          remoteKey: 'remote-not-fav',
          hasLocation: true,
          latitude: 5,
          longitude: 5,
        ),
      );

      final rows = await queries.mapMarkers(onlyFavorites: true);

      expect(checksums(rows), ['fav']);
    });
  });

  group('byLocation', () {
    test('excludes an asset outside the bounding box and includes one inside', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'inside', hasLocation: true, latitude: 5, longitude: 5),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'outside', hasLocation: true, latitude: 50, longitude: 50),
      );

      final rows = await queries.byLocation(southLat: 0, northLat: 10, westLon: 0, eastLon: 10);

      expect(checksums(rows), ['inside']);
    });

    test('excludes an asset with no location even inside the bounding box', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'no-location'));

      final rows = await queries.byLocation(southLat: -90, northLat: 90, westLon: -180, eastLon: 180);

      expect(checksums(rows), isNot(contains('no-location')));
    });

    test('does not require a remote_key — a not-yet-uploaded asset is still findable by GPS', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'local-only', hasLocation: true, latitude: 5, longitude: 5),
      );

      final rows = await queries.byLocation(southLat: 0, northLat: 10, westLon: 0, eastLon: 10);

      expect(checksums(rows), ['local-only']);
    });

    test('excludes an asset whose visibility is not timeline', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'archived', hasLocation: true, latitude: 5, longitude: 5, visibility: AssetVisibility.archive),
      );

      final rows = await queries.byLocation(southLat: 0, northLat: 10, westLon: 0, eastLon: 10);

      expect(checksums(rows), isEmpty);
    });

    test('a longitude range crossing the antimeridian (westLon > eastLon) wraps around', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'east-of-dateline', hasLocation: true, latitude: 5, longitude: 179),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'west-of-dateline', hasLocation: true, latitude: 5, longitude: -179),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'not-near-dateline', hasLocation: true, latitude: 5, longitude: 0),
      );

      final rows = await queries.byLocation(southLat: 0, northLat: 10, westLon: 170, eastLon: -170);

      expect(checksums(rows), containsAll(['east-of-dateline', 'west-of-dateline']));
      expect(checksums(rows), isNot(contains('not-near-dateline')));
    });
  });

  group('onThisDay', () {
    int localMs(int year, int month, int day) => DateTime(year, month, day, 12).toUtc().millisecondsSinceEpoch;

    test('includes an asset from today\'s month/day in a prior year', () async {
      await writer.upsertAsset(
        GalleryAssetDraft(checksum: 'two-years-ago', remoteKey: 'r1', sortTimeUtcMs: localMs(2024, 9, 7)),
      );

      final rows = await queries.onThisDay(today: DateTime(2026, 9, 7));

      expect(checksums(rows), contains('two-years-ago'));
    });

    test('excludes an asset from a different month/day', () async {
      await writer.upsertAsset(
        GalleryAssetDraft(checksum: 'different-day', remoteKey: 'r2', sortTimeUtcMs: localMs(2020, 6, 1)),
      );

      final rows = await queries.onThisDay(today: DateTime(2026, 9, 7));

      expect(checksums(rows), isNot(contains('different-day')));
    });

    test('excludes an asset from the current year even if the month/day matches', () async {
      await writer.upsertAsset(
        GalleryAssetDraft(checksum: 'this-year', remoteKey: 'r3', sortTimeUtcMs: localMs(2026, 9, 7)),
      );

      final rows = await queries.onThisDay(today: DateTime(2026, 9, 7));

      expect(checksums(rows), isNot(contains('this-year')));
    });

    test('excludes a matching asset with no remote_key — memories only ever show backed-up photos', () async {
      await writer.upsertAsset(GalleryAssetDraft(checksum: 'not-backed-up', sortTimeUtcMs: localMs(2024, 9, 7)));

      final rows = await queries.onThisDay(today: DateTime(2026, 9, 7));

      expect(checksums(rows), isNot(contains('not-backed-up')));
    });
  });

  group('single-row lookups', () {
    test('byRemoteKey finds the correct row and returns null for an unknown key', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'r1', remoteKey: 'remote-key-1'));

      final found = await queries.byRemoteKey('remote-key-1');
      final missing = await queries.byRemoteKey('does-not-exist');

      expect(found?.checksum, 'r1');
      expect(missing, isNull);
    });

    test('byLocalId finds the correct row and returns null for an unknown key', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'l1', localId: 'local-key-1'));

      final found = await queries.byLocalId('local-key-1');
      final missing = await queries.byLocalId('does-not-exist');

      expect(found?.checksum, 'l1');
      expect(missing, isNull);
    });

    test('byChecksum finds the correct row and returns null for an unknown checksum', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'k1'));

      final found = await queries.byChecksum('k1');
      final missing = await queries.byChecksum('does-not-exist');

      expect(found?.checksum, 'k1');
      expect(missing, isNull);
    });
  });

  group('buildMatchExpression', () {
    test('only freeText set folds it and produces one bare clause', () {
      expect(buildMatchExpression(freeText: 'Café Beach'), 'cafe beach');
    });

    test('only name set produces a folded name_normalized clause', () {
      expect(buildMatchExpression(name: 'IMG_4821.HEIC'), 'name_normalized : img 4821 heic');
    });

    test('both criteria set are ANDed together', () {
      expect(
        buildMatchExpression(freeText: 'Café Beach', name: 'IMG_4821.HEIC'),
        'cafe beach AND name_normalized : img 4821 heic',
      );
    });

    test('calling with no criteria throws rather than producing an ambiguous match-everything query', () {
      expect(() => buildMatchExpression(), throwsArgumentError);
    });
  });
}
