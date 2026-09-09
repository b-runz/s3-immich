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

    def conn(self) -> sqlite3.Connection:
        return self._conn

    def commit(self):
        self._conn.commit()

    def close(self):
        self._conn.commit()
        self._conn.close()
