import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minio_new/minio.dart';
import 'package:minio_new/src/minio_client.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

class MockS3Service extends Mock implements S3Service {}

const _remoteDbKey = '.meta/s3immich.db.gz';

void main() {
  late Directory tempDir;
  late String localDbPath;
  late String remoteTempPath;
  late Drift localDb;
  late MockS3Service s3;
  late GallerySyncService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('gallery_sync_push_test_');
    localDbPath = p.join(tempDir.path, 'local.db');
    remoteTempPath = p.join(tempDir.path, 'downloaded_remote.db');

    localDb = Drift(DatabaseConnection(NativeDatabase(File(localDbPath))));
    // Force schema creation eagerly, same reasoning as the pull test's
    // seedRemote helper: Drift's onCreate runs lazily on the first real
    // statement.
    await localDb.select(localDb.galleryAssetEntity).get();
    await ensureFts(localDb);
    await localDb.customStatement('PRAGMA foreign_keys = ON');

    s3 = MockS3Service();
    // Default: no S3 call is expected to succeed unless a test stubs it —
    // registering a fallback value keeps mocktail happy about `any()`.
    when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
    when(
      () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
    ).thenAnswer((_) async {});

    service = GallerySyncService(localDb, s3, localDbPath: localDbPath, tempDbPath: remoteTempPath);
  });

  tearDown(() async {
    await localDb.close();
    await tempDir.delete(recursive: true);
  });

  /// Stubs a `pull()` that fails at the download step (no fixture needed).
  void mockPullFailed() {
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenThrow(const SocketException('network blip'));
  }

  /// Stubs a `pull()` that finds no remote database at all.
  void mockPullNoRemote() {
    final response = MinioResponse.bytes(Uint8List(0), 404);
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenThrow(MinioS3Error('Not Found', null, response));
  }

  /// Stubs a `pull()` that succeeds by handing back an empty (but valid)
  /// remote database — enough for the union loop to run over zero rows and
  /// return `unioned`.
  Future<void> mockPullUnioned() async {
    final remotePath = p.join(tempDir.path, 'remote_fixture.db');
    final remote = Drift(DatabaseConnection(NativeDatabase(File(remotePath))));
    await remote.select(remote.galleryAssetEntity).get();
    await remote.close();
    when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenAnswer((invocation) async {
      final destPath = invocation.positionalArguments[1] as String;
      await File(remotePath).copy(destPath);
    });
  }

  test('push after a failed pull uploads nothing', () async {
    mockPullFailed();
    final outcome = await service.pull();
    expect(outcome, PullOutcome.failed);

    await service.push();

    verifyNever(() => s3.uploadFileGzipped(any(), any()));
  });

  test('push after a noRemote pull uploads (bootstrapping an empty bucket)', () async {
    mockPullNoRemote();
    final outcome = await service.pull();
    expect(outcome, PullOutcome.noRemote);

    await service.push();

    verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
  });

  test('push after a unioned pull uploads with the right key', () async {
    await mockPullUnioned();
    final outcome = await service.pull();
    expect(outcome, PullOutcome.unioned);

    await service.push();

    verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
  });

  test('push after a unioned pull publishes the status file with a fresh timestamp', () async {
    await mockPullUnioned();
    await service.pull();

    final before = DateTime.now().toUtc().millisecondsSinceEpoch;
    await service.push();

    final captured = verify(
      () => s3.putObject('.meta/db-status.json', captureAny(), contentType: 'application/json'),
    ).captured;
    expect(captured, hasLength(1));
    final body = captured.single as List<int>;
    final decoded = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;

    expect(decoded.length, 1);
    expect(decoded['lastModified'], isA<int>());
    expect(decoded['lastModified'] as int, greaterThanOrEqualTo(before));
  });

  test('the status file is published after the database upload', () async {
    await mockPullUnioned();
    await service.pull();

    await service.push();

    verifyInOrder([
      () => s3.uploadFileGzipped(_remoteDbKey, localDbPath),
      () => s3.putObject('.meta/db-status.json', any(), contentType: 'application/json'),
    ]);
  });

  test('push after a failed pull never publishes the status file', () async {
    mockPullFailed();
    await service.pull();

    await service.push();

    verifyNever(() => s3.putObject(any(), any(), contentType: any(named: 'contentType')));
  });

  test('a status-file failure leaves the dirty flag set so a later flush retries', () async {
    await mockPullUnioned();
    await service.pull();

    await service.markDirty();
    when(
      () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
    ).thenThrow(Exception('S3 unavailable'));

    // First push attempt: the status write throws, and push() must let it
    // out rather than swallowing it — a status failure is an upload failure,
    // and a caller that sees a clean return would believe the snapshot and
    // its marker are both published. push() itself doesn't consult _dirty
    // (only flush() does), so this call can't prove anything about the flag;
    // the second half below does that.
    await expectLater(service.push(), throwsA(isA<Exception>()));

    // Swap in a succeeding mock and call flush() — not push() — for the
    // second half, exactly as the sibling upload-failure test above does.
    clearInteractions(s3);
    when(
      () => s3.putObject(any(), any(), contentType: any(named: 'contentType')),
    ).thenAnswer((_) async {});
    await service.flush();

    verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
    verify(
      () => s3.putObject('.meta/db-status.json', any(), contentType: 'application/json'),
    ).called(1);
  });

  test('push with no prior pull refuses (fail-closed default)', () async {
    await service.push();

    verifyNever(() => s3.uploadFileGzipped(any(), any()));
  });

  test('many markDirty calls then one flush produce exactly one upload', () async {
    await mockPullUnioned();

    await service.markDirty();
    await service.markDirty();
    await service.markDirty();
    await service.markDirty();

    await service.flush();

    verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
  });

  test('flush with nothing dirty pulls but never uploads', () async {
    await mockPullUnioned();

    await service.flush();

    verifyNever(() => s3.uploadFileGzipped(any(), any()));
  });

  group('push schedule — four uploads a day', () {
    late InMemoryPushScheduleStore schedule;
    late DateTime clock;

    GallerySyncService build() => GallerySyncService(
      localDb,
      s3,
      localDbPath: localDbPath,
      tempDbPath: remoteTempPath,
      schedule: schedule,
      now: () => clock,
    );

    setUp(() {
      schedule = InMemoryPushScheduleStore();
      clock = DateTime.utc(2026, 9, 9, 6);
      service = build();
    });

    test('pushInterval is six hours, i.e. four uploads a day', () {
      expect(GallerySyncService.pushInterval, const Duration(hours: 6));
      expect(const Duration(days: 1).inMinutes ~/ GallerySyncService.pushInterval.inMinutes, 4);
    });

    test('a store that has never pushed is due immediately', () async {
      await mockPullUnioned();
      await service.markDirty();

      await service.flush();

      verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
      expect(schedule.dirty, isFalse);
      expect(schedule.lastPushUtcMs, clock.millisecondsSinceEpoch);
    });

    test('a dirty flush inside pushInterval of the last push does not upload', () async {
      await mockPullUnioned();
      await service.markDirty();
      await service.flush();
      clearInteractions(s3);

      clock = clock.add(const Duration(hours: 5, minutes: 59));
      await service.markDirty();
      await service.flush();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
      expect(schedule.dirty, isTrue, reason: 'the pending mutation must still be remembered for the next due flush');
    });

    test('a dirty flush once pushInterval has elapsed uploads', () async {
      await mockPullUnioned();
      await service.markDirty();
      await service.flush();
      clearInteractions(s3);

      clock = clock.add(GallerySyncService.pushInterval);
      await service.markDirty();
      await service.flush();

      verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
    });

    test('a due flush with nothing dirty still does not upload', () async {
      await mockPullUnioned();
      await service.markDirty();
      await service.flush();
      clearInteractions(s3);

      clock = clock.add(const Duration(days: 2));
      await service.flush();

      verifyNever(() => s3.uploadFileGzipped(any(), any()));
    });

    test('dirty and last-push time survive a fresh service instance on the same store', () async {
      // The background isolate is torn down after every cycle, so the service
      // that marked dirty in one cycle is never the one that flushes in the
      // next. Only what the schedule store remembers carries across.
      await mockPullUnioned();
      await service.markDirty();
      await service.flush();
      clearInteractions(s3);

      clock = clock.add(const Duration(hours: 1));
      await build().markDirty();

      clock = clock.add(const Duration(hours: 2));
      await build().flush();
      verifyNever(() => s3.uploadFileGzipped(any(), any()));

      clock = clock.add(const Duration(hours: 3));
      await build().flush();
      verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
    });
  });

  test('an upload failure leaves the dirty flag set so a later flush retries', () async {
    await mockPullUnioned();
    await service.pull();

    await service.markDirty();
    when(() => s3.uploadFileGzipped(any(), any())).thenThrow(Exception('S3 unavailable'));

    // First push attempt: expected to fail. push() itself doesn't consult
    // _dirty (only flush() does), so this call alone can't prove anything
    // about the flag — it's here only to make the upload throw and confirm
    // _dirty is still true afterwards, which the second half then verifies.
    try {
      await service.push();
    } catch (_) {
      // Propagation is acceptable — the dirty flag must still be set either way.
    }

    // Swap in a succeeding mock and call flush() — not push() — for the
    // second half. flush() is the method that actually branches on _dirty
    // (`if (_dirty) await push();`): if the failed attempt above had wrongly
    // cleared the flag, flush() would skip push() entirely and no upload
    // would happen here. So this assertion is only meaningful because it
    // goes through flush(); the same assertion after a direct push() call
    // would pass unconditionally, since push() uploads regardless of _dirty.
    // Clear the recorded interactions from the failed attempt first so this
    // verification counts only the second call.
    clearInteractions(s3);
    when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
    await service.flush();

    verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
  });

  group('markDirty', () {
    test('writes the flag once when clean and not again while already dirty', () async {
      final schedule = _CountingScheduleStore();
      final counted = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: p.join(tempDir.path, 'unused_remote.db'),
        schedule: schedule,
      );

      await counted.markDirty();
      await counted.markDirty();
      await counted.markDirty();

      expect(schedule.dirty, isTrue);
      expect(schedule.setDirtyCalls, 1);
    });
  });
}

class _CountingScheduleStore implements PushScheduleStore {
  @override
  bool dirty = false;
  @override
  int? lastPushUtcMs;
  int setDirtyCalls = 0;

  @override
  Future<void> setDirty(bool value) async {
    setDirtyCalls++;
    dirty = value;
  }

  @override
  Future<void> setLastPushUtcMs(int value) async => lastPushUtcMs = value;
}
