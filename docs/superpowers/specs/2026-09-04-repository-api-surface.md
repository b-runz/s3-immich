# Repository API Surface — capture before deletion

**Generated 2026-09-04T09:05Z from commit 442babfa, before the old
schema was deleted.**

The rewrite must restore these class names and public signatures so that `lib/presentation/**`,
`lib/providers/**` and `lib/pages/**` compile unchanged. This is the contract; the bodies are
free to change completely.

Original source is recoverable at any time with:
```
git show 442babfa:lib/infrastructure/repositories/<file>
```

## `api.repository.dart`
```dart
3:class ApiRepository
4:  const ApiRepository();
6:  Future<T> checkNull<T>(Future<T?> future) async
9:      throw const NoResponseDtoError();
```

## `asset_face_ml.repository.dart`
```dart
35:class AssetFaceMlRepository
46:  Future<String?> getRemoteIdForLocal(String localId) async
56:  Future<String> insertFace(
82:  Future<String> createPersonForFace(
109:  Future<void> markFaceProcessed(String? remoteAssetId) async
119:  Future<bool> isFaceProcessed(String? remoteAssetId) async
128:  Future<(String, bool)> assignOrCreatePerson(
165:    await createPersonForFace(
173:  Future<void> setPersonThumbnail(String personId, String cropKey) async
180:  Future<List<Map<String, dynamic>>> getFacesForAsset(String assetId) async
196:  Future<List<Map<String, dynamic>>> getEmbeddingsForSidecar(String assetId) async
```

## `asset_label.repository.dart`
```dart
10:class LabelSummary
14:  const LabelSummary({required this.label, required this.assetCount, this.coverAssetId});
17:class AssetLabelRepository
25:  Future<List<AssetLabel>> getForAsset(String assetId) async
33:  Future<List<LabelSummary>> getAllLabels({double minConfidence = 0.7}) async
56:  Future<void> replaceLabels(
88:  Future<List<String>> getUnscannedAssetIds(String kind) async
115:  Future<bool> isLabelsProcessed(String? remoteAssetId) async
122:  AssetLabel _rowToLabel(QueryRow r)
127:    return AssetLabel(
```

## `backup.repository.dart`
```dart
17:class DriftBackupRepository extends DriftDatabaseRepository
19:  const DriftBackupRepository(this._db) : super(_db);
25:        innerJoin(
41:  Future<({int total, int remainder, int processing})> getAllCounts(String userId) async
44:        COUNT(*) AS total_count,
45:        COUNT(*) FILTER (WHERE lae.checksum IS NULL) AS processing_count,
46:        COUNT(*) FILTER (WHERE rae.id IS NULL) AS remainder_count
88:  Future<void> markAsBackedUp(
126:  Future<List<LocalAsset>> getCandidates(String userId, {bool onlyHashed = true}) async
134:            existsQuery(
142:            notExistsQuery(
```

## `db.repository.dart`
```dart
62:class Drift extends $Drift
66:  Future<void> reset() async
68:    await exclusively(() async
70:      await customStatement('PRAGMA writable_schema = 1;');
71:      await customStatement('DELETE FROM sqlite_master;');
72:      await customStatement('VACUUM;');
73:      await customStatement('PRAGMA writable_schema = 0;');
74:      await customStatement('PRAGMA integrity_check');
76:      await customStatement('PRAGMA user_version = 0');
77:      await beforeOpen(
80:        OpeningDetails(null, schemaVersion),
82:      await customStatement('PRAGMA user_version = $schemaVersion');
85:      notifyUpdates({for (final table in allTables) TableUpdate.onTable(table)});
89:  Future<void> optimize({bool allTables = false}) async
92:        await customStatement('PRAGMA optimize=0x10002');
94:      await customStatement('PRAGMA optimize');
96:      Logger('Drift').fine('Failed to optimize database', error);
107:      await customStatement('PRAGMA foreign_keys = OFF');
131:              TableMigration(
140:            await customStatement('DROP INDEX IF EXISTS UQ_remote_asset_owner_checksum');
176:                TableMigration(
198:              TableMigration(
264:            await customStatement('DROP INDEX IF EXISTS idx_remote_album_owner_id');
269:            await customStatement('DROP INDEX IF EXISTS idx_remote_asset_owner_checksum');
270:            await customStatement('DROP INDEX IF EXISTS idx_remote_asset_local_date_time_day');
271:            await customStatement('DROP INDEX IF EXISTS idx_remote_asset_local_date_time_month');
280:            await customStatement('ALTER TABLE metadata RENAME TO settings');
305:        assert(wrongFKs.isEmpty, '${wrongFKs.map((e)
308:      await customStatement('PRAGMA foreign_keys = ON;');
309:      await optimize();
312:      await customStatement('PRAGMA foreign_keys = ON');
313:      await customStatement('PRAGMA synchronous = NORMAL');
314:      await customStatement('PRAGMA journal_mode = WAL');
315:      await customStatement('PRAGMA busy_timeout = 30000'); // 30s
316:      await customStatement('PRAGMA cache_size = -32000'); // 32MB
317:      await customStatement('PRAGMA temp_store = MEMORY');
322:class DriftDatabaseRepository
324:  const DriftDatabaseRepository(this._db);
326:  Future<T> transaction<T>(Future<T> Function() callback)
```

