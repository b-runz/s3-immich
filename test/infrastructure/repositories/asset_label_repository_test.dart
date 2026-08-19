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
  });

  tearDown(() async {
    await db.close();
  });

  group('AssetLabelRepository.replaceLabels', () {
    test('writes labels keyed by the remote id, not the local id — regression for the '
        'behavior change where label writes now wait for a remote id like face '
        'detection already does', () async {
      await repo.replaceLabels([
        const AssetLabel(label: 'cat', confidence: 0.9, source: LabelSource.imageLabeler),
      ], remoteAssetId: 'remote-1');

      final remoteRows = await db.customSelect(
        'SELECT label FROM asset_label_entity WHERE asset_id = ?',
        variables: [drift.Variable.withString('remote-1')],
      ).get();
      expect(remoteRows.map((r) => r.data['label']), contains('cat'));

      // Nothing should land keyed by any other id (in particular, not a local id).
      final otherRows = await db.customSelect(
        "SELECT asset_id FROM asset_label_entity WHERE asset_id != 'remote-1'",
      ).get();
      expect(otherRows, isEmpty);
    });

    test('records a presence row (kind=label) keyed by the remote id', () async {
      await repo.replaceLabels([], remoteAssetId: 'remote-1');

      final rows = await db.customSelect('SELECT asset_id, kind FROM asset_scan_entity').get();
      expect(rows.map((r) => (r.data['asset_id'], r.data['kind'])), contains(('remote-1', 'label')));
    });

    test('does nothing when no remote id is known yet — no write, no presence row', () async {
      await repo.replaceLabels([
        const AssetLabel(label: 'cat', confidence: 0.9, source: LabelSource.imageLabeler),
      ]);

      final labelRows = await db.customSelect('SELECT * FROM asset_label_entity').get();
      expect(labelRows, isEmpty);
      final scanRows = await db.customSelect('SELECT * FROM asset_scan_entity').get();
      expect(scanRows, isEmpty);
    });

    test('replaces (not appends) labels for the same remote id on a second call', () async {
      await repo.replaceLabels([
        const AssetLabel(label: 'cat', confidence: 0.9, source: LabelSource.imageLabeler),
      ], remoteAssetId: 'remote-1');
      await repo.replaceLabels([
        const AssetLabel(label: 'dog', confidence: 0.8, source: LabelSource.imageLabeler),
      ], remoteAssetId: 'remote-1');

      final rows = await db.customSelect(
        'SELECT label FROM asset_label_entity WHERE asset_id = ?',
        variables: [drift.Variable.withString('remote-1')],
      ).get();
      expect(rows.map((r) => r.data['label']), ['dog']);
    });
  });

  group('AssetLabelRepository.isLabelsProcessed', () {
    test('returns false when never scanned', () async {
      expect(await repo.isLabelsProcessed('remote-1'), isFalse);
    });

    test('returns false when no remote id is known', () async {
      expect(await repo.isLabelsProcessed(null), isFalse);
    });

    test('returns true once a label scan has been recorded for that remote id, regardless of outcome', () async {
      await repo.replaceLabels([], remoteAssetId: 'remote-1');
      expect(await repo.isLabelsProcessed('remote-1'), isTrue);
    });
  });
}
