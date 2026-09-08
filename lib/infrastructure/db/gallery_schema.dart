import 'package:drift/drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';

/// One row per photo. Every column is `NOT NULL` with an empty-string or
/// zero sentinel default — there are no nullable columns on this table. See
/// `docs/superpowers/specs/2026-09-03-unified-asset-model-design.md` for the
/// schema this mirrors column-for-column.
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_asset_sort ON gallery_asset (visibility, sort_time_utc_ms DESC)')
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_asset_backup ON gallery_asset (backup_state)')
@TableIndex.sql(
  'CREATE INDEX IF NOT EXISTS idx_asset_label_scan ON gallery_asset (label_scanned_at_ms, label_failures)',
)
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_asset_local ON gallery_asset (local_id)')
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_asset_remote ON gallery_asset (remote_key)')
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_asset_month_day ON gallery_asset (visibility, month_day)')
class GalleryAssetEntity extends Table {
  const GalleryAssetEntity();

  @override
  String get tableName => 'gallery_asset';

  // identity
  TextColumn get checksum => text().withDefault(const Constant(''))();
  IntColumn get type => intEnum<AssetType>().withDefault(const Constant(0))();
  TextColumn get name => text().withDefault(const Constant(''))();
  TextColumn get nameNormalized => text().withDefault(const Constant(''))();

  // where the bytes are
  TextColumn get localId => text().withDefault(const Constant(''))();
  TextColumn get remoteKey => text().withDefault(const Constant(''))();
  TextColumn get thumbKey => text().withDefault(const Constant(''))();
  TextColumn get livePhotoKey => text().withDefault(const Constant(''))();
  TextColumn get faceSidecarKey => text().withDefault(const Constant(''))();

  // dimensions
  IntColumn get width => integer().withDefault(const Constant(0))();
  IntColumn get height => integer().withDefault(const Constant(0))();
  IntColumn get durationMs => integer().withDefault(const Constant(0))();
  IntColumn get orientation => integer().withDefault(const Constant(0))();

  // time
  IntColumn get sortTimeUtcMs => integer().withDefault(const Constant(0))();
  IntColumn get addedAtUtcMs => integer().withDefault(const Constant(0))();
  IntColumn get fileModifiedUtcMs => integer().withDefault(const Constant(0))();

  // geo
  RealColumn get latitude => real().withDefault(const Constant(0.0))();
  RealColumn get longitude => real().withDefault(const Constant(0.0))();
  BoolColumn get hasLocation => boolean().withDefault(const Constant(false))();
  TextColumn get placeCity => text().withDefault(const Constant(''))();
  TextColumn get placeState => text().withDefault(const Constant(''))();
  TextColumn get placeCountry => text().withDefault(const Constant(''))();

  // exif
  TextColumn get cameraMake => text().withDefault(const Constant(''))();
  TextColumn get cameraModel => text().withDefault(const Constant(''))();
  TextColumn get lens => text().withDefault(const Constant(''))();
  IntColumn get iso => integer().withDefault(const Constant(0))();
  RealColumn get fNumber => real().withDefault(const Constant(0.0))();
  TextColumn get exposureTime => text().withDefault(const Constant(''))();
  RealColumn get focalLength => real().withDefault(const Constant(0.0))();
  IntColumn get fileSizeBytes => integer().withDefault(const Constant(0))();
  TextColumn get mimeType => text().withDefault(const Constant(''))();

  // state
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  IntColumn get visibility => intEnum<AssetVisibility>().withDefault(const Constant(0))();

  // backup
  IntColumn get backupState => integer().withDefault(const Constant(0))();
  IntColumn get backedUpAtUtcMs => integer().withDefault(const Constant(0))();
  IntColumn get backupAttempts => integer().withDefault(const Constant(0))();
  TextColumn get backupError => text().withDefault(const Constant(''))();

  // scan
  IntColumn get faceScannedAtMs => integer().withDefault(const Constant(0))();
  IntColumn get ocrScannedAtMs => integer().withDefault(const Constant(0))();
  IntColumn get labelScannedAtMs => integer().withDefault(const Constant(0))();
  TextColumn get labelModel => text().withDefault(const Constant(''))();
  IntColumn get labelFailures => integer().withDefault(const Constant(0))();

  // search text — fed into gallery_fts by trigger, see gallery_fts.dart (Task 3)
  TextColumn get ocrText => text().withDefault(const Constant(''))();
  TextColumn get labelText => text().withDefault(const Constant(''))();
  TextColumn get cameraText => text().withDefault(const Constant(''))();

  // Declared last on purpose: a production database gets this column via
  // `ALTER TABLE ... ADD COLUMN`, which SQLite always appends at the physical
  // end of the table. `gallery_sync.service.dart`'s union merge is positional
  // (`INSERT OR IGNORE INTO gallery_asset SELECT * FROM remote.gallery_asset`),
  // so a fresh-created schema whose column order differs from a migrated one
  // would silently shift every value on sync.
  TextColumn get monthDay => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {checksum};
}

