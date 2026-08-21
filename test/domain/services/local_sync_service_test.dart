import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/trashed_local_asset.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:mocktail/mocktail.dart';

import '../../domain/service.mock.dart';
import '../../fixtures/asset.stub.dart';
import '../../infrastructure/repository.mock.dart';
import '../../repository.mocks.dart';

void main() {
  late LocalSyncService sut;
  late DriftLocalAlbumRepository mockLocalAlbumRepository;
  late DriftLocalAssetRepository mockLocalAssetRepository;
  late DriftTrashedLocalAssetRepository mockTrashedLocalAssetRepository;
  late AssetMediaRepository mockAssetMediaRepository;
  late MockPermissionRepository mockPermissionRepository;
  late MockNativeSyncApi mockNativeSyncApi;
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;

    registerFallbackValue(LocalAlbum(id: 'fallback', name: 'fallback', updatedAt: DateTime.timestamp()));

    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: DriftStoreRepository(db));
  });

  tearDownAll(() async {
    debugDefaultTargetPlatformOverride = null;
    await Store.clear();
    await db.close();
  });

  setUp(() async {
    mockLocalAlbumRepository = MockLocalAlbumRepository();
    mockLocalAssetRepository = MockLocalAssetRepository();
    mockTrashedLocalAssetRepository = MockTrashedLocalAssetRepository();
    mockAssetMediaRepository = MockAssetMediaRepository();
    mockPermissionRepository = MockPermissionRepository();
    mockNativeSyncApi = MockNativeSyncApi();

    when(() => mockNativeSyncApi.shouldFullSync()).thenAnswer((_) async => false);
    when(() => mockNativeSyncApi.getMediaChanges()).thenAnswer(
      (_) async => SyncDelta(hasChanges: false, updates: const [], deletes: const [], assetAlbums: const {}),
    );
    when(() => mockNativeSyncApi.getTrashedAssets()).thenAnswer((_) async => {});
    when(() => mockTrashedLocalAssetRepository.processTrashSnapshot(any())).thenAnswer((_) async {});
    when(() => mockTrashedLocalAssetRepository.getToRestore()).thenAnswer((_) async => []);
    when(() => mockTrashedLocalAssetRepository.getToTrash()).thenAnswer((_) async => {});
    when(() => mockTrashedLocalAssetRepository.applyRestoredAssets(any())).thenAnswer((_) async {});
    when(() => mockTrashedLocalAssetRepository.trashLocalAsset(any())).thenAnswer((_) async {});
    when(() => mockAssetMediaRepository.deleteAll(any())).thenAnswer((invocation) async {
      final ids = invocation.positionalArguments.first as List<String>;
      return ids;
    });

    sut = LocalSyncService(
      localAlbumRepository: mockLocalAlbumRepository,
      localAssetRepository: mockLocalAssetRepository,
      trashedLocalAssetRepository: mockTrashedLocalAssetRepository,
      assetMediaRepository: mockAssetMediaRepository,
      permissionRepository: mockPermissionRepository,
      nativeSyncApi: mockNativeSyncApi,
    );

    await Store.put(StoreKey.manageLocalMediaAndroid, false);
    when(() => mockPermissionRepository.hasManageMediaPermission()).thenAnswer((_) async => false);
  });

  group('LocalSyncService - syncTrashedAssets gating', () {
    test('invokes syncTrashedAssets when Android flag enabled and permission granted', () async {
      await Store.put(StoreKey.manageLocalMediaAndroid, true);
      when(() => mockPermissionRepository.hasManageMediaPermission()).thenAnswer((_) async => true);

      await sut.sync();

      verify(() => mockNativeSyncApi.getTrashedAssets()).called(1);
      verify(() => mockTrashedLocalAssetRepository.processTrashSnapshot(any())).called(1);
    });

    test('skips syncTrashedAssets when store flag disabled', () async {
      await Store.put(StoreKey.manageLocalMediaAndroid, false);
      when(() => mockPermissionRepository.hasManageMediaPermission()).thenAnswer((_) async => true);

      await sut.sync();

      verifyNever(() => mockNativeSyncApi.getTrashedAssets());
    });

    test('skips syncTrashedAssets when MANAGE_MEDIA permission absent', () async {
      await Store.put(StoreKey.manageLocalMediaAndroid, true);
      when(() => mockPermissionRepository.hasManageMediaPermission()).thenAnswer((_) async => false);

      await sut.sync();

      verifyNever(() => mockNativeSyncApi.getTrashedAssets());
    });

    test('skips syncTrashedAssets on non-Android platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);

      await Store.put(StoreKey.manageLocalMediaAndroid, true);
      when(() => mockPermissionRepository.hasManageMediaPermission()).thenAnswer((_) async => true);

      await sut.sync();

      verifyNever(() => mockNativeSyncApi.getTrashedAssets());
    });
  });

  group('LocalSyncService - syncTrashedAssets behavior', () {
    test('processes trashed snapshot, restores assets, and trashes local files', () async {
      final platformAsset = PlatformAsset(
        id: 'remote-id',
        name: 'remote.jpg',
        type: AssetType.image.index,
        durationMs: 0,
        orientation: 0,
        isFavorite: false,
        playbackStyle: PlatformAssetPlaybackStyle.image,
      );

      final assetsToRestore = [LocalAssetStub.image1];
      when(() => mockTrashedLocalAssetRepository.getToRestore()).thenAnswer((_) async => assetsToRestore);
      final restoredIds = ['image1'];
      when(() => mockAssetMediaRepository.restoreAssetsFromTrash(any())).thenAnswer((invocation) async {
        final Iterable<LocalAsset> requested = invocation.positionalArguments.first as Iterable<LocalAsset>;
        expect(requested, orderedEquals(assetsToRestore));
        return restoredIds;
      });

      final localAssetToTrash = LocalAssetStub.image2.copyWith(id: 'local-trash', checksum: 'checksum-trash');
      when(() => mockTrashedLocalAssetRepository.getToTrash()).thenAnswer(
        (_) async => {
          'album-a': [localAssetToTrash],
        },
      );

      await sut.processTrashedAssets({
        'album-a': [platformAsset],
      });

      final trashedSnapshot =
          verify(() => mockTrashedLocalAssetRepository.processTrashSnapshot(captureAny())).captured.single
              as Iterable<TrashedAsset>;
      expect(trashedSnapshot.length, 1);
      final trashedEntry = trashedSnapshot.single;
      expect(trashedEntry.albumId, 'album-a');
      expect(trashedEntry.asset.id, platformAsset.id);
      expect(trashedEntry.asset.name, platformAsset.name);
      verify(() => mockTrashedLocalAssetRepository.getToTrash()).called(1);

      verify(() => mockAssetMediaRepository.restoreAssetsFromTrash(any())).called(1);
      verify(() => mockTrashedLocalAssetRepository.applyRestoredAssets(restoredIds)).called(1);

      final moveArgs = verify(() => mockAssetMediaRepository.deleteAll(captureAny())).captured.single as List<String>;
      expect(moveArgs, ['local-trash']);
      final trashArgs =
          verify(() => mockTrashedLocalAssetRepository.trashLocalAsset(captureAny())).captured.single
              as Map<String, List<LocalAsset>>;
      expect(trashArgs.keys, ['album-a']);
      expect(trashArgs['album-a'], [localAssetToTrash]);
    });

    test('records only local assets that were moved to device trash', () async {
      final movedAsset = LocalAssetStub.image1.copyWith(id: 'moved-local', checksum: 'checksum-moved');
      final skippedAsset = LocalAssetStub.image2.copyWith(id: 'skipped-local', checksum: 'checksum-skipped');
      when(() => mockTrashedLocalAssetRepository.getToTrash()).thenAnswer(
        (_) async => {
          'album-a': [movedAsset],
          'album-b': [skippedAsset],
        },
      );
      when(() => mockAssetMediaRepository.deleteAll(any())).thenAnswer((_) async => ['moved-local']);

      await sut.processTrashedAssets({});

      final trashArgs =
          verify(() => mockTrashedLocalAssetRepository.trashLocalAsset(captureAny())).captured.single
              as Map<String, List<LocalAsset>>;
      expect(trashArgs.keys, ['album-a']);
      expect(trashArgs['album-a'], [movedAsset]);
    });

    test('does not attempt restore when repository has no assets to restore', () async {
      when(() => mockTrashedLocalAssetRepository.getToRestore()).thenAnswer((_) async => []);

      await sut.processTrashedAssets({});

      final trashedSnapshot =
          verify(() => mockTrashedLocalAssetRepository.processTrashSnapshot(captureAny())).captured.single
              as Iterable<TrashedAsset>;
      expect(trashedSnapshot, isEmpty);
      verifyNever(() => mockAssetMediaRepository.restoreAssetsFromTrash(any()));
      verifyNever(() => mockTrashedLocalAssetRepository.applyRestoredAssets(any()));
    });

    test('does not move local assets when repository finds nothing to trash', () async {
      when(() => mockTrashedLocalAssetRepository.getToTrash()).thenAnswer((_) async => {});

      await sut.processTrashedAssets({});

      verifyNever(() => mockAssetMediaRepository.deleteAll(any()));
      verifyNever(() => mockTrashedLocalAssetRepository.trashLocalAsset(any()));
    });
  });

  group('LocalSyncService - addAlbum gating', () {
    test('does not fetch or upsert assets for a none-selection album', () async {
      final album = LocalAlbum(
        id: 'album-none',
        name: 'None selection album',
        updatedAt: DateTime.timestamp(),
        assetCount: 5,
        backupSelection: BackupSelection.none,
      );
      when(() => mockLocalAlbumRepository.upsert(album, toUpsert: any(named: 'toUpsert'))).thenAnswer((_) async {});

      await sut.addAlbum(album);

      verifyNever(() => mockNativeSyncApi.getAssetsForAlbum(any()));
      verify(() => mockLocalAlbumRepository.upsert(album, toUpsert: const <LocalAsset>[])).called(1);
    });

    test('fetches and upserts assets for a selected album', () async {
      final album = LocalAlbum(
        id: 'album-selected',
        name: 'Selected album',
        updatedAt: DateTime.timestamp(),
        assetCount: 2,
        backupSelection: BackupSelection.selected,
      );
      final platformAsset = PlatformAsset(
        id: 'device-asset-1',
        name: 'device-asset-1.jpg',
        type: AssetType.image.index,
        durationMs: 0,
        orientation: 0,
        isFavorite: false,
        playbackStyle: PlatformAssetPlaybackStyle.image,
      );
      when(() => mockNativeSyncApi.getAssetsForAlbum(album.id)).thenAnswer((_) async => [platformAsset]);
      when(() => mockLocalAlbumRepository.upsert(album, toUpsert: any(named: 'toUpsert'))).thenAnswer((_) async {});

      await sut.addAlbum(album);

      verify(() => mockNativeSyncApi.getAssetsForAlbum(album.id)).called(1);
      final upsertedAssets =
          verify(() => mockLocalAlbumRepository.upsert(album, toUpsert: captureAny(named: 'toUpsert'))).captured.single
              as List<LocalAsset>;
      expect(upsertedAssets.map((a) => a.id), [platformAsset.id]);
    });
  });

  group('LocalSyncService - diff gating', () {
    test('checkAddition refreshes metadata without fetching assets for a none-selection album', () async {
      final dbAlbum = LocalAlbum(
        id: 'album-none',
        name: 'None selection album',
        updatedAt: DateTime.timestamp(),
        assetCount: 2,
        backupSelection: BackupSelection.none,
      );
      final deviceAlbum = dbAlbum.copyWith(assetCount: 5, updatedAt: dbAlbum.updatedAt.add(const Duration(minutes: 1)));
      when(() => mockLocalAlbumRepository.upsert(any())).thenAnswer((_) async {});

      final result = await sut.checkAddition(dbAlbum, deviceAlbum);

      expect(result, isTrue);
      verifyNever(() => mockNativeSyncApi.getAssetsCountSince(any(), any()));
      verifyNever(() => mockNativeSyncApi.getAssetsForAlbum(any(), updatedTimeCond: any(named: 'updatedTimeCond')));
      verify(
        () => mockLocalAlbumRepository.upsert(deviceAlbum.copyWith(backupSelection: dbAlbum.backupSelection)),
      ).called(1);
    });

    test('fullDiff refreshes metadata without diffing assets for an excluded album', () async {
      final dbAlbum = LocalAlbum(
        id: 'album-excluded',
        name: 'Excluded album',
        updatedAt: DateTime.timestamp(),
        assetCount: 2,
        backupSelection: BackupSelection.excluded,
      );
      final deviceAlbum = dbAlbum.copyWith(assetCount: 5, updatedAt: dbAlbum.updatedAt.add(const Duration(minutes: 1)));
      when(() => mockLocalAlbumRepository.upsert(any())).thenAnswer((_) async {});

      final result = await sut.fullDiff(dbAlbum, deviceAlbum);

      expect(result, isTrue);
      verifyNever(() => mockLocalAlbumRepository.getAssets(any()));
      verifyNever(() => mockNativeSyncApi.getAssetsForAlbum(any(), updatedTimeCond: any(named: 'updatedTimeCond')));
      verify(
        () => mockLocalAlbumRepository.upsert(deviceAlbum.copyWith(backupSelection: dbAlbum.backupSelection)),
      ).called(1);
    });

    test('sync() does not call getAssetIdsForAlbum for a non-selected album on Android', () async {
      when(() => mockNativeSyncApi.getMediaChanges()).thenAnswer(
        (_) async => SyncDelta(hasChanges: true, updates: const [], deletes: const [], assetAlbums: const {}),
      );
      when(() => mockNativeSyncApi.getAlbums()).thenAnswer((_) async => []);
      when(() => mockLocalAlbumRepository.updateAll(any())).thenAnswer((_) async {});
      when(
        () => mockLocalAlbumRepository.processDelta(
          updates: any(named: 'updates'),
          deletes: any(named: 'deletes'),
          assetAlbums: any(named: 'assetAlbums'),
        ),
      ).thenAnswer((_) async {});

      final noneAlbum = LocalAlbum(
        id: 'album-none',
        name: 'None selection album',
        updatedAt: DateTime.timestamp(),
        assetCount: 1,
        backupSelection: BackupSelection.none,
      );
      final selectedAlbum = LocalAlbum(
        id: 'album-selected',
        name: 'Selected album',
        updatedAt: DateTime.timestamp(),
        assetCount: 1,
        backupSelection: BackupSelection.selected,
      );
      when(() => mockLocalAlbumRepository.getAll()).thenAnswer((_) async => [noneAlbum, selectedAlbum]);
      when(() => mockNativeSyncApi.getAssetIdsForAlbum(any())).thenAnswer((_) async => []);
      when(() => mockLocalAlbumRepository.syncDeletes(any(), any())).thenAnswer((_) async {});
      when(() => mockNativeSyncApi.checkpointSync()).thenAnswer((_) async {});

      await sut.sync();

      verify(() => mockNativeSyncApi.getAssetIdsForAlbum(selectedAlbum.id)).called(1);
      verifyNever(() => mockNativeSyncApi.getAssetIdsForAlbum(noneAlbum.id));
    });
  });

  group('LocalSyncService - selected album tracked-row repair', () {
    test(
      'updateAlbum repairs a selected album whose tracked rows are incomplete despite matching assetCount and metadata',
      () async {
        final now = DateTime.timestamp();
        final dbAlbum = LocalAlbum(
          id: 'album-selected',
          name: 'Selected album',
          updatedAt: now,
          assetCount: 5,
          backupSelection: BackupSelection.selected,
        );
        final deviceAlbum = dbAlbum.copyWith();

        final createdAtSeconds = now.millisecondsSinceEpoch ~/ 1000;
        final deviceAssets = List.generate(
          5,
          (i) => PlatformAsset(
            id: 'a$i',
            name: 'a$i.jpg',
            type: AssetType.image.index,
            // Fixed, not omitted: PlatformAsset.createdAt/updatedAt are
            // nullable, and toLocalAsset() falls back to DateTime.timestamp()
            // (evaluated fresh each call) when null - which would make the
            // two independent .toLocalAsset() conversions below (one for
            // trackedAssets, one inside fullDiff) compare unequal even for
            // assets that are otherwise identical.
            createdAt: createdAtSeconds,
            updatedAt: createdAtSeconds,
            durationMs: 0,
            orientation: 0,
            isFavorite: false,
            playbackStyle: PlatformAssetPlaybackStyle.image,
          ),
        );
        // Only the first 3 of 5 device assets are actually tracked locally -
        // derived from the same PlatformAssets so they compare equal to their
        // device-side counterparts and only the missing 2 show up as new.
        final trackedAssets = deviceAssets.take(3).map((p) => p.toLocalAsset()).toList();

        when(() => mockLocalAlbumRepository.getTrackedAssetCount(dbAlbum.id)).thenAnswer((_) async => 3);
        when(() => mockLocalAlbumRepository.getAssets(dbAlbum.id)).thenAnswer((_) async => trackedAssets);
        when(() => mockNativeSyncApi.getAssetsForAlbum(dbAlbum.id)).thenAnswer((_) async => deviceAssets);
        when(
          () => mockLocalAlbumRepository.upsert(
            any(),
            toUpsert: any(named: 'toUpsert'),
            toDelete: any(named: 'toDelete'),
          ),
        ).thenAnswer((_) async {});

        final result = await sut.updateAlbum(dbAlbum, deviceAlbum);

        expect(result, isTrue);
        final upserted =
            verify(
                  () => mockLocalAlbumRepository.upsert(
                    any(),
                    toUpsert: captureAny(named: 'toUpsert'),
                    toDelete: any(named: 'toDelete'),
                  ),
                ).captured.single
                as List<LocalAsset>;
        expect(upserted.map((a) => a.id).toSet(), {'a3', 'a4'});
      },
    );

    test('updateAlbum does not repair a selected album whose tracked rows already match assetCount', () async {
      final now = DateTime.timestamp();
      final dbAlbum = LocalAlbum(
        id: 'album-selected',
        name: 'Selected album',
        updatedAt: now,
        assetCount: 5,
        backupSelection: BackupSelection.selected,
      );
      final deviceAlbum = dbAlbum.copyWith();
      when(() => mockLocalAlbumRepository.getTrackedAssetCount(dbAlbum.id)).thenAnswer((_) async => 5);

      final result = await sut.updateAlbum(dbAlbum, deviceAlbum);

      expect(result, isFalse);
      verifyNever(() => mockLocalAlbumRepository.getAssets(any()));
      verifyNever(() => mockNativeSyncApi.getAssetsForAlbum(any()));
    });

    test('updateAlbum skips the tracked-row check entirely for a non-selected album', () async {
      final now = DateTime.timestamp();
      final dbAlbum = LocalAlbum(
        id: 'album-none',
        name: 'None album',
        updatedAt: now,
        assetCount: 5,
        backupSelection: BackupSelection.none,
      );
      final deviceAlbum = dbAlbum.copyWith();

      final result = await sut.updateAlbum(dbAlbum, deviceAlbum);

      expect(result, isFalse);
      verifyNever(() => mockLocalAlbumRepository.getTrackedAssetCount(any()));
    });
  });

  group('LocalSyncService - PlatformAsset conversion', () {
    test('toLocalAsset uses correct updatedAt timestamp', () {
      final platformAsset = PlatformAsset(
        id: 'test-id',
        name: 'test.jpg',
        type: AssetType.image.index,
        durationMs: 0,
        orientation: 0,
        isFavorite: false,
        createdAt: 1700000000,
        updatedAt: 1732000000,
        playbackStyle: PlatformAssetPlaybackStyle.image,
      );

      final localAsset = platformAsset.toLocalAsset();

      expect(localAsset.createdAt.millisecondsSinceEpoch ~/ 1000, 1700000000);
      expect(localAsset.updatedAt.millisecondsSinceEpoch ~/ 1000, 1732000000);
      expect(localAsset.updatedAt, isNot(localAsset.createdAt));
    });
  });
}
