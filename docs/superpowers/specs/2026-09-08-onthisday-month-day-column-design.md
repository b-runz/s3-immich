# A precomputed `month_day` column for `onThisDay`

**Status:** design, not yet implemented
**Date:** 2026-09-08

## Problem

`AssetQueries.onThisDay` (`lib/infrastructure/db/asset_queries.dart:227-241`) finds
every asset whose local calendar month/day matches today's, in a year other than the
current one:

```sql
SELECT a.* FROM gallery_asset a WHERE a.remote_key != '' AND a.visibility = ?
AND strftime('%m-%d', a.sort_time_utc_ms / 1000, 'unixepoch', 'localtime') = ?
AND strftime('%Y', a.sort_time_utc_ms / 1000, 'unixepoch', 'localtime') != ?
ORDER BY a.sort_time_utc_ms DESC
```

`sort_time_utc_ms` carries `idx_asset_sort (visibility, sort_time_utc_ms DESC)`
(`gallery_schema.dart:8`), but wrapping the column in `strftime(...)` defeats that
index for the month/day equality check — SQLite can only use an index for a bare
column comparison, not the result of a function applied to it. `visibility = ?`
still narrows the scan via the index's leading column, but every remaining
timeline-visible row then pays two `strftime` evaluations, on every call.

## Design

Store the derived value instead of recomputing it. Add a `month_day` `TEXT` column
to `gallery_asset`, written once at insert/update time from `sort_time_utc_ms`
(mirroring the local calendar day `strftime(..., 'localtime')` already computes),
and index it. `onThisDay`'s month/day check becomes a plain `=` against an indexed
column; only the year-exclusion check — which now runs against the tiny slice of
rows sharing today's month/day, not the whole table — still uses `strftime`.

### 1. Schema

`lib/infrastructure/db/gallery_schema.dart`, declared **last** in
`GalleryAssetEntity` — after `cameraText`, immediately before `primaryKey`:

```dart
TextColumn get cameraText => text().withDefault(const Constant(''))();
TextColumn get monthDay => text().withDefault(const Constant(''))();
```

The position is load-bearing, not cosmetic. A production database gets this
column via `ALTER TABLE gallery_asset ADD COLUMN month_day ...`, which SQLite
always appends at the physical end of the table, and §4's union merge is
positional (`SELECT *`). A fresh-created schema that declared `month_day` in
the middle (the "time" group, next to `sortTimeUtcMs`, where it reads most
naturally) would therefore shift every column value on sync against a migrated
file — silent data corruption. Declaring it last keeps both column orders
identical.

New index alongside the table's existing `@TableIndex.sql` annotations:

```dart
@TableIndex.sql('CREATE INDEX IF NOT EXISTS idx_asset_month_day ON gallery_asset (visibility, month_day)')
```

`visibility` leads, same as `idx_asset_sort`, since `onThisDay` always filters on
both.

### 2. `AssetWriter`

`month_day` is derived, not caller-supplied — same treatment as
`name_normalized`/`camera_text`/`album_tokens`: absent from `GalleryAssetDraft`,
computed inside `upsertAsset` from a field the draft does carry
(`sortTimeUtcMs`), and added to the `columns` map `_upsertOwnedColumns` writes:

```dart
'month_day': _monthDayOf(draft.sortTimeUtcMs),
```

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

`sort_time_utc_ms` is only ever written by `upsertAsset` — `recordBackup` doesn't
touch it (confirmed: its column list at `asset_writer.dart:223-240` has no
`sort_time_utc_ms` entry) — so `upsertAsset` is the only place that needs to keep
`month_day` in sync. No other write path (`upsertLocal`, `setLabels`, `setOcr`,
`markScanned`) touches `sort_time_utc_ms` either.

**Trade-off, called out deliberately:** `month_day` is fixed at the local
timezone in effect on the device at write time. The old query re-derived it from
the *current* device timezone on every call, which meant a permanent timezone
change (moving, not traveling) could shift a handful of near-midnight photos to
the "wrong" calendar day until they were re-touched. This is strictly better for
the common case — a photo's on-this-day date is a property of when and where it
was taken, not of where the phone querying it happens to be right now — but is
worth noting as an intentional behavior change, not an oversight.

