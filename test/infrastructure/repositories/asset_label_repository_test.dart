import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;
  late AssetLabelRepository repo;

  setUp(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
    await db.customStatement('PRAGMA foreign_keys = OFF');
    repo = AssetLabelRepository(db);
    // The constructor fires LabelMlSchema.ensureSchema as a discarded
    // future (matches existing behaviour); give it a tick to finish.
    await Future.delayed(Duration.zero);
    await db.customStatement('''
      INSERT INTO local_asset_entity (id, name, type)
      VALUES ('local-1', 'a.jpg', 1)
    ''');
  });

  tearDown(() async {
    await db.close();
  });

  group('AssetLabelRepository.replaceLabels', () {
    test('sets labels_processed=2 when labels are found', () async {
      await repo.replaceLabels('local-1', [
        const AssetLabel(label: 'cat', confidence: 0.9, source: LabelSource.imageLabeler),
      ]);

      expect(await repo.isLabelsProcessed('local-1'), isTrue);
      final row = await db.customSelect(
        'SELECT labels_processed FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).getSingle();
      expect(row.data['labels_processed'], 2);
    });

    test('sets labels_processed=1 (not 0) when no labels are found — regression '
        'for the "attempted vs found" gap', () async {
      await repo.replaceLabels('local-1', []);

      expect(await repo.isLabelsProcessed('local-1'), isTrue);
      final row = await db.customSelect(
        'SELECT labels_processed FROM local_asset_entity WHERE id = ?',
        variables: [drift.Variable.withString('local-1')],
      ).getSingle();
      expect(row.data['labels_processed'], 1);
    });

    test('records a presence row keyed by the remote id when one is known', () async {
      await repo.replaceLabels('local-1', [], remoteAssetId: 'remote-1');

      final rows = await db.customSelect('SELECT asset_id FROM asset_label_scan_entity').get();
      expect(rows.map((r) => r.data['asset_id']), contains('remote-1'));
    });

    test('does not record a presence row when no remote id is known', () async {
      await repo.replaceLabels('local-1', []);

      final rows = await db.customSelect('SELECT asset_id FROM asset_label_scan_entity').get();
      expect(rows, isEmpty);
    });
  });

  group('AssetLabelRepository.isLabelsProcessed', () {
    test('returns false when never scanned', () async {
      expect(await repo.isLabelsProcessed('local-1'), isFalse);
    });

    test('returns true for both "scanned, nothing found" (1) and "scanned, found" (2)', () async {
      await db.customStatement(
        'UPDATE local_asset_entity SET labels_processed = 1 WHERE id = ?',
        ['local-1'],
      );
      expect(await repo.isLabelsProcessed('local-1'), isTrue);

      await db.customStatement(
        'UPDATE local_asset_entity SET labels_processed = 2 WHERE id = ?',
        ['local-1'],
      );
      expect(await repo.isLabelsProcessed('local-1'), isTrue);
    });
  });
}
