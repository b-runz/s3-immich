import 'package:drift/drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/db/text_folding.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

/// Every read against `gallery_asset` goes through here — the read-path
/// counterpart to `AssetWriter`. Eight methods, each one fixed SQL shape from
/// the spec's *"The complete SQL surface"* section: no `CASE`, no query
/// assembled from conditional branches (rule 4).
///
/// All eight return `GalleryAssetEntityData` — Drift's generated row class
/// for `gallery_asset` — regardless of whether the query underneath is a
/// plain typed filter (`timeline`, `backupQueue`, `scanQueue`, the
/// single-row lookups) or a raw `JOIN`/`MATCH` query that Drift's query
/// builder cannot express (`search`, `byPerson`, `searchWithPerson`). The
/// raw-SQL methods map each `QueryRow` back into `GalleryAssetEntityData`
/// via the generated table's own `.map(...)`, so callers never see a
/// different shape depending on which method they called.
class AssetQueries {
  final GeneratedDatabase _db;
  late final $GalleryAssetEntityTable _assets = $GalleryAssetEntityTable(_db);

  AssetQueries(DatabaseConnectionUser db) : _db = db as GeneratedDatabase;

  /// `WHERE visibility = 0 ORDER BY sort_time_utc_ms DESC LIMIT ? OFFSET ?`
  /// — `visibility = 0` is `AssetVisibility.timeline`.
  Future<List<GalleryAssetEntityData>> timeline({int limit = 200, int offset = 0}) {
    return (_db.select(_assets)
          ..where((t) => t.visibility.equalsValue(AssetVisibility.timeline))
          ..orderBy([(t) => OrderingTerm(expression: t.sortTimeUtcMs, mode: OrderingMode.desc)])
          ..limit(limit, offset: offset))
        .get();
  }

  /// `gallery_asset JOIN gallery_fts ON f.rowid = a.rowid WHERE gallery_fts
  /// MATCH ? AND a.visibility = 0 ORDER BY a.sort_time_utc_ms DESC LIMIT ?`.
  /// [match] is an already-folded FTS5 expression — built by
  /// [buildMatchExpression] — this method does not fold anything itself.
  Future<List<GalleryAssetEntityData>> search({required String match, int limit = 200}) {
    return _rawQuery(
      'SELECT a.* FROM gallery_asset a JOIN gallery_fts f ON f.rowid = a.rowid '
      'WHERE gallery_fts MATCH ? AND a.visibility = ? '
      'ORDER BY a.sort_time_utc_ms DESC LIMIT ?',
      [Variable.withString(match), Variable.withInt(AssetVisibility.timeline.index), Variable.withInt(limit)],
    );
  }

  /// The `gallery_face` join, not a token match — see the spec's "People are
  /// relational, not tokenised" section for why `person_tokens` does not
  /// exist. `DISTINCT` matters here: a person can have more than one
  /// `gallery_face` row on the same asset (e.g. duplicate/burst face
  /// detection), and a plain join would surface that photo more than once
  /// in the person's timeline.
  Future<List<GalleryAssetEntityData>> byPerson(String personId, {int limit = 200}) {
    return _rawQuery(
      'SELECT DISTINCT a.* FROM gallery_asset a JOIN gallery_face f ON f.checksum = a.checksum '
      'WHERE f.person_id = ? ORDER BY a.sort_time_utc_ms DESC LIMIT ?',
      [Variable.withString(personId), Variable.withInt(limit)],
    );
  }

  /// The intersection: an FTS match AND membership in the person's faces,
  /// via a `checksum IN (...)` subquery — one statement, no extra join.
  Future<List<GalleryAssetEntityData>> searchWithPerson({
    required String match,
    required String personId,
    int limit = 200,
  }) {
    return _rawQuery(
      'SELECT a.* FROM gallery_asset a JOIN gallery_fts f ON f.rowid = a.rowid '
      'WHERE gallery_fts MATCH ? '
      'AND a.checksum IN (SELECT checksum FROM gallery_face WHERE person_id = ?) '
      'ORDER BY a.sort_time_utc_ms DESC LIMIT ?',
      [Variable.withString(match), Variable.withString(personId), Variable.withInt(limit)],
    );
  }

