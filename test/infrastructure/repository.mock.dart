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

class MockStorageRepository extends Mock implements StorageRepository {}

class MockUploadRepository extends Mock implements UploadRepository {}

class MockSyncMigrationRepository extends Mock implements SyncMigrationRepository {}

// API Repos
class MockUserApiRepository extends Mock implements UserApiRepository {}

class MockSyncApiRepository extends Mock implements SyncApiRepository {}

class MockDriftAlbumApiRepository extends Mock implements DriftAlbumApiRepository {}

class MockPersonApiRepository extends Mock implements PersonApiRepository {}
