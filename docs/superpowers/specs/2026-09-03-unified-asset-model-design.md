# Unified Asset Model — Design

**Status:** proposed
**Date:** 2026-09-03 (rev. 3 — incorporates the design review)

A complete rewrite of every database interaction on the phone. The existing schema, repositories,
handlers, sync and migration history are deprecated in full. Nothing below is constrained by how
the current code works.

**This is a separate app that happens to share ancestry with Immich. It is not Immich, and it
carries none of Immich's schema history.**

## Design Rules

1. **One row per photo.** Everything the grid, detail screen, search and backup worker need is on
   that row. No join reconciles identity.
2. **Simple SQL.** Minimise joins.
3. **Minimal deletion logic.** No reconciliation pass, no follow-up checks. (Amended 2026-09-11: a
   `deleted_asset` tombstone is the one trace a removal leaves, so the union cannot resurrect it —
   see `2026-09-11-deletion-tombstone-design.md`.)
4. **No `CASE` in generated SQL,** and no query assembled from conditional branches. Enforced by:
   no nullable columns in predicates, neutral defaults on every filter, and membership expressed
   so that timeline/album/person share one SQL shape.
5. **Durability on a bundle, not on every row.** See Upload cadence.
6. **It is a backup, not a sync.** One bucket, one phone, no conflict resolution, no row-count
   arithmetic.
7. **S3 is authoritative in every case.** The collection only ever grows, except where S3 proves
   an object is gone.

## Identity: the checksum is the primary key

`gallery_asset.checksum` is the primary key. That is what makes the sync one statement per table
and de-duplication free.

**Photos are hashed during discovery, not in a later pass.** A row is written when the hash is
known, so there is no window in which a photo exists but has no row.

Evidence this is safe: on the current device (`immich-device-snapshot-quiesced`, 2026-08-31) all
local assets are hashed — 0 of 6 unhashed. Older snapshots taken *mid bulk-import* show the
opposite (2026-06-18: 3,277 of 3,289 unhashed), which is precisely the window hashing-on-discovery
removes.

**The one residue: a photo that cannot be hashed** — permission denied, corrupt file, an iCloud
placeholder not present locally — has no row, and therefore appears nowhere. That must not be
silent:

```sql
CREATE TABLE import_failure (
  local_id   TEXT PRIMARY KEY,
  reason     TEXT NOT NULL,
  attempts   INTEGER NOT NULL DEFAULT 1,
  last_try_utc_ms INTEGER NOT NULL
);
```

Not a tombstone and not part of the model — a diagnostic surface so "3 photos could not be read"
is answerable. It is never uploaded.

## Schema

### `gallery_asset`

| Group | Columns |
|---|---|
| identity | `checksum` (PK), `type`, `name`, `name_normalized` |
| where the bytes are | `local_id`, `remote_key`, `thumb_key`, `live_photo_key`, `face_sidecar_key` |
| dimensions | `width`, `height`, `duration_ms`, `orientation` |
| time | `sort_time_utc_ms`, `added_at_utc_ms`, `file_modified_utc_ms` |
| geo | `latitude`, `longitude`, `has_location`, `place_city`, `place_state`, `place_country` |
| exif | `camera_make`, `camera_model`, `lens`, `iso`, `f_number`, `exposure_time`, `focal_length`, `file_size_bytes`, `mime_type` |
| state | `is_favorite`, `visibility` |
| backup | `backup_state`, `backed_up_at_utc_ms`, `backup_attempts`, `backup_error` |
| scan | `face_scanned_at_ms`, `ocr_scanned_at_ms`, `label_scanned_at_ms`, `label_model`, `label_failures` |
| search text | `ocr_text`, `label_text`, `camera_text`, `album_tokens` |

Every column is `NOT NULL` with an empty-string or zero default. No nullable columns means no
`IS NULL` arms, which is what rule 4 rests on.

**The four key columns are what make deletion trivial.** `remote_key`, `thumb_key`,
`live_photo_key` and `face_sidecar_key` name every S3 object this photo owns. Deleting reads four
strings off the row — never lists the bucket, never rebuilds a key by string convention, never
guesses a file extension.

