import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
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
    test('adds ocr_text to local_asset_entity and creates asset_fts', () async {
      await OcrMlSchema.ensureSchema(db);

      final cols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
      final colNames = cols.map((r) => r.data['name'] as String).toSet();
      expect(colNames, contains('ocr_text'));

      final tables = await db.customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_fts'",
      ).get();
      expect(tables, isNotEmpty);
    });

    test('drops the legacy ocr_processed column from local_asset_entity if present', () async {
      // Simulate a device upgrading from the pre-asset_scan_entity schema.
      await db.customStatement(
        'ALTER TABLE local_asset_entity ADD COLUMN ocr_processed INTEGER NOT NULL DEFAULT 0',
      );

      await OcrMlSchema.ensureSchema(db);

      final cols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
      expect(cols.map((r) => r.data['name'] as String), isNot(contains('ocr_processed')));
    });

    test('drops the legacy asset_ocr_scan_entity presence table if present', () async {
      await db.customStatement('CREATE TABLE asset_ocr_scan_entity (asset_id TEXT PRIMARY KEY)');
      await db.customStatement("INSERT INTO asset_ocr_scan_entity (asset_id) VALUES ('asset-1')");

      await OcrMlSchema.ensureSchema(db);

      final tables = await db.customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_ocr_scan_entity'",
      ).get();
      expect(tables, isEmpty);
    });

    test('migrates rows from the legacy asset_ocr_scan_entity table into asset_scan_entity before '
        'dropping it, so a device\'s prior scan history survives the upgrade', () async {
      await db.customStatement('CREATE TABLE asset_ocr_scan_entity (asset_id TEXT PRIMARY KEY)');
      await db.customStatement("INSERT INTO asset_ocr_scan_entity (asset_id) VALUES ('asset-1')");

      await OcrMlSchema.ensureSchema(db);

      expect(await FaceMlSchema.isScanned(db, 'asset-1', 'ocr'), isTrue);
    });

    test('creates the shared asset_scan_entity table (owned by FaceMlSchema) if not already present', () async {
      await OcrMlSchema.ensureSchema(db);

      await db.customStatement(
        "INSERT OR IGNORE INTO asset_scan_entity (asset_id, kind) VALUES ('asset-1', 'ocr')",
      );
      final rows = await db.customSelect('SELECT asset_id FROM asset_scan_entity WHERE kind = ?', variables: [
        drift.Variable.withString('ocr'),
      ]).get();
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

    test('writes ocr_text to local_asset_entity regardless of remote id', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', 'hello world');

      final row = await db.customSelect(
        'SELECT ocr_text FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).getSingle();
      expect(row.data['ocr_text'], 'hello world');
    });

    test('writes an empty ocr_text when no text is found', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', '');

      final row = await db.customSelect(
        'SELECT ocr_text FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).getSingle();
      expect(row.data['ocr_text'], '');
    });

    test('indexes ocr_text into asset_fts keyed by the remote id, not the local id — '
        'regression for the local-id-keyed write this replaces', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', 'hello world', remoteAssetId: 'remote-1');

      final byRemote = await db.customSelect(
        'SELECT ocr_text FROM asset_fts WHERE asset_id = ?',
        variables: [drift.Variable.withString('remote-1')],
      ).getSingle();
      expect(byRemote.data['ocr_text'], 'hello world');

      final byLocal = await db.customSelect(
        'SELECT ocr_text FROM asset_fts WHERE asset_id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).get();
      expect(byLocal, isEmpty);
    });

    test('does not write to asset_fts when no remote id is known yet', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', 'hello world');

      final rows = await db.customSelect('SELECT * FROM asset_fts').get();
      expect(rows, isEmpty);
    });

    test('records a presence row (kind=ocr) keyed by the remote id when one is known', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', 'hello', remoteAssetId: 'remote-1');

      final rows = await db.customSelect('SELECT asset_id, kind FROM asset_scan_entity').get();
      expect(rows.map((r) => (r.data['asset_id'], r.data['kind'])), contains(('remote-1', 'ocr')));
    });

    test('does not record a presence row when no remote id is known', () async {
      await OcrMlSchema.writeOcrText(db, 'local-1', 'hello');

      final rows = await db.customSelect('SELECT asset_id FROM asset_scan_entity').get();
      expect(rows, isEmpty);
    });

    test('preserves an existing labels column value when re-writing ocr_text for the same asset — '
        'regression for the DELETE+INSERT that used to clobber labels on every OCR write', () async {
      // Simulate a row that already has real label data — from a prior
      // on-device label pass, or merged in from the PC importer — before
      // this OCR write runs.
      await db.customStatement(
        "INSERT INTO asset_fts (asset_id, ocr_text, labels) VALUES ('remote-1', 'old ocr', 'cat dog')",
      );

      await OcrMlSchema.writeOcrText(db, 'local-1', 'new ocr text', remoteAssetId: 'remote-1');

      final row = await db.customSelect(
        'SELECT ocr_text, labels FROM asset_fts WHERE asset_id = ?',
        variables: [drift.Variable.withString('remote-1')],
      ).getSingle();
      expect(row.data['ocr_text'], 'new ocr text');
      expect(row.data['labels'], 'cat dog');
    });
  });
}
