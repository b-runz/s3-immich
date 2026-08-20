# Place "did you mean" suggestions — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make landmark searches like "guggenheim" — which fail today because place search requires an exact match against Nominatim's `name`/`nameEn`/`nameDa` fields — surface as tappable "did you mean" suggestions, disambiguated by country, without loosening the exact-match guard that protects against false positives like "cat" → "Catalunya".

**Architecture:** A new `SearchHandler.placeSuggestions(query)` method queries Nominatim (reusing the existing `searchNominatim` helper, with two new opt-in parameters for country data) and returns `(display, query)` pairs — the display string includes a country qualifier, the query string is the bare name that will exact-match on resubmission. This plugs into the existing `_noResultsSuggestionsProvider` / `_SearchNoResults` "did you mean" UI, which already does exactly this for label suggestions (`SearchHandler.semanticSuggestions`) — only its data shape changes, from `String` to `(String, String)`, to let a suggestion's displayed text and resubmitted text differ.

**Tech Stack:** Flutter/Dart, `package:http` (mocked via `package:http/testing.dart` in tests), Drift (in-memory SQLite for tests), Nominatim (OpenStreetMap) REST API.

## Global Constraints

- The existing auto-search path (`SearchHandler._searchByBboxUncached`, `NominatimPlace.matchesExactName`) must not change behavior. The `searchNominatim()` call it makes must remain byte-for-byte identical to today — no new query parameters on that call site.
- New Nominatim request parameters (`addressdetails`, `accept-language`) are opt-in on `searchNominatim()`, defaulting to off, and are only ever passed by the new suggestion code path.
- A place suggestion is a `(String display, String query)` pair, never a bare string — `display` is shown on the chip, `query` is what gets resubmitted as the next search. `query` must always be a string Nominatim would itself exact-match (i.e. copied verbatim from `nameEn ?? name`, never modified).
- `placeSuggestions()` and `searchNominatim()` never throw — every failure (network, timeout, malformed JSON) degrades to an empty list, matching every other sub-query in `SearchHandler`.
- Design reference: `docs/superpowers/specs/2026-08-19-place-suggestions-design.md`. Where this plan and that spec disagree on testing approach, follow this plan — the spec's Testing section assumed no committed test suite, but `test/infrastructure/local_server/handlers/search_handler_test.dart` and `test/modules/utils/nominatim_test.dart` already exist with real committed tests for this exact class/file, so this plan adds to those rather than doing ephemeral-only checks.

---

## File Structure

- **Modify** `lib/utils/nominatim.dart` — add `NominatimPlace.country`, add `addressDetails`/`acceptLanguage` params to `searchNominatim()`.
- **Modify** `lib/infrastructure/local_server/handlers/search_handler.dart` — add `placeSuggestions()`.
- **Modify** `lib/presentation/pages/search/drift_search.page.dart` — change `_noResultsSuggestionsProvider`'s type and merge logic; update `_SearchNoResults`'s chip loop.
- **Modify** `test/modules/utils/nominatim_test.dart` — real-network test for the new `country` field.
- **Modify** `test/infrastructure/local_server/handlers/search_handler_test.dart` — mocked tests for `placeSuggestions()`.

No new files — every change is additive to an existing, focused file.

---

### Task 1: `NominatimPlace.country` + opt-in `searchNominatim()` parameters

**Files:**
- Modify: `lib/utils/nominatim.dart`
- Test: `test/modules/utils/nominatim_test.dart`

**Interfaces:**
- Consumes: nothing new — pure addition to existing `NominatimPlace` and `searchNominatim`.
- Produces:
  - `NominatimPlace.country` — `final String? country;`, populated from the JSON response's `address.country` when present, else `null`.
  - `searchNominatim(String query, {http.Client? client, bool addressDetails = false, String? acceptLanguage})` — same return type `Future<List<NominatimPlace>>` as today. Task 2 calls this with `addressDetails: true, acceptLanguage: 'en'`.

- [ ] **Step 1: Write the failing test**

Add to `test/modules/utils/nominatim_test.dart`, inside the existing `group('searchNominatim integration', ...)`:

```dart
    test('country is null by default, populated in English when addressDetails+acceptLanguage are requested', () async {
      final withoutAddress = await searchNominatim('aarhus');
      expect(withoutAddress, isNotEmpty);
      expect(withoutAddress.first.country, isNull,
          reason: 'address details were not requested, so country must stay unpopulated');

      final withAddress = await searchNominatim('aarhus', addressDetails: true, acceptLanguage: 'en');
      expect(withAddress, isNotEmpty);
      expect(withAddress.first.country, equals('Denmark'));
    });
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/modules/utils/nominatim_test.dart`
Expected: FAIL — `The named parameter 'addressDetails' isn't defined` (compile error), since `searchNominatim` doesn't accept it yet.

