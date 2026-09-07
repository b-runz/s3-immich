import 'package:immich_mobile/infrastructure/repositories/log.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_api.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_migration.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/user_api.repository.dart';
import 'package:immich_mobile/repositories/drift_album_api_repository.dart';
import 'package:immich_mobile/repositories/person_api.repository.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:mocktail/mocktail.dart';

class MockDriftStoreRepository extends Mock implements DriftStoreRepository {}

class MockSettingsRepository extends Mock implements SettingsRepository {}

class MockLogRepository extends Mock implements LogRepository {}

// TODO(unified-model): restored in Tasks 6/7 and 8-10 — mocks for the repositories deleted
// with the old schema. Their subjects come back with the same class names, so these lines
// return verbatim.
// class MockSyncStreamRepository extends Mock implements SyncStreamRepository {}
// class MockLocalAlbumRepository extends Mock implements DriftLocalAlbumRepository {}
// class MockRemoteAlbumRepository extends Mock implements DriftRemoteAlbumRepository {}
// class MockLocalAssetRepository extends Mock implements DriftLocalAssetRepository {}
// class MockDriftLocalAssetRepository extends Mock implements DriftLocalAssetRepository {}
// class MockRemoteAssetRepository extends Mock implements RemoteAssetRepository {}
// class MockTrashedLocalAssetRepository extends Mock implements DriftTrashedLocalAssetRepository {}
// class MockDriftBackupRepository extends Mock implements DriftBackupRepository {}

class MockStorageRepository extends Mock implements StorageRepository {}

class MockUploadRepository extends Mock implements UploadRepository {}

class MockSyncMigrationRepository extends Mock implements SyncMigrationRepository {}

// API Repos
class MockUserApiRepository extends Mock implements UserApiRepository {}

class MockSyncApiRepository extends Mock implements SyncApiRepository {}

class MockDriftAlbumApiRepository extends Mock implements DriftAlbumApiRepository {}

class MockPersonApiRepository extends Mock implements PersonApiRepository {}