## `local_album.repository.dart`
```dart
16:class DriftLocalAlbumRepository extends DriftDatabaseRepository
19:  const DriftLocalAlbumRepository(this._db) : super(_db);
21:  Future<List<LocalAlbum>> getAll({Set<SortLocalAlbumsBy> sortBy = const {}})
49:  Future<List<LocalAlbum>> getBackupAlbums() async
56:  Future<void> delete(String albumId)
61:    await _deleteAssets(assetsToDelete);
68:  Future<void> syncDeletes(String albumId, Iterable<String> assetIdsToKeep) async
82:            const LocalAlbumAssetEntityCompanion(marker_: Value(null)),
102:  Future<void> upsert(
119:        await _upsertAssets(toUpsert);
125:      await _removeAssets(localAlbum.id, toDelete);
129:  Future<void> updateAll(Iterable<LocalAlbum> albums)
171:              innerJoin(_db.localAlbumEntity, _db.localAlbumAssetEntity.albumId.equalsExp(_db.localAlbumEntity.id)),
186:  Future<List<LocalAsset>> getAssets(String albumId)
189:            innerJoin(_db.localAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(_db.localAssetEntity.id)),
196:  Future<List<String>> getAssetIds(String albumId)
203:  Future<int> getTrackedAssetCount(String albumId)
207:  Future<void> processDelta(
213:      await _deleteAssets(deletes);
237:      await _upsertAssets(inScopeUpdates);
258:  Future<List<LocalAsset>> getAssetsToHash(String albumId)
261:            innerJoin(_db.localAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(_db.localAssetEntity.id)),
269:  Future<void> updateCloudMapping(Map<String, String> cloudMapping)
281:          LocalAssetEntityCompanion(iCloudId: Value(cloudId)),
288:  Future<void> Function(Iterable<LocalAsset>) get _upsertAssets
291:  Future<void> _upsertAssetsDarwin(Iterable<LocalAsset> localAssets) async
338:  Future<void> _upsertAssetsAndroid(Iterable<LocalAsset> localAssets) async
368:  Future<void> _removeAssets(String albumId, Iterable<String> assetIds) async
374:      return _deleteAssets(assetIds);
396:    return transaction(() async
408:      await _deleteAssets(assetsToDelete);
414:  Future<List<String>> _getUniqueAssetsInAlbum(String albumId)
426:  Future<void> _deleteAssets(Iterable<String> ids)
438:  Future<LocalAsset?> getThumbnail(String albumId) async
441:            innerJoin(_db.localAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(_db.localAssetEntity.id)),
452:  Future<int> getCount()
456:  Future<void> unlinkRemoteAlbum(String id) async
461:  Future<void> linkRemoteAlbum(String localAlbumId, String remoteAlbumId) async
```

## `local_asset.repository.dart`
```dart
14:class RemovalCandidatesResult
18:  const RemovalCandidatesResult({required this.assets, required this.totalBytes});
21:class DriftLocalAssetRepository extends DriftDatabaseRepository
24:  const DriftLocalAssetRepository(this._db) : super(_db);
26:  SingleOrNullSelectable<LocalAsset?> _assetSelectable(String id)
28:      leftOuterJoin(
41:  Future<LocalAsset?> get(String id)
43:  Future<List<LocalAsset?>> getByChecksum(String checksum)
49:  Stream<LocalAsset?> watch(String id)
51:  Future<void> updateHashes(Map<String, String> hashes)
60:          LocalAssetEntityCompanion(checksum: Value(entry.value)),
67:  Future<void> delete(List<String> ids)
79:  Future<LocalAsset?> getById(String id)
85:  Future<int> getCount()
89:  Future<int> getHashedCount()
93:  Future<List<LocalAlbum>> getSourceAlbums(String localAssetId, {BackupSelection? backupSelection})
112:  Future<Map<String, List<LocalAsset>>> getAssetsFromBackupAlbums(Iterable<String> remoteIds) async
122:                innerJoin(
127:                innerJoin(_db.localAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(_db.localAssetEntity.id)),
128:                innerJoin(
149:  Future<RemovalCandidatesResult> getRemovalCandidates(
159:        innerJoin(
168:      innerJoin(_db.remoteAssetEntity, _db.localAssetEntity.checksum.equalsExp(_db.remoteAssetEntity.checksum)),
169:      leftOuterJoin(_db.remoteExifEntity, _db.remoteAssetEntity.id.equalsExp(_db.remoteExifEntity.assetId)),
209:    return RemovalCandidatesResult(assets: assets, totalBytes: totalBytes);
212:  Future<List<LocalAsset>> getEmptyCloudIdAssets()
217:  Future<void> reconcileHashesFromCloudId() async
```