- [ ] **Step 3: Write minimal implementation**

In `lib/utils/nominatim.dart`, add the `country` field to the `NominatimPlace` class (near the other name fields, after `nameDa`):

```dart
  final String? nameDa;

  // The place's country in English, e.g. "Spain", "Russia" — only populated
  // when [searchNominatim] was called with addressDetails: true and
  // acceptLanguage: 'en'. Used to disambiguate same-named places in "did you
  // mean" suggestions (see SearchHandler.placeSuggestions).
  final String? country;
```

Add `this.country` to the constructor's parameter list (after `this.nameDa`):

```dart
  const NominatimPlace({
    required this.displayName,
    required this.lat,
    required this.lon,
    this.name,
    this.nameEn,
    this.nameDa,
    this.country,
    this.boundingBox,
    this.geojson,
  });
```

Parse it in `fromJson`, alongside the existing `namedetails` extraction:

```dart
    final namedetails = json['namedetails'] as Map<String, dynamic>?;
    final address = json['address'] as Map<String, dynamic>?;
    return NominatimPlace(
      displayName: json['display_name'] as String,
      name: json['name'] as String?,
      nameEn: namedetails?['name:en'] as String?,
      nameDa: namedetails?['name:da'] as String?,
      country: address?['country'] as String?,
      lat: double.parse(json['lat'] as String),
      lon: double.parse(json['lon'] as String),
      boundingBox: bbox,
      geojson: json['geojson'] as Map<String, dynamic>?,
    );
```

Update `searchNominatim`'s signature and the params map it builds:

```dart
Future<List<NominatimPlace>> searchNominatim(
  String query, {
  http.Client? client,
  bool addressDetails = false,
  String? acceptLanguage,
}) async {
  final ownClient = client == null;
  final c = client ?? http.Client();
  try {
    final uri = Uri.https(
      'nominatim.openstreetmap.org',
      '/search',
      {
        'q': query,
        'format': 'json',
        'limit': '5',
        'polygon_geojson': '1',
        'namedetails': '1',
        'polygon_threshold': '0.01',
        if (addressDetails) 'addressdetails': '1',
        if (acceptLanguage != null) 'accept-language': acceptLanguage,
      },
    );
```

(The rest of the function body — the HTTP GET, timeout, parsing, `finally` block — is unchanged.) Add a one-line doc comment above the two new parameters explaining why they're opt-in:

```dart
/// Searches Nominatim (OpenStreetMap) for places matching [query].
///
/// Pass a custom [client] for testing; otherwise a one-shot client is used.
///
/// [addressDetails] and [acceptLanguage] are off by default so the
/// auto-search path's request (and therefore its results) stay unchanged —
/// only SearchHandler.placeSuggestions opts into them, to get an English
/// country name for disambiguating same-named places.
```

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/modules/utils/nominatim_test.dart`
Expected: PASS (all tests in the file, including the pre-existing ones — this is a real network call, so a transient failure here means retry once before investigating further).

- [ ] **Step 5: Commit**

```bash
git add lib/utils/nominatim.dart test/modules/utils/nominatim_test.dart
git commit -m "$(cat <<'EOF'
feat: add opt-in country field to NominatimPlace