  /// Every member of one album — a plain indexed join against
  /// `gallery_album_asset` (see
  /// `docs/superpowers/specs/2026-09-08-album-membership-join-table-design.md`
  /// §3), not a token scan: `album_id` is the leading column of that table's
  /// primary key, so this is an indexed seek, not a full scan. An `=`
  /// comparison against a real column has none of the failure modes the old
  /// `album_tokens` `LIKE` scan had to guard against (a hyphenated UUID
  /// getting split by a tokenizer, or one id being a prefix of another) — an
  /// asset is either a member or it isn't.
  Future<List<GalleryAssetEntityData>> byAlbumId(String albumId, {int limit = 200}) {
    return _rawQuery(
      'SELECT a.* FROM gallery_asset a JOIN gallery_album_asset m ON m.checksum = a.checksum '
      'WHERE m.album_id = ? ORDER BY a.sort_time_utc_ms DESC LIMIT ?',
      [Variable.withString(albumId), Variable.withInt(limit)],
    );
  }

  /// The intersection: an FTS match AND membership in the album, via a
  /// `checksum IN (...)` subquery — the same shape [searchWithPerson] uses,
  /// with `gallery_album_asset`/`album_id` in place of `gallery_face`/
  /// `person_id`. `buildMatchExpression`'s retired `albumId` parameter used
  /// to cover this case via `album_tokens`; this is its replacement for the
  /// (currently unexercised) "search within this album" shape.
  Future<List<GalleryAssetEntityData>> searchWithAlbum({
    required String match,
    required String albumId,
    int limit = 200,
  }) {
    return _rawQuery(
      'SELECT a.* FROM gallery_asset a JOIN gallery_fts f ON f.rowid = a.rowid '
      'WHERE gallery_fts MATCH ? '
      'AND a.checksum IN (SELECT checksum FROM gallery_album_asset WHERE album_id = ?) '
      'ORDER BY a.sort_time_utc_ms DESC LIMIT ?',
      [Variable.withString(match), Variable.withString(albumId), Variable.withInt(limit)],
    );
  }

  /// `WHERE backup_state = 0 ORDER BY sort_time_utc_ms`.
  Future<List<GalleryAssetEntityData>> backupQueue({int limit = 200}) {
    return (_db.select(_assets)
          ..where((t) => t.backupState.equals(0))
          ..orderBy([(t) => OrderingTerm(expression: t.sortTimeUtcMs)])
          ..limit(limit))
        .get();
  }

  /// `WHERE label_scanned_at_ms = 0 AND label_failures < 3`.
  Future<List<GalleryAssetEntityData>> scanQueue({int limit = 200}) {
    return (_db.select(_assets)
          ..where((t) => t.labelScannedAtMs.equals(0) & t.labelFailures.isSmallerThanValue(3))
          ..limit(limit))
        .get();
  }

  /// The pins drawn on the visual map (`MapService.getMarkers`) — not the
  /// scrollable map bottom-sheet timeline, which already filters bounds in
  /// Dart via `TimelineFactory._mapRows` over every located row. This one is
  /// re-run on every pan/zoom, so the bounding box is a real SQL predicate:
  /// `WHERE has_location = 1 AND remote_key != '' AND visibility IN (...)
  /// [AND is_favorite = 1] [AND sort_time_utc_ms >= ?] [AND latitude BETWEEN
  /// ? AND ? AND longitude BETWEEN ? AND ?]`. Only assets with a `remote_key`
  /// are eligible: a marker's id is presigned as an S3 key (see
  /// `asset_mapper.dart`'s identity rule), so a marker for a not-yet-backed-up
  /// asset would be meaningless. A `null` [bounds] means unrestricted — see
  /// `TimelineMapOptions.bounds`'s doc comment — and longitude wraparound
  /// (a box crossing the antimeridian, where `southwest.longitude >
  /// northeast.longitude`) is handled the same way the old
  /// `DriftMapRepository.inBounds` extension did.
  Future<List<GalleryAssetEntityData>> mapMarkers({
    LatLngBounds? bounds,
    bool onlyFavorites = false,
    bool includeArchived = false,
    int relativeDays = 0,
    int limit = 10000,
  }) {
    return (_db.select(_assets)
          ..where((t) {
            Expression<bool> condition =
                t.hasLocation.equals(true) &
                t.remoteKey.equals('').not() &
                (includeArchived
                    ? (t.visibility.equalsValue(AssetVisibility.timeline) |
                          t.visibility.equalsValue(AssetVisibility.archive))
                    : t.visibility.equalsValue(AssetVisibility.timeline));

            if (onlyFavorites) {
              condition = condition & t.isFavorite.equals(true);
            }

            if (relativeDays != 0) {
              final cutoffMs = DateTime.now().toUtc().subtract(Duration(days: relativeDays)).millisecondsSinceEpoch;
              condition = condition & t.sortTimeUtcMs.isBiggerOrEqualValue(cutoffMs);
            }

            if (bounds != null) {
              final southwest = bounds.southwest;
              final northeast = bounds.northeast;
              condition = condition & t.latitude.isBetweenValues(southwest.latitude, northeast.latitude);
              condition =
                  condition &
                  (southwest.longitude <= northeast.longitude
                      ? t.longitude.isBetweenValues(southwest.longitude, northeast.longitude)
                      : (t.longitude.isBiggerOrEqualValue(southwest.longitude) |
                            t.longitude.isSmallerOrEqualValue(northeast.longitude)));
            }

            return condition;
          })
          ..limit(limit))
        .get();
  }

