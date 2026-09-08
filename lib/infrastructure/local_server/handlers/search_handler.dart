import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:openapi/api.dart' hide AssetVisibility;
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';
import 'package:immich_mobile/services/local_user.dart';
import 'package:immich_mobile/utils/nominatim.dart';

/// Handles `/search/*` entirely from local SQLite — no Immich server needed.
///
/// The deterministic asset-matching path (`/search/smart`, `/search/metadata`)
/// routes straight through [AssetQueries.search]/[buildMatchExpression] and
/// [AssetQueries.byPerson]/[searchWithPerson] — the FTS5 index and the
/// `gallery_face` join Task 6/12.4c built, not the old handler's per-column
/// `LIKE` scans across `asset_label_entity`/`asset_fts`/`remote_asset_entity`
/// (all deleted with the old schema; see
/// `git show 442babfa:lib/infrastructure/local_server/handlers/search_handler.dart`
/// for that shape). A Nominatim place/bounding-box GPS search (e.g. "Paris"
/// matching photos geotagged there) is merged in alongside the FTS match, the
/// same way the old handler did — see [_searchByBbox] — now backed by
/// [AssetQueries.byLocation] instead of a per-column `remote_exif_entity`/
/// `local_asset_entity` scan.
///
/// [SmartSearchDto]/[MetadataSearchDto] carry a lot of fields this fork's
/// fixed SQL surface has no matching filter for (structured location filters
/// like `city`/`state`/`country`, camera/rating/tags/date range/
/// isNotInAlbum/media type/visibility-beyond-timeline) — those are read off
/// the body but intentionally not applied, the same "no caller reads it, but
/// no invented persistence either" contract `asset_handler.dart`'s class doc
/// comment documents for its own DTO gaps. Only free text (`query`/
/// `originalFileName`/`description`/`ocr` — the drift search page only ever
/// sets one of these per search) and `personIds` (first id only —
/// [AssetQueries.byPerson]/[searchWithPerson] take a single person) are
/// wired up — free text additionally drives the Nominatim place/bbox merge
/// above, which is a text-query feature, not one of these unapplied
/// structured filters.
class SearchHandler {
  // local_api_client.dart builds a fresh SearchHandler for every /search/*
  // call (i.e. every debounced keystroke), so the default client must be
  // shared — otherwise each search allocates its own connection pool with no
  // keep-alive reuse. Tests still inject via the `httpClient` parameter.
  static final _sharedHttp = http.Client();

  final Drift _drift;
  final AssetQueries _queries;
  final http.Client _http;
  final Future<GcvConfig?> Function() _loadConfig;
  final Logger _log = Logger('SearchHandler');

  SearchHandler(Drift db, {http.Client? httpClient, Future<GcvConfig?> Function()? loadConfig})
    : _drift = db,
      _queries = AssetQueries(db),
      _http = httpClient ?? _sharedHttp,
      _loadConfig = loadConfig ?? GcvConfig.load;

  static const _epoch = '1970-01-01T00:00:00.000Z';

  Future<http.Response> handle(String route, String method, Object? body) async {
    if (route.startsWith('/search/suggestions') || route.startsWith('/search/explore')) {
      return _json([]);
    }
    if (route.startsWith('/search/smart') || route.startsWith('/search/metadata')) {
      return await _search(body);
    }
    return _emptyResult();
  }

  Future<http.Response> _search(Object? rawBody) async {
    final freeText = _extractQuery(rawBody)?.trim();
    final personId = _extractPersonIds(rawBody).firstOrNull;

    if ((freeText == null || freeText.isEmpty) && personId == null) {
      return _emptyResult();
    }

    // Start the place/GPS lookup concurrently with the FTS/person query below
    // — Nominatim is a third-party network call and must not serialize behind
    // (or block) the local DB query.
    final bboxFuture = freeText != null && freeText.isNotEmpty
        ? _searchByBbox(freeText)
        : Future.value(const <GalleryAssetEntityData>[]);

    List<GalleryAssetEntityData> rows;
    try {
      if (personId != null && freeText != null && freeText.isNotEmpty) {
        rows = await _queries.searchWithPerson(match: buildMatchExpression(freeText: freeText), personId: personId);
      } else if (personId != null) {
        rows = await _queries.byPerson(personId);
      } else {
        rows = await _queries.search(match: buildMatchExpression(freeText: freeText!));
      }
    } catch (e, st) {
      _log.warning('Search failed', e, st);
      return _emptyResult();
    }

    final seenChecksums = <String>{};
    final items = <Map<String, dynamic>>[];
    for (final row in rows) {
      if (seenChecksums.add(row.checksum)) {
        items.add(_rowToJson(row));
      }
    }

    // Merge place-based GPS results, skipping checksums already found by the
    // FTS match above. Bounded wait: Nominatim must never be allowed to stall
    // results the local DB already has ready.
    try {
      for (final row in await bboxFuture.timeout(_bboxTimeout)) {
        if (seenChecksums.add(row.checksum)) {
          items.add(_rowToJson(row));
        }
      }
    } on TimeoutException {
      _log.info('Place bbox lookup for "$freeText" exceeded ${_bboxTimeout.inSeconds}s, returning without it');
    }

    _log.info('Search: query=$freeText personId=$personId items=${items.length}');
    return _assetResult(items);
  }

