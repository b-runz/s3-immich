import 'package:collection/collection.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_mapper.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/local_user.dart';
import 'package:logging/logging.dart';

/// Immich's "on this day" feature. Task 0 deleted `memory_entity`/
/// `memory_asset_entity` with nothing recreating them — this schema has no
/// table for a memory to persist in — so every call here is a live query
/// against `gallery_asset.sort_time_utc_ms` (`AssetQueries.onThisDay`),
/// grouped into one [DriftMemory] per year found. Same
/// compute-from-source-of-truth pattern Task 12.4a used for local album
/// membership rather than maintaining a second, potentially-stale copy.
class DriftMemoryService {
  final log = Logger("DriftMemoryService");

  final Drift _drift;
  late final AssetQueries _queries = AssetQueries(_drift);

  DriftMemoryService(this._drift);

  /// [ownerId] is accepted for interface parity with the pre-rewrite
  /// repository but unused — this fork has only one local user (see
  /// `TimelineFactory`'s `timelineUsers` parameters for the same pattern).
  Future<List<DriftMemory>> getMemoryLane(String ownerId) async {
    final rows = await _queries.onThisDay();
    return _groupByYear(rows);
  }

  Future<DriftMemory?> get(String memoryId) async {
    final memories = await getMemoryLane('');
    return memories.firstWhereOrNull((memory) => memory.id == memoryId);
  }

  Future<int> getCount() async => (await getMemoryLane('')).length;

  /// One [DriftMemory] per distinct year present in [rows], most-recent year
  /// first, assets within a year ordered oldest-first — mirrors the old
  /// repository's `memoryAt DESC, createdAt ASC` ordering.
  List<DriftMemory> _groupByYear(List<GalleryAssetEntityData> rows) {
    final byYear = <int, List<GalleryAssetEntityData>>{};
    for (final row in rows) {
      final year = DateTime.fromMillisecondsSinceEpoch(row.sortTimeUtcMs, isUtc: true).toLocal().year;
      (byYear[year] ??= []).add(row);
    }

    final years = byYear.keys.toList()..sort((a, b) => b.compareTo(a));
    return years
        .map((year) {
          final yearRows = byYear[year]!..sort((a, b) => a.sortTimeUtcMs.compareTo(b.sortTimeUtcMs));
          final assets = yearRows.map(toDomain).whereType<RemoteAsset>().toList(growable: false);
          if (assets.isEmpty) {
            return null;
          }

          final memoryAt = DateTime.fromMillisecondsSinceEpoch(yearRows.first.sortTimeUtcMs, isUtc: true);
          return DriftMemory(
            id: 'onThisDay-$year',
            createdAt: memoryAt,
            updatedAt: memoryAt,
            ownerId: kLocalUserId,
            type: MemoryTypeEnum.onThisDay,
            data: MemoryData(year: year),
            isSaved: false,
            memoryAt: memoryAt,
            assets: assets,
          );
        })
        .whereType<DriftMemory>()
        .toList(growable: false);
  }
}