  /// The place/bounding-box GPS search `SearchHandler._search()` merges
  /// alongside its FTS text match: every located asset (backed-up or still
  /// local-only) whose lat/lon falls inside the box a Nominatim place name
  /// resolved to. `WHERE has_location = 1 AND visibility = 0 AND latitude
  /// BETWEEN ? AND ? [AND longitude BETWEEN ? AND ?]`. Unlike [mapMarkers]
  /// this does not require a `remote_key` — a map pin's id must presign as an
  /// S3 key, but a place search should surface a not-yet-uploaded photo's GPS
  /// match the same as a backed-up one. This is a coarse pre-filter only:
  /// the caller still tests each row against the place's actual polygon
  /// geometry, since a bounding box alone over-matches for a territory that
  /// crosses the antimeridian (see `NominatimPlace.containsPoint`'s doc
  /// comment). Longitude wraparound (`westLon > eastLon`) is handled the same
  /// way [mapMarkers] handles it.
  Future<List<GalleryAssetEntityData>> byLocation({
    required double southLat,
    required double northLat,
    required double westLon,
    required double eastLon,
    int limit = 10000,
  }) {
    return (_db.select(_assets)
          ..where((t) {
            Expression<bool> condition =
                t.hasLocation.equals(true) &
                t.visibility.equalsValue(AssetVisibility.timeline) &
                t.latitude.isBetweenValues(southLat, northLat);
            condition =
                condition &
                (westLon <= eastLon
                    ? t.longitude.isBetweenValues(westLon, eastLon)
                    : (t.longitude.isBiggerOrEqualValue(westLon) | t.longitude.isSmallerOrEqualValue(eastLon)));
            return condition;
          })
          ..limit(limit))
        .get();
  }