## `local_search.repository.dart`
```dart
6:class SearchQuery
12:  const SearchQuery({this.text, this.location, this.from, this.to});
15:class LocalSearchRepository
25:  Future<List<String>> searchByText(String query) async
33:  Future<List<String>> searchByLocation(String locationQuery) async
42:  Future<List<String>> searchByDateRange(DateTime from, DateTime to) async
50:  Future<List<String>> search(SearchQuery query) async
```

## `log.repository.dart`
```dart
8:class LogRepository
10:  const LogRepository(this._db);
12:  Future<bool> deleteAll() async
17:  Future<List<LogMessage>> getAll({int limit = 250}) async
25:  LogMessageEntityCompanion _toEntityCompanion(LogMessage log)
36:  Future<bool> insert(LogMessage log) async
48:  Future<bool> insertAll(Iterable<LogMessage> logs) async
55:  Future<void> deleteByLogger(String logger) async
59:  Stream<List<LogMessage>> watchMessages(String logger)
67:  Future<void> truncate({int limit = kLogTruncateLimit}) async
```

## `logger_db.repository.dart`
```dart
7:class DriftLogger extends $DriftLogger
10:        executor ?? driftDatabase(name: 'immich_logs', native: const DriftNativeOptions(shareAcrossIsolates: true)),
19:      await customStatement('PRAGMA foreign_keys = ON');
20:      await customStatement('PRAGMA synchronous = NORMAL');
21:      await customStatement('PRAGMA journal_mode = WAL');
22:      await customStatement('PRAGMA busy_timeout = 500');
23:      await customStatement('PRAGMA temp_store = MEMORY');
```

## `map.repository.dart`
```dart
11:class DriftMapRepository extends DriftDatabaseRepository
14:  const DriftMapRepository(super._db) : _db = _db;
16:  MapQuery remote(List<String> ownerIds, TimelineMapOptions options)
39:  MapQuery _mapQueryBuilder({Expression<bool> Function($RemoteAssetEntityTable row)? assetFilter})
43:  Future<List<Marker>> _watchMapMarker(
44:    Expression<bool> Function($RemoteAssetEntityTable row)? assetFilter,
69:      return Marker(assetId: row.read(assetId)!, location: LatLng(row.read(latitude)!, row.read(longitude)!));
75:  Expression<bool> inBounds(LatLngBounds bounds)
```

## `memory.repository.dart`
```dart
8:class DriftMemoryRepository extends DriftDatabaseRepository
10:  const DriftMemoryRepository(this._db) : super(_db);
12:  Future<List<DriftMemory>> getAll(String ownerId) async
18:            innerJoin(_db.memoryAssetEntity, _db.memoryAssetEntity.memoryId.equalsExp(_db.memoryEntity.id)),
19:            innerJoin(
55:  Future<DriftMemory?> get(String memoryId) async
58:            leftOuterJoin(_db.memoryAssetEntity, _db.memoryAssetEntity.memoryId.equalsExp(_db.memoryEntity.id)),
59:            leftOuterJoin(
87:  Future<int> getCount()
93:  DriftMemory toDto()
94:    return DriftMemory(
```

## `network.repository.dart`
```dart
10:class NetworkRepository
14:  static Future<void> init() async
36:  static Future<void> setHeaders(Map<String, String> headers, List<String> serverUrls, {String? token}) async
39:      await init();
44:  static Future<WebSocket> createWebSocket(Uri uri, {Map<String, String>? headers, Iterable<String>? protocols})
53:  const NetworkRepository();
```

