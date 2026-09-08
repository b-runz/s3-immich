// dart format width=80
// ignore_for_file: type=lint
import 'package:drift/drift.dart' as i0;
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart'
    as i1;
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart' as i2;
import 'package:immich_mobile/infrastructure/db/gallery_schema.dart' as i3;
import 'package:drift/src/runtime/query_builder/query_builder.dart' as i4;
import 'dart:typed_data' as i5;
import 'package:drift/internal/modular.dart' as i6;

typedef $$GalleryAssetEntityTableCreateCompanionBuilder =
    i1.GalleryAssetEntityCompanion Function({
      i0.Value<String> checksum,
      i0.Value<i2.AssetType> type,
      i0.Value<String> name,
      i0.Value<String> nameNormalized,
      i0.Value<String> localId,
      i0.Value<String> remoteKey,
      i0.Value<String> thumbKey,
      i0.Value<String> livePhotoKey,
      i0.Value<String> faceSidecarKey,
      i0.Value<int> width,
      i0.Value<int> height,
      i0.Value<int> durationMs,
      i0.Value<int> orientation,
      i0.Value<int> sortTimeUtcMs,
      i0.Value<int> addedAtUtcMs,
      i0.Value<int> fileModifiedUtcMs,
      i0.Value<double> latitude,
      i0.Value<double> longitude,
      i0.Value<bool> hasLocation,
      i0.Value<String> placeCity,
      i0.Value<String> placeState,
      i0.Value<String> placeCountry,
      i0.Value<String> cameraMake,
      i0.Value<String> cameraModel,
      i0.Value<String> lens,
      i0.Value<int> iso,
      i0.Value<double> fNumber,
      i0.Value<String> exposureTime,
      i0.Value<double> focalLength,
      i0.Value<int> fileSizeBytes,
      i0.Value<String> mimeType,
      i0.Value<bool> isFavorite,
      i0.Value<i2.AssetVisibility> visibility,
      i0.Value<int> backupState,
      i0.Value<int> backedUpAtUtcMs,
      i0.Value<int> backupAttempts,
      i0.Value<String> backupError,
      i0.Value<int> faceScannedAtMs,
      i0.Value<int> ocrScannedAtMs,
      i0.Value<int> labelScannedAtMs,
      i0.Value<String> labelModel,
      i0.Value<int> labelFailures,
      i0.Value<String> ocrText,
      i0.Value<String> labelText,
      i0.Value<String> cameraText,
      i0.Value<String> monthDay,
      i0.Value<int> rowid,
    });
typedef $$GalleryAssetEntityTableUpdateCompanionBuilder =
    i1.GalleryAssetEntityCompanion Function({
      i0.Value<String> checksum,
      i0.Value<i2.AssetType> type,
      i0.Value<String> name,
      i0.Value<String> nameNormalized,
      i0.Value<String> localId,
      i0.Value<String> remoteKey,
      i0.Value<String> thumbKey,
      i0.Value<String> livePhotoKey,
      i0.Value<String> faceSidecarKey,
      i0.Value<int> width,
      i0.Value<int> height,
      i0.Value<int> durationMs,
      i0.Value<int> orientation,
      i0.Value<int> sortTimeUtcMs,
      i0.Value<int> addedAtUtcMs,
      i0.Value<int> fileModifiedUtcMs,
      i0.Value<double> latitude,
      i0.Value<double> longitude,
      i0.Value<bool> hasLocation,
      i0.Value<String> placeCity,
      i0.Value<String> placeState,
      i0.Value<String> placeCountry,
      i0.Value<String> cameraMake,
      i0.Value<String> cameraModel,
      i0.Value<String> lens,
      i0.Value<int> iso,
      i0.Value<double> fNumber,
      i0.Value<String> exposureTime,
      i0.Value<double> focalLength,
      i0.Value<int> fileSizeBytes,
      i0.Value<String> mimeType,
      i0.Value<bool> isFavorite,
      i0.Value<i2.AssetVisibility> visibility,
      i0.Value<int> backupState,
      i0.Value<int> backedUpAtUtcMs,
      i0.Value<int> backupAttempts,
      i0.Value<String> backupError,
      i0.Value<int> faceScannedAtMs,
      i0.Value<int> ocrScannedAtMs,
      i0.Value<int> labelScannedAtMs,
      i0.Value<String> labelModel,
      i0.Value<int> labelFailures,
      i0.Value<String> ocrText,
      i0.Value<String> labelText,
      i0.Value<String> cameraText,
      i0.Value<String> monthDay,
      i0.Value<int> rowid,
    });