A second, smaller behavior change falls out of the same trade-off: a row
created by `recordBackup` alone, before `upsertAsset` ever ran, leaves both
`sort_time_utc_ms` and `month_day` at their zero/empty defaults. Under the old
`strftime`-based query such a row surfaced in `onThisDay` every January 1st,
since `strftime('%m-%d', 0, 'unixepoch', 'localtime')` evaluates to `'01-01'`;
with a precomputed empty-string `month_day` it never matches, so it no longer
can. That is arguably the more correct outcome — a row with no known capture
time has no on-this-day date — but it is a real change, and it is *not* covered
by the "behavior-preserving" claim §3 and the Testing section make about the
query rewrite, so it is stated here explicitly rather than left implicit.

### 3. `AssetQueries.onThisDay`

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

Purely a rewrite of the query body — the method signature, the `today` parameter,
and every existing test's observable expectations are unchanged. The `now.year`
`strftime` check stays: eliminating it entirely would mean either a second
precomputed column or a UTC-ms range comparison for "this calendar year," and the
residual row set it runs against is already bounded to "assets sharing today's
month/day across all years" — small enough that a second `strftime` call there
isn't the bottleneck this design exists to fix. Removing only the non-sargable
predicate is the smaller, sufficient change.

One dependency worth recording: the planner only *chooses*
`idx_asset_month_day` once `sqlite_stat1` exists. Without stats it prefers
`idx_asset_sort`, which already satisfies the `ORDER BY` and so avoids a temp
b-tree, and the win this design exists for doesn't materialize. In practice the
app runs `PRAGMA optimize=0x10002` at background-worker teardown
(`lib/infrastructure/repositories/background_worker.service.dart`), which is
what supplies those stats.

### 4. Sync

No change. `gallery_sync.service.dart`'s union merge (`_unionedTables`) does
`INSERT OR IGNORE INTO gallery_asset SELECT * FROM remote.gallery_asset` — a
full-row copy — so `month_day` travels across devices the same way
`name_normalized`/`camera_text`/`album_tokens` already do, populated by whichever
device's `AssetWriter.upsertAsset` last wrote that row.

### 5. Mapper

No change. `asset_mapper.dart` never surfaces `name_normalized`/`camera_text`/
`album_tokens`/`ocr_text` on the domain model, and `month_day` is the same kind of
internal, query-only column.

### 6. Migration mapping (Task 13 — plan doc only, not yet implemented)

`docs/superpowers/plans/2026-09-04-unified-asset-model.md`'s Task 13 mapping table
already has precedent for a derived-by-convention column with no source column
(`thumb_key`, `face_sidecar_key`, both listed with `—` in the "From" column). Add:

| From | To | Note |
|---|---|---|
| — | `month_day` | `'MM-DD'` of `sort_time_utc_ms`'s local calendar day, computed by the migration exactly as `AssetWriter._monthDayOf` computes it for every row going forward |

Confirmed via `git show bb1822d6` (per the album-membership design's note) that
Task 13 is still a plan-doc mapping table, not shipped migration code — nothing
needs un-migrating.

## Testing

- `AssetWriter` gains a test (alongside the existing "populates every derived
  column on a fresh checksum" case in `test/infrastructure/db/asset_writer_test.dart`):
  `month_day` is `'MM-DD'` of `sortTimeUtcMs`'s local calendar day.
- `AssetQueries`'s existing `onThisDay` group
  (`test/infrastructure/db/asset_queries_test.dart:408-448`) is unchanged and acts
  as regression coverage: all four cases (prior-year match, different month/day,
  current-year exclusion, missing `remote_key`) must still pass against the
  rewritten query with no test edits, since the rewrite is behavior-preserving by
  design.

## Out of scope

- `mapMarkers`/`byLocation` (the other two queries flagged in the same review).
  Both are already bounded by `LIMIT` and gated by `visibility` via
  `idx_asset_sort`; neither has `onThisDay`'s non-sargable-predicate problem.
  Left alone unless real-world map-pan performance says otherwise.
- A precomputed year column or UTC-ms range rewrite of the year-exclusion check —
  see the note in §3.
- Any UI change. This is a storage/query rewrite with no user-visible behavior
  change (the timezone-at-write-time trade-off in §2 aside, which changes results
  only for a narrow, unlikely edge case).
