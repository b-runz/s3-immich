import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/domain/services/hash.service.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';

import '../../domain/service.mock.dart';

void main() {
  late Drift db;
  late MockNativeSyncApi nativeSyncApi;
  late HashService sut;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    nativeSyncApi = MockNativeSyncApi();
    sut = HashService(nativeSyncApi: nativeSyncApi, drift: db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> seedImportFailure(String localId, {int attempts = 1}) async {
    await db.customStatement(
      'INSERT INTO import_failure (local_id, reason, attempts, last_try_utc_ms) VALUES (?, ?, ?, 0)',
      [localId, 'previous failure', attempts],
    );
  }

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

  test('no failures recorded is a no-op that never calls the native hasher', () async {
    await sut.hashAssets();
    verifyNever(() => nativeSyncApi.hashAssets(any(), allowNetworkAccess: any(named: 'allowNetworkAccess')));
  });

  test('a retry that now succeeds writes the row via upsertLocal and clears the failure', () async {
    await seedImportFailure('local-1');
    when(
      () => nativeSyncApi.hashAssets(['local-1'], allowNetworkAccess: true),
    ).thenAnswer((_) async => [HashResult(assetId: 'local-1', hash: 'checksum-1')]);

    await sut.hashAssets();

    final row = await assetByLocalId('local-1');
    expect(row, isNotNull);
    expect(row!.read<String>('checksum'), 'checksum-1');
    expect(await importFailureFor('local-1'), isNull);
  });

  test('a retry that fails again bumps attempts rather than being dropped', () async {
    await seedImportFailure('local-2');
    when(
      () => nativeSyncApi.hashAssets(['local-2'], allowNetworkAccess: true),
    ).thenAnswer((_) async => [HashResult(assetId: 'local-2', error: 'still corrupt')]);

    await sut.hashAssets();

    final failure = await importFailureFor('local-2');
    expect(failure, isNotNull);
    expect(failure!.read<int>('attempts'), 2);
  });

  test('a local id that has exhausted its retry budget is left alone', () async {
    await seedImportFailure('local-3', attempts: 3);

    await sut.hashAssets();

    verifyNever(() => nativeSyncApi.hashAssets(any(), allowNetworkAccess: any(named: 'allowNetworkAccess')));
  });
}
