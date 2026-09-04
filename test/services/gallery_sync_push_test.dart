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

  test('push with no prior pull refuses (fail-closed default)', () async {
    await service.push();

    verifyNever(() => s3.uploadFileGzipped(any(), any()));
  });

  test('many markDirty calls then one flush produce exactly one upload', () async {
    await mockPullUnioned();

    service.markDirty();
    service.markDirty();
    service.markDirty();
    service.markDirty();

    await service.flush();

    verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
  });

  test('flush with nothing dirty pulls but never uploads', () async {
    await mockPullUnioned();

    await service.flush();

    verifyNever(() => s3.uploadFileGzipped(any(), any()));
  });

  test('an upload failure leaves the dirty flag set so a later push retries', () async {
    await mockPullUnioned();
    await service.pull();

    service.markDirty();
    when(() => s3.uploadFileGzipped(any(), any())).thenThrow(Exception('S3 unavailable'));

    // First push attempt: expected to fail/refuse-to-clear-dirty.
    try {
      await service.push();
    } catch (_) {
      // Propagation is acceptable — the dirty flag must still be set either way.
    }

    // Swap in a succeeding mock and push again. If the dirty flag had been
    // cleared by the failed attempt, this would be a silent no-op — so we
    // assert the upload actually happens this time. Clear the recorded
    // interactions from the failed attempt first so this verification
    // counts only the second call.
    clearInteractions(s3);
    when(() => s3.uploadFileGzipped(any(), any())).thenAnswer((_) async {});
    await service.push();

    verify(() => s3.uploadFileGzipped(_remoteDbKey, localDbPath)).called(1);
  });
}
