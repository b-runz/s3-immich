import 'dart:async';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/events.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/utils/event_stream.dart';
import 'package:immich_mobile/infrastructure/db/asset_mapper.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/utils/async_mutex.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

typedef TimelineAssetSource = Future<List<BaseAsset>> Function(int index, int count);

typedef TimelineBucketSource = Stream<List<Bucket>> Function();

typedef TimelineQuery = ({TimelineAssetSource assetSource, TimelineBucketSource bucketSource, TimelineOrigin origin});

enum TimelineOrigin {
  main,
  localAlbum,
  remoteAlbum,
  remoteAssets,
  favorite,
  trash,
  archive,
  lockedFolder,
  video,
  place,
  person,
  map,
  search,
  deepLink,
  albumActivities,
  folder,
  recentlyAdded,
}

/// The map-view filter shape consumed by [TimelineFactory.map]. This lived on
/// the pre-rewrite `DriftTimelineRepository`
/// (`git show 442babfa:lib/infrastructure/repositories/timeline.repository.dart`)
/// as a plain, repository-agnostic options record — it never depended on
/// that repository's internals — so it moves here rather than being
/// reinvented from scratch.
///
/// **Note for Task 12.4:** `MapState.toOptions()`
/// (`lib/presentation/widgets/map/map.state.dart`) and whatever
/// `MapFactory`/`map.service.dart` declares both need to construct/consume
/// this exact type. Import it from here
/// (`package:immich_mobile/domain/services/timeline.service.dart`) rather
/// than re-declaring it. The field shape mirrors the old repository file's
/// declaration verbatim, with one adaptation: [bounds] is nullable here
/// (the old declaration had it `required`) so this whole constructor can be
/// `const` and give [TimelineFactory.map] a default-valued second
/// parameter — see that method's doc comment for why. `null` means
/// "unrestricted" (no bounding-box filter applied), which is the only
/// sensible "no filter" default for a lat/lng box; `maplibre_gl`'s
/// `LatLngBounds` has no const constructor, so no non-null `LatLngBounds`
/// value can ever be a compile-time constant default.
class TimelineMapOptions {
  final LatLngBounds? bounds;
  final bool onlyFavorites;
  final bool includeArchived;
  final bool withPartners;
  final int relativeDays;

  const TimelineMapOptions({
    this.bounds,
    this.onlyFavorites = false,
    this.includeArchived = false,
    this.withPartners = false,
    this.relativeDays = 0,
  });
}

/// Effectively "no limit" for a one-shot fetch-everything-then-slice-in-Dart
/// query. `gallery_asset` has no per-origin `GROUP BY` bucket query the way
/// the deleted `DriftTimelineRepository` did (that machinery went with the
/// old per-table schema, and `AssetQueries`'s fixed 9-method surface — Task
/// 6 — was never designed to grow one per origin here); every origin below
/// except `main` deals in at most a few hundred rows in practice (favorites,
/// an archive, a single person or place), so fetching everything once and
/// bucketing/paginating in Dart is simpler than reintroducing per-origin SQL
/// grouping, and cheap at this library's scale. `main` is the one origin
/// large enough to matter and keeps a real paginated `AssetQueries.timeline`
/// call for its `assetSource`; this constant only backs its one-time bucket
/// computation there.
const _kFetchAllLimit = 1000000;

class TimelineFactory {
  final Drift _drift;
  final SettingsRepository _settingsRepository;
  late final AssetQueries _queries = AssetQueries(_drift);
  late final $GalleryAssetEntityTable _assets = $GalleryAssetEntityTable(_drift);

  TimelineFactory({required Drift drift, required SettingsRepository settingsRepository})
    : _drift = drift,
      _settingsRepository = settingsRepository;

  GroupAssetsBy get groupBy {
    final group = _settingsRepository.appConfig.timeline.groupAssetsBy;
    // We do not support auto grouping in the new timeline yet, fallback to day grouping
    return group == GroupAssetsBy.auto ? GroupAssetsBy.day : group;
  }

  // This fork has no `ownerId` column on `gallery_asset` at all (see the
  // design spec — it is a single-writer, single-device schema), so
  // `timelineUsers`/`userId`/`ownerId` parameters below are accepted for
  // call-site compatibility but never used to filter: there is only ever
  // one local user's data in this table.
  TimelineService main(List<String> timelineUsers) => TimelineService(_mainQuery());

  TimelineService localAlbum({required String albumId}) => TimelineService(_emptyQuery(TimelineOrigin.localAlbum));

