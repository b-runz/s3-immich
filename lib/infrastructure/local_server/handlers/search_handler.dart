import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:openapi/api.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';
import 'package:immich_mobile/utils/nominatim.dart';

/// Handles /search/* routes entirely from local SQLite — no Immich server needed.
///
/// Strategy: a handful of flat text queries (labels, OCR text, local
/// filenames, remote filenames) — LIKE scans except OCR, which uses FTS5
/// MATCH — collect all matching IDs, then batch-fetch full rows and map to
/// AssetResponseDto JSON.
class SearchHandler {
  // local_api_client.dart builds a fresh SearchHandler for every /search/* call
  // (i.e. every debounced keystroke), so the default client must be shared —
  // otherwise each search allocates its own connection pool with no keep-alive
  // reuse. Tests still inject via the `httpClient` parameter.
  static final _sharedHttp = http.Client();

  final Drift _db;
  final http.Client _http;
  final Future<GcvConfig?> Function() _loadConfig;
  final Logger _log = Logger('SearchHandler');
  SearchHandler(this._db, {http.Client? httpClient, Future<GcvConfig?> Function()? loadConfig})
      : _http = httpClient ?? _sharedHttp,
        _loadConfig = loadConfig ?? GcvConfig.load;

  static const _ownerId = 'local-user';
  static const _epoch = '1970-01-01T00:00:00.000Z';

  // Nominatim is a third-party network call with unpredictable latency; it
  // must never be allowed to dominate search response time. Cap how long we
  // wait for it, and cache results so repeat/typo-corrected searches for the
  // same term don't keep re-paying the network cost.
  static const _bboxTimeout = Duration(seconds: 3);
  static const _bboxCacheTtl = Duration(minutes: 10);
  static final _bboxCache = <String, (List<Map<String, dynamic>>, DateTime)>{};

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
    final query = _extractQuery(rawBody)?.trim() ?? '';
    if (query.isEmpty) return _emptyResult();

    // Start place-bbox lookup concurrently with the DB text searches.
    final bboxFuture = _searchByBbox(query);

    final q = '%${query.toLowerCase()}%';
    // Labels are space-delimited phrases (e.g. "train track", "passenger train").
    // Padding both sides with a space and requiring the padded query as a
    // substring gives a whole-word match — "train" no longer matches inside
    // "strainer" the way a plain "%train%" substring search would.
    final wordQuery = '% ${query.toLowerCase()} %';

    // ── Step 1: collect matching IDs ─────────────────────────────────────────
    //
    // OCR, labels, and face detection are all computed PC-side at upload time,
    // so they only exist for remote assets. Local-only assets (not yet uploaded)
    // are only searchable by filename; timestamp and location are handled by the
    // bbox path below.

    final localIds = <String>{}; // local_asset_entity.id (filename match)
    final remoteIds = <String>{}; // remote_asset_entity.id (S3 keys)

    // Start query translation concurrently with the DB text searches below —
    // this is what makes label search bilingual (e.g. "tog" -> "train")
    // without relying on fuzzy/non-deterministic embedding similarity.
    final translateFuture = _translateQuery(query);

    // ML labels (PC-side) — asset_label_entity.asset_id is an S3 key.
    try {
      final rows = await _db
          .customSelect(
            '''SELECT DISTINCT ale.asset_id
           FROM asset_label_entity ale
           JOIN remote_asset_entity r ON r.id = ale.asset_id
           WHERE (' ' || LOWER(ale.label) || ' ') LIKE ?
             AND r.deleted_at IS NULL''',
            variables: [Variable.withString(wordQuery)],
          )
          .get();
      remoteIds.addAll(rows.map((r) => r.data['asset_id'] as String));
    } catch (e, st) {
      _log.warning('Label search failed', e, st);
    }

