import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/ml/ocr_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/services/db_sync.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

class MockS3Service extends Mock implements S3Service {}

void main() {
  late MockS3Service s3;
  late DbSyncService svc;
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;

    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: DriftStoreRepository(db));
  });

  tearDownAll(() async {
    debugDefaultTargetPlatformOverride = null;
    await Store.clear();
    await db.close();
  });

  setUp(() {
    s3 = MockS3Service();
    // isConfigured is read (for a debug print) on every pull(), even when the
    // test doesn't care about its value, so stub it unconditionally here.
    when(() => s3.isConfigured).thenReturn(true);
    svc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db');
  });

  tearDown(() async {
    await Store.delete(StoreKey.dbLastSyncTime);
  });

  group('DbSyncService', () {
    test('push uploads the gzip-compressed db to the remote key and writes a status file', () async {
      // push() merges remote first (pull-before-push) and only uploads once
      // that merge actually happened, so this needs a real local db (not the
      // bare `svc` fixture, which has none and reports PullOutcome.noLocalDb).
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(
        () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
      ).thenAnswer((_) async {});

      await localSvc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
      verify(() => s3.putObject('.meta/db-status.json', any(), contentType: 'application/json')).called(1);
    });

    test('push writes the local asset count into the status file', () async {
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      for (final id in ['a1', 'a2', 'a3']) {
        await localDb.customStatement('''
          INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
          VALUES ('$id', '$id.jpg', 1, 'sum-$id', 'owner-1', 0)
        ''');
      }
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      // No status file, so pull() falls through to the download branch. Seed an
      // empty-but-valid remote db there so the merge completes and push()
      // proceeds to write the status file we are asserting on.
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      final captured = verify(
        () => s3.putObject('.meta/db-status.json', captureAny(), contentType: 'application/json'),
      ).captured.single as Uint8List;
      final decoded = jsonDecode(utf8.decode(captured)) as Map<String, dynamic>;
      expect(decoded['assetCount'], 3);
      expect(decoded['lastModified'], isA<int>());
    });

    test('push publishes an assetCount that the uploaded db file actually contains', () async {
      // C2: the DB is opened WAL (db.repository.dart's beforeOpen) but
      // uploadFileGzipped streams File(dbPath).openRead() — the main file
      // alone, never the -wal beside it. A count taken through the Drift
      // connection sees WAL content, so without a checkpoint the published
      // assetCount describes rows that are not in the bytes uploaded. Rows
      // added by a backup cycle are the WAL-resident ones, and they are exactly
      // what push() runs right after.
      //
      // Asserted the only way that means anything: count the assets in a byte
      // copy of the file the upload would have read, and require the published
      // number to match it.
      final tempDir = await Directory.systemTemp.createTemp('db_sync_wal_test');
      addTearDown(() => tempDir.delete(recursive: true));
      final dbPath = p.join(tempDir.path, 'immich.sqlite');

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase(File(dbPath))));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: p.join(tempDir.path, 'vectors.sqlite'));
      addTearDown(localDb.close);
      expect(
        (await localDb.customSelect('PRAGMA journal_mode').get()).first.data.values.first,
        'wal',
        reason: 'the test is meaningless unless the local DB really is in WAL mode',
      );
      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      for (final id in ['a1', 'a2', 'a3']) {
        await localDb.customStatement('''
          INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
          VALUES ('$id', '$id.jpg', 1, 'sum-$id', 'owner-1', 0)
        ''');
      }
      final localSvc = DbSyncService(s3Service: s3, dbPath: dbPath, db: localDb);

      int? uploadedCount;
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: p.join(tempDir.path, 'seed_vectors.sqlite'));
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((invocation) async {
        // A byte copy of the main file is exactly what openRead() would stream,
        // WAL excluded — so counting in the copy counts the uploaded artifact.
        final snapshotPath = p.join(tempDir.path, 'uploaded.sqlite');
        await File(invocation.positionalArguments[1] as String).copy(snapshotPath);
        final uploaded = Drift(drift.DatabaseConnection(NativeDatabase(File(snapshotPath))));
        final rows = await uploaded.customSelect('SELECT COUNT(*) AS c FROM remote_asset_entity').get();
        uploadedCount = rows.first.data['c'] as int;
        await uploaded.close();
      });
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      final captured = verify(
        () => s3.putObject('.meta/db-status.json', captureAny(), contentType: 'application/json'),
      ).captured.single as Uint8List;
      final decoded = jsonDecode(utf8.decode(captured)) as Map<String, dynamic>;

      // Both halves matter: the equality alone would also hold if the
      // checkpoint had flushed nothing and both numbers were 0.
      expect(uploadedCount, 3, reason: 'the uploaded db file must hold the rows that were inserted');
      expect(decoded['assetCount'], uploadedCount);
    });

    test('push omits assetCount when the WAL checkpoint cannot complete', () async {
      // A wrong number is strictly worse than no number: readers treat a
      // missing assetCount as unknown and fall back to refusing an empty push,
      // whereas an over-report makes a rebuilt device compute local < remote
      // and refuse. So when the checkpoint is blocked and the count may
      // therefore describe rows the uploaded file lacks, publish no count.
      //
      // Blocked for real, by holding a read transaction open on the same file
      // from a second connection: a TRUNCATE checkpoint waits for readers to
      // finish and then reports busy.
      final tempDir = await Directory.systemTemp.createTemp('db_sync_wal_busy_test');
      addTearDown(() => tempDir.delete(recursive: true));
      final dbPath = p.join(tempDir.path, 'immich.sqlite');

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase(File(dbPath))));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: p.join(tempDir.path, 'vectors.sqlite'));
      addTearDown(localDb.close);
      // beforeOpen sets 30s, which the blocked checkpoint would otherwise wait
      // out before reporting busy.
      await localDb.customStatement('PRAGMA busy_timeout = 200');
      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await localDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('a1', 'a1.jpg', 1, 'sum-a1', 'owner-1', 0)
      ''');
      final localSvc = DbSyncService(s3Service: s3, dbPath: dbPath, db: localDb);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      final blocker = Drift(drift.DatabaseConnection(NativeDatabase(File(dbPath))));
      final release = Completer<void>();
      final blocking = blocker.transaction(() async {
        await blocker.customSelect('SELECT COUNT(*) AS c FROM remote_asset_entity').get();
        await release.future;
      });

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: p.join(tempDir.path, 'seed_vectors.sqlite'));
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      release.complete();
      await blocking;
      await blocker.close();

      // Still uploaded — a stale-by-a-WAL db.gz beats no db.gz, and omitting
      // the count degrades to the safe fallback rather than lying.
      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', dbPath)).called(1);
      final captured = verify(
        () => s3.putObject('.meta/db-status.json', captureAny(), contentType: 'application/json'),
      ).captured.single as Uint8List;
      final decoded = jsonDecode(utf8.decode(captured)) as Map<String, dynamic>;
      expect(decoded.containsKey('assetCount'), isFalse);
      expect(decoded['lastModified'], isA<int>());

      // Pins *why* the count is absent. Without these the test would also pass
      // if the checkpoint had been skipped, or if the count query had failed
      // and the omission were the pre-existing "count unavailable" path.
      final warnings = records.where((r) => r.level == Level.WARNING).map((r) => r.message).toList();
      expect(
        warnings.any((m) => m.startsWith('WAL checkpoint blocked (busy=')),
        isTrue,
        reason: 'the held read transaction must be what blocked the checkpoint',
      );
      expect(
        warnings,
        contains('publishing .meta/db-status.json without an assetCount — the WAL checkpoint did not '
            'complete, so the uploaded db.gz may hold fewer than 1 assets'),
        reason: 'the count itself was available (1); only the checkpoint failed',
      );
    });

    test('push refuses to upload when pull-before-push throws', () async {
      // downloadAndDecompress throwing makes pull() rethrow, which is the
      // network-blip case: before this guard, push() logged a warning and
      // uploaded anyway, publishing a DB that had merged nothing.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress(any(), any())).thenThrow(Exception('connection reset'));
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
      verifyNever(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')));
    });

    test('push refuses to upload when pull-before-push reports noLocalDb', () async {
      // The bare `svc` fixture (no db) is the free noLocalDb case: pull()
      // completes without throwing, but provesLocalIsCurrent is still false,
      // which is exactly the branch my ruling on noLocalDb created. Assert
      // the distinct message, not just verifyNever — that's what tells this
      // branch apart from the "pull() threw" branch covered above.
      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      await Store.delete(StoreKey.dbLastSyncTime);
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);

      await svc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(
        severeMessages,
        contains('push() aborted — pull-before-push did not complete (noLocalDb), refusing to upload'),
      );
    });

    test('push refuses to upload when the local DB holds fewer assets than the remote', () async {
      // The exact 2026-08-31 wipe: a freshly installed app whose pull reported
      // success but merged nothing, about to publish its empty DB.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${syncTime.millisecondsSinceEpoch},"assetCount":7075}',
      );
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));

      // Assert the count branch's own message: verifyNever alone would also
      // pass if push() had aborted earlier, at the pull guard.
      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(
        severeMessages,
        contains('push() aborted — local remote_asset_entity count 0 is below '
            'the remote assetCount 7075; refusing to shrink .meta/s3immich.db.gz. '
            'Cleared dbLastSyncTime so the next pull() re-downloads from S3'),
      );
    });

    test('push uploads when the local count matches the remote count', () async {
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await localDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('a1', 'a1.jpg', 1, 'sum-a1', 'owner-1', 0)
      ''');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${syncTime.millisecondsSinceEpoch},"assetCount":1}',
      );
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
    });

    test('push uploads when the local count is above the remote count', () async {
      // Decision-table row 3 away from its boundary. The matching-count test
      // above pins only equality, so a regression from `<` to `!=` would pass
      // every other case in this file; this one is what fails then. Strictly
      // greater is also the normal state of affairs — a backup cycle adds local
      // rows before push() publishes them.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      for (final id in ['a1', 'a2', 'a3', 'a4']) {
        await localDb.customStatement('''
          INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
          VALUES ('$id', '$id.jpg', 1, 'sum-$id', 'owner-1', 0)
        ''');
      }
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${syncTime.millisecondsSinceEpoch},"assetCount":2}',
      );
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
      final captured = verify(
        () => s3.putObject('.meta/db-status.json', captureAny(), contentType: 'application/json'),
      ).captured.single as Uint8List;
      final decoded = jsonDecode(utf8.decode(captured)) as Map<String, dynamic>;
      expect(decoded['assetCount'], 4);
    });

    test('push clears the stored sync time when it refuses a count shortfall', () async {
      // The recovery half of the shrink guard. S3 is the source of truth and
      // the merge is additive, so a local DB below the published count is stale
      // or damaged and the remedy is a full re-pull. Without clearing the sync
      // time the refusal is permanent: dbLastSyncTime is already at or past the
      // remote's lastModified, so every later pull() reports upToDate, nothing
      // re-downloads, and the device refuses every push forever.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${syncTime.millisecondsSinceEpoch},"assetCount":7075}',
      );
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
      expect(Store.tryGet(StoreKey.dbLastSyncTime), isNull);
    });

    test('push leaves the stored sync time alone when the pull guard refuses', () async {
      // Clearing it here would mask a failing pull behind an endless
      // re-download: the pull itself threw, so nothing suggests the local DB is
      // the stale side, and forcing a full re-merge every cycle would just burn
      // bandwidth on the same failure.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress(any(), any())).thenThrow(Exception('connection reset'));
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
      expect(Store.tryGet(StoreKey.dbLastSyncTime), syncTime.toIso8601String());
    });

    test('push refuses to upload when the local asset count cannot be established', () async {
      // Fails closed. The guard's job is to prove local >= remote, so a count
      // query that failed proves nothing and is grounds to refuse, not to skip
      // the comparison.
      //
      // Mechanism: drop remote_asset_entity from the local DB, which makes
      // _localAssetCount()'s SELECT COUNT(*) fail (caught, logged, null) while
      // leaving pull() intact — the up-to-date path below skips the download
      // and merge entirely, and its _rehydrateMissingFaceVectors() reads
      // asset_face_entity/vectors.face_vectors, never remote_asset_entity. The
      // SEVERE assertions below are what prove the abort came from the count
      // branch and not from the pull guard.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await localDb.customStatement('PRAGMA foreign_keys = OFF');
      await localDb.customStatement('DROP TABLE remote_asset_entity');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${syncTime.millisecondsSinceEpoch},"assetCount":7075}',
      );
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(
        severeMessages,
        contains('push() aborted — could not establish the local asset count to compare '
            'against the remote assetCount 7075; refusing to overwrite .meta/s3immich.db.gz'),
      );
      expect(
        severeMessages.any((m) => m.startsWith('push() aborted — pull-before-push')),
        isFalse,
        reason: 'the abort must come from the count comparison, not the pull guard',
      );
    });

    test('push refuses an empty local DB when a remote status file exists without assetCount', () async {
      // Older writer: no assetCount to compare against, but a status file
      // proves a remote DB exists, so an empty local DB must not replace it.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${syncTime.millisecondsSinceEpoch}}');
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(
        severeMessages,
        contains('push() aborted — the remote status file carries no assetCount and the local '
            'count is 0; refusing to overwrite .meta/s3immich.db.gz. '
            'Cleared dbLastSyncTime so the next pull() re-downloads from S3'),
      );
    });

    test('push refuses an unknown local count when a remote status file exists without assetCount', () async {
      // The same fallback branch as above, but with the local count
      // unavailable rather than zero — "unknown" must be refused for exactly
      // the reason zero is. Mechanism and branch proof: see the
      // count-cannot-be-established test above.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await localDb.customStatement('PRAGMA foreign_keys = OFF');
      await localDb.customStatement('DROP TABLE remote_asset_entity');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${syncTime.millisecondsSinceEpoch}}');
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(
        severeMessages,
        contains('push() aborted — the remote status file carries no assetCount and the local '
            'count is unknown; refusing to overwrite .meta/s3immich.db.gz'),
      );
      expect(
        severeMessages.any((m) => m.startsWith('push() aborted — pull-before-push')),
        isFalse,
        reason: 'the abort must come from the count comparison, not the pull guard',
      );
    });

    test('push allows an empty local DB when the bucket has no status file at all', () async {
      // Bootstrapping a fresh bucket: nothing to overwrite, so nothing to guard.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
    });

    test('push uploads when a remote status file carries no assetCount and the local DB is not empty', () async {
      // Decision-table row 5: assetCount unknown, status file present, local
      // count > 0 -> allow. Without this test a regression widening the
      // fallback's `localCount == 0` to `localCount >= 0` would refuse every
      // push against an older writer's status file and nothing would fail.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await localDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('a1', 'a1.jpg', 1, 'sum-a1', 'owner-1', 0)
      ''');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${syncTime.millisecondsSinceEpoch}}');
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
    });

    test('push refuses an empty local DB when the remote status file is corrupt JSON', () async {
      // A status file that exists but cannot be parsed — a truncated write or a
      // partial upload — must classify as decision-table row 4 (status
      // present, assetCount unknown) and refuse, NOT as row 6 (no status file,
      // bootstrapping a fresh bucket) and allow. Misclassifying it reopens the
      // 2026-08-31 wipe through a different door: an empty local DB
      // overwriting a populated remote.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      // Truncated mid-write: valid UTF-8, invalid JSON.
      when(() => s3.tryGetObject('.meta/db-status.json'))
          .thenAnswer((_) async => utf8.encode('{"lastModified":'));
      // No parseable lastModified, so pull() cannot take the up-to-date
      // short-circuit and downloads instead; seed a valid empty remote DB so
      // the merge succeeds and push() reaches the shrink guard.
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
      // The merge really did run, so this is not an early abort masquerading as
      // the guard: pull() reported merged and push() got as far as the guard.
      verify(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).called(1);

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      // Row 4's message is reachable only through the fallback branch, which
      // requires remoteStatusFound == true. The otherwise-identical row 6 test
      // above (getObject throws instead) uploads, so this message is proof the
      // corrupt file was classified as "status present", not "no status file".
      expect(
        severeMessages,
        contains('push() aborted — the remote status file carries no assetCount and the local '
            'count is 0; refusing to overwrite .meta/s3immich.db.gz. '
            'Cleared dbLastSyncTime so the next pull() re-downloads from S3'),
      );
      expect(
        severeMessages.any((m) => m.startsWith('push() aborted — pull-before-push')),
        isFalse,
        reason: 'the abort must come from the count comparison, not the pull guard',
      );
    });

    test('push refuses an empty local DB when the status fetch failed rather than 404ed', () async {
      // A status fetch that failed for any reason other than absence — a
      // network blip, a 5xx, a timeout — proves nothing about the bucket, so it
      // must classify as decision-table row 4 (status present, assetCount
      // unknown) and refuse, NOT as row 6 (fresh bucket, nothing to lose).
      // Same misclassification as the corrupt-JSON case above, through a far
      // more frequent door: before the fix both 404 and "could not fetch"
      // landed in one catch and left remoteStatusFound false.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => s3.tryGetObject('.meta/db-status.json'))
          .thenThrow(const SocketException('Failed host lookup'));
      // No parseable lastModified, so pull() cannot short-circuit and downloads
      // instead; seed a valid empty remote DB so the merge completes and push()
      // reaches the shrink guard this test is about.
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
      // Proof this is the guard refusing and not an early abort: the merge ran.
      verify(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).called(1);

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(
        severeMessages,
        contains('push() aborted — the remote status file carries no assetCount and the local '
            'count is 0; refusing to overwrite .meta/s3immich.db.gz. '
            'Cleared dbLastSyncTime so the next pull() re-downloads from S3'),
      );
    });

    test('push compares against an assetCount that JSON-encoded the number as a double', () async {
      // A writer that emitted 7075.0 still carries a usable count; degrading it
      // to "unknown" would drop a populated remote down to the weaker fallback.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      final syncTime = DateTime.utc(2026, 8, 31, 8);
      await Store.put(StoreKey.dbLastSyncTime, syncTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${syncTime.millisecondsSinceEpoch},"assetCount":7075.0}',
      );
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')))
          .thenAnswer((_) async {});

      await localSvc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));

      // The exact-count branch, with the double narrowed to 7075 — not the
      // weaker "no assetCount" fallback, and not "7075.0" in the message.
      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(
        severeMessages,
        contains('push() aborted — local remote_asset_entity count 0 is below '
            'the remote assetCount 7075; refusing to shrink .meta/s3immich.db.gz. '
            'Cleared dbLastSyncTime so the next pull() re-downloads from S3'),
      );
    });

    test('pull does nothing when the remote status shows no changes since last local sync', () async {
      final sameTime = DateTime.utc(2024, 1, 5, 12);
      await Store.put(StoreKey.dbLastSyncTime, sameTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${sameTime.millisecondsSinceEpoch}}');
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

      await svc.pull();

      // No local Drift db was supplied to this service instance, so the
      // download+merge branch (db_sync.service.dart's merge logic) is
      // intentionally not exercised by this test — only the up-to-date
      // short-circuit is covered here.
      verifyNever(() => s3.downloadAndDecompress(any(), any()));
      expect(Store.tryGet(StoreKey.dbLastSyncTime), equals(sameTime.toIso8601String()));
    });

    test('pull advances the stored last-sync-time when the remote status is newer', () async {
      final olderTime = DateTime.utc(2024, 1, 5, 10);
      final newerTime = DateTime.utc(2024, 1, 5, 13);
      await Store.put(StoreKey.dbLastSyncTime, olderTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${newerTime.millisecondsSinceEpoch}}');
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

      await svc.pull();

      expect(Store.tryGet(StoreKey.dbLastSyncTime), equals(newerTime.toIso8601String()));
      verifyNever(() => s3.downloadAndDecompress(any(), any()));
    });

    test('pull continues without throwing when no remote status file exists yet', () async {
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);

      await svc.pull();

      // Remote state is unknown, so pull() cannot skip; it should still
      // complete cleanly and advance the local sync time rather than crash.
      expect(Store.tryGet(StoreKey.dbLastSyncTime), isNotNull);
      verifyNever(() => s3.downloadAndDecompress(any(), any()));
    });

    test('pull merges has_embedding and rehydrates missing vectors from the S3 sidecar', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_face_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      // Build a "remote" DB using the app's real schema so every table the
      // unconditional merge statements reference already exists.
      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await remoteDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-1', 'a.jpg', 1, 'sum', 'owner-1', 0)
      ''');
      await remoteDb.customStatement('''
        INSERT INTO person_entity (id, owner_id, name, is_favorite, is_hidden)
        VALUES ('person-1', 'owner-1', '', 0, 0)
      ''');
      await remoteDb.customStatement('''
        INSERT INTO asset_face_entity
          (id, asset_id, person_id, image_width, image_height,
           bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
           source_type, is_visible, has_embedding)
        VALUES ('face-1', 'asset-1', 'person-1', 10000, 10000, 0, 0, 100, 100, 'ml_kit', 1, 1)
      ''');
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      final sidecarJson = utf8.encode(jsonEncode([
        {
          'faceId': 'face-1',
          'embedding': [1.0, 0.0],
        },
      ]));
      final sidecarGz = gzip.encode(sidecarJson);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });
      when(() => s3.getObject('.faces/asset-1.json.gz')).thenAnswer((_) async => sidecarGz);

      await localSvc.pull();

      final mergedFlag = await localDb.customSelect(
        'SELECT has_embedding FROM asset_face_entity WHERE id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      expect(mergedFlag.data['has_embedding'], 1);

      final rehydrated = await localDb.customSelect(
        'SELECT embedding FROM vectors.face_vectors WHERE face_id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      final blob = rehydrated.data['embedding'] as Uint8List;
      final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
      expect(floats, equals([1.0, 0.0]));

      await localDb.close();
    });

    test('pull retries missing vector rehydration even when remote status is unchanged', () async {
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      await localDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await localDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-1', 'a.jpg', 1, 'sum', 'owner-1', 0)
      ''');
      // Simulate a device stranded by a prior transient rehydration failure:
      // has_embedding is already set locally (from an earlier merge), but no
      // vector was ever fetched, and dbLastSyncTime already matches the
      // remote status — nothing looks "new" from pull()'s point of view.
      await localDb.customStatement('''
        INSERT INTO asset_face_entity
          (id, asset_id, person_id, image_width, image_height,
           bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
           source_type, is_visible, has_embedding)
        VALUES ('face-1', 'asset-1', NULL, 10000, 10000, 0, 0, 100, 100, 'ml_kit', 1, 1)
      ''');

      final sameTime = DateTime.utc(2024, 1, 5, 12);
      await Store.put(StoreKey.dbLastSyncTime, sameTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${sameTime.millisecondsSinceEpoch}}');
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

      final sidecarJson = utf8.encode(jsonEncode([
        {
          'faceId': 'face-1',
          'embedding': [1.0, 0.0],
        },
      ]));
      final sidecarGz = gzip.encode(sidecarJson);
      when(() => s3.getObject('.faces/asset-1.json.gz')).thenAnswer((_) async => sidecarGz);

      await localSvc.pull();

      // The skip-download branch must have been taken — no full DB re-fetch
      // needed just to retry a missing vector.
      verifyNever(() => s3.downloadAndDecompress(any(), any()));

      final rehydrated = await localDb.customSelect(
        'SELECT embedding FROM vectors.face_vectors WHERE face_id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      final blob = rehydrated.data['embedding'] as Uint8List;
      final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
      expect(floats, equals([1.0, 0.0]));

      await localDb.close();
    });

    // Regression coverage for the scan-tracking-simplification redesign:
    // "processed" is now a live query against asset_scan_entity/the real
    // result tables, not a cached flag — so merging the remote DB is the
    // only step needed. No backfill step exists any more (there is nothing
    // left to backfill: local_asset_entity has no face_processed/
    // ocr_processed/labels_processed columns at all).
    test('pull merges asset_scan_entity and the real scan-result tables from the remote DB, '
        'for both "scanned, nothing found" and "scanned, found" assets', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_scan_presence_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await OcrMlSchema.ensureSchema(remoteDb);
      await LabelMlSchema.ensureSchema(remoteDb);
      await remoteDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      // asset-empty: every scan kind was attempted (asset_scan_entity rows
      // exist) but found nothing (no face/label/fts rows) — the exact shape
      // a PC-side migrate.py run over a no-face landscape photo produces.
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-empty', 'empty.jpg', 1, 'sum-empty', 'owner-1', 0)
      ''');
      await FaceMlSchema.markScanned(remoteDb, 'asset-empty', 'face');
      await FaceMlSchema.markScanned(remoteDb, 'asset-empty', 'ocr');
      await FaceMlSchema.markScanned(remoteDb, 'asset-empty', 'label');

      // asset-found: every scan kind was attempted AND found something.
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-found', 'found.jpg', 1, 'sum-found', 'owner-1', 0)
      ''');
      await FaceMlSchema.markScanned(remoteDb, 'asset-found', 'face');
      await remoteDb.customStatement('''
        INSERT INTO person_entity (id, owner_id, name, is_favorite, is_hidden)
        VALUES ('person-1', 'owner-1', '', 0, 0)
      ''');
      await remoteDb.customStatement('''
        INSERT INTO asset_face_entity
          (id, asset_id, person_id, image_width, image_height,
           bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
           source_type, is_visible, has_embedding)
        VALUES ('face-1', 'asset-found', 'person-1', 10000, 10000, 0, 0, 100, 100, 'ml_kit', 1, 0)
      ''');
      await FaceMlSchema.markScanned(remoteDb, 'asset-found', 'ocr');
      await remoteDb.customStatement(
        "INSERT INTO asset_fts (asset_id, ocr_text, labels) VALUES ('asset-found', 'hello world', '')",
      );
      await FaceMlSchema.markScanned(remoteDb, 'asset-found', 'label');
      await remoteDb.customStatement(
        "INSERT INTO asset_label_entity (asset_id, label, source, confidence) "
        "VALUES ('asset-found', 'cat', 'imageLabeler', 0.9)",
      );
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await OcrMlSchema.ensureSchema(localDb);
      await LabelMlSchema.ensureSchema(localDb);
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });

      await localSvc.pull();

      // The presence table must have been merged for every (asset, kind)
      // pair — including "scanned, nothing found", which produces no real
      // data row and would otherwise be indistinguishable from "never
      // scanned".
      for (final kind in ['face', 'ocr', 'label']) {
        expect(
          await FaceMlSchema.isScanned(localDb, 'asset-empty', kind),
          isTrue,
          reason: '$kind scan was attempted for asset-empty even though nothing was found',
        );
        expect(
          await FaceMlSchema.isScanned(localDb, 'asset-found', kind),
          isTrue,
          reason: '$kind scan was attempted for asset-found',
        );
      }
      // asset-empty must not have picked up any real result rows.
      final emptyLabels = await localDb.customSelect(
        "SELECT 1 FROM asset_label_entity WHERE asset_id = 'asset-empty'",
      ).get();
      expect(emptyLabels, isEmpty);

      // asset-found's real result rows must have been merged too.
      final foundFace = await localDb.customSelect(
        "SELECT 1 FROM asset_face_entity WHERE asset_id = 'asset-found'",
      ).get();
      expect(foundFace, hasLength(1));
      final foundOcr = await localDb.customSelect(
        "SELECT ocr_text FROM asset_fts WHERE asset_id = 'asset-found'",
      ).getSingle();
      expect(foundOcr.data['ocr_text'], 'hello world');
      final foundLabel = await localDb.customSelect(
        "SELECT label FROM asset_label_entity WHERE asset_id = 'asset-found'",
      ).getSingle();
      expect(foundLabel.data['label'], 'cat');

      await localDb.close();
    });

    // Task 1 (PC importer) switched remote date columns from epoch-ms
    // INTEGER to ISO-8601 TEXT; this task drops the phone-side
    // `CASE WHEN typeof(x) = 'integer' ...` coercion that used to bridge the
    // two formats, since both sides now agree on ISO-8601. This is a
    // regression test for the plain column-to-column copy: a remote DB with
    // ISO-8601 dates in remote_asset_entity/remote_exif_entity/
    // remote_album_entity must merge into the phone's local ISO-8601
    // columns unchanged, with no coercion needed.
    test('pull copies ISO-8601 dates from the remote DB into local columns unchanged', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_iso_date_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      const createdAt = '2024-01-05T10:00:00.000Z';
      const updatedAt = '2024-01-06T11:30:00.000Z';
      const localDateTime = '2024-01-05T09:00:00.000Z';
      const deletedAt = '2024-01-07T00:00:00.000Z';
      const uploadedAt = '2024-01-05T10:05:00.000Z';
      const dateTimeOriginal = '2024-01-05T08:00:00.000Z';
      const albumCreatedAt = '2024-01-01T00:00:00.000Z';
      const albumUpdatedAt = '2024-01-02T00:00:00.000Z';

      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await remoteDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity
          (id, name, type, checksum, owner_id, visibility,
           created_at, updated_at, local_date_time, deleted_at, uploaded_at)
        VALUES
          ('asset-1', 'a.jpg', 1, 'sum-1', 'owner-1', 0,
           '$createdAt', '$updatedAt', '$localDateTime', '$deletedAt', '$uploadedAt')
      ''');
      await remoteDb.customStatement('''
        INSERT INTO remote_exif_entity (asset_id, date_time_original)
        VALUES ('asset-1', '$dateTimeOriginal')
      ''');
      await remoteDb.customStatement('''
        INSERT INTO remote_album_entity (id, name, created_at, updated_at, "order")
        VALUES ('album-1', 'My Album', '$albumCreatedAt', '$albumUpdatedAt', 0)
      ''');
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });

      await localSvc.pull();

      final asset = await localDb.customSelect(
        'SELECT created_at, updated_at, local_date_time, deleted_at, uploaded_at '
        "FROM remote_asset_entity WHERE id = 'asset-1'",
      ).getSingle();
      expect(asset.data['created_at'], createdAt);
      expect(asset.data['updated_at'], updatedAt);
      expect(asset.data['local_date_time'], localDateTime);
      expect(asset.data['deleted_at'], deletedAt);
      expect(asset.data['uploaded_at'], uploadedAt);

      final exif = await localDb.customSelect(
        "SELECT date_time_original FROM remote_exif_entity WHERE asset_id = 'asset-1'",
      ).getSingle();
      expect(exif.data['date_time_original'], dateTimeOriginal);

      final album = await localDb.customSelect(
        "SELECT created_at, updated_at FROM remote_album_entity WHERE id = 'album-1'",
      ).getSingle();
      expect(album.data['created_at'], albumCreatedAt);
      expect(album.data['updated_at'], albumUpdatedAt);

      await localDb.close();
    });

    // The version gate this replaces silently swallowed merges: a remote DB
    // reporting an old user_version was skipped by a `return`, not a `throw`,
    // so pull() reported success and push() then published a subset over it.
    // See docs/superpowers/specs/2026-08-31-v28-schema-consolidation-design.md.
    // Schema compatibility is now handled operationally (wipe the phone, update
    // S3, pull) rather than by refusing at runtime.
    test('pull merges a remote DB regardless of the user_version it reports', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_any_version_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await remoteDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-any-version', 'a.jpg', 1, 'sum-any', 'owner-1', 0)
      ''');
      // A version that the old gate would have refused outright.
      await remoteDb.customStatement('PRAGMA user_version = 1');
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });

      await localSvc.pull();

      final assets = await localDb.customSelect(
        "SELECT 1 FROM remote_asset_entity WHERE id = 'asset-any-version'",
      ).get();
      expect(assets, isNotEmpty, reason: 'the merge must no longer depend on user_version');

      await localDb.close();
    });

    test('pull logs its start and completion so a real device shows why a sync did or did not happen', () async {
      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);

      await svc.pull();

      final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
      expect(infoMessages, contains('pull() started, configured=true'));
      expect(infoMessages, contains('pull() finished'));
    });

    test('pull reports upToDate and the remote assetCount when nothing changed', () async {
      final sameTime = DateTime.utc(2024, 1, 5, 12);
      await Store.put(StoreKey.dbLastSyncTime, sameTime.toIso8601String());
      final statusJson = utf8.encode(
        '{"lastModified":${sameTime.millisecondsSinceEpoch},"assetCount":7075}',
      );
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

      final result = await svc.pull();

      expect(result.outcome, PullOutcome.upToDate);
      expect(result.remoteAssetCount, 7075);
      expect(result.remoteStatusFound, isTrue);
      expect(result.provesLocalIsCurrent, isTrue);
    });

    test('pull reports a null assetCount when the status file predates the field', () async {
      final sameTime = DateTime.utc(2024, 1, 5, 12);
      await Store.put(StoreKey.dbLastSyncTime, sameTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${sameTime.millisecondsSinceEpoch}}');
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

      final result = await svc.pull();

      expect(result.outcome, PullOutcome.upToDate);
      expect(result.remoteAssetCount, isNull);
      expect(result.remoteStatusFound, isTrue);
    });

    test('pull reports remoteStatusFound false when there is no status file at all', () async {
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);

      final result = await svc.pull();

      expect(result.remoteStatusFound, isFalse);
      expect(result.remoteAssetCount, isNull);
      // This service instance has no Drift db attached, so there was nothing to
      // merge into — distinct from a merge that ran.
      expect(result.outcome, PullOutcome.noLocalDb);
    });

    test('pull reports remoteStatusFound true when the status fetch failed rather than 404ed', () async {
      // Fails closed: only a proven absence may report false, because false is
      // the value that authorises push() to bootstrap a bucket from an empty
      // local DB. A SocketException proves nothing.
      when(() => s3.tryGetObject('.meta/db-status.json'))
          .thenThrow(const SocketException('Failed host lookup'));

      final result = await svc.pull();

      expect(result.remoteStatusFound, isTrue);
      expect(result.remoteAssetCount, isNull);
    });

    test('pull reports merged when it downloaded and merged a remote db', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_outcome_merged_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });

      final result = await localSvc.pull();

      expect(result.outcome, PullOutcome.merged);
      expect(result.provesLocalIsCurrent, isTrue);
    });

    test('pull reports alreadyInProgress when another pull is mid-flight', () async {
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final held = Completer<void>();
      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
        await held.future; // keep the first pull inside pull() until we say so
      });

      final first = localSvc.pull();
      await pumpEventQueue();
      final second = await localSvc.pull();
      expect(second.outcome, PullOutcome.alreadyInProgress);
      expect(second.provesLocalIsCurrent, isFalse);

      held.complete();
      expect((await first).outcome, PullOutcome.merged);
    });

    test('push logs and stops before writing the status file when the gzip upload itself fails', () async {
      // Needs pull-before-push to actually succeed (PullOutcome.merged) so the
      // new guard lets push() reach the upload call this test is about; the
      // bare `svc` fixture has no db and would be refused before ever getting
      // there.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenThrow(Exception('connection reset'));

      await localSvc.push();

      // push()'s *own* dbLastSyncTime write (right after a successful upload)
      // must not run — but note the internal `await pull();` call above it
      // writes dbLastSyncTime unconditionally on its own success path (see
      // db_sync.service.dart's pull()), so this test cannot assert
      // dbLastSyncTime stayed null. The reliable signal that push() stopped
      // where it should is that it never reaches the status-file write,
      // which only happens after a successful upload.
      verifyNever(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')));

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(severeMessages, contains('push() failed to upload db.gz'));
    });

    test('push aborts without uploading when the pull-before-push step throws', () async {
      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      // An unparseable stored sync time makes pull()'s own DateTime.parse
      // throw, which is not caught internally and propagates out of pull() —
      // exercising the abort path via a different throw site than the
      // downloadAndDecompress-throws test above (this one throws before
      // pull() ever looks at `_db`, so the bare `svc` fixture is fine here).
      // push() must now treat this the same way: abort and never upload,
      // rather than the old behaviour of warning and proceeding anyway.
      await Store.put(StoreKey.dbLastSyncTime, 'not-a-valid-timestamp');
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(
        () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
      ).thenAnswer((_) async {});

      await svc.push();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));

      final severeMessages = records.where((r) => r.level == Level.SEVERE).map((r) => r.message).toList();
      expect(severeMessages, contains('push() aborted — pull-before-push failed, refusing to upload'));
    });

    test('push logs a completion line on the happy path', () async {
      // Needs pull-before-push to succeed so push() reaches the completion
      // log line at all; see the note on the upload-fails test above.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
      addTearDown(localDb.close);

      final records = <LogRecord>[];
      final sub = Logger('DbSyncService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
        await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
        await seed.close();
      });
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(
        () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
      ).thenAnswer((_) async {});

      await localSvc.push();

      final infoMessages = records.where((r) => r.level == Level.INFO).map((r) => r.message).toList();
      expect(infoMessages, contains('push() started'));
      expect(infoMessages.any((m) => m.startsWith('push() completed, dbLastSyncTime=')), isTrue);
    });
    group('register', () {
      tearDown(() {
        DbSyncService.instance = null;
      });

      test('publishes the constructed service as DbSyncService.instance for this isolate', () {
        DbSyncService.instance = null;

        final registered = DbSyncService.register(drift: db, s3Service: s3, documentsPath: '/docs');

        expect(DbSyncService.instance, same(registered));
      });

      test('points the registered service at <documentsPath>/immich.sqlite', () async {
        // register() always supplies a real db, so pull-before-push must
        // actually succeed (PullOutcome.merged) for push() to reach the
        // upload this test is asserting on. Use a fresh local db rather than
        // the shared module-level `db` so this merge doesn't leak state into
        // other tests.
        final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
        await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
        addTearDown(localDb.close);

        // documentsPath must be a real writable directory: the seeding stub
        // below opens a NativeDatabase file at "$documentsPath/immich.sqlite.remote_tmp",
        // and NativeDatabase creates missing parent directories recursively —
        // a literal '/docs' would create (or, on POSIX, fail to create) a
        // directory at the filesystem root as a side effect.
        final docsDir = await Directory.systemTemp.createTemp('db_sync_register_test');
        addTearDown(() => docsDir.delete(recursive: true));

        when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
        when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
          final destPath = invocation.positionalArguments[1] as String;
          final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
          await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
          await seed.close();
        });
        when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
        when(
          () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
        ).thenAnswer((_) async {});

        DbSyncService.register(drift: localDb, s3Service: s3, documentsPath: docsDir.path);
        await DbSyncService.instance!.push();

        verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', p.join(docsDir.path, 'immich.sqlite'))).called(1);
      });
    });

    group('pushFromInstance', () {
      tearDown(() {
        DbSyncService.instance = null;
      });

      test('warns instead of silently doing nothing when this isolate never registered a service', () async {
        DbSyncService.instance = null;
        final records = <LogRecord>[];
        final sub = Logger('DbSyncService').onRecord.listen(records.add);
        addTearDown(sub.cancel);

        await DbSyncService.pushFromInstance();

        final warnings = records.where((r) => r.level == Level.WARNING).map((r) => r.message).toList();
        expect(warnings, contains('push skipped — no DbSyncService registered in this isolate'));
      });

      test('pushes through the registered service when this isolate has one', () async {
        // The bare `svc` fixture has no db, so pull() would report
        // noLocalDb and the new guard would refuse the upload; use a
        // service with a real db so pull-before-push actually succeeds.
        final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
        await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
        final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);
        addTearDown(localDb.close);

        when(() => s3.tryGetObject('.meta/db-status.json')).thenAnswer((_) async => null);
        when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
          final destPath = invocation.positionalArguments[1] as String;
          final seed = Drift(drift.DatabaseConnection(NativeDatabase(File(destPath))));
          await FaceMlSchema.ensureColumns(seed, vectorsDbPath: ':memory:');
          await seed.close();
        });
        when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
        when(
          () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
        ).thenAnswer((_) async {});
        DbSyncService.instance = localSvc;

        await DbSyncService.pushFromInstance();

        verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
      });
    });
  });
}
