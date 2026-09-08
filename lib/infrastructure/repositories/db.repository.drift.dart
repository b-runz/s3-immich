// dart format width=80
// ignore_for_file: type=lint
import 'package:drift/drift.dart' as i0;
import 'package:immich_mobile/infrastructure/entities/auth_user.entity.drift.dart'
    as i1;
import 'package:immich_mobile/infrastructure/entities/user.entity.drift.dart'
    as i2;
import 'package:immich_mobile/infrastructure/entities/user_metadata.entity.drift.dart'
    as i3;
import 'package:immich_mobile/infrastructure/entities/partner.entity.drift.dart'
    as i4;
import 'package:immich_mobile/infrastructure/entities/store.entity.drift.dart'
    as i5;
import 'package:immich_mobile/infrastructure/entities/settings.entity.drift.dart'
    as i6;
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart'
    as i7;

abstract class $Drift extends i0.GeneratedDatabase {
  $Drift(i0.QueryExecutor e) : super(e);
  $DriftManager get managers => $DriftManager(this);
  late final i1.$AuthUserEntityTable authUserEntity = i1.$AuthUserEntityTable(
    this,
  );
  late final i2.$UserEntityTable userEntity = i2.$UserEntityTable(this);
  late final i3.$UserMetadataEntityTable userMetadataEntity = i3
      .$UserMetadataEntityTable(this);
  late final i4.$PartnerEntityTable partnerEntity = i4.$PartnerEntityTable(
    this,
  );
  late final i5.$StoreEntityTable storeEntity = i5.$StoreEntityTable(this);
  late final i6.$SettingsEntityTable settingsEntity = i6.$SettingsEntityTable(
    this,
  );
  late final i7.$GalleryAssetEntityTable galleryAssetEntity = i7
      .$GalleryAssetEntityTable(this);
  late final i7.$GalleryLabelEntityTable galleryLabelEntity = i7
      .$GalleryLabelEntityTable(this);
  late final i7.$GalleryFaceEntityTable galleryFaceEntity = i7
      .$GalleryFaceEntityTable(this);
  late final i7.$PersonEntityTable personEntity = i7.$PersonEntityTable(this);
  late final i7.$AlbumEntityTable albumEntity = i7.$AlbumEntityTable(this);
  late final i7.$GalleryAlbumAssetEntityTable galleryAlbumAssetEntity = i7
      .$GalleryAlbumAssetEntityTable(this);
  late final i7.$LabelEmbeddingEntityTable labelEmbeddingEntity = i7
      .$LabelEmbeddingEntityTable(this);
  late final i7.$ImportFailureEntityTable importFailureEntity = i7
      .$ImportFailureEntityTable(this);
  @override
  Iterable<i0.TableInfo<i0.Table, Object?>> get allTables =>
      allSchemaEntities.whereType<i0.TableInfo<i0.Table, Object?>>();
  @override
  List<i0.DatabaseSchemaEntity> get allSchemaEntities => [
    authUserEntity,
    userEntity,
    userMetadataEntity,
    partnerEntity,
    storeEntity,
    settingsEntity,
    galleryAssetEntity,
    galleryLabelEntity,
    galleryFaceEntity,
    personEntity,
    albumEntity,
    galleryAlbumAssetEntity,
    labelEmbeddingEntity,
    importFailureEntity,
    i4.idxPartnerSharedWithId,
    i7.idxAssetSort,
    i7.idxAssetBackup,
    i7.idxAssetLabelScan,
    i7.idxAssetLocal,
    i7.idxAssetRemote,
    i7.idxAssetMonthDay,
    i7.idxFacePerson,
    i7.idxAlbumAssetChecksum,
  ];
  @override
  i0.StreamQueryUpdateRules get streamUpdateRules =>
      const i0.StreamQueryUpdateRules([
        i0.WritePropagation(
          on: i0.TableUpdateQuery.onTableName(
            'user_entity',
            limitUpdateKind: i0.UpdateKind.delete,
          ),
          result: [
            i0.TableUpdate('user_metadata_entity', kind: i0.UpdateKind.delete),
          ],
        ),
        i0.WritePropagation(
          on: i0.TableUpdateQuery.onTableName(
            'user_entity',
            limitUpdateKind: i0.UpdateKind.delete,
          ),
          result: [
            i0.TableUpdate('partner_entity', kind: i0.UpdateKind.delete),
          ],
        ),
        i0.WritePropagation(
          on: i0.TableUpdateQuery.onTableName(
            'user_entity',
            limitUpdateKind: i0.UpdateKind.delete,
          ),
          result: [
            i0.TableUpdate('partner_entity', kind: i0.UpdateKind.delete),
          ],
        ),
        i0.WritePropagation(
          on: i0.TableUpdateQuery.onTableName(
            'gallery_asset',
            limitUpdateKind: i0.UpdateKind.delete,
          ),
          result: [i0.TableUpdate('gallery_label', kind: i0.UpdateKind.delete)],
        ),
        i0.WritePropagation(
          on: i0.TableUpdateQuery.onTableName(
            'gallery_asset',
            limitUpdateKind: i0.UpdateKind.delete,
          ),
          result: [i0.TableUpdate('gallery_face', kind: i0.UpdateKind.delete)],
        ),
        i0.WritePropagation(
          on: i0.TableUpdateQuery.onTableName(
            'album',
            limitUpdateKind: i0.UpdateKind.delete,
          ),
          result: [
            i0.TableUpdate('gallery_album_asset', kind: i0.UpdateKind.delete),
          ],
        ),
        i0.WritePropagation(
          on: i0.TableUpdateQuery.onTableName(
            'gallery_asset',
            limitUpdateKind: i0.UpdateKind.delete,
          ),
          result: [
            i0.TableUpdate('gallery_album_asset', kind: i0.UpdateKind.delete),
          ],
        ),
      ]);
  @override
  i0.DriftDatabaseOptions get options =>
      const i0.DriftDatabaseOptions(storeDateTimeAsText: true);
}

