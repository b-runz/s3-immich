import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/services/cleanup.service.dart';

import '../domain/service.mock.dart';
import '../repository.mocks.dart';

void main() {
  late Drift db;
  late MockAssetMediaRepository assetMediaRepository;
  late MockNativeSyncApi nativeSyncApi;
  late CleanupService sut;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    assetMediaRepository = MockAssetMediaRepository();
    nativeSyncApi = MockNativeSyncApi();
    sut = CleanupService(assetMediaRepository, db, nativeSyncApi);
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await db.close();
  });

  Future<void> insertAsset({
    required String checksum,
    required String localId,
    required String remoteKey,
    int sortTimeUtcMs = 0,
    bool isFavorite = false,
    int type = 0,
    int fileSizeBytes = 0,
  }) {
    return db.customStatement(
      'INSERT INTO gallery_asset (checksum, local_id, remote_key, sort_time_utc_ms, is_favorite, type, file_size_bytes) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [checksum, localId, remoteKey, sortTimeUtcMs, isFavorite ? 1 : 0, type, fileSizeBytes],
    );
  }

  Future<QueryRow> assetByChecksum(String checksum) async {
    return (await db
            .customSelect('SELECT * FROM gallery_asset WHERE checksum = ?', variables: [Variable.withString(checksum)])
            .get())
        .single;
  }

  test('deleteLocalAssets clears local_id (not the whole row) for an already-backed-up asset', () async {
    await db.customStatement(
      "INSERT INTO gallery_asset (checksum, local_id, remote_key) VALUES ('cs-1', 'local-1', 'remote-key-1')",
    );
    when(() => assetMediaRepository.deleteAll(['local-1'])).thenAnswer((_) async => ['local-1']);

    final deletedCount = await sut.deleteLocalAssets(['local-1']);

    expect(deletedCount, 1);
    final row = await assetByChecksum('cs-1');
    expect(row.read<String>('local_id'), '');
    // The remote copy is untouched — this was a cleanup, not a delete.
    expect(row.read<String>('remote_key'), 'remote-key-1');
  });

  test('deleteLocalAssets returns 0 without touching the database when nothing was actually deleted', () async {
    when(() => assetMediaRepository.deleteAll(['local-2'])).thenAnswer((_) async => []);

    final deletedCount = await sut.deleteLocalAssets(['local-2']);

    expect(deletedCount, 0);
  });

  test('getDefaultKeepAlbumIds keeps known messaging-app albums', () {
    final ids = sut.getDefaultKeepAlbumIds([('1', 'WhatsApp Images'), ('2', 'Camera'), ('3', 'Telegram')]);
    expect(ids, {'1', '3'});
  });

  group('getRemovalCandidates', () {
    final cutoff = DateTime.utc(2024, 6, 1);

    test('only selects rows with both a local and a remote copy, at or before the cutoff', () async {
      await insertAsset(checksum: 'cs-local-only', localId: 'local-a', remoteKey: '', sortTimeUtcMs: 0);
      await insertAsset(checksum: 'cs-remote-only', localId: '', remoteKey: 'remote-b', sortTimeUtcMs: 0);
      await insertAsset(
        checksum: 'cs-backed-up',
        localId: 'local-c',
        remoteKey: 'remote-c',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
        fileSizeBytes: 500,
      );
      await insertAsset(
        checksum: 'cs-too-new',
        localId: 'local-d',
        remoteKey: 'remote-d',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch + 1000,
      );

      final result = await sut.getRemovalCandidates('user-1', cutoff, keepFavorites: false);

      expect(result.assets.map((a) => a.id), ['local-c']);
      expect(result.totalBytes, 500);
    });

    test('keepFavorites excludes favorited rows', () async {
      await insertAsset(
        checksum: 'cs-fav',
        localId: 'local-e',
        remoteKey: 'remote-e',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
        isFavorite: true,
      );
      await insertAsset(
        checksum: 'cs-not-fav',
        localId: 'local-f',
        remoteKey: 'remote-f',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
      );

      final result = await sut.getRemovalCandidates('user-1', cutoff);

      expect(result.assets.map((a) => a.id), ['local-f']);
    });

    test('keepMediaType photosOnly deletes only videos', () async {
      await insertAsset(
        checksum: 'cs-photo',
        localId: 'local-g',
        remoteKey: 'remote-g',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
        type: 1,
      );
      await insertAsset(
        checksum: 'cs-video',
        localId: 'local-h',
        remoteKey: 'remote-h',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
        type: 2,
      );

      final result = await sut.getRemovalCandidates(
        'user-1',
        cutoff,
        keepMediaType: AssetKeepType.photosOnly,
        keepFavorites: false,
      );

      expect(result.assets.map((a) => a.id), ['local-h']);
    });

    test('keepAlbumIds excludes assets that are members of a kept device album', () async {
      await insertAsset(
        checksum: 'cs-kept',
        localId: 'local-i',
        remoteKey: 'remote-i',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
      );
      await insertAsset(
        checksum: 'cs-not-kept',
        localId: 'local-j',
        remoteKey: 'remote-j',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
      );
      when(() => nativeSyncApi.getAssetIdsForAlbum('whatsapp-album')).thenAnswer((_) async => ['local-i']);

      final result = await sut.getRemovalCandidates(
        'user-1',
        cutoff,
        keepFavorites: false,
        keepAlbumIds: {'whatsapp-album'},
      );

      expect(result.assets.map((a) => a.id), ['local-j']);
    });

    test('on iOS, assets in a shared ("cloud") album are excluded even without an explicit keepAlbumIds entry', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      await insertAsset(
        checksum: 'cs-shared',
        localId: 'local-k',
        remoteKey: 'remote-k',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
      );
      await insertAsset(
        checksum: 'cs-own',
        localId: 'local-l',
        remoteKey: 'remote-l',
        sortTimeUtcMs: cutoff.millisecondsSinceEpoch - 1000,
      );
      when(
        () => nativeSyncApi.getAlbums(),
      ).thenAnswer((_) async => [PlatformAlbum(id: 'shared-album', name: 'Shared', isCloud: true, assetCount: 1)]);
      when(() => nativeSyncApi.getAssetIdsForAlbum('shared-album')).thenAnswer((_) async => ['local-k']);

      final result = await sut.getRemovalCandidates('user-1', cutoff, keepFavorites: false);

      expect(result.assets.map((a) => a.id), ['local-l']);
    });
  });
}