**There is no `deleted_at`** and **no `person_tokens`** (see People).

### Indexes

B-tree indexes go on the columns that are **filtered or ordered**:

```sql
CREATE INDEX idx_asset_sort       ON gallery_asset (visibility, sort_time_utc_ms DESC);
CREATE INDEX idx_asset_backup     ON gallery_asset (backup_state);
CREATE INDEX idx_asset_label_scan ON gallery_asset (label_scanned_at_ms, label_failures);
CREATE INDEX idx_asset_local      ON gallery_asset (local_id);
CREATE INDEX idx_asset_remote     ON gallery_asset (remote_key);
```

Text columns get **FTS5 only**. A B-tree on `ocr_text` would never be used — the only operation
against it is `MATCH`, which uses the FTS index — so it would be pure write cost and file size.

### Child tables

| Table | Key | Purpose |
|---|---|---|
| `gallery_label` | `(checksum, label)` | per-label confidence and box; feeds `label_text` |
| `gallery_face` | `face_id` PK, `checksum`, `person_id` | per-face box, `has_embedding` |
| `person` | `person_id` PK | name, cover face |
| `album` | `album_id` PK | album metadata only — not membership |
| `label_embedding` | `label` PK | one vector per label *text*, vocabulary-sized |

All children declare `REFERENCES gallery_asset(checksum) ON DELETE CASCADE`.

### `gallery_fts` — one column per searchable field

```sql
CREATE VIRTUAL TABLE gallery_fts USING fts5(
    name_normalized, label_text, ocr_text, camera_text, album_tokens,
    content = 'gallery_asset', content_rowid = 'rowid',
    tokenize = 'unicode61', prefix = '2 3'
);
```

**There is no `any_text` column.** In FTS5 a bare `MATCH 'dog'` already searches every column;
`col : term` is only needed to *restrict*. An `any_text` column would store a second copy of every
OCR blob and label string in each row and buy nothing.

So the search box passes `dog beach` and searches everything; the album view passes
`album_tokens : a7`; a filename search passes `name_normalized : IMG_4821`. One statement, one
shape.

### FTS5 stays in sync by trigger, not by discipline

External-content FTS5 does not update itself, and its `'delete'` command needs the *old* column
values — not just the rowid. Doing that by hand at every call site is the most likely way for
search to break silently. Three triggers own it instead:

```sql
CREATE TRIGGER gallery_fts_ai AFTER INSERT ON gallery_asset BEGIN
  INSERT INTO gallery_fts(rowid, name_normalized, label_text, ocr_text, camera_text, album_tokens)
  VALUES (new.rowid, new.name_normalized, new.label_text, new.ocr_text, new.camera_text, new.album_tokens);
END;

CREATE TRIGGER gallery_fts_ad AFTER DELETE ON gallery_asset BEGIN
  INSERT INTO gallery_fts(gallery_fts, rowid, name_normalized, label_text, ocr_text, camera_text, album_tokens)
  VALUES ('delete', old.rowid, old.name_normalized, old.label_text, old.ocr_text, old.camera_text, old.album_tokens);
END;

CREATE TRIGGER gallery_fts_au AFTER UPDATE ON gallery_asset BEGIN
  INSERT INTO gallery_fts(gallery_fts, rowid, name_normalized, label_text, ocr_text, camera_text, album_tokens)
  VALUES ('delete', old.rowid, old.name_normalized, old.label_text, old.ocr_text, old.camera_text, old.album_tokens);
  INSERT INTO gallery_fts(rowid, name_normalized, label_text, ocr_text, camera_text, album_tokens)
  VALUES (new.rowid, new.name_normalized, new.label_text, new.ocr_text, new.camera_text, new.album_tokens);
END;
```

Deletion is then genuinely `DELETE FROM gallery_asset WHERE checksum = ?` — children cascade, the
FTS row goes with it. That serves rule 3 better than any hand-written sequence.

### People are relational, not tokenised

