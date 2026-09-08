# onThisDay month_day column Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `AssetQueries.onThisDay` sargable by replacing its per-call
`strftime('%m-%d', ...)` scan with an equality check against a precomputed,
indexed `month_day` column.

**Architecture:** Add a `TEXT` `month_day` column to `gallery_asset` plus a
`(visibility, month_day)` index; compute it once in `AssetWriter.upsertAsset`
from `sort_time_utc_ms` (the only place that column is ever written); rewrite
`onThisDay`'s query to filter on `month_day = ?` instead of wrapping the
timestamp column in `strftime`. The year-exclusion check keeps its `strftime`
call — it now runs only against the tiny row set sharing today's month/day, not
the whole table.

**Tech Stack:** Dart, Drift (SQLite), `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-09-08-onthisday-month-day-column-design.md`

## Global Constraints

- No `CASE` and no query assembled from conditional branches (design rule 4,
  restated in `asset_queries.dart:9` — every `AssetQueries` method is one fixed
  SQL shape). `onThisDay`'s rewrite stays a single fixed shape, same as today.
- `month_day` is derived, never caller-supplied — it must not appear on
  `GalleryAssetDraft`, matching how `name_normalized`/`camera_text`/
  `album_tokens` are already handled.
- The rewrite must be behavior-preserving: every existing `onThisDay` test in
  `test/infrastructure/db/asset_queries_test.dart:408-448` passes unchanged.

---

### Task 1: Schema column + index, and `AssetWriter` writes it

**Files:**
- Modify: `lib/infrastructure/db/gallery_schema.dart` (add `monthDay` column + `idx_asset_month_day` index)
- Modify: `lib/infrastructure/db/asset_writer.dart` (compute and write `month_day` in `upsertAsset`)
- Test: `test/infrastructure/db/asset_writer_test.dart`

**Interfaces:**
- Consumes: `GalleryAssetDraft.sortTimeUtcMs` (`asset_writer.dart:34`, already exists).
- Produces: `gallery_asset.month_day` (`TEXT`, `'MM-DD'` of the local calendar
  day), populated by `AssetWriter.upsertAsset` and readable as
  `GalleryAssetEntityData.monthDay` after codegen. Task 2 reads this column by
  name in raw SQL (`a.month_day`).

- [ ] **Step 1: Write the failing test**

Add to the `upsertAsset` group in `test/infrastructure/db/asset_writer_test.dart`
(after the existing "populates every derived column on a fresh checksum" test):

```dart
test('computes month_day from sort_time_utc_ms as the local calendar day', () async {
  final utcMs = DateTime(2024, 3, 15, 12).toUtc().millisecondsSinceEpoch;
  await writer.upsertAsset(GalleryAssetDraft(checksum: 'c1c', sortTimeUtcMs: utcMs));

  final row = await rowFor('c1c');
  expect(row.monthDay, '03-15');
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/infrastructure/db/asset_writer_test.dart`
Expected: FAIL — `GalleryAssetEntityData` has no `monthDay` getter yet (compile
error), since neither the schema column nor the generated code exist.

- [ ] **Step 3: Add the schema column and index**

In `lib/infrastructure/db/gallery_schema.dart`, add the new index annotation
next to the table's existing ones (after `idx_asset_remote`):

```dart
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_asset_month_day ON gallery_asset (visibility, month_day)')
```

In the `// time` column group, after `fileModifiedUtcMs`:

```dart
TextColumn get monthDay => text().withDefault(const Constant(''))();
```

- [ ] **Step 4: Regenerate Drift code**

Run: `dart run build_runner build --delete-conflicting-outputs`

This regenerates `lib/infrastructure/db/gallery_schema.drift.dart` with the new
`monthDay` column/getter. Do not hand-edit that file.

- [ ] **Step 5: Write `month_day` in `AssetWriter.upsertAsset`**

In `lib/infrastructure/db/asset_writer.dart`, add a private helper near
`_computeLabelText` (around line 494):

```dart
/// `'MM-DD'` of the local calendar day [utcMs] falls on — the same value
/// `AssetQueries.onThisDay`'s `strftime('%m-%d', ..., 'localtime')` used to
/// recompute on every call. Computed once here, at write time, so the query
/// can match it with a plain `=` against an indexed column instead.
String _monthDayOf(int utcMs) {
  final local = DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true).toLocal();
  return '${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}
```

In `upsertAsset`'s `columns` map (`asset_writer.dart:159-201`), add one entry
after `'file_modified_utc_ms': draft.fileModifiedUtcMs,`:

```dart
'month_day': _monthDayOf(draft.sortTimeUtcMs),
```

- [ ] **Step 6: Run test to verify it passes**

Run: `flutter test test/infrastructure/db/asset_writer_test.dart`
Expected: PASS

- [ ] **Step 7: Commit**

```bash
git add lib/infrastructure/db/gallery_schema.dart lib/infrastructure/db/gallery_schema.drift.dart lib/infrastructure/db/asset_writer.dart test/infrastructure/db/asset_writer_test.dart
git commit -m "feat: add indexed month_day column, written at asset upsert time"
```

---

### Task 2: Rewrite `AssetQueries.onThisDay` to use `month_day`

