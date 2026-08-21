import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';

import '../../test_utils/medium_factory.dart';

void main() {
  late Drift db;
  late MediumFactory mediumFactory;

  setUp(() {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    mediumFactory = MediumFactory(db);
  });

  group('getAll', () {
    test('sorts albums by backupSelection & isIosSharedAlbum', () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: '1', backupSelection: BackupSelection.none));
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: '2', backupSelection: BackupSelection.excluded));
      await localAlbumRepo.upsert(
        mediumFactory.localAlbum(id: '3', backupSelection: BackupSelection.selected, isIosSharedAlbum: true),
      );
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: '4', backupSelection: BackupSelection.selected));
      final albums = await localAlbumRepo.getAll(
        sortBy: {SortLocalAlbumsBy.backupSelection, SortLocalAlbumsBy.isIosSharedAlbum},
      );
      expect(albums.length, 4);
      expect(albums[0].id, '4'); // selected
      expect(albums[1].id, '3'); // selected & isIosSharedAlbum
      expect(albums[2].id, '1'); // none
      expect(albums[3].id, '2'); // excluded
    });

    test('sorts albums by assetCount descending using the persisted column', () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: 'low', assetCount: 5));
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: 'high', assetCount: 50));

      final albums = await localAlbumRepo.getAll(sortBy: {SortLocalAlbumsBy.assetCount});

      expect(albums.length, 2);
      expect(albums[0].id, 'high');
      expect(albums[1].id, 'low');
    });
  });

  group('assetCount persistence', () {
    test('getAll returns the persisted assetCount with no tracked per-asset rows', () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: '1', assetCount: 42));

      final albums = await localAlbumRepo.getAll();

      expect(albums.length, 1);
      expect(albums[0].assetCount, 42);
    });

    test('updateAll refreshes assetCount without clobbering an existing backupSelection', () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(
        mediumFactory.localAlbum(id: '1', assetCount: 10, backupSelection: BackupSelection.selected),
      );

      await localAlbumRepo.updateAll([
        mediumFactory.localAlbum(id: '1', assetCount: 99, backupSelection: BackupSelection.none),
      ]);

      final albums = await localAlbumRepo.getAll();

      expect(albums.length, 1);
      expect(albums[0].assetCount, 99);
      expect(albums[0].backupSelection, BackupSelection.selected);
    });
  });

  group('processDelta gating', () {
    test('does not insert an asset or its mapping when its only album membership is none', () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: 'none-album-id', backupSelection: BackupSelection.none));

      await localAlbumRepo.processDelta(
        updates: [mediumFactory.localAsset(id: 'a1')],
        deletes: const [],
        assetAlbums: const {
          'a1': ['none-album-id'],
        },
      );

      final albums = await localAlbumRepo.getAll();
      expect(albums.length, 1);
      final assetIds = await localAlbumRepo.getAssetIds('none-album-id');
      expect(assetIds, isEmpty);
      final asset = await db.localAssetEntity.select().get();
      expect(asset.where((a) => a.id == 'a1'), isEmpty);
    });

    test('inserts an asset and its mapping when its album membership is selected', () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(
        mediumFactory.localAlbum(id: 'selected-album-id', backupSelection: BackupSelection.selected),
      );

      await localAlbumRepo.processDelta(
        updates: [mediumFactory.localAsset(id: 'a1')],
        deletes: const [],
        assetAlbums: const {
          'a1': ['selected-album-id'],
        },
      );

      final assetIds = await localAlbumRepo.getAssetIds('selected-album-id');
      expect(assetIds, contains('a1'));
    });

    test("inserts an asset's mapping to every listed album when at least one membership is selected", () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(
        mediumFactory.localAlbum(id: 'selected-album-id', backupSelection: BackupSelection.selected),
      );
      await localAlbumRepo.upsert(
        mediumFactory.localAlbum(id: 'excluded-album-id', backupSelection: BackupSelection.excluded),
      );

      await localAlbumRepo.processDelta(
        updates: [mediumFactory.localAsset(id: 'a1')],
        deletes: const [],
        assetAlbums: const {
          'a1': ['selected-album-id', 'excluded-album-id'],
        },
      );

      final selectedAssetIds = await localAlbumRepo.getAssetIds('selected-album-id');
      final excludedAssetIds = await localAlbumRepo.getAssetIds('excluded-album-id');
      expect(selectedAssetIds, contains('a1'));
      expect(excludedAssetIds, contains('a1'));
    });

    test(
      'leaves a previously-tracked asset untouched when a later delta reports only a non-selected membership',
      () async {
        final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
        await localAlbumRepo.upsert(
          mediumFactory.localAlbum(id: 'selected-album-id', backupSelection: BackupSelection.selected),
        );
        await localAlbumRepo.upsert(
          mediumFactory.localAlbum(id: 'none-album-id', backupSelection: BackupSelection.none),
        );

        await localAlbumRepo.processDelta(
          updates: [mediumFactory.localAsset(id: 'a1', name: 'original.jpg')],
          deletes: const [],
          assetAlbums: const {
            'a1': ['selected-album-id'],
          },
        );

        await localAlbumRepo.processDelta(
          updates: [mediumFactory.localAsset(id: 'a1', name: 'renamed.jpg')],
          deletes: const [],
          assetAlbums: const {
            'a1': ['none-album-id'],
          },
        );

        final asset = (await db.localAssetEntity.select().get()).firstWhere((a) => a.id == 'a1');
        expect(asset.name, 'original.jpg');

        final selectedAssetIds = await localAlbumRepo.getAssetIds('selected-album-id');
        expect(selectedAssetIds, contains('a1'));
        final noneAssetIds = await localAlbumRepo.getAssetIds('none-album-id');
        expect(noneAssetIds, isEmpty);
      },
    );
  });

  group('getTrackedAssetCount', () {
    test('counts only the mapping rows for the given album', () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: 'album-a', backupSelection: BackupSelection.selected));
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: 'album-b', backupSelection: BackupSelection.selected));

      await localAlbumRepo.processDelta(
        updates: [mediumFactory.localAsset(id: 'a1'), mediumFactory.localAsset(id: 'a2')],
        deletes: const [],
        assetAlbums: const {
          'a1': ['album-a'],
          'a2': ['album-a'],
        },
      );
      await localAlbumRepo.processDelta(
        updates: [mediumFactory.localAsset(id: 'b1')],
        deletes: const [],
        assetAlbums: const {
          'b1': ['album-b'],
        },
      );

      expect(await localAlbumRepo.getTrackedAssetCount('album-a'), 2);
      expect(await localAlbumRepo.getTrackedAssetCount('album-b'), 1);
    });

    test('returns 0 for an album with no tracked rows', () async {
      final localAlbumRepo = mediumFactory.getRepository<DriftLocalAlbumRepository>();
      await localAlbumRepo.upsert(mediumFactory.localAlbum(id: 'empty-album', backupSelection: BackupSelection.none));

      expect(await localAlbumRepo.getTrackedAssetCount('empty-album'), 0);
    });
  });
}