  TimelineService remoteAlbum({required String albumId}) => TimelineService(
    _rowQuery(
      origin: TimelineOrigin.remoteAlbum,
      fetchAll: () => _queries.search(match: buildMatchExpression(albumId: albumId), limit: _kFetchAllLimit),
    ),
  );

  TimelineService remoteAssets(String userId) => TimelineService(
    _rowQuery(origin: TimelineOrigin.remoteAssets, fetchAll: () => _queries.timeline(limit: _kFetchAllLimit)),
  );

  TimelineService recentlyAdded(String userId) => TimelineService(
    _rowQuery(
      origin: TimelineOrigin.recentlyAdded,
      fetchAll: () => _select(
        (t) => t.backedUpAtUtcMs.isBiggerThanValue(0) & _timelineOrArchive(t),
        orderBy: (t) => t.backedUpAtUtcMs,
      ),
      timeMs: (row) => row.backedUpAtUtcMs,
    ),
  );

  TimelineService favorite(String userId) => TimelineService(
    _rowQuery(
      origin: TimelineOrigin.favorite,
      fetchAll: () => _select((t) => t.isFavorite.equals(true) & _timelineOrArchive(t)),
    ),
  );

  /// No trashcan under this schema (design's Non-Goals — hard delete
  /// everywhere; see `action.service.dart`'s Task 12.3a rewrite). Nothing is
  /// ever in this state, so the screen renders empty rather than needing a
  /// `deleted_at` column that doesn't exist.
  TimelineService trash(String userId) => TimelineService(_emptyQuery(TimelineOrigin.trash));

  TimelineService archive(String userId) => TimelineService(
    _rowQuery(
      origin: TimelineOrigin.archive,
      fetchAll: () => _select((t) => t.visibility.equalsValue(AssetVisibility.archive)),
    ),
  );

  TimelineService lockedFolder(String userId) => TimelineService(
    _rowQuery(
      origin: TimelineOrigin.lockedFolder,
      fetchAll: () => _select((t) => t.visibility.equalsValue(AssetVisibility.locked)),
    ),
  );

  TimelineService video(String userId) => TimelineService(
    _rowQuery(
      origin: TimelineOrigin.video,
      fetchAll: () =>
          _select((t) => t.type.equalsValue(AssetType.video) & t.visibility.equalsValue(AssetVisibility.timeline)),
    ),
  );

  TimelineService place(String place) => TimelineService(
    _rowQuery(
      origin: TimelineOrigin.place,
      fetchAll: () =>
          _select((t) => t.placeCity.equals(place) & t.visibility.equalsValue(AssetVisibility.timeline)),
    ),
  );

  TimelineService person(String userId, String personId) => TimelineService(
    _rowQuery(origin: TimelineOrigin.person, fetchAll: () => _queries.byPerson(personId, limit: _kFetchAllLimit)),
  );

  TimelineService fromAssets(List<BaseAsset> assets, TimelineOrigin type) => TimelineService((
    bucketSource: () => Stream.value(_generateBuckets(assets.length)),
    assetSource: (offset, count) => Future.value(assets.skip(offset).take(count).toList(growable: false)),
    origin: type,
  ));

  TimelineService fromAssetStream(List<BaseAsset> Function() getAssets, Stream<int> assetCount, TimelineOrigin type) =>
      TimelineService((
        bucketSource: () async* {
          yield _generateBuckets(getAssets().length);
          yield* assetCount.map(_generateBuckets);
        },
        assetSource: (offset, count) {
          final assets = getAssets();
          return Future.value(assets.skip(offset).take(count).toList(growable: false));
        },
        origin: type,
      ));

  TimelineService fromAssetsWithBuckets(List<BaseAsset> assets, TimelineOrigin type) {
    // Sort assets by date descending and group by day
    final sorted = List<BaseAsset>.from(assets)..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final Map<DateTime, int> bucketCounts = {};
    for (final asset in sorted) {
      final localTime = asset.createdAt.toLocal();
      final date = DateTime(localTime.year, localTime.month, localTime.day);
      bucketCounts[date] = (bucketCounts[date] ?? 0) + 1;
    }

    final buckets = bucketCounts.entries.map((e) => TimeBucket(date: e.key, assetCount: e.value)).toList();

    return TimelineService((
      bucketSource: () => Stream.value(buckets),
      assetSource: (offset, count) => Future.value(sorted.skip(offset).take(count).toList(growable: false)),
      origin: type,
    ));
  }

