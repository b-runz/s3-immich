import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minio_new/minio.dart';
import 'package:minio_new/src/minio_client.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

class MockS3Service extends Mock implements S3Service {}

class MockFaceVectorHydrationService extends Mock implements FaceVectorHydrationService {}

const _remoteDbKey = '.meta/s3immich.db.gz';

void main() {
  late Directory tempDir;
  late String tempDbPath;
  late Drift localDb;
  late MockS3Service s3;
  late MockFaceVectorHydrationService hydration;
  late GallerySyncService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('gallery_sync_pull_test_');
    tempDbPath = p.join(tempDir.path, 'downloaded_remote.db');

    localDb = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(localDb);
    await localDb.customStatement('PRAGMA foreign_keys = ON');

    s3 = MockS3Service();
    hydration = MockFaceVectorHydrationService();
    when(() => hydration.kick()).thenReturn(null);
    FaceVectorHydrationService.instance = hydration;
    // These tests only exercise pull(), which never touches localDbPath (that's
    // push()'s file to upload) — a placeholder is fine here.
    service = GallerySyncService(localDb, s3, localDbPath: p.join(tempDir.path, 'unused_local.db'), tempDbPath: tempDbPath);
  });

  tearDown(() async {
    FaceVectorHydrationService.instance = null;
    await localDb.close();
    await tempDir.delete(recursive: true);
  });

  /// Builds a real on-disk "remote" database at the real `gallery_asset`
  /// schema, via the same `AssetWriter` production code uses — so the
  /// fixture can never drift from what `pull()` actually has to read.
  ///
  /// [albumIds], if given, are inserted as bare `album` rows before [seed]
  /// runs — needed because `AssetWriter.addAlbumId`/`upsertAsset`'s
  /// `albumIds` both guard on the album already existing (a `WHERE EXISTS`
  /// check, since `INSERT OR IGNORE` alone doesn't suppress a foreign-key
  /// violation), so a fixture wanting a `gallery_album_asset` row needs its
  /// `album` row seeded first.
  Future<String> seedRemote(
    Future<void> Function(AssetWriter writer) seed, {
    List<String> albumIds = const [],
  }) async {
    final path = p.join(tempDir.path, 'remote_fixture.db');
    final remote = Drift(DatabaseConnection(NativeDatabase(File(path))));
    // Forces schema creation even when [seed] is a no-op (an "empty remote"
    // fixture) — Drift only runs its onCreate migration lazily, on the first
    // real statement, so a fixture that never queries would otherwise leave
    // the file schema-less.
    await remote.select(remote.galleryAssetEntity).get();
    for (final albumId in albumIds) {
      await remote.into(remote.albumEntity).insert(AlbumEntityCompanion.insert(albumId: albumId));
    }
    await seed(AssetWriter(remote));
    await remote.close();
    return path;
  }

  /// Stubs `downloadAndDecompress` as a plain file copy from [fixturePath] —
  /// decompression is `S3Service`'s own concern, not this service's, so the
  /// fake skips gzip entirely.
  void mockDownloadFrom(String fixturePath) {
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenAnswer((invocation) async {
      final destPath = invocation.positionalArguments[1] as String;
      await File(fixturePath).copy(destPath);
    });
  }

  Future<GalleryAssetEntityData?> localRow(String checksum) =>
      (localDb.select(localDb.galleryAssetEntity)..where((t) => t.checksum.equals(checksum))).getSingleOrNull();

  test('rows only the remote has are adopted into the local db', () async {
    final fixture = await seedRemote(
      (w) => w.upsertAsset(const GalleryAssetDraft(checksum: 'r1', name: 'RemoteOnly')),
    );
    mockDownloadFrom(fixture);

    final outcome = await service.pull();

    expect(outcome, PullOutcome.unioned);
    final row = await localRow('r1');
    expect(row, isNotNull);
    expect(row!.name, 'RemoteOnly');
  });

  test('a row the local db already has for the same checksum is not overwritten', () async {
    await AssetWriter(localDb).upsertAsset(const GalleryAssetDraft(checksum: 'dup', name: 'LocalName'));
    final fixture = await seedRemote(
      (w) => w.upsertAsset(const GalleryAssetDraft(checksum: 'dup', name: 'RemoteName')),
    );
    mockDownloadFrom(fixture);

    final outcome = await service.pull();

    expect(outcome, PullOutcome.unioned);
    final row = await localRow('dup');
    expect(row!.name, 'LocalName', reason: 'local always wins a checksum conflict');
  });

  test('a row only the local db has survives the pull untouched', () async {
    await AssetWriter(localDb).upsertAsset(const GalleryAssetDraft(checksum: 'localonly', name: 'OnlyLocal'));
    final fixture = await seedRemote((w) async {});
    mockDownloadFrom(fixture);

    final outcome = await service.pull();

    expect(outcome, PullOutcome.unioned);
    final row = await localRow('localonly');
    expect(row!.name, 'OnlyLocal');
  });

  test('adopted rows are findable by gallery_fts MATCH afterwards', () async {
    final fixture = await seedRemote(
      (w) => w.upsertAsset(const GalleryAssetDraft(checksum: 'r4', name: 'FindMeRemote')),
    );
    mockDownloadFrom(fixture);

    final outcome = await service.pull();
    expect(outcome, PullOutcome.unioned);

    final matches = await localDb
        .customSelect(
          'SELECT checksum FROM gallery_fts JOIN gallery_asset ON gallery_asset.rowid = gallery_fts.rowid '
          'WHERE gallery_fts MATCH ?',
          variables: [Variable.withString('findmeremote')],
        )
        .get();
    expect(
      matches.map((r) => r.read<String>('checksum')),
      contains('r4'),
      reason: 'Task 3\'s AFTER INSERT trigger should fire for a row adopted via INSERT OR IGNORE ... SELECT, '
          'with no separate FTS rebuild step needed',
    );
  });

  test('gallery_album_asset membership rows are unioned into the local db', () async {
    final fixture = await seedRemote((w) async {
      await w.upsertAsset(const GalleryAssetDraft(checksum: 'r5', albumIds: ['remote-album']));
    }, albumIds: ['remote-album']);
    mockDownloadFrom(fixture);

    final outcome = await service.pull();

    expect(outcome, PullOutcome.unioned);
    final rows = await localDb
        .customSelect(
          'SELECT album_id, checksum FROM gallery_album_asset WHERE checksum = ?',
          variables: [Variable.withString('r5')],
        )
        .get();
    expect(rows, hasLength(1));
    expect(rows.single.read<String>('album_id'), 'remote-album');
  });

  test('a missing remote database yields noRemote and leaves the local db unchanged', () async {
    await AssetWriter(localDb).upsertAsset(const GalleryAssetDraft(checksum: 'keep-me'));
    final response = MinioResponse.bytes(Uint8List(0), 404);
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenThrow(MinioS3Error('Not Found', null, response));

    final before = await localDb.select(localDb.galleryAssetEntity).get();
    final outcome = await service.pull();
    final after = await localDb.select(localDb.galleryAssetEntity).get();

    expect(outcome, PullOutcome.noRemote);
    expect(after.length, before.length);
    expect(after.single.checksum, 'keep-me');
  });

  test('a download failure yields failed and changes nothing', () async {
    await AssetWriter(localDb).upsertAsset(const GalleryAssetDraft(checksum: 'keep-me-2'));
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenThrow(const SocketException('network blip'));

    final outcome = await service.pull();
    final rows = await localDb.select(localDb.galleryAssetEntity).get();

    expect(outcome, PullOutcome.failed);
    expect(rows.map((r) => r.checksum), ['keep-me-2']);
  });

  test('remote is detached even when the union fails after a successful download', () async {
    // A zero-byte file is a valid (empty) SQLite database as far as ATTACH is
    // concerned, so this reaches the union loop and fails there — on the
    // first `INSERT ... SELECT FROM remote.gallery_asset`, since the empty
    // database has no such table. That is what actually exercises the
    // try/finally around DETACH, unlike a failure at the download step
    // (nothing was ever attached).
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenAnswer((invocation) async {
      final destPath = invocation.positionalArguments[1] as String;
      await File(destPath).writeAsBytes([]);
    });

    final outcome = await service.pull();

    expect(outcome, PullOutcome.failed);
    final databases = await localDb.customSelect('PRAGMA database_list').get();
    expect(databases.map((r) => r.read<String>('name')), isNot(contains('remote')));
  });

  test('a unioned pull kicks face-vector hydration exactly once', () async {
    final fixture = await seedRemote((w) => w.upsertAsset(const GalleryAssetDraft(checksum: 'h1')));
    mockDownloadFrom(fixture);

    final outcome = await service.pull();

    expect(outcome, PullOutcome.unioned);
    verify(() => hydration.kick()).called(1);
  });

  test('a noRemote pull does not kick hydration', () async {
    final response = MinioResponse.bytes(Uint8List(0), 404);
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenThrow(MinioS3Error('Not Found', null, response));

    final outcome = await service.pull();

    expect(outcome, PullOutcome.noRemote);
    verifyNever(() => hydration.kick());
  });

  test('a failed pull does not kick hydration', () async {
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenThrow(const SocketException('network blip'));

    final outcome = await service.pull();

    expect(outcome, PullOutcome.failed);
    verifyNever(() => hydration.kick());
  });

  group('tombstones', () {
    Future<int> tombstoneCount() async =>
        (await localDb.customSelect('SELECT COUNT(*) AS n FROM deleted_asset').getSingle()).read<int>('n');

    test('a remote row whose checksum is tombstoned locally is not adopted, nor are its children', () async {
      final remotePath = await seedRemote((writer) async {
        await writer.upsertAsset(
          const GalleryAssetDraft(checksum: 'gone', remoteKey: 'remote/gone.jpg', albumIds: ['album-1']),
        );
        await writer.setLabels('gone', const [LabelDraft(text: 'dog', confidence: 0.9)]);
      }, albumIds: ['album-1']);
      // Local has the row, deletes it (tombstone), then pulls the stale snapshot.
      await AssetWriter(localDb).upsertAsset(const GalleryAssetDraft(checksum: 'gone', remoteKey: 'remote/gone.jpg'));
      await AssetWriter(localDb).deleteAsset('gone');
      mockDownloadFrom(remotePath);

      final outcome = await service.pull();

      expect(outcome, PullOutcome.unioned);
      expect(await localRow('gone'), isNull);
      final labels = await localDb.customSelect("SELECT 1 FROM gallery_label WHERE checksum = 'gone'").get();
      expect(labels, isEmpty);
      final members = await localDb.customSelect("SELECT 1 FROM gallery_album_asset WHERE checksum = 'gone'").get();
      expect(members, isEmpty);
    });

    test('a non-tombstoned remote row next to a tombstoned one is still adopted', () async {
      final remotePath = await seedRemote((writer) async {
        await writer.upsertAsset(const GalleryAssetDraft(checksum: 'gone', remoteKey: 'remote/gone.jpg'));
        await writer.upsertAsset(const GalleryAssetDraft(checksum: 'kept', remoteKey: 'remote/kept.jpg'));
      });
      await AssetWriter(localDb).upsertAsset(const GalleryAssetDraft(checksum: 'gone', remoteKey: 'remote/gone.jpg'));
      await AssetWriter(localDb).deleteAsset('gone');
      mockDownloadFrom(remotePath);

      await service.pull();

      expect(await localRow('gone'), isNull);
      expect(await localRow('kept'), isNotNull);
    });

    test('a row that exists locally AND is tombstoned survives the pull untouched', () async {
      // A checksum re-discovered on the device after its own deletion: the
      // tombstone only blocks adoption from remote, it never removes a
      // local row (spec §3).
      final remotePath = await seedRemote((writer) async {
        await writer.upsertAsset(const GalleryAssetDraft(checksum: 'back', remoteKey: 'remote/back.jpg'));
      });
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'back', remoteKey: 'remote/back.jpg'));
      await writer.deleteAsset('back');
      await writer.upsertLocal('back', '1000012345');
      mockDownloadFrom(remotePath);

      await service.pull();

      final row = await localRow('back');
      expect(row, isNotNull);
      expect(row!.localId, '1000012345');
    });

    test('a checksum re-discovered locally after its own tombstone still adopts its remote labels and albums', () async {
      // The children filter is now "parent exists locally", not "checksum
      // not tombstoned" — so once `back` is re-discovered on the device
      // (upsertLocal, after its own deleteAsset), its labels and album
      // membership from the remote snapshot DO get adopted, because the
      // parent row they'd cascade-delete from is present again.
      final remotePath = await seedRemote((writer) async {
        await writer.upsertAsset(
          const GalleryAssetDraft(checksum: 'back', remoteKey: 'remote/back.jpg', albumIds: ['album-1']),
        );
        await writer.setLabels('back', const [LabelDraft(text: 'dog', confidence: 0.9)]);
      }, albumIds: ['album-1']);
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'back', remoteKey: 'remote/back.jpg'));
      await writer.deleteAsset('back');
      await writer.upsertLocal('back', '1000012345');
      mockDownloadFrom(remotePath);

      await service.pull();

      final row = await localRow('back');
      expect(row, isNotNull);
      expect(row!.localId, '1000012345');
      final labels = await localDb.customSelect("SELECT label FROM gallery_label WHERE checksum = 'back'").get();
      expect(labels.map((r) => r.read<String>('label')), contains('dog'));
      final members = await localDb
          .customSelect("SELECT album_id FROM gallery_album_asset WHERE checksum = 'back'")
          .get();
      expect(members.map((r) => r.read<String>('album_id')), contains('album-1'));
    });

    test('prunes a tombstone older than both the retention window and the last push', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 10, 1).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'old', remoteKey: 'remote/old.jpg'));
      await writer.deleteAsset('old', at: DateTime.utc(2026, 9, 1)); // 44 days ago, before the push
      mockDownloadFrom(await seedRemote((_) async {}));

      await service.pull();

      expect(await tombstoneCount(), 0);
    });

    test('keeps a tombstone older than the retention window when no push has happened since it', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 8, 1).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'unpushed', remoteKey: 'remote/unpushed.jpg'));
      await writer.deleteAsset('unpushed', at: DateTime.utc(2026, 9, 1)); // 44 days ago, but after the last push
      mockDownloadFrom(await seedRemote((_) async {}));

      await service.pull();

      expect(await tombstoneCount(), 1);
    });

    test('keeps a tombstone younger than the retention window even after a push', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 10, 14).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'fresh', remoteKey: 'remote/fresh.jpg'));
      await writer.deleteAsset('fresh', at: DateTime.utc(2026, 10, 10)); // 5 days ago
      mockDownloadFrom(await seedRemote((_) async {}));

      await service.pull();

      expect(await tombstoneCount(), 1);
    });

    test('never prunes when no push has ever succeeded', () async {
      final now = DateTime.utc(2026, 10, 15);
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: InMemoryPushScheduleStore(),
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'never', remoteKey: 'remote/never.jpg'));
      await writer.deleteAsset('never', at: DateTime.utc(2026, 1, 1));
      mockDownloadFrom(await seedRemote((_) async {}));

      await service.pull();

      expect(await tombstoneCount(), 1);
    });

    test('once its tombstone is pruned, a row still in the remote snapshot is adopted again', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 10, 1).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'zombie', remoteKey: 'remote/zombie.jpg'));
      await writer.deleteAsset('zombie', at: DateTime.utc(2026, 9, 1));
      final remotePath = await seedRemote((w) async {
        await w.upsertAsset(const GalleryAssetDraft(checksum: 'zombie', remoteKey: 'remote/zombie.jpg'));
      });
      mockDownloadFrom(remotePath);

      await service.pull(); // prunes the tombstone; the union in this same pull already ran with it present
      expect(await localRow('zombie'), isNull);
      await service.pull(); // second pull: no tombstone, row comes back

      expect(await localRow('zombie'), isNotNull);
    });

    test('a failed union prunes nothing', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 10, 1).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'old', remoteKey: 'remote/old.jpg'));
      await writer.deleteAsset('old', at: DateTime.utc(2026, 9, 1));
      when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenAnswer((invocation) async {
        await File(invocation.positionalArguments[1] as String).writeAsString('not a database');
      });

      final outcome = await service.pull();

      expect(outcome, PullOutcome.failed);
      expect(await tombstoneCount(), 1);
    });
  });
}
