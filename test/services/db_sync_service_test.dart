import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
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
      // push() merges remote first (pull-before-push); let that fail silently
      // like it does in production when there is nothing to merge yet.
      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
      when(
        () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
      ).thenAnswer((_) async {});

      await svc.push();

      verify(() => s3.uploadFileGzipped('.meta/s3immich.db.gz', '/tmp/test.db')).called(1);
      verify(() => s3.putObject('.meta/db-status.json', any(), contentType: 'application/json')).called(1);
    });

    test('pull does nothing when the remote status shows no changes since last local sync', () async {
      final sameTime = DateTime.utc(2024, 1, 5, 12);
      await Store.put(StoreKey.dbLastSyncTime, sameTime.toIso8601String());
      final statusJson = utf8.encode('{"lastModified":${sameTime.millisecondsSinceEpoch}}');
      when(() => s3.getObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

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
      when(() => s3.getObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

      await svc.pull();

      expect(Store.tryGet(StoreKey.dbLastSyncTime), equals(newerTime.toIso8601String()));
      verifyNever(() => s3.downloadAndDecompress(any(), any()));
    });

    test('pull continues without throwing when no remote status file exists yet', () async {
      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));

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

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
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
      when(() => s3.getObject('.meta/db-status.json')).thenAnswer((_) async => statusJson);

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

    // Regression coverage for the bug this whole change fixes: a photo the
    // PC importer (or another device) genuinely scanned and found nothing in
    // must still end up marked "processed" locally, not left at 0 (which is
    // indistinguishable from "never scanned" and causes the phone to redo
    // the same scan forever).
    test('pull backfills face_processed/ocr_processed/labels_processed correctly '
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
      // asset-empty: every scan type was attempted (presence rows exist) but
      // found nothing (no face/label/fts rows) — the exact shape a PC-side
      // migrate.py run over a no-face landscape photo produces.
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-empty', 'empty.jpg', 1, 'sum-empty', 'owner-1', 0)
      ''');
      await remoteDb.customStatement(
        "INSERT INTO asset_face_scan_entity (asset_id) VALUES ('asset-empty')",
      );
      await remoteDb.customStatement(
        "INSERT INTO asset_ocr_scan_entity (asset_id) VALUES ('asset-empty')",
      );
      await remoteDb.customStatement(
        "INSERT INTO asset_label_scan_entity (asset_id) VALUES ('asset-empty')",
      );

      // asset-found: every scan type was attempted AND found something.
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-found', 'found.jpg', 1, 'sum-found', 'owner-1', 0)
      ''');
      await remoteDb.customStatement(
        "INSERT INTO asset_face_scan_entity (asset_id) VALUES ('asset-found')",
      );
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
      await remoteDb.customStatement(
        "INSERT INTO asset_ocr_scan_entity (asset_id) VALUES ('asset-found')",
      );
      await remoteDb.customStatement(
        "INSERT INTO asset_fts (asset_id, ocr_text, labels) VALUES ('asset-found', 'hello world', '')",
      );
      await remoteDb.customStatement(
        "INSERT INTO asset_label_scan_entity (asset_id) VALUES ('asset-found')",
      );
      await remoteDb.customStatement(
        "INSERT INTO asset_label_entity (asset_id, label, source, confidence) "
        "VALUES ('asset-found', 'cat', 'imageLabeler', 0.9)",
      );
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await OcrMlSchema.ensureSchema(localDb);
      await LabelMlSchema.ensureSchema(localDb);
      await localDb.customStatement('''
        INSERT INTO local_asset_entity (id, name, type, checksum)
        VALUES ('local-empty', 'empty.jpg', 1, 'sum-empty')
      ''');
      await localDb.customStatement('''
        INSERT INTO local_asset_entity (id, name, type, checksum)
        VALUES ('local-found', 'found.jpg', 1, 'sum-found')
      ''');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });

      await localSvc.pull();

      final empty = await localDb.customSelect(
        'SELECT face_processed, ocr_processed, labels_processed FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-empty')],
      ).getSingle();
      expect(empty.data['face_processed'], 1, reason: 'scanned, no face found — must not stay 0');
      expect(empty.data['ocr_processed'], 1, reason: 'scanned, no text found — must not stay 0');
      expect(empty.data['labels_processed'], 1, reason: 'scanned, no labels found — must not stay 0');

      final found = await localDb.customSelect(
        'SELECT face_processed, ocr_processed, labels_processed FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-found')],
      ).getSingle();
      expect(found.data['face_processed'], 2);
      expect(found.data['ocr_processed'], 2);
      expect(found.data['labels_processed'], 2);

      // The presence tables themselves must have been merged too.
      final scanRows = await localDb.customSelect(
        'SELECT asset_id FROM asset_face_scan_entity',
      ).get();
      expect(scanRows.map((r) => r.data['asset_id']), containsAll(['asset-empty', 'asset-found']));

      await localDb.close();
    });

    // Regression coverage for the bug found 2026-08-18: pull()'s backfill
    // runs before HashService.hashAssets() in the normal sync order
    // (syncLocal -> syncRemote -> hashAssets), so a freshly-synced local
    // asset with no checksum yet can't match the checksum join and stays
    // stuck at labels_processed=0 forever — even though the matching
    // remote-scanned label data was already merged in — causing on-device
    // GCV to redundantly relabel photos the PC importer already labeled.
    test('backfillProcessedFlags re-applies the label backfill once a checksum arrives late', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_late_checksum_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await OcrMlSchema.ensureSchema(remoteDb);
      await LabelMlSchema.ensureSchema(remoteDb);
      await remoteDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-late', 'late.jpg', 1, 'sum-late', 'owner-1', 0)
      ''');
      await remoteDb.customStatement(
        "INSERT INTO asset_label_scan_entity (asset_id) VALUES ('asset-late')",
      );
      await remoteDb.customStatement(
        "INSERT INTO asset_label_entity (asset_id, label, source, confidence) "
        "VALUES ('asset-late', 'cat', 'imageLabeler', 0.9)",
      );
      await remoteDb.close();

      // Local asset has no checksum yet — simulates a photo synced down by
      // syncLocal() before HashService.hashAssets() has run this cycle.
      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      await OcrMlSchema.ensureSchema(localDb);
      await LabelMlSchema.ensureSchema(localDb);
      await localDb.customStatement('''
        INSERT INTO local_asset_entity (id, name, type, checksum) VALUES ('local-late', 'late.jpg', 1, '')
      ''');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });

      await localSvc.pull();

      final beforeHash = await localDb.customSelect(
        "SELECT labels_processed FROM local_asset_entity WHERE id = 'local-late'",
      ).getSingle();
      expect(
        beforeHash.data['labels_processed'],
        0,
        reason: 'no checksum yet at merge time — the join cannot match, so it must not have flipped',
      );

      // HashService.hashAssets() computes the checksum sometime after pull().
      await localDb.customStatement(
        "UPDATE local_asset_entity SET checksum = 'sum-late' WHERE id = 'local-late'",
      );

      await localSvc.backfillProcessedFlags();

      final afterHash = await localDb.customSelect(
        "SELECT labels_processed FROM local_asset_entity WHERE id = 'local-late'",
      ).getSingle();
      expect(afterHash.data['labels_processed'], 2);

      await localDb.close();
    });

    // Regression coverage for the second half of the 2026-08-18 bug: PC
    // importer runs that predate presence-table tracking (added 2026-08-06)
    // never wrote an asset_label_scan_entity row at all, even though they
    // did write real asset_label_entity rows. The backfill must not require
    // the presence row when real label data already proves a scan happened.
    test('backfillProcessedFlags backfills from real label rows even with no presence row', () async {
      final db = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');
      await OcrMlSchema.ensureSchema(db);
      await LabelMlSchema.ensureSchema(db);
      addTearDown(() => db.close());

      await db.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await db.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-no-presence', 'old.jpg', 1, 'sum-no-presence', 'owner-1', 0)
      ''');
      // Real label data with no matching asset_label_scan_entity row —
      // the exact shape a pre-2026-08-06 PC importer run produces.
      await db.customStatement(
        "INSERT INTO asset_label_entity (asset_id, label, source, confidence) "
        "VALUES ('asset-no-presence', 'dog', 'imageLabeler', 0.8)",
      );
      await db.customStatement('''
        INSERT INTO local_asset_entity (id, name, type, checksum)
        VALUES ('local-no-presence', 'old.jpg', 1, 'sum-no-presence')
      ''');

      final svcNoPresence = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: db);
      await svcNoPresence.backfillProcessedFlags();

      final result = await db.customSelect(
        "SELECT labels_processed FROM local_asset_entity WHERE id = 'local-no-presence'",
      ).getSingle();
      expect(result.data['labels_processed'], 2);
    });
  });
}