  /// Immich's "on this day" feature: every asset whose `sort_time_utc_ms`
  /// falls on today's local month/day in a year other than the current one.
  /// Task 0 deleted `memory_entity`/`memory_asset_entity` with nothing
  /// recreating them, so this is a live query rather than a read against a
  /// persisted memory table — the same compute-from-source-of-truth pattern
  /// Task 12.4a used for local album membership.
  /// `WHERE remote_key != '' AND visibility = 0 AND month_day = ?monthDay AND
  /// strftime('%Y', sort_time_utc_ms / 1000, 'unixepoch', 'localtime') !=
  /// ?year ORDER BY sort_time_utc_ms DESC`. `month_day` is a precomputed,
  /// indexed column (`idx_asset_month_day`) written by
  /// `AssetWriter.upsertAsset` — see
  /// `docs/superpowers/specs/2026-09-08-onthisday-month-day-column-design.md`
  /// for why: wrapping `sort_time_utc_ms` in `strftime` at query time defeated
  /// any index on it, forcing a full scan of every timeline-visible row on
  /// every call. Only the year-exclusion check still uses `strftime`, and only
  /// against the now-tiny row set sharing today's month/day. `'localtime'`
  /// matches [today] (which defaults to the device's local `DateTime.now()`)
  /// so "today" means the same calendar day for both sides of the
  /// comparison. [today] is a parameter — not always `DateTime.now()`
  /// internally — so a test can pin "today" without depending on the
  /// calendar date it happens to run on. Only assets with a `remote_key` are
  /// eligible, mirroring the old repository's `INNER JOIN remoteAssetEntity`
  /// (memories only ever showed backed-up photos).
  ///
  /// One caveat on the index: SQLite only picks `idx_asset_month_day` once
  /// `sqlite_stat1` exists — without stats the planner prefers
  /// `idx_asset_sort`, which already satisfies the `ORDER BY` and so avoids a
  /// temp b-tree. This app's `PRAGMA optimize=0x10002` at background-worker
  /// teardown (`background_worker.service.dart`) is what supplies those stats
  /// in practice.
  Future<List<GalleryAssetEntityData>> onThisDay({DateTime? today}) {
    final now = today ?? DateTime.now();
    final monthDay = '${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    return _rawQuery(
      "SELECT a.* FROM gallery_asset a WHERE a.remote_key != '' AND a.visibility = ? "
      'AND a.month_day = ? '
      "AND strftime('%Y', a.sort_time_utc_ms / 1000, 'unixepoch', 'localtime') != ? "
      'ORDER BY a.sort_time_utc_ms DESC',
      [
        Variable.withInt(AssetVisibility.timeline.index),
        Variable.withString(monthDay),
        Variable.withString(now.year.toString()),
      ],
    );
  }

  Future<GalleryAssetEntityData?> byRemoteKey(String remoteKey) => _singleRow((t) => t.remoteKey.equals(remoteKey));

  Future<GalleryAssetEntityData?> byLocalId(String localId) => _singleRow((t) => t.localId.equals(localId));

  /// Every row that claims a device copy — `WHERE local_id <> ''`. Small by
  /// construction (only photos discovered on this phone), which is what lets
  /// `LocalSyncService.fullSync` reconcile it against the enumerated device
  /// ids in Dart instead of a giant `NOT IN (...)`.
  Future<List<GalleryAssetEntityData>> withLocalId() =>
      (_db.select(_assets)..where((t) => t.localId.equals('').not())).get();

  Future<GalleryAssetEntityData?> byChecksum(String checksum) => _singleRow((t) => t.checksum.equals(checksum));

  Future<GalleryAssetEntityData?> _singleRow(Expression<bool> Function($GalleryAssetEntityTable t) predicate) async {
    final rows =
        await (_db.select(_assets)
              ..where(predicate)
              ..limit(1))
            .get();
    return rows.isEmpty ? null : rows.single;
  }

  Future<List<GalleryAssetEntityData>> _rawQuery(String sql, List<Variable<Object>> variables) async {
    final rows = await _db.customSelect(sql, variables: variables, readsFrom: {_assets}).get();
    return rows.map((row) => _assets.map(row.data)).toList();
  }
}

/// Builds an FTS5 `MATCH` expression by ANDing together only the criteria
/// that are given — no `CASE`, no conditional string-building that produces
/// different SHAPES of query (rule 4: every query compiles the same way,
/// criteria just contribute or don't).
///
/// - [freeText], if given, is folded via [foldForSearch] and used bare —
///   matches any FTS column.
/// - [name], if given, is folded and becomes `name_normalized : <folded>`.
///
/// Calling this with nothing set throws an [ArgumentError] rather than
/// returning some stand-in "match everything" expression: FTS5 has no
/// syntax for an unconditional match, and a caller with nothing to search
/// for should call [AssetQueries.timeline] instead of [AssetQueries.search].
String buildMatchExpression({String? freeText, String? name}) {
  final clauses = <String>[];

  if (freeText != null && freeText.isNotEmpty) {
    final folded = foldForSearch(freeText);
    if (folded.isNotEmpty) {
      clauses.add(folded);
    }
  }

  if (name != null && name.isNotEmpty) {
    final folded = foldForSearch(name);
    if (folded.isNotEmpty) {
      clauses.add('name_normalized : $folded');
    }
  }

  if (clauses.isEmpty) {
    throw ArgumentError('buildMatchExpression requires at least one non-empty criterion');
  }

  return clauses.join(' AND ');
}