  /// [options] defaults to an unrestricted [TimelineMapOptions] (no bounds,
  /// no filters) so `map_bottom_sheet.widget.dart`'s existing single-argument
  /// call (`.map(users)` — that file is Task 12.4's territory, not touched
  /// here) keeps compiling unchanged until 12.4 passes real options through.
  TimelineService map(List<String> userIds, [TimelineMapOptions options = const TimelineMapOptions()]) =>
      TimelineService(_rowQuery(origin: TimelineOrigin.map, fetchAll: () => _mapRows(options)));

  TimelineQuery _mainQuery() => (
    bucketSource: () => _reactiveBucketStream(
      () => _queries.timeline(limit: _kFetchAllLimit).then((rows) => _bucketsFromRows(rows, (r) => r.sortTimeUtcMs)),
    ),
    assetSource: (offset, count) async =>
        (await _queries.timeline(limit: count, offset: offset)).map(toDomain).toList(),
    origin: TimelineOrigin.main,
  );

  /// Shared shape for every origin backed by a "fetch everything matching, then
  /// bucket/paginate in Dart" query — see [_kFetchAllLimit]. [fetchAll] is
  /// memoised (via [rows]) between calls, but the memo is dropped and [fetchAll]
  /// re-run every time [GalleryDataChangedEvent] fires (see
  /// [_reactiveBucketStream]) — otherwise a screen opened before a pull/backup
  /// landed would show its stale, first-fetched snapshot forever.
  TimelineQuery _rowQuery({
    required TimelineOrigin origin,
    required Future<List<GalleryAssetEntityData>> Function() fetchAll,
    int Function(GalleryAssetEntityData row) timeMs = _sortTime,
  }) {
    Future<List<GalleryAssetEntityData>>? cached;
    Future<List<GalleryAssetEntityData>> rows() => cached ??= fetchAll();

    return (
      bucketSource: () => _reactiveBucketStream(() => rows().then((r) => _bucketsFromRows(r, timeMs)), onChanged: () {
        cached = null;
      }),
      assetSource: (offset, count) async => (await rows()).skip(offset).take(count).map(toDomain).toList(),
      origin: origin,
    );
  }

  /// Every DB-backed [TimelineQuery.bucketSource] shares this shape: yield
  /// [fetchBuckets]'s current result immediately, then yield it again every time
  /// [GalleryDataChangedEvent] fires. None of `AssetWriter`'s or
  /// `GallerySyncService.pull()`'s writes are visible to a Drift `.watch()`
  /// stream (see `asset.service.dart`'s `watchAsset` doc comment) — this global
  /// event is the only signal that a write happened at all, so every timeline
  /// origin re-fetches on it rather than staying pinned to whatever the screen
  /// saw on its very first build. [onChanged] runs before the re-fetch, for
  /// [_rowQuery] to drop its memoised [rows] future first.
  Stream<List<Bucket>> _reactiveBucketStream(Future<List<Bucket>> Function() fetchBuckets, {void Function()? onChanged}) async* {
    yield await fetchBuckets();
    yield* EventStream.shared.where<GalleryDataChangedEvent>().asyncMap((_) {
      onChanged?.call();
      return fetchBuckets();
    });
  }

  TimelineQuery _emptyQuery(TimelineOrigin origin) => (
    bucketSource: () => Stream.value(const <Bucket>[]),
    assetSource: (offset, count) => Future.value(const <BaseAsset>[]),
    origin: origin,
  );

  static int _sortTime(GalleryAssetEntityData row) => row.sortTimeUtcMs;

  Expression<bool> _timelineOrArchive($GalleryAssetEntityTable t) =>
      t.visibility.equalsValue(AssetVisibility.timeline) | t.visibility.equalsValue(AssetVisibility.archive);

  Future<List<GalleryAssetEntityData>> _select(
    Expression<bool> Function($GalleryAssetEntityTable) where, {
    Expression<int> Function($GalleryAssetEntityTable)? orderBy,
  }) {
    final orderExpression = orderBy ?? (t) => t.sortTimeUtcMs;
    return (_db.select(_assets)
          ..where(where)
          ..orderBy([(t) => OrderingTerm(expression: orderExpression(t), mode: OrderingMode.desc)])
          ..limit(_kFetchAllLimit))
        .get();
  }

  GeneratedDatabase get _db => _drift;