## `partner.repository.dart`
```dart
6:class DriftPartnerRepository extends DriftDatabaseRepository
8:  const DriftPartnerRepository(this._db) : super(_db);
10:  Future<List<PartnerUserDto>> getPartners(String userId)
12:      innerJoin(_db.userEntity, _db.userEntity.id.equalsExp(_db.partnerEntity.sharedById)),
18:      return PartnerUserDto(id: user.id, email: user.email, name: user.name, inTimeline: partner.inTimeline);
23:  Future<List<PartnerUserDto>> getAvailablePartners(String currentUserId)
27:      return PartnerUserDto(id: user.id, email: user.email, name: user.name, inTimeline: false);
32:  Future<List<PartnerUserDto>> getSharedWith(String partnerId)
34:      innerJoin(_db.userEntity, _db.userEntity.id.equalsExp(_db.partnerEntity.sharedById)),
40:      return PartnerUserDto(id: user.id, email: user.email, name: user.name, inTimeline: partner.inTimeline);
45:  Future<List<PartnerUserDto>> getSharedBy(String userId)
47:      innerJoin(_db.userEntity, _db.userEntity.id.equalsExp(_db.partnerEntity.sharedWithId)),
53:      return PartnerUserDto(id: user.id, email: user.email, name: user.name, inTimeline: partner.inTimeline);
57:  Future<List<String>> getAllPartnerIds(String userId) async
71:  Future<PartnerUserDto?> getPartner(String partnerId, String userId)
73:      innerJoin(_db.userEntity, _db.userEntity.id.equalsExp(_db.partnerEntity.sharedById)),
79:      return PartnerUserDto(id: user.id, email: user.email, name: user.name, inTimeline: partner.inTimeline);
83:  Future<bool> toggleShowInTimeline(PartnerUserDto partner, String userId)
85:      PartnerEntityCompanion(
93:  Future<int> create(String partnerId, String userId)
103:  Future<void> delete(String partnerId, String userId)
```

## `people.repository.dart`
```dart
8:class DriftPeopleRepository extends DriftDatabaseRepository
10:  const DriftPeopleRepository(this._db) : super(_db);
12:  Future<DriftPerson?> get(String personId) async
19:  Future<List<DriftPerson>> getAssetPeople(String assetId) async
22:          innerJoin(_db.personEntity, _db.personEntity.id.equalsExp(_db.assetFaceEntity.personId)),
36:  Future<List<DriftPerson>> getAllPeople() async
43:            innerJoin(faces, faces.personId.equalsExp(people.id)),
44:            innerJoin(assets, assets.id.equalsExp(faces.assetId)),
55:            OrderingTerm(expression: people.name.equals('').not(), mode: OrderingMode.desc),
56:            OrderingTerm(expression: faces.id.count(), mode: OrderingMode.desc),
66:  Stream<List<DriftPerson>> watchAllPeople()
73:            innerJoin(faces, faces.personId.equalsExp(people.id)),
74:            innerJoin(assets, assets.id.equalsExp(faces.assetId)),
85:            OrderingTerm(expression: people.name.equals('').not(), mode: OrderingMode.desc),
86:            OrderingTerm(expression: faces.id.count(), mode: OrderingMode.desc),
96:  Future<int> updateName(String personId, String name)
102:  Future<int> updateBirthday(String personId, DateTime birthday)
110:  DriftPerson toDto({AssetFaceEntityData? face})
111:    return DriftPerson(
```

## `remote_album.repository.dart`
```dart
18:class DriftRemoteAlbumRepository extends DriftDatabaseRepository
20:  const DriftRemoteAlbumRepository(this._db) : super(_db);
22:  Future<List<RemoteAlbum>> getAll({Set<SortRemoteAlbumsBy> sortBy = const {SortRemoteAlbumsBy.updatedAt}})
26:      leftOuterJoin(
31:      leftOuterJoin(
36:      leftOuterJoin(
41:      innerJoin(
81:  Future<RemoteAlbum?> get(String albumId)
86:            leftOuterJoin(
91:            leftOuterJoin(
96:            leftOuterJoin(
101:            innerJoin(
129:  Future<RemoteAlbum?> getByName(String albumName, String ownerId)
131:      innerJoin(
155:  Future<void> create(RemoteAlbum album, List<String> assetIds) async
171:        RemoteAlbumUserEntityCompanion(
190:  Future<void> update(RemoteAlbum album) async
192:      RemoteAlbumEntityCompanion(
205:  Future<void> removeAssets(String albumId, List<String> assetIds)
221:        innerJoin(_db.remoteAssetEntity, _db.remoteAssetEntity.id.equalsExp(_db.remoteAlbumAssetEntity.assetId)),
231:  Future<List<UserDto>> getSharedUsers(String albumId) async
260:  Future<AlbumUserRole?> getUserRole(String albumId, String userId) async
269:  Future<List<RemoteAsset>> getAssets(String albumId)
271:      innerJoin(_db.remoteAssetEntity, _db.remoteAssetEntity.id.equalsExp(_db.remoteAlbumAssetEntity.assetId)),
277:  Future<int> addAssets(String albumId, List<String> assetIds) async
304:  Future<void> upsertRemoteAssetStub(
312:          RemoteAssetEntityCompanion(
331:  Future<void> addUsers(String albumId, List<String> userIds)
345:  Future<void> removeUser(String albumId, {required String userId})
349:  Future<void> deleteAlbum(String albumId) async
355:  Future<void> setActivityStatus(String albumId, bool isEnabled) async
361:  Stream<RemoteAlbum?> watchAlbum(String albumId)
364:            leftOuterJoin(
369:            leftOuterJoin(
374:            leftOuterJoin(
379:            innerJoin(
405:  Future<List<String>> getSortedAlbumIds(List<String> albumIds, {required AssetDateAggregation aggregation}) async
419:          FROM json_each(?) ids
435:  Future<int> getCount()
439:  Future<UserDto> getOwner(String albumId)
```

