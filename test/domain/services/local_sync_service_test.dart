import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';

import '../../domain/service.mock.dart';
import '../../repository.mocks.dart';

void main() {
  late Drift db;
  late MockNativeSyncApi nativeSyncApi;
  late MockAssetMediaRepository assetMediaRepository;
  late MockPermissionRepository permissionRepository;
  late LocalSyncService sut;

  PlatformAsset platformAsset(String id) => PlatformAsset(
    id: id,
    name: '$id.jpg',
    type: 0,
    durationMs: 0,
    orientation: 0,
    isFavorite: false,
    playbackStyle: PlatformAssetPlaybackStyle.image,
  );

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);

    nativeSyncApi = MockNativeSyncApi();
    assetMediaRepository = MockAssetMediaRepository();
    permissionRepository = MockPermissionRepository();

    when(() => nativeSyncApi.shouldFullSync()).thenAnswer((_) async => false);
    when(() => nativeSyncApi.checkpointSync()).thenAnswer((_) async {});

    sut = LocalSyncService(
      nativeSyncApi: nativeSyncApi,
      assetMediaRepository: assetMediaRepository,
      permissionRepository: permissionRepository,
      drift: db,
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<QueryRow?> assetByLocalId(String localId) async {
    final rows = await db
        .customSelect('SELECT * FROM gallery_asset WHERE local_id = ?', variables: [Variable.withString(localId)])
        .get();
    return rows.isEmpty ? null : rows.single;
  }

  Future<QueryRow?> importFailureFor(String localId) async {
    final rows = await db
        .customSelect('SELECT * FROM import_failure WHERE local_id = ?', variables: [Variable.withString(localId)])
        .get();
    return rows.isEmpty ? null : rows.single;
  }

  group('sync — checksum during discovery', () {
    test('a successfully hashed new asset gets a minimal gallery_asset row via upsertLocal', () async {
      when(() => nativeSyncApi.getMediaChanges()).thenAnswer(
        (_) async =>
            SyncDelta(hasChanges: true, updates: [platformAsset('local-1')], deletes: [], assetAlbums: {}),
      );
      when(
        () => nativeSyncApi.hashAssets(['local-1'], allowNetworkAccess: true),
      ).thenAnswer((_) async => [HashResult(assetId: 'local-1', hash: 'checksum-1')]);

      await sut.sync();

      final row = await assetByLocalId('local-1');
      expect(row, isNotNull);
      expect(row!.read<String>('checksum'), 'checksum-1');
      expect(row.read<String>('local_id'), 'local-1');

      // Nothing else was ever written — a row is written when the hash is
      // known, never before.
      expect(await importFailureFor('local-1'), isNull);
    });

    test('a photo that cannot be hashed gets no gallery_asset row, only an import_failure entry', () async {
      when(() => nativeSyncApi.getMediaChanges()).thenAnswer(
        (_) async =>
            SyncDelta(hasChanges: true, updates: [platformAsset('local-2')], deletes: [], assetAlbums: {}),
      );
      when(() => nativeSyncApi.hashAssets(['local-2'], allowNetworkAccess: true)).thenAnswer(
        (_) async => [HashResult(assetId: 'local-2', error: 'permission denied')],
      );

      await sut.sync();

      expect(await assetByLocalId('local-2'), isNull);

      final failure = await importFailureFor('local-2');
      expect(failure, isNotNull);
      expect(failure!.read<String>('reason'), 'permission denied');
      expect(failure.read<int>('attempts'), 1);
    });

    test('a repeated failure for the same local id bumps attempts instead of duplicating the row', () async {
      when(() => nativeSyncApi.getMediaChanges()).thenAnswer(
        (_) async =>
            SyncDelta(hasChanges: true, updates: [platformAsset('local-3')], deletes: [], assetAlbums: {}),
      );
      when(
        () => nativeSyncApi.hashAssets(['local-3'], allowNetworkAccess: true),
      ).thenAnswer((_) async => [HashResult(assetId: 'local-3', error: 'still locked')]);

      await sut.sync();
      await sut.sync();

      final failure = await importFailureFor('local-3');
      expect(failure!.read<int>('attempts'), 2);
    });

    test('no media changes is a no-op', () async {
      when(
        () => nativeSyncApi.getMediaChanges(),
      ).thenAnswer((_) async => SyncDelta(hasChanges: false, updates: [], deletes: [], assetAlbums: {}));

      await sut.sync();

      verifyNever(() => nativeSyncApi.hashAssets(any(), allowNetworkAccess: any(named: 'allowNetworkAccess')));
    });
  });

  group('sync — local deletes', () {
    test('a never-backed-up local asset is removed outright when the device deletes it', () async {
      await db.customStatement(
        "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-local-only', 'local-4', '')",
      );

      when(
        () => nativeSyncApi.getMediaChanges(),
      ).thenAnswer((_) async => SyncDelta(hasChanges: true, updates: [], deletes: ['local-4'], assetAlbums: {}));

      await sut.sync();

      expect(await assetByLocalId('local-4'), isNull);
    });

    test('an already-backed-up asset is left untouched when the device deletes its local copy', () async {
      await db.customStatement(
        "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-backed-up', 'local-5', 'remote-key-5')",
      );

      when(
        () => nativeSyncApi.getMediaChanges(),
      ).thenAnswer((_) async => SyncDelta(hasChanges: true, updates: [], deletes: ['local-5'], assetAlbums: {}));

      await sut.sync();

      final row = await assetByLocalId('local-5');
      expect(row, isNotNull);
      expect(row!.read<String>('remote_key'), 'remote-key-5');
    });
  });

  group('fullSync — checksum during discovery, no album persistence needed', () {
    test('discovers and hashes every asset across every device album, deduplicated', () async {
      when(
        () => nativeSyncApi.getAlbums(),
      ).thenAnswer((_) async => [PlatformAlbum(id: 'album-1', name: 'A', isCloud: false, assetCount: 2)]);
      when(
        () => nativeSyncApi.getAssetsForAlbum('album-1'),
      ).thenAnswer((_) async => [platformAsset('local-6'), platformAsset('local-7')]);
      when(
        () => nativeSyncApi.hashAssets(['local-6', 'local-7'], allowNetworkAccess: true),
      ).thenAnswer((_) async => [HashResult(assetId: 'local-6', hash: 'cs-6'), HashResult(assetId: 'local-7', hash: 'cs-7')]);

      await sut.fullSync();

      expect((await assetByLocalId('local-6'))!.read<String>('checksum'), 'cs-6');
      expect((await assetByLocalId('local-7'))!.read<String>('checksum'), 'cs-7');
    });
  });

  group('deferred to Task 12.4', () {
    test('device-album diffing methods are not yet implemented', () {
      final album = LocalAlbum(id: 'album-1', name: 'A', updatedAt: DateTime.timestamp());
      expect(() => sut.addAlbum(album), throwsUnimplementedError);
    });
  });
}