  /// Latitude/longitude/EXIF are columns on `gallery_asset` itself now (no
  /// `remote_exif` join needed, unlike the pre-rewrite `_getMapBucketAssets`)
  /// — fetch everything with a location, then apply the bounds/favorite/
  /// relative-days filters that don't reduce to a single fixed WHERE clause
  /// in Dart, same as the old repository's own conditional `query.where(...)`
  /// calls for `onlyFavorites`/`relativeDays`.
  Future<List<GalleryAssetEntityData>> _mapRows(TimelineMapOptions options) async {
    final rows = await _select(
      (t) => t.hasLocation.equals(true) & (options.includeArchived ? _timelineOrArchive(t) : _timelineOnly(t)),
    );

    final cutoffMs = options.relativeDays == 0
        ? null
        : DateTime.now().toUtc().subtract(Duration(days: options.relativeDays)).millisecondsSinceEpoch;

    return rows.where((row) {
      if (options.onlyFavorites && !row.isFavorite) {
        return false;
      }
      if (cutoffMs != null && row.sortTimeUtcMs < cutoffMs) {
        return false;
      }
      // A `null` bounds means "unrestricted" — see `TimelineMapOptions`'s
      // doc comment.
      final bounds = options.bounds;
      return bounds == null || bounds.contains(LatLng(row.latitude, row.longitude));
    }).toList();
  }

  Expression<bool> _timelineOnly($GalleryAssetEntityTable t) => t.visibility.equalsValue(AssetVisibility.timeline);

  /// Groups already-sorted (newest-first) rows into day/month buckets
  /// without a SQL `GROUP BY` — see [_kFetchAllLimit]'s doc comment for why
  /// this schema doesn't have one. `GroupAssetsBy.none` falls back to the
  /// old repository's fixed-size segment behaviour via [_generateBuckets].
  List<Bucket> _bucketsFromRows(List<GalleryAssetEntityData> rows, int Function(GalleryAssetEntityData) timeMs) {
    if (groupBy == GroupAssetsBy.none) {
      return _generateBuckets(rows.length);
    }

    final buckets = <TimeBucket>[];
    DateTime? currentDate;
    int currentCount = 0;

    for (final row in rows) {
      final date = _truncate(DateTime.fromMillisecondsSinceEpoch(timeMs(row), isUtc: true), groupBy);
      if (currentDate == null || date != currentDate) {
        if (currentDate != null) {
          buckets.add(TimeBucket(date: currentDate, assetCount: currentCount));
        }
        currentDate = date;
        currentCount = 1;
      } else {
        currentCount++;
      }
    }

    if (currentDate != null) {
      buckets.add(TimeBucket(date: currentDate, assetCount: currentCount));
    }

    return buckets;
  }

  DateTime _truncate(DateTime utc, GroupAssetsBy groupBy) {
    final local = utc.toLocal();
    return groupBy == GroupAssetsBy.month
        ? DateTime(local.year, local.month)
        : DateTime(local.year, local.month, local.day);
  }
}

class TimelineService {
  final TimelineAssetSource _assetSource;
  final TimelineBucketSource _bucketSource;
  final TimelineOrigin origin;
  final AsyncMutex _mutex = AsyncMutex();
  int _bufferOffset = 0;
  List<BaseAsset> _buffer = [];
  StreamSubscription? _bucketSubscription;

  int _totalAssets = 0;
  int get totalAssets => _totalAssets;

  TimelineService(TimelineQuery query)
    : this._(assetSource: query.assetSource, bucketSource: query.bucketSource, origin: query.origin);

  TimelineService._({required this._assetSource, required this._bucketSource, required this.origin}) {
    _bucketSubscription = _bucketSource().listen((buckets) {
      _mutex.run(() async {
        final totalAssets = buckets.fold<int>(0, (acc, bucket) => acc + bucket.assetCount);

        if (totalAssets == 0) {
          _bufferOffset = 0;
          _buffer = [];
        } else {
          final int offset;
          final int count;
          // When the buffer is empty or the old bufferOffset is greater than the new total assets,
          // we need to reset the buffer and load the first batch of assets.
          if (_bufferOffset >= totalAssets || _buffer.isEmpty) {
            offset = 0;
            count = kTimelineAssetLoadBatchSize;
          } else {
            offset = _bufferOffset;
            count = math.min(_buffer.length, totalAssets - _bufferOffset);
          }
          _buffer = await _assetSource(offset, count);
          _bufferOffset = offset;
        }

        // change the state's total assets count only after the buffer is reloaded
        _totalAssets = totalAssets;
        EventStream.shared.emit(const TimelineReloadEvent());
      });
    });
  }

  Stream<List<Bucket>> Function() get watchBuckets => _bucketSource;