addressdetails/accept-language are off by default so the existing
exact-match auto-search path's Nominatim request is unaffected;
only the upcoming place-suggestions feature opts in.
EOF
)"
```

---

### Task 2: `SearchHandler.placeSuggestions(query)`

**Files:**
- Modify: `lib/infrastructure/local_server/handlers/search_handler.dart`
- Test: `test/infrastructure/local_server/handlers/search_handler_test.dart`

**Interfaces:**
- Consumes: `searchNominatim(query, {client, addressDetails, acceptLanguage})` and `NominatimPlace.country` from Task 1; `SearchHandler._minPlaceQueryLength` (already defined in this file, `= 3`); `SearchHandler._http` and `SearchHandler._log` (already defined instance fields).
- Produces: `SearchHandler.placeSuggestions(String rawQuery) → Future<List<(String display, String query)>>`. Task 3 calls this from the UI layer.

- [ ] **Step 1: Write the failing test**

Add to `test/infrastructure/local_server/handlers/search_handler_test.dart`, after the existing `mockNominatim()` helper (around line 81) — a fixture mirroring the five live Guggenheim-shaped candidates confirmed in the design doc, each including an `address.country` (as Nominatim returns with `accept-language=en`):

```dart
  final guggenheimResponse = jsonEncode([
    {
      "name": "Guggenheim Museum",
      "namedetails": {"name:en": "Guggenheim Museum"},
      "address": {"country": "United States"},
      "lat": "40.7830",
      "lon": "-73.9590",
      "display_name": "Guggenheim Museum, New York, United States",
      "boundingbox": ["40.78", "40.79", "-73.96", "-73.95"],
    },
    {
      "name": "Guggenheim",
      "address": {"country": "Australia"},
      "lat": "-33.68",
      "lon": "151.22",
      "display_name": "Guggenheim, Terrey Hills, Australia",
      "boundingbox": ["-33.69", "-33.67", "151.21", "151.23"],
    },
    {
      "name": "Guggenheim",
      "address": {"country": "United States"},
      "lat": "44.32",
      "lon": "-74.13",
      "display_name": "Guggenheim, Franklin County, United States",
      "boundingbox": ["44.31", "44.33", "-74.14", "-74.12"],
    },
    {
      "name": "Bilboko Guggenheim museoa",
      "namedetails": {"name:en": "Guggenheim Museum Bilbao"},
      "address": {"country": "Spain"},
      "lat": "43.2688",
      "lon": "-2.9340",
      "display_name": "Bilboko Guggenheim museoa, Bilbao, Spain",
      "boundingbox": ["43.26", "43.27", "-2.94", "-2.93"],
    },
    {
      "name": "Guggenheim",
      "address": {"country": "Russia"},
      "lat": "59.93",
      "lon": "30.33",
      "display_name": "Guggenheim, Saint Petersburg, Russia",
      "boundingbox": ["59.92", "59.94", "30.32", "30.34"],
    },
  ]);

  test('placeSuggestions dedupes same-named candidates and adds a country qualifier', () async {
    final handler = SearchHandler(db, httpClient: mockNominatimFor('nominatim.openstreetmap.org', guggenheimResponse));

    final suggestions = await handler.placeSuggestions('guggenheim');

    expect(
      suggestions,
      equals([
        ('Guggenheim Museum (United States)', 'Guggenheim Museum'),
        ('Guggenheim (Australia)', 'Guggenheim'),
        ('Guggenheim Museum Bilbao (Spain)', 'Guggenheim Museum Bilbao'),
      ]),
      reason: 'the rural-NY service road and the St. Petersburg bar both share the bare name "Guggenheim" with the '
          'Australian path, which appears first, so they dedup away — each surviving suggestion resubmits a '
          'distinct, exactly-matchable query',
    );
  });

  test('placeSuggestions skips the network entirely for a too-short query', () async {
    final handler = SearchHandler(
      db,
      httpClient: MockClient((request) async => throw Exception('should not be called for a 2-char query')),
    );

    final suggestions = await handler.placeSuggestions('ca');

    expect(suggestions, isEmpty);
  });

  test('placeSuggestions returns an empty list, never throws, when Nominatim errors', () async {
    final handler = SearchHandler(
      db,
      httpClient: MockClient((request) async => http.Response('Internal Server Error', 500)),
    );

    final suggestions = await handler.placeSuggestions('guggenheim');

    expect(suggestions, isEmpty);
  });
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/infrastructure/local_server/handlers/search_handler_test.dart`
Expected: FAIL — `The method 'placeSuggestions' isn't defined for the type 'SearchHandler'` (compile error).

- [ ] **Step 3: Write minimal implementation**

In `lib/infrastructure/local_server/handlers/search_handler.dart`, add after the existing `semanticSuggestions` method and its helpers (after the `_embedQuery`/`_cosine` block, before the `// ── Place / bounding-box search ──` section header — i.e. right before `_searchByBbox`):

```dart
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
      final seen = <String>{};
      final out = <(String, String)>[];
      for (final place in places) {
        final name = place.nameEn ?? place.name;
        if (name == null) continue;
        if (!seen.add(name.toLowerCase())) continue;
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

```

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/infrastructure/local_server/handlers/search_handler_test.dart`
Expected: PASS — all tests in the file, including the pre-existing "cat"/"russia"/OCR/semantic-suggestion tests (this file has no per-test isolation beyond `setUp`/`tearDown` on the DB, so a regression in shared code would show up here too).

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/local_server/handlers/search_handler.dart test/infrastructure/local_server/handlers/search_handler_test.dart
git commit -m "$(cat <<'EOF'
feat: add SearchHandler.placeSuggestions for landmark "did you mean"

Landmarks like the Guggenheim Museum fail today's exact-name place
match because their real OSM name carries extra words (e.g. "Bilboko
Guggenheim museoa"). Rather than loosen that exact-match guard --
which exists specifically to reject Nominatim prefix matches like
"cat" -> "Catalunya" -- surface same-named candidates as advisory
suggestions, each carrying its own exactly-matchable resubmit string.
EOF
)"
```

---

### Task 3: Wire `placeSuggestions` into the "did you mean" UI

**Files:**
- Modify: `lib/presentation/pages/search/drift_search.page.dart`

