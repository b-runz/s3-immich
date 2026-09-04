import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

Future<List<String>> _matches(Drift db, String match) async {
  final rows = await db
      .customSelect('SELECT checksum FROM gallery_fts JOIN gallery_asset ON gallery_asset.rowid = gallery_fts.rowid '
          'WHERE gallery_fts MATCH ?', variables: [Variable.withString(match)])
      .get();
  return rows.map((r) => r.read<String>('checksum')).toList();
}

void main() {
  late Drift db;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertAsset({
    required String checksum,
    String ocrText = '',
    String labelText = '',
    String nameNormalized = '',
  }) async {
    await db
        .into(db.galleryAssetEntity)
        .insert(
          GalleryAssetEntityCompanion.insert(
            checksum: Value(checksum),
            ocrText: Value(ocrText),
            labelText: Value(labelText),
            nameNormalized: Value(nameNormalized),
          ),
        );
  }

  group('gallery_fts', () {
    test('an inserted asset is findable by a bare MATCH on its ocr_text', () async {
      await insertAsset(checksum: 'c1', ocrText: 'receipt total forty dollars');

      final results = await _matches(db, 'forty');

      expect(results, contains('c1'));
    });

    test('a column-scoped match finds the row in the right column but not a wrong one', () async {
      await insertAsset(checksum: 'c2', ocrText: 'zzocrterm', nameNormalized: 'img 0002 jpg');

      final scopedRight = await _matches(db, 'ocr_text : zzocrterm');
      final scopedWrong = await _matches(db, 'name_normalized : zzocrterm');

      expect(scopedRight, contains('c2'));
      expect(scopedWrong, isNot(contains('c2')));
    });

    test('updating label_text drops the old term and adds the new one', () async {
      await insertAsset(checksum: 'c3', labelText: 'dog beach');

      expect(await _matches(db, 'dog'), contains('c3'));

      await (db.update(db.galleryAssetEntity)..where((t) => t.checksum.equals('c3'))).write(
        const GalleryAssetEntityCompanion(labelText: Value('cat park')),
      );

      expect(await _matches(db, 'dog'), isNot(contains('c3')));
      expect(await _matches(db, 'cat'), contains('c3'));
    });

    test('deleting the asset removes it from search', () async {
      await insertAsset(checksum: 'c4', ocrText: 'deleteme text');
      expect(await _matches(db, 'deleteme'), contains('c4'));

      await (db.delete(db.galleryAssetEntity)..where((t) => t.checksum.equals('c4'))).go();

      expect(await _matches(db, 'deleteme'), isNot(contains('c4')));
    });

    test('calling ensureFts twice is a no-op that preserves existing rows', () async {
      await insertAsset(checksum: 'c5', ocrText: 'still here after ensureFts');

      await ensureFts(db);
      await ensureFts(db);

      final assetRows = await db.select(db.galleryAssetEntity).get();
      expect(assetRows.map((r) => r.checksum), contains('c5'));
      expect(await _matches(db, 'here'), contains('c5'));
    });
  });
}
