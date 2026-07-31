# Bilingual semantic label search — Design

## Goal

Let the search box match photo labels on *meaning*, not just substring, and
accept either English or Danish input (e.g. typing "hund" finds photos
labeled "Dog"). Do this without shipping a vector DB for two full language
vocabularies — the label vocabulary itself (whatever Cloud Vision, or any
future labeler, actually assigns across the library) is small and closed, so
only *that* needs embedding.

This spec is scoped to the search feature only. It does not touch which
labeler produces label text — that's `docs/superpowers/specs/2026-07-29-gcv-takeout-labeling-design.md`
(PC) and `docs/superpowers/specs/2026-07-30-gcv-inapp-labeling-design.md`
(mobile), both already merged/in progress. This spec is a pure consumer of
whatever ends up in `asset_label_entity(asset_id, label, source, confidence)`
— it works the same whether a label came from ML Kit, CLIP, RAM, or Cloud
Vision.

## Background

- `SearchHandler._search()` (`lib/infrastructure/local_server/handlers/search_handler.dart`)
  currently matches labels with `WHERE LOWER(ale.label) LIKE '%query%'` —
  English-only substring matching, no semantic fuzziness.
- Cloud Vision's label detection response includes a Knowledge Graph `mid`
  per label, which would have allowed authoritative per-concept translation.
  Neither the PC nor mobile GCV labeling spec captures it — both map
  straight to `AssetLabel(label: description, confidence: score)`. This spec
  does not depend on `mid` existing; it works from the label text alone.
- The app will require network connectivity to search (confirmed by user) —
  this rules out needing an on-device embedding model. A single small cloud
  call per search is acceptable.
- `GcvConfig` (`lib/services/gcv/gcv_config.dart`, per the in-app GCV spec)
  already stores a Google Cloud API key entered once at first launch
  (`S3SetupPage`), used today for the Cloud Vision REST call
  (`vision.googleapis.com/v1/images:annotate?key=<apiKey>`). This spec reuses
  that same key for a Gemini embedding REST call, provided the "Generative
  Language API" is enabled on the same Google Cloud project as Cloud Vision
  — an operational step in Google Cloud Console, not a code change. If the
  key is restricted to specific APIs, Generative Language API must be added
  to that restriction list.
- `asset_label_entity` has a documented history of runaway growth (see
  `memory/project_gotchas.md`: 10M+ rows from a missing dedup constraint,
  fixed 2026-07-29) — any new query against it needs to not reintroduce that
  risk. The new table this spec adds is keyed by *distinct label text*, not
  per-asset, so it stays small (bounded by vocabulary size, not photo count)
  regardless of library growth.
- **Dependency on an unmerged spec:** `GcvConfig` (`lib/services/gcv/gcv_config.dart`)
  does not exist in the codebase yet — `docs/superpowers/specs/2026-07-30-gcv-inapp-labeling-design.md`
  is written but has no implementation plan yet (`docs/superpowers/plans/`
  has no matching file). This spec's mobile-side tasks (Sections 2 and 4)
  read `GcvConfig.load().apiKey` and therefore must be sequenced after that
  plan is written and implemented — either as later tasks in the same
  implementation plan, or as a separate plan explicitly blocked on it. The
  PC-side tasks (Section 2's Python half, Section 1's `db_builder.py` DDL)
  have no such dependency and could be implemented independently.

## Architecture

A new local table, `label_embedding_entity`, caches one embedding vector per
distinct label string ever written to `asset_label_entity`, resolved lazily
via Gemini's embedding API. At search time, the typed query — in either
language — is embedded the same way and cosine-matched against that small
table; matching labels feed into the existing `asset_label_entity` lookup.
No translation step, no dictionary, no on-device model: cross-lingual
matching falls directly out of using a multilingual embedding model for
both the stored labels and the live query.

This is purely additive. The existing substring `LIKE` search in
`SearchHandler._search()` is untouched and keeps working exactly as today,
offline included. The semantic step only adds results on top; if it fails
(no key configured, no network, API error, empty table) the rest of search
is unaffected.

## Section 1: Schema

```sql
CREATE TABLE IF NOT EXISTS label_embedding_entity (
  label       TEXT PRIMARY KEY,   -- LOWER() of the label text as stored in asset_label_entity
  embedding   BLOB NOT NULL,      -- float32[768], little-endian, via Float32List.buffer
  model       TEXT NOT NULL,      -- e.g. 'gemini-embedding-001' — guards against mixing incompatible vectors if the model ever changes
  resolved_at INTEGER NOT NULL    -- epoch ms
);
```