  Future<List<BaseAsset>> loadAssets(int index, int count) => _mutex.run(() => _loadAssets(index, count));

  Future<List<BaseAsset>> _loadAssets(int index, int count) async {
    if (hasRange(index, count)) {
      return getAssets(index, count);
    }

    // if the requested offset is greater than the cached offset, the user scrolls forward "down"
    final bool forward = _bufferOffset < index;

    // make sure to load a meaningful amount of data (and not only the requested slice)
    // otherwise, each call to [loadAssets] would result in DB call trashing performance
    // fills small requests to [kTimelineAssetLoadBatchSize], adds some legroom into the opposite scroll direction for large requests
    final len = math.max(kTimelineAssetLoadBatchSize, count + kTimelineAssetLoadOppositeSize);
    // when scrolling forward, start shortly before the requested offset
    // when scrolling backward, end shortly after the requested offset to guard against the user scrolling
    // in the other direction a tiny bit resulting in another required load from the DB
    final start = math.max(
      0,
      forward
          ? index - kTimelineAssetLoadOppositeSize
          : (len > kTimelineAssetLoadBatchSize ? index : index + count - len),
    );

    _buffer = await _assetSource(start, len);
    _bufferOffset = start;

    return getAssets(index, count);
  }

  bool hasRange(int index, int count) =>
      index >= 0 &&
      index < _totalAssets &&
      index >= _bufferOffset &&
      index + count <= _bufferOffset + _buffer.length &&
      index + count <= _totalAssets;

  List<BaseAsset> getAssets(int index, int count) {
    if (!hasRange(index, count)) {
      throw RangeError('TimelineService::getAssets Index out of range');
    }
    int start = index - _bufferOffset;
    return _buffer.slice(start, start + count);
  }

  // Preload assets around the given index for asset viewer
  Future<void> preloadAssets(int index) => _mutex.run(() => _loadAssets(index, math.min(5, _totalAssets - index)));

  BaseAsset getRandomAsset() => _buffer.elementAt(math.Random().nextInt(_buffer.length));

  BaseAsset getAsset(int index) {
    if (!hasRange(index, 1)) {
      throw RangeError(
        'TimelineService::getAsset Index $index not in buffer range [$_bufferOffset, ${_bufferOffset + _buffer.length})',
      );
    }
    return _buffer.elementAt(index - _bufferOffset);
  }

  /// Gets an asset at the given index, automatically loading the buffer if needed.
  /// This is an async version that can handle out-of-range indices by loading the appropriate buffer.
  Future<BaseAsset?> getAssetAsync(int index) async {
    if (index < 0 || index >= _totalAssets) {
      return null;
    }

    if (hasRange(index, 1)) {
      return _buffer.elementAt(index - _bufferOffset);
    }

    // Load the buffer containing the requested index
    try {
      final assets = await loadAssets(index, 1);
      return assets.isNotEmpty ? assets.first : null;
    } catch (e) {
      return null;
    }
  }

  /// Safely gets an asset at the given index without throwing a RangeError.
  /// Returns null if the index is out of bounds or not currently in the buffer.
  /// For automatic buffer loading, use getAssetAsync instead.
  BaseAsset? getAssetSafe(int index) {
    if (index < 0 || index >= _totalAssets || !hasRange(index, 1)) {
      return null;
    }
    return _buffer.elementAt(index - _bufferOffset);
  }

  /// Finds the index of an asset by its heroTag within the current buffer.
  /// Returns null if the asset is not found in the buffer.
  int? getIndex(String heroTag) {
    final index = _buffer.indexWhere((a) => a.heroTag == heroTag);
    return index >= 0 ? _bufferOffset + index : null;
  }

  Future<void> dispose() async {
    await _bucketSubscription?.cancel();
    _bucketSubscription = null;
    _buffer = [];
    _bufferOffset = 0;
  }
}

/// Fixed-size, date-agnostic bucketing used only for `GroupAssetsBy.none`
/// (and for the DB-free `fromAssets`/`fromAssetStream` origins, which have
/// no dates to group by at all) — verbatim from the pre-rewrite
/// `DriftTimelineRepository`.
List<Bucket> _generateBuckets(int count) {
  final buckets = List.filled(
    (count / kTimelineNoneSegmentSize).ceil(),
    const Bucket(assetCount: kTimelineNoneSegmentSize),
  );
  if (count % kTimelineNoneSegmentSize != 0) {
    buckets[buckets.length - 1] = Bucket(assetCount: count % kTimelineNoneSegmentSize);
  }
  return buckets;
}