`person_tokens` is deliberately **absent** from `gallery_asset`, unlike `album_tokens`. Person ids
are regenerated per face-pipeline run, so denormalising them onto the asset means a re-cluster
rewrites nearly every row, re-fires every FTS trigger, and re-uploads the whole database. Albums
do not churn that way, so tokens are right there and wrong here.

"Photos of person X" is one indexed lookup:

```sql
SELECT a.* FROM gallery_asset a
  JOIN gallery_face f ON f.checksum = a.checksum
 WHERE f.person_id = ?
 ORDER BY a.sort_time_utc_ms DESC;
```

with `CREATE INDEX idx_face_person ON gallery_face (person_id, checksum);`. Combining a person
with a text query stays one statement:

```sql
... WHERE gallery_fts MATCH ?
      AND a.checksum IN (SELECT checksum FROM gallery_face WHERE person_id = ?)
```

A re-cluster then writes only `gallery_face.person_id` — no asset rewrite, no FTS work, no upload
amplification.

### Person ids are stable — required, not optional

**A `person_id` is minted once and never regenerated.** Clustering is incremental: it assigns
faces to people that already exist, and mints an id only for someone genuinely new.

```
for each new face embedding e:
    best, score = argmax over existing persons p of dot(e, centroid(p))
    if score >= COHESION_THRESHOLD:   gallery_face.person_id = best
    else:                             mint a new person_id, insert a person row
    update centroid(best) incrementally
```

Rules that keep the ids stable:

- **A person row is never deleted and re-created** as part of a scan. Only an explicit user action
  (merging two people) removes one, and that action repoints `gallery_face.person_id` first.
- **`person.is_confirmed` blocks automatic reassignment.** Once the user has named or confirmed a
  person, later runs may add faces to it but may never move its existing faces elsewhere.
- **Centroids live in `vectors.cluster_centroids`** and are updated incrementally. They are
  derived, so a restored phone recomputes them from whichever member vectors have rehydrated —
  never restores a stale one that would disagree with the faces it is supposed to match.
- **Bulk re-clustering from scratch is a non-goal.** If the embedding model itself changes, that
  is a deliberate one-off that mints new ids and sweeps the old crops — not something a routine
  scan does.

Two problems this fixes at once:

1. It is what makes the relational `person_id` above cheap. Churning ids would rewrite
   `gallery_face` wholesale on every run even without `person_tokens`.
2. The person crop key `faces/{person_id}.jpg` becomes stable, so crops stop accumulating.
   `.thumbs/faces/` currently holds ~2,015 crops that no published database references, purely
   because ids were regenerated between runs.

### Faces: `.faces/*.json.gz` in the bucket, a queryable table on the phone

**In S3 — the durable copy.** `.faces/{remote_key}.json.gz`, one sidecar per asset, as today. This
is what a rebuilt phone restores from.

**On the phone — the queryable copy.** `face_vectors.sqlite`, ATTACHed as `vectors`. A separate
*file*, not a separate *query surface* — cluster search is a plain join:

```sql
SELECT f.face_id, f.checksum, v.embedding
  FROM gallery_face f
  JOIN vectors.face_vectors v ON v.face_id = f.face_id
 WHERE f.person_id = ?;
```

Why separate: mobilefacenet emits 192 float32 = 768 B/face; a fully-scanned library of ~7k assets
is roughly 10k faces ≈ 7.7 MB of incompressible data that would otherwise ride in every upload.
Keeping it out costs one `ATTACH` and changes no query.

## The complete SQL surface

**Timeline / album — one shape**

```sql
SELECT * FROM gallery_asset
 WHERE visibility = 0
 ORDER BY sort_time_utc_ms DESC
 LIMIT ? OFFSET ?;
```

**Search — one shape**

```sql
SELECT a.* FROM gallery_asset a
  JOIN gallery_fts f ON f.rowid = a.rowid
 WHERE gallery_fts MATCH ?
   AND a.visibility = 0
 ORDER BY a.sort_time_utc_ms DESC LIMIT ?;
```

