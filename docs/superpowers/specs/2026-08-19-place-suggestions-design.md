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

None of these equal `"guggenheim"`, so today's search returns zero place
results for that query, silently.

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
"cat" → "Catalunya" guard is not touched by this change at all.

### New: `SearchHandler.placeSuggestions(query)`

Mirrors `semanticSuggestions()`'s shape and never-throws contract:

```dart
static const _placeSuggestionLimit = 5;

/// Advisory place-name candidates for [query], for use as "did you mean"
/// suggestions when the deterministic place search above (exact-name match)
/// finds nothing. Never throws; returns an empty list on any failure.
Future<List<String>> placeSuggestions(String query) async {
  final trimmed = query.trim();
  if (trimmed.length < _minPlaceQueryLength) return [];

  try {
    final places = await searchNominatim(trimmed, client: _http);
    final seen = <String>{};
    final out = <String>[];
    for (final place in places) {
      final label = place.nameEn ?? place.name;
      if (label == null) continue;
      if (!seen.add(label.toLowerCase())) continue;
      out.add(label);
      if (out.length >= _placeSuggestionLimit) break;
    }
    return out;
  } catch (e, st) {
    _log.warning('Place suggestions failed: ${e.runtimeType}', null, st);
    return [];
  }
}
```

Reuses the existing `searchNominatim` helper (`lib/utils/nominatim.dart`) —
no new network integration. Preferring `nameEn` over `name` matters here:
the Bilbao museum's native `name` is Basque ("Bilboko Guggenheim museoa"),
which isn't recognizable to the user in the suggestion chip, but its
`nameEn` ("Guggenheim Museum Bilbao") is both readable *and* — because it's
the same string Nominatim itself would report as that candidate's English
name — guaranteed to satisfy `matchesExactName` when resubmitted.

No caching added: this only ever runs on the zero-results path (rare by
definition — most searches match something), so the added Nominatim load is
low. (`_searchByBbox`'s existing cache still covers the common case of the
same query's *auto* bbox lookup running twice.)

### Wire into the existing "did you mean" UI

`_noResultsSuggestionsProvider` in `drift_search.page.dart` currently
returns only `semanticSuggestions(query)`. Extend it to fetch both
concurrently and concatenate, deduped case-insensitively, places first:

```dart
final _noResultsSuggestionsProvider = FutureProvider.autoDispose.family<List<String>, String>((ref, query) async {
  if (query.trim().isEmpty) return [];
  final db = ref.watch(driftProvider);
  final handler = SearchHandler(db);
  final results = await Future.wait([
    handler.placeSuggestions(query),
    handler.semanticSuggestions(query),
  ]);
  final seen = <String>{};
  final merged = <String>[];
  for (final list in results) {
    for (final s in list) {
      if (seen.add(s.toLowerCase())) merged.add(s);
    }
  }
  return merged;
});
```

No new widget, no new chip styling — `_SearchNoResults` already renders
whatever `_noResultsSuggestionsProvider` returns as a `Wrap` of
`ActionChip`s, one tap each re-submitting that exact string as the next
query.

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
   into `SearchHandler` to return a canned Nominatim response containing the
   five Guggenheim candidates above; confirm `placeSuggestions("guggenheim")`
   returns 5 deduped labels in order:
   `["Guggenheim Museum", "Guggenheim", "Guggenheim", "Guggenheim Museum Bilbao", "Guggenheim"]`
   → after case-insensitive dedup: `["Guggenheim Museum", "Guggenheim", "Guggenheim Museum Bilbao"]`.
   The street/bar entries surviving dedup as a bare "Guggenheim" chip is
   expected and harmless — it's advisory text the user must tap, not an
   auto-searched region.
2. **Real check**: search "guggenheim" in the running app, confirm the
   "did you mean" chips appear on the empty-results screen, tap
   "Guggenheim Museum Bilbao", confirm it re-searches and (given a photo with
   GPS inside that bbox) returns that photo.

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