768 dimensions (Gemini's `gemini-embedding-001` supports a configurable
`output_dimensionality`; 768 is Google's documented recommended value below
the 3072 default) at 4 bytes/float ≈ 3KB/row. Even at 2,000 distinct labels
(well above what a personal library's label vocabulary is likely to reach)
that's ~6MB — no sidecar-file split needed, unlike the face-embedding case
in `docs/superpowers/specs/2026-07-30-face-vector-sidecar-design.md`, whose
problem was per-face (i.e. per-photo) row growth. This table's row count is
bounded by *distinct label text*, which grows far slower than photo count
and saturates once the labeler's vocabulary has been seen once.

Files changed:
- `lib/infrastructure/ml/label_ml_schema.dart` — `ensureSchema` adds
  `CREATE TABLE IF NOT EXISTS label_embedding_entity` (as above) and a new
  expression index:
  ```sql
  CREATE INDEX IF NOT EXISTS idx_asset_label_label_lower
  ON asset_label_entity(LOWER(label));
  ```
  (speeds up the semantic step's final lookup — see Section 4 — and is
  justified given this table's documented history of slow queries once it
  grows large).
- `takeout-importer/db_builder.py` — same `CREATE TABLE IF NOT EXISTS
  label_embedding_entity` DDL added to whatever function creates the schema
  (mirrors `asset_label_entity`'s DDL already there).

## Section 2: Resolution (write path)

A label is "resolved" once it has a row in `label_embedding_entity`.
Resolution means: call Gemini's `embedContent` once for that label string,
store the resulting vector. This runs wherever a label is written, on both
platforms, independent of which labeler produced it.

**Mobile** — new file `lib/infrastructure/ml/label_embedder.dart`:

```dart
class LabelEmbedder {
  final Drift _db;
  final http.Client _http;
  LabelEmbedder(this._db, this._http);

  Future<void> resolve(Iterable<String> labels) async {
    final apiKey = (await GcvConfig.load())?.apiKey;
    if (apiKey == null) return;

    for (final raw in labels) {
      final label = raw.toLowerCase();
      final existing = await _db.customSelect(
        'SELECT 1 FROM label_embedding_entity WHERE label = ?',
        variables: [Variable.withString(label)],
      ).get();
      if (existing.isNotEmpty) continue;

      try {
        final resp = await _http.post(
          Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key=$apiKey',
          ),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'content': {'parts': [{'text': label}]},
            'outputDimensionality': 768,
          }),
        );
        if (resp.statusCode != 200) continue;
        final values = (jsonDecode(resp.body)['embedding']['values'] as List)
            .cast<num>().map((v) => v.toDouble()).toList();
        final bytes = Float32List.fromList(values).buffer.asUint8List();
        await _db.customStatement(
          'INSERT OR IGNORE INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)',
          [label, bytes, 'gemini-embedding-001', DateTime.now().millisecondsSinceEpoch],
        );
      } catch (_) {
        // Best-effort: a label that fails to resolve just stays unresolved
        // and gets retried the next time it's written for another asset.
      }
    }
  }
}
```

Call site: `MlWorkerService._drain()`
(`lib/infrastructure/ml/ml_worker.service.dart`), immediately after the
existing `await _labelRepo.replaceLabels(assetId, [...gcvLabels,
...docLabels]);` line, add:
```dart
unawaited(_labelEmbedder.resolve([...gcvLabels, ...docLabels].map((l) => l.label)));
```
Fire-and-forget (`unawaited`) — resolution is not on the critical path for
marking `labels_processed`, and a failed/slow embed call must not delay or
block the upload pipeline the way the labeling call itself is allowed to
(labeling failure already blocks `labels_processed`; embedding failure
should not compound that).

**PC** — new file `takeout-importer/label_embedder.py`:

```python
import os
import sqlite3
import requests


def resolve(conn: sqlite3.Connection, labels: list[str]) -> None:
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        return

    for raw in labels:
        label = raw.lower()
        existing = conn.execute(
            "SELECT 1 FROM label_embedding_entity WHERE label = ?", (label,)
        ).fetchone()
        if existing:
            continue

        try:
            resp = requests.post(
                f"https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key={api_key}",
                json={
                    "content": {"parts": [{"text": label}]},
                    "outputDimensionality": 768,
                },
                timeout=10,
            )
            resp.raise_for_status()
            values = resp.json()["embedding"]["values"]
        except Exception:
            continue

        import struct
        blob = struct.pack(f"<{len(values)}f", *values)
        conn.execute(
            "INSERT OR IGNORE INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)",
            (label, blob, "gemini-embedding-001", int(__import__("time").time() * 1000)),
        )
```

Call site: `db_builder.py`'s `TakeoutDb.insert_label(asset_id, label,
confidence)` — after the existing `INSERT INTO asset_label_entity` call,
add `label_embedder.resolve(self._conn, [label])`. Since `insert_label` is
the single write path used by `migrate.py` Phase 3 (the only active
GCV-labeling call site per the takeout-labeling spec), this covers the PC
side without touching `migrate.py` itself.

`requests>=2.31` is added to `requirements.txt`'s "Core — always required"
section (not currently a direct dependency — `google-cloud-vision`'s own
HTTP usage is internal to its client and shouldn't be relied on
transitively). `GEMINI_API_KEY` is added to `.env.example`:
```
# Same value as your Cloud Vision API key, provided "Generative Language
# API" is enabled on that key's Google Cloud project — used to resolve
# bilingual/semantic label search embeddings.
GEMINI_API_KEY=
```

## Section 3: Sync

`label_embedding_entity` rows are deterministic given `(label, model)`, so
merge is a simple `INSERT OR IGNORE` keyed on the primary key `label` —
same shape as the existing `store_entity` merge.

Files changed:
- `lib/services/db_sync.service.dart` — `_mergeRemoteDb` gains:
  ```sql
  INSERT OR IGNORE INTO label_embedding_entity
  SELECT * FROM remote.label_embedding_entity;
  ```
  added alongside the existing `asset_label_entity` merge line.

## Section 4: Query flow

`SearchHandler` gains a constructor-injected `final http.Client _http;`
(defaulting to `http.Client()` at the call site that constructs
`SearchHandler` today, overridable in tests) — needed for the mocked check
in Testing below. `SearchHandler._search()`
(`lib/infrastructure/local_server/handlers/search_handler.dart`) gains a new
concurrent step, `_searchBySemanticLabel(query)`, following the exact same
pattern already used for `_searchByBbox` (kicked off concurrently, awaited
with a timeout, merged into `remoteIds` without blocking the rest of the
function):

```dart
static const _semanticTimeout = Duration(seconds: 3);
static const _semanticThreshold = 0.6;

Future<Set<String>> _searchBySemanticLabel(String query) async {
  final apiKey = (await GcvConfig.load())?.apiKey;
  if (apiKey == null) return {};

  final resp = await _http.post(
    Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key=$apiKey',
    ),
    headers: {'content-type': 'application/json'},
    body: jsonEncode({
      'content': {'parts': [{'text': query}]},
      'outputDimensionality': 768,
    }),
  );
  if (resp.statusCode != 200) return {};
  final queryVec = (jsonDecode(resp.body)['embedding']['values'] as List)
      .cast<num>().map((v) => v.toDouble()).toList();

  final rows = await _db.customSelect('SELECT label, embedding FROM label_embedding_entity').get();
  final scored = <(String, double)>[];
  for (final r in rows) {
    final vec = Float32List.view((r.data['embedding'] as Uint8List).buffer);
    scored.add((r.data['label'] as String, _cosine(queryVec, vec)));
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  final matchedLabels = scored
      .where((s) => s.$2 >= _semanticThreshold)
      .take(20)
      .map((s) => s.$1)
      .toList();
  if (matchedLabels.isEmpty) return {};

  final ph = matchedLabels.map((_) => '?').join(',');
  final assetRows = await _db.customSelect(
    '''SELECT DISTINCT ale.asset_id FROM asset_label_entity ale
       JOIN remote_asset_entity r ON r.id = ale.asset_id
       WHERE LOWER(ale.label) IN ($ph) AND r.deleted_at IS NULL''',
    variables: matchedLabels.map(Variable.withString).toList(),
  ).get();
  return assetRows.map((r) => r.data['asset_id'] as String).toSet();
}

double _cosine(List<double> a, List<double> b) {
  double dot = 0, na = 0, nb = 0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    na += a[i] * a[i];
    nb += b[i] * b[i];
  }
  return dot / (sqrt(na) * sqrt(nb));
}
```

Wired into `_search()` the same way `bboxFuture` is: started concurrently
with the existing label/filename queries, awaited with `.timeout(_semanticTimeout)`
inside a `try`/`on TimeoutException`, and its results added into `remoteIds`
(deduped via the existing `seenIds` set) before the final `_pageSize` cap.

No `compute()` isolate offload for the cosine loop — row count is bounded
by distinct label vocabulary (low thousands at most), the same reasoning
`docs/superpowers/specs/2026-07-30-face-vector-sidecar-design.md` used to
skip an ANN index for face vectors at a much larger scale.

## Section 5: Error handling

Every new failure mode degrades to "this step contributes zero results,"
matching every other sub-query in `_search()` (each already wrapped in its
own `try`/`catch` that logs and continues):
- No `GcvConfig` configured → skip immediately, no network call attempted.
- Network error / non-200 / timeout on the query embed call → caught, logged,
  semantic step contributes nothing.
- `label_embedding_entity` empty (no labels resolved yet) → loop is a no-op,
  contributes nothing.
- Resolution failures (Section 2) are silently swallowed per-label; an
  unresolved label is retried the next time any asset writes that same
  label text again (mobile) or on the next `db_builder.py` run touching that
  label (PC) — no persisted "failed" state, no backoff.

## Testing

No committed unit test suite, consistent with the two GCV labeling specs'
established approach in this project (both explicitly skip committed tests
in favor of ephemeral mocked checks + real manual verification).

1. **Ephemeral mocked check** (mobile, not committed): stub the `http.Client`
   passed into `LabelEmbedder`/`SearchHandler` to return a canned
   `embedContent` response, confirm `_cosine` ranks a synthetic "hund" query
   vector above an unrelated label's vector.
2. **Ephemeral mocked check** (PC, not committed): same shape, mock
   `requests.post` in `label_embedder.py`, confirm `INSERT OR IGNORE` writes
   the expected blob.
3. **Real check**: with a real API key configured (already required by the
   in-app GCV labeling spec), search for a Danish word matching an existing
   English label (e.g. "hund" when a "Dog" label exists) and confirm the
   asset appears in results; verify via the same ADB + sqlite3 inspection
   process documented in `memory/project_gotchas.md` that
   `label_embedding_entity` is actually populating.

## Open questions / follow-up (blocked on network access)

Section 2's PC-side `label_embedder.py` as specced calls `embedContent` once
per label, in a loop — for a full backfill of an existing takeout library's
label vocabulary (up to ~2,000 distinct labels per the Section 1 sizing
estimate), that's ~2,000 individual HTTP round-trips. Gemini's API has a
batch endpoint that should replace this for the one-time backfill case:

```
POST https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:batchEmbedContents
{"requests": [{"model": "models/gemini-embedding-001", "content": {"parts":[{"text": "..."}]}}, ...]}
```

(shape confirmed via Google's own cookbook example, retrieved via web search
— see Sources below.) There's also reportedly a separate async Batch API for
embeddings (submit-and-poll, typically at a cost discount vs. synchronous
calls) that may be a better fit for a large one-time backfill than
`batchEmbedContents`.

**This machine can't verify the details** — `ai.google.dev` and
`generativelanguage.googleapis.com` are both blocked by this device's
Microsoft Defender for Endpoint policy (it's Azure AD/Intune-managed,
tamper-protected, and the block persists across networks since it's
enforced on the device/identity, not the wifi). Before implementing, verify
from an unrestricted machine:

1. Exact request/response shape and field names for `batchEmbedContents`
   (the shape above is unconfirmed beyond a cookbook snippet).
2. Max texts per `batchEmbedContents` call and any per-call token limit —
   determines the chunking loop size for a 2,000-label backfill.
3. Whether the async Batch API supports embeddings, what discount (if any)
   it offers over synchronous calls, and its submit/poll mechanics.
4. Current price per token for `gemini-embedding-001` and whether the free
   tier quota fully covers this project's volume (one-time backfill of
   ~2,000 short labels, plus on the order of 1 query/month thereafter) —
   needed to decide if the cost/complexity of batching is even worth it
   before optimizing.

Once verified: update `label_embedder.py`'s `resolve()` (PC) to batch the
backfill call(s) via whichever endpoint wins, chunked to the confirmed
per-call limit. The mobile-side `LabelEmbedder.resolve()` can stay
one-at-a-time — it only ever resolves the handful of new labels attached to
whatever asset was just processed, not a full-library backfill, so batching
there isn't worth the added complexity.

Sources:
- [Embeddings | Gemini API | Google AI for Developers](https://ai.google.dev/api/embeddings)
- [Batch API | Gemini API | Google AI for Developers](https://ai.google.dev/api/batch-api)
- [Gemini Batch API now supports Embeddings and OpenAI Compatibility - Google Developers Blog](https://developers.googleblog.com/gemini-batch-api-now-supports-embeddings-and-openai-compatibility/)
- [cookbook/quickstarts/rest/Embeddings_REST.ipynb](https://github.com/google-gemini/cookbook/blob/main/quickstarts/rest/Embeddings_REST.ipynb)

## Out of scope

- Which labeler produces label text (Cloud Vision vs. ML Kit vs. CLIP/RAM) —
  covered by the two existing GCV labeling specs.
- Knowledge Graph `mid`-based translation — not captured by either labeling
  pipeline, not needed by this design.
- An on-device embedding model — ruled out since search already requires
  network.
- A user-facing similarity threshold setting — `_semanticThreshold = 0.6` is
  a hardcoded constant; revisit only if real-world results look wrong.
- Retry/backoff for resolution failures — an unresolved label is naturally
  retried next time it's written (mobile) or next importer run (PC); no
  bespoke retry queue.
- Cleanup of `label_embedding_entity` rows if a label is fully removed from
  the library (e.g. all assets with that label deleted) — orphaned rows are
  harmless (a few KB each), not worth the bookkeeping.
