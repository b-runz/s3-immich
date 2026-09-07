import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/local_album.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:mocktail/mocktail.dart';

import '../service.mock.dart';

void main() {
  late Drift db;
  late MockNativeSyncApi nativeSyncApi;
  late LocalAlbumService sut;

  PlatformAlbum album(String id, {String? name, bool isCloud = false, int assetCount = 0, int? updatedAt}) {
    return PlatformAlbum(id: id, name: name ?? id, isCloud: isCloud, assetCount: assetCount, updatedAt: updatedAt);
  }

  setUpAll(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: DriftStoreRepository(db));
  });

  setUp(() async {
    nativeSyncApi = MockNativeSyncApi();
    sut = LocalAlbumService(nativeSyncApi: nativeSyncApi);
    // Every prefs test starts from a clean slate — StoreService is a process-wide singleton
    // (see `domain/services/store.service.dart`'s own doc comment), so a value written by one
    // test would otherwise bleed into the next.
    await Store.delete(StoreKey.localAlbumPrefsJson);
  });

  tearDownAll(() async {
    await db.close();
  });

  group('getAll', () {
    test('reads albums live from the platform, defaulting backupSelection to none', () async {
      when(() => nativeSyncApi.getAlbums()).thenAnswer((_) async => [album('a1', name: 'Camera', assetCount: 5)]);

      final albums = await sut.getAll();

      expect(albums, hasLength(1));
      expect(albums.single.id, 'a1');
      expect(albums.single.name, 'Camera');
      expect(albums.single.assetCount, 5);
      expect(albums.single.backupSelection, BackupSelection.none);
      expect(albums.single.linkedRemoteAlbumId, isNull);
    });

    test('sortBy assetCount orders albums by descending count', () async {
      when(
        () => nativeSyncApi.getAlbums(),
      ).thenAnswer((_) async => [album('small', assetCount: 1), album('big', assetCount: 100)]);

      final albums = await sut.getAll(sortBy: {SortLocalAlbumsBy.assetCount});

      expect(albums.map((a) => a.id), ['big', 'small']);
    });
  });

  group('update / getBackupAlbums — backupSelection survives across calls', () {
    test('update persists backupSelection and getAll reflects it back', () async {
      when(() => nativeSyncApi.getAlbums()).thenAnswer((_) async => [album('a1', assetCount: 3)]);

      await sut.update(
        LocalAlbum(id: 'a1', name: 'A', updatedAt: DateTime.timestamp(), backupSelection: BackupSelection.selected),
      );

      final albums = await sut.getAll();
      expect(albums.single.backupSelection, BackupSelection.selected);
    });

    test('getBackupAlbums only returns albums selected for backup', () async {
      when(
        () => nativeSyncApi.getAlbums(),
      ).thenAnswer((_) async => [album('selected'), album('excluded'), album('none')]);

      await sut.update(LocalAlbum(id: 'selected', name: 'S', updatedAt: DateTime.timestamp(), backupSelection: BackupSelection.selected));
      await sut.update(LocalAlbum(id: 'excluded', name: 'E', updatedAt: DateTime.timestamp(), backupSelection: BackupSelection.excluded));

      final backupAlbums = await sut.getBackupAlbums();

      expect(backupAlbums.map((a) => a.id), ['selected']);
    });
  });

  group('linkRemoteAlbum / unlinkRemoteAlbum', () {
    test('linkRemoteAlbum persists the link without disturbing an existing backupSelection', () async {
      when(() => nativeSyncApi.getAlbums()).thenAnswer((_) async => [album('a1')]);
      await sut.update(
        LocalAlbum(id: 'a1', name: 'A', updatedAt: DateTime.timestamp(), backupSelection: BackupSelection.selected),
      );

      await sut.linkRemoteAlbum('a1', 'remote-1');

      final albums = await sut.getAll();
      expect(albums.single.linkedRemoteAlbumId, 'remote-1');
      expect(albums.single.backupSelection, BackupSelection.selected);
    });

    test('unlinkRemoteAlbum clears only the link', () async {
      when(() => nativeSyncApi.getAlbums()).thenAnswer((_) async => [album('a1')]);
      await sut.linkRemoteAlbum('a1', 'remote-1');

      await sut.unlinkRemoteAlbum('a1');

      final albums = await sut.getAll();
      expect(albums.single.linkedRemoteAlbumId, isNull);
    });

    test('unlinkRemoteAlbum is a no-op for an album with no stored preference', () async {
      when(() => nativeSyncApi.getAlbums()).thenAnswer((_) async => [album('a1')]);

      await sut.unlinkRemoteAlbum('a1');

      final albums = await sut.getAll();
      expect(albums.single.linkedRemoteAlbumId, isNull);
    });
  });

  group('getCount', () {
    test('returns the number of device albums, not assets', () async {
      when(() => nativeSyncApi.getAlbums()).thenAnswer((_) async => [album('a1', assetCount: 50), album('a2', assetCount: 3)]);

      expect(await sut.getCount(), 2);
    });
  });

  group('getThumbnail', () {
    PlatformAsset asset(String id, {int? createdAt}) => PlatformAsset(
      id: id,
      name: '$id.jpg',
      type: 1,
      durationMs: 0,
      orientation: 0,
      isFavorite: false,
      playbackStyle: PlatformAssetPlaybackStyle.image,
      createdAt: createdAt,
    );

    test('returns null for an empty album', () async {
      when(() => nativeSyncApi.getAssetsForAlbum('a1')).thenAnswer((_) async => []);

      expect(await sut.getThumbnail('a1'), isNull);
    });

    test('picks the most recently created asset', () async {
      when(
        () => nativeSyncApi.getAssetsForAlbum('a1'),
      ).thenAnswer((_) async => [asset('old', createdAt: 100), asset('new', createdAt: 200)]);

      final thumbnail = await sut.getThumbnail('a1');

      expect(thumbnail!.id, 'new');
    });
  });

  group('getSourceAlbums', () {
    test('returns only albums the asset is a current member of, sorted by name', () async {
      when(
        () => nativeSyncApi.getAlbums(),
      ).thenAnswer((_) async => [album('z', name: 'Zebra'), album('a', name: 'Apple')]);
      when(() => nativeSyncApi.getAssetIdsForAlbum('z')).thenAnswer((_) async => ['asset-1']);
      when(() => nativeSyncApi.getAssetIdsForAlbum('a')).thenAnswer((_) async => ['asset-1']);

      final albums = await sut.getSourceAlbums('asset-1');

      expect(albums.map((a) => a.name), ['Apple', 'Zebra']);
    });

    test('filters by backupSelection when given', () async {
      when(() => nativeSyncApi.getAlbums()).thenAnswer((_) async => [album('a1'), album('a2')]);
      await sut.update(
        LocalAlbum(id: 'a1', name: 'A1', updatedAt: DateTime.timestamp(), backupSelection: BackupSelection.selected),
      );
      when(() => nativeSyncApi.getAssetIdsForAlbum('a1')).thenAnswer((_) async => ['asset-1']);
      when(() => nativeSyncApi.getAssetIdsForAlbum('a2')).thenAnswer((_) async => ['asset-1']);

      final albums = await sut.getSourceAlbums('asset-1', backupSelection: BackupSelection.selected);

      expect(albums.map((a) => a.id), ['a1']);
    });
  });
}