## `remote_asset.repository.dart`
```dart
15:class RemoteAssetRepository extends DriftDatabaseRepository
18:  const RemoteAssetRepository(this._db) : super(_db);
21:  Future<List<RemoteAsset>> getSome(String userId)
35:  SingleOrNullSelectable<RemoteAsset?> _assetSelectable(String id)
38:            leftOuterJoin(
53:  Stream<RemoteAsset?> watch(String id)
54:    return _assetSelectable(id).watchSingleOrNull();
57:  Future<RemoteAsset?> get(String id)
58:    return _assetSelectable(id).getSingleOrNull();
61:  Future<RemoteAsset?> getByChecksum(String checksum)
67:  Future<List<RemoteAsset>> getStackChildren(RemoteAsset asset)
80:  Future<ExifInfo?> getExif(String id)
87:  Future<List<(String, String)>> getPlaces(String userId)
97:            innerJoin(
119:  Future<void> updateFavorite(List<String> ids, bool isFavorite)
124:          RemoteAssetEntityCompanion(isFavorite: Value(isFavorite)),
131:  Future<void> updateVisibility(List<String> ids, AssetVisibility visibility)
136:          RemoteAssetEntityCompanion(visibility: Value(visibility)),
143:  Future<void> trash(List<String> ids)
148:          RemoteAssetEntityCompanion(deletedAt: Value(DateTime.now())),
155:  Future<void> restoreTrash(List<String> ids)
160:          const RemoteAssetEntityCompanion(deletedAt: Value(null)),
167:  Future<void> emptyTrash(String ownerId) async
171:  Future<void> restoreAllTrash(String ownerId) async
173:      const RemoteAssetEntityCompanion(deletedAt: Value(null)),
177:  Future<void> delete(List<String> ids)
185:  Future<void> updateLocation(List<String> ids, LatLng location)
190:          RemoteExifEntityCompanion(latitude: Value(location.latitude), longitude: Value(location.longitude)),
197:  Future<void> updateDateTime(List<String> ids, DateTime dateTime)
202:          RemoteExifEntityCompanion(dateTimeOriginal: Value(dateTime)),
207:          RemoteAssetEntityCompanion(createdAt: Value(dateTime)),
214:  Future<void> stack(String userId, StackResponse stack)
235:            RemoteAssetEntityCompanion(stackId: Value(stack.id)),
243:  Future<void> unStack(List<String> stackIds)
256:            const RemoteAssetEntityCompanion(stackId: Value(null)),
264:  Future<void> updateDescription(String assetId, String description) async
266:      RemoteExifEntityCompanion(description: Value(description)),
270:  Future<void> updateRating(String assetId, int rating) async
272:      RemoteExifEntityCompanion(rating: Value(rating)),
276:  Future<int> getCount()
```

## `search_api.repository.dart`
```dart
6:class SearchApiRepository extends ApiRepository
9:  const SearchApiRepository(this._api);
11:  Future<SearchResponseDto?> search(SearchFilter filter, int page)
22:        SmartSearchDto(
47:      MetadataSearchDto(
71:  Future<List<String>?> getSearchSuggestions(
```

## `settings.repository.dart`
```dart
8:class SettingsRepository extends DriftDatabaseRepository
18:      throw StateError('SettingsRepository not initialized. Call ensureInitialized() first');
26:  static Future<SettingsRepository> ensureInitialized(Drift db) async
35:  Future<void> refresh() async
37:  Future<void> clear(Iterable<SettingsKey> keys) async
50:  Future<void> write<T extends Object, U extends T>(SettingsKey<T> key, U value) async
56:      return clear([key]);
67:  Stream<AppConfig> watchConfig()
68:    _applyOverrides(rows);
72:  void _applyOverrides(List<SettingsEntityData> rows)
```

