"""SQLite writer for the seven-table unified gallery schema.

Mirrors lib/infrastructure/db/gallery_schema.dart column-for-column, in the
same column order. That order is load-bearing: gallery_sync.service.dart's
pull is `INSERT OR IGNORE INTO <table> SELECT * FROM remote.<table>` —
positional — so a column out of place here silently shifts every value on
the phone. tests/test_db_builder.py parses the Dart file and checks.

Deliberately NOT created here:
  * gallery_fts and its triggers — the app creates them on open (ensureFts).
  * import_failure — a phone-local diagnostic, never unioned.
  * any user/auth/store/settings table — the app owns its own plumbing.

See docs/superpowers/specs/2026-09-08-takeout-importer-unified-model-design.md.
"""

from __future__ import annotations

import hashlib
import json
import os
import sqlite3
import time

from media_probe import ImageInfo, probe_duration_ms, probe_image
from s3_uploader import content_type_for
from search_text import compute_label_text, fold_for_search, month_day_of

# Drift's schemaVersion in lib/infrastructure/repositories/db.repository.dart.
# Nothing reads it from the remote file; it keeps the file self-describing.
SCHEMA_VERSION = 1

# Same order as gallery_sync.service.dart's _unionedTables (children after
# the parent they reference).
UNIONED_TABLES = [
    "gallery_asset",
    "gallery_label",
    "gallery_face",
    "person",
    "album",
    "gallery_album_asset",
    "label_embedding",
]