  // ── Semantic suggestions ("did you mean") ─────────────────────────────────
  //
  // Embeds the user's typed query via the Gemini embedding API and cosine-
  // matches it against the cached `label_embedding` rows (populated
  // on-device by `LabelEmbedder`, Task 12.5b). Advisory only: returns
  // candidate LABEL STRINGS, not assets — the caller shows them as
  // suggestions and the user picks one, which then re-searches via the
  // deterministic exact-match path above. Never silently injected into
  // search results.

  static const _suggestionThreshold = 0.5;
  static const _suggestionLimit = 5;

  /// Only rows written by this exact model are comparable with the query
  /// vector produced below — that's what the `model` column exists for.
  static const _embeddingModel = 'gemini-embedding-001';

  // Cache the query's embedding vector so repeat/typo-corrected searches for
  // the same term don't keep re-paying the Gemini call.
  static const _queryEmbedCacheTtl = Duration(minutes: 10);
  static final _queryEmbedCache = <String, (List<double>, DateTime)>{};

  /// Top candidate labels (by cosine similarity) for [query], for use as
  /// "did you mean" suggestions when the deterministic search above finds
  /// little or nothing. Never throws; returns an empty list on any failure.
  Future<List<String>> semanticSuggestions(String query) async {
    try {
      final config = await _loadConfig();
      if (config == null) {
        return [];
      }

      final rows = await _drift
          .customSelect(
            'SELECT label, embedding FROM label_embedding WHERE model = ?',
            variables: [Variable.withString(_embeddingModel)],
          )
          .get();

      final queryVec = await _embedQuery(query, config.apiKey);
      if (queryVec == null) {
        return [];
      }

      final scored = _scoreLabels(rows, queryVec);
      return scored.where((s) => s.$2 >= _suggestionThreshold).take(_suggestionLimit).map((s) => s.$1).toList();
    } catch (e, st) {
      _log.warning('Semantic suggestions failed: ${e.runtimeType}', null, st);
      return [];
    }
  }

  /// Cosine-scores [queryVec] against every row, sorted highest-first.
  List<(String, double)> _scoreLabels(List<QueryRow> rows, List<double> queryVec) {
    final scored = <(String, double)>[];
    for (final r in rows) {
      final bytes = r.data['embedding'] as Uint8List;
      final vec = Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.length ~/ 4);
      // Belt-and-braces against a row of a different dimensionality slipping
      // past the model filter: skip the row rather than let _cosine index
      // out of bounds, which would abort suggestions for this query.
      if (vec.length != queryVec.length) {
        continue;
      }
      scored.add((r.data['label'] as String, _cosine(queryVec, vec)));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return scored;
  }