**People** — the join above.

**Backup queue** — `SELECT * FROM gallery_asset WHERE backup_state = 0 ORDER BY sort_time_utc_ms;`

**Scan queue** — `SELECT * FROM gallery_asset WHERE label_scanned_at_ms = 0 AND label_failures < 3;`

A scan records that it *ran*, separately from what it *found*: `label_text = ''` means both "a
blank wall was scanned" and "nobody looked", and label detection is a paid call, so conflating
them re-bills the library forever.

**Local discovery — upsert, not insert**

```sql
INSERT INTO gallery_asset (checksum, local_id, …) VALUES (?, ?, …)
ON CONFLICT(checksum) DO UPDATE SET local_id = excluded.local_id;
```

Insert-only would be wrong: after a restore, adopted rows carry the *previous* device's
`local_id`, pointing at nothing. photo_manager ids are device-specific, so the local scan must be
allowed to replace that one column. Everything else on a checksum-matched row already agrees.

**Delete** — `DELETE FROM gallery_asset WHERE checksum = ?`, then delete the four S3 keys read off
the row beforehand. Children cascade; the FTS row goes by trigger.

## Sync — S3 is authoritative, the collection only grows

**Pull.** Download, ATTACH, adopt anything we do not already have:

```sql
INSERT OR IGNORE INTO gallery_asset SELECT * FROM remote.gallery_asset;
INSERT OR IGNORE INTO gallery_label SELECT * FROM remote.gallery_label;
INSERT OR IGNORE INTO gallery_face  SELECT * FROM remote.gallery_face;
-- …one line per table
```

Rows we already have win by construction; rows only the remote has are adopted; rows only we have
are untouched and ride along in the next upload. No conflict policy, no column lists, no timestamp
comparison, no schema gate.

`SELECT *` matches by column position, so it requires both sides to be at the same schema. **That
is a deployment precondition, not an invariant:** an app version that changes the schema must not
ship until the bucket's database has been regenerated at that schema. Regenerating an *old-schema*
DB does not satisfy this — the S3 copy has to be at the *new* schema before the app that reads it
is installed.

**Upload.** Rebuild FTS for adopted rows, gzip, PUT.

**Push requires a pull that succeeded in this cycle.** This is the one guard that survives, and it
is a boolean, not arithmetic. Without it: fresh install → pull fails (offline, 5xx) → local DB is
empty → one photo is taken → push replaces 7,000 rows with one. That is exactly the 2026-08-31
incident, and the union prevents it only if the union actually ran.

**No row-count checks anywhere.** They existed to stop a merge that could produce a subset. An
add-only union cannot, so there is nothing left to count.

### Removal is always justified by S3

A row is removed in exactly two situations, and they are the same rule:

- **We deleted the object** — in-app delete removes the S3 objects, so their absence is known.
- **S3 says it is gone** — a fetch returns 404 or a coded NoSuchKey. The row goes. (403 dropped
  2026-09-11 — see 2026-09-11-deletion-tombstone-design.md §5)

The second case is what handles deletions made in `s3-web-view`: the browser removes the objects
and touches nothing else, and this app discovers it on next access. No reconciliation pass, no
bucket listing.

Only a *proven* absence counts. A network failure, timeout, or 5xx is not an absence and must
never remove a row.

**Amended 2026-09-11** (see `2026-09-11-deletion-tombstone-design.md`): a removal must also
*stay* removed, which a plain union cannot guarantee while the remote snapshot still lists the
row. Every row removal now writes a `deleted_asset` tombstone; the union skips tombstoned
checksums; tombstones are pruned once they are older than both 30 days and the last successful
push. The in-app delete order becomes device copy → S3 original → row, and the original's delete
error is no longer swallowed, so the row only goes when the bucket is proven to lack the picture.

## Upload cadence — bundled

The database is gzipped and PUT in full: currently 54.1 MB → **19.2 MB gzipped**. Per-photo
uploads would mean ~1 GB for a 50-photo backup burst and ~3.8 GB to delete 200 photos one at a
time, on a connection that already has background/metered restrictions.

