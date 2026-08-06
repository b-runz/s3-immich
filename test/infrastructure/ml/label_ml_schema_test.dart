import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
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

  group('LabelMlSchema.ensureSchema', () {
    test('creates asset_label_entity and adds labels_processed to local_asset_entity', () async {
      await LabelMlSchema.ensureSchema(db);

      final tables = await db.customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_label_entity'",
      ).get();
      expect(tables, isNotEmpty);

      final cols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
      expect(cols.map((r) => r.data['name'] as String), contains('labels_processed'));
    });

    test('creates label_embedding_entity', () async {
      await LabelMlSchema.ensureSchema(db);
      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='label_embedding_entity'",
      ).get();
      expect(rows, isNotEmpty);
    });

    test('creates the lowercase label lookup index', () async {
      await LabelMlSchema.ensureSchema(db);
      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_asset_label_label_lower'",
      ).get();
      expect(rows, isNotEmpty);
    });

    test('creates the asset_label_scan_entity presence table', () async {
      await LabelMlSchema.ensureSchema(db);

      await db.customStatement(
        'INSERT OR IGNORE INTO asset_label_scan_entity (asset_id) VALUES (?)',
        ['asset-1'],
      );
      final rows = await db.customSelect('SELECT asset_id FROM asset_label_scan_entity').get();
      expect(rows.map((r) => r.data['asset_id']), contains('asset-1'));
    });

    test('is idempotent when called twice on the same connection', () async {
      await LabelMlSchema.ensureSchema(db);
      await LabelMlSchema.ensureSchema(db); // must not throw

      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='label_embedding_entity'",
      ).get();
      expect(rows.length, 1);
    });
  });
}
