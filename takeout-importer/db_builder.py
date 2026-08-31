import hashlib
import json
import os
import sqlite3
import time
from datetime import datetime, timezone

from media_probe import probe_duration_ms


# ── Schema DDL (version 28) ────────────────────────────────────────────────

_CREATE_USER_ENTITY = """
CREATE TABLE IF NOT EXISTS user_entity (
  id TEXT NOT NULL,
  name TEXT NOT NULL,
  email TEXT NOT NULL,
  has_profile_image INTEGER NOT NULL DEFAULT 0 CHECK (has_profile_image IN (0, 1)),
  profile_changed_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  avatar_color INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_AUTH_USER_ENTITY = """
CREATE TABLE IF NOT EXISTS auth_user_entity (
  id TEXT NOT NULL,
  name TEXT NOT NULL,
  email TEXT NOT NULL,
  is_admin INTEGER NOT NULL DEFAULT 0 CHECK (is_admin IN (0, 1)),
  has_profile_image INTEGER NOT NULL DEFAULT 0 CHECK (has_profile_image IN (0, 1)),
  profile_changed_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  avatar_color INTEGER NOT NULL DEFAULT 0,
  quota_size_in_bytes INTEGER NOT NULL DEFAULT 0,
  quota_usage_in_bytes INTEGER NOT NULL DEFAULT 0,
  pin_code TEXT,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_PARTNER_ENTITY = """
CREATE TABLE IF NOT EXISTS partner_entity (
  shared_by_id TEXT NOT NULL REFERENCES user_entity (id) ON DELETE CASCADE,
  shared_with_id TEXT NOT NULL REFERENCES user_entity (id) ON DELETE CASCADE,
  in_timeline INTEGER NOT NULL DEFAULT 0 CHECK (in_timeline IN (0, 1)),
  PRIMARY KEY (shared_by_id, shared_with_id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_STACK_ENTITY = """
CREATE TABLE IF NOT EXISTS stack_entity (
  id TEXT NOT NULL,
  created_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  updated_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  owner_id TEXT NOT NULL REFERENCES user_entity (id) ON DELETE CASCADE,
  primary_asset_id TEXT NOT NULL,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_REMOTE_ASSET_ENTITY = """
CREATE TABLE IF NOT EXISTS remote_asset_entity (
  id TEXT NOT NULL,
  name TEXT NOT NULL,
  type INTEGER NOT NULL,
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%S.000Z', 'now')),
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%S.000Z', 'now')),
  width INTEGER,
  height INTEGER,
  duration_ms INTEGER,
  checksum TEXT NOT NULL,
  is_favorite INTEGER NOT NULL DEFAULT 0 CHECK (is_favorite IN (0, 1)),
  owner_id TEXT NOT NULL REFERENCES user_entity (id) ON DELETE CASCADE,
  local_date_time TEXT,
  thumb_hash TEXT,
  deleted_at TEXT,
  uploaded_at TEXT,
  live_photo_video_id TEXT,
  visibility INTEGER NOT NULL DEFAULT 0,
  stack_id TEXT,
  library_id TEXT,
  is_edited INTEGER NOT NULL DEFAULT 0 CHECK (is_edited IN (0, 1)),
  source_device_id TEXT,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_REMOTE_EXIF_ENTITY = """
CREATE TABLE IF NOT EXISTS remote_exif_entity (
  asset_id TEXT NOT NULL REFERENCES remote_asset_entity (id) ON DELETE CASCADE,
  city TEXT,
  state TEXT,
  country TEXT,
  date_time_original TEXT,
  description TEXT,
  height INTEGER,
  width INTEGER,
  exposure_time TEXT,
  f_number REAL,
  file_size INTEGER,
  focal_length REAL,
  latitude REAL,
  longitude REAL,
  iso INTEGER,
  make TEXT,
  model TEXT,
  lens TEXT,
  orientation TEXT,
  time_zone TEXT,
  rating INTEGER,
  projection_type TEXT,
  PRIMARY KEY (asset_id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_REMOTE_ALBUM_ENTITY = """
CREATE TABLE IF NOT EXISTS remote_album_entity (
  id TEXT NOT NULL,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%S.000Z', 'now')),
  updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%S.000Z', 'now')),
  thumbnail_asset_id TEXT REFERENCES remote_asset_entity (id) ON DELETE SET NULL,
  is_activity_enabled INTEGER NOT NULL DEFAULT 1 CHECK (is_activity_enabled IN (0, 1)),
  "order" INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_REMOTE_ALBUM_ASSET_ENTITY = """
CREATE TABLE IF NOT EXISTS remote_album_asset_entity (
  asset_id TEXT NOT NULL REFERENCES remote_asset_entity (id) ON DELETE CASCADE,
  album_id TEXT NOT NULL REFERENCES remote_album_entity (id) ON DELETE CASCADE,
  PRIMARY KEY (asset_id, album_id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_REMOTE_ALBUM_USER_ENTITY = """
CREATE TABLE IF NOT EXISTS remote_album_user_entity (
  album_id TEXT NOT NULL REFERENCES remote_album_entity (id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES user_entity (id) ON DELETE CASCADE,
  role INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (album_id, user_id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_REMOTE_ASSET_CLOUD_ID_ENTITY = """
CREATE TABLE IF NOT EXISTS remote_asset_cloud_id_entity (
  asset_id TEXT NOT NULL REFERENCES remote_asset_entity (id) ON DELETE CASCADE,
  cloud_id TEXT,
  created_at INTEGER,
  adjustment_time INTEGER,
  latitude REAL,
  longitude REAL,
  PRIMARY KEY (asset_id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_PERSON_ENTITY = """
CREATE TABLE IF NOT EXISTS person_entity (
  id TEXT NOT NULL,
  created_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  updated_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  owner_id TEXT NOT NULL REFERENCES user_entity (id) ON DELETE CASCADE,
  name TEXT NOT NULL DEFAULT '',
  face_asset_id TEXT,
  is_favorite INTEGER NOT NULL DEFAULT 0 CHECK (is_favorite IN (0, 1)),
  is_hidden INTEGER NOT NULL DEFAULT 0 CHECK (is_hidden IN (0, 1)),
  color TEXT,
  birth_date INTEGER,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_ASSET_FACE_ENTITY = """
CREATE TABLE IF NOT EXISTS asset_face_entity (
  id TEXT NOT NULL,
  asset_id TEXT NOT NULL REFERENCES remote_asset_entity (id) ON DELETE CASCADE,
  person_id TEXT REFERENCES person_entity (id) ON DELETE SET NULL,
  image_width INTEGER NOT NULL,
  image_height INTEGER NOT NULL,
  bounding_box_x1 INTEGER NOT NULL,
  bounding_box_y1 INTEGER NOT NULL,
  bounding_box_x2 INTEGER NOT NULL,
  bounding_box_y2 INTEGER NOT NULL,
  source_type TEXT NOT NULL DEFAULT 'ml_kit',
  is_visible INTEGER NOT NULL DEFAULT 1 CHECK (is_visible IN (0, 1)),
  deleted_at INTEGER,
  has_embedding INTEGER NOT NULL DEFAULT 0 CHECK (has_embedding IN (0, 1)),
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_MEMORY_ENTITY = """
CREATE TABLE IF NOT EXISTS memory_entity (
  id TEXT NOT NULL,
  created_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  updated_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  deleted_at INTEGER,
  owner_id TEXT NOT NULL REFERENCES user_entity (id) ON DELETE CASCADE,
  type INTEGER NOT NULL,
  data TEXT NOT NULL,
  is_saved INTEGER NOT NULL DEFAULT 0 CHECK (is_saved IN (0, 1)),
  memory_at INTEGER NOT NULL,
  seen_at INTEGER,
  show_at INTEGER,
  hide_at INTEGER,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_MEMORY_ASSET_ENTITY = """
CREATE TABLE IF NOT EXISTS memory_asset_entity (
  asset_id TEXT NOT NULL REFERENCES remote_asset_entity (id) ON DELETE CASCADE,
  memory_id TEXT NOT NULL REFERENCES memory_entity (id) ON DELETE CASCADE,
  PRIMARY KEY (asset_id, memory_id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_STORE_ENTITY = """
CREATE TABLE IF NOT EXISTS store_entity (
  id INTEGER NOT NULL,
  value TEXT NOT NULL,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_LOCAL_ASSET_ENTITY = """
CREATE TABLE IF NOT EXISTS local_asset_entity (
  id TEXT NOT NULL,
  name TEXT NOT NULL,
  type INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  width INTEGER,
  height INTEGER,
  duration_ms INTEGER,
  checksum TEXT NOT NULL,
  is_favorite INTEGER NOT NULL DEFAULT 0 CHECK (is_favorite IN (0, 1)),
  local_date_time INTEGER,
  thumb_hash TEXT,
  adjustment_time INTEGER,
  latitude REAL,
  longitude REAL,
  i_cloud_id TEXT,
  playback_style INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_LOCAL_ALBUM_ENTITY = """
CREATE TABLE IF NOT EXISTS local_album_entity (
  id TEXT NOT NULL,
  name TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  backup_selection_type INTEGER NOT NULL DEFAULT 0,
  linked_remote_album_id TEXT,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_LOCAL_ALBUM_ASSET_ENTITY = """
CREATE TABLE IF NOT EXISTS local_album_asset_entity (
  asset_id TEXT NOT NULL REFERENCES local_asset_entity (id) ON DELETE CASCADE,
  album_id TEXT NOT NULL REFERENCES local_album_entity (id) ON DELETE CASCADE,
  marker_ INTEGER,
  PRIMARY KEY (asset_id, album_id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_TRASHED_LOCAL_ASSET_ENTITY = """
CREATE TABLE IF NOT EXISTS trashed_local_asset_entity (
  id TEXT NOT NULL,
  name TEXT NOT NULL,
  type INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  width INTEGER,
  height INTEGER,
  duration_ms INTEGER,
  checksum TEXT NOT NULL,
  is_favorite INTEGER NOT NULL DEFAULT 0 CHECK (is_favorite IN (0, 1)),
  local_date_time INTEGER,
  thumb_hash TEXT,
  source INTEGER NOT NULL DEFAULT 0,
  playback_style INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_ASSET_EDIT_ENTITY = """
CREATE TABLE IF NOT EXISTS asset_edit_entity (
  id TEXT NOT NULL,
  asset_id TEXT NOT NULL REFERENCES remote_asset_entity (id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  updated_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  PRIMARY KEY (id)
) WITHOUT ROWID, STRICT;
"""

_CREATE_SETTINGS_ENTITY = """
CREATE TABLE IF NOT EXISTS settings (
  key TEXT NOT NULL,
  value TEXT NOT NULL,
  updated_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now') * 1000),
  PRIMARY KEY (key)
) WITHOUT ROWID, STRICT;
"""

_CREATE_USER_METADATA_ENTITY = """
CREATE TABLE IF NOT EXISTS user_metadata (
  user_id TEXT NOT NULL REFERENCES user_entity (id) ON DELETE CASCADE,
  key TEXT NOT NULL,
  value TEXT NOT NULL,
  PRIMARY KEY (user_id, key)
) WITHOUT ROWID, STRICT;
"""

# ML tables (non-STRICT, not STRICT-mode compatible with FTS5)
_CREATE_ASSET_LABEL_ENTITY = """
CREATE TABLE IF NOT EXISTS asset_label_entity (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  asset_id TEXT NOT NULL,
  label TEXT NOT NULL,
  source TEXT NOT NULL DEFAULT 'imageLabeler',
  confidence REAL NOT NULL,
  bbox_x REAL,
  bbox_y REAL,
  bbox_w REAL,
  bbox_h REAL
);
"""

_CREATE_LABEL_EMBEDDING_ENTITY = """
CREATE TABLE IF NOT EXISTS label_embedding_entity (
  label TEXT NOT NULL,
  embedding BLOB NOT NULL,
  model TEXT NOT NULL,
  resolved_at INTEGER NOT NULL,
  PRIMARY KEY (label)
);
"""

_CREATE_ASSET_FTS = """
CREATE VIRTUAL TABLE IF NOT EXISTS asset_fts USING fts5(
  asset_id UNINDEXED,
  ocr_text,
  labels,
  tokenize = 'unicode61'
);
"""

# Presence table: one row per (asset_id, kind) means "a scan of that kind
# ('face' | 'ocr' | 'label') was attempted for this image", regardless of
# outcome. Without this, "processed" has no way to tell "never scanned" apart
# from "scanned, genuinely found nothing" for an asset scanned by a *different*
# device (e.g. this importer) — a no-face landscape photo produces zero
# asset_face_entity rows either way. Replaces the three near-identical
# per-kind presence tables this used to be split across.
_CREATE_ASSET_SCAN_ENTITY = """
CREATE TABLE IF NOT EXISTS asset_scan_entity (
  asset_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  PRIMARY KEY (asset_id, kind)
);
"""

# ── Indexes ────────────────────────────────────────────────────────────────

_INDEXES = [
    "CREATE UNIQUE INDEX IF NOT EXISTS UQ_remote_assets_owner_checksum ON remote_asset_entity (owner_id, checksum) WHERE (library_id IS NULL);",
    "CREATE UNIQUE INDEX IF NOT EXISTS UQ_remote_assets_owner_library_checksum ON remote_asset_entity (owner_id, library_id, checksum) WHERE (library_id IS NOT NULL);",
    "CREATE INDEX IF NOT EXISTS idx_remote_asset_checksum ON remote_asset_entity (checksum);",
    "CREATE INDEX IF NOT EXISTS idx_remote_asset_stack_id ON remote_asset_entity (stack_id);",
    "CREATE INDEX IF NOT EXISTS idx_remote_asset_owner_visibility_deleted_created ON remote_asset_entity (owner_id, visibility, deleted_at, created_at DESC);",
    "CREATE INDEX IF NOT EXISTS idx_lat_lng ON remote_exif_entity (latitude, longitude);",
    "CREATE INDEX IF NOT EXISTS idx_remote_exif_city ON remote_exif_entity (city) WHERE city IS NOT NULL;",
    "CREATE INDEX IF NOT EXISTS idx_remote_album_asset_album_asset ON remote_album_asset_entity (album_id, asset_id);",
    "CREATE INDEX IF NOT EXISTS idx_person_owner_id ON person_entity (owner_id);",
    "CREATE INDEX IF NOT EXISTS idx_asset_face_person_id ON asset_face_entity (person_id);",
    "CREATE INDEX IF NOT EXISTS idx_asset_face_asset_id ON asset_face_entity (asset_id);",
    "CREATE INDEX IF NOT EXISTS idx_asset_face_visible_person ON asset_face_entity (person_id, asset_id) WHERE is_visible = 1 AND deleted_at IS NULL;",
    "CREATE INDEX IF NOT EXISTS idx_partner_shared_with_id ON partner_entity (shared_with_id);",
    "CREATE INDEX IF NOT EXISTS idx_stack_primary_asset_id ON stack_entity (primary_asset_id);",
    "CREATE INDEX IF NOT EXISTS idx_remote_asset_cloud_id ON remote_asset_cloud_id_entity (cloud_id);",
    "CREATE INDEX IF NOT EXISTS idx_local_asset_cloud_id ON local_asset_entity (i_cloud_id);",
    "CREATE INDEX IF NOT EXISTS idx_local_album_asset_album_asset ON local_album_asset_entity (album_id, asset_id);",
    "CREATE INDEX IF NOT EXISTS idx_trashed_local_asset_checksum ON trashed_local_asset_entity (checksum);",
    "CREATE INDEX IF NOT EXISTS idx_trashed_local_asset_album ON trashed_local_asset_entity (id);",
    "CREATE INDEX IF NOT EXISTS idx_asset_edit_asset_id ON asset_edit_entity (asset_id);",
    "CREATE INDEX IF NOT EXISTS idx_asset_label_asset ON asset_label_entity (asset_id);",
    "CREATE INDEX IF NOT EXISTS idx_asset_label_label ON asset_label_entity (label);",
]

_ALL_TABLES = [
    _CREATE_USER_ENTITY,
    _CREATE_AUTH_USER_ENTITY,
    _CREATE_USER_METADATA_ENTITY,
    _CREATE_PARTNER_ENTITY,
    _CREATE_STACK_ENTITY,
    _CREATE_REMOTE_ASSET_ENTITY,
    _CREATE_REMOTE_EXIF_ENTITY,
    _CREATE_REMOTE_ALBUM_ENTITY,
    _CREATE_REMOTE_ALBUM_ASSET_ENTITY,
    _CREATE_REMOTE_ALBUM_USER_ENTITY,
    _CREATE_REMOTE_ASSET_CLOUD_ID_ENTITY,
    _CREATE_PERSON_ENTITY,
    _CREATE_ASSET_FACE_ENTITY,
    _CREATE_MEMORY_ENTITY,
    _CREATE_MEMORY_ASSET_ENTITY,
    _CREATE_STORE_ENTITY,
    _CREATE_LOCAL_ASSET_ENTITY,
    _CREATE_LOCAL_ALBUM_ENTITY,
    _CREATE_LOCAL_ALBUM_ASSET_ENTITY,
    _CREATE_TRASHED_LOCAL_ASSET_ENTITY,
    _CREATE_ASSET_EDIT_ENTITY,
    _CREATE_SETTINGS_ENTITY,
    _CREATE_ASSET_LABEL_ENTITY,
    _CREATE_LABEL_EMBEDDING_ENTITY,
    _CREATE_ASSET_FTS,
    _CREATE_ASSET_SCAN_ENTITY,
]


def apply_pragmas(conn: sqlite3.Connection) -> None:
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    conn.execute("PRAGMA synchronous = NORMAL")
    conn.execute("PRAGMA cache_size = -32000")
    conn.execute("PRAGMA temp_store = MEMORY")


def set_schema_version(conn: sqlite3.Connection, version: int = 28) -> None:
    """Stamps the generated DB's PRAGMA user_version to match the phone's Drift
    schemaVersion.

    Nothing reads this value. It used to be a coordinated handshake: the phone's
    DbSyncService refused to merge a remote DB reporting less than its own
    minimum, so this counter had to be bumped on every phone-incompatible format
    change. That gate was removed on 2026-08-31 — it refused by returning rather
    than throwing, so a refusal looked like a successful pull and let push()
    publish an empty DB over 7,075 assets. Schema compatibility is now handled
    operationally: wipe the phone, update S3, pull. The field is kept only so a
    generated file is self-describing; keep it equal to Drift's schemaVersion.
    """
    conn.execute(f"PRAGMA user_version = {version}")


def status_payload(asset_count: int | None = None, now_ms: int | None = None) -> bytes:
    """Builds the .meta/db-status.json body.

    `assetCount` lets the phone's DbSyncService.push() refuse to replace the
    remote DB with a smaller one without downloading it first. It is omitted
    rather than defaulted to 0 when unknown: the phone reads a missing field as
    "unknown" and falls back to refusing an empty push, while an explicit 0
    would read as "the remote legitimately holds nothing" and let one through.
    """
    payload: dict[str, int] = {
        "lastModified": int(time.time() * 1000) if now_ms is None else now_ms,
    }
    if asset_count is not None:
        payload["assetCount"] = asset_count
    return json.dumps(payload).encode()


def iso8601_from_epoch_ms(epoch_ms: int) -> str:
    """Formats an epoch-ms integer as the exact ISO-8601 text shape the
    phone's Drift schema stores dates in: millisecond-precision UTC with a
    literal '.000Z' suffix (not real sub-second precision) — equivalent to
    the phone's own `strftime('%Y-%m-%dT%H:%M:%S.000Z', epoch_ms/1000,
    'unixepoch')`. Writing this shape at the source means the phone's merge
    code no longer needs to sniff/convert epoch-ms integers on every pull()."""
    return datetime.fromtimestamp(epoch_ms / 1000, tz=timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%S.000Z"
    )


def album_id_for(folder_name: str) -> str:
    """Stable UUID from folder name so re-runs don't create duplicate albums."""
    digest = hashlib.sha1(folder_name.encode()).digest()
    hex_ = digest[:16].hex()
    return f"{hex_[:8]}-{hex_[8:12]}-{hex_[12:16]}-{hex_[16:20]}-{hex_[20:32]}"


def insert_ocr_text(conn: sqlite3.Connection, asset_id: str,
                    ocr_text: str, labels: str = "") -> None:
    conn.execute(
        "INSERT OR REPLACE INTO asset_fts(asset_id, ocr_text, labels) VALUES (?, ?, ?)",
        (asset_id, ocr_text, labels),
    )


class DbBuilder:
    def __init__(self, path: str, create: bool = True):
        self._conn = sqlite3.connect(path)
        self._conn.row_factory = sqlite3.Row
        apply_pragmas(self._conn)
        if create:
            self._create_schema()
            set_schema_version(self._conn)

    def _create_schema(self):
        for stmt in _ALL_TABLES:
            self._conn.execute(stmt)
        for stmt in _INDEXES:
            self._conn.execute(stmt)
        self._conn.commit()

    def checksum_exists(self, owner_id: str, checksum: str) -> bool:
        row = self._conn.execute(
            "SELECT id FROM remote_asset_entity "
            "WHERE owner_id = ? AND checksum = ? LIMIT 1",
            (owner_id, checksum),
        ).fetchone()
        return row is not None

    def get_id_by_checksum(self, owner_id: str, checksum: str) -> str | None:
        row = self._conn.execute(
            "SELECT id FROM remote_asset_entity "
            "WHERE owner_id = ? AND checksum = ? LIMIT 1",
            (owner_id, checksum),
        ).fetchone()
        return row["id"] if row else None

    def insert_asset(self, asset_id: str, photo, checksum: str,
                     owner_id: str, now_ms: int) -> None:
        from scanner import TakeoutPhoto
        sidecar = photo.sidecar
        if sidecar:
            created_ms = int(sidecar.photo_taken_at.timestamp() * 1000)
        else:
            created_ms = int(os.path.getmtime(photo.local_path) * 1000)

        # Guard against ever repeating the 2026-06-17 data corruption: a raw
        # epoch-ms digit string (not a real int) got written into these date
        # columns by some external tool, and because SQLite stores it with
        # TEXT affinity, the mobile app's `typeof(col) = 'integer'` merge
        # check silently let it through unconverted, crashing DateTime.parse
        # on the phone. Fail loudly here instead of writing bad data.
        assert isinstance(now_ms, int), f"now_ms must be int, got {type(now_ms)}: {now_ms!r}"
        assert isinstance(created_ms, int), f"created_ms must be int, got {type(created_ms)}: {created_ms!r}"

        asset_type = 1 if not photo.is_video else 2
        duration_ms = probe_duration_ms(photo.local_path) if photo.is_video else None

        created_at = iso8601_from_epoch_ms(created_ms)
        updated_at = iso8601_from_epoch_ms(now_ms)

        self._conn.execute("""
            INSERT OR IGNORE INTO remote_asset_entity
              (id, name, type, created_at, updated_at, checksum,
               is_favorite, owner_id, local_date_time, visibility,
               uploaded_at, source_device_id, duration_ms)
            VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, 0, ?, 'google-takeout', ?)
        """, (asset_id, photo.filename, asset_type, created_at,
              updated_at, checksum, owner_id, created_at, updated_at, duration_ms))

        self._conn.execute("""
            INSERT OR IGNORE INTO remote_exif_entity
              (asset_id, date_time_original, latitude, longitude,
               description, file_size)
            VALUES (?, ?, ?, ?, ?, ?)
        """, (asset_id,
              created_at,
              sidecar.latitude if sidecar else None,
              sidecar.longitude if sidecar else None,
              sidecar.description if sidecar else None,
              os.path.getsize(photo.local_path)))

    def mark_scanned(self, asset_id: str, kind: str) -> None:
        """Records that a scan of `kind` ('face' | 'ocr' | 'label') was
        attempted for asset_id, regardless of whether anything was found.
        Must be called unconditionally after every attempted scan (not just
        when results are found) — see module docstring on asset_scan_entity
        above."""
        self._conn.execute(
            "INSERT OR IGNORE INTO asset_scan_entity (asset_id, kind) VALUES (?, ?)",
            (asset_id, kind),
        )

    def insert_face(self, face_id: str, asset_id: str, person_id: str, bbox) -> None:
        def sc(v): return round(v * 10000)
        self._conn.execute("""
            INSERT OR IGNORE INTO asset_face_entity
              (id, asset_id, person_id, image_width, image_height,
               bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
               source_type, is_visible, has_embedding)
            VALUES (?, ?, ?, 10000, 10000, ?, ?, ?, ?, 'ml_kit', 1, 0)
        """, (face_id, asset_id, person_id,
              sc(bbox.left), sc(bbox.top), sc(bbox.right), sc(bbox.bottom)))

    def insert_person(self, person_id: str, owner_id: str,
                      face_asset_key: str | None) -> None:
        now_ms = int(datetime.now(tz=timezone.utc).timestamp() * 1000)
        self._conn.execute("""
            INSERT OR IGNORE INTO person_entity
              (id, created_at, updated_at, owner_id, name,
               face_asset_id, is_favorite, is_hidden)
            VALUES (?, ?, ?, ?, '', ?, 0, 0)
        """, (person_id, now_ms, now_ms, owner_id, face_asset_key))

    def insert_label(self, asset_id: str, label: str, confidence: float) -> None:
        self._conn.execute("""
            INSERT INTO asset_label_entity (asset_id, label, source, confidence)
            VALUES (?, ?, 'imageLabeler', ?)
        """, (asset_id, label, confidence))
        # Best-effort, fully isolated: an import error (e.g. `requests` not
        # installed because requirements.txt wasn't reinstalled) or any other
        # failure must never escape insert_label, or migrate.py's per-asset
        # handler would swallow the whole rest of that asset's label loop.
        try:
            import label_embedder
            label_embedder.resolve(self._conn, [label])
        except Exception:
            pass

    def insert_album(self, album_id: str, name: str, owner_id: str) -> None:
        now_iso = iso8601_from_epoch_ms(int(datetime.now(tz=timezone.utc).timestamp() * 1000))
        self._conn.execute("""
            INSERT OR IGNORE INTO remote_album_entity
              (id, name, description, created_at, updated_at, "order")
            VALUES (?, ?, '', ?, ?, 0)
        """, (album_id, name, now_iso, now_iso))
        # role 2 = owner (AlbumUserRole enum: editor=0, viewer=1, owner=2)
        self._conn.execute("""
            INSERT OR IGNORE INTO remote_album_user_entity (album_id, user_id, role)
            VALUES (?, ?, 2)
        """, (album_id, owner_id))

    def link_asset_album(self, asset_id: str, album_id: str) -> None:
        self._conn.execute("""
            INSERT OR IGNORE INTO remote_album_asset_entity (asset_id, album_id)
            VALUES (?, ?)
        """, (asset_id, album_id))
        self._conn.execute("""
            UPDATE remote_album_entity SET thumbnail_asset_id = ?
            WHERE id = ? AND thumbnail_asset_id IS NULL
        """, (asset_id, album_id))

    def insert_owner(self, owner_id: str, name: str, email: str) -> None:
        self._conn.execute("""
            INSERT OR IGNORE INTO user_entity (id, name, email, has_profile_image, avatar_color)
            VALUES (?, ?, ?, 0, 0)
        """, (owner_id, name, email))

    def conn(self) -> sqlite3.Connection:
        return self._conn

    def commit(self):
        self._conn.commit()

    def close(self):
        self._conn.commit()
        self._conn.close()
