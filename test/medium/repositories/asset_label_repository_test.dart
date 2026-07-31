import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/ml/label_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';

import '../repository_context.dart';

void main() {
  late MediumRepositoryContext ctx;
  late AssetLabelRepository sut;

  setUp(() async {
    ctx = MediumRepositoryContext();
    await LabelMlSchema.ensureSchema(ctx.db);
    sut = AssetLabelRepository(ctx.db);
  });

  tearDown(() async {
    await ctx.dispose();
  });

  group('getUnlabeledAssetIds', () {
    test('only returns images with a real checksum in a backup-selected album', () async {
      final selectedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final noneAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.none);
      final excludedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.excluded);

      final eligible = await ctx.newLocalAsset(type: AssetType.image, checksum: 'abc');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: eligible.id);

      final notSelected = await ctx.newLocalAsset(type: AssetType.image, checksum: 'def');
      await ctx.newLocalAlbumAsset(albumId: noneAlbum.id, assetId: notSelected.id);

      final excluded = await ctx.newLocalAsset(type: AssetType.image, checksum: 'ghi');
      await ctx.newLocalAlbumAsset(albumId: excludedAlbum.id, assetId: excluded.id);

      final video = await ctx.newLocalAsset(type: AssetType.video, checksum: 'jkl');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: video.id);

      final noChecksum = await ctx.newLocalAsset(type: AssetType.image, checksum: '');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: noChecksum.id);

      final ids = await sut.getUnlabeledAssetIds();

      expect(ids, [eligible.id]);
    });

    test('excludes assets whose only selected-album membership is also excluded elsewhere', () async {
      final selectedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);

      final alreadyLabeled = await ctx.newLocalAsset(type: AssetType.image, checksum: 'abc');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: alreadyLabeled.id);
      await ctx.db.customStatement(
        'UPDATE local_asset_entity SET labels_processed = 1 WHERE id = ?',
        [alreadyLabeled.id],
      );

      final ids = await sut.getUnlabeledAssetIds();

      expect(ids, isEmpty);
    });
  });
}