**Files:**
- Modify: `lib/infrastructure/db/asset_queries.dart:210-241` (doc comment + query body)
- Test: `test/infrastructure/db/asset_queries_test.dart:408-448` (no edits — regression check)

**Interfaces:**
- Consumes: `gallery_asset.month_day` (Task 1).
- Produces: no change to `AssetQueries.onThisDay`'s signature
  (`Future<List<GalleryAssetEntityData>> onThisDay({DateTime? today})`) or
  return shape — callers (`memory.service.dart` or equivalent) need no changes.

- [ ] **Step 1: Run the existing tests to confirm the baseline is green**

Run: `flutter test test/infrastructure/db/asset_queries_test.dart --plain-name onThisDay`
Expected: PASS (4 tests, against the current `strftime`-based query) — this is
the regression baseline the rewrite must not break.

- [ ] **Step 2: Rewrite the query**

Replace `onThisDay` in `lib/infrastructure/db/asset_queries.dart` (currently
lines 227-241):

```dart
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
```

- [ ] **Step 3: Update the doc comment above it**

Replace the doc comment block currently at `asset_queries.dart:210-226` with:

```dart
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
```

- [ ] **Step 4: Run the tests again to confirm still green**

Run: `flutter test test/infrastructure/db/asset_queries_test.dart --plain-name onThisDay`
Expected: PASS (same 4 tests, unmodified, now against the rewritten query)

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/db/asset_queries.dart
git commit -m "perf: make onThisDay sargable via the month_day column"
```

---

### Task 3: Update the Task 13 migration mapping doc

**Files:**
- Modify: `docs/superpowers/plans/2026-09-04-unified-asset-model.md` (Task 13's mapping table)

**Interfaces:**
- Consumes: nothing (documentation only).
- Produces: nothing (documentation only).

- [ ] **Step 1: Add a mapping row**

In `docs/superpowers/plans/2026-09-04-unified-asset-model.md`'s Task 13 mapping
table (currently ending at the `remote_album_asset_entity` row, around line
704), add a row using the same "derived by convention, no source column"
pattern already used for `thumb_key`/`face_sidecar_key`:

```markdown
| — | `month_day` | `'MM-DD'` of `sort_time_utc_ms`'s local calendar day, computed by the migration exactly as `AssetWriter._monthDayOf` computes it for every row going forward |
```

- [ ] **Step 2: Review the diff**

Run: `git diff docs/superpowers/plans/2026-09-04-unified-asset-model.md`
Expected: one new table row, no other changes.

- [ ] **Step 3: Commit**

```bash
git add docs/superpowers/plans/2026-09-04-unified-asset-model.md
git commit -m "docs: map month_day into the Task 13 migration mapping table"
```

---

## Verification

1. `flutter test test/infrastructure/db/asset_writer_test.dart test/infrastructure/db/asset_queries_test.dart` — all green.
2. `dart analyze --fatal-infos` — clean.
3. `EXPLAIN QUERY PLAN` on `onThisDay`'s SQL (manual spot-check, not a committed
   test) shows a `SEARCH gallery_asset USING INDEX idx_asset_month_day` step
   instead of a full `SCAN gallery_asset`.

## Notes for the executing agent

- Task 1 must land before Task 2 — Task 2's query references `a.month_day`,
  which doesn't exist until Task 1's schema change and codegen run.
- Task 3 has no code dependency on Tasks 1-2 and could run first, but is
  ordered last since it's the lowest-stakes change and easiest to verify once
  the design it documents is already implemented.
- Do not hand-edit `lib/infrastructure/db/gallery_schema.drift.dart` — it's
  generated by `dart run build_runner build --delete-conflicting-outputs`
  (Task 1, Step 4).
- **This plan has no production-migration task of its own.** Production's
  `.meta/s3immich.db.gz` and the phone already predate `month_day` (they were
  populated by the master plan's Task 13/14 rollout, before this column
  existed), so every existing row needs a backfill this plan's three tasks
  don't cover — app-side code only writes `month_day` for rows touched going
  forward. That backfill, plus the wipe-and-reimport needed to get it onto the
  phone, is bundled into `docs/superpowers/plans/2026-09-08-album-membership-join-table.md`'s
  Task 9 (Step 4a) and Task 10 — a second, independent schema change hitting
  production at the same time, so both go through one combined migration
  pass rather than wiping the phone twice. Land this plan's Tasks 1-2 (schema
  + query rewrite) before that Task 9 runs; Task 3 (the Task 13 doc mapping
  update) can land whenever.
- **Expect sync to fail in the interim window.** Between this plan's Tasks 1-2
  merging and the sibling migration above actually running, the local schema
  has one column more (`month_day`) than production's `.meta/s3immich.db.gz`,
  so `gallery_sync.service.dart`'s `pull()` will fail on every real device: the
  union merge is `INSERT OR IGNORE INTO <table> SELECT * FROM remote.<table>`,
  a column-count mismatch raises an arity error, and the service catches it and
  returns `PullOutcome.failed`. Nothing at all gets merged, not just
  `gallery_asset`: it is first in `_unionedTables`, and the single try/catch
  wrapping the whole loop means its throw aborts the rest. This is expected and
  transient; it clears the moment the sibling migration rewrites the remote
  snapshot with the new column. Written down here so that, if anyone notices
  sync has quietly stopped working during that window, it isn't chased as a new
  regression.
