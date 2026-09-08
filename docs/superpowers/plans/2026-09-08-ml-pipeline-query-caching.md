# ML Pipeline Query Caching Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Tasks describe exact files, exact method/field names, and exact expected behavior in prose — write the actual test and implementation code yourself from that description; no implementation is pre-written here.

**Goal:** Fix three confirmed query inefficiencies found during a manual review of the local-db query catalog: `PersonClustering.assignFace` and `MlWorkerService._knownPersonIds` each reload an entire table from scratch on every single face processed during a scan, and `AssetLabelRepository.getAllLabels` runs a second per-label query to resolve a cover asset that could be folded into its existing grouped query.

**Architecture:** For the two ML-pipeline reloads, add a lazily-populated, self-maintained in-memory cache to each class — loaded once on first use, then kept in sync on every write that class itself makes. This is safe (not just fast) because in both cases nothing outside the class in question can ever write to the table being cached: `vectors.cluster_centroids` lives in the `vectors` ATTACHed database, which is never touched by `gallery_sync.service.dart`'s pull-union (only `gallery_asset`/`gallery_label`/`gallery_face`/`person`/`album`/`gallery_album_asset`/`label_embedding` are unioned — see `_unionedTables`), so `PersonClustering.putClusterCentroid` is the only writer of centroids anywhere in the app. `person` rows *can* arrive via `pull()` from another device, but a remote-origin person can never be the value `PersonClustering.assignFace` returns (it can't match as a centroid — it has none locally — and it can't collide with a freshly-minted UUID), so `MlWorkerService`'s cache of "ids seen before this call" stays correct even if `pull()` adds rows behind its back. No reset-per-scan-session or event-based invalidation is needed for either cache. For `getAllLabels`, no caching is involved — it's a straight query-shape fix.

**Tech Stack:** Dart, Drift (SQLite), `flutter_test`, `mocktail`.

## Global Constraints

- Both caches are lazily populated (loaded on first access, not eagerly in the constructor) and self-maintained — updated in the same method that performs the write that would otherwise make them stale, never invalidated wholesale.
- Neither cache needs any external invalidation hook (no `GalleryDataChangedEvent` listener, no reset method tied to scan-session boundaries) — see the Architecture section above for why. If an implementer's own analysis contradicts this (finds a path that writes `vectors.cluster_centroids` from outside `PersonClustering`, or a way a remote-origin `person` row could be returned by `assignFace`), stop and report it rather than proceeding — that would invalidate this plan's safety argument.
- `PersonClustering`/`MlWorkerService` are assumed to run as a single instance at a time (no two workers processing faces concurrently against the same database). If an implementer finds evidence of a second concurrent instance (e.g. a second background isolate also constructing `MlWorkerService`), stop and report it — the caching design does not cover that case.
- No public method signatures change on any of the three classes.

---

### Task 1: `PersonClustering` — cache `vectors.cluster_centroids`

**Files:**
- Modify: `lib/infrastructure/ml/person_clustering.dart`
- Test: `test/infrastructure/ml/person_clustering_test.dart` (already exists — has an in-memory `Drift`/`VectorStore` harness with no mocks needed)

**Interfaces:** No signature changes to `assignFace(String faceId, Float32List embedding)` or `_recomputeCentroid` (private).

- [ ] **Step 1: Write a failing test first**

  Add a test using Drift's `QueryInterceptor` (see `package:drift/drift.dart`'s `ApplyInterceptor.interceptWith` extension — wraps a `QueryExecutor`, override `runSelect` to count calls whose SQL contains `'cluster_centroids'`) wired into the `setUp`'s `NativeDatabase.memory()` before constructing `PersonClustering`. Test: seed two assets/face rows, call `assignFace` three times (mix of similar and dissimilar embeddings, matching the existing test fixtures' `vecA`/`vecASimilar`/`vecOrthogonal` pattern), then assert the counted `cluster_centroids`-referencing `SELECT` ran exactly once across all three calls (the `INSERT ... ON CONFLICT` writes in `VectorStore.putClusterCentroid` also reference the table name in their SQL text — either exclude `INSERT`/upsert statements from the count, or count only `SELECT person_id, embedding FROM vectors.cluster_centroids` specifically, whichever is less brittle; use your judgment and say which you picked).

- [ ] **Step 2: Run the test, verify it fails**

  Run: `flutter test test/infrastructure/ml/person_clustering_test.dart`
  Expected: FAIL — today each `assignFace` call re-queries centroids, so the count would be 3, not 1.

