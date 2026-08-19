import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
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
    test('creates asset_label_entity', () async {
      await LabelMlSchema.ensureSchema(db);

      final tables = await db.customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_label_entity'",
      ).get();
      expect(tables, isNotEmpty);
    });

    test('drops the legacy labels_processed column from local_asset_entity if present', () async {
      // Simulate a device upgrading from the pre-asset_scan_entity schema.
      await db.customStatement(
        'ALTER TABLE local_asset_entity ADD COLUMN labels_processed INTEGER NOT NULL DEFAULT 0',
      );

      await LabelMlSchema.ensureSchema(db);

      final cols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
      expect(cols.map((r) => r.data['name'] as String), isNot(contains('labels_processed')));
    });

    test('drops the legacy asset_label_scan_entity presence table if present', () async {
      await db.customStatement('CREATE TABLE asset_label_scan_entity (asset_id TEXT PRIMARY KEY)');
      await db.customStatement("INSERT INTO asset_label_scan_entity (asset_id) VALUES ('asset-1')");

      await LabelMlSchema.ensureSchema(db);

      final tables = await db.customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_label_scan_entity'",
      ).get();
      expect(tables, isEmpty);
    });

    test('migrates rows from the legacy asset_label_scan_entity table into asset_scan_entity before '
        'dropping it, so a device\'s prior scan history survives the upgrade instead of being '
        're-scanned (and re-billed, for GCV labels) by the sweep', () async {
      await db.customStatement('CREATE TABLE asset_label_scan_entity (asset_id TEXT PRIMARY KEY)');
      await db.customStatement("INSERT INTO asset_label_scan_entity (asset_id) VALUES ('asset-1')");

      await LabelMlSchema.ensureSchema(db);

      expect(await FaceMlSchema.isScanned(db, 'asset-1', 'label'), isTrue);
    });

    test('creates the shared asset_scan_entity table (owned by FaceMlSchema) if not already present', () async {
      await LabelMlSchema.ensureSchema(db);

      await db.customStatement(
        "INSERT OR IGNORE INTO asset_scan_entity (asset_id, kind) VALUES ('asset-1', 'label')",
      );
      final rows = await db.customSelect(
        'SELECT asset_id FROM asset_scan_entity WHERE kind = ?',
        variables: [drift.Variable.withString('label')],
      ).get();
      expect(rows.map((r) => r.data['asset_id']), contains('asset-1'));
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