    // Translated-term label match — same exact/substring query as above, just
    // against the English translation of the query. Deterministic: either the
    // translated term appears in a label or it doesn't, no similarity scoring.
    try {
      final translated = await translateFuture.timeout(_translateTimeout);
      if (translated != null && translated.isNotEmpty && translated != query.toLowerCase()) {
        final translatedWordQuery = '% $translated %';
        final rows = await _db
            .customSelect(
              '''SELECT DISTINCT ale.asset_id
             FROM asset_label_entity ale
             JOIN remote_asset_entity r ON r.id = ale.asset_id
             WHERE (' ' || LOWER(ale.label) || ' ') LIKE ?
               AND r.deleted_at IS NULL''',
              variables: [Variable.withString(translatedWordQuery)],
            )
            .get();
        remoteIds.addAll(rows.map((r) => r.data['asset_id'] as String));
      }
    } on TimeoutException {
      _log.info('Query translation for "$query" exceeded ${_translateTimeout.inSeconds}s, returning without it');
    } catch (e, st) {
      // Log the type, not `e` — see the note in _embedQuery about API keys.
      _log.warning('Query translation failed: ${e.runtimeType}', null, st);
    }

    // OCR text (PC-side) — asset_fts.asset_id is an S3 key, same as labels.
    // asset_fts is a real FTS5 virtual table, so this uses MATCH (a proper
    // index lookup) rather than a LIKE scan. FTS5's MATCH argument is parsed
    // as an FTS5 query expression, not a plain string — characters like
    // `"`, `*`, `:`, `-`, `(`, `)` are syntactically meaningful and raw user
    // input containing them (e.g. a lone `"`) throws an fts5 syntax error.
    // Quoting the term as an FTS5 phrase literal (doubling embedded quotes,
    // the standard FTS5 phrase-escaping rule) sidesteps that: the term is
    // always treated as literal text to match, never as query syntax, so a
    // search containing special characters degrades to "no OCR matches"
    // instead of throwing.
    //
    // No translated-term OCR search (unlike labels below): labels come from a
    // small, curated ML vocabulary, so translating the query and re-running
    // the same exact match is reliable. OCR text is whatever language was
    // photographed, uncontrolled and unpredictable — translating the query
    // to English and expecting it to line up with arbitrary receipt/sign/
    // document text is unlikely to help and would just add noise.
    try {
      final ftsPhrase = '"${query.replaceAll('"', '""')}"';
      final rows = await _db
          .customSelect(
            '''SELECT DISTINCT f.asset_id
           FROM asset_fts f
           JOIN remote_asset_entity r ON r.id = f.asset_id
           WHERE f.ocr_text MATCH ?
             AND r.deleted_at IS NULL''',
            variables: [Variable.withString(ftsPhrase)],
          )
          .get();
      remoteIds.addAll(rows.map((r) => r.data['asset_id'] as String));
    } catch (e, st) {
      _log.warning('OCR search failed', e, st);
    }

    // Remote filename.
    try {
      final rows = await _db
          .customSelect(
            'SELECT id FROM remote_asset_entity WHERE LOWER(name) LIKE ? AND deleted_at IS NULL',
            variables: [Variable.withString(q)],
          )
          .get();
      remoteIds.addAll(rows.map((r) => r.data['id'] as String));
    } catch (e, st) {
      _log.warning('Remote name search failed', e, st);
    }

    // Local filename — for assets not yet uploaded.
    try {
      final rows = await _db
          .customSelect(
            'SELECT id FROM local_asset_entity WHERE LOWER(name) LIKE ?',
            variables: [Variable.withString(q)],
          )
          .get();
      localIds.addAll(rows.map((r) => r.data['id'] as String));
    } catch (e, st) {
      _log.warning('Local name search failed', e, st);
    }

    final items = <Map<String, dynamic>>[];
    final seenIds = <String>{};

    // ── Step 2: batch-fetch remote assets ────────────────────────────────────
    final allRemoteIds = {...remoteIds};

    // For local filename matches, prefer the remote version if already uploaded
    // (checksum join). Build a reverse map so the thumbnail provider can use
    // LocalThumbProvider instead of fetching from S3.
    final resolvedLocalIds = <String>{};
    final remoteToLocalId = <String, String>{};

    if (localIds.isNotEmpty) {
      try {
        final ph = localIds.map((_) => '?').join(',');
        final rows = await _db.customSelect('''SELECT l.id AS local_id, r.id AS remote_id
             FROM remote_asset_entity r
             JOIN local_asset_entity l ON l.checksum = r.checksum
             WHERE l.id IN ($ph)
               AND r.deleted_at IS NULL
               AND l.checksum IS NOT NULL''', variables: localIds.map(Variable.withString).toList()).get();
        for (final row in rows) {
          final localId = row.data['local_id'] as String;
          final remoteId = row.data['remote_id'] as String;
          allRemoteIds.add(remoteId);
          remoteToLocalId[remoteId] = localId;
          resolvedLocalIds.add(localId);
        }
      } catch (_) {}
    }