SCHEMA_DDL = """
CREATE TABLE gallery_asset (
  checksum              TEXT NOT NULL DEFAULT '',
  type                  INTEGER NOT NULL DEFAULT 0,
  name                  TEXT NOT NULL DEFAULT '',
  name_normalized       TEXT NOT NULL DEFAULT '',
  local_id              TEXT NOT NULL DEFAULT '',
  remote_key            TEXT NOT NULL DEFAULT '',
  thumb_key             TEXT NOT NULL DEFAULT '',
  live_photo_key        TEXT NOT NULL DEFAULT '',
  face_sidecar_key      TEXT NOT NULL DEFAULT '',
  width                 INTEGER NOT NULL DEFAULT 0,
  height                INTEGER NOT NULL DEFAULT 0,
  duration_ms           INTEGER NOT NULL DEFAULT 0,
  orientation           INTEGER NOT NULL DEFAULT 0,
  sort_time_utc_ms      INTEGER NOT NULL DEFAULT 0,
  added_at_utc_ms       INTEGER NOT NULL DEFAULT 0,
  file_modified_utc_ms  INTEGER NOT NULL DEFAULT 0,
  latitude              REAL NOT NULL DEFAULT 0.0,
  longitude             REAL NOT NULL DEFAULT 0.0,
  has_location          INTEGER NOT NULL DEFAULT 0,
  place_city            TEXT NOT NULL DEFAULT '',
  place_state           TEXT NOT NULL DEFAULT '',
  place_country         TEXT NOT NULL DEFAULT '',
  camera_make           TEXT NOT NULL DEFAULT '',
  camera_model          TEXT NOT NULL DEFAULT '',
  lens                  TEXT NOT NULL DEFAULT '',
  iso                   INTEGER NOT NULL DEFAULT 0,
  f_number              REAL NOT NULL DEFAULT 0.0,
  exposure_time         TEXT NOT NULL DEFAULT '',
  focal_length          REAL NOT NULL DEFAULT 0.0,
  file_size_bytes       INTEGER NOT NULL DEFAULT 0,
  mime_type             TEXT NOT NULL DEFAULT '',
  is_favorite           INTEGER NOT NULL DEFAULT 0,
  visibility            INTEGER NOT NULL DEFAULT 0,
  backup_state          INTEGER NOT NULL DEFAULT 0,
  backed_up_at_utc_ms   INTEGER NOT NULL DEFAULT 0,
  backup_attempts       INTEGER NOT NULL DEFAULT 0,
  backup_error          TEXT NOT NULL DEFAULT '',
  face_scanned_at_ms    INTEGER NOT NULL DEFAULT 0,
  ocr_scanned_at_ms     INTEGER NOT NULL DEFAULT 0,
  label_scanned_at_ms   INTEGER NOT NULL DEFAULT 0,
  label_model           TEXT NOT NULL DEFAULT '',
  label_failures        INTEGER NOT NULL DEFAULT 0,
  ocr_text              TEXT NOT NULL DEFAULT '',
  label_text            TEXT NOT NULL DEFAULT '',
  camera_text           TEXT NOT NULL DEFAULT '',
  -- Declared last on purpose (see gallery_schema.dart's own comment): a
  -- production phone got this column via ALTER TABLE ADD COLUMN, which
  -- appends, and the union is positional.
  month_day             TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (checksum)
);

CREATE INDEX idx_asset_sort ON gallery_asset (visibility, sort_time_utc_ms DESC);
CREATE INDEX idx_asset_backup ON gallery_asset (backup_state);
CREATE INDEX idx_asset_label_scan ON gallery_asset (label_scanned_at_ms, label_failures);
CREATE INDEX idx_asset_local ON gallery_asset (local_id);
CREATE INDEX idx_asset_remote ON gallery_asset (remote_key);
CREATE INDEX idx_asset_month_day ON gallery_asset (visibility, month_day);

CREATE TABLE gallery_label (
  checksum    TEXT NOT NULL REFERENCES gallery_asset(checksum) ON DELETE CASCADE,
  label       TEXT NOT NULL,
  confidence  REAL NOT NULL DEFAULT 0.0,
  box_x       REAL NOT NULL DEFAULT 0.0,
  box_y       REAL NOT NULL DEFAULT 0.0,
  box_width   REAL NOT NULL DEFAULT 0.0,
  box_height  REAL NOT NULL DEFAULT 0.0,
  PRIMARY KEY (checksum, label)
);

CREATE TABLE gallery_face (
  face_id           TEXT NOT NULL PRIMARY KEY,
  checksum          TEXT NOT NULL REFERENCES gallery_asset(checksum) ON DELETE CASCADE,
  person_id         TEXT NOT NULL DEFAULT '',
  image_width       INTEGER NOT NULL DEFAULT 0,
  image_height      INTEGER NOT NULL DEFAULT 0,
  bounding_box_x1   INTEGER NOT NULL DEFAULT 0,
  bounding_box_y1   INTEGER NOT NULL DEFAULT 0,
  bounding_box_x2   INTEGER NOT NULL DEFAULT 0,
  bounding_box_y2   INTEGER NOT NULL DEFAULT 0,
  has_embedding     INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX idx_face_person ON gallery_face (person_id, checksum);

CREATE TABLE person (
  person_id      TEXT NOT NULL PRIMARY KEY,
  name           TEXT NOT NULL DEFAULT '',
  cover_face_id  TEXT NOT NULL DEFAULT '',
  is_confirmed   INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE album (
  album_id  TEXT NOT NULL PRIMARY KEY,
  name      TEXT NOT NULL DEFAULT ''
);

CREATE TABLE gallery_album_asset (
  album_id  TEXT NOT NULL REFERENCES album(album_id) ON DELETE CASCADE,
  checksum  TEXT NOT NULL REFERENCES gallery_asset(checksum) ON DELETE CASCADE,
  PRIMARY KEY (album_id, checksum)
);

CREATE INDEX idx_album_asset_checksum ON gallery_album_asset (checksum);

CREATE TABLE label_embedding (
  label              TEXT NOT NULL PRIMARY KEY,
  embedding          BLOB NOT NULL,
  model              TEXT NOT NULL DEFAULT '',
  resolved_at_utc_ms INTEGER NOT NULL DEFAULT 0
);
"""

_SCAN_COLUMNS = {
    "face": "face_scanned_at_ms",
    "ocr": "ocr_scanned_at_ms",
    "label": "label_scanned_at_ms",
}


def apply_pragmas(conn: sqlite3.Connection) -> None:
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    conn.execute("PRAGMA synchronous = NORMAL")
    conn.execute("PRAGMA cache_size = -32000")
    conn.execute("PRAGMA temp_store = MEMORY")


def set_schema_version(conn: sqlite3.Connection, version: int = SCHEMA_VERSION) -> None:
    conn.execute(f"PRAGMA user_version = {int(version)}")


def status_payload(asset_count: int | None = None, now_ms: int | None = None) -> bytes:
    """Builds the .meta/db-status.json body. The rewritten app no longer reads
    this file (its pull unions whatever .meta/s3immich.db.gz holds); it is
    still written because it is cheap, harmless, and other tooling may look
    at it. `assetCount` is omitted rather than defaulted to 0 when unknown."""
    payload: dict[str, int] = {
        "lastModified": int(time.time() * 1000) if now_ms is None else now_ms,
    }
    if asset_count is not None:
        payload["assetCount"] = asset_count
    return json.dumps(payload).encode()


