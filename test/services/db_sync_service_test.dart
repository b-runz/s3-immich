import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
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
  });
}