- [ ] **Step 3: Implement the cache**

  Add a field `Map<String, Float32List>? _centroidCache;`. Add a private method that lazily populates and returns it (load via the existing `SELECT person_id, embedding FROM vectors.cluster_centroids` query — same byte-alignment copy `_embedding`-style helpers already use elsewhere in this file for turning a raw BLOB into a `Float32List` — cache the result, return it on every subsequent call without querying). Replace `assignFace`'s direct `centroidRows` query (currently line ~60) with a call to this method, and iterate its entries instead of raw rows.

  Update the cache on every local mutation of `cluster_centroids` this class makes, so it never goes stale relative to its own writes:
  - After minting a brand-new person and calling `_vectors.putClusterCentroid(winningPersonId, embedding)` (currently line ~87), also record that same `(winningPersonId, embedding)` pair into the cache map.
  - After `_recomputeCentroid` calls `_vectors.putClusterCentroid(personId, sum)` (currently line ~145), also record `(personId, sum)` into the cache map.

  Both call sites are guaranteed to run only after the cache has already been populated (by the point either runs, `assignFace` has already loaded it to do the comparison), so a bare map write is sufficient — no need to guard against a null cache at these two points.

- [ ] **Step 4: Run the test, verify it passes**

  Run: `flutter test test/infrastructure/ml/person_clustering_test.dart`
  Expected: PASS — all existing tests plus the new one.

- [ ] **Step 5: Commit**

  Commit message: `perf: cache vectors.cluster_centroids across assignFace calls`

---

### Task 2: `MlWorkerService` — cache known `person` ids

**Files:**
- Modify: `lib/infrastructure/ml/ml_worker.service.dart`
- New test: `test/infrastructure/ml/ml_worker_service_test.dart` (does not exist yet — this class has zero test coverage today)

**Interfaces:** No signature changes to any public method. `_knownPersonIds` is private; expose it for testing via `@visibleForTesting` (same pattern this file already uses for `queue`/`yieldInterval`) rather than testing it indirectly through the full `_drain()` pipeline — the caching behavior doesn't depend on face detection/embedding/labeling at all, so a test that exercises the whole pipeline just to reach this one method would need six ML-component mocks stubbed for no reason.

- [ ] **Step 1: Write the new test file, test-first**

  Construct `MlWorkerService` with mocktail `Mock` instances for all six ML/S3 dependencies (`OnDeviceFaceDetector`, `OnDeviceFaceEmbedder`, `OnDeviceTextRecognizer`, `GcvImageLabeler`, `LabelEmbedder`, `S3Service` — none need any stubbing for this test, since the test calls the cache-exposing method directly rather than running `_drain()`) and a real in-memory `Drift` db for the last two constructor args. Wire the same `QueryInterceptor` counting technique as Task 1 (count `SELECT`s referencing `FROM person` specifically — be careful not to also match `person_clustering.dart`'s own `person`-referencing queries if this test also exercises clustering; it shouldn't need to). Test: seed two rows directly into `person` via Drift, call the visible-for-testing accessor for `_knownPersonIds()` three times, assert the underlying `SELECT` ran exactly once and every call returned the same two ids.

  Add a second test: after the first cached load, directly call the (also `@visibleForTesting`-exposed, or via the same accessor after an internal add) mechanism that represents "a new person was just inserted by this class" and confirm the cached set reflects it on the next read without re-querying — this is the "kept in sync on write" half of the behavior, not just "loads once."

- [ ] **Step 2: Run the test, verify it fails**

  Run: `flutter test test/infrastructure/ml/ml_worker_service_test.dart`
  Expected: FAIL — `_knownPersonIds` doesn't exist as a visible-for-testing accessor yet, and/or the query runs every time.

- [ ] **Step 3: Implement the cache**

  Add a field `Set<String>? _knownPersonIdsCache;`. Rewrite `_knownPersonIds()` (currently lines 298-301) to lazily populate and return this cache instead of querying every call.

  Update the cache at both places in this file that can introduce a person id it doesn't yet know about:
  - In `_detectAndAssignFace`'s embedder-available branch (currently around line 278), immediately after `final personId = await _clustering.assignFace(faceId, embedding);`, add `personId` to `_knownPersonIdsCache` (guard for null — if nothing has loaded the cache yet at this point, since `existingBefore` was just computed via `_knownPersonIds()` a line earlier, the cache is already non-null here; a bare non-null add is fine, but write it defensively with `?.add(...)` anyway in case a future edit reorders these lines).
  - In the no-embedder fallback branch (currently around lines 288-291), immediately after `await _db.customStatement("INSERT INTO person ...", [personId]);`, add `personId` to `_knownPersonIdsCache` with `?.add(...)` (this branch never calls `_knownPersonIds()` itself, so the cache may still be null here — the `?.` is load-bearing, not defensive, in this branch).