def album_id_for(folder_name: str) -> str:
    """Stable UUID from folder name so re-runs don't create duplicate albums."""
    digest = hashlib.sha1(folder_name.encode()).digest()
    hex_ = digest[:16].hex()
    return f"{hex_[:8]}-{hex_[8:12]}-{hex_[12:16]}-{hex_[16:20]}-{hex_[20:32]}"


class DbBuilder:
    """One method per write shape, mirroring the app's AssetWriter. Every
    method is keyed by checksum — the S3 key is data on the row, never the
    key of anything."""

    def __init__(self, path: str, create: bool = True):
        self._conn = sqlite3.connect(path)
        self._conn.row_factory = sqlite3.Row
        apply_pragmas(self._conn)
        if create:
            self._conn.executescript(SCHEMA_DDL)
            set_schema_version(self._conn)
            self._conn.commit()

    # ── lookups ──────────────────────────────────────────────────────────

    def has_checksum(self, checksum: str) -> bool:
        return self.remote_key_for(checksum) is not None

    def remote_key_for(self, checksum: str) -> str | None:
        row = self._conn.execute(
            "SELECT remote_key FROM gallery_asset WHERE checksum = ? LIMIT 1", (checksum,)
        ).fetchone()
        return row["remote_key"] if row else None

    # ── gallery_asset ────────────────────────────────────────────────────

    def insert_asset(self, remote_key: str, checksum: str, photo, now_ms: int) -> None:
        """One gallery_asset row. INSERT OR IGNORE on the checksum primary key,
        so a duplicate file leaves the first row untouched. See the spec's
        section 3 for the column-by-column mapping."""
        # Guard against the 2026-06-17 corruption class: an epoch-ms *string*
        # would be stored with TEXT affinity and shift the phone's sort.
        assert isinstance(now_ms, int), f"now_ms must be int, got {type(now_ms)}: {now_ms!r}"

        path = photo.local_path
        sidecar = photo.sidecar
        if sidecar is not None:
            taken_ms = int(sidecar.photo_taken_at.timestamp() * 1000)
        else:
            taken_ms = int(os.path.getmtime(path) * 1000)
        assert isinstance(taken_ms, int)

        is_video = bool(photo.is_video)
        info = ImageInfo() if is_video else probe_image(path)
        duration_ms = (probe_duration_ms(path) or 0) if is_video else 0

        has_location = bool(sidecar is not None and sidecar.latitude is not None and sidecar.longitude is not None)
        latitude = float(sidecar.latitude) if has_location else 0.0
        longitude = float(sidecar.longitude) if has_location else 0.0

        camera_words = " ".join(w for w in (info.camera_make, info.camera_model) if w)

        self._conn.execute(
            """
            INSERT OR IGNORE INTO gallery_asset (
              checksum, type, name, name_normalized, local_id, remote_key, thumb_key,
              live_photo_key, face_sidecar_key, width, height, duration_ms, orientation,
              sort_time_utc_ms, added_at_utc_ms, file_modified_utc_ms,
              latitude, longitude, has_location, place_city, place_state, place_country,
              camera_make, camera_model, lens, iso, f_number, exposure_time, focal_length,
              file_size_bytes, mime_type, is_favorite, visibility,
              backup_state, backed_up_at_utc_ms, backup_attempts, backup_error,
              face_scanned_at_ms, ocr_scanned_at_ms, label_scanned_at_ms, label_model, label_failures,
              ocr_text, label_text, camera_text, month_day
            ) VALUES (
              ?, ?, ?, ?, '', ?, ?,
              '', '', ?, ?, ?, ?,
              ?, ?, ?,
              ?, ?, ?, '', '', '',
              ?, ?, '', 0, 0.0, '', 0.0,
              ?, ?, ?, 0,
              1, ?, 0, '',
              0, 0, 0, '', 0,
              '', '', ?, ?
            )
            """,
            (
                checksum,
                2 if is_video else 1,
                photo.filename,
                fold_for_search(photo.filename),
                remote_key,
                f".thumbs/{remote_key}",
                info.width, info.height, duration_ms, info.orientation,
                taken_ms, now_ms, int(os.path.getmtime(path) * 1000),
                latitude, longitude, 1 if has_location else 0,
                info.camera_make, info.camera_model,
                os.path.getsize(path),
                content_type_for(photo.extension),
                1 if (sidecar is not None and sidecar.favorited) else 0,
                now_ms,
                fold_for_search(camera_words),
                month_day_of(taken_ms),
            ),
        )

    def set_ocr(self, checksum: str, text: str) -> None:
        """Stored unfolded, like AssetWriter.setOcr: FTS5's unicode61
        tokenizer normalises for matching, and the raw text keeps its casing
        for display."""
        self._conn.execute("UPDATE gallery_asset SET ocr_text = ? WHERE checksum = ?", (text, checksum))

    def set_labels(self, checksum: str, labels: list[tuple[str, float]]) -> None:
        """Replaces every gallery_label row for `checksum` (an empty list is
        the "scanned, found nothing" case) and recomputes label_text via the
        one shared helper. Dedupes to the highest confidence per label first,
        because gallery_label's primary key is (checksum, label)."""
        best: dict[str, float] = {}
        for label, confidence in labels:
            if label not in best or confidence > best[label]:
                best[label] = float(confidence)
        deduped = list(best.items())

        self._conn.execute("DELETE FROM gallery_label WHERE checksum = ?", (checksum,))
        self._conn.executemany(
            "INSERT INTO gallery_label (checksum, label, confidence) VALUES (?, ?, ?)",
            [(checksum, label, confidence) for label, confidence in deduped],
        )
        self._conn.execute(
            "UPDATE gallery_asset SET label_text = ? WHERE checksum = ?",
            (compute_label_text(deduped), checksum),
        )
        # Best-effort, fully isolated: a missing `requests`, no GEMINI_API_KEY,
        # or any network failure must never escape into the ML loop.
        try:
            import label_embedder
            label_embedder.resolve(self._conn, [label for label, _ in deduped])
        except Exception:
            pass

    def mark_scanned(self, checksum: str, kind: str, now_ms: int) -> None:
        """Stamps {kind}_scanned_at_ms. Must be called after every *attempted*
        scan, found-something or not: zero means "never scanned" to the phone,
        which then re-runs paid labelling over the whole library."""
        column = _SCAN_COLUMNS.get(kind)
        if column is None:
            raise ValueError(f"kind must be one of {sorted(_SCAN_COLUMNS)}, got {kind!r}")
        assert isinstance(now_ms, int) and now_ms > 0, f"now_ms must be a positive int, got {now_ms!r}"
        self._conn.execute(f"UPDATE gallery_asset SET {column} = ? WHERE checksum = ?", (now_ms, checksum))

    # ── faces / people ───────────────────────────────────────────────────

    def insert_person(self, person_id: str) -> None:
        self._conn.execute(
            "INSERT OR IGNORE INTO person (person_id, name, cover_face_id, is_confirmed) VALUES (?, '', '', 0)",
            (person_id,),
        )

    def insert_face(self, face_id: str, checksum: str, person_id: str, bbox) -> None:
        """Box stored in a 10000x10000 normalised frame, as the old importer
        and the phone's own detector do."""
        def sc(v): return round(v * 10000)
        self._conn.execute(
            """
            INSERT OR IGNORE INTO gallery_face
              (face_id, checksum, person_id, image_width, image_height,
               bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2, has_embedding)
            VALUES (?, ?, ?, 10000, 10000, ?, ?, ?, ?, 0)
            """,
            (face_id, checksum, person_id, sc(bbox.left), sc(bbox.top), sc(bbox.right), sc(bbox.bottom)),
        )

    def set_face_sidecar_key(self, checksum: str, key: str) -> None:
        self._conn.execute("UPDATE gallery_asset SET face_sidecar_key = ? WHERE checksum = ?", (key, checksum))

    # ── albums ───────────────────────────────────────────────────────────

    def insert_album(self, album_id: str, name: str) -> None:
        self._conn.execute("INSERT OR IGNORE INTO album (album_id, name) VALUES (?, ?)", (album_id, name))

    def link_asset_album(self, checksum: str, album_id: str) -> None:
        self._conn.execute(
            "INSERT OR IGNORE INTO gallery_album_asset (album_id, checksum) VALUES (?, ?)",
            (album_id, checksum),
        )

    def conn(self) -> sqlite3.Connection:
        return self._conn

    def commit(self):
        self._conn.commit()

    def close(self):
        self._conn.commit()
        self._conn.close()
