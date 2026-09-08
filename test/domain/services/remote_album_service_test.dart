import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/providers/album/album_sort_by_options.provider.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';

class MockForegroundUploadService extends Mock implements ForegroundUploadService {}

void main() {
  late Drift db;
  late AssetWriter writer;
  late MockDriftAlbumApiRepository albumApi;
  late MockForegroundUploadService uploadService;
  late RemoteAlbumService service;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
    albumApi = MockDriftAlbumApiRepository();
    uploadService = MockForegroundUploadService();
    service = RemoteAlbumService(albumApi, uploadService, db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertAlbum(String albumId, {String name = ''}) {
    return db.into(db.albumEntity).insert(AlbumEntityCompanion.insert(albumId: albumId, name: Value(name)));
  }

  group('getAll', () {
    test(
      'returns the correct assetCount and thumbnailAssetId (newest member) for overlapping and non-overlapping albums',
      () async {
        await insertAlbum('a1', name: 'Album 1');
        await insertAlbum('a2', name: 'Album 2');

        // c1 -> a1 only; c2 -> both a1 and a2 (the overlap); c3 -> a2 only.
        await writer.upsertAsset(
          const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1', sortTimeUtcMs: 100, albumIds: ['a1']),
        );
        await writer.upsertAsset(
          const GalleryAssetDraft(checksum: 'c2', remoteKey: 'r2', sortTimeUtcMs: 200, albumIds: ['a1', 'a2']),
        );
        await writer.upsertAsset(
          const GalleryAssetDraft(checksum: 'c3', remoteKey: 'r3', sortTimeUtcMs: 300, albumIds: ['a2']),
        );

        final albums = await service.getAll();
        final byId = {for (final a in albums) a.id: a};

        expect(byId['a1']!.assetCount, 2);
        expect(byId['a1']!.thumbnailAssetId, 'r2');

        expect(byId['a2']!.assetCount, 2);
        expect(byId['a2']!.thumbnailAssetId, 'r3');
      },
    );

    test('an album with no members has assetCount 0 and thumbnailAssetId null', () async {
      await insertAlbum('empty');

      final albums = await service.getAll();

      final album = albums.single;
      expect(album.assetCount, 0);
      expect(album.thumbnailAssetId, isNull);
    });

    test('a row belonging to two albums appears correctly in both albums\' results', () async {
      await insertAlbum('a1');
      await insertAlbum('a2');
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1', sortTimeUtcMs: 100, albumIds: ['a1', 'a2']),
      );

      final albums = await service.getAll();
      final byId = {for (final a in albums) a.id: a};

      expect(byId['a1']!.assetCount, 1);
      expect(byId['a1']!.thumbnailAssetId, 'r1');
      expect(byId['a2']!.assetCount, 1);
      expect(byId['a2']!.thumbnailAssetId, 'r1');
    });
  });

  group('sortAlbums', () {
    test('mostRecent/mostOldest order albums by member date, with an empty-member album sorting last', () async {
      await insertAlbum('old');
      await insertAlbum('new');
      await insertAlbum('empty');
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1', sortTimeUtcMs: 100, albumIds: ['old']),
      );
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c2', remoteKey: 'r2', sortTimeUtcMs: 300, albumIds: ['new']),
      );

      final albums = await service.getAll();

      // mostOldest's default order is ascending, so this exercises
      // `_sortByAssetDate`'s raw output directly: dated albums ascending by
      // date, with the empty-member album appended after all dated ones.
      final mostOldest = await service.sortAlbums(albums, AlbumSortMode.mostOldest);
      expect(mostOldest.map((a) => a.id).toList(), ['old', 'new', 'empty']);

      // mostRecent's default order is descending, so `sortAlbums` reverses
      // `_sortByAssetDate`'s ascending-with-empty-last output, putting the
      // empty-member album first and the dated albums newest-first after it.
      final mostRecent = await service.sortAlbums(albums, AlbumSortMode.mostRecent);
      expect(mostRecent.map((a) => a.id).toList(), ['empty', 'new', 'old']);
    });
  });

  group('deleteAlbum', () {
    test('removes the album\'s gallery_album_asset rows via cascade, with no manual cleanup loop', () async {
      await insertAlbum('a1');
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'r1', albumIds: ['a1']));
      // Unlike `getAll`/`get`/`sortAlbums`, `deleteAlbum` does call into the
      // (mocked) API repository, so this needs stubbing.
      when(() => albumApi.deleteAlbum(any())).thenAnswer((_) async {});

      await service.deleteAlbum('a1');

      final memberRows = await (db.select(
        db.galleryAlbumAssetEntity,
      )..where((t) => t.albumId.equals('a1'))).get();
      expect(memberRows, isEmpty);

      final albumRows = await db.select(db.albumEntity).get();
      expect(albumRows, isEmpty);

      // The asset row itself is untouched by the cascade — only its
      // membership row is deleted.
      final assetRows = await db.select(db.galleryAssetEntity).get();
      expect(assetRows, hasLength(1));
    });
  });
}
