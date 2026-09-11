import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.dart';
import 'package:immich_mobile/infrastructure/entities/auth_user.entity.dart';
import 'package:immich_mobile/infrastructure/entities/settings.entity.dart';
import 'package:immich_mobile/infrastructure/entities/partner.entity.dart';
import 'package:immich_mobile/infrastructure/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/entities/user.entity.dart';
import 'package:immich_mobile/infrastructure/entities/user_metadata.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.drift.dart';
import 'package:logging/logging.dart';

@DriftDatabase(
  tables: [
    AuthUserEntity,
    UserEntity,
    UserMetadataEntity,
    PartnerEntity,
    StoreEntity,
    SettingsEntity,
    GalleryAssetEntity,
    GalleryLabelEntity,
    GalleryFaceEntity,
    PersonEntity,
    AlbumEntity,
    GalleryAlbumAssetEntity,
    LabelEmbeddingEntity,
    ImportFailureEntity,
  ],
)
class Drift extends $Drift {
  Drift([QueryExecutor? executor])
    : super(executor ?? driftDatabase(name: 'immich', native: const DriftNativeOptions(shareAcrossIsolates: true)));

  Future<void> reset() async {
    // https://github.com/simolus3/drift/commit/bd80a46264b6dd833ef4fd87fffc03f5a832ab41#diff-3f879e03b4a35779344ef16170b9353608dd9c42385f5402ec6035aac4dd8a04R76-R94
    await exclusively(() async {
      // https://stackoverflow.com/a/65743498/25690041
      await customStatement('PRAGMA writable_schema = 1;');
      await customStatement('DELETE FROM sqlite_master;');
      await customStatement('VACUUM;');
      await customStatement('PRAGMA writable_schema = 0;');
      await customStatement('PRAGMA integrity_check');

      await customStatement('PRAGMA user_version = 0');
      await beforeOpen(
        // ignore: invalid_use_of_internal_member
        resolvedEngine.executor,
        OpeningDetails(null, schemaVersion),
      );
      await customStatement('PRAGMA user_version = $schemaVersion');

      // Refresh all stream queries
      notifyUpdates({for (final table in allTables) TableUpdate.onTable(table)});
    });
  }

  Future<void> optimize({bool allTables = false}) async {
    try {
      if (allTables) {
        await customStatement('PRAGMA optimize=0x10002');
      }
      await customStatement('PRAGMA optimize');
    } catch (error) {
      Logger('Drift').fine('Failed to optimize database', error);
    }
  }

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('PRAGMA synchronous = NORMAL');
      await customStatement('PRAGMA journal_mode = WAL');
      await customStatement('PRAGMA busy_timeout = 30000'); // 30s
      await customStatement('PRAGMA cache_size = -32000'); // 32MB
      await customStatement('PRAGMA temp_store = MEMORY');
      // Deletion tombstones — see
      // docs/superpowers/specs/2026-09-11-deletion-tombstone-design.md §1.
      // Raw SQL rather than a Drift table on purpose: schemaVersion stays 1,
      // no codegen, and an existing install gets the table on its next open.
      // Not unioned by GallerySyncService.pull() and not built by the
      // takeout importer, exactly like import_failure.
      await customStatement(
        'CREATE TABLE IF NOT EXISTS deleted_asset ('
        'checksum TEXT NOT NULL PRIMARY KEY, '
        'deleted_at_utc_ms INTEGER NOT NULL)',
      );
    },
  );
}

class DriftDatabaseRepository {
  final Drift _db;
  const DriftDatabaseRepository(this._db);

  Future<T> transaction<T>(Future<T> Function() callback) => _db.transaction(callback);
}
