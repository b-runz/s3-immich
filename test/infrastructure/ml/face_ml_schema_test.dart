import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:path/path.dart' as p;

Future<void> _insertLegacyFace(Drift db, {required String id, required Float32List embedding}) async {
  await db.customStatement('''
    INSERT INTO asset_face_entity
      (id, asset_id, person_id, image_width, image_height,
       bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
       source_type, is_visible, face_embedding)
    VALUES (?, 'asset-1', NULL, 10000, 10000, 0, 0, 100, 100, 'ml_kit', 1, ?)
  ''', [id, embedding.buffer.asUint8List()]);
}

void main() {
  late Drift db;

  setUp(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
    await db.customStatement('PRAGMA foreign_keys = OFF');
  });

  tearDown(() async {
    await db.close();
  });

  group('FaceMlSchema.ensureColumns', () {
    test('adds has_embedding to asset_face_entity', () async {
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');

      final faceCols = await db.customSelect('PRAGMA table_info(asset_face_entity)').get();
      expect(faceCols.map((r) => r.data['name'] as String), contains('has_embedding'));
    });

    test('drops the legacy face_processed column from local_asset_entity if present', () async {
      // Simulate a device upgrading from the pre-asset_scan_entity schema.
      await db.customStatement(
        'ALTER TABLE local_asset_entity ADD COLUMN face_processed INTEGER NOT NULL DEFAULT 0',
      );

      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');

      final assetCols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
      expect(assetCols.map((r) => r.data['name'] as String), isNot(contains('face_processed')));
    });

    test('is a no-op for face_processed on a fresh database that never had it', () async {
      // Reaching here without throwing proves the "drop if present" guard
      // doesn't blow up when the column was never added in the first place.
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');
    });

    test('drops the legacy asset_face_scan_entity presence table if present', () async {
      await db.customStatement('CREATE TABLE asset_face_scan_entity (asset_id TEXT PRIMARY KEY)');
      await db.customStatement("INSERT INTO asset_face_scan_entity (asset_id) VALUES ('asset-1')");

      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');

      final tables = await db.customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_face_scan_entity'",
      ).get();
      expect(tables, isEmpty);
    });

    test('migrates rows from the legacy asset_face_scan_entity table into asset_scan_entity before '
        'dropping it, so a device\'s prior scan history survives the upgrade instead of being '
        're-scanned (and, for labels, re-billed) by the sweep', () async {
      await db.customStatement('CREATE TABLE asset_face_scan_entity (asset_id TEXT PRIMARY KEY)');
      await db.customStatement("INSERT INTO asset_face_scan_entity (asset_id) VALUES ('asset-1')");

      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');

      expect(await FaceMlSchema.isScanned(db, 'asset-1', 'face'), isTrue);
    });

    test('creates asset_scan_entity with a composite (asset_id, kind) primary key', () async {
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');

      final cols = await db.customSelect('PRAGMA table_info(asset_scan_entity)').get();
      final pkPosByName = {for (final r in cols) r.data['name'] as String: r.data['pk'] as int};
      expect(pkPosByName['asset_id'], 1);
      expect(pkPosByName['kind'], 2);

      // Functional check: same asset_id with different kinds is fine
      // (composite key), but the same (asset_id, kind) pair is not.
      await db.customStatement("INSERT INTO asset_scan_entity (asset_id, kind) VALUES ('asset-1', 'face')");
      await db.customStatement("INSERT INTO asset_scan_entity (asset_id, kind) VALUES ('asset-1', 'ocr')");
      await expectLater(
        db.customStatement("INSERT INTO asset_scan_entity (asset_id, kind) VALUES ('asset-1', 'face')"),
        throwsA(anything),
      );
    });

    test('is idempotent when called twice on the same connection', () async {
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');
      // Reaching here without throwing proves the ATTACH and ALTER TABLE
      // guards both held on the second call.
    });

    test('migrates existing face_embedding BLOB data into the local vector store', () async {
      // Simulate a device upgrading from the pre-sidecar schema: face_embedding
      // already has data, has_embedding does not exist yet.
      await db.customStatement('ALTER TABLE asset_face_entity ADD COLUMN face_embedding BLOB');
      await _insertLegacyFace(db, id: 'face-1', embedding: Float32List.fromList([1.0, 2.0]));

      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');

      final flagRow = await db.customSelect(
        'SELECT has_embedding FROM asset_face_entity WHERE id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      expect(flagRow.data['has_embedding'], 1);

      final vectorRow = await db.customSelect(
        'SELECT embedding FROM vectors.face_vectors WHERE face_id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      final blob = vectorRow.data['embedding'] as Uint8List;
      final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
      expect(floats, equals([1.0, 2.0]));

      final remainingCols = await db.customSelect('PRAGMA table_info(asset_face_entity)').get();
      final remainingNames = remainingCols.map((r) => r.data['name'] as String).toSet();
      if (remainingNames.contains('face_embedding')) {
        // DROP COLUMN unsupported by the bundled sqlite3 — acceptable, but
        // the leftover column must be NULLed out, never left with data.
        final leftover = await db.customSelect(
          'SELECT face_embedding FROM asset_face_entity WHERE face_embedding IS NOT NULL',
        ).get();
        expect(leftover, isEmpty);
      }
    });
  });

  group('FaceMlSchema.ensureVectorsAttached', () {
    test('handles a vectors db path containing a single quote', () async {
      // Regression test for the SQL injection anti-pattern fixed in the
      // sibling Python module (commit bc5cca55): ATTACH DATABASE must use
      // parameter binding, not raw string interpolation, or a path segment
      // containing a single quote breaks (or worse, injects into) the SQL.
      final tempDir = Directory.systemTemp.createTempSync('face_ml_schema_test_');
      final quotedDir = Directory(p.join(tempDir.path, "o'brien"))..createSync(recursive: true);
      final vectorsDbPath = p.join(quotedDir.path, 'face_vectors.sqlite');

      try {
        await FaceMlSchema.ensureVectorsAttached(db, vectorsDbPath: vectorsDbPath);

        await db.customStatement(
          'INSERT INTO vectors.face_vectors (face_id, embedding) VALUES (?, ?)',
          ['face-quote-test', Uint8List.fromList([1, 2, 3, 4])],
        );

        final row = await db.customSelect(
          'SELECT embedding FROM vectors.face_vectors WHERE face_id = ?',
          variables: [drift.Variable.withString('face-quote-test')],
        ).getSingle();
        expect(row.data['embedding'], equals(Uint8List.fromList([1, 2, 3, 4])));
      } finally {
        await db.customStatement('DETACH DATABASE vectors');
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      }
    });
  });
}