- [ ] **Step 4: Run the test, verify it passes**

  Run: `flutter test test/infrastructure/ml/ml_worker_service_test.dart`
  Expected: PASS.

- [ ] **Step 5: Commit**

  Commit message: `perf: cache known person ids across MlWorkerService's face-processing loop`

---

### Task 3: `AssetLabelRepository.getAllLabels` — fold the cover-asset lookup into one query

**Files:**
- Modify: `lib/infrastructure/repositories/asset_label.repository.dart`
- New test: `test/infrastructure/repositories/asset_label_repository_test.dart` (does not exist yet)

**Interfaces:** No signature change to `getAllLabels({double minConfidence = 0.7})` — same `Future<List<LabelSummary>>` return type.

- [ ] **Step 1: Write the new test file, test-first**

  Follow `test/infrastructure/db/asset_writer_test.dart`'s harness pattern (in-memory `Drift`, `ensureFts`, `AssetWriter`/raw `gallery_label` inserts to seed fixtures — this class has no writer method of its own for labels beyond what `AssetWriter.setLabels`/`upsertAsset` already provide, so seed via those). Cover: multiple assets sharing one label (count and cover resolve correctly, cover is the most-recently-inserted row per the existing `ORDER BY rowid DESC` rule); a label whose only members have no `remote_key` yet (`coverAssetId` is `null`, matching the existing empty-string-to-null rule); the `minConfidence` filter excluding a low-confidence row; results ordered by count descending (existing behavior, must not regress).

- [ ] **Step 2: Run the test, verify it fails or passes for the wrong reason**

  Run: `flutter test test/infrastructure/repositories/asset_label_repository_test.dart`
  Expected: PASS today (the current N+1 implementation is already correct, just inefficient) — this test file exists purely to pin behavior before the rewrite, not to expose a bug. Confirm it passes against the *current* code before touching `getAllLabels`, so a later regression is caught by this same suite.

- [ ] **Step 3: Rewrite the query**

  Wrap the existing query (currently lines 63-70) as a subquery, and resolve `remote_key` via one `LEFT JOIN` against `gallery_asset` on the subquery's `cover_checksum`, instead of a second per-row `customSelect` inside the `for` loop (currently lines 76-86). The subquery's own SQL text should be unchanged from today's query — only wrap it and add the join. Remove the `for (final r in rows) { ... }` loop's inner `coverRows` query entirely; map `cover_remote_key` (or whatever alias you give the joined column) directly off each single-query row instead, keeping the existing empty-string-to-null treatment for `coverAssetId`.

- [ ] **Step 4: Run the test, verify it still passes**

  Run: `flutter test test/infrastructure/repositories/asset_label_repository_test.dart`
  Expected: PASS, unchanged behavior, now via one query.

- [ ] **Step 5: Commit**

  Commit message: `perf: resolve getAllLabels' cover asset via a join instead of a per-row query`

---

## Self-Review Notes

- **Spec coverage:** all three confirmed-real findings from the manual query review have a task each. The two false positives (`_resolveChecksum`'s OR-chain, verified via `EXPLAIN QUERY PLAN` to already use SQLite's multi-index-OR optimization; `cleanup.service.dart`'s missing `LIMIT`, which the feature's semantics actually require to be unbounded) are correctly excluded — no task manufactures work for a non-issue. `remote_album.service.dart`'s `getAlbumsContainingAsset` O(N) loop is confirmed real but low-priority (a cold, per-asset-detail-view path with small N) and is deliberately left out of this plan rather than padded in.
- **Safety argument is load-bearing, not decorative:** both caching tasks' Global Constraints section states the exact reasoning for why no invalidation hook is needed (nothing outside the class writes the cached table; a remote-origin `person` row can never be `assignFace`'s return value) and explicitly tells the implementer to stop and report rather than proceed if that reasoning doesn't hold up under their own reading of the code.
- **Test-first discipline:** Tasks 1 and 2 use `flutter test`'s query-execution-counting technique (a Drift `QueryInterceptor`) to prove the caching actually happened, not just that behavior is unchanged — a test that only checks `assignFace`'s return value would pass identically whether or not the cache exists. Task 3's test is intentionally written to pass against the *current* code first (Step 2), since that task is a pure query-shape rewrite with no behavior change to pin against a RED state.
- **Proportional test infrastructure:** Task 2 exposes `_knownPersonIds` via `@visibleForTesting` rather than building six ML-component mocks' worth of stubbing to reach it through `_drain()` — matching this file's own existing precedent for testing private state (`queue`, `yieldInterval`) without exercising the whole pipeline.
