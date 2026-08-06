import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/ocr_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;

  setUp(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
    await db.customStatement('PRAGMA foreign_keys = OFF');
  });

  tearDown(() async {
    await db.close();
  });

  group('OcrMlSchema.ensureSchema', () {
    test('adds ocr_text/ocr_processed to local_asset_entity and creates asset_fts', () async {
      await OcrMlSchema.ensureSchema(db);

      final cols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
      final colNames = cols.map((r) => r.data['name'] as String).toSet();
      expect(colNames, containsAll(['ocr_text', 'ocr_processed']));

      final tables = await db.customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_fts'",
      ).get();
      expect(tables, isNotEmpty);
    });

    test('creates the asset_ocr_scan_entity presence table', () async {
      await OcrMlSchema.ensureSchema(db);

      await db.customStatement(
        'INSERT OR IGNORE INTO asset_ocr_scan_entity (asset_id) VALUES (?)',
        ['asset-1'],
      );
      final rows = await db.customSelect('SELECT asset_id FROM asset_ocr_scan_entity').get();
      expect(rows.map((r) => r.data['asset_id']), contains('asset-1'));
    });

    test('is idempotent when called twice on the same connection', () async {
      await OcrMlSchema.ensureSchema(db);
      await OcrMlSchema.ensureSchema(db);
      // Reaching here without throwing proves every ALTER/CREATE guard held.
    });
  });

  group('OcrMlSchema.writeOcrText', () {
    setUp(() async {
      await OcrMlSchema.ensureSchema(db);
      await db.customStatement('''
        INSERT INTO local_asset_entity (id, name, type)
        VALUES ('local-1', 'a.jpg', 1)
      ''');
    });

    test('sets ocr_processed=2 when text is found', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', 'hello world');

      final row = await db.customSelect(
        'SELECT ocr_text, ocr_processed FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).getSingle();
      expect(row.data['ocr_text'], 'hello world');
      expect(row.data['ocr_processed'], 2);

      final fts = await db.customSelect(
        'SELECT ocr_text FROM asset_fts WHERE asset_id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).getSingle();
      expect(fts.data['ocr_text'], 'hello world');
    });

    test('sets ocr_processed=1 (not 0) when no text is found — regression for '
        'the "attempted vs found" gap', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', '');

      final row = await db.customSelect(
        'SELECT ocr_processed FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).getSingle();
      expect(row.data['ocr_processed'], 1);
    });

    test('treats whitespace-only text as "nothing found"', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', '   \n  ');

      final row = await db.customSelect(
        'SELECT ocr_processed FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).getSingle();
      expect(row.data['ocr_processed'], 1);
    });

    test('records a presence row keyed by the remote id when one is known', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', 'hello', remoteAssetId: 'remote-1');

      final rows = await db.customSelect('SELECT asset_id FROM asset_ocr_scan_entity').get();
      expect(rows.map((r) => r.data['asset_id']), contains('remote-1'));
    });

    test('does not record a presence row when no remote id is known', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', 'hello');

      final rows = await db.customSelect('SELECT asset_id FROM asset_ocr_scan_entity').get();
      expect(rows, isEmpty);
    });
  });
}
