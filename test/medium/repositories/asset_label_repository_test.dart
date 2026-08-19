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

  group('getUnscannedAssetIds', () {
    test('only returns images with a matching remote asset in a backup-selected album', () async {
      final user = await ctx.newUser();
      final selectedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);
      final noneAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.none);
      final excludedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.excluded);

      final eligible = await ctx.newLocalAsset(type: AssetType.image, checksum: 'abc');
      await ctx.newRemoteAsset(ownerId: user.id, checksum: 'abc');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: eligible.id);

      final notSelected = await ctx.newLocalAsset(type: AssetType.image, checksum: 'def');
      await ctx.newRemoteAsset(ownerId: user.id, checksum: 'def');
      await ctx.newLocalAlbumAsset(albumId: noneAlbum.id, assetId: notSelected.id);

      final excluded = await ctx.newLocalAsset(type: AssetType.image, checksum: 'ghi');
      await ctx.newRemoteAsset(ownerId: user.id, checksum: 'ghi');
      await ctx.newLocalAlbumAsset(albumId: excludedAlbum.id, assetId: excluded.id);

      final video = await ctx.newLocalAsset(type: AssetType.video, checksum: 'jkl');
      await ctx.newRemoteAsset(ownerId: user.id, checksum: 'jkl');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: video.id);

      // Not yet uploaded: no matching remote_asset_entity row for this checksum,
      // so the eligibility join can never match it — replaces the old explicit
      // "checksum IS NOT NULL" filter now that the join itself enforces this.
      final notUploaded = await ctx.newLocalAsset(type: AssetType.image, checksum: 'notuploaded');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: notUploaded.id);

      final ids = await sut.getUnscannedAssetIds('label');

      expect(ids, [eligible.id]);
    });

    test('excludes assets already recorded as scanned for that kind, but not for a different kind', () async {
      final user = await ctx.newUser();
      final selectedAlbum = await ctx.newLocalAlbum(backupSelection: BackupSelection.selected);

      final alreadyLabeled = await ctx.newLocalAsset(type: AssetType.image, checksum: 'abc');
      final remote1 = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'abc');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: alreadyLabeled.id);
      await ctx.db.customStatement(
        "INSERT INTO asset_scan_entity (asset_id, kind) VALUES (?, 'label')",
        [remote1.id],
      );

      final stillNeedsLabel = await ctx.newLocalAsset(type: AssetType.image, checksum: 'def');
      final remote2 = await ctx.newRemoteAsset(ownerId: user.id, checksum: 'def');
      await ctx.newLocalAlbumAsset(albumId: selectedAlbum.id, assetId: stillNeedsLabel.id);
      await ctx.db.customStatement(
        "INSERT INTO asset_scan_entity (asset_id, kind) VALUES (?, 'ocr')",
        [remote2.id],
      );

      final labelIds = await sut.getUnscannedAssetIds('label');
      final ocrIds = await sut.getUnscannedAssetIds('ocr');

      expect(labelIds, [stillNeedsLabel.id]);
      expect(ocrIds, [alreadyLabeled.id]);
    });
  });
}