## `stack.repository.dart`
```dart
6:class DriftStackRepository extends DriftDatabaseRepository
8:  const DriftStackRepository(this._db) : super(_db);
10:  Future<List<Stack>> getAll(String userId)
20:  Stack toDto()
21:    return Stack(id: id, createdAt: createdAt, updatedAt: updatedAt, ownerId: ownerId, primaryAssetId: primaryAssetId);
```

## `storage.repository.dart`
```dart
11:class StorageRepository
17:  Future<File?> getFileForAsset(String assetId) async
40:  Future<File?> getMotionFileForAsset(LocalAsset asset) async
69:  Future<AssetEntity?> getAssetEntityForAsset(LocalAsset asset) async
91:  Future<bool> isAssetAvailableLocally(String assetId) async
106:  Future<File?> loadFileFromCloud(
129:  Future<File?> _loadFromS3(String s3Key, String assetId) async
144:  Future<File?> loadMotionFileFromCloud(String assetId, {PMProgressHandler? progressHandler}) async
159:  Future<void> clearCache() async
```

## `store.repository.dart`
```dart
8:class DriftStoreRepository extends DriftDatabaseRepository
14:  Future<bool> deleteAll() async
19:  Future<List<StoreDto<Object>>> getAll() async
24:  Stream<List<StoreDto<Object>>> watchAll()
30:  Future<void> delete<T>(StoreKey<T> key) async
35:  Future<bool> upsert<T>(StoreKey<T> key, T value) async
40:  Future<T?> tryGet<T>(StoreKey<T> key) async
45:    return await _toValue(key, entity);
48:  Stream<T?> watch<T>(StoreKey<T> key) async*
54:  Future<StoreDto<Object>> _toUpdateEvent(StoreEntityData entity) async
57:    return StoreDto(key, value);
60:  Future<T?> _toValue<T>(StoreKey<T> key, StoreEntityData entity) async
72:  Future<StoreEntityCompanion> _fromValue<T>(StoreKey<T> key, T value) async
81:    return StoreEntityCompanion(id: Value(key.id), intValue: Value(intValue), stringValue: Value(strValue));
```

## `sync_api.repository.dart`
```dart
13:class SyncApiRepository
18:  Future<void> ack(List<String> data)
22:  Future<void> deleteSyncAck(List<SyncEntityType> types)
26:  Future<void> streamChanges(
27:    Future<void> Function(List<SyncEvent>, Function() abort, Function() reset) onData,
29:    Function()? onReset,
42:      SyncStreamDto(
85:    void abort()
97:        throw ApiException(response.statusCode, 'Failed to get sync stream: $errorBody');
114:        await onData(_parseLines(lines), abort, reset);
119:        await onData(_parseLines(lines), abort, reset);
128:  List<SyncEvent> _parseLines(List<String> lines)
209:class _SyncEmptyDto
210:  static _SyncEmptyDto? fromJson(dynamic _)
```

## `sync_migration.repository.dart`
```dart
3:class SyncMigrationRepository extends DriftDatabaseRepository
6:  const SyncMigrationRepository(super.db) : _db = db;
8:  Future<void> v20260128CopyExifWidthHeightToAsset() async
```