class $DriftManager {
  final $Drift _db;
  $DriftManager(this._db);
  i1.$$AuthUserEntityTableTableManager get authUserEntity =>
      i1.$$AuthUserEntityTableTableManager(_db, _db.authUserEntity);
  i2.$$UserEntityTableTableManager get userEntity =>
      i2.$$UserEntityTableTableManager(_db, _db.userEntity);
  i3.$$UserMetadataEntityTableTableManager get userMetadataEntity =>
      i3.$$UserMetadataEntityTableTableManager(_db, _db.userMetadataEntity);
  i4.$$PartnerEntityTableTableManager get partnerEntity =>
      i4.$$PartnerEntityTableTableManager(_db, _db.partnerEntity);
  i5.$$StoreEntityTableTableManager get storeEntity =>
      i5.$$StoreEntityTableTableManager(_db, _db.storeEntity);
  i6.$$SettingsEntityTableTableManager get settingsEntity =>
      i6.$$SettingsEntityTableTableManager(_db, _db.settingsEntity);
  i7.$$GalleryAssetEntityTableTableManager get galleryAssetEntity =>
      i7.$$GalleryAssetEntityTableTableManager(_db, _db.galleryAssetEntity);
  i7.$$GalleryLabelEntityTableTableManager get galleryLabelEntity =>
      i7.$$GalleryLabelEntityTableTableManager(_db, _db.galleryLabelEntity);
  i7.$$GalleryFaceEntityTableTableManager get galleryFaceEntity =>
      i7.$$GalleryFaceEntityTableTableManager(_db, _db.galleryFaceEntity);
  i7.$$PersonEntityTableTableManager get personEntity =>
      i7.$$PersonEntityTableTableManager(_db, _db.personEntity);
  i7.$$AlbumEntityTableTableManager get albumEntity =>
      i7.$$AlbumEntityTableTableManager(_db, _db.albumEntity);
  i7.$$GalleryAlbumAssetEntityTableTableManager get galleryAlbumAssetEntity =>
      i7.$$GalleryAlbumAssetEntityTableTableManager(
        _db,
        _db.galleryAlbumAssetEntity,
      );
  i7.$$LabelEmbeddingEntityTableTableManager get labelEmbeddingEntity =>
      i7.$$LabelEmbeddingEntityTableTableManager(_db, _db.labelEmbeddingEntity);
  i7.$$ImportFailureEntityTableTableManager get importFailureEntity =>
      i7.$$ImportFailureEntityTableTableManager(_db, _db.importFailureEntity);
}
