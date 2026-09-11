import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/repositories/download.repository.dart';
import 'package:immich_mobile/repositories/drift_album_api_repository.dart';
import 'package:immich_mobile/services/action.service.dart';
import 'package:mocktail/mocktail.dart';

import '../repository.mocks.dart';

class MockDriftAlbumApiRepository extends Mock implements DriftAlbumApiRepository {}

class MockDownloadRepository extends Mock implements DownloadRepository {}

void main() {
  late Drift db;
  late MockAssetApiRepository assetApiRepository;
  late MockAssetMediaRepository assetMediaRepository;
  late ActionService sut;

  const remoteIds = ['2026/09/10/PXL_a.jpg', '2026/09/10/PXL_b.jpg'];
  const localIds = ['1000011156', '1000011157'];

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    assetApiRepository = MockAssetApiRepository();
    assetMediaRepository = MockAssetMediaRepository();

    when(() => assetApiRepository.delete(any(), any())).thenAnswer((_) async {});
    when(() => assetMediaRepository.existingIds(any())).thenAnswer((invocation) async {
      return invocation.positionalArguments.first as List<String>;
    });
    when(() => assetMediaRepository.deleteAll(any())).thenAnswer((invocation) async {
      return invocation.positionalArguments.first as List<String>;
    });

    sut = ActionService(
      assetApiRepository,
      MockDriftAlbumApiRepository(),
      assetMediaRepository,
      MockDownloadRepository(),
      MockTagService(),
      db,
    );
  });

  tearDown(() => db.close());

  group('trash', () {
    // Regression for the 2026-09-10 "delete doesn't work" report: trashing a
    // merged asset purged the row and the S3 objects but left the device copy
    // in DCIM, so the next full device sync re-hashed it to the same checksum,
    // recreated the row, and re-uploaded it. Trash has to take the device
    // copy with it.
    test('hard-deletes the remote copies and removes the device copies', () async {
      final spared = await sut.trash(remoteIds, localIds);

      verify(() => assetApiRepository.delete(remoteIds, true)).called(1);
      verify(() => assetMediaRepository.deleteAll(localIds)).called(1);
      expect(spared, 0, reason: 'every device copy was removed, so nothing was spared');
    });

    test('never touches device media when there are no local copies', () async {
      await sut.trash(remoteIds, const []);

      verify(() => assetApiRepository.delete(remoteIds, true)).called(1);
      verifyNever(() => assetMediaRepository.deleteAll(any()));
    });

    test('removes the device copies before the remote copies', () async {
      final order = <String>[];
      when(() => assetApiRepository.delete(any(), any())).thenAnswer((_) async => order.add('remote'));
      when(() => assetMediaRepository.deleteAll(any())).thenAnswer((_) async {
        order.add('local');
        return localIds;
      });

      await sut.trash(remoteIds, localIds);

      expect(order, ['local', 'remote']);
    });

    // Seen on device 2026-09-10 right after the fix above: three of five
    // selected photos had already left the phone (deleted in another gallery
    // app) while their rows still carried the old `local_id` — the sync keeps
    // a backed-up row's `local_id` on purpose, see
    // `LocalSyncService._forgetDeleted`. photo_manager resolves every id
    // before trashing any and throws on the first unknown one, so the whole
    // batch failed and the two copies that *were* still on the phone stayed.
    test('only asks MediaStore to trash the ids that still exist there', () async {
      when(() => assetMediaRepository.existingIds(any())).thenAnswer((_) async => ['1000011156']);

      await sut.trash(remoteIds, localIds);

      verify(() => assetMediaRepository.deleteAll(['1000011156'])).called(1);
    });

    test('skips the MediaStore call entirely when none of the ids exist any more', () async {
      when(() => assetMediaRepository.existingIds(any())).thenAnswer((_) async => const []);

      await sut.trash(remoteIds, localIds);

      verify(() => assetApiRepository.delete(remoteIds, true)).called(1);
      verifyNever(() => assetMediaRepository.deleteAll(any()));
    });

    test('a failed device removal surfaces before any remote delete is attempted', () async {
      when(() => assetMediaRepository.deleteAll(any())).thenThrow(StateError('PERMISSION_DENIED'));

      await expectLater(sut.trash(remoteIds, localIds), throwsStateError);

      verifyNever(() => assetApiRepository.delete(any(), any()));
    });

    test('an asset whose device copy was declined is left out of the remote delete', () async {
      // Rows map remote key <-> local id, which is what the sparing relies on.
      final writer = AssetWriter(db);
      await writer.upsertLocal('sum-a', '1000011156');
      await writer.updateFields('sum-a', {'remote_key': '2026/09/10/PXL_a.jpg'});
      await writer.upsertLocal('sum-b', '1000011157');
      await writer.updateFields('sum-b', {'remote_key': '2026/09/10/PXL_b.jpg'});
      // MediaStore removed only the first; the user declined the second.
      when(() => assetMediaRepository.deleteAll(any())).thenAnswer((_) async => ['1000011156']);

      final spared = await sut.trash(remoteIds, localIds);

      verify(() => assetApiRepository.delete(['2026/09/10/PXL_a.jpg'], true)).called(1);
      final b = await db
          .customSelect('SELECT local_id FROM gallery_asset WHERE checksum = ?', variables: [Variable.withString('sum-b')])
          .getSingle();
      expect(b.read<String>('local_id'), '1000011157', reason: 'the declined asset keeps its row intact');
      expect(spared, 1, reason: 'sum-b was spared because its device copy is still on the phone');
    });

    test('skips the remote call entirely when every device copy was declined', () async {
      final writer = AssetWriter(db);
      await writer.upsertLocal('sum-a', '1000011156');
      await writer.updateFields('sum-a', {'remote_key': '2026/09/10/PXL_a.jpg'});
      await writer.upsertLocal('sum-b', '1000011157');
      await writer.updateFields('sum-b', {'remote_key': '2026/09/10/PXL_b.jpg'});
      when(() => assetMediaRepository.deleteAll(any())).thenAnswer((_) async => const []);

      final spared = await sut.trash(remoteIds, localIds);

      verifyNever(() => assetApiRepository.delete(any(), any()));
      expect(spared, 2, reason: 'both device copies were declined, so both remote ids were spared');
    });

    test('an id MediaStore no longer knows counts as already gone, not as declined', () async {
      final writer = AssetWriter(db);
      await writer.upsertLocal('sum-a', '1000011156');
      await writer.updateFields('sum-a', {'remote_key': '2026/09/10/PXL_a.jpg'});
      when(() => assetMediaRepository.existingIds(any())).thenAnswer((_) async => const []);

      await sut.trash(['2026/09/10/PXL_a.jpg'], ['1000011156']);

      verifyNever(() => assetMediaRepository.deleteAll(any()));
      verify(() => assetApiRepository.delete(['2026/09/10/PXL_a.jpg'], true)).called(1);
    });

    test('a remote-only asset (no device copy) is deleted remotely as before', () async {
      await sut.trash(['2026/09/10/PXL_a.jpg'], const []);

      verifyNever(() => assetMediaRepository.deleteAll(any()));
      verify(() => assetApiRepository.delete(['2026/09/10/PXL_a.jpg'], true)).called(1);
    });

    // F2: device files are already gone by the time assetApiRepository.delete
    // runs (handler 500). Row bookkeeping must still run, or a backed-up row
    // is left with a stale local_id pointing at a file that no longer exists.
    test('runs local row bookkeeping even when the remote delete throws', () async {
      final writer = AssetWriter(db);
      await writer.upsertLocal('sum-a', '1000011156');
      await writer.updateFields('sum-a', {'remote_key': '2026/09/10/PXL_a.jpg'});
      when(() => assetApiRepository.delete(any(), any())).thenThrow(StateError('500'));

      await expectLater(sut.trash(['2026/09/10/PXL_a.jpg'], ['1000011156']), throwsStateError);

      final row = await db
          .customSelect('SELECT local_id FROM gallery_asset WHERE checksum = ?', variables: [Variable.withString('sum-a')])
          .getSingle();
      expect(row.read<String>('local_id'), '');
    });

    test(
      'a mixed selection still forgets a never-backed-up asset when the remote delete for the other asset throws',
      () async {
        final writer = AssetWriter(db);
        await writer.upsertLocal('sum-a', '1000011156');
        await writer.updateFields('sum-a', {'remote_key': '2026/09/10/PXL_a.jpg'});
        await writer.upsertLocal('sum-local', '1000011157');
        when(() => assetApiRepository.delete(any(), any())).thenThrow(StateError('500'));

        await expectLater(sut.trash(['2026/09/10/PXL_a.jpg'], ['1000011156', '1000011157']), throwsStateError);

        final localOnlyRows = await db
            .customSelect('SELECT checksum FROM gallery_asset WHERE checksum = ?', variables: [Variable.withString('sum-local')])
            .get();
        expect(localOnlyRows, isEmpty, reason: 'a never-backed-up row with no device copy left should be tombstoned');
        final tombstones = await db
            .customSelect('SELECT 1 FROM deleted_asset WHERE checksum = ?', variables: [Variable.withString('sum-local')])
            .get();
        expect(tombstones, hasLength(1));
      },
    );
  });

  group('deleteLocal', () {
    test('clears a stale local_id whose file is already gone, keeping the backed-up row', () async {
      final writer = AssetWriter(db);
      await writer.upsertLocal('sum-stale', '1000011138');
      await writer.updateFields('sum-stale', {'remote_key': '2026/09/09/PXL_a.jpg'});
      when(() => assetMediaRepository.existingIds(any())).thenAnswer((_) async => const []);

      final deleted = await sut.deleteLocal(['1000011138']);

      expect(deleted, 0);
      verifyNever(() => assetMediaRepository.deleteAll(any()));
      final row = await db
          .customSelect(
            'SELECT local_id, remote_key FROM gallery_asset WHERE checksum = ?',
            variables: [Variable.withString('sum-stale')],
          )
          .getSingle();
      expect(row.read<String>('local_id'), '');
      expect(row.read<String>('remote_key'), '2026/09/09/PXL_a.jpg');
    });

    test('drops a never-backed-up row whose file is already gone', () async {
      await AssetWriter(db).upsertLocal('sum-local-only', '1000011157');
      when(() => assetMediaRepository.existingIds(any())).thenAnswer((_) async => const []);

      await sut.deleteLocal(['1000011157']);

      final rows = await db.customSelect('SELECT checksum FROM gallery_asset').get();
      expect(rows, isEmpty);
    });
  });
}