## `sync_stream.repository.dart`
```dart
36:class SyncStreamRepository extends DriftDatabaseRepository
42:  Future<void> reset() async
50:          await transaction(() async
54:              const LocalAlbumEntityCompanion(linkedRemoteAlbumId: Value(null)),
85:  Future<void> updateAuthUsersV1(Iterable<SyncAuthUserV1> data) async
114:  Future<void> deleteUsersV1(Iterable<SyncUserDeleteV1> data) async
127:  Future<void> updateUsersV1(Iterable<SyncUserV1> data) async
148:  Future<void> deletePartnerV1(Iterable<SyncPartnerDeleteV1> data) async
154:            PartnerEntityCompanion(sharedById: Value(partner.sharedById), sharedWithId: Value(partner.sharedWithId)),
164:  Future<void> updatePartnerV1(Iterable<SyncPartnerV1> data) async
183:  Future<void> deleteAssetsV1(Iterable<SyncAssetDeleteV1> data, {String debugLabel = 'user'}) async
196:  Future<void> updateAssetsV1(Iterable<SyncAssetV1> data, {String debugLabel = 'user'}) async
235:  Future<void> updateAssetsV2(Iterable<SyncAssetV2> data, {String debugLabel = 'user'}) async
274:  Future<void> updateAssetsExifV1(Iterable<SyncAssetExifV1> data, {String debugLabel = 'user'}) async
325:            RemoteAssetEntityCompanion(width: Value(width), height: Value(height)),
336:  Future<void> deleteAssetsMetadataV1(Iterable<SyncAssetMetadataDeleteV1> data) async
351:  Future<void> updateAssetsMetadataV1(Iterable<SyncAssetMetadataV1> data) async
380:  Future<void> updateAssetEditsV1(Iterable<SyncAssetEditV1> data, {String debugLabel = 'user'}) async
401:  Future<void> replaceAssetEditsV1(String assetId, Iterable<SyncAssetEditV1> data, {String debugLabel = 'user'}) async
424:  Future<void> deleteAssetEditsV1(Iterable<SyncAssetEditDeleteV1> data, {String debugLabel = 'user'}) async
437:  Future<void> deleteAlbumsV1(Iterable<SyncAlbumDeleteV1> data) async
450:  Future<void> updateAlbumsV1(Iterable<SyncAlbumV1> data) async
491:  Future<void> updateAlbumsV2(Iterable<SyncAlbumV2> data) async
518:  Future<void> deleteAlbumUsersV1(Iterable<SyncAlbumUserDeleteV1> data) async
524:            RemoteAlbumUserEntityCompanion(albumId: Value(album.albumId), userId: Value(album.userId)),
534:  Future<void> updateAlbumUsersV1(Iterable<SyncAlbumUserV1> data, {String debugLabel = 'user'}) async
553:  Future<void> deleteAlbumToAssetsV1(Iterable<SyncAlbumToAssetDeleteV1> data) async
559:            RemoteAlbumAssetEntityCompanion(albumId: Value(album.albumId), assetId: Value(album.assetId)),
569:  Future<void> updateAlbumToAssetsV1(Iterable<SyncAlbumToAssetV1> data, {String debugLabel = 'user'}) async
587:  Future<void> updateMemoriesV1(Iterable<SyncMemoryV1> data) async
617:  Future<void> deleteMemoriesV1(Iterable<SyncMemoryDeleteV1> data) async
630:  Future<void> updateMemoryAssetsV1(Iterable<SyncMemoryAssetV1> data) async
645:  Future<void> deleteMemoryAssetsV1(Iterable<SyncMemoryAssetDeleteV1> data) async
651:            MemoryAssetEntityCompanion(memoryId: Value(asset.memoryId), assetId: Value(asset.assetId)),
661:  Future<void> updateStacksV1(Iterable<SyncStackV1> data, {String debugLabel = 'user'}) async
685:  Future<void> deleteStacksV1(Iterable<SyncStackDeleteV1> data, {String debugLabel = 'user'}) async
698:  Future<void> updateUserMetadatasV1(Iterable<SyncUserMetadataV1> data) async
717:  Future<void> deleteUserMetadatasV1(Iterable<SyncUserMetadataDeleteV1> data) async
723:            UserMetadataEntityCompanion(
736:  Future<void> updatePeopleV1(Iterable<SyncPersonV1> data) async
```

## `tags_api.repository.dart`
```dart
10:class TagsApiRepository extends ApiRepository
12:  const TagsApiRepository(this._api);
14:  Future<List<TagResponseDto>?> getAllTags() async
18:  Future<int> bulkTagAssets(List<String> assetIds, List<String> tagIds) async
23:  Future<List<TagResponseDto>?> upsertTags(List<String> tags) async
```

