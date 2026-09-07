import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/cleanup.service.dart';

import '../repository.mocks.dart';

void main() {
  late Drift db;
  late MockAssetMediaRepository assetMediaRepository;
  late CleanupService sut;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    assetMediaRepository = MockAssetMediaRepository();
    sut = CleanupService(assetMediaRepository, db);
  });

  tearDown(() async {
    await db.close();
  });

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
}