/// Per-label confidence and box; folded into `gallery_asset.label_text`.
class GalleryLabelEntity extends Table {
  const GalleryLabelEntity();

  @override
  String get tableName => 'gallery_label';

  TextColumn get checksum => text().references(GalleryAssetEntity, #checksum, onDelete: KeyAction.cascade)();
  TextColumn get label => text()();
  RealColumn get confidence => real().withDefault(const Constant(0.0))();
  RealColumn get boxX => real().withDefault(const Constant(0.0))();
  RealColumn get boxY => real().withDefault(const Constant(0.0))();
  RealColumn get boxWidth => real().withDefault(const Constant(0.0))();
  RealColumn get boxHeight => real().withDefault(const Constant(0.0))();

  @override
  Set<Column> get primaryKey => {checksum, label};
}

/// Per-face box and embedding-presence flag. `personId` is a plain string,
/// not a foreign key: clustering (Task 11) may assign it before a `person`
/// row exists for a brand-new person, and an unclustered face carries `''`.
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_face_person ON gallery_face (person_id, checksum)')
class GalleryFaceEntity extends Table {
  const GalleryFaceEntity();

  @override
  String get tableName => 'gallery_face';

  TextColumn get faceId => text()();
  TextColumn get checksum => text().references(GalleryAssetEntity, #checksum, onDelete: KeyAction.cascade)();
  TextColumn get personId => text().withDefault(const Constant(''))();
  IntColumn get imageWidth => integer().withDefault(const Constant(0))();
  IntColumn get imageHeight => integer().withDefault(const Constant(0))();
  IntColumn get boundingBoxX1 => integer().withDefault(const Constant(0))();
  IntColumn get boundingBoxY1 => integer().withDefault(const Constant(0))();
  IntColumn get boundingBoxX2 => integer().withDefault(const Constant(0))();
  IntColumn get boundingBoxY2 => integer().withDefault(const Constant(0))();
  // Kept in sync with vectors.face_vectors (Task 4): true means an embedding
  // for this face_id exists in the attached vector store.
  BoolColumn get hasEmbedding => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {faceId};
}

/// A cluster of faces the app treats as one person. Never deleted and
/// re-created by a scan — see the spec's "Person ids are stable" section.
class PersonEntity extends Table {
  const PersonEntity();

  @override
  String get tableName => 'person';

  TextColumn get personId => text()();
  TextColumn get name => text().withDefault(const Constant(''))();
  TextColumn get coverFaceId => text().withDefault(const Constant(''))();
  // Blocks automatic reassignment: once true, later clustering runs may add
  // faces to this person but may never move its existing faces elsewhere.
  BoolColumn get isConfirmed => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {personId};
}

/// Album metadata only — membership is expressed via `gallery_album_asset`,
/// a join table.
class AlbumEntity extends Table {
  const AlbumEntity();

  @override
  String get tableName => 'album';

  TextColumn get albumId => text()();
  TextColumn get name => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {albumId};
}

/// Album membership. A join table rather than a denormalized column on
/// `gallery_asset` (contrast `gallery_face.person_id`, which *is* denormalized
/// there): unlike person ids, which are regenerated by every re-cluster and
/// would force a rewrite of every affected asset row, album ids are stable
/// and user-created, so keeping membership in its own table costs nothing to
/// maintain and gives `byAlbumId` (leading column of the primary key) and
/// `getAlbumsContainingAsset` (the extra index below) an indexed seek
/// instead of the full-table `LIKE` scan `album_tokens` required. See
/// `docs/superpowers/specs/2026-09-08-album-membership-join-table-design.md`.
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_album_asset_checksum ON gallery_album_asset (checksum)')
class GalleryAlbumAssetEntity extends Table {
  const GalleryAlbumAssetEntity();

  @override
  String get tableName => 'gallery_album_asset';

  TextColumn get albumId => text().references(AlbumEntity, #albumId, onDelete: KeyAction.cascade)();
  TextColumn get checksum => text().references(GalleryAssetEntity, #checksum, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {albumId, checksum};
}

/// One vector per label *text* — vocabulary-sized, not asset-sized.
class LabelEmbeddingEntity extends Table {
  const LabelEmbeddingEntity();

  @override
  String get tableName => 'label_embedding';

  TextColumn get label => text()();
  BlobColumn get embedding => blob()();
  TextColumn get model => text().withDefault(const Constant(''))();
  IntColumn get resolvedAtUtcMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {label};
}

/// A photo that could not be hashed during discovery — permission denied,
/// corrupt file, an iCloud placeholder not present locally. Diagnostic only;
/// never uploaded, and not part of the asset model itself.
class ImportFailureEntity extends Table {
  const ImportFailureEntity();

  @override
  String get tableName => 'import_failure';

  TextColumn get localId => text()();
  TextColumn get reason => text().withDefault(const Constant(''))();
  IntColumn get attempts => integer().withDefault(const Constant(1))();
  IntColumn get lastTryUtcMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {localId};
}
