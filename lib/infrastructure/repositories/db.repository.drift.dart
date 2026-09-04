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
    i4.idxPartnerSharedWithId,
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
}