final class $$GalleryAssetEntityTableReferences
    extends
        i0.BaseReferences<
          i0.GeneratedDatabase,
          i1.$GalleryAssetEntityTable,
          i1.GalleryAssetEntityData
        > {
  $$GalleryAssetEntityTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static i0.MultiTypedResultKey<
    i1.$GalleryLabelEntityTable,
    List<i1.GalleryLabelEntityData>
  >
  _galleryLabelEntityRefsTable(i0.GeneratedDatabase db) =>
      i0.MultiTypedResultKey.fromTable(
        i6.ReadDatabaseContainer(
          db,
        ).resultSet<i1.$GalleryLabelEntityTable>('gallery_label'),
        aliasName: i0.$_aliasNameGenerator(
          i6.ReadDatabaseContainer(
            db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset').checksum,
          i6.ReadDatabaseContainer(
            db,
          ).resultSet<i1.$GalleryLabelEntityTable>('gallery_label').checksum,
        ),
      );

  i1.$$GalleryLabelEntityTableProcessedTableManager get galleryLabelEntityRefs {
    final manager = i1
        .$$GalleryLabelEntityTableTableManager(
          $_db,
          i6.ReadDatabaseContainer(
            $_db,
          ).resultSet<i1.$GalleryLabelEntityTable>('gallery_label'),
        )
        .filter(
          (f) =>
              f.checksum.checksum.sqlEquals($_itemColumn<String>('checksum')!),
        );

    final cache = $_typedResult.readTableOrNull(
      _galleryLabelEntityRefsTable($_db),
    );
    return i0.ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static i0.MultiTypedResultKey<
    i1.$GalleryFaceEntityTable,
    List<i1.GalleryFaceEntityData>
  >
  _galleryFaceEntityRefsTable(i0.GeneratedDatabase db) =>
      i0.MultiTypedResultKey.fromTable(
        i6.ReadDatabaseContainer(
          db,
        ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face'),
        aliasName: i0.$_aliasNameGenerator(
          i6.ReadDatabaseContainer(
            db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset').checksum,
          i6.ReadDatabaseContainer(
            db,
          ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face').checksum,
        ),
      );

  i1.$$GalleryFaceEntityTableProcessedTableManager get galleryFaceEntityRefs {
    final manager = i1
        .$$GalleryFaceEntityTableTableManager(
          $_db,
          i6.ReadDatabaseContainer(
            $_db,
          ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face'),
        )
        .filter(
          (f) =>
              f.checksum.checksum.sqlEquals($_itemColumn<String>('checksum')!),
        );

    final cache = $_typedResult.readTableOrNull(
      _galleryFaceEntityRefsTable($_db),
    );
    return i0.ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static i0.MultiTypedResultKey<
    i1.$GalleryAlbumAssetEntityTable,
    List<i1.GalleryAlbumAssetEntityData>
  >
  _galleryAlbumAssetEntityRefsTable(i0.GeneratedDatabase db) =>
      i0.MultiTypedResultKey.fromTable(
        i6.ReadDatabaseContainer(
          db,
        ).resultSet<i1.$GalleryAlbumAssetEntityTable>('gallery_album_asset'),
        aliasName: i0.$_aliasNameGenerator(
          i6.ReadDatabaseContainer(
            db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset').checksum,
          i6.ReadDatabaseContainer(db)
              .resultSet<i1.$GalleryAlbumAssetEntityTable>(
                'gallery_album_asset',
              )
              .checksum,
        ),
      );

  i1.$$GalleryAlbumAssetEntityTableProcessedTableManager
  get galleryAlbumAssetEntityRefs {
    final manager = i1
        .$$GalleryAlbumAssetEntityTableTableManager(
          $_db,
          i6.ReadDatabaseContainer(
            $_db,
          ).resultSet<i1.$GalleryAlbumAssetEntityTable>('gallery_album_asset'),
        )
        .filter(
          (f) =>
              f.checksum.checksum.sqlEquals($_itemColumn<String>('checksum')!),
        );

    final cache = $_typedResult.readTableOrNull(
      _galleryAlbumAssetEntityRefsTable($_db),
    );
    return i0.ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$GalleryAssetEntityTableFilterComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryAssetEntityTable> {
  $$GalleryAssetEntityTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnFilters<String> get checksum => $composableBuilder(
    column: $table.checksum,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnWithTypeConverterFilters<i2.AssetType, i2.AssetType, int> get type =>
      $composableBuilder(
        column: $table.type,
        builder: (column) => i0.ColumnWithTypeConverterFilters(column),
      );

  i0.ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get nameNormalized => $composableBuilder(
    column: $table.nameNormalized,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get localId => $composableBuilder(
    column: $table.localId,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get remoteKey => $composableBuilder(
    column: $table.remoteKey,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get thumbKey => $composableBuilder(
    column: $table.thumbKey,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get livePhotoKey => $composableBuilder(
    column: $table.livePhotoKey,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get faceSidecarKey => $composableBuilder(
    column: $table.faceSidecarKey,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get width => $composableBuilder(
    column: $table.width,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get height => $composableBuilder(
    column: $table.height,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get durationMs => $composableBuilder(
    column: $table.durationMs,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get orientation => $composableBuilder(
    column: $table.orientation,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get sortTimeUtcMs => $composableBuilder(
    column: $table.sortTimeUtcMs,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get addedAtUtcMs => $composableBuilder(
    column: $table.addedAtUtcMs,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get fileModifiedUtcMs => $composableBuilder(
    column: $table.fileModifiedUtcMs,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get latitude => $composableBuilder(
    column: $table.latitude,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get longitude => $composableBuilder(
    column: $table.longitude,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<bool> get hasLocation => $composableBuilder(
    column: $table.hasLocation,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get placeCity => $composableBuilder(
    column: $table.placeCity,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get placeState => $composableBuilder(
    column: $table.placeState,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get placeCountry => $composableBuilder(
    column: $table.placeCountry,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get cameraMake => $composableBuilder(
    column: $table.cameraMake,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get cameraModel => $composableBuilder(
    column: $table.cameraModel,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get lens => $composableBuilder(
    column: $table.lens,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get iso => $composableBuilder(
    column: $table.iso,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get fNumber => $composableBuilder(
    column: $table.fNumber,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get exposureTime => $composableBuilder(
    column: $table.exposureTime,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get focalLength => $composableBuilder(
    column: $table.focalLength,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get fileSizeBytes => $composableBuilder(
    column: $table.fileSizeBytes,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get mimeType => $composableBuilder(
    column: $table.mimeType,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnWithTypeConverterFilters<i2.AssetVisibility, i2.AssetVisibility, int>
  get visibility => $composableBuilder(
    column: $table.visibility,
    builder: (column) => i0.ColumnWithTypeConverterFilters(column),
  );

  i0.ColumnFilters<int> get backupState => $composableBuilder(
    column: $table.backupState,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get backedUpAtUtcMs => $composableBuilder(
    column: $table.backedUpAtUtcMs,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get backupAttempts => $composableBuilder(
    column: $table.backupAttempts,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get backupError => $composableBuilder(
    column: $table.backupError,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get faceScannedAtMs => $composableBuilder(
    column: $table.faceScannedAtMs,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get ocrScannedAtMs => $composableBuilder(
    column: $table.ocrScannedAtMs,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get labelScannedAtMs => $composableBuilder(
    column: $table.labelScannedAtMs,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get labelModel => $composableBuilder(
    column: $table.labelModel,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get labelFailures => $composableBuilder(
    column: $table.labelFailures,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get ocrText => $composableBuilder(
    column: $table.ocrText,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get labelText => $composableBuilder(
    column: $table.labelText,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get cameraText => $composableBuilder(
    column: $table.cameraText,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get monthDay => $composableBuilder(
    column: $table.monthDay,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.Expression<bool> galleryLabelEntityRefs(
    i0.Expression<bool> Function(i1.$$GalleryLabelEntityTableFilterComposer f)
    f,
  ) {
    final i1.$$GalleryLabelEntityTableFilterComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryLabelEntityTable>('gallery_label'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryLabelEntityTableFilterComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryLabelEntityTable>('gallery_label'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return f(composer);
  }

  i0.Expression<bool> galleryFaceEntityRefs(
    i0.Expression<bool> Function(i1.$$GalleryFaceEntityTableFilterComposer f) f,
  ) {
    final i1.$$GalleryFaceEntityTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.checksum,
      referencedTable: i6.ReadDatabaseContainer(
        $db,
      ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face'),
      getReferencedColumn: (t) => t.checksum,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => i1.$$GalleryFaceEntityTableFilterComposer(
            $db: $db,
            $table: i6.ReadDatabaseContainer(
              $db,
            ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face'),
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  i0.Expression<bool> galleryAlbumAssetEntityRefs(
    i0.Expression<bool> Function(
      i1.$$GalleryAlbumAssetEntityTableFilterComposer f,
    )
    f,
  ) {
    final i1.$$GalleryAlbumAssetEntityTableFilterComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAlbumAssetEntityTable>('gallery_album_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAlbumAssetEntityTableFilterComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer($db)
                    .resultSet<i1.$GalleryAlbumAssetEntityTable>(
                      'gallery_album_asset',
                    ),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return f(composer);
  }
}

class $$GalleryAssetEntityTableOrderingComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryAssetEntityTable> {
  $$GalleryAssetEntityTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnOrderings<String> get checksum => $composableBuilder(
    column: $table.checksum,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get type => $composableBuilder(
    column: $table.type,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get nameNormalized => $composableBuilder(
    column: $table.nameNormalized,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get localId => $composableBuilder(
    column: $table.localId,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get remoteKey => $composableBuilder(
    column: $table.remoteKey,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get thumbKey => $composableBuilder(
    column: $table.thumbKey,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get livePhotoKey => $composableBuilder(
    column: $table.livePhotoKey,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get faceSidecarKey => $composableBuilder(
    column: $table.faceSidecarKey,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get width => $composableBuilder(
    column: $table.width,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get height => $composableBuilder(
    column: $table.height,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get durationMs => $composableBuilder(
    column: $table.durationMs,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get orientation => $composableBuilder(
    column: $table.orientation,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get sortTimeUtcMs => $composableBuilder(
    column: $table.sortTimeUtcMs,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get addedAtUtcMs => $composableBuilder(
    column: $table.addedAtUtcMs,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get fileModifiedUtcMs => $composableBuilder(
    column: $table.fileModifiedUtcMs,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get latitude => $composableBuilder(
    column: $table.latitude,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get longitude => $composableBuilder(
    column: $table.longitude,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<bool> get hasLocation => $composableBuilder(
    column: $table.hasLocation,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get placeCity => $composableBuilder(
    column: $table.placeCity,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get placeState => $composableBuilder(
    column: $table.placeState,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get placeCountry => $composableBuilder(
    column: $table.placeCountry,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get cameraMake => $composableBuilder(
    column: $table.cameraMake,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get cameraModel => $composableBuilder(
    column: $table.cameraModel,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get lens => $composableBuilder(
    column: $table.lens,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get iso => $composableBuilder(
    column: $table.iso,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get fNumber => $composableBuilder(
    column: $table.fNumber,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get exposureTime => $composableBuilder(
    column: $table.exposureTime,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get focalLength => $composableBuilder(
    column: $table.focalLength,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get fileSizeBytes => $composableBuilder(
    column: $table.fileSizeBytes,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get mimeType => $composableBuilder(
    column: $table.mimeType,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get visibility => $composableBuilder(
    column: $table.visibility,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get backupState => $composableBuilder(
    column: $table.backupState,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get backedUpAtUtcMs => $composableBuilder(
    column: $table.backedUpAtUtcMs,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get backupAttempts => $composableBuilder(
    column: $table.backupAttempts,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get backupError => $composableBuilder(
    column: $table.backupError,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get faceScannedAtMs => $composableBuilder(
    column: $table.faceScannedAtMs,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get ocrScannedAtMs => $composableBuilder(
    column: $table.ocrScannedAtMs,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get labelScannedAtMs => $composableBuilder(
    column: $table.labelScannedAtMs,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get labelModel => $composableBuilder(
    column: $table.labelModel,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get labelFailures => $composableBuilder(
    column: $table.labelFailures,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get ocrText => $composableBuilder(
    column: $table.ocrText,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get labelText => $composableBuilder(
    column: $table.labelText,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get cameraText => $composableBuilder(
    column: $table.cameraText,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get monthDay => $composableBuilder(
    column: $table.monthDay,
    builder: (column) => i0.ColumnOrderings(column),
  );
}

class $$GalleryAssetEntityTableAnnotationComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryAssetEntityTable> {
  $$GalleryAssetEntityTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.GeneratedColumn<String> get checksum =>
      $composableBuilder(column: $table.checksum, builder: (column) => column);

  i0.GeneratedColumnWithTypeConverter<i2.AssetType, int> get type =>
      $composableBuilder(column: $table.type, builder: (column) => column);

  i0.GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  i0.GeneratedColumn<String> get nameNormalized => $composableBuilder(
    column: $table.nameNormalized,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get localId =>
      $composableBuilder(column: $table.localId, builder: (column) => column);

  i0.GeneratedColumn<String> get remoteKey =>
      $composableBuilder(column: $table.remoteKey, builder: (column) => column);

  i0.GeneratedColumn<String> get thumbKey =>
      $composableBuilder(column: $table.thumbKey, builder: (column) => column);

  i0.GeneratedColumn<String> get livePhotoKey => $composableBuilder(
    column: $table.livePhotoKey,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get faceSidecarKey => $composableBuilder(
    column: $table.faceSidecarKey,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get width =>
      $composableBuilder(column: $table.width, builder: (column) => column);

  i0.GeneratedColumn<int> get height =>
      $composableBuilder(column: $table.height, builder: (column) => column);

  i0.GeneratedColumn<int> get durationMs => $composableBuilder(
    column: $table.durationMs,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get orientation => $composableBuilder(
    column: $table.orientation,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get sortTimeUtcMs => $composableBuilder(
    column: $table.sortTimeUtcMs,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get addedAtUtcMs => $composableBuilder(
    column: $table.addedAtUtcMs,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get fileModifiedUtcMs => $composableBuilder(
    column: $table.fileModifiedUtcMs,
    builder: (column) => column,
  );

  i0.GeneratedColumn<double> get latitude =>
      $composableBuilder(column: $table.latitude, builder: (column) => column);

  i0.GeneratedColumn<double> get longitude =>
      $composableBuilder(column: $table.longitude, builder: (column) => column);

  i0.GeneratedColumn<bool> get hasLocation => $composableBuilder(
    column: $table.hasLocation,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get placeCity =>
      $composableBuilder(column: $table.placeCity, builder: (column) => column);

  i0.GeneratedColumn<String> get placeState => $composableBuilder(
    column: $table.placeState,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get placeCountry => $composableBuilder(
    column: $table.placeCountry,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get cameraMake => $composableBuilder(
    column: $table.cameraMake,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get cameraModel => $composableBuilder(
    column: $table.cameraModel,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get lens =>
      $composableBuilder(column: $table.lens, builder: (column) => column);

  i0.GeneratedColumn<int> get iso =>
      $composableBuilder(column: $table.iso, builder: (column) => column);

  i0.GeneratedColumn<double> get fNumber =>
      $composableBuilder(column: $table.fNumber, builder: (column) => column);

  i0.GeneratedColumn<String> get exposureTime => $composableBuilder(
    column: $table.exposureTime,
    builder: (column) => column,
  );

  i0.GeneratedColumn<double> get focalLength => $composableBuilder(
    column: $table.focalLength,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get fileSizeBytes => $composableBuilder(
    column: $table.fileSizeBytes,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get mimeType =>
      $composableBuilder(column: $table.mimeType, builder: (column) => column);

  i0.GeneratedColumn<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => column,
  );

  i0.GeneratedColumnWithTypeConverter<i2.AssetVisibility, int> get visibility =>
      $composableBuilder(
        column: $table.visibility,
        builder: (column) => column,
      );

  i0.GeneratedColumn<int> get backupState => $composableBuilder(
    column: $table.backupState,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get backedUpAtUtcMs => $composableBuilder(
    column: $table.backedUpAtUtcMs,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get backupAttempts => $composableBuilder(
    column: $table.backupAttempts,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get backupError => $composableBuilder(
    column: $table.backupError,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get faceScannedAtMs => $composableBuilder(
    column: $table.faceScannedAtMs,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get ocrScannedAtMs => $composableBuilder(
    column: $table.ocrScannedAtMs,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get labelScannedAtMs => $composableBuilder(
    column: $table.labelScannedAtMs,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get labelModel => $composableBuilder(
    column: $table.labelModel,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get labelFailures => $composableBuilder(
    column: $table.labelFailures,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get ocrText =>
      $composableBuilder(column: $table.ocrText, builder: (column) => column);

  i0.GeneratedColumn<String> get labelText =>
      $composableBuilder(column: $table.labelText, builder: (column) => column);

  i0.GeneratedColumn<String> get cameraText => $composableBuilder(
    column: $table.cameraText,
    builder: (column) => column,
  );

  i0.GeneratedColumn<String> get monthDay =>
      $composableBuilder(column: $table.monthDay, builder: (column) => column);

  i0.Expression<T> galleryLabelEntityRefs<T extends Object>(
    i0.Expression<T> Function(i1.$$GalleryLabelEntityTableAnnotationComposer a)
    f,
  ) {
    final i1.$$GalleryLabelEntityTableAnnotationComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryLabelEntityTable>('gallery_label'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryLabelEntityTableAnnotationComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryLabelEntityTable>('gallery_label'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return f(composer);
  }

  i0.Expression<T> galleryFaceEntityRefs<T extends Object>(
    i0.Expression<T> Function(i1.$$GalleryFaceEntityTableAnnotationComposer a)
    f,
  ) {
    final i1.$$GalleryFaceEntityTableAnnotationComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryFaceEntityTableAnnotationComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return f(composer);
  }

  i0.Expression<T> galleryAlbumAssetEntityRefs<T extends Object>(
    i0.Expression<T> Function(
      i1.$$GalleryAlbumAssetEntityTableAnnotationComposer a,
    )
    f,
  ) {
    final i1.$$GalleryAlbumAssetEntityTableAnnotationComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAlbumAssetEntityTable>('gallery_album_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAlbumAssetEntityTableAnnotationComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer($db)
                    .resultSet<i1.$GalleryAlbumAssetEntityTable>(
                      'gallery_album_asset',
                    ),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return f(composer);
  }
}

class $$GalleryAssetEntityTableTableManager
    extends
        i0.RootTableManager<
          i0.GeneratedDatabase,
          i1.$GalleryAssetEntityTable,
          i1.GalleryAssetEntityData,
          i1.$$GalleryAssetEntityTableFilterComposer,
          i1.$$GalleryAssetEntityTableOrderingComposer,
          i1.$$GalleryAssetEntityTableAnnotationComposer,
          $$GalleryAssetEntityTableCreateCompanionBuilder,
          $$GalleryAssetEntityTableUpdateCompanionBuilder,
          (i1.GalleryAssetEntityData, i1.$$GalleryAssetEntityTableReferences),
          i1.GalleryAssetEntityData,
          i0.PrefetchHooks Function({
            bool galleryLabelEntityRefs,
            bool galleryFaceEntityRefs,
            bool galleryAlbumAssetEntityRefs,
          })
        > {
  $$GalleryAssetEntityTableTableManager(
    i0.GeneratedDatabase db,
    i1.$GalleryAssetEntityTable table,
  ) : super(
        i0.TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () => i1
              .$$GalleryAssetEntityTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              i1.$$GalleryAssetEntityTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              i1.$$GalleryAssetEntityTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                i0.Value<String> checksum = const i0.Value.absent(),
                i0.Value<i2.AssetType> type = const i0.Value.absent(),
                i0.Value<String> name = const i0.Value.absent(),
                i0.Value<String> nameNormalized = const i0.Value.absent(),
                i0.Value<String> localId = const i0.Value.absent(),
                i0.Value<String> remoteKey = const i0.Value.absent(),
                i0.Value<String> thumbKey = const i0.Value.absent(),
                i0.Value<String> livePhotoKey = const i0.Value.absent(),
                i0.Value<String> faceSidecarKey = const i0.Value.absent(),
                i0.Value<int> width = const i0.Value.absent(),
                i0.Value<int> height = const i0.Value.absent(),
                i0.Value<int> durationMs = const i0.Value.absent(),
                i0.Value<int> orientation = const i0.Value.absent(),
                i0.Value<int> sortTimeUtcMs = const i0.Value.absent(),
                i0.Value<int> addedAtUtcMs = const i0.Value.absent(),
                i0.Value<int> fileModifiedUtcMs = const i0.Value.absent(),
                i0.Value<double> latitude = const i0.Value.absent(),
                i0.Value<double> longitude = const i0.Value.absent(),
                i0.Value<bool> hasLocation = const i0.Value.absent(),
                i0.Value<String> placeCity = const i0.Value.absent(),
                i0.Value<String> placeState = const i0.Value.absent(),
                i0.Value<String> placeCountry = const i0.Value.absent(),
                i0.Value<String> cameraMake = const i0.Value.absent(),
                i0.Value<String> cameraModel = const i0.Value.absent(),
                i0.Value<String> lens = const i0.Value.absent(),
                i0.Value<int> iso = const i0.Value.absent(),
                i0.Value<double> fNumber = const i0.Value.absent(),
                i0.Value<String> exposureTime = const i0.Value.absent(),
                i0.Value<double> focalLength = const i0.Value.absent(),
                i0.Value<int> fileSizeBytes = const i0.Value.absent(),
                i0.Value<String> mimeType = const i0.Value.absent(),
                i0.Value<bool> isFavorite = const i0.Value.absent(),
                i0.Value<i2.AssetVisibility> visibility =
                    const i0.Value.absent(),
                i0.Value<int> backupState = const i0.Value.absent(),
                i0.Value<int> backedUpAtUtcMs = const i0.Value.absent(),
                i0.Value<int> backupAttempts = const i0.Value.absent(),
                i0.Value<String> backupError = const i0.Value.absent(),
                i0.Value<int> faceScannedAtMs = const i0.Value.absent(),
                i0.Value<int> ocrScannedAtMs = const i0.Value.absent(),
                i0.Value<int> labelScannedAtMs = const i0.Value.absent(),
                i0.Value<String> labelModel = const i0.Value.absent(),
                i0.Value<int> labelFailures = const i0.Value.absent(),
                i0.Value<String> ocrText = const i0.Value.absent(),
                i0.Value<String> labelText = const i0.Value.absent(),
                i0.Value<String> cameraText = const i0.Value.absent(),
                i0.Value<String> monthDay = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.GalleryAssetEntityCompanion(
                checksum: checksum,
                type: type,
                name: name,
                nameNormalized: nameNormalized,
                localId: localId,
                remoteKey: remoteKey,
                thumbKey: thumbKey,
                livePhotoKey: livePhotoKey,
                faceSidecarKey: faceSidecarKey,
                width: width,
                height: height,
                durationMs: durationMs,
                orientation: orientation,
                sortTimeUtcMs: sortTimeUtcMs,
                addedAtUtcMs: addedAtUtcMs,
                fileModifiedUtcMs: fileModifiedUtcMs,
                latitude: latitude,
                longitude: longitude,
                hasLocation: hasLocation,
                placeCity: placeCity,
                placeState: placeState,
                placeCountry: placeCountry,
                cameraMake: cameraMake,
                cameraModel: cameraModel,
                lens: lens,
                iso: iso,
                fNumber: fNumber,
                exposureTime: exposureTime,
                focalLength: focalLength,
                fileSizeBytes: fileSizeBytes,
                mimeType: mimeType,
                isFavorite: isFavorite,
                visibility: visibility,
                backupState: backupState,
                backedUpAtUtcMs: backedUpAtUtcMs,
                backupAttempts: backupAttempts,
                backupError: backupError,
                faceScannedAtMs: faceScannedAtMs,
                ocrScannedAtMs: ocrScannedAtMs,
                labelScannedAtMs: labelScannedAtMs,
                labelModel: labelModel,
                labelFailures: labelFailures,
                ocrText: ocrText,
                labelText: labelText,
                cameraText: cameraText,
                monthDay: monthDay,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                i0.Value<String> checksum = const i0.Value.absent(),
                i0.Value<i2.AssetType> type = const i0.Value.absent(),
                i0.Value<String> name = const i0.Value.absent(),
                i0.Value<String> nameNormalized = const i0.Value.absent(),
                i0.Value<String> localId = const i0.Value.absent(),
                i0.Value<String> remoteKey = const i0.Value.absent(),
                i0.Value<String> thumbKey = const i0.Value.absent(),
                i0.Value<String> livePhotoKey = const i0.Value.absent(),
                i0.Value<String> faceSidecarKey = const i0.Value.absent(),
                i0.Value<int> width = const i0.Value.absent(),
                i0.Value<int> height = const i0.Value.absent(),
                i0.Value<int> durationMs = const i0.Value.absent(),
                i0.Value<int> orientation = const i0.Value.absent(),
                i0.Value<int> sortTimeUtcMs = const i0.Value.absent(),
                i0.Value<int> addedAtUtcMs = const i0.Value.absent(),
                i0.Value<int> fileModifiedUtcMs = const i0.Value.absent(),
                i0.Value<double> latitude = const i0.Value.absent(),
                i0.Value<double> longitude = const i0.Value.absent(),
                i0.Value<bool> hasLocation = const i0.Value.absent(),
                i0.Value<String> placeCity = const i0.Value.absent(),
                i0.Value<String> placeState = const i0.Value.absent(),
                i0.Value<String> placeCountry = const i0.Value.absent(),
                i0.Value<String> cameraMake = const i0.Value.absent(),
                i0.Value<String> cameraModel = const i0.Value.absent(),
                i0.Value<String> lens = const i0.Value.absent(),
                i0.Value<int> iso = const i0.Value.absent(),
                i0.Value<double> fNumber = const i0.Value.absent(),
                i0.Value<String> exposureTime = const i0.Value.absent(),
                i0.Value<double> focalLength = const i0.Value.absent(),
                i0.Value<int> fileSizeBytes = const i0.Value.absent(),
                i0.Value<String> mimeType = const i0.Value.absent(),
                i0.Value<bool> isFavorite = const i0.Value.absent(),
                i0.Value<i2.AssetVisibility> visibility =
                    const i0.Value.absent(),
                i0.Value<int> backupState = const i0.Value.absent(),
                i0.Value<int> backedUpAtUtcMs = const i0.Value.absent(),
                i0.Value<int> backupAttempts = const i0.Value.absent(),
                i0.Value<String> backupError = const i0.Value.absent(),
                i0.Value<int> faceScannedAtMs = const i0.Value.absent(),
                i0.Value<int> ocrScannedAtMs = const i0.Value.absent(),
                i0.Value<int> labelScannedAtMs = const i0.Value.absent(),
                i0.Value<String> labelModel = const i0.Value.absent(),
                i0.Value<int> labelFailures = const i0.Value.absent(),
                i0.Value<String> ocrText = const i0.Value.absent(),
                i0.Value<String> labelText = const i0.Value.absent(),
                i0.Value<String> cameraText = const i0.Value.absent(),
                i0.Value<String> monthDay = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.GalleryAssetEntityCompanion.insert(
                checksum: checksum,
                type: type,
                name: name,
                nameNormalized: nameNormalized,
                localId: localId,
                remoteKey: remoteKey,
                thumbKey: thumbKey,
                livePhotoKey: livePhotoKey,
                faceSidecarKey: faceSidecarKey,
                width: width,
                height: height,
                durationMs: durationMs,
                orientation: orientation,
                sortTimeUtcMs: sortTimeUtcMs,
                addedAtUtcMs: addedAtUtcMs,
                fileModifiedUtcMs: fileModifiedUtcMs,
                latitude: latitude,
                longitude: longitude,
                hasLocation: hasLocation,
                placeCity: placeCity,
                placeState: placeState,
                placeCountry: placeCountry,
                cameraMake: cameraMake,
                cameraModel: cameraModel,
                lens: lens,
                iso: iso,
                fNumber: fNumber,
                exposureTime: exposureTime,
                focalLength: focalLength,
                fileSizeBytes: fileSizeBytes,
                mimeType: mimeType,
                isFavorite: isFavorite,
                visibility: visibility,
                backupState: backupState,
                backedUpAtUtcMs: backedUpAtUtcMs,
                backupAttempts: backupAttempts,
                backupError: backupError,
                faceScannedAtMs: faceScannedAtMs,
                ocrScannedAtMs: ocrScannedAtMs,
                labelScannedAtMs: labelScannedAtMs,
                labelModel: labelModel,
                labelFailures: labelFailures,
                ocrText: ocrText,
                labelText: labelText,
                cameraText: cameraText,
                monthDay: monthDay,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable(table),
                  i1.$$GalleryAssetEntityTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback:
              ({
                galleryLabelEntityRefs = false,
                galleryFaceEntityRefs = false,
                galleryAlbumAssetEntityRefs = false,
              }) {
                return i0.PrefetchHooks(
                  db: db,
                  explicitlyWatchedTables: [
                    if (galleryLabelEntityRefs)
                      i6.ReadDatabaseContainer(
                        db,
                      ).resultSet<i1.$GalleryLabelEntityTable>('gallery_label'),
                    if (galleryFaceEntityRefs)
                      i6.ReadDatabaseContainer(
                        db,
                      ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face'),
                    if (galleryAlbumAssetEntityRefs)
                      i6.ReadDatabaseContainer(
                        db,
                      ).resultSet<i1.$GalleryAlbumAssetEntityTable>(
                        'gallery_album_asset',
                      ),
                  ],
                  addJoins: null,
                  getPrefetchedDataCallback: (items) async {
                    return [
                      if (galleryLabelEntityRefs)
                        await i0.$_getPrefetchedData<
                          i1.GalleryAssetEntityData,
                          i1.$GalleryAssetEntityTable,
                          i1.GalleryLabelEntityData
                        >(
                          currentTable: table,
                          referencedTable: i1
                              .$$GalleryAssetEntityTableReferences
                              ._galleryLabelEntityRefsTable(db),
                          managerFromTypedResult: (p0) => i1
                              .$$GalleryAssetEntityTableReferences(
                                db,
                                table,
                                p0,
                              )
                              .galleryLabelEntityRefs,
                          referencedItemsForCurrentItem:
                              (item, referencedItems) => referencedItems.where(
                                (e) => e.checksum == item.checksum,
                              ),
                          typedResults: items,
                        ),
                      if (galleryFaceEntityRefs)
                        await i0.$_getPrefetchedData<
                          i1.GalleryAssetEntityData,
                          i1.$GalleryAssetEntityTable,
                          i1.GalleryFaceEntityData
                        >(
                          currentTable: table,
                          referencedTable: i1
                              .$$GalleryAssetEntityTableReferences
                              ._galleryFaceEntityRefsTable(db),
                          managerFromTypedResult: (p0) => i1
                              .$$GalleryAssetEntityTableReferences(
                                db,
                                table,
                                p0,
                              )
                              .galleryFaceEntityRefs,
                          referencedItemsForCurrentItem:
                              (item, referencedItems) => referencedItems.where(
                                (e) => e.checksum == item.checksum,
                              ),
                          typedResults: items,
                        ),
                      if (galleryAlbumAssetEntityRefs)
                        await i0.$_getPrefetchedData<
                          i1.GalleryAssetEntityData,
                          i1.$GalleryAssetEntityTable,
                          i1.GalleryAlbumAssetEntityData
                        >(
                          currentTable: table,
                          referencedTable: i1
                              .$$GalleryAssetEntityTableReferences
                              ._galleryAlbumAssetEntityRefsTable(db),
                          managerFromTypedResult: (p0) => i1
                              .$$GalleryAssetEntityTableReferences(
                                db,
                                table,
                                p0,
                              )
                              .galleryAlbumAssetEntityRefs,
                          referencedItemsForCurrentItem:
                              (item, referencedItems) => referencedItems.where(
                                (e) => e.checksum == item.checksum,
                              ),
                          typedResults: items,
                        ),
                    ];
                  },
                );
              },
        ),
      );
}

typedef $$GalleryAssetEntityTableProcessedTableManager =
    i0.ProcessedTableManager<
      i0.GeneratedDatabase,
      i1.$GalleryAssetEntityTable,
      i1.GalleryAssetEntityData,
      i1.$$GalleryAssetEntityTableFilterComposer,
      i1.$$GalleryAssetEntityTableOrderingComposer,
      i1.$$GalleryAssetEntityTableAnnotationComposer,
      $$GalleryAssetEntityTableCreateCompanionBuilder,
      $$GalleryAssetEntityTableUpdateCompanionBuilder,
      (i1.GalleryAssetEntityData, i1.$$GalleryAssetEntityTableReferences),
      i1.GalleryAssetEntityData,
      i0.PrefetchHooks Function({
        bool galleryLabelEntityRefs,
        bool galleryFaceEntityRefs,
        bool galleryAlbumAssetEntityRefs,
      })
    >;
typedef $$GalleryLabelEntityTableCreateCompanionBuilder =
    i1.GalleryLabelEntityCompanion Function({
      required String checksum,
      required String label,
      i0.Value<double> confidence,
      i0.Value<double> boxX,
      i0.Value<double> boxY,
      i0.Value<double> boxWidth,
      i0.Value<double> boxHeight,
      i0.Value<int> rowid,
    });
typedef $$GalleryLabelEntityTableUpdateCompanionBuilder =
    i1.GalleryLabelEntityCompanion Function({
      i0.Value<String> checksum,
      i0.Value<String> label,
      i0.Value<double> confidence,
      i0.Value<double> boxX,
      i0.Value<double> boxY,
      i0.Value<double> boxWidth,
      i0.Value<double> boxHeight,
      i0.Value<int> rowid,
    });

final class $$GalleryLabelEntityTableReferences
    extends
        i0.BaseReferences<
          i0.GeneratedDatabase,
          i1.$GalleryLabelEntityTable,
          i1.GalleryLabelEntityData
        > {
  $$GalleryLabelEntityTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static i1.$GalleryAssetEntityTable _checksumTable(i0.GeneratedDatabase db) =>
      i6.ReadDatabaseContainer(db)
          .resultSet<i1.$GalleryAssetEntityTable>('gallery_asset')
          .createAlias(
            i0.$_aliasNameGenerator(
              i6.ReadDatabaseContainer(db)
                  .resultSet<i1.$GalleryLabelEntityTable>('gallery_label')
                  .checksum,
              i6.ReadDatabaseContainer(db)
                  .resultSet<i1.$GalleryAssetEntityTable>('gallery_asset')
                  .checksum,
            ),
          );

  i1.$$GalleryAssetEntityTableProcessedTableManager get checksum {
    final $_column = $_itemColumn<String>('checksum')!;

    final manager = i1
        .$$GalleryAssetEntityTableTableManager(
          $_db,
          i6.ReadDatabaseContainer(
            $_db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
        )
        .filter((f) => f.checksum.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_checksumTable($_db));
    if (item == null) return manager;
    return i0.ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$GalleryLabelEntityTableFilterComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryLabelEntityTable> {
  $$GalleryLabelEntityTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnFilters<String> get label => $composableBuilder(
    column: $table.label,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get boxX => $composableBuilder(
    column: $table.boxX,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get boxY => $composableBuilder(
    column: $table.boxY,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get boxWidth => $composableBuilder(
    column: $table.boxWidth,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<double> get boxHeight => $composableBuilder(
    column: $table.boxHeight,
    builder: (column) => i0.ColumnFilters(column),
  );

  i1.$$GalleryAssetEntityTableFilterComposer get checksum {
    final i1.$$GalleryAssetEntityTableFilterComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableFilterComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryLabelEntityTableOrderingComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryLabelEntityTable> {
  $$GalleryLabelEntityTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnOrderings<String> get label => $composableBuilder(
    column: $table.label,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get boxX => $composableBuilder(
    column: $table.boxX,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get boxY => $composableBuilder(
    column: $table.boxY,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get boxWidth => $composableBuilder(
    column: $table.boxWidth,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<double> get boxHeight => $composableBuilder(
    column: $table.boxHeight,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i1.$$GalleryAssetEntityTableOrderingComposer get checksum {
    final i1.$$GalleryAssetEntityTableOrderingComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableOrderingComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryLabelEntityTableAnnotationComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryLabelEntityTable> {
  $$GalleryLabelEntityTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.GeneratedColumn<String> get label =>
      $composableBuilder(column: $table.label, builder: (column) => column);

  i0.GeneratedColumn<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => column,
  );

  i0.GeneratedColumn<double> get boxX =>
      $composableBuilder(column: $table.boxX, builder: (column) => column);

  i0.GeneratedColumn<double> get boxY =>
      $composableBuilder(column: $table.boxY, builder: (column) => column);

  i0.GeneratedColumn<double> get boxWidth =>
      $composableBuilder(column: $table.boxWidth, builder: (column) => column);

  i0.GeneratedColumn<double> get boxHeight =>
      $composableBuilder(column: $table.boxHeight, builder: (column) => column);

  i1.$$GalleryAssetEntityTableAnnotationComposer get checksum {
    final i1.$$GalleryAssetEntityTableAnnotationComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableAnnotationComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryLabelEntityTableTableManager
    extends
        i0.RootTableManager<
          i0.GeneratedDatabase,
          i1.$GalleryLabelEntityTable,
          i1.GalleryLabelEntityData,
          i1.$$GalleryLabelEntityTableFilterComposer,
          i1.$$GalleryLabelEntityTableOrderingComposer,
          i1.$$GalleryLabelEntityTableAnnotationComposer,
          $$GalleryLabelEntityTableCreateCompanionBuilder,
          $$GalleryLabelEntityTableUpdateCompanionBuilder,
          (i1.GalleryLabelEntityData, i1.$$GalleryLabelEntityTableReferences),
          i1.GalleryLabelEntityData,
          i0.PrefetchHooks Function({bool checksum})
        > {
  $$GalleryLabelEntityTableTableManager(
    i0.GeneratedDatabase db,
    i1.$GalleryLabelEntityTable table,
  ) : super(
        i0.TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () => i1
              .$$GalleryLabelEntityTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              i1.$$GalleryLabelEntityTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              i1.$$GalleryLabelEntityTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                i0.Value<String> checksum = const i0.Value.absent(),
                i0.Value<String> label = const i0.Value.absent(),
                i0.Value<double> confidence = const i0.Value.absent(),
                i0.Value<double> boxX = const i0.Value.absent(),
                i0.Value<double> boxY = const i0.Value.absent(),
                i0.Value<double> boxWidth = const i0.Value.absent(),
                i0.Value<double> boxHeight = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.GalleryLabelEntityCompanion(
                checksum: checksum,
                label: label,
                confidence: confidence,
                boxX: boxX,
                boxY: boxY,
                boxWidth: boxWidth,
                boxHeight: boxHeight,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String checksum,
                required String label,
                i0.Value<double> confidence = const i0.Value.absent(),
                i0.Value<double> boxX = const i0.Value.absent(),
                i0.Value<double> boxY = const i0.Value.absent(),
                i0.Value<double> boxWidth = const i0.Value.absent(),
                i0.Value<double> boxHeight = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.GalleryLabelEntityCompanion.insert(
                checksum: checksum,
                label: label,
                confidence: confidence,
                boxX: boxX,
                boxY: boxY,
                boxWidth: boxWidth,
                boxHeight: boxHeight,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable(table),
                  i1.$$GalleryLabelEntityTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({checksum = false}) {
            return i0.PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends i0.TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (checksum) {
                      state =
                          state.withJoin(
                                currentTable: table,
                                currentColumn: table.checksum,
                                referencedTable: i1
                                    .$$GalleryLabelEntityTableReferences
                                    ._checksumTable(db),
                                referencedColumn: i1
                                    .$$GalleryLabelEntityTableReferences
                                    ._checksumTable(db)
                                    .checksum,
                              )
                              as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$GalleryLabelEntityTableProcessedTableManager =
    i0.ProcessedTableManager<
      i0.GeneratedDatabase,
      i1.$GalleryLabelEntityTable,
      i1.GalleryLabelEntityData,
      i1.$$GalleryLabelEntityTableFilterComposer,
      i1.$$GalleryLabelEntityTableOrderingComposer,
      i1.$$GalleryLabelEntityTableAnnotationComposer,
      $$GalleryLabelEntityTableCreateCompanionBuilder,
      $$GalleryLabelEntityTableUpdateCompanionBuilder,
      (i1.GalleryLabelEntityData, i1.$$GalleryLabelEntityTableReferences),
      i1.GalleryLabelEntityData,
      i0.PrefetchHooks Function({bool checksum})
    >;
typedef $$GalleryFaceEntityTableCreateCompanionBuilder =
    i1.GalleryFaceEntityCompanion Function({
      required String faceId,
      required String checksum,
      i0.Value<String> personId,
      i0.Value<int> imageWidth,
      i0.Value<int> imageHeight,
      i0.Value<int> boundingBoxX1,
      i0.Value<int> boundingBoxY1,
      i0.Value<int> boundingBoxX2,
      i0.Value<int> boundingBoxY2,
      i0.Value<bool> hasEmbedding,
      i0.Value<int> rowid,
    });
typedef $$GalleryFaceEntityTableUpdateCompanionBuilder =
    i1.GalleryFaceEntityCompanion Function({
      i0.Value<String> faceId,
      i0.Value<String> checksum,
      i0.Value<String> personId,
      i0.Value<int> imageWidth,
      i0.Value<int> imageHeight,
      i0.Value<int> boundingBoxX1,
      i0.Value<int> boundingBoxY1,
      i0.Value<int> boundingBoxX2,
      i0.Value<int> boundingBoxY2,
      i0.Value<bool> hasEmbedding,
      i0.Value<int> rowid,
    });

final class $$GalleryFaceEntityTableReferences
    extends
        i0.BaseReferences<
          i0.GeneratedDatabase,
          i1.$GalleryFaceEntityTable,
          i1.GalleryFaceEntityData
        > {
  $$GalleryFaceEntityTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static i1.$GalleryAssetEntityTable _checksumTable(i0.GeneratedDatabase db) =>
      i6.ReadDatabaseContainer(db)
          .resultSet<i1.$GalleryAssetEntityTable>('gallery_asset')
          .createAlias(
            i0.$_aliasNameGenerator(
              i6.ReadDatabaseContainer(
                db,
              ).resultSet<i1.$GalleryFaceEntityTable>('gallery_face').checksum,
              i6.ReadDatabaseContainer(db)
                  .resultSet<i1.$GalleryAssetEntityTable>('gallery_asset')
                  .checksum,
            ),
          );

  i1.$$GalleryAssetEntityTableProcessedTableManager get checksum {
    final $_column = $_itemColumn<String>('checksum')!;

    final manager = i1
        .$$GalleryAssetEntityTableTableManager(
          $_db,
          i6.ReadDatabaseContainer(
            $_db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
        )
        .filter((f) => f.checksum.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_checksumTable($_db));
    if (item == null) return manager;
    return i0.ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$GalleryFaceEntityTableFilterComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryFaceEntityTable> {
  $$GalleryFaceEntityTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnFilters<String> get faceId => $composableBuilder(
    column: $table.faceId,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get personId => $composableBuilder(
    column: $table.personId,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get imageWidth => $composableBuilder(
    column: $table.imageWidth,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get imageHeight => $composableBuilder(
    column: $table.imageHeight,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get boundingBoxX1 => $composableBuilder(
    column: $table.boundingBoxX1,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get boundingBoxY1 => $composableBuilder(
    column: $table.boundingBoxY1,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get boundingBoxX2 => $composableBuilder(
    column: $table.boundingBoxX2,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get boundingBoxY2 => $composableBuilder(
    column: $table.boundingBoxY2,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<bool> get hasEmbedding => $composableBuilder(
    column: $table.hasEmbedding,
    builder: (column) => i0.ColumnFilters(column),
  );

  i1.$$GalleryAssetEntityTableFilterComposer get checksum {
    final i1.$$GalleryAssetEntityTableFilterComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableFilterComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryFaceEntityTableOrderingComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryFaceEntityTable> {
  $$GalleryFaceEntityTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnOrderings<String> get faceId => $composableBuilder(
    column: $table.faceId,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get personId => $composableBuilder(
    column: $table.personId,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get imageWidth => $composableBuilder(
    column: $table.imageWidth,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get imageHeight => $composableBuilder(
    column: $table.imageHeight,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get boundingBoxX1 => $composableBuilder(
    column: $table.boundingBoxX1,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get boundingBoxY1 => $composableBuilder(
    column: $table.boundingBoxY1,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get boundingBoxX2 => $composableBuilder(
    column: $table.boundingBoxX2,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get boundingBoxY2 => $composableBuilder(
    column: $table.boundingBoxY2,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<bool> get hasEmbedding => $composableBuilder(
    column: $table.hasEmbedding,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i1.$$GalleryAssetEntityTableOrderingComposer get checksum {
    final i1.$$GalleryAssetEntityTableOrderingComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableOrderingComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryFaceEntityTableAnnotationComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$GalleryFaceEntityTable> {
  $$GalleryFaceEntityTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.GeneratedColumn<String> get faceId =>
      $composableBuilder(column: $table.faceId, builder: (column) => column);

  i0.GeneratedColumn<String> get personId =>
      $composableBuilder(column: $table.personId, builder: (column) => column);

  i0.GeneratedColumn<int> get imageWidth => $composableBuilder(
    column: $table.imageWidth,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get imageHeight => $composableBuilder(
    column: $table.imageHeight,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get boundingBoxX1 => $composableBuilder(
    column: $table.boundingBoxX1,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get boundingBoxY1 => $composableBuilder(
    column: $table.boundingBoxY1,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get boundingBoxX2 => $composableBuilder(
    column: $table.boundingBoxX2,
    builder: (column) => column,
  );

  i0.GeneratedColumn<int> get boundingBoxY2 => $composableBuilder(
    column: $table.boundingBoxY2,
    builder: (column) => column,
  );

  i0.GeneratedColumn<bool> get hasEmbedding => $composableBuilder(
    column: $table.hasEmbedding,
    builder: (column) => column,
  );

  i1.$$GalleryAssetEntityTableAnnotationComposer get checksum {
    final i1.$$GalleryAssetEntityTableAnnotationComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableAnnotationComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryFaceEntityTableTableManager
    extends
        i0.RootTableManager<
          i0.GeneratedDatabase,
          i1.$GalleryFaceEntityTable,
          i1.GalleryFaceEntityData,
          i1.$$GalleryFaceEntityTableFilterComposer,
          i1.$$GalleryFaceEntityTableOrderingComposer,
          i1.$$GalleryFaceEntityTableAnnotationComposer,
          $$GalleryFaceEntityTableCreateCompanionBuilder,
          $$GalleryFaceEntityTableUpdateCompanionBuilder,
          (i1.GalleryFaceEntityData, i1.$$GalleryFaceEntityTableReferences),
          i1.GalleryFaceEntityData,
          i0.PrefetchHooks Function({bool checksum})
        > {
  $$GalleryFaceEntityTableTableManager(
    i0.GeneratedDatabase db,
    i1.$GalleryFaceEntityTable table,
  ) : super(
        i0.TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              i1.$$GalleryFaceEntityTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () => i1
              .$$GalleryFaceEntityTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              i1.$$GalleryFaceEntityTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                i0.Value<String> faceId = const i0.Value.absent(),
                i0.Value<String> checksum = const i0.Value.absent(),
                i0.Value<String> personId = const i0.Value.absent(),
                i0.Value<int> imageWidth = const i0.Value.absent(),
                i0.Value<int> imageHeight = const i0.Value.absent(),
                i0.Value<int> boundingBoxX1 = const i0.Value.absent(),
                i0.Value<int> boundingBoxY1 = const i0.Value.absent(),
                i0.Value<int> boundingBoxX2 = const i0.Value.absent(),
                i0.Value<int> boundingBoxY2 = const i0.Value.absent(),
                i0.Value<bool> hasEmbedding = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.GalleryFaceEntityCompanion(
                faceId: faceId,
                checksum: checksum,
                personId: personId,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                boundingBoxX1: boundingBoxX1,
                boundingBoxY1: boundingBoxY1,
                boundingBoxX2: boundingBoxX2,
                boundingBoxY2: boundingBoxY2,
                hasEmbedding: hasEmbedding,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String faceId,
                required String checksum,
                i0.Value<String> personId = const i0.Value.absent(),
                i0.Value<int> imageWidth = const i0.Value.absent(),
                i0.Value<int> imageHeight = const i0.Value.absent(),
                i0.Value<int> boundingBoxX1 = const i0.Value.absent(),
                i0.Value<int> boundingBoxY1 = const i0.Value.absent(),
                i0.Value<int> boundingBoxX2 = const i0.Value.absent(),
                i0.Value<int> boundingBoxY2 = const i0.Value.absent(),
                i0.Value<bool> hasEmbedding = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.GalleryFaceEntityCompanion.insert(
                faceId: faceId,
                checksum: checksum,
                personId: personId,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                boundingBoxX1: boundingBoxX1,
                boundingBoxY1: boundingBoxY1,
                boundingBoxX2: boundingBoxX2,
                boundingBoxY2: boundingBoxY2,
                hasEmbedding: hasEmbedding,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable(table),
                  i1.$$GalleryFaceEntityTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({checksum = false}) {
            return i0.PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends i0.TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (checksum) {
                      state =
                          state.withJoin(
                                currentTable: table,
                                currentColumn: table.checksum,
                                referencedTable: i1
                                    .$$GalleryFaceEntityTableReferences
                                    ._checksumTable(db),
                                referencedColumn: i1
                                    .$$GalleryFaceEntityTableReferences
                                    ._checksumTable(db)
                                    .checksum,
                              )
                              as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$GalleryFaceEntityTableProcessedTableManager =
    i0.ProcessedTableManager<
      i0.GeneratedDatabase,
      i1.$GalleryFaceEntityTable,
      i1.GalleryFaceEntityData,
      i1.$$GalleryFaceEntityTableFilterComposer,
      i1.$$GalleryFaceEntityTableOrderingComposer,
      i1.$$GalleryFaceEntityTableAnnotationComposer,
      $$GalleryFaceEntityTableCreateCompanionBuilder,
      $$GalleryFaceEntityTableUpdateCompanionBuilder,
      (i1.GalleryFaceEntityData, i1.$$GalleryFaceEntityTableReferences),
      i1.GalleryFaceEntityData,
      i0.PrefetchHooks Function({bool checksum})
    >;
typedef $$PersonEntityTableCreateCompanionBuilder =
    i1.PersonEntityCompanion Function({
      required String personId,
      i0.Value<String> name,
      i0.Value<String> coverFaceId,
      i0.Value<bool> isConfirmed,
      i0.Value<int> rowid,
    });
typedef $$PersonEntityTableUpdateCompanionBuilder =
    i1.PersonEntityCompanion Function({
      i0.Value<String> personId,
      i0.Value<String> name,
      i0.Value<String> coverFaceId,
      i0.Value<bool> isConfirmed,
      i0.Value<int> rowid,
    });

class $$PersonEntityTableFilterComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$PersonEntityTable> {
  $$PersonEntityTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnFilters<String> get personId => $composableBuilder(
    column: $table.personId,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get coverFaceId => $composableBuilder(
    column: $table.coverFaceId,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<bool> get isConfirmed => $composableBuilder(
    column: $table.isConfirmed,
    builder: (column) => i0.ColumnFilters(column),
  );
}

class $$PersonEntityTableOrderingComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$PersonEntityTable> {
  $$PersonEntityTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnOrderings<String> get personId => $composableBuilder(
    column: $table.personId,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get coverFaceId => $composableBuilder(
    column: $table.coverFaceId,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<bool> get isConfirmed => $composableBuilder(
    column: $table.isConfirmed,
    builder: (column) => i0.ColumnOrderings(column),
  );
}

class $$PersonEntityTableAnnotationComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$PersonEntityTable> {
  $$PersonEntityTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.GeneratedColumn<String> get personId =>
      $composableBuilder(column: $table.personId, builder: (column) => column);

  i0.GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  i0.GeneratedColumn<String> get coverFaceId => $composableBuilder(
    column: $table.coverFaceId,
    builder: (column) => column,
  );

  i0.GeneratedColumn<bool> get isConfirmed => $composableBuilder(
    column: $table.isConfirmed,
    builder: (column) => column,
  );
}

class $$PersonEntityTableTableManager
    extends
        i0.RootTableManager<
          i0.GeneratedDatabase,
          i1.$PersonEntityTable,
          i1.PersonEntityData,
          i1.$$PersonEntityTableFilterComposer,
          i1.$$PersonEntityTableOrderingComposer,
          i1.$$PersonEntityTableAnnotationComposer,
          $$PersonEntityTableCreateCompanionBuilder,
          $$PersonEntityTableUpdateCompanionBuilder,
          (
            i1.PersonEntityData,
            i0.BaseReferences<
              i0.GeneratedDatabase,
              i1.$PersonEntityTable,
              i1.PersonEntityData
            >,
          ),
          i1.PersonEntityData,
          i0.PrefetchHooks Function()
        > {
  $$PersonEntityTableTableManager(
    i0.GeneratedDatabase db,
    i1.$PersonEntityTable table,
  ) : super(
        i0.TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              i1.$$PersonEntityTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              i1.$$PersonEntityTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              i1.$$PersonEntityTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                i0.Value<String> personId = const i0.Value.absent(),
                i0.Value<String> name = const i0.Value.absent(),
                i0.Value<String> coverFaceId = const i0.Value.absent(),
                i0.Value<bool> isConfirmed = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.PersonEntityCompanion(
                personId: personId,
                name: name,
                coverFaceId: coverFaceId,
                isConfirmed: isConfirmed,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String personId,
                i0.Value<String> name = const i0.Value.absent(),
                i0.Value<String> coverFaceId = const i0.Value.absent(),
                i0.Value<bool> isConfirmed = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.PersonEntityCompanion.insert(
                personId: personId,
                name: name,
                coverFaceId: coverFaceId,
                isConfirmed: isConfirmed,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), i0.BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$PersonEntityTableProcessedTableManager =
    i0.ProcessedTableManager<
      i0.GeneratedDatabase,
      i1.$PersonEntityTable,
      i1.PersonEntityData,
      i1.$$PersonEntityTableFilterComposer,
      i1.$$PersonEntityTableOrderingComposer,
      i1.$$PersonEntityTableAnnotationComposer,
      $$PersonEntityTableCreateCompanionBuilder,
      $$PersonEntityTableUpdateCompanionBuilder,
      (
        i1.PersonEntityData,
        i0.BaseReferences<
          i0.GeneratedDatabase,
          i1.$PersonEntityTable,
          i1.PersonEntityData
        >,
      ),
      i1.PersonEntityData,
      i0.PrefetchHooks Function()
    >;
typedef $$AlbumEntityTableCreateCompanionBuilder =
    i1.AlbumEntityCompanion Function({
      required String albumId,
      i0.Value<String> name,
      i0.Value<int> rowid,
    });
typedef $$AlbumEntityTableUpdateCompanionBuilder =
    i1.AlbumEntityCompanion Function({
      i0.Value<String> albumId,
      i0.Value<String> name,
      i0.Value<int> rowid,
    });

final class $$AlbumEntityTableReferences
    extends
        i0.BaseReferences<
          i0.GeneratedDatabase,
          i1.$AlbumEntityTable,
          i1.AlbumEntityData
        > {
  $$AlbumEntityTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static i0.MultiTypedResultKey<
    i1.$GalleryAlbumAssetEntityTable,
    List<i1.GalleryAlbumAssetEntityData>
  >
  _galleryAlbumAssetEntityRefsTable(i0.GeneratedDatabase db) =>
      i0.MultiTypedResultKey.fromTable(
        i6.ReadDatabaseContainer(
          db,
        ).resultSet<i1.$GalleryAlbumAssetEntityTable>('gallery_album_asset'),
        aliasName: i0.$_aliasNameGenerator(
          i6.ReadDatabaseContainer(
            db,
          ).resultSet<i1.$AlbumEntityTable>('album').albumId,
          i6.ReadDatabaseContainer(db)
              .resultSet<i1.$GalleryAlbumAssetEntityTable>(
                'gallery_album_asset',
              )
              .albumId,
        ),
      );

  i1.$$GalleryAlbumAssetEntityTableProcessedTableManager
  get galleryAlbumAssetEntityRefs {
    final manager = i1
        .$$GalleryAlbumAssetEntityTableTableManager(
          $_db,
          i6.ReadDatabaseContainer(
            $_db,
          ).resultSet<i1.$GalleryAlbumAssetEntityTable>('gallery_album_asset'),
        )
        .filter(
          (f) => f.albumId.albumId.sqlEquals($_itemColumn<String>('album_id')!),
        );

    final cache = $_typedResult.readTableOrNull(
      _galleryAlbumAssetEntityRefsTable($_db),
    );
    return i0.ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$AlbumEntityTableFilterComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$AlbumEntityTable> {
  $$AlbumEntityTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnFilters<String> get albumId => $composableBuilder(
    column: $table.albumId,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.Expression<bool> galleryAlbumAssetEntityRefs(
    i0.Expression<bool> Function(
      i1.$$GalleryAlbumAssetEntityTableFilterComposer f,
    )
    f,
  ) {
    final i1.$$GalleryAlbumAssetEntityTableFilterComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.albumId,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAlbumAssetEntityTable>('gallery_album_asset'),
          getReferencedColumn: (t) => t.albumId,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAlbumAssetEntityTableFilterComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer($db)
                    .resultSet<i1.$GalleryAlbumAssetEntityTable>(
                      'gallery_album_asset',
                    ),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return f(composer);
  }
}

class $$AlbumEntityTableOrderingComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$AlbumEntityTable> {
  $$AlbumEntityTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnOrderings<String> get albumId => $composableBuilder(
    column: $table.albumId,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => i0.ColumnOrderings(column),
  );
}

class $$AlbumEntityTableAnnotationComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$AlbumEntityTable> {
  $$AlbumEntityTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.GeneratedColumn<String> get albumId =>
      $composableBuilder(column: $table.albumId, builder: (column) => column);

  i0.GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  i0.Expression<T> galleryAlbumAssetEntityRefs<T extends Object>(
    i0.Expression<T> Function(
      i1.$$GalleryAlbumAssetEntityTableAnnotationComposer a,
    )
    f,
  ) {
    final i1.$$GalleryAlbumAssetEntityTableAnnotationComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.albumId,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAlbumAssetEntityTable>('gallery_album_asset'),
          getReferencedColumn: (t) => t.albumId,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAlbumAssetEntityTableAnnotationComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer($db)
                    .resultSet<i1.$GalleryAlbumAssetEntityTable>(
                      'gallery_album_asset',
                    ),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return f(composer);
  }
}

class $$AlbumEntityTableTableManager
    extends
        i0.RootTableManager<
          i0.GeneratedDatabase,
          i1.$AlbumEntityTable,
          i1.AlbumEntityData,
          i1.$$AlbumEntityTableFilterComposer,
          i1.$$AlbumEntityTableOrderingComposer,
          i1.$$AlbumEntityTableAnnotationComposer,
          $$AlbumEntityTableCreateCompanionBuilder,
          $$AlbumEntityTableUpdateCompanionBuilder,
          (i1.AlbumEntityData, i1.$$AlbumEntityTableReferences),
          i1.AlbumEntityData,
          i0.PrefetchHooks Function({bool galleryAlbumAssetEntityRefs})
        > {
  $$AlbumEntityTableTableManager(
    i0.GeneratedDatabase db,
    i1.$AlbumEntityTable table,
  ) : super(
        i0.TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              i1.$$AlbumEntityTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              i1.$$AlbumEntityTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              i1.$$AlbumEntityTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                i0.Value<String> albumId = const i0.Value.absent(),
                i0.Value<String> name = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.AlbumEntityCompanion(
                albumId: albumId,
                name: name,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String albumId,
                i0.Value<String> name = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.AlbumEntityCompanion.insert(
                albumId: albumId,
                name: name,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable(table),
                  i1.$$AlbumEntityTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({galleryAlbumAssetEntityRefs = false}) {
            return i0.PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [
                if (galleryAlbumAssetEntityRefs)
                  i6.ReadDatabaseContainer(
                    db,
                  ).resultSet<i1.$GalleryAlbumAssetEntityTable>(
                    'gallery_album_asset',
                  ),
              ],
              addJoins: null,
              getPrefetchedDataCallback: (items) async {
                return [
                  if (galleryAlbumAssetEntityRefs)
                    await i0.$_getPrefetchedData<
                      i1.AlbumEntityData,
                      i1.$AlbumEntityTable,
                      i1.GalleryAlbumAssetEntityData
                    >(
                      currentTable: table,
                      referencedTable: i1.$$AlbumEntityTableReferences
                          ._galleryAlbumAssetEntityRefsTable(db),
                      managerFromTypedResult: (p0) => i1
                          .$$AlbumEntityTableReferences(db, table, p0)
                          .galleryAlbumAssetEntityRefs,
                      referencedItemsForCurrentItem: (item, referencedItems) =>
                          referencedItems.where(
                            (e) => e.albumId == item.albumId,
                          ),
                      typedResults: items,
                    ),
                ];
              },
            );
          },
        ),
      );
}

typedef $$AlbumEntityTableProcessedTableManager =
    i0.ProcessedTableManager<
      i0.GeneratedDatabase,
      i1.$AlbumEntityTable,
      i1.AlbumEntityData,
      i1.$$AlbumEntityTableFilterComposer,
      i1.$$AlbumEntityTableOrderingComposer,
      i1.$$AlbumEntityTableAnnotationComposer,
      $$AlbumEntityTableCreateCompanionBuilder,
      $$AlbumEntityTableUpdateCompanionBuilder,
      (i1.AlbumEntityData, i1.$$AlbumEntityTableReferences),
      i1.AlbumEntityData,
      i0.PrefetchHooks Function({bool galleryAlbumAssetEntityRefs})
    >;
typedef $$GalleryAlbumAssetEntityTableCreateCompanionBuilder =
    i1.GalleryAlbumAssetEntityCompanion Function({
      required String albumId,
      required String checksum,
      i0.Value<int> rowid,
    });
typedef $$GalleryAlbumAssetEntityTableUpdateCompanionBuilder =
    i1.GalleryAlbumAssetEntityCompanion Function({
      i0.Value<String> albumId,
      i0.Value<String> checksum,
      i0.Value<int> rowid,
    });

final class $$GalleryAlbumAssetEntityTableReferences
    extends
        i0.BaseReferences<
          i0.GeneratedDatabase,
          i1.$GalleryAlbumAssetEntityTable,
          i1.GalleryAlbumAssetEntityData
        > {
  $$GalleryAlbumAssetEntityTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static i1.$AlbumEntityTable _albumIdTable(i0.GeneratedDatabase db) =>
      i6.ReadDatabaseContainer(db)
          .resultSet<i1.$AlbumEntityTable>('album')
          .createAlias(
            i0.$_aliasNameGenerator(
              i6.ReadDatabaseContainer(db)
                  .resultSet<i1.$GalleryAlbumAssetEntityTable>(
                    'gallery_album_asset',
                  )
                  .albumId,
              i6.ReadDatabaseContainer(
                db,
              ).resultSet<i1.$AlbumEntityTable>('album').albumId,
            ),
          );

  i1.$$AlbumEntityTableProcessedTableManager get albumId {
    final $_column = $_itemColumn<String>('album_id')!;

    final manager = i1
        .$$AlbumEntityTableTableManager(
          $_db,
          i6.ReadDatabaseContainer(
            $_db,
          ).resultSet<i1.$AlbumEntityTable>('album'),
        )
        .filter((f) => f.albumId.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_albumIdTable($_db));
    if (item == null) return manager;
    return i0.ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }

  static i1.$GalleryAssetEntityTable _checksumTable(i0.GeneratedDatabase db) =>
      i6.ReadDatabaseContainer(db)
          .resultSet<i1.$GalleryAssetEntityTable>('gallery_asset')
          .createAlias(
            i0.$_aliasNameGenerator(
              i6.ReadDatabaseContainer(db)
                  .resultSet<i1.$GalleryAlbumAssetEntityTable>(
                    'gallery_album_asset',
                  )
                  .checksum,
              i6.ReadDatabaseContainer(db)
                  .resultSet<i1.$GalleryAssetEntityTable>('gallery_asset')
                  .checksum,
            ),
          );

  i1.$$GalleryAssetEntityTableProcessedTableManager get checksum {
    final $_column = $_itemColumn<String>('checksum')!;

    final manager = i1
        .$$GalleryAssetEntityTableTableManager(
          $_db,
          i6.ReadDatabaseContainer(
            $_db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
        )
        .filter((f) => f.checksum.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_checksumTable($_db));
    if (item == null) return manager;
    return i0.ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$GalleryAlbumAssetEntityTableFilterComposer
    extends
        i0.Composer<i0.GeneratedDatabase, i1.$GalleryAlbumAssetEntityTable> {
  $$GalleryAlbumAssetEntityTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i1.$$AlbumEntityTableFilterComposer get albumId {
    final i1.$$AlbumEntityTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.albumId,
      referencedTable: i6.ReadDatabaseContainer(
        $db,
      ).resultSet<i1.$AlbumEntityTable>('album'),
      getReferencedColumn: (t) => t.albumId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => i1.$$AlbumEntityTableFilterComposer(
            $db: $db,
            $table: i6.ReadDatabaseContainer(
              $db,
            ).resultSet<i1.$AlbumEntityTable>('album'),
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  i1.$$GalleryAssetEntityTableFilterComposer get checksum {
    final i1.$$GalleryAssetEntityTableFilterComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableFilterComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryAlbumAssetEntityTableOrderingComposer
    extends
        i0.Composer<i0.GeneratedDatabase, i1.$GalleryAlbumAssetEntityTable> {
  $$GalleryAlbumAssetEntityTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i1.$$AlbumEntityTableOrderingComposer get albumId {
    final i1.$$AlbumEntityTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.albumId,
      referencedTable: i6.ReadDatabaseContainer(
        $db,
      ).resultSet<i1.$AlbumEntityTable>('album'),
      getReferencedColumn: (t) => t.albumId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => i1.$$AlbumEntityTableOrderingComposer(
            $db: $db,
            $table: i6.ReadDatabaseContainer(
              $db,
            ).resultSet<i1.$AlbumEntityTable>('album'),
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  i1.$$GalleryAssetEntityTableOrderingComposer get checksum {
    final i1.$$GalleryAssetEntityTableOrderingComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableOrderingComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryAlbumAssetEntityTableAnnotationComposer
    extends
        i0.Composer<i0.GeneratedDatabase, i1.$GalleryAlbumAssetEntityTable> {
  $$GalleryAlbumAssetEntityTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i1.$$AlbumEntityTableAnnotationComposer get albumId {
    final i1.$$AlbumEntityTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.albumId,
      referencedTable: i6.ReadDatabaseContainer(
        $db,
      ).resultSet<i1.$AlbumEntityTable>('album'),
      getReferencedColumn: (t) => t.albumId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => i1.$$AlbumEntityTableAnnotationComposer(
            $db: $db,
            $table: i6.ReadDatabaseContainer(
              $db,
            ).resultSet<i1.$AlbumEntityTable>('album'),
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  i1.$$GalleryAssetEntityTableAnnotationComposer get checksum {
    final i1.$$GalleryAssetEntityTableAnnotationComposer composer =
        $composerBuilder(
          composer: this,
          getCurrentColumn: (t) => t.checksum,
          referencedTable: i6.ReadDatabaseContainer(
            $db,
          ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
          getReferencedColumn: (t) => t.checksum,
          builder:
              (
                joinBuilder, {
                $addJoinBuilderToRootComposer,
                $removeJoinBuilderFromRootComposer,
              }) => i1.$$GalleryAssetEntityTableAnnotationComposer(
                $db: $db,
                $table: i6.ReadDatabaseContainer(
                  $db,
                ).resultSet<i1.$GalleryAssetEntityTable>('gallery_asset'),
                $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
                joinBuilder: joinBuilder,
                $removeJoinBuilderFromRootComposer:
                    $removeJoinBuilderFromRootComposer,
              ),
        );
    return composer;
  }
}

class $$GalleryAlbumAssetEntityTableTableManager
    extends
        i0.RootTableManager<
          i0.GeneratedDatabase,
          i1.$GalleryAlbumAssetEntityTable,
          i1.GalleryAlbumAssetEntityData,
          i1.$$GalleryAlbumAssetEntityTableFilterComposer,
          i1.$$GalleryAlbumAssetEntityTableOrderingComposer,
          i1.$$GalleryAlbumAssetEntityTableAnnotationComposer,
          $$GalleryAlbumAssetEntityTableCreateCompanionBuilder,
          $$GalleryAlbumAssetEntityTableUpdateCompanionBuilder,
          (
            i1.GalleryAlbumAssetEntityData,
            i1.$$GalleryAlbumAssetEntityTableReferences,
          ),
          i1.GalleryAlbumAssetEntityData,
          i0.PrefetchHooks Function({bool albumId, bool checksum})
        > {
  $$GalleryAlbumAssetEntityTableTableManager(
    i0.GeneratedDatabase db,
    i1.$GalleryAlbumAssetEntityTable table,
  ) : super(
        i0.TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              i1.$$GalleryAlbumAssetEntityTableFilterComposer(
                $db: db,
                $table: table,
              ),
          createOrderingComposer: () =>
              i1.$$GalleryAlbumAssetEntityTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              i1.$$GalleryAlbumAssetEntityTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                i0.Value<String> albumId = const i0.Value.absent(),
                i0.Value<String> checksum = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.GalleryAlbumAssetEntityCompanion(
                albumId: albumId,
                checksum: checksum,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String albumId,
                required String checksum,
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.GalleryAlbumAssetEntityCompanion.insert(
                albumId: albumId,
                checksum: checksum,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable(table),
                  i1.$$GalleryAlbumAssetEntityTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({albumId = false, checksum = false}) {
            return i0.PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends i0.TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (albumId) {
                      state =
                          state.withJoin(
                                currentTable: table,
                                currentColumn: table.albumId,
                                referencedTable: i1
                                    .$$GalleryAlbumAssetEntityTableReferences
                                    ._albumIdTable(db),
                                referencedColumn: i1
                                    .$$GalleryAlbumAssetEntityTableReferences
                                    ._albumIdTable(db)
                                    .albumId,
                              )
                              as T;
                    }
                    if (checksum) {
                      state =
                          state.withJoin(
                                currentTable: table,
                                currentColumn: table.checksum,
                                referencedTable: i1
                                    .$$GalleryAlbumAssetEntityTableReferences
                                    ._checksumTable(db),
                                referencedColumn: i1
                                    .$$GalleryAlbumAssetEntityTableReferences
                                    ._checksumTable(db)
                                    .checksum,
                              )
                              as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$GalleryAlbumAssetEntityTableProcessedTableManager =
    i0.ProcessedTableManager<
      i0.GeneratedDatabase,
      i1.$GalleryAlbumAssetEntityTable,
      i1.GalleryAlbumAssetEntityData,
      i1.$$GalleryAlbumAssetEntityTableFilterComposer,
      i1.$$GalleryAlbumAssetEntityTableOrderingComposer,
      i1.$$GalleryAlbumAssetEntityTableAnnotationComposer,
      $$GalleryAlbumAssetEntityTableCreateCompanionBuilder,
      $$GalleryAlbumAssetEntityTableUpdateCompanionBuilder,
      (
        i1.GalleryAlbumAssetEntityData,
        i1.$$GalleryAlbumAssetEntityTableReferences,
      ),
      i1.GalleryAlbumAssetEntityData,
      i0.PrefetchHooks Function({bool albumId, bool checksum})
    >;
typedef $$LabelEmbeddingEntityTableCreateCompanionBuilder =
    i1.LabelEmbeddingEntityCompanion Function({
      required String label,
      required i5.Uint8List embedding,
      i0.Value<String> model,
      i0.Value<int> resolvedAtUtcMs,
      i0.Value<int> rowid,
    });
typedef $$LabelEmbeddingEntityTableUpdateCompanionBuilder =
    i1.LabelEmbeddingEntityCompanion Function({
      i0.Value<String> label,
      i0.Value<i5.Uint8List> embedding,
      i0.Value<String> model,
      i0.Value<int> resolvedAtUtcMs,
      i0.Value<int> rowid,
    });

class $$LabelEmbeddingEntityTableFilterComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$LabelEmbeddingEntityTable> {
  $$LabelEmbeddingEntityTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnFilters<String> get label => $composableBuilder(
    column: $table.label,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<i5.Uint8List> get embedding => $composableBuilder(
    column: $table.embedding,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get model => $composableBuilder(
    column: $table.model,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get resolvedAtUtcMs => $composableBuilder(
    column: $table.resolvedAtUtcMs,
    builder: (column) => i0.ColumnFilters(column),
  );
}

class $$LabelEmbeddingEntityTableOrderingComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$LabelEmbeddingEntityTable> {
  $$LabelEmbeddingEntityTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnOrderings<String> get label => $composableBuilder(
    column: $table.label,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<i5.Uint8List> get embedding => $composableBuilder(
    column: $table.embedding,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get model => $composableBuilder(
    column: $table.model,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get resolvedAtUtcMs => $composableBuilder(
    column: $table.resolvedAtUtcMs,
    builder: (column) => i0.ColumnOrderings(column),
  );
}

class $$LabelEmbeddingEntityTableAnnotationComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$LabelEmbeddingEntityTable> {
  $$LabelEmbeddingEntityTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.GeneratedColumn<String> get label =>
      $composableBuilder(column: $table.label, builder: (column) => column);

  i0.GeneratedColumn<i5.Uint8List> get embedding =>
      $composableBuilder(column: $table.embedding, builder: (column) => column);

  i0.GeneratedColumn<String> get model =>
      $composableBuilder(column: $table.model, builder: (column) => column);

  i0.GeneratedColumn<int> get resolvedAtUtcMs => $composableBuilder(
    column: $table.resolvedAtUtcMs,
    builder: (column) => column,
  );
}

class $$LabelEmbeddingEntityTableTableManager
    extends
        i0.RootTableManager<
          i0.GeneratedDatabase,
          i1.$LabelEmbeddingEntityTable,
          i1.LabelEmbeddingEntityData,
          i1.$$LabelEmbeddingEntityTableFilterComposer,
          i1.$$LabelEmbeddingEntityTableOrderingComposer,
          i1.$$LabelEmbeddingEntityTableAnnotationComposer,
          $$LabelEmbeddingEntityTableCreateCompanionBuilder,
          $$LabelEmbeddingEntityTableUpdateCompanionBuilder,
          (
            i1.LabelEmbeddingEntityData,
            i0.BaseReferences<
              i0.GeneratedDatabase,
              i1.$LabelEmbeddingEntityTable,
              i1.LabelEmbeddingEntityData
            >,
          ),
          i1.LabelEmbeddingEntityData,
          i0.PrefetchHooks Function()
        > {
  $$LabelEmbeddingEntityTableTableManager(
    i0.GeneratedDatabase db,
    i1.$LabelEmbeddingEntityTable table,
  ) : super(
        i0.TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              i1.$$LabelEmbeddingEntityTableFilterComposer(
                $db: db,
                $table: table,
              ),
          createOrderingComposer: () =>
              i1.$$LabelEmbeddingEntityTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              i1.$$LabelEmbeddingEntityTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                i0.Value<String> label = const i0.Value.absent(),
                i0.Value<i5.Uint8List> embedding = const i0.Value.absent(),
                i0.Value<String> model = const i0.Value.absent(),
                i0.Value<int> resolvedAtUtcMs = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.LabelEmbeddingEntityCompanion(
                label: label,
                embedding: embedding,
                model: model,
                resolvedAtUtcMs: resolvedAtUtcMs,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String label,
                required i5.Uint8List embedding,
                i0.Value<String> model = const i0.Value.absent(),
                i0.Value<int> resolvedAtUtcMs = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.LabelEmbeddingEntityCompanion.insert(
                label: label,
                embedding: embedding,
                model: model,
                resolvedAtUtcMs: resolvedAtUtcMs,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), i0.BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LabelEmbeddingEntityTableProcessedTableManager =
    i0.ProcessedTableManager<
      i0.GeneratedDatabase,
      i1.$LabelEmbeddingEntityTable,
      i1.LabelEmbeddingEntityData,
      i1.$$LabelEmbeddingEntityTableFilterComposer,
      i1.$$LabelEmbeddingEntityTableOrderingComposer,
      i1.$$LabelEmbeddingEntityTableAnnotationComposer,
      $$LabelEmbeddingEntityTableCreateCompanionBuilder,
      $$LabelEmbeddingEntityTableUpdateCompanionBuilder,
      (
        i1.LabelEmbeddingEntityData,
        i0.BaseReferences<
          i0.GeneratedDatabase,
          i1.$LabelEmbeddingEntityTable,
          i1.LabelEmbeddingEntityData
        >,
      ),
      i1.LabelEmbeddingEntityData,
      i0.PrefetchHooks Function()
    >;
typedef $$ImportFailureEntityTableCreateCompanionBuilder =
    i1.ImportFailureEntityCompanion Function({
      required String localId,
      i0.Value<String> reason,
      i0.Value<int> attempts,
      i0.Value<int> lastTryUtcMs,
      i0.Value<int> rowid,
    });
typedef $$ImportFailureEntityTableUpdateCompanionBuilder =
    i1.ImportFailureEntityCompanion Function({
      i0.Value<String> localId,
      i0.Value<String> reason,
      i0.Value<int> attempts,
      i0.Value<int> lastTryUtcMs,
      i0.Value<int> rowid,
    });

class $$ImportFailureEntityTableFilterComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$ImportFailureEntityTable> {
  $$ImportFailureEntityTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnFilters<String> get localId => $composableBuilder(
    column: $table.localId,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<String> get reason => $composableBuilder(
    column: $table.reason,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get attempts => $composableBuilder(
    column: $table.attempts,
    builder: (column) => i0.ColumnFilters(column),
  );

  i0.ColumnFilters<int> get lastTryUtcMs => $composableBuilder(
    column: $table.lastTryUtcMs,
    builder: (column) => i0.ColumnFilters(column),
  );
}

class $$ImportFailureEntityTableOrderingComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$ImportFailureEntityTable> {
  $$ImportFailureEntityTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.ColumnOrderings<String> get localId => $composableBuilder(
    column: $table.localId,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<String> get reason => $composableBuilder(
    column: $table.reason,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get attempts => $composableBuilder(
    column: $table.attempts,
    builder: (column) => i0.ColumnOrderings(column),
  );

  i0.ColumnOrderings<int> get lastTryUtcMs => $composableBuilder(
    column: $table.lastTryUtcMs,
    builder: (column) => i0.ColumnOrderings(column),
  );
}

class $$ImportFailureEntityTableAnnotationComposer
    extends i0.Composer<i0.GeneratedDatabase, i1.$ImportFailureEntityTable> {
  $$ImportFailureEntityTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  i0.GeneratedColumn<String> get localId =>
      $composableBuilder(column: $table.localId, builder: (column) => column);

  i0.GeneratedColumn<String> get reason =>
      $composableBuilder(column: $table.reason, builder: (column) => column);

  i0.GeneratedColumn<int> get attempts =>
      $composableBuilder(column: $table.attempts, builder: (column) => column);

  i0.GeneratedColumn<int> get lastTryUtcMs => $composableBuilder(
    column: $table.lastTryUtcMs,
    builder: (column) => column,
  );
}

class $$ImportFailureEntityTableTableManager
    extends
        i0.RootTableManager<
          i0.GeneratedDatabase,
          i1.$ImportFailureEntityTable,
          i1.ImportFailureEntityData,
          i1.$$ImportFailureEntityTableFilterComposer,
          i1.$$ImportFailureEntityTableOrderingComposer,
          i1.$$ImportFailureEntityTableAnnotationComposer,
          $$ImportFailureEntityTableCreateCompanionBuilder,
          $$ImportFailureEntityTableUpdateCompanionBuilder,
          (
            i1.ImportFailureEntityData,
            i0.BaseReferences<
              i0.GeneratedDatabase,
              i1.$ImportFailureEntityTable,
              i1.ImportFailureEntityData
            >,
          ),
          i1.ImportFailureEntityData,
          i0.PrefetchHooks Function()
        > {
  $$ImportFailureEntityTableTableManager(
    i0.GeneratedDatabase db,
    i1.$ImportFailureEntityTable table,
  ) : super(
        i0.TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () => i1
              .$$ImportFailureEntityTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              i1.$$ImportFailureEntityTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              i1.$$ImportFailureEntityTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                i0.Value<String> localId = const i0.Value.absent(),
                i0.Value<String> reason = const i0.Value.absent(),
                i0.Value<int> attempts = const i0.Value.absent(),
                i0.Value<int> lastTryUtcMs = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.ImportFailureEntityCompanion(
                localId: localId,
                reason: reason,
                attempts: attempts,
                lastTryUtcMs: lastTryUtcMs,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String localId,
                i0.Value<String> reason = const i0.Value.absent(),
                i0.Value<int> attempts = const i0.Value.absent(),
                i0.Value<int> lastTryUtcMs = const i0.Value.absent(),
                i0.Value<int> rowid = const i0.Value.absent(),
              }) => i1.ImportFailureEntityCompanion.insert(
                localId: localId,
                reason: reason,
                attempts: attempts,
                lastTryUtcMs: lastTryUtcMs,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), i0.BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$ImportFailureEntityTableProcessedTableManager =
    i0.ProcessedTableManager<
      i0.GeneratedDatabase,
      i1.$ImportFailureEntityTable,
      i1.ImportFailureEntityData,
      i1.$$ImportFailureEntityTableFilterComposer,
      i1.$$ImportFailureEntityTableOrderingComposer,
      i1.$$ImportFailureEntityTableAnnotationComposer,
      $$ImportFailureEntityTableCreateCompanionBuilder,
      $$ImportFailureEntityTableUpdateCompanionBuilder,
      (
        i1.ImportFailureEntityData,
        i0.BaseReferences<
          i0.GeneratedDatabase,
          i1.$ImportFailureEntityTable,
          i1.ImportFailureEntityData
        >,
      ),
      i1.ImportFailureEntityData,
      i0.PrefetchHooks Function()
    >;
i0.Index get idxAssetSort => i0.Index(
  'idx_asset_sort',
  'CREATE INDEX IF NOT EXISTS idx_asset_sort ON gallery_asset (visibility, sort_time_utc_ms DESC)',
);

class $GalleryAssetEntityTable extends i3.GalleryAssetEntity
    with i0.TableInfo<$GalleryAssetEntityTable, i1.GalleryAssetEntityData> {
  @override
  final i0.GeneratedDatabase attachedDatabase;
  final String? _alias;
  $GalleryAssetEntityTable(this.attachedDatabase, [this._alias]);
  static const i0.VerificationMeta _checksumMeta = const i0.VerificationMeta(
    'checksum',
  );
  @override
  late final i0.GeneratedColumn<String> checksum = i0.GeneratedColumn<String>(
    'checksum',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  @override
  late final i0.GeneratedColumnWithTypeConverter<i2.AssetType, int> type =
      i0.GeneratedColumn<int>(
        'type',
        aliasedName,
        false,
        type: i0.DriftSqlType.int,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(0),
      ).withConverter<i2.AssetType>(i1.$GalleryAssetEntityTable.$convertertype);
  static const i0.VerificationMeta _nameMeta = const i0.VerificationMeta(
    'name',
  );
  @override
  late final i0.GeneratedColumn<String> name = i0.GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _nameNormalizedMeta =
      const i0.VerificationMeta('nameNormalized');
  @override
  late final i0.GeneratedColumn<String> nameNormalized =
      i0.GeneratedColumn<String>(
        'name_normalized',
        aliasedName,
        false,
        type: i0.DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(''),
      );
  static const i0.VerificationMeta _localIdMeta = const i0.VerificationMeta(
    'localId',
  );
  @override
  late final i0.GeneratedColumn<String> localId = i0.GeneratedColumn<String>(
    'local_id',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _remoteKeyMeta = const i0.VerificationMeta(
    'remoteKey',
  );
  @override
  late final i0.GeneratedColumn<String> remoteKey = i0.GeneratedColumn<String>(
    'remote_key',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _thumbKeyMeta = const i0.VerificationMeta(
    'thumbKey',
  );
  @override
  late final i0.GeneratedColumn<String> thumbKey = i0.GeneratedColumn<String>(
    'thumb_key',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _livePhotoKeyMeta =
      const i0.VerificationMeta('livePhotoKey');
  @override
  late final i0.GeneratedColumn<String> livePhotoKey =
      i0.GeneratedColumn<String>(
        'live_photo_key',
        aliasedName,
        false,
        type: i0.DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(''),
      );
  static const i0.VerificationMeta _faceSidecarKeyMeta =
      const i0.VerificationMeta('faceSidecarKey');
  @override
  late final i0.GeneratedColumn<String> faceSidecarKey =
      i0.GeneratedColumn<String>(
        'face_sidecar_key',
        aliasedName,
        false,
        type: i0.DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(''),
      );
  static const i0.VerificationMeta _widthMeta = const i0.VerificationMeta(
    'width',
  );
  @override
  late final i0.GeneratedColumn<int> width = i0.GeneratedColumn<int>(
    'width',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _heightMeta = const i0.VerificationMeta(
    'height',
  );
  @override
  late final i0.GeneratedColumn<int> height = i0.GeneratedColumn<int>(
    'height',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _durationMsMeta = const i0.VerificationMeta(
    'durationMs',
  );
  @override
  late final i0.GeneratedColumn<int> durationMs = i0.GeneratedColumn<int>(
    'duration_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _orientationMeta = const i0.VerificationMeta(
    'orientation',
  );
  @override
  late final i0.GeneratedColumn<int> orientation = i0.GeneratedColumn<int>(
    'orientation',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _sortTimeUtcMsMeta =
      const i0.VerificationMeta('sortTimeUtcMs');
  @override
  late final i0.GeneratedColumn<int> sortTimeUtcMs = i0.GeneratedColumn<int>(
    'sort_time_utc_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _addedAtUtcMsMeta =
      const i0.VerificationMeta('addedAtUtcMs');
  @override
  late final i0.GeneratedColumn<int> addedAtUtcMs = i0.GeneratedColumn<int>(
    'added_at_utc_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _fileModifiedUtcMsMeta =
      const i0.VerificationMeta('fileModifiedUtcMs');
  @override
  late final i0.GeneratedColumn<int> fileModifiedUtcMs =
      i0.GeneratedColumn<int>(
        'file_modified_utc_ms',
        aliasedName,
        false,
        type: i0.DriftSqlType.int,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(0),
      );
  static const i0.VerificationMeta _latitudeMeta = const i0.VerificationMeta(
    'latitude',
  );
  @override
  late final i0.GeneratedColumn<double> latitude = i0.GeneratedColumn<double>(
    'latitude',
    aliasedName,
    false,
    type: i0.DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0.0),
  );
  static const i0.VerificationMeta _longitudeMeta = const i0.VerificationMeta(
    'longitude',
  );
  @override
  late final i0.GeneratedColumn<double> longitude = i0.GeneratedColumn<double>(
    'longitude',
    aliasedName,
    false,
    type: i0.DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0.0),
  );
  static const i0.VerificationMeta _hasLocationMeta = const i0.VerificationMeta(
    'hasLocation',
  );
  @override
  late final i0.GeneratedColumn<bool> hasLocation = i0.GeneratedColumn<bool>(
    'has_location',
    aliasedName,
    false,
    type: i0.DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: i0.GeneratedColumn.constraintIsAlways(
      'CHECK ("has_location" IN (0, 1))',
    ),
    defaultValue: const i4.Constant(false),
  );
  static const i0.VerificationMeta _placeCityMeta = const i0.VerificationMeta(
    'placeCity',
  );
  @override
  late final i0.GeneratedColumn<String> placeCity = i0.GeneratedColumn<String>(
    'place_city',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _placeStateMeta = const i0.VerificationMeta(
    'placeState',
  );
  @override
  late final i0.GeneratedColumn<String> placeState = i0.GeneratedColumn<String>(
    'place_state',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _placeCountryMeta =
      const i0.VerificationMeta('placeCountry');
  @override
  late final i0.GeneratedColumn<String> placeCountry =
      i0.GeneratedColumn<String>(
        'place_country',
        aliasedName,
        false,
        type: i0.DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(''),
      );
  static const i0.VerificationMeta _cameraMakeMeta = const i0.VerificationMeta(
    'cameraMake',
  );
  @override
  late final i0.GeneratedColumn<String> cameraMake = i0.GeneratedColumn<String>(
    'camera_make',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _cameraModelMeta = const i0.VerificationMeta(
    'cameraModel',
  );
  @override
  late final i0.GeneratedColumn<String> cameraModel =
      i0.GeneratedColumn<String>(
        'camera_model',
        aliasedName,
        false,
        type: i0.DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(''),
      );
  static const i0.VerificationMeta _lensMeta = const i0.VerificationMeta(
    'lens',
  );
  @override
  late final i0.GeneratedColumn<String> lens = i0.GeneratedColumn<String>(
    'lens',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _isoMeta = const i0.VerificationMeta('iso');
  @override
  late final i0.GeneratedColumn<int> iso = i0.GeneratedColumn<int>(
    'iso',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _fNumberMeta = const i0.VerificationMeta(
    'fNumber',
  );
  @override
  late final i0.GeneratedColumn<double> fNumber = i0.GeneratedColumn<double>(
    'f_number',
    aliasedName,
    false,
    type: i0.DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0.0),
  );
  static const i0.VerificationMeta _exposureTimeMeta =
      const i0.VerificationMeta('exposureTime');
  @override
  late final i0.GeneratedColumn<String> exposureTime =
      i0.GeneratedColumn<String>(
        'exposure_time',
        aliasedName,
        false,
        type: i0.DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(''),
      );
  static const i0.VerificationMeta _focalLengthMeta = const i0.VerificationMeta(
    'focalLength',
  );
  @override
  late final i0.GeneratedColumn<double> focalLength =
      i0.GeneratedColumn<double>(
        'focal_length',
        aliasedName,
        false,
        type: i0.DriftSqlType.double,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(0.0),
      );
  static const i0.VerificationMeta _fileSizeBytesMeta =
      const i0.VerificationMeta('fileSizeBytes');
  @override
  late final i0.GeneratedColumn<int> fileSizeBytes = i0.GeneratedColumn<int>(
    'file_size_bytes',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _mimeTypeMeta = const i0.VerificationMeta(
    'mimeType',
  );
  @override
  late final i0.GeneratedColumn<String> mimeType = i0.GeneratedColumn<String>(
    'mime_type',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _isFavoriteMeta = const i0.VerificationMeta(
    'isFavorite',
  );
  @override
  late final i0.GeneratedColumn<bool> isFavorite = i0.GeneratedColumn<bool>(
    'is_favorite',
    aliasedName,
    false,
    type: i0.DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: i0.GeneratedColumn.constraintIsAlways(
      'CHECK ("is_favorite" IN (0, 1))',
    ),
    defaultValue: const i4.Constant(false),
  );
  @override
  late final i0.GeneratedColumnWithTypeConverter<i2.AssetVisibility, int>
  visibility =
      i0.GeneratedColumn<int>(
        'visibility',
        aliasedName,
        false,
        type: i0.DriftSqlType.int,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(0),
      ).withConverter<i2.AssetVisibility>(
        i1.$GalleryAssetEntityTable.$convertervisibility,
      );
  static const i0.VerificationMeta _backupStateMeta = const i0.VerificationMeta(
    'backupState',
  );
  @override
  late final i0.GeneratedColumn<int> backupState = i0.GeneratedColumn<int>(
    'backup_state',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _backedUpAtUtcMsMeta =
      const i0.VerificationMeta('backedUpAtUtcMs');
  @override
  late final i0.GeneratedColumn<int> backedUpAtUtcMs = i0.GeneratedColumn<int>(
    'backed_up_at_utc_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _backupAttemptsMeta =
      const i0.VerificationMeta('backupAttempts');
  @override
  late final i0.GeneratedColumn<int> backupAttempts = i0.GeneratedColumn<int>(
    'backup_attempts',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _backupErrorMeta = const i0.VerificationMeta(
    'backupError',
  );
  @override
  late final i0.GeneratedColumn<String> backupError =
      i0.GeneratedColumn<String>(
        'backup_error',
        aliasedName,
        false,
        type: i0.DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(''),
      );
  static const i0.VerificationMeta _faceScannedAtMsMeta =
      const i0.VerificationMeta('faceScannedAtMs');
  @override
  late final i0.GeneratedColumn<int> faceScannedAtMs = i0.GeneratedColumn<int>(
    'face_scanned_at_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _ocrScannedAtMsMeta =
      const i0.VerificationMeta('ocrScannedAtMs');
  @override
  late final i0.GeneratedColumn<int> ocrScannedAtMs = i0.GeneratedColumn<int>(
    'ocr_scanned_at_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _labelScannedAtMsMeta =
      const i0.VerificationMeta('labelScannedAtMs');
  @override
  late final i0.GeneratedColumn<int> labelScannedAtMs = i0.GeneratedColumn<int>(
    'label_scanned_at_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _labelModelMeta = const i0.VerificationMeta(
    'labelModel',
  );
  @override
  late final i0.GeneratedColumn<String> labelModel = i0.GeneratedColumn<String>(
    'label_model',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _labelFailuresMeta =
      const i0.VerificationMeta('labelFailures');
  @override
  late final i0.GeneratedColumn<int> labelFailures = i0.GeneratedColumn<int>(
    'label_failures',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _ocrTextMeta = const i0.VerificationMeta(
    'ocrText',
  );
  @override
  late final i0.GeneratedColumn<String> ocrText = i0.GeneratedColumn<String>(
    'ocr_text',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _labelTextMeta = const i0.VerificationMeta(
    'labelText',
  );
  @override
  late final i0.GeneratedColumn<String> labelText = i0.GeneratedColumn<String>(
    'label_text',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _cameraTextMeta = const i0.VerificationMeta(
    'cameraText',
  );
  @override
  late final i0.GeneratedColumn<String> cameraText = i0.GeneratedColumn<String>(
    'camera_text',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _monthDayMeta = const i0.VerificationMeta(
    'monthDay',
  );
  @override
  late final i0.GeneratedColumn<String> monthDay = i0.GeneratedColumn<String>(
    'month_day',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  @override
  List<i0.GeneratedColumn> get $columns => [
    checksum,
    type,
    name,
    nameNormalized,
    localId,
    remoteKey,
    thumbKey,
    livePhotoKey,
    faceSidecarKey,
    width,
    height,
    durationMs,
    orientation,
    sortTimeUtcMs,
    addedAtUtcMs,
    fileModifiedUtcMs,
    latitude,
    longitude,
    hasLocation,
    placeCity,
    placeState,
    placeCountry,
    cameraMake,
    cameraModel,
    lens,
    iso,
    fNumber,
    exposureTime,
    focalLength,
    fileSizeBytes,
    mimeType,
    isFavorite,
    visibility,
    backupState,
    backedUpAtUtcMs,
    backupAttempts,
    backupError,
    faceScannedAtMs,
    ocrScannedAtMs,
    labelScannedAtMs,
    labelModel,
    labelFailures,
    ocrText,
    labelText,
    cameraText,
    monthDay,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'gallery_asset';
  @override
  i0.VerificationContext validateIntegrity(
    i0.Insertable<i1.GalleryAssetEntityData> instance, {
    bool isInserting = false,
  }) {
    final context = i0.VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('checksum')) {
      context.handle(
        _checksumMeta,
        checksum.isAcceptableOrUnknown(data['checksum']!, _checksumMeta),
      );
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    }
    if (data.containsKey('name_normalized')) {
      context.handle(
        _nameNormalizedMeta,
        nameNormalized.isAcceptableOrUnknown(
          data['name_normalized']!,
          _nameNormalizedMeta,
        ),
      );
    }
    if (data.containsKey('local_id')) {
      context.handle(
        _localIdMeta,
        localId.isAcceptableOrUnknown(data['local_id']!, _localIdMeta),
      );
    }
    if (data.containsKey('remote_key')) {
      context.handle(
        _remoteKeyMeta,
        remoteKey.isAcceptableOrUnknown(data['remote_key']!, _remoteKeyMeta),
      );
    }
    if (data.containsKey('thumb_key')) {
      context.handle(
        _thumbKeyMeta,
        thumbKey.isAcceptableOrUnknown(data['thumb_key']!, _thumbKeyMeta),
      );
    }
    if (data.containsKey('live_photo_key')) {
      context.handle(
        _livePhotoKeyMeta,
        livePhotoKey.isAcceptableOrUnknown(
          data['live_photo_key']!,
          _livePhotoKeyMeta,
        ),
      );
    }
    if (data.containsKey('face_sidecar_key')) {
      context.handle(
        _faceSidecarKeyMeta,
        faceSidecarKey.isAcceptableOrUnknown(
          data['face_sidecar_key']!,
          _faceSidecarKeyMeta,
        ),
      );
    }
    if (data.containsKey('width')) {
      context.handle(
        _widthMeta,
        width.isAcceptableOrUnknown(data['width']!, _widthMeta),
      );
    }
    if (data.containsKey('height')) {
      context.handle(
        _heightMeta,
        height.isAcceptableOrUnknown(data['height']!, _heightMeta),
      );
    }
    if (data.containsKey('duration_ms')) {
      context.handle(
        _durationMsMeta,
        durationMs.isAcceptableOrUnknown(data['duration_ms']!, _durationMsMeta),
      );
    }
    if (data.containsKey('orientation')) {
      context.handle(
        _orientationMeta,
        orientation.isAcceptableOrUnknown(
          data['orientation']!,
          _orientationMeta,
        ),
      );
    }
    if (data.containsKey('sort_time_utc_ms')) {
      context.handle(
        _sortTimeUtcMsMeta,
        sortTimeUtcMs.isAcceptableOrUnknown(
          data['sort_time_utc_ms']!,
          _sortTimeUtcMsMeta,
        ),
      );
    }
    if (data.containsKey('added_at_utc_ms')) {
      context.handle(
        _addedAtUtcMsMeta,
        addedAtUtcMs.isAcceptableOrUnknown(
          data['added_at_utc_ms']!,
          _addedAtUtcMsMeta,
        ),
      );
    }
    if (data.containsKey('file_modified_utc_ms')) {
      context.handle(
        _fileModifiedUtcMsMeta,
        fileModifiedUtcMs.isAcceptableOrUnknown(
          data['file_modified_utc_ms']!,
          _fileModifiedUtcMsMeta,
        ),
      );
    }
    if (data.containsKey('latitude')) {
      context.handle(
        _latitudeMeta,
        latitude.isAcceptableOrUnknown(data['latitude']!, _latitudeMeta),
      );
    }
    if (data.containsKey('longitude')) {
      context.handle(
        _longitudeMeta,
        longitude.isAcceptableOrUnknown(data['longitude']!, _longitudeMeta),
      );
    }
    if (data.containsKey('has_location')) {
      context.handle(
        _hasLocationMeta,
        hasLocation.isAcceptableOrUnknown(
          data['has_location']!,
          _hasLocationMeta,
        ),
      );
    }
    if (data.containsKey('place_city')) {
      context.handle(
        _placeCityMeta,
        placeCity.isAcceptableOrUnknown(data['place_city']!, _placeCityMeta),
      );
    }
    if (data.containsKey('place_state')) {
      context.handle(
        _placeStateMeta,
        placeState.isAcceptableOrUnknown(data['place_state']!, _placeStateMeta),
      );
    }
    if (data.containsKey('place_country')) {
      context.handle(
        _placeCountryMeta,
        placeCountry.isAcceptableOrUnknown(
          data['place_country']!,
          _placeCountryMeta,
        ),
      );
    }
    if (data.containsKey('camera_make')) {
      context.handle(
        _cameraMakeMeta,
        cameraMake.isAcceptableOrUnknown(data['camera_make']!, _cameraMakeMeta),
      );
    }
    if (data.containsKey('camera_model')) {
      context.handle(
        _cameraModelMeta,
        cameraModel.isAcceptableOrUnknown(
          data['camera_model']!,
          _cameraModelMeta,
        ),
      );
    }
    if (data.containsKey('lens')) {
      context.handle(
        _lensMeta,
        lens.isAcceptableOrUnknown(data['lens']!, _lensMeta),
      );
    }
    if (data.containsKey('iso')) {
      context.handle(
        _isoMeta,
        iso.isAcceptableOrUnknown(data['iso']!, _isoMeta),
      );
    }
    if (data.containsKey('f_number')) {
      context.handle(
        _fNumberMeta,
        fNumber.isAcceptableOrUnknown(data['f_number']!, _fNumberMeta),
      );
    }
    if (data.containsKey('exposure_time')) {
      context.handle(
        _exposureTimeMeta,
        exposureTime.isAcceptableOrUnknown(
          data['exposure_time']!,
          _exposureTimeMeta,
        ),
      );
    }
    if (data.containsKey('focal_length')) {
      context.handle(
        _focalLengthMeta,
        focalLength.isAcceptableOrUnknown(
          data['focal_length']!,
          _focalLengthMeta,
        ),
      );
    }
    if (data.containsKey('file_size_bytes')) {
      context.handle(
        _fileSizeBytesMeta,
        fileSizeBytes.isAcceptableOrUnknown(
          data['file_size_bytes']!,
          _fileSizeBytesMeta,
        ),
      );
    }
    if (data.containsKey('mime_type')) {
      context.handle(
        _mimeTypeMeta,
        mimeType.isAcceptableOrUnknown(data['mime_type']!, _mimeTypeMeta),
      );
    }
    if (data.containsKey('is_favorite')) {
      context.handle(
        _isFavoriteMeta,
        isFavorite.isAcceptableOrUnknown(data['is_favorite']!, _isFavoriteMeta),
      );
    }
    if (data.containsKey('backup_state')) {
      context.handle(
        _backupStateMeta,
        backupState.isAcceptableOrUnknown(
          data['backup_state']!,
          _backupStateMeta,
        ),
      );
    }
    if (data.containsKey('backed_up_at_utc_ms')) {
      context.handle(
        _backedUpAtUtcMsMeta,
        backedUpAtUtcMs.isAcceptableOrUnknown(
          data['backed_up_at_utc_ms']!,
          _backedUpAtUtcMsMeta,
        ),
      );
    }
    if (data.containsKey('backup_attempts')) {
      context.handle(
        _backupAttemptsMeta,
        backupAttempts.isAcceptableOrUnknown(
          data['backup_attempts']!,
          _backupAttemptsMeta,
        ),
      );
    }
    if (data.containsKey('backup_error')) {
      context.handle(
        _backupErrorMeta,
        backupError.isAcceptableOrUnknown(
          data['backup_error']!,
          _backupErrorMeta,
        ),
      );
    }
    if (data.containsKey('face_scanned_at_ms')) {
      context.handle(
        _faceScannedAtMsMeta,
        faceScannedAtMs.isAcceptableOrUnknown(
          data['face_scanned_at_ms']!,
          _faceScannedAtMsMeta,
        ),
      );
    }
    if (data.containsKey('ocr_scanned_at_ms')) {
      context.handle(
        _ocrScannedAtMsMeta,
        ocrScannedAtMs.isAcceptableOrUnknown(
          data['ocr_scanned_at_ms']!,
          _ocrScannedAtMsMeta,
        ),
      );
    }
    if (data.containsKey('label_scanned_at_ms')) {
      context.handle(
        _labelScannedAtMsMeta,
        labelScannedAtMs.isAcceptableOrUnknown(
          data['label_scanned_at_ms']!,
          _labelScannedAtMsMeta,
        ),
      );
    }
    if (data.containsKey('label_model')) {
      context.handle(
        _labelModelMeta,
        labelModel.isAcceptableOrUnknown(data['label_model']!, _labelModelMeta),
      );
    }
    if (data.containsKey('label_failures')) {
      context.handle(
        _labelFailuresMeta,
        labelFailures.isAcceptableOrUnknown(
          data['label_failures']!,
          _labelFailuresMeta,
        ),
      );
    }
    if (data.containsKey('ocr_text')) {
      context.handle(
        _ocrTextMeta,
        ocrText.isAcceptableOrUnknown(data['ocr_text']!, _ocrTextMeta),
      );
    }
    if (data.containsKey('label_text')) {
      context.handle(
        _labelTextMeta,
        labelText.isAcceptableOrUnknown(data['label_text']!, _labelTextMeta),
      );
    }
    if (data.containsKey('camera_text')) {
      context.handle(
        _cameraTextMeta,
        cameraText.isAcceptableOrUnknown(data['camera_text']!, _cameraTextMeta),
      );
    }
    if (data.containsKey('month_day')) {
      context.handle(
        _monthDayMeta,
        monthDay.isAcceptableOrUnknown(data['month_day']!, _monthDayMeta),
      );
    }
    return context;
  }

  @override
  Set<i0.GeneratedColumn> get $primaryKey => {checksum};
  @override
  i1.GalleryAssetEntityData map(
    Map<String, dynamic> data, {
    String? tablePrefix,
  }) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return i1.GalleryAssetEntityData(
      checksum: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}checksum'],
      )!,
      type: i1.$GalleryAssetEntityTable.$convertertype.fromSql(
        attachedDatabase.typeMapping.read(
          i0.DriftSqlType.int,
          data['${effectivePrefix}type'],
        )!,
      ),
      name: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      nameNormalized: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}name_normalized'],
      )!,
      localId: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}local_id'],
      )!,
      remoteKey: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}remote_key'],
      )!,
      thumbKey: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}thumb_key'],
      )!,
      livePhotoKey: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}live_photo_key'],
      )!,
      faceSidecarKey: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}face_sidecar_key'],
      )!,
      width: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}width'],
      )!,
      height: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}height'],
      )!,
      durationMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}duration_ms'],
      )!,
      orientation: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}orientation'],
      )!,
      sortTimeUtcMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}sort_time_utc_ms'],
      )!,
      addedAtUtcMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}added_at_utc_ms'],
      )!,
      fileModifiedUtcMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}file_modified_utc_ms'],
      )!,
      latitude: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}latitude'],
      )!,
      longitude: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}longitude'],
      )!,
      hasLocation: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.bool,
        data['${effectivePrefix}has_location'],
      )!,
      placeCity: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}place_city'],
      )!,
      placeState: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}place_state'],
      )!,
      placeCountry: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}place_country'],
      )!,
      cameraMake: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}camera_make'],
      )!,
      cameraModel: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}camera_model'],
      )!,
      lens: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}lens'],
      )!,
      iso: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}iso'],
      )!,
      fNumber: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}f_number'],
      )!,
      exposureTime: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}exposure_time'],
      )!,
      focalLength: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}focal_length'],
      )!,
      fileSizeBytes: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}file_size_bytes'],
      )!,
      mimeType: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}mime_type'],
      )!,
      isFavorite: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.bool,
        data['${effectivePrefix}is_favorite'],
      )!,
      visibility: i1.$GalleryAssetEntityTable.$convertervisibility.fromSql(
        attachedDatabase.typeMapping.read(
          i0.DriftSqlType.int,
          data['${effectivePrefix}visibility'],
        )!,
      ),
      backupState: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}backup_state'],
      )!,
      backedUpAtUtcMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}backed_up_at_utc_ms'],
      )!,
      backupAttempts: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}backup_attempts'],
      )!,
      backupError: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}backup_error'],
      )!,
      faceScannedAtMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}face_scanned_at_ms'],
      )!,
      ocrScannedAtMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}ocr_scanned_at_ms'],
      )!,
      labelScannedAtMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}label_scanned_at_ms'],
      )!,
      labelModel: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}label_model'],
      )!,
      labelFailures: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}label_failures'],
      )!,
      ocrText: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}ocr_text'],
      )!,
      labelText: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}label_text'],
      )!,
      cameraText: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}camera_text'],
      )!,
      monthDay: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}month_day'],
      )!,
    );
  }

  @override
  $GalleryAssetEntityTable createAlias(String alias) {
    return $GalleryAssetEntityTable(attachedDatabase, alias);
  }

  static i0.JsonTypeConverter2<i2.AssetType, int, int> $convertertype =
      const i0.EnumIndexConverter<i2.AssetType>(i2.AssetType.values);
  static i0.JsonTypeConverter2<i2.AssetVisibility, int, int>
  $convertervisibility = const i0.EnumIndexConverter<i2.AssetVisibility>(
    i2.AssetVisibility.values,
  );
}

class GalleryAssetEntityData extends i0.DataClass
    implements i0.Insertable<i1.GalleryAssetEntityData> {
  final String checksum;
  final i2.AssetType type;
  final String name;
  final String nameNormalized;
  final String localId;
  final String remoteKey;
  final String thumbKey;
  final String livePhotoKey;
  final String faceSidecarKey;
  final int width;
  final int height;
  final int durationMs;
  final int orientation;
  final int sortTimeUtcMs;
  final int addedAtUtcMs;
  final int fileModifiedUtcMs;
  final double latitude;
  final double longitude;
  final bool hasLocation;
  final String placeCity;
  final String placeState;
  final String placeCountry;
  final String cameraMake;
  final String cameraModel;
  final String lens;
  final int iso;
  final double fNumber;
  final String exposureTime;
  final double focalLength;
  final int fileSizeBytes;
  final String mimeType;
  final bool isFavorite;
  final i2.AssetVisibility visibility;
  final int backupState;
  final int backedUpAtUtcMs;
  final int backupAttempts;
  final String backupError;
  final int faceScannedAtMs;
  final int ocrScannedAtMs;
  final int labelScannedAtMs;
  final String labelModel;
  final int labelFailures;
  final String ocrText;
  final String labelText;
  final String cameraText;
  final String monthDay;
  const GalleryAssetEntityData({
    required this.checksum,
    required this.type,
    required this.name,
    required this.nameNormalized,
    required this.localId,
    required this.remoteKey,
    required this.thumbKey,
    required this.livePhotoKey,
    required this.faceSidecarKey,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.orientation,
    required this.sortTimeUtcMs,
    required this.addedAtUtcMs,
    required this.fileModifiedUtcMs,
    required this.latitude,
    required this.longitude,
    required this.hasLocation,
    required this.placeCity,
    required this.placeState,
    required this.placeCountry,
    required this.cameraMake,
    required this.cameraModel,
    required this.lens,
    required this.iso,
    required this.fNumber,
    required this.exposureTime,
    required this.focalLength,
    required this.fileSizeBytes,
    required this.mimeType,
    required this.isFavorite,
    required this.visibility,
    required this.backupState,
    required this.backedUpAtUtcMs,
    required this.backupAttempts,
    required this.backupError,
    required this.faceScannedAtMs,
    required this.ocrScannedAtMs,
    required this.labelScannedAtMs,
    required this.labelModel,
    required this.labelFailures,
    required this.ocrText,
    required this.labelText,
    required this.cameraText,
    required this.monthDay,
  });
  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    map['checksum'] = i0.Variable<String>(checksum);
    {
      map['type'] = i0.Variable<int>(
        i1.$GalleryAssetEntityTable.$convertertype.toSql(type),
      );
    }
    map['name'] = i0.Variable<String>(name);
    map['name_normalized'] = i0.Variable<String>(nameNormalized);
    map['local_id'] = i0.Variable<String>(localId);
    map['remote_key'] = i0.Variable<String>(remoteKey);
    map['thumb_key'] = i0.Variable<String>(thumbKey);
    map['live_photo_key'] = i0.Variable<String>(livePhotoKey);
    map['face_sidecar_key'] = i0.Variable<String>(faceSidecarKey);
    map['width'] = i0.Variable<int>(width);
    map['height'] = i0.Variable<int>(height);
    map['duration_ms'] = i0.Variable<int>(durationMs);
    map['orientation'] = i0.Variable<int>(orientation);
    map['sort_time_utc_ms'] = i0.Variable<int>(sortTimeUtcMs);
    map['added_at_utc_ms'] = i0.Variable<int>(addedAtUtcMs);
    map['file_modified_utc_ms'] = i0.Variable<int>(fileModifiedUtcMs);
    map['latitude'] = i0.Variable<double>(latitude);
    map['longitude'] = i0.Variable<double>(longitude);
    map['has_location'] = i0.Variable<bool>(hasLocation);
    map['place_city'] = i0.Variable<String>(placeCity);
    map['place_state'] = i0.Variable<String>(placeState);
    map['place_country'] = i0.Variable<String>(placeCountry);
    map['camera_make'] = i0.Variable<String>(cameraMake);
    map['camera_model'] = i0.Variable<String>(cameraModel);
    map['lens'] = i0.Variable<String>(lens);
    map['iso'] = i0.Variable<int>(iso);
    map['f_number'] = i0.Variable<double>(fNumber);
    map['exposure_time'] = i0.Variable<String>(exposureTime);
    map['focal_length'] = i0.Variable<double>(focalLength);
    map['file_size_bytes'] = i0.Variable<int>(fileSizeBytes);
    map['mime_type'] = i0.Variable<String>(mimeType);
    map['is_favorite'] = i0.Variable<bool>(isFavorite);
    {
      map['visibility'] = i0.Variable<int>(
        i1.$GalleryAssetEntityTable.$convertervisibility.toSql(visibility),
      );
    }
    map['backup_state'] = i0.Variable<int>(backupState);
    map['backed_up_at_utc_ms'] = i0.Variable<int>(backedUpAtUtcMs);
    map['backup_attempts'] = i0.Variable<int>(backupAttempts);
    map['backup_error'] = i0.Variable<String>(backupError);
    map['face_scanned_at_ms'] = i0.Variable<int>(faceScannedAtMs);
    map['ocr_scanned_at_ms'] = i0.Variable<int>(ocrScannedAtMs);
    map['label_scanned_at_ms'] = i0.Variable<int>(labelScannedAtMs);
    map['label_model'] = i0.Variable<String>(labelModel);
    map['label_failures'] = i0.Variable<int>(labelFailures);
    map['ocr_text'] = i0.Variable<String>(ocrText);
    map['label_text'] = i0.Variable<String>(labelText);
    map['camera_text'] = i0.Variable<String>(cameraText);
    map['month_day'] = i0.Variable<String>(monthDay);
    return map;
  }

  factory GalleryAssetEntityData.fromJson(
    Map<String, dynamic> json, {
    i0.ValueSerializer? serializer,
  }) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return GalleryAssetEntityData(
      checksum: serializer.fromJson<String>(json['checksum']),
      type: i1.$GalleryAssetEntityTable.$convertertype.fromJson(
        serializer.fromJson<int>(json['type']),
      ),
      name: serializer.fromJson<String>(json['name']),
      nameNormalized: serializer.fromJson<String>(json['nameNormalized']),
      localId: serializer.fromJson<String>(json['localId']),
      remoteKey: serializer.fromJson<String>(json['remoteKey']),
      thumbKey: serializer.fromJson<String>(json['thumbKey']),
      livePhotoKey: serializer.fromJson<String>(json['livePhotoKey']),
      faceSidecarKey: serializer.fromJson<String>(json['faceSidecarKey']),
      width: serializer.fromJson<int>(json['width']),
      height: serializer.fromJson<int>(json['height']),
      durationMs: serializer.fromJson<int>(json['durationMs']),
      orientation: serializer.fromJson<int>(json['orientation']),
      sortTimeUtcMs: serializer.fromJson<int>(json['sortTimeUtcMs']),
      addedAtUtcMs: serializer.fromJson<int>(json['addedAtUtcMs']),
      fileModifiedUtcMs: serializer.fromJson<int>(json['fileModifiedUtcMs']),
      latitude: serializer.fromJson<double>(json['latitude']),
      longitude: serializer.fromJson<double>(json['longitude']),
      hasLocation: serializer.fromJson<bool>(json['hasLocation']),
      placeCity: serializer.fromJson<String>(json['placeCity']),
      placeState: serializer.fromJson<String>(json['placeState']),
      placeCountry: serializer.fromJson<String>(json['placeCountry']),
      cameraMake: serializer.fromJson<String>(json['cameraMake']),
      cameraModel: serializer.fromJson<String>(json['cameraModel']),
      lens: serializer.fromJson<String>(json['lens']),
      iso: serializer.fromJson<int>(json['iso']),
      fNumber: serializer.fromJson<double>(json['fNumber']),
      exposureTime: serializer.fromJson<String>(json['exposureTime']),
      focalLength: serializer.fromJson<double>(json['focalLength']),
      fileSizeBytes: serializer.fromJson<int>(json['fileSizeBytes']),
      mimeType: serializer.fromJson<String>(json['mimeType']),
      isFavorite: serializer.fromJson<bool>(json['isFavorite']),
      visibility: i1.$GalleryAssetEntityTable.$convertervisibility.fromJson(
        serializer.fromJson<int>(json['visibility']),
      ),
      backupState: serializer.fromJson<int>(json['backupState']),
      backedUpAtUtcMs: serializer.fromJson<int>(json['backedUpAtUtcMs']),
      backupAttempts: serializer.fromJson<int>(json['backupAttempts']),
      backupError: serializer.fromJson<String>(json['backupError']),
      faceScannedAtMs: serializer.fromJson<int>(json['faceScannedAtMs']),
      ocrScannedAtMs: serializer.fromJson<int>(json['ocrScannedAtMs']),
      labelScannedAtMs: serializer.fromJson<int>(json['labelScannedAtMs']),
      labelModel: serializer.fromJson<String>(json['labelModel']),
      labelFailures: serializer.fromJson<int>(json['labelFailures']),
      ocrText: serializer.fromJson<String>(json['ocrText']),
      labelText: serializer.fromJson<String>(json['labelText']),
      cameraText: serializer.fromJson<String>(json['cameraText']),
      monthDay: serializer.fromJson<String>(json['monthDay']),
    );
  }
  @override
  Map<String, dynamic> toJson({i0.ValueSerializer? serializer}) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'checksum': serializer.toJson<String>(checksum),
      'type': serializer.toJson<int>(
        i1.$GalleryAssetEntityTable.$convertertype.toJson(type),
      ),
      'name': serializer.toJson<String>(name),
      'nameNormalized': serializer.toJson<String>(nameNormalized),
      'localId': serializer.toJson<String>(localId),
      'remoteKey': serializer.toJson<String>(remoteKey),
      'thumbKey': serializer.toJson<String>(thumbKey),
      'livePhotoKey': serializer.toJson<String>(livePhotoKey),
      'faceSidecarKey': serializer.toJson<String>(faceSidecarKey),
      'width': serializer.toJson<int>(width),
      'height': serializer.toJson<int>(height),
      'durationMs': serializer.toJson<int>(durationMs),
      'orientation': serializer.toJson<int>(orientation),
      'sortTimeUtcMs': serializer.toJson<int>(sortTimeUtcMs),
      'addedAtUtcMs': serializer.toJson<int>(addedAtUtcMs),
      'fileModifiedUtcMs': serializer.toJson<int>(fileModifiedUtcMs),
      'latitude': serializer.toJson<double>(latitude),
      'longitude': serializer.toJson<double>(longitude),
      'hasLocation': serializer.toJson<bool>(hasLocation),
      'placeCity': serializer.toJson<String>(placeCity),
      'placeState': serializer.toJson<String>(placeState),
      'placeCountry': serializer.toJson<String>(placeCountry),
      'cameraMake': serializer.toJson<String>(cameraMake),
      'cameraModel': serializer.toJson<String>(cameraModel),
      'lens': serializer.toJson<String>(lens),
      'iso': serializer.toJson<int>(iso),
      'fNumber': serializer.toJson<double>(fNumber),
      'exposureTime': serializer.toJson<String>(exposureTime),
      'focalLength': serializer.toJson<double>(focalLength),
      'fileSizeBytes': serializer.toJson<int>(fileSizeBytes),
      'mimeType': serializer.toJson<String>(mimeType),
      'isFavorite': serializer.toJson<bool>(isFavorite),
      'visibility': serializer.toJson<int>(
        i1.$GalleryAssetEntityTable.$convertervisibility.toJson(visibility),
      ),
      'backupState': serializer.toJson<int>(backupState),
      'backedUpAtUtcMs': serializer.toJson<int>(backedUpAtUtcMs),
      'backupAttempts': serializer.toJson<int>(backupAttempts),
      'backupError': serializer.toJson<String>(backupError),
      'faceScannedAtMs': serializer.toJson<int>(faceScannedAtMs),
      'ocrScannedAtMs': serializer.toJson<int>(ocrScannedAtMs),
      'labelScannedAtMs': serializer.toJson<int>(labelScannedAtMs),
      'labelModel': serializer.toJson<String>(labelModel),
      'labelFailures': serializer.toJson<int>(labelFailures),
      'ocrText': serializer.toJson<String>(ocrText),
      'labelText': serializer.toJson<String>(labelText),
      'cameraText': serializer.toJson<String>(cameraText),
      'monthDay': serializer.toJson<String>(monthDay),
    };
  }

  i1.GalleryAssetEntityData copyWith({
    String? checksum,
    i2.AssetType? type,
    String? name,
    String? nameNormalized,
    String? localId,
    String? remoteKey,
    String? thumbKey,
    String? livePhotoKey,
    String? faceSidecarKey,
    int? width,
    int? height,
    int? durationMs,
    int? orientation,
    int? sortTimeUtcMs,
    int? addedAtUtcMs,
    int? fileModifiedUtcMs,
    double? latitude,
    double? longitude,
    bool? hasLocation,
    String? placeCity,
    String? placeState,
    String? placeCountry,
    String? cameraMake,
    String? cameraModel,
    String? lens,
    int? iso,
    double? fNumber,
    String? exposureTime,
    double? focalLength,
    int? fileSizeBytes,
    String? mimeType,
    bool? isFavorite,
    i2.AssetVisibility? visibility,
    int? backupState,
    int? backedUpAtUtcMs,
    int? backupAttempts,
    String? backupError,
    int? faceScannedAtMs,
    int? ocrScannedAtMs,
    int? labelScannedAtMs,
    String? labelModel,
    int? labelFailures,
    String? ocrText,
    String? labelText,
    String? cameraText,
    String? monthDay,
  }) => i1.GalleryAssetEntityData(
    checksum: checksum ?? this.checksum,
    type: type ?? this.type,
    name: name ?? this.name,
    nameNormalized: nameNormalized ?? this.nameNormalized,
    localId: localId ?? this.localId,
    remoteKey: remoteKey ?? this.remoteKey,
    thumbKey: thumbKey ?? this.thumbKey,
    livePhotoKey: livePhotoKey ?? this.livePhotoKey,
    faceSidecarKey: faceSidecarKey ?? this.faceSidecarKey,
    width: width ?? this.width,
    height: height ?? this.height,
    durationMs: durationMs ?? this.durationMs,
    orientation: orientation ?? this.orientation,
    sortTimeUtcMs: sortTimeUtcMs ?? this.sortTimeUtcMs,
    addedAtUtcMs: addedAtUtcMs ?? this.addedAtUtcMs,
    fileModifiedUtcMs: fileModifiedUtcMs ?? this.fileModifiedUtcMs,
    latitude: latitude ?? this.latitude,
    longitude: longitude ?? this.longitude,
    hasLocation: hasLocation ?? this.hasLocation,
    placeCity: placeCity ?? this.placeCity,
    placeState: placeState ?? this.placeState,
    placeCountry: placeCountry ?? this.placeCountry,
    cameraMake: cameraMake ?? this.cameraMake,
    cameraModel: cameraModel ?? this.cameraModel,
    lens: lens ?? this.lens,
    iso: iso ?? this.iso,
    fNumber: fNumber ?? this.fNumber,
    exposureTime: exposureTime ?? this.exposureTime,
    focalLength: focalLength ?? this.focalLength,
    fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
    mimeType: mimeType ?? this.mimeType,
    isFavorite: isFavorite ?? this.isFavorite,
    visibility: visibility ?? this.visibility,
    backupState: backupState ?? this.backupState,
    backedUpAtUtcMs: backedUpAtUtcMs ?? this.backedUpAtUtcMs,
    backupAttempts: backupAttempts ?? this.backupAttempts,
    backupError: backupError ?? this.backupError,
    faceScannedAtMs: faceScannedAtMs ?? this.faceScannedAtMs,
    ocrScannedAtMs: ocrScannedAtMs ?? this.ocrScannedAtMs,
    labelScannedAtMs: labelScannedAtMs ?? this.labelScannedAtMs,
    labelModel: labelModel ?? this.labelModel,
    labelFailures: labelFailures ?? this.labelFailures,
    ocrText: ocrText ?? this.ocrText,
    labelText: labelText ?? this.labelText,
    cameraText: cameraText ?? this.cameraText,
    monthDay: monthDay ?? this.monthDay,
  );
  GalleryAssetEntityData copyWithCompanion(
    i1.GalleryAssetEntityCompanion data,
  ) {
    return GalleryAssetEntityData(
      checksum: data.checksum.present ? data.checksum.value : this.checksum,
      type: data.type.present ? data.type.value : this.type,
      name: data.name.present ? data.name.value : this.name,
      nameNormalized: data.nameNormalized.present
          ? data.nameNormalized.value
          : this.nameNormalized,
      localId: data.localId.present ? data.localId.value : this.localId,
      remoteKey: data.remoteKey.present ? data.remoteKey.value : this.remoteKey,
      thumbKey: data.thumbKey.present ? data.thumbKey.value : this.thumbKey,
      livePhotoKey: data.livePhotoKey.present
          ? data.livePhotoKey.value
          : this.livePhotoKey,
      faceSidecarKey: data.faceSidecarKey.present
          ? data.faceSidecarKey.value
          : this.faceSidecarKey,
      width: data.width.present ? data.width.value : this.width,
      height: data.height.present ? data.height.value : this.height,
      durationMs: data.durationMs.present
          ? data.durationMs.value
          : this.durationMs,
      orientation: data.orientation.present
          ? data.orientation.value
          : this.orientation,
      sortTimeUtcMs: data.sortTimeUtcMs.present
          ? data.sortTimeUtcMs.value
          : this.sortTimeUtcMs,
      addedAtUtcMs: data.addedAtUtcMs.present
          ? data.addedAtUtcMs.value
          : this.addedAtUtcMs,
      fileModifiedUtcMs: data.fileModifiedUtcMs.present
          ? data.fileModifiedUtcMs.value
          : this.fileModifiedUtcMs,
      latitude: data.latitude.present ? data.latitude.value : this.latitude,
      longitude: data.longitude.present ? data.longitude.value : this.longitude,
      hasLocation: data.hasLocation.present
          ? data.hasLocation.value
          : this.hasLocation,
      placeCity: data.placeCity.present ? data.placeCity.value : this.placeCity,
      placeState: data.placeState.present
          ? data.placeState.value
          : this.placeState,
      placeCountry: data.placeCountry.present
          ? data.placeCountry.value
          : this.placeCountry,
      cameraMake: data.cameraMake.present
          ? data.cameraMake.value
          : this.cameraMake,
      cameraModel: data.cameraModel.present
          ? data.cameraModel.value
          : this.cameraModel,
      lens: data.lens.present ? data.lens.value : this.lens,
      iso: data.iso.present ? data.iso.value : this.iso,
      fNumber: data.fNumber.present ? data.fNumber.value : this.fNumber,
      exposureTime: data.exposureTime.present
          ? data.exposureTime.value
          : this.exposureTime,
      focalLength: data.focalLength.present
          ? data.focalLength.value
          : this.focalLength,
      fileSizeBytes: data.fileSizeBytes.present
          ? data.fileSizeBytes.value
          : this.fileSizeBytes,
      mimeType: data.mimeType.present ? data.mimeType.value : this.mimeType,
      isFavorite: data.isFavorite.present
          ? data.isFavorite.value
          : this.isFavorite,
      visibility: data.visibility.present
          ? data.visibility.value
          : this.visibility,
      backupState: data.backupState.present
          ? data.backupState.value
          : this.backupState,
      backedUpAtUtcMs: data.backedUpAtUtcMs.present
          ? data.backedUpAtUtcMs.value
          : this.backedUpAtUtcMs,
      backupAttempts: data.backupAttempts.present
          ? data.backupAttempts.value
          : this.backupAttempts,
      backupError: data.backupError.present
          ? data.backupError.value
          : this.backupError,
      faceScannedAtMs: data.faceScannedAtMs.present
          ? data.faceScannedAtMs.value
          : this.faceScannedAtMs,
      ocrScannedAtMs: data.ocrScannedAtMs.present
          ? data.ocrScannedAtMs.value
          : this.ocrScannedAtMs,
      labelScannedAtMs: data.labelScannedAtMs.present
          ? data.labelScannedAtMs.value
          : this.labelScannedAtMs,
      labelModel: data.labelModel.present
          ? data.labelModel.value
          : this.labelModel,
      labelFailures: data.labelFailures.present
          ? data.labelFailures.value
          : this.labelFailures,
      ocrText: data.ocrText.present ? data.ocrText.value : this.ocrText,
      labelText: data.labelText.present ? data.labelText.value : this.labelText,
      cameraText: data.cameraText.present
          ? data.cameraText.value
          : this.cameraText,
      monthDay: data.monthDay.present ? data.monthDay.value : this.monthDay,
    );
  }

  @override
  String toString() {
    return (StringBuffer('GalleryAssetEntityData(')
          ..write('checksum: $checksum, ')
          ..write('type: $type, ')
          ..write('name: $name, ')
          ..write('nameNormalized: $nameNormalized, ')
          ..write('localId: $localId, ')
          ..write('remoteKey: $remoteKey, ')
          ..write('thumbKey: $thumbKey, ')
          ..write('livePhotoKey: $livePhotoKey, ')
          ..write('faceSidecarKey: $faceSidecarKey, ')
          ..write('width: $width, ')
          ..write('height: $height, ')
          ..write('durationMs: $durationMs, ')
          ..write('orientation: $orientation, ')
          ..write('sortTimeUtcMs: $sortTimeUtcMs, ')
          ..write('addedAtUtcMs: $addedAtUtcMs, ')
          ..write('fileModifiedUtcMs: $fileModifiedUtcMs, ')
          ..write('latitude: $latitude, ')
          ..write('longitude: $longitude, ')
          ..write('hasLocation: $hasLocation, ')
          ..write('placeCity: $placeCity, ')
          ..write('placeState: $placeState, ')
          ..write('placeCountry: $placeCountry, ')
          ..write('cameraMake: $cameraMake, ')
          ..write('cameraModel: $cameraModel, ')
          ..write('lens: $lens, ')
          ..write('iso: $iso, ')
          ..write('fNumber: $fNumber, ')
          ..write('exposureTime: $exposureTime, ')
          ..write('focalLength: $focalLength, ')
          ..write('fileSizeBytes: $fileSizeBytes, ')
          ..write('mimeType: $mimeType, ')
          ..write('isFavorite: $isFavorite, ')
          ..write('visibility: $visibility, ')
          ..write('backupState: $backupState, ')
          ..write('backedUpAtUtcMs: $backedUpAtUtcMs, ')
          ..write('backupAttempts: $backupAttempts, ')
          ..write('backupError: $backupError, ')
          ..write('faceScannedAtMs: $faceScannedAtMs, ')
          ..write('ocrScannedAtMs: $ocrScannedAtMs, ')
          ..write('labelScannedAtMs: $labelScannedAtMs, ')
          ..write('labelModel: $labelModel, ')
          ..write('labelFailures: $labelFailures, ')
          ..write('ocrText: $ocrText, ')
          ..write('labelText: $labelText, ')
          ..write('cameraText: $cameraText, ')
          ..write('monthDay: $monthDay')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hashAll([
    checksum,
    type,
    name,
    nameNormalized,
    localId,
    remoteKey,
    thumbKey,
    livePhotoKey,
    faceSidecarKey,
    width,
    height,
    durationMs,
    orientation,
    sortTimeUtcMs,
    addedAtUtcMs,
    fileModifiedUtcMs,
    latitude,
    longitude,
    hasLocation,
    placeCity,
    placeState,
    placeCountry,
    cameraMake,
    cameraModel,
    lens,
    iso,
    fNumber,
    exposureTime,
    focalLength,
    fileSizeBytes,
    mimeType,
    isFavorite,
    visibility,
    backupState,
    backedUpAtUtcMs,
    backupAttempts,
    backupError,
    faceScannedAtMs,
    ocrScannedAtMs,
    labelScannedAtMs,
    labelModel,
    labelFailures,
    ocrText,
    labelText,
    cameraText,
    monthDay,
  ]);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is i1.GalleryAssetEntityData &&
          other.checksum == this.checksum &&
          other.type == this.type &&
          other.name == this.name &&
          other.nameNormalized == this.nameNormalized &&
          other.localId == this.localId &&
          other.remoteKey == this.remoteKey &&
          other.thumbKey == this.thumbKey &&
          other.livePhotoKey == this.livePhotoKey &&
          other.faceSidecarKey == this.faceSidecarKey &&
          other.width == this.width &&
          other.height == this.height &&
          other.durationMs == this.durationMs &&
          other.orientation == this.orientation &&
          other.sortTimeUtcMs == this.sortTimeUtcMs &&
          other.addedAtUtcMs == this.addedAtUtcMs &&
          other.fileModifiedUtcMs == this.fileModifiedUtcMs &&
          other.latitude == this.latitude &&
          other.longitude == this.longitude &&
          other.hasLocation == this.hasLocation &&
          other.placeCity == this.placeCity &&
          other.placeState == this.placeState &&
          other.placeCountry == this.placeCountry &&
          other.cameraMake == this.cameraMake &&
          other.cameraModel == this.cameraModel &&
          other.lens == this.lens &&
          other.iso == this.iso &&
          other.fNumber == this.fNumber &&
          other.exposureTime == this.exposureTime &&
          other.focalLength == this.focalLength &&
          other.fileSizeBytes == this.fileSizeBytes &&
          other.mimeType == this.mimeType &&
          other.isFavorite == this.isFavorite &&
          other.visibility == this.visibility &&
          other.backupState == this.backupState &&
          other.backedUpAtUtcMs == this.backedUpAtUtcMs &&
          other.backupAttempts == this.backupAttempts &&
          other.backupError == this.backupError &&
          other.faceScannedAtMs == this.faceScannedAtMs &&
          other.ocrScannedAtMs == this.ocrScannedAtMs &&
          other.labelScannedAtMs == this.labelScannedAtMs &&
          other.labelModel == this.labelModel &&
          other.labelFailures == this.labelFailures &&
          other.ocrText == this.ocrText &&
          other.labelText == this.labelText &&
          other.cameraText == this.cameraText &&
          other.monthDay == this.monthDay);
}

class GalleryAssetEntityCompanion
    extends i0.UpdateCompanion<i1.GalleryAssetEntityData> {
  final i0.Value<String> checksum;
  final i0.Value<i2.AssetType> type;
  final i0.Value<String> name;
  final i0.Value<String> nameNormalized;
  final i0.Value<String> localId;
  final i0.Value<String> remoteKey;
  final i0.Value<String> thumbKey;
  final i0.Value<String> livePhotoKey;
  final i0.Value<String> faceSidecarKey;
  final i0.Value<int> width;
  final i0.Value<int> height;
  final i0.Value<int> durationMs;
  final i0.Value<int> orientation;
  final i0.Value<int> sortTimeUtcMs;
  final i0.Value<int> addedAtUtcMs;
  final i0.Value<int> fileModifiedUtcMs;
  final i0.Value<double> latitude;
  final i0.Value<double> longitude;
  final i0.Value<bool> hasLocation;
  final i0.Value<String> placeCity;
  final i0.Value<String> placeState;
  final i0.Value<String> placeCountry;
  final i0.Value<String> cameraMake;
  final i0.Value<String> cameraModel;
  final i0.Value<String> lens;
  final i0.Value<int> iso;
  final i0.Value<double> fNumber;
  final i0.Value<String> exposureTime;
  final i0.Value<double> focalLength;
  final i0.Value<int> fileSizeBytes;
  final i0.Value<String> mimeType;
  final i0.Value<bool> isFavorite;
  final i0.Value<i2.AssetVisibility> visibility;
  final i0.Value<int> backupState;
  final i0.Value<int> backedUpAtUtcMs;
  final i0.Value<int> backupAttempts;
  final i0.Value<String> backupError;
  final i0.Value<int> faceScannedAtMs;
  final i0.Value<int> ocrScannedAtMs;
  final i0.Value<int> labelScannedAtMs;
  final i0.Value<String> labelModel;
  final i0.Value<int> labelFailures;
  final i0.Value<String> ocrText;
  final i0.Value<String> labelText;
  final i0.Value<String> cameraText;
  final i0.Value<String> monthDay;
  final i0.Value<int> rowid;
  const GalleryAssetEntityCompanion({
    this.checksum = const i0.Value.absent(),
    this.type = const i0.Value.absent(),
    this.name = const i0.Value.absent(),
    this.nameNormalized = const i0.Value.absent(),
    this.localId = const i0.Value.absent(),
    this.remoteKey = const i0.Value.absent(),
    this.thumbKey = const i0.Value.absent(),
    this.livePhotoKey = const i0.Value.absent(),
    this.faceSidecarKey = const i0.Value.absent(),
    this.width = const i0.Value.absent(),
    this.height = const i0.Value.absent(),
    this.durationMs = const i0.Value.absent(),
    this.orientation = const i0.Value.absent(),
    this.sortTimeUtcMs = const i0.Value.absent(),
    this.addedAtUtcMs = const i0.Value.absent(),
    this.fileModifiedUtcMs = const i0.Value.absent(),
    this.latitude = const i0.Value.absent(),
    this.longitude = const i0.Value.absent(),
    this.hasLocation = const i0.Value.absent(),
    this.placeCity = const i0.Value.absent(),
    this.placeState = const i0.Value.absent(),
    this.placeCountry = const i0.Value.absent(),
    this.cameraMake = const i0.Value.absent(),
    this.cameraModel = const i0.Value.absent(),
    this.lens = const i0.Value.absent(),
    this.iso = const i0.Value.absent(),
    this.fNumber = const i0.Value.absent(),
    this.exposureTime = const i0.Value.absent(),
    this.focalLength = const i0.Value.absent(),
    this.fileSizeBytes = const i0.Value.absent(),
    this.mimeType = const i0.Value.absent(),
    this.isFavorite = const i0.Value.absent(),
    this.visibility = const i0.Value.absent(),
    this.backupState = const i0.Value.absent(),
    this.backedUpAtUtcMs = const i0.Value.absent(),
    this.backupAttempts = const i0.Value.absent(),
    this.backupError = const i0.Value.absent(),
    this.faceScannedAtMs = const i0.Value.absent(),
    this.ocrScannedAtMs = const i0.Value.absent(),
    this.labelScannedAtMs = const i0.Value.absent(),
    this.labelModel = const i0.Value.absent(),
    this.labelFailures = const i0.Value.absent(),
    this.ocrText = const i0.Value.absent(),
    this.labelText = const i0.Value.absent(),
    this.cameraText = const i0.Value.absent(),
    this.monthDay = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  GalleryAssetEntityCompanion.insert({
    this.checksum = const i0.Value.absent(),
    this.type = const i0.Value.absent(),
    this.name = const i0.Value.absent(),
    this.nameNormalized = const i0.Value.absent(),
    this.localId = const i0.Value.absent(),
    this.remoteKey = const i0.Value.absent(),
    this.thumbKey = const i0.Value.absent(),
    this.livePhotoKey = const i0.Value.absent(),
    this.faceSidecarKey = const i0.Value.absent(),
    this.width = const i0.Value.absent(),
    this.height = const i0.Value.absent(),
    this.durationMs = const i0.Value.absent(),
    this.orientation = const i0.Value.absent(),
    this.sortTimeUtcMs = const i0.Value.absent(),
    this.addedAtUtcMs = const i0.Value.absent(),
    this.fileModifiedUtcMs = const i0.Value.absent(),
    this.latitude = const i0.Value.absent(),
    this.longitude = const i0.Value.absent(),
    this.hasLocation = const i0.Value.absent(),
    this.placeCity = const i0.Value.absent(),
    this.placeState = const i0.Value.absent(),
    this.placeCountry = const i0.Value.absent(),
    this.cameraMake = const i0.Value.absent(),
    this.cameraModel = const i0.Value.absent(),
    this.lens = const i0.Value.absent(),
    this.iso = const i0.Value.absent(),
    this.fNumber = const i0.Value.absent(),
    this.exposureTime = const i0.Value.absent(),
    this.focalLength = const i0.Value.absent(),
    this.fileSizeBytes = const i0.Value.absent(),
    this.mimeType = const i0.Value.absent(),
    this.isFavorite = const i0.Value.absent(),
    this.visibility = const i0.Value.absent(),
    this.backupState = const i0.Value.absent(),
    this.backedUpAtUtcMs = const i0.Value.absent(),
    this.backupAttempts = const i0.Value.absent(),
    this.backupError = const i0.Value.absent(),
    this.faceScannedAtMs = const i0.Value.absent(),
    this.ocrScannedAtMs = const i0.Value.absent(),
    this.labelScannedAtMs = const i0.Value.absent(),
    this.labelModel = const i0.Value.absent(),
    this.labelFailures = const i0.Value.absent(),
    this.ocrText = const i0.Value.absent(),
    this.labelText = const i0.Value.absent(),
    this.cameraText = const i0.Value.absent(),
    this.monthDay = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  static i0.Insertable<i1.GalleryAssetEntityData> custom({
    i0.Expression<String>? checksum,
    i0.Expression<int>? type,
    i0.Expression<String>? name,
    i0.Expression<String>? nameNormalized,
    i0.Expression<String>? localId,
    i0.Expression<String>? remoteKey,
    i0.Expression<String>? thumbKey,
    i0.Expression<String>? livePhotoKey,
    i0.Expression<String>? faceSidecarKey,
    i0.Expression<int>? width,
    i0.Expression<int>? height,
    i0.Expression<int>? durationMs,
    i0.Expression<int>? orientation,
    i0.Expression<int>? sortTimeUtcMs,
    i0.Expression<int>? addedAtUtcMs,
    i0.Expression<int>? fileModifiedUtcMs,
    i0.Expression<double>? latitude,
    i0.Expression<double>? longitude,
    i0.Expression<bool>? hasLocation,
    i0.Expression<String>? placeCity,
    i0.Expression<String>? placeState,
    i0.Expression<String>? placeCountry,
    i0.Expression<String>? cameraMake,
    i0.Expression<String>? cameraModel,
    i0.Expression<String>? lens,
    i0.Expression<int>? iso,
    i0.Expression<double>? fNumber,
    i0.Expression<String>? exposureTime,
    i0.Expression<double>? focalLength,
    i0.Expression<int>? fileSizeBytes,
    i0.Expression<String>? mimeType,
    i0.Expression<bool>? isFavorite,
    i0.Expression<int>? visibility,
    i0.Expression<int>? backupState,
    i0.Expression<int>? backedUpAtUtcMs,
    i0.Expression<int>? backupAttempts,
    i0.Expression<String>? backupError,
    i0.Expression<int>? faceScannedAtMs,
    i0.Expression<int>? ocrScannedAtMs,
    i0.Expression<int>? labelScannedAtMs,
    i0.Expression<String>? labelModel,
    i0.Expression<int>? labelFailures,
    i0.Expression<String>? ocrText,
    i0.Expression<String>? labelText,
    i0.Expression<String>? cameraText,
    i0.Expression<String>? monthDay,
    i0.Expression<int>? rowid,
  }) {
    return i0.RawValuesInsertable({
      if (checksum != null) 'checksum': checksum,
      if (type != null) 'type': type,
      if (name != null) 'name': name,
      if (nameNormalized != null) 'name_normalized': nameNormalized,
      if (localId != null) 'local_id': localId,
      if (remoteKey != null) 'remote_key': remoteKey,
      if (thumbKey != null) 'thumb_key': thumbKey,
      if (livePhotoKey != null) 'live_photo_key': livePhotoKey,
      if (faceSidecarKey != null) 'face_sidecar_key': faceSidecarKey,
      if (width != null) 'width': width,
      if (height != null) 'height': height,
      if (durationMs != null) 'duration_ms': durationMs,
      if (orientation != null) 'orientation': orientation,
      if (sortTimeUtcMs != null) 'sort_time_utc_ms': sortTimeUtcMs,
      if (addedAtUtcMs != null) 'added_at_utc_ms': addedAtUtcMs,
      if (fileModifiedUtcMs != null) 'file_modified_utc_ms': fileModifiedUtcMs,
      if (latitude != null) 'latitude': latitude,
      if (longitude != null) 'longitude': longitude,
      if (hasLocation != null) 'has_location': hasLocation,
      if (placeCity != null) 'place_city': placeCity,
      if (placeState != null) 'place_state': placeState,
      if (placeCountry != null) 'place_country': placeCountry,
      if (cameraMake != null) 'camera_make': cameraMake,
      if (cameraModel != null) 'camera_model': cameraModel,
      if (lens != null) 'lens': lens,
      if (iso != null) 'iso': iso,
      if (fNumber != null) 'f_number': fNumber,
      if (exposureTime != null) 'exposure_time': exposureTime,
      if (focalLength != null) 'focal_length': focalLength,
      if (fileSizeBytes != null) 'file_size_bytes': fileSizeBytes,
      if (mimeType != null) 'mime_type': mimeType,
      if (isFavorite != null) 'is_favorite': isFavorite,
      if (visibility != null) 'visibility': visibility,
      if (backupState != null) 'backup_state': backupState,
      if (backedUpAtUtcMs != null) 'backed_up_at_utc_ms': backedUpAtUtcMs,
      if (backupAttempts != null) 'backup_attempts': backupAttempts,
      if (backupError != null) 'backup_error': backupError,
      if (faceScannedAtMs != null) 'face_scanned_at_ms': faceScannedAtMs,
      if (ocrScannedAtMs != null) 'ocr_scanned_at_ms': ocrScannedAtMs,
      if (labelScannedAtMs != null) 'label_scanned_at_ms': labelScannedAtMs,
      if (labelModel != null) 'label_model': labelModel,
      if (labelFailures != null) 'label_failures': labelFailures,
      if (ocrText != null) 'ocr_text': ocrText,
      if (labelText != null) 'label_text': labelText,
      if (cameraText != null) 'camera_text': cameraText,
      if (monthDay != null) 'month_day': monthDay,
      if (rowid != null) 'rowid': rowid,
    });
  }

  i1.GalleryAssetEntityCompanion copyWith({
    i0.Value<String>? checksum,
    i0.Value<i2.AssetType>? type,
    i0.Value<String>? name,
    i0.Value<String>? nameNormalized,
    i0.Value<String>? localId,
    i0.Value<String>? remoteKey,
    i0.Value<String>? thumbKey,
    i0.Value<String>? livePhotoKey,
    i0.Value<String>? faceSidecarKey,
    i0.Value<int>? width,
    i0.Value<int>? height,
    i0.Value<int>? durationMs,
    i0.Value<int>? orientation,
    i0.Value<int>? sortTimeUtcMs,
    i0.Value<int>? addedAtUtcMs,
    i0.Value<int>? fileModifiedUtcMs,
    i0.Value<double>? latitude,
    i0.Value<double>? longitude,
    i0.Value<bool>? hasLocation,
    i0.Value<String>? placeCity,
    i0.Value<String>? placeState,
    i0.Value<String>? placeCountry,
    i0.Value<String>? cameraMake,
    i0.Value<String>? cameraModel,
    i0.Value<String>? lens,
    i0.Value<int>? iso,
    i0.Value<double>? fNumber,
    i0.Value<String>? exposureTime,
    i0.Value<double>? focalLength,
    i0.Value<int>? fileSizeBytes,
    i0.Value<String>? mimeType,
    i0.Value<bool>? isFavorite,
    i0.Value<i2.AssetVisibility>? visibility,
    i0.Value<int>? backupState,
    i0.Value<int>? backedUpAtUtcMs,
    i0.Value<int>? backupAttempts,
    i0.Value<String>? backupError,
    i0.Value<int>? faceScannedAtMs,
    i0.Value<int>? ocrScannedAtMs,
    i0.Value<int>? labelScannedAtMs,
    i0.Value<String>? labelModel,
    i0.Value<int>? labelFailures,
    i0.Value<String>? ocrText,
    i0.Value<String>? labelText,
    i0.Value<String>? cameraText,
    i0.Value<String>? monthDay,
    i0.Value<int>? rowid,
  }) {
    return i1.GalleryAssetEntityCompanion(
      checksum: checksum ?? this.checksum,
      type: type ?? this.type,
      name: name ?? this.name,
      nameNormalized: nameNormalized ?? this.nameNormalized,
      localId: localId ?? this.localId,
      remoteKey: remoteKey ?? this.remoteKey,
      thumbKey: thumbKey ?? this.thumbKey,
      livePhotoKey: livePhotoKey ?? this.livePhotoKey,
      faceSidecarKey: faceSidecarKey ?? this.faceSidecarKey,
      width: width ?? this.width,
      height: height ?? this.height,
      durationMs: durationMs ?? this.durationMs,
      orientation: orientation ?? this.orientation,
      sortTimeUtcMs: sortTimeUtcMs ?? this.sortTimeUtcMs,
      addedAtUtcMs: addedAtUtcMs ?? this.addedAtUtcMs,
      fileModifiedUtcMs: fileModifiedUtcMs ?? this.fileModifiedUtcMs,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      hasLocation: hasLocation ?? this.hasLocation,
      placeCity: placeCity ?? this.placeCity,
      placeState: placeState ?? this.placeState,
      placeCountry: placeCountry ?? this.placeCountry,
      cameraMake: cameraMake ?? this.cameraMake,
      cameraModel: cameraModel ?? this.cameraModel,
      lens: lens ?? this.lens,
      iso: iso ?? this.iso,
      fNumber: fNumber ?? this.fNumber,
      exposureTime: exposureTime ?? this.exposureTime,
      focalLength: focalLength ?? this.focalLength,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      mimeType: mimeType ?? this.mimeType,
      isFavorite: isFavorite ?? this.isFavorite,
      visibility: visibility ?? this.visibility,
      backupState: backupState ?? this.backupState,
      backedUpAtUtcMs: backedUpAtUtcMs ?? this.backedUpAtUtcMs,
      backupAttempts: backupAttempts ?? this.backupAttempts,
      backupError: backupError ?? this.backupError,
      faceScannedAtMs: faceScannedAtMs ?? this.faceScannedAtMs,
      ocrScannedAtMs: ocrScannedAtMs ?? this.ocrScannedAtMs,
      labelScannedAtMs: labelScannedAtMs ?? this.labelScannedAtMs,
      labelModel: labelModel ?? this.labelModel,
      labelFailures: labelFailures ?? this.labelFailures,
      ocrText: ocrText ?? this.ocrText,
      labelText: labelText ?? this.labelText,
      cameraText: cameraText ?? this.cameraText,
      monthDay: monthDay ?? this.monthDay,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    if (checksum.present) {
      map['checksum'] = i0.Variable<String>(checksum.value);
    }
    if (type.present) {
      map['type'] = i0.Variable<int>(
        i1.$GalleryAssetEntityTable.$convertertype.toSql(type.value),
      );
    }
    if (name.present) {
      map['name'] = i0.Variable<String>(name.value);
    }
    if (nameNormalized.present) {
      map['name_normalized'] = i0.Variable<String>(nameNormalized.value);
    }
    if (localId.present) {
      map['local_id'] = i0.Variable<String>(localId.value);
    }
    if (remoteKey.present) {
      map['remote_key'] = i0.Variable<String>(remoteKey.value);
    }
    if (thumbKey.present) {
      map['thumb_key'] = i0.Variable<String>(thumbKey.value);
    }
    if (livePhotoKey.present) {
      map['live_photo_key'] = i0.Variable<String>(livePhotoKey.value);
    }
    if (faceSidecarKey.present) {
      map['face_sidecar_key'] = i0.Variable<String>(faceSidecarKey.value);
    }
    if (width.present) {
      map['width'] = i0.Variable<int>(width.value);
    }
    if (height.present) {
      map['height'] = i0.Variable<int>(height.value);
    }
    if (durationMs.present) {
      map['duration_ms'] = i0.Variable<int>(durationMs.value);
    }
    if (orientation.present) {
      map['orientation'] = i0.Variable<int>(orientation.value);
    }
    if (sortTimeUtcMs.present) {
      map['sort_time_utc_ms'] = i0.Variable<int>(sortTimeUtcMs.value);
    }
    if (addedAtUtcMs.present) {
      map['added_at_utc_ms'] = i0.Variable<int>(addedAtUtcMs.value);
    }
    if (fileModifiedUtcMs.present) {
      map['file_modified_utc_ms'] = i0.Variable<int>(fileModifiedUtcMs.value);
    }
    if (latitude.present) {
      map['latitude'] = i0.Variable<double>(latitude.value);
    }
    if (longitude.present) {
      map['longitude'] = i0.Variable<double>(longitude.value);
    }
    if (hasLocation.present) {
      map['has_location'] = i0.Variable<bool>(hasLocation.value);
    }
    if (placeCity.present) {
      map['place_city'] = i0.Variable<String>(placeCity.value);
    }
    if (placeState.present) {
      map['place_state'] = i0.Variable<String>(placeState.value);
    }
    if (placeCountry.present) {
      map['place_country'] = i0.Variable<String>(placeCountry.value);
    }
    if (cameraMake.present) {
      map['camera_make'] = i0.Variable<String>(cameraMake.value);
    }
    if (cameraModel.present) {
      map['camera_model'] = i0.Variable<String>(cameraModel.value);
    }
    if (lens.present) {
      map['lens'] = i0.Variable<String>(lens.value);
    }
    if (iso.present) {
      map['iso'] = i0.Variable<int>(iso.value);
    }
    if (fNumber.present) {
      map['f_number'] = i0.Variable<double>(fNumber.value);
    }
    if (exposureTime.present) {
      map['exposure_time'] = i0.Variable<String>(exposureTime.value);
    }
    if (focalLength.present) {
      map['focal_length'] = i0.Variable<double>(focalLength.value);
    }
    if (fileSizeBytes.present) {
      map['file_size_bytes'] = i0.Variable<int>(fileSizeBytes.value);
    }
    if (mimeType.present) {
      map['mime_type'] = i0.Variable<String>(mimeType.value);
    }
    if (isFavorite.present) {
      map['is_favorite'] = i0.Variable<bool>(isFavorite.value);
    }
    if (visibility.present) {
      map['visibility'] = i0.Variable<int>(
        i1.$GalleryAssetEntityTable.$convertervisibility.toSql(
          visibility.value,
        ),
      );
    }
    if (backupState.present) {
      map['backup_state'] = i0.Variable<int>(backupState.value);
    }
    if (backedUpAtUtcMs.present) {
      map['backed_up_at_utc_ms'] = i0.Variable<int>(backedUpAtUtcMs.value);
    }
    if (backupAttempts.present) {
      map['backup_attempts'] = i0.Variable<int>(backupAttempts.value);
    }
    if (backupError.present) {
      map['backup_error'] = i0.Variable<String>(backupError.value);
    }
    if (faceScannedAtMs.present) {
      map['face_scanned_at_ms'] = i0.Variable<int>(faceScannedAtMs.value);
    }
    if (ocrScannedAtMs.present) {
      map['ocr_scanned_at_ms'] = i0.Variable<int>(ocrScannedAtMs.value);
    }
    if (labelScannedAtMs.present) {
      map['label_scanned_at_ms'] = i0.Variable<int>(labelScannedAtMs.value);
    }
    if (labelModel.present) {
      map['label_model'] = i0.Variable<String>(labelModel.value);
    }
    if (labelFailures.present) {
      map['label_failures'] = i0.Variable<int>(labelFailures.value);
    }
    if (ocrText.present) {
      map['ocr_text'] = i0.Variable<String>(ocrText.value);
    }
    if (labelText.present) {
      map['label_text'] = i0.Variable<String>(labelText.value);
    }
    if (cameraText.present) {
      map['camera_text'] = i0.Variable<String>(cameraText.value);
    }
    if (monthDay.present) {
      map['month_day'] = i0.Variable<String>(monthDay.value);
    }
    if (rowid.present) {
      map['rowid'] = i0.Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('GalleryAssetEntityCompanion(')
          ..write('checksum: $checksum, ')
          ..write('type: $type, ')
          ..write('name: $name, ')
          ..write('nameNormalized: $nameNormalized, ')
          ..write('localId: $localId, ')
          ..write('remoteKey: $remoteKey, ')
          ..write('thumbKey: $thumbKey, ')
          ..write('livePhotoKey: $livePhotoKey, ')
          ..write('faceSidecarKey: $faceSidecarKey, ')
          ..write('width: $width, ')
          ..write('height: $height, ')
          ..write('durationMs: $durationMs, ')
          ..write('orientation: $orientation, ')
          ..write('sortTimeUtcMs: $sortTimeUtcMs, ')
          ..write('addedAtUtcMs: $addedAtUtcMs, ')
          ..write('fileModifiedUtcMs: $fileModifiedUtcMs, ')
          ..write('latitude: $latitude, ')
          ..write('longitude: $longitude, ')
          ..write('hasLocation: $hasLocation, ')
          ..write('placeCity: $placeCity, ')
          ..write('placeState: $placeState, ')
          ..write('placeCountry: $placeCountry, ')
          ..write('cameraMake: $cameraMake, ')
          ..write('cameraModel: $cameraModel, ')
          ..write('lens: $lens, ')
          ..write('iso: $iso, ')
          ..write('fNumber: $fNumber, ')
          ..write('exposureTime: $exposureTime, ')
          ..write('focalLength: $focalLength, ')
          ..write('fileSizeBytes: $fileSizeBytes, ')
          ..write('mimeType: $mimeType, ')
          ..write('isFavorite: $isFavorite, ')
          ..write('visibility: $visibility, ')
          ..write('backupState: $backupState, ')
          ..write('backedUpAtUtcMs: $backedUpAtUtcMs, ')
          ..write('backupAttempts: $backupAttempts, ')
          ..write('backupError: $backupError, ')
          ..write('faceScannedAtMs: $faceScannedAtMs, ')
          ..write('ocrScannedAtMs: $ocrScannedAtMs, ')
          ..write('labelScannedAtMs: $labelScannedAtMs, ')
          ..write('labelModel: $labelModel, ')
          ..write('labelFailures: $labelFailures, ')
          ..write('ocrText: $ocrText, ')
          ..write('labelText: $labelText, ')
          ..write('cameraText: $cameraText, ')
          ..write('monthDay: $monthDay, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

i0.Index get idxAssetBackup => i0.Index(
  'idx_asset_backup',
  'CREATE INDEX IF NOT EXISTS idx_asset_backup ON gallery_asset (backup_state)',
);
i0.Index get idxAssetLabelScan => i0.Index(
  'idx_asset_label_scan',
  'CREATE INDEX IF NOT EXISTS idx_asset_label_scan ON gallery_asset (label_scanned_at_ms, label_failures)',
);
i0.Index get idxAssetLocal => i0.Index(
  'idx_asset_local',
  'CREATE INDEX IF NOT EXISTS idx_asset_local ON gallery_asset (local_id)',
);
i0.Index get idxAssetRemote => i0.Index(
  'idx_asset_remote',
  'CREATE INDEX IF NOT EXISTS idx_asset_remote ON gallery_asset (remote_key)',
);
i0.Index get idxAssetMonthDay => i0.Index(
  'idx_asset_month_day',
  'CREATE INDEX IF NOT EXISTS idx_asset_month_day ON gallery_asset (visibility, month_day)',
);

class $GalleryLabelEntityTable extends i3.GalleryLabelEntity
    with i0.TableInfo<$GalleryLabelEntityTable, i1.GalleryLabelEntityData> {
  @override
  final i0.GeneratedDatabase attachedDatabase;
  final String? _alias;
  $GalleryLabelEntityTable(this.attachedDatabase, [this._alias]);
  static const i0.VerificationMeta _checksumMeta = const i0.VerificationMeta(
    'checksum',
  );
  @override
  late final i0.GeneratedColumn<String> checksum = i0.GeneratedColumn<String>(
    'checksum',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: i0.GeneratedColumn.constraintIsAlways(
      'REFERENCES gallery_asset (checksum) ON DELETE CASCADE',
    ),
  );
  static const i0.VerificationMeta _labelMeta = const i0.VerificationMeta(
    'label',
  );
  @override
  late final i0.GeneratedColumn<String> label = i0.GeneratedColumn<String>(
    'label',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const i0.VerificationMeta _confidenceMeta = const i0.VerificationMeta(
    'confidence',
  );
  @override
  late final i0.GeneratedColumn<double> confidence = i0.GeneratedColumn<double>(
    'confidence',
    aliasedName,
    false,
    type: i0.DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0.0),
  );
  static const i0.VerificationMeta _boxXMeta = const i0.VerificationMeta(
    'boxX',
  );
  @override
  late final i0.GeneratedColumn<double> boxX = i0.GeneratedColumn<double>(
    'box_x',
    aliasedName,
    false,
    type: i0.DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0.0),
  );
  static const i0.VerificationMeta _boxYMeta = const i0.VerificationMeta(
    'boxY',
  );
  @override
  late final i0.GeneratedColumn<double> boxY = i0.GeneratedColumn<double>(
    'box_y',
    aliasedName,
    false,
    type: i0.DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0.0),
  );
  static const i0.VerificationMeta _boxWidthMeta = const i0.VerificationMeta(
    'boxWidth',
  );
  @override
  late final i0.GeneratedColumn<double> boxWidth = i0.GeneratedColumn<double>(
    'box_width',
    aliasedName,
    false,
    type: i0.DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0.0),
  );
  static const i0.VerificationMeta _boxHeightMeta = const i0.VerificationMeta(
    'boxHeight',
  );
  @override
  late final i0.GeneratedColumn<double> boxHeight = i0.GeneratedColumn<double>(
    'box_height',
    aliasedName,
    false,
    type: i0.DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0.0),
  );
  @override
  List<i0.GeneratedColumn> get $columns => [
    checksum,
    label,
    confidence,
    boxX,
    boxY,
    boxWidth,
    boxHeight,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'gallery_label';
  @override
  i0.VerificationContext validateIntegrity(
    i0.Insertable<i1.GalleryLabelEntityData> instance, {
    bool isInserting = false,
  }) {
    final context = i0.VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('checksum')) {
      context.handle(
        _checksumMeta,
        checksum.isAcceptableOrUnknown(data['checksum']!, _checksumMeta),
      );
    } else if (isInserting) {
      context.missing(_checksumMeta);
    }
    if (data.containsKey('label')) {
      context.handle(
        _labelMeta,
        label.isAcceptableOrUnknown(data['label']!, _labelMeta),
      );
    } else if (isInserting) {
      context.missing(_labelMeta);
    }
    if (data.containsKey('confidence')) {
      context.handle(
        _confidenceMeta,
        confidence.isAcceptableOrUnknown(data['confidence']!, _confidenceMeta),
      );
    }
    if (data.containsKey('box_x')) {
      context.handle(
        _boxXMeta,
        boxX.isAcceptableOrUnknown(data['box_x']!, _boxXMeta),
      );
    }
    if (data.containsKey('box_y')) {
      context.handle(
        _boxYMeta,
        boxY.isAcceptableOrUnknown(data['box_y']!, _boxYMeta),
      );
    }
    if (data.containsKey('box_width')) {
      context.handle(
        _boxWidthMeta,
        boxWidth.isAcceptableOrUnknown(data['box_width']!, _boxWidthMeta),
      );
    }
    if (data.containsKey('box_height')) {
      context.handle(
        _boxHeightMeta,
        boxHeight.isAcceptableOrUnknown(data['box_height']!, _boxHeightMeta),
      );
    }
    return context;
  }

  @override
  Set<i0.GeneratedColumn> get $primaryKey => {checksum, label};
  @override
  i1.GalleryLabelEntityData map(
    Map<String, dynamic> data, {
    String? tablePrefix,
  }) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return i1.GalleryLabelEntityData(
      checksum: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}checksum'],
      )!,
      label: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}label'],
      )!,
      confidence: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}confidence'],
      )!,
      boxX: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}box_x'],
      )!,
      boxY: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}box_y'],
      )!,
      boxWidth: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}box_width'],
      )!,
      boxHeight: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.double,
        data['${effectivePrefix}box_height'],
      )!,
    );
  }

  @override
  $GalleryLabelEntityTable createAlias(String alias) {
    return $GalleryLabelEntityTable(attachedDatabase, alias);
  }
}

class GalleryLabelEntityData extends i0.DataClass
    implements i0.Insertable<i1.GalleryLabelEntityData> {
  final String checksum;
  final String label;
  final double confidence;
  final double boxX;
  final double boxY;
  final double boxWidth;
  final double boxHeight;
  const GalleryLabelEntityData({
    required this.checksum,
    required this.label,
    required this.confidence,
    required this.boxX,
    required this.boxY,
    required this.boxWidth,
    required this.boxHeight,
  });
  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    map['checksum'] = i0.Variable<String>(checksum);
    map['label'] = i0.Variable<String>(label);
    map['confidence'] = i0.Variable<double>(confidence);
    map['box_x'] = i0.Variable<double>(boxX);
    map['box_y'] = i0.Variable<double>(boxY);
    map['box_width'] = i0.Variable<double>(boxWidth);
    map['box_height'] = i0.Variable<double>(boxHeight);
    return map;
  }

  factory GalleryLabelEntityData.fromJson(
    Map<String, dynamic> json, {
    i0.ValueSerializer? serializer,
  }) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return GalleryLabelEntityData(
      checksum: serializer.fromJson<String>(json['checksum']),
      label: serializer.fromJson<String>(json['label']),
      confidence: serializer.fromJson<double>(json['confidence']),
      boxX: serializer.fromJson<double>(json['boxX']),
      boxY: serializer.fromJson<double>(json['boxY']),
      boxWidth: serializer.fromJson<double>(json['boxWidth']),
      boxHeight: serializer.fromJson<double>(json['boxHeight']),
    );
  }
  @override
  Map<String, dynamic> toJson({i0.ValueSerializer? serializer}) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'checksum': serializer.toJson<String>(checksum),
      'label': serializer.toJson<String>(label),
      'confidence': serializer.toJson<double>(confidence),
      'boxX': serializer.toJson<double>(boxX),
      'boxY': serializer.toJson<double>(boxY),
      'boxWidth': serializer.toJson<double>(boxWidth),
      'boxHeight': serializer.toJson<double>(boxHeight),
    };
  }

  i1.GalleryLabelEntityData copyWith({
    String? checksum,
    String? label,
    double? confidence,
    double? boxX,
    double? boxY,
    double? boxWidth,
    double? boxHeight,
  }) => i1.GalleryLabelEntityData(
    checksum: checksum ?? this.checksum,
    label: label ?? this.label,
    confidence: confidence ?? this.confidence,
    boxX: boxX ?? this.boxX,
    boxY: boxY ?? this.boxY,
    boxWidth: boxWidth ?? this.boxWidth,
    boxHeight: boxHeight ?? this.boxHeight,
  );
  GalleryLabelEntityData copyWithCompanion(
    i1.GalleryLabelEntityCompanion data,
  ) {
    return GalleryLabelEntityData(
      checksum: data.checksum.present ? data.checksum.value : this.checksum,
      label: data.label.present ? data.label.value : this.label,
      confidence: data.confidence.present
          ? data.confidence.value
          : this.confidence,
      boxX: data.boxX.present ? data.boxX.value : this.boxX,
      boxY: data.boxY.present ? data.boxY.value : this.boxY,
      boxWidth: data.boxWidth.present ? data.boxWidth.value : this.boxWidth,
      boxHeight: data.boxHeight.present ? data.boxHeight.value : this.boxHeight,
    );
  }

  @override
  String toString() {
    return (StringBuffer('GalleryLabelEntityData(')
          ..write('checksum: $checksum, ')
          ..write('label: $label, ')
          ..write('confidence: $confidence, ')
          ..write('boxX: $boxX, ')
          ..write('boxY: $boxY, ')
          ..write('boxWidth: $boxWidth, ')
          ..write('boxHeight: $boxHeight')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(checksum, label, confidence, boxX, boxY, boxWidth, boxHeight);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is i1.GalleryLabelEntityData &&
          other.checksum == this.checksum &&
          other.label == this.label &&
          other.confidence == this.confidence &&
          other.boxX == this.boxX &&
          other.boxY == this.boxY &&
          other.boxWidth == this.boxWidth &&
          other.boxHeight == this.boxHeight);
}

class GalleryLabelEntityCompanion
    extends i0.UpdateCompanion<i1.GalleryLabelEntityData> {
  final i0.Value<String> checksum;
  final i0.Value<String> label;
  final i0.Value<double> confidence;
  final i0.Value<double> boxX;
  final i0.Value<double> boxY;
  final i0.Value<double> boxWidth;
  final i0.Value<double> boxHeight;
  final i0.Value<int> rowid;
  const GalleryLabelEntityCompanion({
    this.checksum = const i0.Value.absent(),
    this.label = const i0.Value.absent(),
    this.confidence = const i0.Value.absent(),
    this.boxX = const i0.Value.absent(),
    this.boxY = const i0.Value.absent(),
    this.boxWidth = const i0.Value.absent(),
    this.boxHeight = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  GalleryLabelEntityCompanion.insert({
    required String checksum,
    required String label,
    this.confidence = const i0.Value.absent(),
    this.boxX = const i0.Value.absent(),
    this.boxY = const i0.Value.absent(),
    this.boxWidth = const i0.Value.absent(),
    this.boxHeight = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  }) : checksum = i0.Value(checksum),
       label = i0.Value(label);
  static i0.Insertable<i1.GalleryLabelEntityData> custom({
    i0.Expression<String>? checksum,
    i0.Expression<String>? label,
    i0.Expression<double>? confidence,
    i0.Expression<double>? boxX,
    i0.Expression<double>? boxY,
    i0.Expression<double>? boxWidth,
    i0.Expression<double>? boxHeight,
    i0.Expression<int>? rowid,
  }) {
    return i0.RawValuesInsertable({
      if (checksum != null) 'checksum': checksum,
      if (label != null) 'label': label,
      if (confidence != null) 'confidence': confidence,
      if (boxX != null) 'box_x': boxX,
      if (boxY != null) 'box_y': boxY,
      if (boxWidth != null) 'box_width': boxWidth,
      if (boxHeight != null) 'box_height': boxHeight,
      if (rowid != null) 'rowid': rowid,
    });
  }

  i1.GalleryLabelEntityCompanion copyWith({
    i0.Value<String>? checksum,
    i0.Value<String>? label,
    i0.Value<double>? confidence,
    i0.Value<double>? boxX,
    i0.Value<double>? boxY,
    i0.Value<double>? boxWidth,
    i0.Value<double>? boxHeight,
    i0.Value<int>? rowid,
  }) {
    return i1.GalleryLabelEntityCompanion(
      checksum: checksum ?? this.checksum,
      label: label ?? this.label,
      confidence: confidence ?? this.confidence,
      boxX: boxX ?? this.boxX,
      boxY: boxY ?? this.boxY,
      boxWidth: boxWidth ?? this.boxWidth,
      boxHeight: boxHeight ?? this.boxHeight,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    if (checksum.present) {
      map['checksum'] = i0.Variable<String>(checksum.value);
    }
    if (label.present) {
      map['label'] = i0.Variable<String>(label.value);
    }
    if (confidence.present) {
      map['confidence'] = i0.Variable<double>(confidence.value);
    }
    if (boxX.present) {
      map['box_x'] = i0.Variable<double>(boxX.value);
    }
    if (boxY.present) {
      map['box_y'] = i0.Variable<double>(boxY.value);
    }
    if (boxWidth.present) {
      map['box_width'] = i0.Variable<double>(boxWidth.value);
    }
    if (boxHeight.present) {
      map['box_height'] = i0.Variable<double>(boxHeight.value);
    }
    if (rowid.present) {
      map['rowid'] = i0.Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('GalleryLabelEntityCompanion(')
          ..write('checksum: $checksum, ')
          ..write('label: $label, ')
          ..write('confidence: $confidence, ')
          ..write('boxX: $boxX, ')
          ..write('boxY: $boxY, ')
          ..write('boxWidth: $boxWidth, ')
          ..write('boxHeight: $boxHeight, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

i0.Index get idxFacePerson => i0.Index(
  'idx_face_person',
  'CREATE INDEX IF NOT EXISTS idx_face_person ON gallery_face (person_id, checksum)',
);

class $GalleryFaceEntityTable extends i3.GalleryFaceEntity
    with i0.TableInfo<$GalleryFaceEntityTable, i1.GalleryFaceEntityData> {
  @override
  final i0.GeneratedDatabase attachedDatabase;
  final String? _alias;
  $GalleryFaceEntityTable(this.attachedDatabase, [this._alias]);
  static const i0.VerificationMeta _faceIdMeta = const i0.VerificationMeta(
    'faceId',
  );
  @override
  late final i0.GeneratedColumn<String> faceId = i0.GeneratedColumn<String>(
    'face_id',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const i0.VerificationMeta _checksumMeta = const i0.VerificationMeta(
    'checksum',
  );
  @override
  late final i0.GeneratedColumn<String> checksum = i0.GeneratedColumn<String>(
    'checksum',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: i0.GeneratedColumn.constraintIsAlways(
      'REFERENCES gallery_asset (checksum) ON DELETE CASCADE',
    ),
  );
  static const i0.VerificationMeta _personIdMeta = const i0.VerificationMeta(
    'personId',
  );
  @override
  late final i0.GeneratedColumn<String> personId = i0.GeneratedColumn<String>(
    'person_id',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _imageWidthMeta = const i0.VerificationMeta(
    'imageWidth',
  );
  @override
  late final i0.GeneratedColumn<int> imageWidth = i0.GeneratedColumn<int>(
    'image_width',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _imageHeightMeta = const i0.VerificationMeta(
    'imageHeight',
  );
  @override
  late final i0.GeneratedColumn<int> imageHeight = i0.GeneratedColumn<int>(
    'image_height',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _boundingBoxX1Meta =
      const i0.VerificationMeta('boundingBoxX1');
  @override
  late final i0.GeneratedColumn<int> boundingBoxX1 = i0.GeneratedColumn<int>(
    'bounding_box_x1',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _boundingBoxY1Meta =
      const i0.VerificationMeta('boundingBoxY1');
  @override
  late final i0.GeneratedColumn<int> boundingBoxY1 = i0.GeneratedColumn<int>(
    'bounding_box_y1',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _boundingBoxX2Meta =
      const i0.VerificationMeta('boundingBoxX2');
  @override
  late final i0.GeneratedColumn<int> boundingBoxX2 = i0.GeneratedColumn<int>(
    'bounding_box_x2',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _boundingBoxY2Meta =
      const i0.VerificationMeta('boundingBoxY2');
  @override
  late final i0.GeneratedColumn<int> boundingBoxY2 = i0.GeneratedColumn<int>(
    'bounding_box_y2',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  static const i0.VerificationMeta _hasEmbeddingMeta =
      const i0.VerificationMeta('hasEmbedding');
  @override
  late final i0.GeneratedColumn<bool> hasEmbedding = i0.GeneratedColumn<bool>(
    'has_embedding',
    aliasedName,
    false,
    type: i0.DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: i0.GeneratedColumn.constraintIsAlways(
      'CHECK ("has_embedding" IN (0, 1))',
    ),
    defaultValue: const i4.Constant(false),
  );
  @override
  List<i0.GeneratedColumn> get $columns => [
    faceId,
    checksum,
    personId,
    imageWidth,
    imageHeight,
    boundingBoxX1,
    boundingBoxY1,
    boundingBoxX2,
    boundingBoxY2,
    hasEmbedding,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'gallery_face';
  @override
  i0.VerificationContext validateIntegrity(
    i0.Insertable<i1.GalleryFaceEntityData> instance, {
    bool isInserting = false,
  }) {
    final context = i0.VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('face_id')) {
      context.handle(
        _faceIdMeta,
        faceId.isAcceptableOrUnknown(data['face_id']!, _faceIdMeta),
      );
    } else if (isInserting) {
      context.missing(_faceIdMeta);
    }
    if (data.containsKey('checksum')) {
      context.handle(
        _checksumMeta,
        checksum.isAcceptableOrUnknown(data['checksum']!, _checksumMeta),
      );
    } else if (isInserting) {
      context.missing(_checksumMeta);
    }
    if (data.containsKey('person_id')) {
      context.handle(
        _personIdMeta,
        personId.isAcceptableOrUnknown(data['person_id']!, _personIdMeta),
      );
    }
    if (data.containsKey('image_width')) {
      context.handle(
        _imageWidthMeta,
        imageWidth.isAcceptableOrUnknown(data['image_width']!, _imageWidthMeta),
      );
    }
    if (data.containsKey('image_height')) {
      context.handle(
        _imageHeightMeta,
        imageHeight.isAcceptableOrUnknown(
          data['image_height']!,
          _imageHeightMeta,
        ),
      );
    }
    if (data.containsKey('bounding_box_x1')) {
      context.handle(
        _boundingBoxX1Meta,
        boundingBoxX1.isAcceptableOrUnknown(
          data['bounding_box_x1']!,
          _boundingBoxX1Meta,
        ),
      );
    }
    if (data.containsKey('bounding_box_y1')) {
      context.handle(
        _boundingBoxY1Meta,
        boundingBoxY1.isAcceptableOrUnknown(
          data['bounding_box_y1']!,
          _boundingBoxY1Meta,
        ),
      );
    }
    if (data.containsKey('bounding_box_x2')) {
      context.handle(
        _boundingBoxX2Meta,
        boundingBoxX2.isAcceptableOrUnknown(
          data['bounding_box_x2']!,
          _boundingBoxX2Meta,
        ),
      );
    }
    if (data.containsKey('bounding_box_y2')) {
      context.handle(
        _boundingBoxY2Meta,
        boundingBoxY2.isAcceptableOrUnknown(
          data['bounding_box_y2']!,
          _boundingBoxY2Meta,
        ),
      );
    }
    if (data.containsKey('has_embedding')) {
      context.handle(
        _hasEmbeddingMeta,
        hasEmbedding.isAcceptableOrUnknown(
          data['has_embedding']!,
          _hasEmbeddingMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<i0.GeneratedColumn> get $primaryKey => {faceId};
  @override
  i1.GalleryFaceEntityData map(
    Map<String, dynamic> data, {
    String? tablePrefix,
  }) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return i1.GalleryFaceEntityData(
      faceId: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}face_id'],
      )!,
      checksum: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}checksum'],
      )!,
      personId: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}person_id'],
      )!,
      imageWidth: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}image_width'],
      )!,
      imageHeight: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}image_height'],
      )!,
      boundingBoxX1: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}bounding_box_x1'],
      )!,
      boundingBoxY1: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}bounding_box_y1'],
      )!,
      boundingBoxX2: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}bounding_box_x2'],
      )!,
      boundingBoxY2: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}bounding_box_y2'],
      )!,
      hasEmbedding: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.bool,
        data['${effectivePrefix}has_embedding'],
      )!,
    );
  }

  @override
  $GalleryFaceEntityTable createAlias(String alias) {
    return $GalleryFaceEntityTable(attachedDatabase, alias);
  }
}

class GalleryFaceEntityData extends i0.DataClass
    implements i0.Insertable<i1.GalleryFaceEntityData> {
  final String faceId;
  final String checksum;
  final String personId;
  final int imageWidth;
  final int imageHeight;
  final int boundingBoxX1;
  final int boundingBoxY1;
  final int boundingBoxX2;
  final int boundingBoxY2;
  final bool hasEmbedding;
  const GalleryFaceEntityData({
    required this.faceId,
    required this.checksum,
    required this.personId,
    required this.imageWidth,
    required this.imageHeight,
    required this.boundingBoxX1,
    required this.boundingBoxY1,
    required this.boundingBoxX2,
    required this.boundingBoxY2,
    required this.hasEmbedding,
  });
  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    map['face_id'] = i0.Variable<String>(faceId);
    map['checksum'] = i0.Variable<String>(checksum);
    map['person_id'] = i0.Variable<String>(personId);
    map['image_width'] = i0.Variable<int>(imageWidth);
    map['image_height'] = i0.Variable<int>(imageHeight);
    map['bounding_box_x1'] = i0.Variable<int>(boundingBoxX1);
    map['bounding_box_y1'] = i0.Variable<int>(boundingBoxY1);
    map['bounding_box_x2'] = i0.Variable<int>(boundingBoxX2);
    map['bounding_box_y2'] = i0.Variable<int>(boundingBoxY2);
    map['has_embedding'] = i0.Variable<bool>(hasEmbedding);
    return map;
  }

  factory GalleryFaceEntityData.fromJson(
    Map<String, dynamic> json, {
    i0.ValueSerializer? serializer,
  }) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return GalleryFaceEntityData(
      faceId: serializer.fromJson<String>(json['faceId']),
      checksum: serializer.fromJson<String>(json['checksum']),
      personId: serializer.fromJson<String>(json['personId']),
      imageWidth: serializer.fromJson<int>(json['imageWidth']),
      imageHeight: serializer.fromJson<int>(json['imageHeight']),
      boundingBoxX1: serializer.fromJson<int>(json['boundingBoxX1']),
      boundingBoxY1: serializer.fromJson<int>(json['boundingBoxY1']),
      boundingBoxX2: serializer.fromJson<int>(json['boundingBoxX2']),
      boundingBoxY2: serializer.fromJson<int>(json['boundingBoxY2']),
      hasEmbedding: serializer.fromJson<bool>(json['hasEmbedding']),
    );
  }
  @override
  Map<String, dynamic> toJson({i0.ValueSerializer? serializer}) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'faceId': serializer.toJson<String>(faceId),
      'checksum': serializer.toJson<String>(checksum),
      'personId': serializer.toJson<String>(personId),
      'imageWidth': serializer.toJson<int>(imageWidth),
      'imageHeight': serializer.toJson<int>(imageHeight),
      'boundingBoxX1': serializer.toJson<int>(boundingBoxX1),
      'boundingBoxY1': serializer.toJson<int>(boundingBoxY1),
      'boundingBoxX2': serializer.toJson<int>(boundingBoxX2),
      'boundingBoxY2': serializer.toJson<int>(boundingBoxY2),
      'hasEmbedding': serializer.toJson<bool>(hasEmbedding),
    };
  }

  i1.GalleryFaceEntityData copyWith({
    String? faceId,
    String? checksum,
    String? personId,
    int? imageWidth,
    int? imageHeight,
    int? boundingBoxX1,
    int? boundingBoxY1,
    int? boundingBoxX2,
    int? boundingBoxY2,
    bool? hasEmbedding,
  }) => i1.GalleryFaceEntityData(
    faceId: faceId ?? this.faceId,
    checksum: checksum ?? this.checksum,
    personId: personId ?? this.personId,
    imageWidth: imageWidth ?? this.imageWidth,
    imageHeight: imageHeight ?? this.imageHeight,
    boundingBoxX1: boundingBoxX1 ?? this.boundingBoxX1,
    boundingBoxY1: boundingBoxY1 ?? this.boundingBoxY1,
    boundingBoxX2: boundingBoxX2 ?? this.boundingBoxX2,
    boundingBoxY2: boundingBoxY2 ?? this.boundingBoxY2,
    hasEmbedding: hasEmbedding ?? this.hasEmbedding,
  );
  GalleryFaceEntityData copyWithCompanion(i1.GalleryFaceEntityCompanion data) {
    return GalleryFaceEntityData(
      faceId: data.faceId.present ? data.faceId.value : this.faceId,
      checksum: data.checksum.present ? data.checksum.value : this.checksum,
      personId: data.personId.present ? data.personId.value : this.personId,
      imageWidth: data.imageWidth.present
          ? data.imageWidth.value
          : this.imageWidth,
      imageHeight: data.imageHeight.present
          ? data.imageHeight.value
          : this.imageHeight,
      boundingBoxX1: data.boundingBoxX1.present
          ? data.boundingBoxX1.value
          : this.boundingBoxX1,
      boundingBoxY1: data.boundingBoxY1.present
          ? data.boundingBoxY1.value
          : this.boundingBoxY1,
      boundingBoxX2: data.boundingBoxX2.present
          ? data.boundingBoxX2.value
          : this.boundingBoxX2,
      boundingBoxY2: data.boundingBoxY2.present
          ? data.boundingBoxY2.value
          : this.boundingBoxY2,
      hasEmbedding: data.hasEmbedding.present
          ? data.hasEmbedding.value
          : this.hasEmbedding,
    );
  }

  @override
  String toString() {
    return (StringBuffer('GalleryFaceEntityData(')
          ..write('faceId: $faceId, ')
          ..write('checksum: $checksum, ')
          ..write('personId: $personId, ')
          ..write('imageWidth: $imageWidth, ')
          ..write('imageHeight: $imageHeight, ')
          ..write('boundingBoxX1: $boundingBoxX1, ')
          ..write('boundingBoxY1: $boundingBoxY1, ')
          ..write('boundingBoxX2: $boundingBoxX2, ')
          ..write('boundingBoxY2: $boundingBoxY2, ')
          ..write('hasEmbedding: $hasEmbedding')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    faceId,
    checksum,
    personId,
    imageWidth,
    imageHeight,
    boundingBoxX1,
    boundingBoxY1,
    boundingBoxX2,
    boundingBoxY2,
    hasEmbedding,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is i1.GalleryFaceEntityData &&
          other.faceId == this.faceId &&
          other.checksum == this.checksum &&
          other.personId == this.personId &&
          other.imageWidth == this.imageWidth &&
          other.imageHeight == this.imageHeight &&
          other.boundingBoxX1 == this.boundingBoxX1 &&
          other.boundingBoxY1 == this.boundingBoxY1 &&
          other.boundingBoxX2 == this.boundingBoxX2 &&
          other.boundingBoxY2 == this.boundingBoxY2 &&
          other.hasEmbedding == this.hasEmbedding);
}

class GalleryFaceEntityCompanion
    extends i0.UpdateCompanion<i1.GalleryFaceEntityData> {
  final i0.Value<String> faceId;
  final i0.Value<String> checksum;
  final i0.Value<String> personId;
  final i0.Value<int> imageWidth;
  final i0.Value<int> imageHeight;
  final i0.Value<int> boundingBoxX1;
  final i0.Value<int> boundingBoxY1;
  final i0.Value<int> boundingBoxX2;
  final i0.Value<int> boundingBoxY2;
  final i0.Value<bool> hasEmbedding;
  final i0.Value<int> rowid;
  const GalleryFaceEntityCompanion({
    this.faceId = const i0.Value.absent(),
    this.checksum = const i0.Value.absent(),
    this.personId = const i0.Value.absent(),
    this.imageWidth = const i0.Value.absent(),
    this.imageHeight = const i0.Value.absent(),
    this.boundingBoxX1 = const i0.Value.absent(),
    this.boundingBoxY1 = const i0.Value.absent(),
    this.boundingBoxX2 = const i0.Value.absent(),
    this.boundingBoxY2 = const i0.Value.absent(),
    this.hasEmbedding = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  GalleryFaceEntityCompanion.insert({
    required String faceId,
    required String checksum,
    this.personId = const i0.Value.absent(),
    this.imageWidth = const i0.Value.absent(),
    this.imageHeight = const i0.Value.absent(),
    this.boundingBoxX1 = const i0.Value.absent(),
    this.boundingBoxY1 = const i0.Value.absent(),
    this.boundingBoxX2 = const i0.Value.absent(),
    this.boundingBoxY2 = const i0.Value.absent(),
    this.hasEmbedding = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  }) : faceId = i0.Value(faceId),
       checksum = i0.Value(checksum);
  static i0.Insertable<i1.GalleryFaceEntityData> custom({
    i0.Expression<String>? faceId,
    i0.Expression<String>? checksum,
    i0.Expression<String>? personId,
    i0.Expression<int>? imageWidth,
    i0.Expression<int>? imageHeight,
    i0.Expression<int>? boundingBoxX1,
    i0.Expression<int>? boundingBoxY1,
    i0.Expression<int>? boundingBoxX2,
    i0.Expression<int>? boundingBoxY2,
    i0.Expression<bool>? hasEmbedding,
    i0.Expression<int>? rowid,
  }) {
    return i0.RawValuesInsertable({
      if (faceId != null) 'face_id': faceId,
      if (checksum != null) 'checksum': checksum,
      if (personId != null) 'person_id': personId,
      if (imageWidth != null) 'image_width': imageWidth,
      if (imageHeight != null) 'image_height': imageHeight,
      if (boundingBoxX1 != null) 'bounding_box_x1': boundingBoxX1,
      if (boundingBoxY1 != null) 'bounding_box_y1': boundingBoxY1,
      if (boundingBoxX2 != null) 'bounding_box_x2': boundingBoxX2,
      if (boundingBoxY2 != null) 'bounding_box_y2': boundingBoxY2,
      if (hasEmbedding != null) 'has_embedding': hasEmbedding,
      if (rowid != null) 'rowid': rowid,
    });
  }

  i1.GalleryFaceEntityCompanion copyWith({
    i0.Value<String>? faceId,
    i0.Value<String>? checksum,
    i0.Value<String>? personId,
    i0.Value<int>? imageWidth,
    i0.Value<int>? imageHeight,
    i0.Value<int>? boundingBoxX1,
    i0.Value<int>? boundingBoxY1,
    i0.Value<int>? boundingBoxX2,
    i0.Value<int>? boundingBoxY2,
    i0.Value<bool>? hasEmbedding,
    i0.Value<int>? rowid,
  }) {
    return i1.GalleryFaceEntityCompanion(
      faceId: faceId ?? this.faceId,
      checksum: checksum ?? this.checksum,
      personId: personId ?? this.personId,
      imageWidth: imageWidth ?? this.imageWidth,
      imageHeight: imageHeight ?? this.imageHeight,
      boundingBoxX1: boundingBoxX1 ?? this.boundingBoxX1,
      boundingBoxY1: boundingBoxY1 ?? this.boundingBoxY1,
      boundingBoxX2: boundingBoxX2 ?? this.boundingBoxX2,
      boundingBoxY2: boundingBoxY2 ?? this.boundingBoxY2,
      hasEmbedding: hasEmbedding ?? this.hasEmbedding,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    if (faceId.present) {
      map['face_id'] = i0.Variable<String>(faceId.value);
    }
    if (checksum.present) {
      map['checksum'] = i0.Variable<String>(checksum.value);
    }
    if (personId.present) {
      map['person_id'] = i0.Variable<String>(personId.value);
    }
    if (imageWidth.present) {
      map['image_width'] = i0.Variable<int>(imageWidth.value);
    }
    if (imageHeight.present) {
      map['image_height'] = i0.Variable<int>(imageHeight.value);
    }
    if (boundingBoxX1.present) {
      map['bounding_box_x1'] = i0.Variable<int>(boundingBoxX1.value);
    }
    if (boundingBoxY1.present) {
      map['bounding_box_y1'] = i0.Variable<int>(boundingBoxY1.value);
    }
    if (boundingBoxX2.present) {
      map['bounding_box_x2'] = i0.Variable<int>(boundingBoxX2.value);
    }
    if (boundingBoxY2.present) {
      map['bounding_box_y2'] = i0.Variable<int>(boundingBoxY2.value);
    }
    if (hasEmbedding.present) {
      map['has_embedding'] = i0.Variable<bool>(hasEmbedding.value);
    }
    if (rowid.present) {
      map['rowid'] = i0.Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('GalleryFaceEntityCompanion(')
          ..write('faceId: $faceId, ')
          ..write('checksum: $checksum, ')
          ..write('personId: $personId, ')
          ..write('imageWidth: $imageWidth, ')
          ..write('imageHeight: $imageHeight, ')
          ..write('boundingBoxX1: $boundingBoxX1, ')
          ..write('boundingBoxY1: $boundingBoxY1, ')
          ..write('boundingBoxX2: $boundingBoxX2, ')
          ..write('boundingBoxY2: $boundingBoxY2, ')
          ..write('hasEmbedding: $hasEmbedding, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $PersonEntityTable extends i3.PersonEntity
    with i0.TableInfo<$PersonEntityTable, i1.PersonEntityData> {
  @override
  final i0.GeneratedDatabase attachedDatabase;
  final String? _alias;
  $PersonEntityTable(this.attachedDatabase, [this._alias]);
  static const i0.VerificationMeta _personIdMeta = const i0.VerificationMeta(
    'personId',
  );
  @override
  late final i0.GeneratedColumn<String> personId = i0.GeneratedColumn<String>(
    'person_id',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const i0.VerificationMeta _nameMeta = const i0.VerificationMeta(
    'name',
  );
  @override
  late final i0.GeneratedColumn<String> name = i0.GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _coverFaceIdMeta = const i0.VerificationMeta(
    'coverFaceId',
  );
  @override
  late final i0.GeneratedColumn<String> coverFaceId =
      i0.GeneratedColumn<String>(
        'cover_face_id',
        aliasedName,
        false,
        type: i0.DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const i4.Constant(''),
      );
  static const i0.VerificationMeta _isConfirmedMeta = const i0.VerificationMeta(
    'isConfirmed',
  );
  @override
  late final i0.GeneratedColumn<bool> isConfirmed = i0.GeneratedColumn<bool>(
    'is_confirmed',
    aliasedName,
    false,
    type: i0.DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: i0.GeneratedColumn.constraintIsAlways(
      'CHECK ("is_confirmed" IN (0, 1))',
    ),
    defaultValue: const i4.Constant(false),
  );
  @override
  List<i0.GeneratedColumn> get $columns => [
    personId,
    name,
    coverFaceId,
    isConfirmed,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'person';
  @override
  i0.VerificationContext validateIntegrity(
    i0.Insertable<i1.PersonEntityData> instance, {
    bool isInserting = false,
  }) {
    final context = i0.VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('person_id')) {
      context.handle(
        _personIdMeta,
        personId.isAcceptableOrUnknown(data['person_id']!, _personIdMeta),
      );
    } else if (isInserting) {
      context.missing(_personIdMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    }
    if (data.containsKey('cover_face_id')) {
      context.handle(
        _coverFaceIdMeta,
        coverFaceId.isAcceptableOrUnknown(
          data['cover_face_id']!,
          _coverFaceIdMeta,
        ),
      );
    }
    if (data.containsKey('is_confirmed')) {
      context.handle(
        _isConfirmedMeta,
        isConfirmed.isAcceptableOrUnknown(
          data['is_confirmed']!,
          _isConfirmedMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<i0.GeneratedColumn> get $primaryKey => {personId};
  @override
  i1.PersonEntityData map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return i1.PersonEntityData(
      personId: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}person_id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      coverFaceId: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}cover_face_id'],
      )!,
      isConfirmed: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.bool,
        data['${effectivePrefix}is_confirmed'],
      )!,
    );
  }

  @override
  $PersonEntityTable createAlias(String alias) {
    return $PersonEntityTable(attachedDatabase, alias);
  }
}

class PersonEntityData extends i0.DataClass
    implements i0.Insertable<i1.PersonEntityData> {
  final String personId;
  final String name;
  final String coverFaceId;
  final bool isConfirmed;
  const PersonEntityData({
    required this.personId,
    required this.name,
    required this.coverFaceId,
    required this.isConfirmed,
  });
  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    map['person_id'] = i0.Variable<String>(personId);
    map['name'] = i0.Variable<String>(name);
    map['cover_face_id'] = i0.Variable<String>(coverFaceId);
    map['is_confirmed'] = i0.Variable<bool>(isConfirmed);
    return map;
  }

  factory PersonEntityData.fromJson(
    Map<String, dynamic> json, {
    i0.ValueSerializer? serializer,
  }) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return PersonEntityData(
      personId: serializer.fromJson<String>(json['personId']),
      name: serializer.fromJson<String>(json['name']),
      coverFaceId: serializer.fromJson<String>(json['coverFaceId']),
      isConfirmed: serializer.fromJson<bool>(json['isConfirmed']),
    );
  }
  @override
  Map<String, dynamic> toJson({i0.ValueSerializer? serializer}) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'personId': serializer.toJson<String>(personId),
      'name': serializer.toJson<String>(name),
      'coverFaceId': serializer.toJson<String>(coverFaceId),
      'isConfirmed': serializer.toJson<bool>(isConfirmed),
    };
  }

  i1.PersonEntityData copyWith({
    String? personId,
    String? name,
    String? coverFaceId,
    bool? isConfirmed,
  }) => i1.PersonEntityData(
    personId: personId ?? this.personId,
    name: name ?? this.name,
    coverFaceId: coverFaceId ?? this.coverFaceId,
    isConfirmed: isConfirmed ?? this.isConfirmed,
  );
  PersonEntityData copyWithCompanion(i1.PersonEntityCompanion data) {
    return PersonEntityData(
      personId: data.personId.present ? data.personId.value : this.personId,
      name: data.name.present ? data.name.value : this.name,
      coverFaceId: data.coverFaceId.present
          ? data.coverFaceId.value
          : this.coverFaceId,
      isConfirmed: data.isConfirmed.present
          ? data.isConfirmed.value
          : this.isConfirmed,
    );
  }

  @override
  String toString() {
    return (StringBuffer('PersonEntityData(')
          ..write('personId: $personId, ')
          ..write('name: $name, ')
          ..write('coverFaceId: $coverFaceId, ')
          ..write('isConfirmed: $isConfirmed')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(personId, name, coverFaceId, isConfirmed);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is i1.PersonEntityData &&
          other.personId == this.personId &&
          other.name == this.name &&
          other.coverFaceId == this.coverFaceId &&
          other.isConfirmed == this.isConfirmed);
}

class PersonEntityCompanion extends i0.UpdateCompanion<i1.PersonEntityData> {
  final i0.Value<String> personId;
  final i0.Value<String> name;
  final i0.Value<String> coverFaceId;
  final i0.Value<bool> isConfirmed;
  final i0.Value<int> rowid;
  const PersonEntityCompanion({
    this.personId = const i0.Value.absent(),
    this.name = const i0.Value.absent(),
    this.coverFaceId = const i0.Value.absent(),
    this.isConfirmed = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  PersonEntityCompanion.insert({
    required String personId,
    this.name = const i0.Value.absent(),
    this.coverFaceId = const i0.Value.absent(),
    this.isConfirmed = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  }) : personId = i0.Value(personId);
  static i0.Insertable<i1.PersonEntityData> custom({
    i0.Expression<String>? personId,
    i0.Expression<String>? name,
    i0.Expression<String>? coverFaceId,
    i0.Expression<bool>? isConfirmed,
    i0.Expression<int>? rowid,
  }) {
    return i0.RawValuesInsertable({
      if (personId != null) 'person_id': personId,
      if (name != null) 'name': name,
      if (coverFaceId != null) 'cover_face_id': coverFaceId,
      if (isConfirmed != null) 'is_confirmed': isConfirmed,
      if (rowid != null) 'rowid': rowid,
    });
  }

  i1.PersonEntityCompanion copyWith({
    i0.Value<String>? personId,
    i0.Value<String>? name,
    i0.Value<String>? coverFaceId,
    i0.Value<bool>? isConfirmed,
    i0.Value<int>? rowid,
  }) {
    return i1.PersonEntityCompanion(
      personId: personId ?? this.personId,
      name: name ?? this.name,
      coverFaceId: coverFaceId ?? this.coverFaceId,
      isConfirmed: isConfirmed ?? this.isConfirmed,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    if (personId.present) {
      map['person_id'] = i0.Variable<String>(personId.value);
    }
    if (name.present) {
      map['name'] = i0.Variable<String>(name.value);
    }
    if (coverFaceId.present) {
      map['cover_face_id'] = i0.Variable<String>(coverFaceId.value);
    }
    if (isConfirmed.present) {
      map['is_confirmed'] = i0.Variable<bool>(isConfirmed.value);
    }
    if (rowid.present) {
      map['rowid'] = i0.Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('PersonEntityCompanion(')
          ..write('personId: $personId, ')
          ..write('name: $name, ')
          ..write('coverFaceId: $coverFaceId, ')
          ..write('isConfirmed: $isConfirmed, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $AlbumEntityTable extends i3.AlbumEntity
    with i0.TableInfo<$AlbumEntityTable, i1.AlbumEntityData> {
  @override
  final i0.GeneratedDatabase attachedDatabase;
  final String? _alias;
  $AlbumEntityTable(this.attachedDatabase, [this._alias]);
  static const i0.VerificationMeta _albumIdMeta = const i0.VerificationMeta(
    'albumId',
  );
  @override
  late final i0.GeneratedColumn<String> albumId = i0.GeneratedColumn<String>(
    'album_id',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const i0.VerificationMeta _nameMeta = const i0.VerificationMeta(
    'name',
  );
  @override
  late final i0.GeneratedColumn<String> name = i0.GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  @override
  List<i0.GeneratedColumn> get $columns => [albumId, name];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'album';
  @override
  i0.VerificationContext validateIntegrity(
    i0.Insertable<i1.AlbumEntityData> instance, {
    bool isInserting = false,
  }) {
    final context = i0.VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('album_id')) {
      context.handle(
        _albumIdMeta,
        albumId.isAcceptableOrUnknown(data['album_id']!, _albumIdMeta),
      );
    } else if (isInserting) {
      context.missing(_albumIdMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    }
    return context;
  }

  @override
  Set<i0.GeneratedColumn> get $primaryKey => {albumId};
  @override
  i1.AlbumEntityData map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return i1.AlbumEntityData(
      albumId: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}album_id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
    );
  }

  @override
  $AlbumEntityTable createAlias(String alias) {
    return $AlbumEntityTable(attachedDatabase, alias);
  }
}

class AlbumEntityData extends i0.DataClass
    implements i0.Insertable<i1.AlbumEntityData> {
  final String albumId;
  final String name;
  const AlbumEntityData({required this.albumId, required this.name});
  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    map['album_id'] = i0.Variable<String>(albumId);
    map['name'] = i0.Variable<String>(name);
    return map;
  }

  factory AlbumEntityData.fromJson(
    Map<String, dynamic> json, {
    i0.ValueSerializer? serializer,
  }) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return AlbumEntityData(
      albumId: serializer.fromJson<String>(json['albumId']),
      name: serializer.fromJson<String>(json['name']),
    );
  }
  @override
  Map<String, dynamic> toJson({i0.ValueSerializer? serializer}) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'albumId': serializer.toJson<String>(albumId),
      'name': serializer.toJson<String>(name),
    };
  }

  i1.AlbumEntityData copyWith({String? albumId, String? name}) =>
      i1.AlbumEntityData(
        albumId: albumId ?? this.albumId,
        name: name ?? this.name,
      );
  AlbumEntityData copyWithCompanion(i1.AlbumEntityCompanion data) {
    return AlbumEntityData(
      albumId: data.albumId.present ? data.albumId.value : this.albumId,
      name: data.name.present ? data.name.value : this.name,
    );
  }

  @override
  String toString() {
    return (StringBuffer('AlbumEntityData(')
          ..write('albumId: $albumId, ')
          ..write('name: $name')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(albumId, name);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is i1.AlbumEntityData &&
          other.albumId == this.albumId &&
          other.name == this.name);
}

class AlbumEntityCompanion extends i0.UpdateCompanion<i1.AlbumEntityData> {
  final i0.Value<String> albumId;
  final i0.Value<String> name;
  final i0.Value<int> rowid;
  const AlbumEntityCompanion({
    this.albumId = const i0.Value.absent(),
    this.name = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  AlbumEntityCompanion.insert({
    required String albumId,
    this.name = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  }) : albumId = i0.Value(albumId);
  static i0.Insertable<i1.AlbumEntityData> custom({
    i0.Expression<String>? albumId,
    i0.Expression<String>? name,
    i0.Expression<int>? rowid,
  }) {
    return i0.RawValuesInsertable({
      if (albumId != null) 'album_id': albumId,
      if (name != null) 'name': name,
      if (rowid != null) 'rowid': rowid,
    });
  }

  i1.AlbumEntityCompanion copyWith({
    i0.Value<String>? albumId,
    i0.Value<String>? name,
    i0.Value<int>? rowid,
  }) {
    return i1.AlbumEntityCompanion(
      albumId: albumId ?? this.albumId,
      name: name ?? this.name,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    if (albumId.present) {
      map['album_id'] = i0.Variable<String>(albumId.value);
    }
    if (name.present) {
      map['name'] = i0.Variable<String>(name.value);
    }
    if (rowid.present) {
      map['rowid'] = i0.Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('AlbumEntityCompanion(')
          ..write('albumId: $albumId, ')
          ..write('name: $name, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

i0.Index get idxAlbumAssetChecksum => i0.Index(
  'idx_album_asset_checksum',
  'CREATE INDEX IF NOT EXISTS idx_album_asset_checksum ON gallery_album_asset (checksum)',
);

class $GalleryAlbumAssetEntityTable extends i3.GalleryAlbumAssetEntity
    with
        i0.TableInfo<
          $GalleryAlbumAssetEntityTable,
          i1.GalleryAlbumAssetEntityData
        > {
  @override
  final i0.GeneratedDatabase attachedDatabase;
  final String? _alias;
  $GalleryAlbumAssetEntityTable(this.attachedDatabase, [this._alias]);
  static const i0.VerificationMeta _albumIdMeta = const i0.VerificationMeta(
    'albumId',
  );
  @override
  late final i0.GeneratedColumn<String> albumId = i0.GeneratedColumn<String>(
    'album_id',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: i0.GeneratedColumn.constraintIsAlways(
      'REFERENCES album (album_id) ON DELETE CASCADE',
    ),
  );
  static const i0.VerificationMeta _checksumMeta = const i0.VerificationMeta(
    'checksum',
  );
  @override
  late final i0.GeneratedColumn<String> checksum = i0.GeneratedColumn<String>(
    'checksum',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: i0.GeneratedColumn.constraintIsAlways(
      'REFERENCES gallery_asset (checksum) ON DELETE CASCADE',
    ),
  );
  @override
  List<i0.GeneratedColumn> get $columns => [albumId, checksum];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'gallery_album_asset';
  @override
  i0.VerificationContext validateIntegrity(
    i0.Insertable<i1.GalleryAlbumAssetEntityData> instance, {
    bool isInserting = false,
  }) {
    final context = i0.VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('album_id')) {
      context.handle(
        _albumIdMeta,
        albumId.isAcceptableOrUnknown(data['album_id']!, _albumIdMeta),
      );
    } else if (isInserting) {
      context.missing(_albumIdMeta);
    }
    if (data.containsKey('checksum')) {
      context.handle(
        _checksumMeta,
        checksum.isAcceptableOrUnknown(data['checksum']!, _checksumMeta),
      );
    } else if (isInserting) {
      context.missing(_checksumMeta);
    }
    return context;
  }

  @override
  Set<i0.GeneratedColumn> get $primaryKey => {albumId, checksum};
  @override
  i1.GalleryAlbumAssetEntityData map(
    Map<String, dynamic> data, {
    String? tablePrefix,
  }) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return i1.GalleryAlbumAssetEntityData(
      albumId: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}album_id'],
      )!,
      checksum: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}checksum'],
      )!,
    );
  }

  @override
  $GalleryAlbumAssetEntityTable createAlias(String alias) {
    return $GalleryAlbumAssetEntityTable(attachedDatabase, alias);
  }
}

class GalleryAlbumAssetEntityData extends i0.DataClass
    implements i0.Insertable<i1.GalleryAlbumAssetEntityData> {
  final String albumId;
  final String checksum;
  const GalleryAlbumAssetEntityData({
    required this.albumId,
    required this.checksum,
  });
  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    map['album_id'] = i0.Variable<String>(albumId);
    map['checksum'] = i0.Variable<String>(checksum);
    return map;
  }

  factory GalleryAlbumAssetEntityData.fromJson(
    Map<String, dynamic> json, {
    i0.ValueSerializer? serializer,
  }) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return GalleryAlbumAssetEntityData(
      albumId: serializer.fromJson<String>(json['albumId']),
      checksum: serializer.fromJson<String>(json['checksum']),
    );
  }
  @override
  Map<String, dynamic> toJson({i0.ValueSerializer? serializer}) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'albumId': serializer.toJson<String>(albumId),
      'checksum': serializer.toJson<String>(checksum),
    };
  }

  i1.GalleryAlbumAssetEntityData copyWith({
    String? albumId,
    String? checksum,
  }) => i1.GalleryAlbumAssetEntityData(
    albumId: albumId ?? this.albumId,
    checksum: checksum ?? this.checksum,
  );
  GalleryAlbumAssetEntityData copyWithCompanion(
    i1.GalleryAlbumAssetEntityCompanion data,
  ) {
    return GalleryAlbumAssetEntityData(
      albumId: data.albumId.present ? data.albumId.value : this.albumId,
      checksum: data.checksum.present ? data.checksum.value : this.checksum,
    );
  }

  @override
  String toString() {
    return (StringBuffer('GalleryAlbumAssetEntityData(')
          ..write('albumId: $albumId, ')
          ..write('checksum: $checksum')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(albumId, checksum);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is i1.GalleryAlbumAssetEntityData &&
          other.albumId == this.albumId &&
          other.checksum == this.checksum);
}

class GalleryAlbumAssetEntityCompanion
    extends i0.UpdateCompanion<i1.GalleryAlbumAssetEntityData> {
  final i0.Value<String> albumId;
  final i0.Value<String> checksum;
  final i0.Value<int> rowid;
  const GalleryAlbumAssetEntityCompanion({
    this.albumId = const i0.Value.absent(),
    this.checksum = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  GalleryAlbumAssetEntityCompanion.insert({
    required String albumId,
    required String checksum,
    this.rowid = const i0.Value.absent(),
  }) : albumId = i0.Value(albumId),
       checksum = i0.Value(checksum);
  static i0.Insertable<i1.GalleryAlbumAssetEntityData> custom({
    i0.Expression<String>? albumId,
    i0.Expression<String>? checksum,
    i0.Expression<int>? rowid,
  }) {
    return i0.RawValuesInsertable({
      if (albumId != null) 'album_id': albumId,
      if (checksum != null) 'checksum': checksum,
      if (rowid != null) 'rowid': rowid,
    });
  }

  i1.GalleryAlbumAssetEntityCompanion copyWith({
    i0.Value<String>? albumId,
    i0.Value<String>? checksum,
    i0.Value<int>? rowid,
  }) {
    return i1.GalleryAlbumAssetEntityCompanion(
      albumId: albumId ?? this.albumId,
      checksum: checksum ?? this.checksum,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    if (albumId.present) {
      map['album_id'] = i0.Variable<String>(albumId.value);
    }
    if (checksum.present) {
      map['checksum'] = i0.Variable<String>(checksum.value);
    }
    if (rowid.present) {
      map['rowid'] = i0.Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('GalleryAlbumAssetEntityCompanion(')
          ..write('albumId: $albumId, ')
          ..write('checksum: $checksum, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LabelEmbeddingEntityTable extends i3.LabelEmbeddingEntity
    with i0.TableInfo<$LabelEmbeddingEntityTable, i1.LabelEmbeddingEntityData> {
  @override
  final i0.GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LabelEmbeddingEntityTable(this.attachedDatabase, [this._alias]);
  static const i0.VerificationMeta _labelMeta = const i0.VerificationMeta(
    'label',
  );
  @override
  late final i0.GeneratedColumn<String> label = i0.GeneratedColumn<String>(
    'label',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const i0.VerificationMeta _embeddingMeta = const i0.VerificationMeta(
    'embedding',
  );
  @override
  late final i0.GeneratedColumn<i5.Uint8List> embedding =
      i0.GeneratedColumn<i5.Uint8List>(
        'embedding',
        aliasedName,
        false,
        type: i0.DriftSqlType.blob,
        requiredDuringInsert: true,
      );
  static const i0.VerificationMeta _modelMeta = const i0.VerificationMeta(
    'model',
  );
  @override
  late final i0.GeneratedColumn<String> model = i0.GeneratedColumn<String>(
    'model',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _resolvedAtUtcMsMeta =
      const i0.VerificationMeta('resolvedAtUtcMs');
  @override
  late final i0.GeneratedColumn<int> resolvedAtUtcMs = i0.GeneratedColumn<int>(
    'resolved_at_utc_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  @override
  List<i0.GeneratedColumn> get $columns => [
    label,
    embedding,
    model,
    resolvedAtUtcMs,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'label_embedding';
  @override
  i0.VerificationContext validateIntegrity(
    i0.Insertable<i1.LabelEmbeddingEntityData> instance, {
    bool isInserting = false,
  }) {
    final context = i0.VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('label')) {
      context.handle(
        _labelMeta,
        label.isAcceptableOrUnknown(data['label']!, _labelMeta),
      );
    } else if (isInserting) {
      context.missing(_labelMeta);
    }
    if (data.containsKey('embedding')) {
      context.handle(
        _embeddingMeta,
        embedding.isAcceptableOrUnknown(data['embedding']!, _embeddingMeta),
      );
    } else if (isInserting) {
      context.missing(_embeddingMeta);
    }
    if (data.containsKey('model')) {
      context.handle(
        _modelMeta,
        model.isAcceptableOrUnknown(data['model']!, _modelMeta),
      );
    }
    if (data.containsKey('resolved_at_utc_ms')) {
      context.handle(
        _resolvedAtUtcMsMeta,
        resolvedAtUtcMs.isAcceptableOrUnknown(
          data['resolved_at_utc_ms']!,
          _resolvedAtUtcMsMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<i0.GeneratedColumn> get $primaryKey => {label};
  @override
  i1.LabelEmbeddingEntityData map(
    Map<String, dynamic> data, {
    String? tablePrefix,
  }) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return i1.LabelEmbeddingEntityData(
      label: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}label'],
      )!,
      embedding: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.blob,
        data['${effectivePrefix}embedding'],
      )!,
      model: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}model'],
      )!,
      resolvedAtUtcMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}resolved_at_utc_ms'],
      )!,
    );
  }

  @override
  $LabelEmbeddingEntityTable createAlias(String alias) {
    return $LabelEmbeddingEntityTable(attachedDatabase, alias);
  }
}

class LabelEmbeddingEntityData extends i0.DataClass
    implements i0.Insertable<i1.LabelEmbeddingEntityData> {
  final String label;
  final i5.Uint8List embedding;
  final String model;
  final int resolvedAtUtcMs;
  const LabelEmbeddingEntityData({
    required this.label,
    required this.embedding,
    required this.model,
    required this.resolvedAtUtcMs,
  });
  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    map['label'] = i0.Variable<String>(label);
    map['embedding'] = i0.Variable<i5.Uint8List>(embedding);
    map['model'] = i0.Variable<String>(model);
    map['resolved_at_utc_ms'] = i0.Variable<int>(resolvedAtUtcMs);
    return map;
  }

  factory LabelEmbeddingEntityData.fromJson(
    Map<String, dynamic> json, {
    i0.ValueSerializer? serializer,
  }) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return LabelEmbeddingEntityData(
      label: serializer.fromJson<String>(json['label']),
      embedding: serializer.fromJson<i5.Uint8List>(json['embedding']),
      model: serializer.fromJson<String>(json['model']),
      resolvedAtUtcMs: serializer.fromJson<int>(json['resolvedAtUtcMs']),
    );
  }
  @override
  Map<String, dynamic> toJson({i0.ValueSerializer? serializer}) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'label': serializer.toJson<String>(label),
      'embedding': serializer.toJson<i5.Uint8List>(embedding),
      'model': serializer.toJson<String>(model),
      'resolvedAtUtcMs': serializer.toJson<int>(resolvedAtUtcMs),
    };
  }

  i1.LabelEmbeddingEntityData copyWith({
    String? label,
    i5.Uint8List? embedding,
    String? model,
    int? resolvedAtUtcMs,
  }) => i1.LabelEmbeddingEntityData(
    label: label ?? this.label,
    embedding: embedding ?? this.embedding,
    model: model ?? this.model,
    resolvedAtUtcMs: resolvedAtUtcMs ?? this.resolvedAtUtcMs,
  );
  LabelEmbeddingEntityData copyWithCompanion(
    i1.LabelEmbeddingEntityCompanion data,
  ) {
    return LabelEmbeddingEntityData(
      label: data.label.present ? data.label.value : this.label,
      embedding: data.embedding.present ? data.embedding.value : this.embedding,
      model: data.model.present ? data.model.value : this.model,
      resolvedAtUtcMs: data.resolvedAtUtcMs.present
          ? data.resolvedAtUtcMs.value
          : this.resolvedAtUtcMs,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LabelEmbeddingEntityData(')
          ..write('label: $label, ')
          ..write('embedding: $embedding, ')
          ..write('model: $model, ')
          ..write('resolvedAtUtcMs: $resolvedAtUtcMs')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    label,
    i0.$driftBlobEquality.hash(embedding),
    model,
    resolvedAtUtcMs,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is i1.LabelEmbeddingEntityData &&
          other.label == this.label &&
          i0.$driftBlobEquality.equals(other.embedding, this.embedding) &&
          other.model == this.model &&
          other.resolvedAtUtcMs == this.resolvedAtUtcMs);
}

class LabelEmbeddingEntityCompanion
    extends i0.UpdateCompanion<i1.LabelEmbeddingEntityData> {
  final i0.Value<String> label;
  final i0.Value<i5.Uint8List> embedding;
  final i0.Value<String> model;
  final i0.Value<int> resolvedAtUtcMs;
  final i0.Value<int> rowid;
  const LabelEmbeddingEntityCompanion({
    this.label = const i0.Value.absent(),
    this.embedding = const i0.Value.absent(),
    this.model = const i0.Value.absent(),
    this.resolvedAtUtcMs = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  LabelEmbeddingEntityCompanion.insert({
    required String label,
    required i5.Uint8List embedding,
    this.model = const i0.Value.absent(),
    this.resolvedAtUtcMs = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  }) : label = i0.Value(label),
       embedding = i0.Value(embedding);
  static i0.Insertable<i1.LabelEmbeddingEntityData> custom({
    i0.Expression<String>? label,
    i0.Expression<i5.Uint8List>? embedding,
    i0.Expression<String>? model,
    i0.Expression<int>? resolvedAtUtcMs,
    i0.Expression<int>? rowid,
  }) {
    return i0.RawValuesInsertable({
      if (label != null) 'label': label,
      if (embedding != null) 'embedding': embedding,
      if (model != null) 'model': model,
      if (resolvedAtUtcMs != null) 'resolved_at_utc_ms': resolvedAtUtcMs,
      if (rowid != null) 'rowid': rowid,
    });
  }

  i1.LabelEmbeddingEntityCompanion copyWith({
    i0.Value<String>? label,
    i0.Value<i5.Uint8List>? embedding,
    i0.Value<String>? model,
    i0.Value<int>? resolvedAtUtcMs,
    i0.Value<int>? rowid,
  }) {
    return i1.LabelEmbeddingEntityCompanion(
      label: label ?? this.label,
      embedding: embedding ?? this.embedding,
      model: model ?? this.model,
      resolvedAtUtcMs: resolvedAtUtcMs ?? this.resolvedAtUtcMs,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    if (label.present) {
      map['label'] = i0.Variable<String>(label.value);
    }
    if (embedding.present) {
      map['embedding'] = i0.Variable<i5.Uint8List>(embedding.value);
    }
    if (model.present) {
      map['model'] = i0.Variable<String>(model.value);
    }
    if (resolvedAtUtcMs.present) {
      map['resolved_at_utc_ms'] = i0.Variable<int>(resolvedAtUtcMs.value);
    }
    if (rowid.present) {
      map['rowid'] = i0.Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LabelEmbeddingEntityCompanion(')
          ..write('label: $label, ')
          ..write('embedding: $embedding, ')
          ..write('model: $model, ')
          ..write('resolvedAtUtcMs: $resolvedAtUtcMs, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $ImportFailureEntityTable extends i3.ImportFailureEntity
    with i0.TableInfo<$ImportFailureEntityTable, i1.ImportFailureEntityData> {
  @override
  final i0.GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ImportFailureEntityTable(this.attachedDatabase, [this._alias]);
  static const i0.VerificationMeta _localIdMeta = const i0.VerificationMeta(
    'localId',
  );
  @override
  late final i0.GeneratedColumn<String> localId = i0.GeneratedColumn<String>(
    'local_id',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const i0.VerificationMeta _reasonMeta = const i0.VerificationMeta(
    'reason',
  );
  @override
  late final i0.GeneratedColumn<String> reason = i0.GeneratedColumn<String>(
    'reason',
    aliasedName,
    false,
    type: i0.DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(''),
  );
  static const i0.VerificationMeta _attemptsMeta = const i0.VerificationMeta(
    'attempts',
  );
  @override
  late final i0.GeneratedColumn<int> attempts = i0.GeneratedColumn<int>(
    'attempts',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(1),
  );
  static const i0.VerificationMeta _lastTryUtcMsMeta =
      const i0.VerificationMeta('lastTryUtcMs');
  @override
  late final i0.GeneratedColumn<int> lastTryUtcMs = i0.GeneratedColumn<int>(
    'last_try_utc_ms',
    aliasedName,
    false,
    type: i0.DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const i4.Constant(0),
  );
  @override
  List<i0.GeneratedColumn> get $columns => [
    localId,
    reason,
    attempts,
    lastTryUtcMs,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'import_failure';
  @override
  i0.VerificationContext validateIntegrity(
    i0.Insertable<i1.ImportFailureEntityData> instance, {
    bool isInserting = false,
  }) {
    final context = i0.VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('local_id')) {
      context.handle(
        _localIdMeta,
        localId.isAcceptableOrUnknown(data['local_id']!, _localIdMeta),
      );
    } else if (isInserting) {
      context.missing(_localIdMeta);
    }
    if (data.containsKey('reason')) {
      context.handle(
        _reasonMeta,
        reason.isAcceptableOrUnknown(data['reason']!, _reasonMeta),
      );
    }
    if (data.containsKey('attempts')) {
      context.handle(
        _attemptsMeta,
        attempts.isAcceptableOrUnknown(data['attempts']!, _attemptsMeta),
      );
    }
    if (data.containsKey('last_try_utc_ms')) {
      context.handle(
        _lastTryUtcMsMeta,
        lastTryUtcMs.isAcceptableOrUnknown(
          data['last_try_utc_ms']!,
          _lastTryUtcMsMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<i0.GeneratedColumn> get $primaryKey => {localId};
  @override
  i1.ImportFailureEntityData map(
    Map<String, dynamic> data, {
    String? tablePrefix,
  }) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return i1.ImportFailureEntityData(
      localId: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}local_id'],
      )!,
      reason: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.string,
        data['${effectivePrefix}reason'],
      )!,
      attempts: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}attempts'],
      )!,
      lastTryUtcMs: attachedDatabase.typeMapping.read(
        i0.DriftSqlType.int,
        data['${effectivePrefix}last_try_utc_ms'],
      )!,
    );
  }

  @override
  $ImportFailureEntityTable createAlias(String alias) {
    return $ImportFailureEntityTable(attachedDatabase, alias);
  }
}

class ImportFailureEntityData extends i0.DataClass
    implements i0.Insertable<i1.ImportFailureEntityData> {
  final String localId;
  final String reason;
  final int attempts;
  final int lastTryUtcMs;
  const ImportFailureEntityData({
    required this.localId,
    required this.reason,
    required this.attempts,
    required this.lastTryUtcMs,
  });
  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    map['local_id'] = i0.Variable<String>(localId);
    map['reason'] = i0.Variable<String>(reason);
    map['attempts'] = i0.Variable<int>(attempts);
    map['last_try_utc_ms'] = i0.Variable<int>(lastTryUtcMs);
    return map;
  }

  factory ImportFailureEntityData.fromJson(
    Map<String, dynamic> json, {
    i0.ValueSerializer? serializer,
  }) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return ImportFailureEntityData(
      localId: serializer.fromJson<String>(json['localId']),
      reason: serializer.fromJson<String>(json['reason']),
      attempts: serializer.fromJson<int>(json['attempts']),
      lastTryUtcMs: serializer.fromJson<int>(json['lastTryUtcMs']),
    );
  }
  @override
  Map<String, dynamic> toJson({i0.ValueSerializer? serializer}) {
    serializer ??= i0.driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'localId': serializer.toJson<String>(localId),
      'reason': serializer.toJson<String>(reason),
      'attempts': serializer.toJson<int>(attempts),
      'lastTryUtcMs': serializer.toJson<int>(lastTryUtcMs),
    };
  }

  i1.ImportFailureEntityData copyWith({
    String? localId,
    String? reason,
    int? attempts,
    int? lastTryUtcMs,
  }) => i1.ImportFailureEntityData(
    localId: localId ?? this.localId,
    reason: reason ?? this.reason,
    attempts: attempts ?? this.attempts,
    lastTryUtcMs: lastTryUtcMs ?? this.lastTryUtcMs,
  );
  ImportFailureEntityData copyWithCompanion(
    i1.ImportFailureEntityCompanion data,
  ) {
    return ImportFailureEntityData(
      localId: data.localId.present ? data.localId.value : this.localId,
      reason: data.reason.present ? data.reason.value : this.reason,
      attempts: data.attempts.present ? data.attempts.value : this.attempts,
      lastTryUtcMs: data.lastTryUtcMs.present
          ? data.lastTryUtcMs.value
          : this.lastTryUtcMs,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ImportFailureEntityData(')
          ..write('localId: $localId, ')
          ..write('reason: $reason, ')
          ..write('attempts: $attempts, ')
          ..write('lastTryUtcMs: $lastTryUtcMs')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(localId, reason, attempts, lastTryUtcMs);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is i1.ImportFailureEntityData &&
          other.localId == this.localId &&
          other.reason == this.reason &&
          other.attempts == this.attempts &&
          other.lastTryUtcMs == this.lastTryUtcMs);
}

class ImportFailureEntityCompanion
    extends i0.UpdateCompanion<i1.ImportFailureEntityData> {
  final i0.Value<String> localId;
  final i0.Value<String> reason;
  final i0.Value<int> attempts;
  final i0.Value<int> lastTryUtcMs;
  final i0.Value<int> rowid;
  const ImportFailureEntityCompanion({
    this.localId = const i0.Value.absent(),
    this.reason = const i0.Value.absent(),
    this.attempts = const i0.Value.absent(),
    this.lastTryUtcMs = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  });
  ImportFailureEntityCompanion.insert({
    required String localId,
    this.reason = const i0.Value.absent(),
    this.attempts = const i0.Value.absent(),
    this.lastTryUtcMs = const i0.Value.absent(),
    this.rowid = const i0.Value.absent(),
  }) : localId = i0.Value(localId);
  static i0.Insertable<i1.ImportFailureEntityData> custom({
    i0.Expression<String>? localId,
    i0.Expression<String>? reason,
    i0.Expression<int>? attempts,
    i0.Expression<int>? lastTryUtcMs,
    i0.Expression<int>? rowid,
  }) {
    return i0.RawValuesInsertable({
      if (localId != null) 'local_id': localId,
      if (reason != null) 'reason': reason,
      if (attempts != null) 'attempts': attempts,
      if (lastTryUtcMs != null) 'last_try_utc_ms': lastTryUtcMs,
      if (rowid != null) 'rowid': rowid,
    });
  }

  i1.ImportFailureEntityCompanion copyWith({
    i0.Value<String>? localId,
    i0.Value<String>? reason,
    i0.Value<int>? attempts,
    i0.Value<int>? lastTryUtcMs,
    i0.Value<int>? rowid,
  }) {
    return i1.ImportFailureEntityCompanion(
      localId: localId ?? this.localId,
      reason: reason ?? this.reason,
      attempts: attempts ?? this.attempts,
      lastTryUtcMs: lastTryUtcMs ?? this.lastTryUtcMs,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, i0.Expression> toColumns(bool nullToAbsent) {
    final map = <String, i0.Expression>{};
    if (localId.present) {
      map['local_id'] = i0.Variable<String>(localId.value);
    }
    if (reason.present) {
      map['reason'] = i0.Variable<String>(reason.value);
    }
    if (attempts.present) {
      map['attempts'] = i0.Variable<int>(attempts.value);
    }
    if (lastTryUtcMs.present) {
      map['last_try_utc_ms'] = i0.Variable<int>(lastTryUtcMs.value);
    }
    if (rowid.present) {
      map['rowid'] = i0.Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ImportFailureEntityCompanion(')
          ..write('localId: $localId, ')
          ..write('reason: $reason, ')
          ..write('attempts: $attempts, ')
          ..write('lastTryUtcMs: $lastTryUtcMs, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}