So uploads are **bundled**: one upload after a backup batch drains, and one after a quiet period
following any other mutation. Never one per row.

The new schema should also be far smaller — of the current 54.1 MB, actual content is only ~1.1 MB
of label text and ~0.4 MB of OCR; the rest is row and index overhead across 22 tables. Measure the
real figure once the schema exists, before tuning the debounce.

## Migration: there is none

`schemaVersion = 1`. Every migration step and every generated schema fixture is deleted. This app
does not carry Immich's schema history.

The device is not migrated in place. A new database file is created empty, and the first launch
**pulls the bucket's database and unions it in** — which is the normal sync path, not special-case
code. All ML results (labels, OCR, faces, person names) come back from S3, because S3 is
authoritative.

**Precondition:** the PC importer must have regenerated `.meta/s3immich.db.gz` at the new schema
before the new app is installed. This is the same precondition the `SELECT *` union already
requires.

**Accepted loss:** anything that existed only on the phone and was never pushed. Given uploads are
bundled and frequent, that window is one bundle.

## Non-Goals

- Multi-device sync, conflict resolution, two-way sync with the PC importer.
- Soft delete, trash, restore. `/trash` returns an empty list; `/trash/empty` is a no-op.
- Row-count or generation guards on upload.
- A scheduled bucket-reconciliation pass. (Tombstones were a non-goal until 2026-09-11; see `2026-09-11-deletion-tombstone-design.md`.)
- Changing thumbnail caching, the S3 key layout, or the upload transport.

## The UI contract is behavioural, not structural

**What must not change is how the app behaves for the user.** Screens, flows, gestures, what a
tap does, what the timeline looks like — none of that is in scope, and a rewrite that "improves"
any of it has failed.

**Editing `lib/presentation/**` is allowed** where the data-layer rewrite makes it necessary:
updated imports, changed repository call sites, adjusted types. Those are mechanical consequences,
not UX changes.

The test is simple: *would a user notice?* Re-pointing a widget at a renamed repository method —
no. Changing what that screen shows, or how it is navigated — yes, and that is out of scope.

**The sealed `BaseAsset` / `RemoteAsset` / `LocalAsset` hierarchy stays.** The repository maps one
row to one variant. Keeping it is what holds presentation churn down to imports and call sites
rather than 46 pattern-match rewrites — it is a churn decision now, not an inviolable boundary.

### Two identity spaces, deliberately

**`checksum` is the database key. It is never a domain id.** The domain ids stay what they are
today:

| Domain field | Comes from | Why it must not be the checksum |
|---|---|---|
| `RemoteAsset.id` | `remote_key` | The image pipeline uses it as the S3 key directly — `getOriginalUrlForRemoteId(id)` returns `id`, `getThumbnailUrlForRemoteId(id)` returns `.thumbs/{id}`, and `RemoteImageRequest` presigns it. A checksum here means every image fails to load. |
| `LocalAsset.id` | `local_id` | It is the photo_manager id the platform channel resolves. |

This is the single most likely mistake in the whole rewrite, because the checksum is the primary
key everywhere else. Writes arriving from the UI carry domain ids, so the repository looks rows up
by `remote_key` or `local_id` — which is what `idx_asset_remote` and `idx_asset_local` are for.

### Variant selection

```
row.remote_key != ''  ->  RemoteAsset(id: row.remote_key,
                                      localAssetId: row.local_id != '' ? row.local_id : null, …)
otherwise             ->  LocalAsset (id: row.local_id, remoteAssetId: null, …)
```

A photo that is both on the device and in the bucket becomes a `RemoteAsset` carrying its
`localAssetId` — the same thing the timeline shows today, which is why nothing downstream notices.

Fields the new schema has no source for are supplied by the mapper as constants:

- `deletedAt` — always `null`. Deletion is deletion; a deleted photo has no row.
- `ownerId` — the `kLocalUserId` constant. There is one user.
- `RemoteAssetExif` is built from the same row's flattened EXIF columns, so the detail view stops
  needing a second query.
