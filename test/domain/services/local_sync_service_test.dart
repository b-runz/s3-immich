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
  late MockLocalAlbumService localAlbumService;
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

  LocalAlbum backupAlbum(String id) =>
      LocalAlbum(id: id, name: id, updatedAt: DateTime.timestamp(), backupSelection: BackupSelection.selected);

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);

    nativeSyncApi = MockNativeSyncApi();
    assetMediaRepository = MockAssetMediaRepository();
    permissionRepository = MockPermissionRepository();
    localAlbumService = MockLocalAlbumService();

    when(() => nativeSyncApi.shouldFullSync()).thenAnswer((_) async => false);
    when(() => nativeSyncApi.checkpointSync()).thenAnswer((_) async {});
    // Most tests below exercise one album ('album-1') already selected for backup — the
    // per-album gate this test file exists to cover. Tests of the gate itself (an
    // unselected/excluded album) override this stub.
    when(() => localAlbumService.getBackupAlbums()).thenAnswer((_) async => [backupAlbum('album-1')]);

    sut = LocalSyncService(
      nativeSyncApi: nativeSyncApi,
      assetMediaRepository: assetMediaRepository,
      permissionRepository: permissionRepository,
      drift: db,
      localAlbumService: localAlbumService,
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

  group('sync — Pigeon-decoded delta', () {
    test('records an asset whose assetAlbums arrive as the Pigeon codec actually delivers them', () async {
      // `NativeSyncApi.getMediaChanges()` never hands back a literal
      // `Map<String, List<String>>`: the generated `SyncDelta.decode` wraps the
      // codec's `Map<Object?, Object?>` — whose values are `List<Object?>` — in a
      // lazy `.cast<String, List<String>>()`. Indexing that map throws
      // `type 'List<Object?>' is not a subtype of type 'List<String>'` on
      // every lookup, which is exactly what the background worker logged on
      // every cycle ("Error performing device sync") and why a freshly taken
      // photo never got a gallery_asset row, and so never uploaded.
      final decoded = SyncDelta.decode(<Object?>[
        true,
        <Object?>[platformAsset('local-pigeon')],
        <Object?>[],
        <Object?, Object?>{
          'local-pigeon': <Object?>['album-1'],
        },
      ]);
      when(() => nativeSyncApi.getMediaChanges()).thenAnswer((_) async => decoded);
      when(
        () => nativeSyncApi.hashAssets(any(), allowNetworkAccess: any(named: 'allowNetworkAccess')),
      ).thenAnswer((_) async => [HashResult(assetId: 'local-pigeon', hash: 'checksum-pigeon')]);

      await sut.sync();

      final row = await assetByLocalId('local-pigeon');
      expect(row, isNotNull, reason: 'the delta path must survive the lazily-cast map the codec hands back');
      expect(row!.read<String>('checksum'), 'checksum-pigeon');
      verify(() => nativeSyncApi.checkpointSync()).called(1);
    });
  });

  group('sync — checksum during discovery', () {
    test('a successfully hashed new asset gets a minimal gallery_asset row via upsertLocal', () async {
      when(() => nativeSyncApi.getMediaChanges()).thenAnswer(
        (_) async => SyncDelta(
          hasChanges: true,
          updates: [platformAsset('local-1')],
          deletes: [],
          assetAlbums: {
            'local-1': ['album-1'],
          },
        ),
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
        (_) async => SyncDelta(
          hasChanges: true,
          updates: [platformAsset('local-2')],
          deletes: [],
          assetAlbums: {
            'local-2': ['album-1'],
          },
        ),
      );
      when(
        () => nativeSyncApi.hashAssets(['local-2'], allowNetworkAccess: true),
      ).thenAnswer((_) async => [HashResult(assetId: 'local-2', error: 'permission denied')]);

      await sut.sync();

      expect(await assetByLocalId('local-2'), isNull);

      final failure = await importFailureFor('local-2');
      expect(failure, isNotNull);
      expect(failure!.read<String>('reason'), 'permission denied');
      expect(failure.read<int>('attempts'), 1);
    });

    test('a repeated failure for the same local id bumps attempts instead of duplicating the row', () async {
      when(() => nativeSyncApi.getMediaChanges()).thenAnswer(
        (_) async => SyncDelta(
          hasChanges: true,
          updates: [platformAsset('local-3')],
          deletes: [],
          assetAlbums: {
            'local-3': ['album-1'],
          },
        ),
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

    test('an already-backed-up asset keeps its row but loses its stale local_id when the device deletes the copy', () async {
      // Rule 7: only S3 can justify removing the row. But a row that keeps a
      // local_id for a file that is gone is a trap — the image provider takes
      // the device path for any row with a local_id, that load fails with no
      // fallback to S3, so the row never reaches the 404 that would remove it
      // (observed 2026-09-10: five ghost rows re-adopted from a stale snapshot).
      await db.customStatement(
        "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-backed-up', 'local-5', 'remote-key-5')",
      );

      when(
        () => nativeSyncApi.getMediaChanges(),
      ).thenAnswer((_) async => SyncDelta(hasChanges: true, updates: [], deletes: ['local-5'], assetAlbums: {}));

      await sut.sync();

      expect(await assetByLocalId('local-5'), isNull);
      final row = await db
          .customSelect(
            'SELECT local_id, remote_key FROM gallery_asset WHERE checksum = ?',
            variables: [Variable.withString('cs-backed-up')],
          )
          .getSingle();
      expect(row.read<String>('local_id'), '');
      expect(row.read<String>('remote_key'), 'remote-key-5');
    });
  });

  group('fullSync — stale local_ids', () {
    Future<void> stubOneAlbumWith(List<String> ids) async {
      when(
        () => localAlbumService.getBackupAlbums(),
      ).thenAnswer((_) async => [backupAlbum('album-1').copyWith(assetCount: ids.length)]);
      when(() => nativeSyncApi.getAssetsForAlbum('album-1')).thenAnswer((_) async => ids.map(platformAsset).toList());
      when(() => nativeSyncApi.hashAssets(ids, allowNetworkAccess: true)).thenAnswer(
        (_) async => [for (final id in ids) HashResult(assetId: id, hash: 'cs-$id')],
      );
    }

    test('clears the local_id of a backed-up row whose file the device no longer lists', () async {
      // The shape of a row re-adopted from an older DB snapshot after the
      // device copy was deleted: backed up, local_id pointing at nothing.
      await db.customStatement(
        "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-ghost', 'local-gone', 'remote-key-ghost')",
      );
      await stubOneAlbumWith(['local-present']);

      await sut.fullSync();

      final row = await db
          .customSelect(
            'SELECT local_id, remote_key FROM gallery_asset WHERE checksum = ?',
            variables: [Variable.withString('cs-ghost')],
          )
          .getSingle();
      expect(row.read<String>('local_id'), '');
      expect(row.read<String>('remote_key'), 'remote-key-ghost');
      expect((await assetByLocalId('local-present'))!.read<String>('checksum'), 'cs-local-present');
    });

    test('removes a never-backed-up row whose file the device no longer lists', () async {
      await db.customStatement(
        "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-orphan', 'local-orphan', '')",
      );
      await stubOneAlbumWith(['local-present']);

      await sut.fullSync();

      final rows = await db
          .customSelect('SELECT 1 FROM gallery_asset WHERE checksum = ?', variables: [Variable.withString('cs-orphan')])
          .get();
      expect(rows, isEmpty);
    });

    test('leaves a local_id alone when the device still lists the file', () async {
      await db.customStatement(
        "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-local-present', 'local-present', 'remote-key-present')",
      );
      await stubOneAlbumWith(['local-present']);

      await sut.fullSync();

      expect((await assetByLocalId('local-present'))!.read<String>('remote_key'), 'remote-key-present');
    });

    test('does not touch any local_id when no album is selected for backup', () async {
      // Nothing was enumerated, so "not listed" would be true of every row —
      // that is an absence of information, not evidence the files are gone.
      await db.customStatement(
        "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-keep', 'local-keep', 'remote-key-keep')",
      );
      when(() => localAlbumService.getBackupAlbums()).thenAnswer((_) async => []);

      await sut.fullSync();

      expect(await assetByLocalId('local-keep'), isNotNull);
    });
  });

  group('fullSync — checksum during discovery, gated by backup selection', () {
    test('discovers and hashes every asset across every backup-selected album, deduplicated', () async {
      when(
        () => localAlbumService.getBackupAlbums(),
      ).thenAnswer((_) async => [backupAlbum('album-1').copyWith(assetCount: 2)]);
      when(
        () => nativeSyncApi.getAssetsForAlbum('album-1'),
      ).thenAnswer((_) async => [platformAsset('local-6'), platformAsset('local-7')]);
      when(() => nativeSyncApi.hashAssets(['local-6', 'local-7'], allowNetworkAccess: true)).thenAnswer(
        (_) async => [HashResult(assetId: 'local-6', hash: 'cs-6'), HashResult(assetId: 'local-7', hash: 'cs-7')],
      );

      await sut.fullSync();

      expect((await assetByLocalId('local-6'))!.read<String>('checksum'), 'cs-6');
      expect((await assetByLocalId('local-7'))!.read<String>('checksum'), 'cs-7');
    });

    test('an album that is not selected for backup is never asked for its assets', () async {
      // getBackupAlbums() already filters to BackupSelection.selected — an unselected
      // ('none') or excluded album never appears in its result, so fullSync has nothing
      // to iterate for it.
      when(() => localAlbumService.getBackupAlbums()).thenAnswer((_) async => []);

      await sut.fullSync();

      verifyNever(() => nativeSyncApi.getAssetsForAlbum(any()));
      verifyNever(() => nativeSyncApi.hashAssets(any(), allowNetworkAccess: any(named: 'allowNetworkAccess')));
    });
  });

  group('sync — delta path is also gated by backup selection', () {
    test('an asset whose album is not selected for backup is never hashed', () async {
      when(() => localAlbumService.getBackupAlbums()).thenAnswer((_) async => [backupAlbum('album-1')]);
      when(() => nativeSyncApi.getMediaChanges()).thenAnswer(
        (_) async => SyncDelta(
          hasChanges: true,
          updates: [platformAsset('local-whatsapp')],
          deletes: [],
          // 'album-99' (e.g. WhatsApp Images) is not in getBackupAlbums()'s result.
          assetAlbums: {
            'local-whatsapp': ['album-99'],
          },
        ),
      );

      await sut.sync();

      expect(await assetByLocalId('local-whatsapp'), isNull);
      verifyNever(() => nativeSyncApi.hashAssets(any(), allowNetworkAccess: any(named: 'allowNetworkAccess')));
    });
  });

  group('device-album diffing — on-demand catch-up, no persisted per-album state', () {
    test('addAlbum hashes and records every asset the platform reports for that album', () async {
      final album = backupAlbum('album-1').copyWith(assetCount: 2);

      when(
        () => nativeSyncApi.getAssetsForAlbum('album-1'),
      ).thenAnswer((_) async => [platformAsset('local-8'), platformAsset('local-9')]);
      when(() => nativeSyncApi.hashAssets(['local-8', 'local-9'], allowNetworkAccess: true)).thenAnswer(
        (_) async => [HashResult(assetId: 'local-8', hash: 'cs-8'), HashResult(assetId: 'local-9', hash: 'cs-9')],
      );

      await sut.addAlbum(album);

      expect((await assetByLocalId('local-8'))!.read<String>('checksum'), 'cs-8');
      expect((await assetByLocalId('local-9'))!.read<String>('checksum'), 'cs-9');
    });

    test('addAlbum does not re-hash an asset this device already has a row for', () async {
      await db.customStatement(
        "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-known', 'local-10', '')",
      );
      final album = backupAlbum('album-2').copyWith(assetCount: 1);

      when(() => nativeSyncApi.getAssetsForAlbum('album-2')).thenAnswer((_) async => [platformAsset('local-10')]);

      await sut.addAlbum(album);

      verifyNever(() => nativeSyncApi.hashAssets(any(), allowNetworkAccess: any(named: 'allowNetworkAccess')));
    });

    test('addAlbum does nothing for an album that is not selected for backup', () async {
      final album = LocalAlbum(id: 'album-13', name: 'WhatsApp Images', updatedAt: DateTime.timestamp(), assetCount: 5);

      await sut.addAlbum(album);

      verifyNever(() => nativeSyncApi.getAssetsForAlbum(any()));
      verifyNever(() => nativeSyncApi.hashAssets(any(), allowNetworkAccess: any(named: 'allowNetworkAccess')));
    });

    test('removeAlbum is a no-op: no local-album row exists to delete', () async {
      final album = LocalAlbum(id: 'album-3', name: 'C', updatedAt: DateTime.timestamp());

      await sut.removeAlbum(album);

      verifyNever(() => nativeSyncApi.getAssetsForAlbum(any()));
    });

    test('updateAlbum returns false and skips native calls when the asset count has not changed', () async {
      final dbAlbum = LocalAlbum(id: 'album-4', name: 'D', updatedAt: DateTime.timestamp(), assetCount: 3);
      final deviceAlbum = dbAlbum;

      final changed = await sut.updateAlbum(dbAlbum, deviceAlbum);

      expect(changed, isFalse);
      verifyNever(() => nativeSyncApi.getAssetsForAlbum(any()));
    });

    test('checkAddition fetches and records assets when the count only grew', () async {
      final dbAlbum = LocalAlbum(id: 'album-5', name: 'E', updatedAt: DateTime.timestamp(), assetCount: 1);
      final deviceAlbum = dbAlbum.copyWith(assetCount: 2);

      when(() => nativeSyncApi.getAssetsForAlbum('album-5')).thenAnswer((_) async => [platformAsset('local-11')]);
      when(
        () => nativeSyncApi.hashAssets(['local-11'], allowNetworkAccess: true),
      ).thenAnswer((_) async => [HashResult(assetId: 'local-11', hash: 'cs-11')]);

      final result = await sut.checkAddition(dbAlbum, deviceAlbum);

      expect(result, isTrue);
      expect((await assetByLocalId('local-11'))!.read<String>('checksum'), 'cs-11');
    });

    test('checkAddition declines the fast path when the count did not grow', () async {
      final dbAlbum = LocalAlbum(id: 'album-6', name: 'F', updatedAt: DateTime.timestamp(), assetCount: 3);
      final deviceAlbum = dbAlbum.copyWith(assetCount: 2);

      final result = await sut.checkAddition(dbAlbum, deviceAlbum);

      expect(result, isFalse);
      verifyNever(() => nativeSyncApi.getAssetsForAlbum(any()));
    });

    test('fullDiff fetches and records the album\'s current assets', () async {
      final dbAlbum = LocalAlbum(id: 'album-7', name: 'G', updatedAt: DateTime.timestamp(), assetCount: 1);
      final deviceAlbum = dbAlbum.copyWith(assetCount: 1);

      when(() => nativeSyncApi.getAssetsForAlbum('album-7')).thenAnswer((_) async => [platformAsset('local-12')]);
      when(
        () => nativeSyncApi.hashAssets(['local-12'], allowNetworkAccess: true),
      ).thenAnswer((_) async => [HashResult(assetId: 'local-12', hash: 'cs-12')]);

      final result = await sut.fullDiff(dbAlbum, deviceAlbum);

      expect(result, isTrue);
      expect((await assetByLocalId('local-12'))!.read<String>('checksum'), 'cs-12');
    });

    test('fullDiff skips the native fetch entirely for an empty album', () async {
      final dbAlbum = LocalAlbum(id: 'album-8', name: 'H', updatedAt: DateTime.timestamp(), assetCount: 0);
      final deviceAlbum = dbAlbum;

      final result = await sut.fullDiff(dbAlbum, deviceAlbum);

      expect(result, isTrue);
      verifyNever(() => nativeSyncApi.getAssetsForAlbum(any()));
    });
  });
}