## `timeline.repository.dart`
```dart
18:class TimelineMapOptions
25:  const TimelineMapOptions(
34:class DriftTimelineRepository extends DriftDatabaseRepository
37:  const DriftTimelineRepository(super._db) : _db = _db;
39:  Stream<List<String>> watchTimelineUserIds(String userId)
51:  TimelineQuery main(List<String> userIds, GroupAssetsBy groupBy)
57:  Stream<List<Bucket>> _watchMainBucket(List<String> userIds, {GroupAssetsBy groupBy = GroupAssetsBy.day})
59:      throw UnsupportedError("GroupAssetsBy.none is not supported for watchMainBucket");
64:      return TimeBucket(date: date, assetCount: row.assetCount);
68:  Future<List<BaseAsset>> _getMainBucketAssets(List<String> userIds, {required int offset, required int count})
73:              ? RemoteAsset(
116:  TimelineQuery localAlbum(String albumId, GroupAssetsBy groupBy)
122:  Stream<List<Bucket>> _watchLocalAlbumBucket(String albumId, {GroupAssetsBy groupBy = GroupAssetsBy.day})
135:            innerJoin(
140:            leftOuterJoin(
154:      return TimeBucket(date: timeline, assetCount: assetCount);
158:  Future<List<BaseAsset>> _getLocalAlbumBucketAssets(String albumId, {required int offset, required int count})
161:            innerJoin(
166:            leftOuterJoin(
182:  TimelineQuery remoteAlbum(String albumId, GroupAssetsBy groupBy)
188:  Stream<List<Bucket>> _watchRemoteAlbumBucket(String albumId, {GroupAssetsBy groupBy = GroupAssetsBy.day})
213:              innerJoin(
231:            return TimeBucket(date: timeline, assetCount: assetCount);
238:  Future<List<BaseAsset>> _getRemoteAlbumBucketAssets(String albumId, {required int offset, required int count}) async
258:      innerJoin(
276:  TimelineQuery fromAssets(List<BaseAsset> assets, TimelineOrigin origin)
282:  TimelineQuery fromAssetStream(List<BaseAsset> Function() getAssets, Stream<int> assetCount, TimelineOrigin origin)
285:          yield _generateBuckets(getAssets().length);
295:  TimelineQuery fromAssetsWithBuckets(List<BaseAsset> assets, TimelineOrigin origin)
314:  TimelineQuery remote(String ownerId, GroupAssetsBy groupBy)
321:  TimelineQuery recentlyAdded(String userId, GroupAssetsBy groupBy)
332:  TimelineQuery favorite(String userId, GroupAssetsBy groupBy)
342:  TimelineQuery trash(String userId, GroupAssetsBy groupBy)
349:  TimelineQuery archived(String userId, GroupAssetsBy groupBy)
357:  TimelineQuery locked(String userId, GroupAssetsBy groupBy)
364:  TimelineQuery video(String userId, GroupAssetsBy groupBy)
374:  TimelineQuery place(String place, GroupAssetsBy groupBy)
380:  TimelineQuery person(String userId, String personId, GroupAssetsBy groupBy)
386:  Stream<List<Bucket>> _watchPlaceBucket(String place, {GroupAssetsBy groupBy = GroupAssetsBy.day})
389:      throw UnsupportedError("GroupAssetsBy.none is not supported for watchPlaceBucket");
```

## `trashed_local_asset.repository.dart`
```dart
14:class DriftTrashedLocalAssetRepository extends DriftDatabaseRepository
17:  const DriftTrashedLocalAssetRepository(this._db) : super(_db);
19:  Future<void> updateHashes(Map<String, String> hashes)
27:          TrashedLocalAssetEntityCompanion(checksum: Value(entry.value)),
34:  Future<List<LocalAsset>> getAssetsToHash(Iterable<String> albumIds)
39:  Future<Iterable<LocalAsset>> getToRestore() async
46:              innerJoin(
63:  Future<void> processTrashSnapshot(Iterable<TrashedAsset> trashedAssets) async
114:  Stream<int> watchCount()
120:  Stream<int> watchHashedCount()
128:  Future<void> trashLocalAsset(Map<String, List<LocalAsset>> assetsByAlbums) async
140:          TrashedLocalAssetEntityCompanion(
171:  Future<void> applyRestoredAssets(List<String> idList) async
214:  Future<void> applyTrashedAssets(List<String> idList) async
223:        innerJoin(_db.localAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(_db.localAssetEntity.id)),
267:  Future<Map<String, List<LocalAsset>>> getToTrash() async
272:              innerJoin(_db.localAlbumEntity, _db.localAlbumAssetEntity.albumId.equalsExp(_db.localAlbumEntity.id)),
273:              innerJoin(_db.localAssetEntity, _db.localAlbumAssetEntity.assetId.equalsExp(_db.localAssetEntity.id)),
274:              leftOuterJoin(
294:  Future<Map<String, String>> _getCachedChecksums(Set<String> assetIds) async
```

## `user.repository.dart`
```dart
8:class DriftAuthUserRepository extends DriftDatabaseRepository
10:  const DriftAuthUserRepository(super.db) : _db = db;
12:  Future<UserDto?> get(String id) async
25:  Future<UserDto> upsert(UserDto user) async
27:      AuthUserEntityCompanion(
44:  UserDto toDto([List<UserMetadata>? metadata])
55:    return UserDto(
```

## `user_api.repository.dart`
```dart
9:class UserApiRepository extends ApiRepository
11:  const UserApiRepository(this._api);
13:  Future<UserDto?> getMyUser() async
22:  Future<String> createProfileImage({required String name, required Uint8List data}) async
27:  Future<List<UserDto>> getAll() async
```

## `user_metadata.repository.dart`
```dart
6:class DriftUserMetadataRepository extends DriftDatabaseRepository
8:  const DriftUserMetadataRepository(this._db) : super(_db);
10:  Future<List<UserMetadata>> getUserMetadata(String userId)
20:  UserMetadata toDto()
```