  /// Embeds [query] via Gemini, memoised for [_queryEmbedCacheTtl].
  /// Returns null (never throws) if the embedding can't be obtained.
  Future<List<double>?> _embedQuery(String query, String apiKey) async {
    final cacheKey = query.toLowerCase();
    final cached = _queryEmbedCache[cacheKey];
    if (cached != null && DateTime.now().difference(cached.$2) < _queryEmbedCacheTtl) {
      return cached.$1;
    }

    final http.Response resp;
    try {
      resp = await _http.post(
        Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/$_embeddingModel:embedContent?key=$apiKey',
        ),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'content': {
            'parts': [
              {'text': query},
            ],
          },
          'outputDimensionality': 768,
        }),
      );
    } catch (e, st) {
      // Never log `e` itself: see the note in LabelEmbedder about API keys.
      _log.warning('Semantic query embed request failed: ${e.runtimeType}', null, st);
      return null;
    }
    if (resp.statusCode != 200) {
      _log.warning('Semantic query embed returned HTTP ${resp.statusCode}');
      return null;
    }

    try {
      final values = (jsonDecode(resp.body)['embedding']['values'] as List)
          .cast<num>()
          .map((v) => v.toDouble())
          .toList();
      _queryEmbedCache[cacheKey] = (values, DateTime.now());
      return values;
    } catch (e, st) {
      // Parse failures carry no URL, so the exception itself is safe to log.
      _log.warning('Semantic query embed parse failed', e, st);
      return null;
    }
  }

  double _cosine(List<double> a, List<double> b) {
    double dot = 0, na = 0, nb = 0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      na += a[i] * a[i];
      nb += b[i] * b[i];
    }
    if (na == 0 || nb == 0) {
      return 0;
    }
    return dot / (sqrt(na) * sqrt(nb));
  }

  // ── Place / bounding-box search ───────────────────────────────────────────
  //
  // Merged into `_search()` alongside the FTS match (see above). Resolves
  // [query] via Nominatim, requires an exact name match (so a short/partial
  // query like "cat" doesn't spuriously resolve to "Catalunya" and surface
  // every photo geotagged there), then asks [AssetQueries.byLocation] for
  // every located asset inside the place's bounding box before narrowing to
  // its actual polygon geometry — see `NominatimPlace.containsPoint`'s doc
  // comment for why the bbox alone isn't enough for a place whose territory
  // crosses the antimeridian (e.g. Russia, Fiji).

  static const _bboxTimeout = Duration(seconds: 3);
  static const _bboxCacheTtl = Duration(minutes: 10);
  static final _bboxCache = <String, (List<GalleryAssetEntityData>, DateTime)>{};

  Future<List<GalleryAssetEntityData>> _searchByBbox(String query) async {
    final cached = _bboxCache[query];
    if (cached != null && DateTime.now().difference(cached.$2) < _bboxCacheTtl) {
      return cached.$1;
    }

    final result = await _searchByBboxUncached(query);
    _bboxCache[query] = (result, DateTime.now());
    return result;
  }

  Future<List<GalleryAssetEntityData>> _searchByBboxUncached(String query) async {
    final trimmedQuery = query.trim();
    if (trimmedQuery.length < _minPlaceQueryLength) {
      return [];
    }

    try {
      final places = await searchNominatim(query, client: _http);
      if (places.isEmpty) {
        return [];
      }

      NominatimPlace? place;
      for (final candidate in places) {
        if (candidate.matchesExactName(trimmedQuery)) {
          place = candidate;
          break;
        }
      }
      if (place == null) {
        return [];
      }

      final bbox = place.boundingBox;
      if (bbox == null || bbox.length < 4) {
        return [];
      }

      final rows = await _queries.byLocation(southLat: bbox[0], northLat: bbox[1], westLon: bbox[2], eastLon: bbox[3]);

      // The bbox is a coarse pre-filter only — once there's polygon geometry
      // to test against, that's what actually decides membership. A `null`
      // containsPoint (no polygon geometry) falls back to the bbox alone.
      return rows.where((r) => place!.containsPoint(r.latitude, r.longitude) != false).toList();
    } catch (e, st) {
      _log.warning('Place bbox search failed', e, st);
      return [];
    }
  }

  // ── Place-name "did you mean" suggestions ─────────────────────────────────
  //
  // Advisory only, same contract as [semanticSuggestions]. This is a pure
  // network lookup — no DB involvement — so it ports over unchanged from the
  // old handler.

  static const _placeSuggestionLimit = 5;
  static const _minPlaceQueryLength = 3;

  /// Advisory (display, query) pairs for [rawQuery], for use as "did you
  /// mean" suggestions. Never throws; returns an empty list on any failure.
  Future<List<(String display, String query)>> placeSuggestions(String rawQuery) async {
    final trimmed = rawQuery.trim();
    if (trimmed.length < _minPlaceQueryLength) {
      return [];
    }

    try {
      final places = await searchNominatim(trimmed, client: _http, addressDetails: true, acceptLanguage: 'en');
      final normalizedQuery = trimmed.toLowerCase();
      final seen = <String>{};
      final out = <(String, String)>[];
      for (final place in places) {
        final name = place.nameEn ?? place.name;
        if (name == null) {
          continue;
        }
        final normalizedName = name.toLowerCase();
        if (normalizedName == normalizedQuery) {
          continue;
        }
        if (!seen.add(normalizedName)) {
          continue;
        }
        final display = place.country != null ? '$name (${place.country})' : name;
        out.add((display, name));
        if (out.length >= _placeSuggestionLimit) {
          break;
        }
      }
      return out;
    } catch (e, st) {
      _log.warning('Place suggestions failed: ${e.runtimeType}', null, st);
      return [];
    }
  }

  // ── Body parsing ─────────────────────────────────────────────────────────

  String? _extractQuery(Object? body) {
    if (body is SmartSearchDto) {
      return body.query;
    }
    if (body is MetadataSearchDto) {
      final candidates = [body.originalFileName, body.description, body.ocr];
      return candidates.firstWhere((c) => c != null && c.isNotEmpty, orElse: () => null);
    }
    if (body is Map<String, dynamic>) {
      return (body['query'] ?? body['originalFileName'] ?? body['description'] ?? body['ocr'])?.toString();
    }
    return null;
  }

  List<String> _extractPersonIds(Object? body) {
    if (body is SmartSearchDto) {
      return body.personIds;
    }
    if (body is MetadataSearchDto) {
      return body.personIds;
    }
    if (body is Map<String, dynamic>) {
      final ids = body['personIds'];
      if (ids is Iterable) {
        return ids.cast<String>().toList();
      }
    }
    return const [];
  }

  // ── Row → JSON mapper ────────────────────────────────────────────────────
  //
  // Same field set `asset_handler.dart`'s own `_toJson` produces (the
  // `AssetResponseDto` shape) — duplicated here rather than shared, matching
  // the old handler's own separate `_remoteRowToJson`, since asset_handler.dart
  // is out of this task's scope to touch.

  Map<String, dynamic> _rowToJson(GalleryAssetEntityData row) {
    return {
      'checksum': row.checksum,
      'createdAt': _epochMs(row.sortTimeUtcMs),
      'duration': row.durationMs == 0 ? null : row.durationMs,
      'fileCreatedAt': _epochMs(row.sortTimeUtcMs),
      'fileModifiedAt': _epochMs(row.fileModifiedUtcMs),
      'hasMetadata': false,
      'height': row.height == 0 ? null : row.height,
      'id': row.remoteKey,
      'isArchived': row.visibility == AssetVisibility.archive,
      'isEdited': false,
      'isFavorite': row.isFavorite,
      'isOffline': false,
      'isTrashed': false,
      'libraryId': null,
      'livePhotoVideoId': row.livePhotoKey.isEmpty ? null : row.livePhotoKey,
      'localDateTime': _epochMs(row.sortTimeUtcMs),
      'originalFileName': row.name,
      'originalPath': row.name,
      'ownerId': kLocalUserId,
      'people': const [],
      'tags': const [],
      'thumbhash': null,
      'type': _typeStr(row.type),
      'updatedAt': _epochMs(row.fileModifiedUtcMs),
      'visibility': _visibilityStr(row.visibility),
      'width': row.width == 0 ? null : row.width,
    };
  }

  String _epochMs(int ms) => ms == 0 ? _epoch : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();

  String _typeStr(AssetType t) => switch (t) {
    AssetType.image => 'IMAGE',
    AssetType.video => 'VIDEO',
    AssetType.audio => 'AUDIO',
    AssetType.other => 'OTHER',
  };

  String _visibilityStr(AssetVisibility v) => switch (v) {
    AssetVisibility.timeline => 'timeline',
    AssetVisibility.hidden => 'hidden',
    AssetVisibility.archive => 'archive',
    AssetVisibility.locked => 'locked',
  };

  http.Response _assetResult(List<Map<String, dynamic>> items) => _json({
    'assets': {'items': items, 'nextPage': null, 'total': items.length, 'count': items.length, 'facets': []},
    'albums': {'items': [], 'total': 0, 'count': 0, 'facets': []},
  });

  http.Response _emptyResult() => _assetResult([]);

  http.Response _json(Object data) =>
      http.Response(jsonEncode(data), 200, headers: {'content-type': 'application/json'});
}