    if (allRemoteIds.isNotEmpty) {
      try {
        final ph = allRemoteIds.map((_) => '?').join(',');
        final rows = await _db
            .customSelect(
              'SELECT * FROM remote_asset_entity WHERE id IN ($ph) AND deleted_at IS NULL',
              variables: allRemoteIds.map(Variable.withString).toList(),
            )
            .get();
        for (final r in rows) {
          final id = r.data['id'] as String;
          if (seenIds.add(id)) items.add(_remoteRowToJson(r, localId: remoteToLocalId[id]));
        }
      } catch (e, st) {
        _log.warning('Remote batch fetch failed', e, st);
      }
    }

    // ── Step 3: local-only filename matches not resolved to remote ────────────
    final unresolvedLocalIds = localIds.difference(resolvedLocalIds);
    if (unresolvedLocalIds.isNotEmpty) {
      try {
        final ph = unresolvedLocalIds.map((_) => '?').join(',');
        final rows = await _db
            .customSelect(
              'SELECT * FROM local_asset_entity WHERE id IN ($ph)',
              variables: unresolvedLocalIds.map(Variable.withString).toList(),
            )
            .get();
        for (final r in rows) {
          final id = r.data['id'] as String;
          if (seenIds.add(id)) items.add(_localRowToJson(r));
        }
      } catch (e, st) {
        _log.warning('Local batch fetch failed', e, st);
      }
    }

    // Merge place-based GPS results, skipping IDs already found by text search.
    // Bounded wait: Nominatim is a third-party network call and must not be
    // allowed to stall results the local DB already has ready.
    try {
      for (final item in await bboxFuture.timeout(_bboxTimeout)) {
        final id = item['id'] as String;
        if (seenIds.add(id)) items.add(item);
      }
    } on TimeoutException {
      _log.info('Place bbox lookup for "$query" exceeded ${_bboxTimeout.inSeconds}s, returning without it');
    }

