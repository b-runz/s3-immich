# Place "did you mean" suggestions — Design

## Goal

Let a search like "guggenheim" surface the Guggenheim Museum (Bilbao or
otherwise) as a tappable suggestion, without loosening the exact-name check
that place search currently relies on to avoid false positives (e.g. "cat"
must not resolve to "Catalunya").

## Background

`SearchHandler._searchByBboxUncached()`
(`lib/infrastructure/local_server/handlers/search_handler.dart`) queries
Nominatim, then requires `NominatimPlace.matchesExactName(query)` — the query
must equal `name`/`nameEn`/`nameDa` exactly — before running the bbox/polygon
photo lookup. This exact-equality rule exists specifically to reject
Nominatim's own prefix matching (e.g. "cat" → "Catalunya").

Landmarks routinely fail this check because their OSM name includes extra
words. Confirmed live against Nominatim for "guggenheim":

| `name` | `name:en` | class/type | place |
|---|---|---|---|
| Guggenheim Museum | Guggenheim Museum | tourism/museum | New York |
| Guggenheim | — | highway/path | Sydney suburb |
| Guggenheim | — | highway/service | rural NY |
| Bilboko Guggenheim museoa | Guggenheim Museum Bilbao | tourism/museum | Bilbao |
| Guggenheim | — | amenity/bar | St. Petersburg |

Three of these (the Sydney footpath, the rural-NY service road, the St.
Petersburg bar) are literally named "Guggenheim" — and `matchesExactName()`
is case-insensitive, so the auto-search path actually *does* exact-match
one of them today (whichever Nominatim returns first). The practical
effect is the same as a non-match for almost every user — that candidate's
tiny bbox is empty of their photos — but the failure mode is "silently
matched the wrong irrelevant place," not "no match found." Only the two
real museums (New York, Bilbao) never match at all, because their names
carry extra words.

An earlier direction considered loosening the match to "whole word inside
the name" and unioning every matching candidate's bbox into the live search.
That does fix "guggenheim", but reopens ambiguity: multiple unrelated real
places share that literal name (a street in Sydney, a bar in St. Petersburg),
and auto-including all of them risks pulling in unrelated photos for users
who happen to have geotagged photos near any of those coincidental matches.
Rejected in favor of the design below, which touches none of the existing
matching logic.

The app already has a directly analogous feature for the same problem in a
different domain: `SearchHandler.semanticSuggestions()` returns advisory
label-name strings when the deterministic label/OCR/filename search finds
nothing; the UI (`_SearchNoResults` in
`lib/presentation/pages/search/drift_search.page.dart`) shows them as tap
chips, and tapping one (`onSuggestionTap`) simply puts that exact string
into the search box and resubmits
(`textSearchController.text = label; handleTextSubmitted(label);`,
`drift_search.page.dart:703-706`). This re-search is what actually resolves
the ambiguity: resubmitting `"Guggenheim Museum Bilbao"` matches that one
candidate's `nameEn` exactly, so the existing (unmodified) exact-match bbox
lookup runs for that specific place — no unioning, no new false-positive
surface.

## Design

### No change to the auto-search path

`NominatimPlace.matchesExactName()` and `_searchByBboxUncached()` are
untouched. "Bilbao", "Denmark", etc. keep behaving exactly as today, and the
"cat" → "Catalunya" guard is not touched by this change at all. The
`searchNominatim()` call made by the existing auto-search path
(`_searchByBboxUncached`) passes no new parameters, so its request string —
and therefore its results — are byte-for-byte identical to today.

### Suggestions need a display string *and* a search string

The museum name alone is ambiguous — "Guggenheim Museum" resolves to New
York, Bilbao, or Venice depending on which candidate Nominatim returns, and
a bare "Guggenheim Museum" chip doesn't tell the user which. So the chip
text needs a country qualifier: `"Guggenheim Museum (United States)"`.

But the *tap* mechanism (`onSuggestionTap` in `drift_search.page.dart`)
works by resubmitting the chip's text verbatim as the next search query,
and that resubmitted text is what has to satisfy `matchesExactName()` for
the auto-search path to find anything. `"Guggenheim Museum (United States)"`
matches no candidate's `name`/`nameEn`/`nameDa` — appending the country
would silently break the exact tap-to-resolve mechanism this whole feature
depends on.

So a place suggestion is a `(display, query)` pair, not a single string:
the chip shows `display` (name + country) but taps resubmit `query` (the
bare name that Nominatim will actually re-match exactly).

### Country data: a separate, scoped Nominatim request

Confirmed live: Nominatim only includes address components when
`addressdetails=1` is passed, and without an explicit `accept-language`,
country names come back localized to the place itself (`"España"`,
`"Россия"`) rather than English:

```
q=Guggenheim&addressdetails=1            → address.country = "España", "Россия", ...
q=Guggenheim&addressdetails=1&accept-language=en → address.country = "Spain", "Russia", ...
```

`accept-language=en` also shifts the top-level `name` field to English
(confirmed: Bilbao's `name` becomes `"Guggenheim Museum Bilbao"` instead of
the Basque `"Bilboko Guggenheim museoa"`). That's fine for suggestions,
which don't rely on `name` being in its native language — but it's exactly
the kind of behavior change the auto-search path should not silently
inherit. So both params are added as **optional, off-by-default** arguments
to the shared `searchNominatim()` helper, and only `placeSuggestions()`
passes them:

