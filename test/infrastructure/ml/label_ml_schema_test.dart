import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;

  setUp(() {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
  });

  tearDown(() async {
    await db.close();
  });

  group('LabelMlSchema', () {
    test('ensureSchema creates label_embedding_entity', () async {
      await LabelMlSchema.ensureSchema(db);
      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='label_embedding_entity'",
      ).get();
      expect(rows, isNotEmpty);
    });

    test('ensureSchema creates the lowercase label lookup index', () async {
      await LabelMlSchema.ensureSchema(db);
      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_asset_label_label_lower'",
      ).get();
      expect(rows, isNotEmpty);
    });

    test('ensureSchema is idempotent', () async {
      await LabelMlSchema.ensureSchema(db);
      await LabelMlSchema.ensureSchema(db); // must not throw
      final rows = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='label_embedding_entity'",
      ).get();
      expect(rows.length, 1);
    });
  });
}