    // No page cap here: the app's search UI has no "load more" affordance, so
    // truncating this list would silently hide genuine matches with no way
    // for the user to reach them (see the "train" search investigation where
    // a match ranked outside a fixed 100-item cutoff simply vanished).
    _log.info('Search "$query": remoteIds=${remoteIds.length} localIds=${localIds.length} items=${items.length}');
    return _assetResult(items, null);
  }

  // ── Bilingual label search ────────────────────────────────────────────────
  //
  // Translating the query to English and re-running the exact/substring label
  // match (above, in `_search()`) is what makes search bilingual — it's
  // deterministic, unlike embedding similarity, which we found ranks
  // lexically-similar-but-unrelated words above the actual translation for
  // some short/rare tokens (e.g. Danish "telt" ranking "elk" and "telephone"
  // above "tent"). Embeddings are kept only for `semanticSuggestions` below,
  // an opt-in "did you mean" list the user resolves by picking, never
  // silently blended into search results.

  static const _translateTimeout = Duration(seconds: 3);

  // Hardcoded to the app's bilingual scope (English/Danish) rather than
  // auto-detected: Cloud Translation's language auto-detect is unreliable on
  // short, context-free single words (e.g. "kat" without a source hint comes
  // back "at", "bil" comes back "was") since it has no sentence context to
  // disambiguate. Forcing source=da fixes those, at the cost of occasionally
  // mistranslating an already-English query as if it were Danish (e.g. "tent"
  // -> "lit") — low-impact, since it rarely coincides with a real label and
  // the primary substring match against the untranslated query already
  // covers the English case regardless.
  static const _translateSourceLanguage = 'da';

  // Cache translations so repeat/typo-corrected searches for the same term
  // don't keep re-paying the Translation API call (mirrors _bboxCache).
  static const _translateCacheTtl = Duration(minutes: 10);
  static final _translateCache = <String, (String, DateTime)>{};

  /// Translates [query] to English via Cloud Translation API, memoised for
  /// [_translateCacheTtl]. Returns the lowercased translation, or null (never
  /// throws) if it can't be obtained or there's no configured API key.
  Future<String?> _translateQuery(String query) async {
    final cacheKey = query.toLowerCase();
    final cached = _translateCache[cacheKey];
    if (cached != null && DateTime.now().difference(cached.$2) < _translateCacheTtl) {
      return cached.$1;
    }

    final config = await _loadConfig();
    if (config == null) return null;

    final http.Response resp;
    try {
      resp = await _http.post(
        Uri.parse('https://translation.googleapis.com/language/translate/v2?key=${config.apiKey}'),
        headers: {'content-type': 'application/x-www-form-urlencoded'},
        body: {'q': query, 'source': _translateSourceLanguage, 'target': 'en'},
      );
    } catch (e, st) {
      // Never log `e` itself: see the note in _embedQuery about API keys.
      _log.warning('Query translation request failed: ${e.runtimeType}', null, st);
      return null;
    }
    if (resp.statusCode != 200) {
      _log.warning('Query translation returned HTTP ${resp.statusCode}');
      return null;
    }

    try {
      final text = (jsonDecode(resp.body)['data']['translations'] as List)[0]['translatedText'] as String;
      final translated = text.trim().toLowerCase();
      _translateCache[cacheKey] = (translated, DateTime.now());
      return translated;
    } catch (e, st) {
      _log.warning('Query translation parse failed', e, st);
      return null;
    }
  }

  // ── Semantic suggestions ("did you mean") ─────────────────────────────────
  //
  // Embeds the user's typed query via the Gemini embedding API and cosine-
  // matches it against the cached label_embedding_entity rows (populated
  // PC-side, synced through the DB merge). Advisory only: returns candidate
  // LABEL STRINGS, not assets — the caller shows them as suggestions and the
  // user picks one, which then re-searches via the deterministic exact/
  // translated-term path above. Never silently injected into search results.

  static const _suggestionThreshold = 0.5;
  static const _suggestionLimit = 5;

  /// Only rows written by this exact model are comparable with the query vector
  /// produced below — that's what the `model` column exists for.
  static const _embeddingModel = 'gemini-embedding-001';

  // Cache the query's embedding vector so repeat/typo-corrected searches for the
  // same term don't keep re-paying the Gemini call (mirrors _bboxCache).
  static const _queryEmbedCacheTtl = Duration(minutes: 10);
  static final _queryEmbedCache = <String, (List<double>, DateTime)>{};

  /// Top candidate labels (by cosine similarity) for [query], for use as
  /// "did you mean" suggestions when the deterministic search above finds
  /// little or nothing. Never throws; returns an empty list on any failure.
  ///
  /// Runs two independent passes — one embedding the raw query, one
  /// embedding its English translation — and keeps only the pass whose top
  /// match is the closer neighbour, discarding the other pass entirely. A
  /// Danish word has no relationship to the (English) label embedding space
  /// until translated, so a same-threshold match found only by the
  /// untranslated pass is exactly the kind of lexical-coincidence noise the
  /// "telt" example above `_translateQuery` warns about; once the translated
  /// pass finds a closer neighbour, it's the more trustworthy of the two and
  /// should win outright rather than being diluted by the loser's matches.
  Future<List<String>> semanticSuggestions(String query) async {
    try {
      final config = await _loadConfig();
      if (config == null) return [];

      String? translated;
      try {
        translated = await _translateQuery(query).timeout(_translateTimeout);
      } on TimeoutException {
        translated = null;
      }

      final rows = await _db
          .customSelect(
            'SELECT label, embedding FROM label_embedding_entity WHERE model = ?',
            variables: [Variable.withString(_embeddingModel)],
          )
          .get();

      final untranslatedVec = await _embedQuery(query, config.apiKey);
      final untranslatedPass = untranslatedVec != null ? _scoreLabels(rows, untranslatedVec) : const <(String, double)>[];

      var translatedPass = const <(String, double)>[];
      if (translated != null && translated.isNotEmpty && translated != query.toLowerCase()) {
        final translatedVec = await _embedQuery(translated, config.apiKey);
        if (translatedVec != null) {
          translatedPass = _scoreLabels(rows, translatedVec);
        }
      }

      final untranslatedBest = untranslatedPass.isEmpty ? -1.0 : untranslatedPass.first.$2;
      final translatedBest = translatedPass.isEmpty ? -1.0 : translatedPass.first.$2;
      final winner = translatedBest > untranslatedBest ? translatedPass : untranslatedPass;

      return winner.where((s) => s.$2 >= _suggestionThreshold).take(_suggestionLimit).map((s) => s.$1).toList();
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
      // past the model filter: skip the row rather than let _cosine index out
      // of bounds, which would abort suggestions for this query.
      if (vec.length != queryVec.length) continue;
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
        Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$_embeddingModel:embedContent?key=$apiKey'),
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
      // Never log `e` itself: http.ClientException.toString() embeds the request
      // URI, which carries `?key=<apiKey>`, and LogService persists
      // error.toString() into a Drift table that syncs to S3. The type and the
      // stack trace are safe; the exception's string form is not.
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
    if (na == 0 || nb == 0) return 0;
    return dot / (sqrt(na) * sqrt(nb));
  }

  // ── Place-name "did you mean" suggestions ─────────────────────────────────
  //
  // Advisory only, same contract as semanticSuggestions above: returns
  // (display, query) pairs for a query that found no exact place match via
  // the deterministic path in _searchByBboxUncached. `query` is always the
  // bare nameEn/name Nominatim itself will exact-match, so tapping a
  // suggestion in the UI (which resubmits `query` as the next search) finds
  // that specific place deterministically — no unioning multiple places'
  // regions, no loosening of matchesExactName.

  static const _placeSuggestionLimit = 5;

  /// Advisory (display, query) pairs for [query], for use as "did you mean"
  /// suggestions when the deterministic place search above (exact-name
  /// match) finds nothing. `display` includes a country qualifier to
  /// disambiguate same-named places (e.g. "Guggenheim Museum" exists in
  /// multiple countries); `query` never does, since it must exactly match
  /// what Nominatim itself reports as that candidate's name. Never throws;
  /// returns an empty list on any failure.
  Future<List<(String display, String query)>> placeSuggestions(String rawQuery) async {
    final trimmed = rawQuery.trim();
    if (trimmed.length < _minPlaceQueryLength) return [];

    try {
      final places = await searchNominatim(
        trimmed,
        client: _http,
        addressDetails: true,
        acceptLanguage: 'en',
      );
      final normalizedQuery = trimmed.toLowerCase();
      final seen = <String>{};
      final out = <(String, String)>[];
      for (final place in places) {
        final name = place.nameEn ?? place.name;
        if (name == null) continue;
        final normalizedName = name.toLowerCase();
        // matchesExactName() is case-insensitive, so a candidate whose name
        // equals the query the user already typed (ignoring case) is one
        // the deterministic auto-search path already considered — tapping
        // it as a suggestion would resubmit the identical string and
        // deterministically reproduce the same result. Skip it rather than
        // offer a chip that provably cannot change anything.
        if (normalizedName == normalizedQuery) continue;
        if (!seen.add(normalizedName)) continue;
        final display = place.country != null ? '$name (${place.country})' : name;
        out.add((display, name));
        if (out.length >= _placeSuggestionLimit) break;
      }
      return out;
    } catch (e, st) {
      _log.warning('Place suggestions failed: ${e.runtimeType}', null, st);
      return [];
    }
  }

  // ── Place / bounding-box search ───────────────────────────────────────────

  Future<List<Map<String, dynamic>>> _searchByBbox(String query) async {
    final cached = _bboxCache[query];
    if (cached != null && DateTime.now().difference(cached.$2) < _bboxCacheTtl) {
      return cached.$1;
    }

    final result = await _searchByBboxUncached(query);
    _bboxCache[query] = (result, DateTime.now());
    return result;
  }

  // Nominatim matches on word prefixes, so anything shorter than this is too
  // likely to spuriously prefix-match a real place name (e.g. "cat" ->
  // "Catalunya") to be worth even sending — skip the network call entirely.
  static const _minPlaceQueryLength = 3;

  Future<List<Map<String, dynamic>>> _searchByBboxUncached(String query) async {
    final trimmedQuery = query.trim();
    if (trimmedQuery.length < _minPlaceQueryLength) return [];

    try {
      final places = await searchNominatim(query, client: _http);
      if (places.isEmpty) return [];

      // Require the query to name the place exactly — Nominatim's prefix
      // matching means a short/partial query like "cat" resolves to
      // "Catalunya" even though the user never searched for a place.
      // Without this, any photo geotagged inside Catalunya (e.g. a
      // cathedral in Barcelona) would incorrectly surface for "cat".
      NominatimPlace? place;
      for (final candidate in places) {
        if (candidate.matchesExactName(trimmedQuery)) {
          place = candidate;
          break;
        }
      }
      if (place == null) return [];

      final bbox = place.boundingBox;
      if (bbox == null || bbox.length < 4) return [];

      final southLat = bbox[0];
      final northLat = bbox[1];
      final westLon = bbox[2];
      final eastLon = bbox[3];

      final items = <Map<String, dynamic>>[];

      // The bbox SQL filter is a coarse pre-filter only, not the final
      // answer: for a place whose territory crosses the antimeridian (e.g.
      // Russia, Fiji), Nominatim reports the bbox longitude range as the
      // full -180..180, since the shape touches both edges of the map. Once
      // there's polygon geometry to test against (below), that's what
      // actually decides membership — the bbox just keeps the SQL query
      // from scanning every row.
      //
      // No LIMIT here, deliberately: `idx_lat_lng` makes SQLite scan this
      // range in ascending-latitude order, so a hard cap would silently
      // drop real matches sitting at the high-latitude end of a wide bbox
      // in favor of unrelated low-latitude rows it happens to reach first
      // (e.g. a bbox this wide but with an actual polygon shape further
      // north gets crowded out by every low-latitude asset that merely
      // passes the coarse pre-filter). Same class of bug as the "train"
      // search truncation noted below — filter before you cap, not after.

      // Remote assets that have EXIF GPS within the bounding box.
      try {
        final rows = await _db
            .customSelect(
              '''SELECT r.*, e.latitude AS __lat, e.longitude AS __lon FROM remote_asset_entity r
             JOIN remote_exif_entity e ON e.asset_id = r.id
             WHERE e.latitude BETWEEN ? AND ?
               AND e.longitude BETWEEN ? AND ?
               AND r.deleted_at IS NULL''',
              variables: [
                Variable.withReal(southLat),
                Variable.withReal(northLat),
                Variable.withReal(westLon),
                Variable.withReal(eastLon),
              ],
            )
            .get();
        for (final r in rows) {
          if (_excludedByPolygon(place, r.data['__lat'], r.data['__lon'])) continue;
          items.add(_remoteRowToJson(r));
        }
      } catch (e, st) {
        _log.warning('Remote GPS search failed', e, st);
      }

      // Local assets that have GPS within the bounding box.
      try {
        final rows = await _db
            .customSelect(
              '''SELECT * FROM local_asset_entity
             WHERE latitude BETWEEN ? AND ?
               AND longitude BETWEEN ? AND ?''',
              variables: [
                Variable.withReal(southLat),
                Variable.withReal(northLat),
                Variable.withReal(westLon),
                Variable.withReal(eastLon),
              ],
            )
            .get();
        for (final r in rows) {
          if (_excludedByPolygon(place, r.data['latitude'], r.data['longitude'])) continue;
          items.add(_localRowToJson(r));
        }
      } catch (e, st) {
        _log.warning('Local GPS search failed', e, st);
      }

      return items;
    } catch (e, st) {
      _log.warning('Place bbox search failed', e, st);
      return [];
    }
  }

  /// Whether a point should be dropped from bbox results because it falls
  /// outside [place]'s actual polygon boundary. False (never exclude) when
  /// there's no usable lat/lon or no polygon geometry to test against —
  /// callers then fall back to the bbox pre-filter alone.
  bool _excludedByPolygon(NominatimPlace place, dynamic rawLat, dynamic rawLon) {
    if (rawLat is! num || rawLon is! num) return false;
    return place.containsPoint(rawLat.toDouble(), rawLon.toDouble()) == false;
  }

  // ── Body parsing ─────────────────────────────────────────────────────────

  String? _extractQuery(Object? body) {
    if (body is SmartSearchDto) return body.query;
    if (body is MetadataSearchDto) return body.originalFileName;
    if (body is Map<String, dynamic>) {
      return (body['query'] ?? body['originalFileName'])?.toString();
    }
    return null;
  }

  // ── Row → JSON mappers ────────────────────────────────────────────────────

  Map<String, dynamic> _remoteRowToJson(QueryRow r, {String? localId}) {
    final d = r.data;
    final typeInt = d['type'] as int? ?? 0;
    final visibilityInt = d['visibility'] as int? ?? 0;
    return {
      'checksum': d['checksum'] ?? '',
      'createdAt': _ts(d['created_at']) ?? _epoch,
      'duration': d['duration_ms'],
      'fileCreatedAt': _ts(d['created_at']) ?? _epoch,
      'fileModifiedAt': _ts(d['updated_at']) ?? _epoch,
      'hasMetadata': false,
      'height': d['height'],
      'id': d['id'],
      'isArchived': visibilityInt == 2,
      'isEdited': (d['is_edited'] as int? ?? 0) == 1,
      'isFavorite': (d['is_favorite'] as int? ?? 0) == 1,
      'isOffline': false,
      'isTrashed': d['deleted_at'] != null,
      'libraryId': d['library_id'],
      'livePhotoVideoId': d['live_photo_video_id'],
      'localDateTime': _ts(d['local_date_time'] ?? d['created_at']) ?? _epoch,
      'originalFileName': d['name'] ?? '',
      // Prefix 'pm:' signals toDto() to use this as localId → LocalThumbProvider.
      'originalPath': localId != null ? 'pm:$localId' : (d['name'] ?? ''),
      'ownerId': d['owner_id'] ?? _ownerId,
      'people': [],
      'tags': [],
      'thumbhash': d['thumb_hash'],
      'type': _typeStr(typeInt),
      'updatedAt': _ts(d['updated_at']) ?? _epoch,
      'visibility': _visibilityStr(visibilityInt),
      'width': d['width'],
    };
  }

  Map<String, dynamic> _localRowToJson(QueryRow r) {
    final d = r.data;
    final typeInt = d['type'] as int? ?? 0;
    final now = DateTime.now().toUtc().toIso8601String();
    return {
      'checksum': d['checksum'] ?? '',
      'createdAt': _ts(d['created_at']) ?? now,
      'duration': d['duration_ms'],
      'fileCreatedAt': _ts(d['created_at']) ?? now,
      'fileModifiedAt': _ts(d['updated_at']) ?? now,
      'hasMetadata': false,
      'height': d['height'],
      'id': d['id'],
      'isArchived': false,
      'isEdited': false,
      'isFavorite': (d['is_favorite'] as int? ?? 0) == 1,
      'isOffline': true,
      'isTrashed': false,
      'libraryId': null,
      'livePhotoVideoId': null,
      'localDateTime': _ts(d['created_at']) ?? now,
      'originalFileName': d['name'] ?? d['id'],
      'originalPath': d['name'] ?? d['id'],
      'ownerId': _ownerId,
      'people': [],
      'tags': [],
      'thumbhash': d['thumb_hash'],
      'type': _typeStr(typeInt),
      'updatedAt': _ts(d['updated_at']) ?? now,
      'visibility': 'timeline',
      'width': d['width'],
    };
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  String? _ts(dynamic v) => v?.toString();

  String _typeStr(int t) => switch (t) {
    1 => 'IMAGE',
    2 => 'VIDEO',
    3 => 'AUDIO',
    _ => 'OTHER',
  };

  String _visibilityStr(int v) => switch (v) {
    1 => 'hidden',
    2 => 'archive',
    3 => 'locked',
    _ => 'timeline',
  };

  http.Response _assetResult(List<Map<String, dynamic>> items, int? nextPage) => _json({
    'assets': {
      'items': items,
      'nextPage': nextPage?.toString(),
      'total': items.length,
      'count': items.length,
      'facets': [],
    },
    'albums': {'items': [], 'total': 0, 'count': 0, 'facets': []},
  });

  http.Response _emptyResult() => _assetResult([], null);

  http.Response _json(Object data) =>
      http.Response(jsonEncode(data), 200, headers: {'content-type': 'application/json'});
}