```dart
// lib/utils/nominatim.dart
Future<List<NominatimPlace>> searchNominatim(
  String query, {
  http.Client? client,
  bool addressDetails = false,
  String? acceptLanguage,
}) async {
  ...
  final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
    'q': query,
    'format': 'json',
    'limit': '5',
    'polygon_geojson': '1',
    'namedetails': '1',
    'polygon_threshold': '0.01',
    if (addressDetails) 'addressdetails': '1',
    if (acceptLanguage != null) 'accept-language': acceptLanguage,
  });
  ...
}
```

`NominatimPlace` gains a `country` field, parsed only when present:

```dart
final String? country; // from address.country; null unless addressDetails was requested

// in fromJson:
country: (json['address'] as Map<String, dynamic>?)?['country'] as String?,
```

### `SearchHandler.placeSuggestions(query)`

```dart
static const _placeSuggestionLimit = 5;

/// Advisory (display, query) pairs for [query], for use as "did you mean"
/// suggestions when the deterministic place search above (exact-name match)
/// finds nothing. `query` is always resubmittable — it's the bare name
/// Nominatim itself will exact-match. Never throws; returns an empty list on
/// any failure.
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

Dedup is keyed on `name` (the resubmit value), not `display` — two
candidates that happen to share a bare name but differ only by an
unresolved country would otherwise produce two chips that resubmit the
exact same query.

No caching added: this only ever runs on the zero-results path (rare by
definition — most searches match something), so the added Nominatim load is
low. (`_searchByBbox`'s existing cache still covers the common case of the
same query's *auto* bbox lookup running twice.)

### Wire into the existing "did you mean" UI

`_noResultsSuggestionsProvider` and `_SearchNoResults` in
`drift_search.page.dart` currently work in plain `String`s — the display
text and the resubmit value are the same thing for label suggestions. Both
need to move to the `(display, query)` shape so a place suggestion's chip
text and tap value can differ:

```dart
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

`semanticSuggestions()` itself is untouched (still returns `List<String>`,
still used as-is anywhere else it might be called) — the `.map((l) => (l,
l))` adapts it to the shared pair shape only at this call site.

`_SearchNoResults`'s chip loop changes from:
```dart
for (final label in suggestions)
  ActionChip(label: Text(label), onPressed: () => onSuggestionTap(label)),
```
to:
```dart
for (final (display, query) in suggestions)
  ActionChip(label: Text(display), onPressed: () => onSuggestionTap(query)),
```
No new widget, no new chip styling — same `Wrap` of `ActionChip`s, just
fed a pair instead of a bare string.

## Error handling

Same posture as every other sub-query in `_search()` and as
`semanticSuggestions()` itself: `placeSuggestions()` never throws — a
Nominatim timeout, network error, or empty result list all degrade to an
empty suggestion list, which the UI already handles (no "did you mean"
section rendered at all when the list is empty).

## Testing

No committed unit test suite, consistent with this project's established
approach for search/suggestion features (see
`docs/superpowers/specs/2026-07-30-semantic-label-search-design.md`'s
Testing section).

1. **Ephemeral mocked check** (not committed): stub the `http.Client` passed
   into `SearchHandler` to return a canned Nominatim response shaped like
   the five live Guggenheim candidates above (with `address.country` set as
   confirmed with `accept-language=en`); confirm
   `placeSuggestions("guggenheim")` returns, in order:
   ```
   [("Guggenheim Museum (United States)", "Guggenheim Museum"),
    ("Guggenheim (Australia)", "Guggenheim"),
    ("Guggenheim Museum Bilbao (Spain)", "Guggenheim Museum Bilbao")]
   ```
   The rural-NY service road and the St. Petersburg bar both dedup away
   (same bare `name`, "Guggenheim", as the Australian path, which appears
   first) — three chips from five raw candidates, each resubmitting a
   distinct, exactly-matchable query.
2. **Real check**: search "guggenheim" in the running app, confirm the
   "did you mean" chips read like `"Guggenheim Museum Bilbao (Spain)"`, tap
   it, confirm the search box now shows `"Guggenheim Museum Bilbao"` (no
   country) and re-searches, returning any photo whose GPS falls inside that
   bbox.

## Out of scope

- Any change to `matchesExactName` or the auto-search bbox/polygon logic —
  deliberately untouched; see Background for why the union-based
  alternative was rejected.
- Caching `placeSuggestions()`'s Nominatim call — only runs on the rare
  zero-results path; add a cache later only if this proves to matter.
- Distinguishing landmark POIs from incidental same-name streets/bars (e.g.
  by Nominatim `class`/`type`) in the suggestion list — harmless as advisory
  text the user must actively tap; not worth the added complexity here.
- Bilbao's "whole city" bbox behavior — confirmed with the user as expected,
  not a bug; out of scope for this design.
- Suppressing the country suffix when it's already redundant with the name
  (e.g. `"Guggenheim Museum Bilbao (Spain)"` names the city already). Always
  appending is simpler and the redundancy is harmless; only worth revisiting
  if real suggestion chips look cluttered in practice.
- Localizing the country name to the app's other supported language
  (Danish) — `acceptLanguage: 'en'` is hardcoded, matching this file's
  existing hardcoded `_translateSourceLanguage = 'da'` precedent of picking
  one fixed language rather than detecting the user's locale.