**Interfaces:**
- Consumes: `SearchHandler.placeSuggestions(String) → Future<List<(String, String)>>` and `SearchHandler.semanticSuggestions(String) → Future<List<String>>` (both from Task 2 / pre-existing).
- Produces: `_noResultsSuggestionsProvider` now exposes `List<(String display, String query)>` instead of `List<String>` — no other file reads this provider today (verify with the grep in Step 1 below), so this is a safe, contained type change.

- [ ] **Step 1: Confirm no other call sites depend on the old `List<String>` shape**

Run: `grep -rn "_noResultsSuggestionsProvider" lib/`
Expected: only the two usages already known (the provider definition and its one `ref.watch` in `_SearchNoResults`, both in `drift_search.page.dart`). If this turns up any other file, stop and re-read it before proceeding — this plan assumes it's private (`_`-prefixed) and file-local.

- [ ] **Step 2: Update `_noResultsSuggestionsProvider`**

In `lib/presentation/pages/search/drift_search.page.dart`, replace (currently lines 811-819):

```dart
// Advisory-only "did you mean" candidates for a query that returned no exact/
// translated-term matches. Resolves via embedding similarity (see
// SearchHandler.semanticSuggestions) but never feeds results directly — the
// user picks a suggestion, which re-searches via the deterministic path.
final _noResultsSuggestionsProvider = FutureProvider.autoDispose.family<List<String>, String>((ref, query) async {
  if (query.trim().isEmpty) return [];
  final db = ref.watch(driftProvider);
  return SearchHandler(db).semanticSuggestions(query);
});
```

with:

```dart
// Advisory-only "did you mean" candidates for a query that returned no exact/
// translated-term matches: place names (SearchHandler.placeSuggestions) and
// label names (SearchHandler.semanticSuggestions), merged. Each candidate is
// a (display, query) pair rather than a bare string because a place
// suggestion's displayed text includes a disambiguating country ("Guggenheim
// Museum (United States)") while the resubmitted search text must not --
// only the bare name exactly matches on the deterministic place-search path.
// Label suggestions have no such distinction, so display and query are the
// same string for them. Never feeds results directly — the user picks a
// suggestion, which re-searches via the deterministic path.
final _noResultsSuggestionsProvider =
    FutureProvider.autoDispose.family<List<(String display, String query)>, String>((ref, query) async {
  if (query.trim().isEmpty) return [];
  final db = ref.watch(driftProvider);
  final handler = SearchHandler(db);
  final results = await Future.wait([
    handler.placeSuggestions(query),
    handler.semanticSuggestions(query).then((labels) => labels.map((l) => (l, l)).toList()),
  ]);
  final seen = <String>{};
  final merged = <(String, String)>[];
  for (final list in results) {
    for (final pair in list) {
      if (seen.add(pair.$2.toLowerCase())) merged.add(pair);
    }
  }
  return merged;
});
```

- [ ] **Step 3: Update `_SearchNoResults`'s chip loop**

In the same file, replace (currently lines 858-860):

```dart
                  for (final label in suggestions)
                    ActionChip(label: Text(label), onPressed: () => onSuggestionTap(label)),
```

with:

```dart
                  for (final (display, query) in suggestions)
                    ActionChip(label: Text(display), onPressed: () => onSuggestionTap(query)),
```

No other change needed in `_SearchNoResults.build` — `suggestions` is still read the same way (`ref.watch(_noResultsSuggestionsProvider(query)).valueOrNull ?? const []`), just with the new element type flowing through.

- [ ] **Step 4: Static analysis check**

Run: `flutter analyze lib/presentation/pages/search/drift_search.page.dart`
Expected: no errors (this file has no dedicated widget test today, so static analysis + the manual check in Step 5 are the verification for this task).

- [ ] **Step 5: Manual verification**

Run the app (`flutter run`), open search, type "guggenheim", confirm:
- No direct results (expected — no exact place match).
- A "did you mean" section appears with chips reading like `Guggenheim Museum (United States)` and `Guggenheim Museum Bilbao (Spain)` (exact wording depends on Nominatim's live response at test time).
- Tapping the Bilbao chip puts `Guggenheim Museum Bilbao` (no country) into the search box and re-runs the search.
- If you have a photo geotagged inside that bbox, it now appears; if not, the search legitimately returns zero results (correct — it's a real bbox+polygon lookup against actual GPS data, not a smoke test).
- As a regression check, also search "bilbao" directly and confirm it still returns exactly what it did before this change (whole-city results) — this task must not alter that.

- [ ] **Step 6: Commit**

```bash
git add lib/presentation/pages/search/drift_search.page.dart
git commit -m "$(cat <<'EOF'
feat: surface place-name suggestions in search "did you mean"

Merges SearchHandler.placeSuggestions alongside the existing
semanticSuggestions in the no-results UI. Suggestions now carry a
(display, query) pair so a place chip can show a disambiguating
country while still resubmitting the bare, exactly-matchable name.
EOF
)"
```
