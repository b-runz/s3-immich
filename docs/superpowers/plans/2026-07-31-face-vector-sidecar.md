# Face Vector Sidecar Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move raw face embeddings (float32[512] BLOBs) out of `asset_face_entity` — the table that gets fully round-tripped through S3 on every DB push/pull — into a local-only vector store plus per-image gzip'd JSON sidecar files, while keeping on-device and PC face matching working exactly as today.

**Architecture:** `asset_face_entity.face_embedding BLOB` is replaced by a one-bit `has_embedding` flag. Raw vectors move to a second SQLite file (`face_vectors.sqlite` / `face_vectors.db`) that is `ATTACH`ed to the main connection and never uploaded. One gzip'd JSON sidecar per source image (`.faces/{s3Key}.json.gz`) carries every face's vector for cross-device pull-based rehydration.

**Tech Stack:** Dart/Flutter + Drift (mobile), Python + sqlite3 (PC takeout-importer). Both sides already share gzip as an interop format (see `migrate.py`'s `gzip.compress` / `db_sync.service.dart`'s `gzip.decoder` on the DB file itself).

**Reference:** `docs/superpowers/specs/2026-07-30-face-vector-sidecar-design.md` (Approved) and `docs/face-clustering-spec.md` for background on the existing face-clustering feature this builds on.

## Global Constraints

- Vector-store table shape (identical on both sides): `CREATE TABLE face_vectors (face_id TEXT PRIMARY KEY, embedding BLOB NOT NULL)`.
- Sidecar path: `.faces/{s3Key}.json.gz` (mirrors the existing `.thumbs/{s3Key}` convention).
- Sidecar JSON shape: gzip'd `[{"faceId": "<uuid>", "embedding": [0.0123, ...]}, ...]` — one entry per face in that image, one file per image (not per face).
- Assignment/clustering threshold stays `0.40` cosine distance — unchanged by this plan.
- No ANN index, no per-person centroid, no cleanup-on-delete, no PC→S3 pull-back of phone-detected vectors — all explicitly out of scope (per the design doc).
- This sandbox has no `pip`, `numpy`, or `sklearn` installed for the Python side. New Python modules must be stdlib-only so their tests can actually run here; existing modules that already depend on `numpy`/`scikit-learn` (`face_cluster.py`) get mechanical edits verified with `python3 -m py_compile`, not executed.

---

### Task 1: Python — local vector store + sidecar JSON helper module

**Files:**
- Create: `takeout-importer/face_sidecar.py`
- Test: `takeout-importer/tests/test_face_sidecar.py`

**Interfaces:**
- Produces: `default_vectors_path(db_path: str) -> str`, `attach_vector_store(conn: sqlite3.Connection, vectors_path: str) -> None`, `store_embedding(conn: sqlite3.Connection, face_id: str, embedding: bytes) -> None`, `build_sidecar_json(conn: sqlite3.Connection, asset_id: str) -> bytes | None`. Later tasks (2–4) consume all four.

- [ ] **Step 1: Write the failing tests**

Create `takeout-importer/tests/test_face_sidecar.py`:

```python
import gzip
import json
import os
import sqlite3
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from face_sidecar import (
    attach_vector_store,
    build_sidecar_json,
    default_vectors_path,
    store_embedding,
)


def _f32_bytes(values):
    import struct
    return struct.pack(f"<{len(values)}f", *values)


class FaceSidecarTest(unittest.TestCase):
    def setUp(self):
        self.conn = sqlite3.connect(":memory:")
        self.conn.row_factory = sqlite3.Row
        self.conn.execute(
            """
            CREATE TABLE asset_face_entity (
              id TEXT PRIMARY KEY,
              asset_id TEXT NOT NULL,
              has_embedding INTEGER NOT NULL DEFAULT 0
            )
            """
        )
        attach_vector_store(self.conn, ":memory:")

    def tearDown(self):
        self.conn.close()

    def test_default_vectors_path_sits_alongside_the_main_db(self):
        self.assertEqual(default_vectors_path("/data/immich.db"), "/data/face_vectors.db")

    def test_attach_vector_store_is_idempotent(self):
        # setUp already attached ':memory:' as vectors on this connection;
        # calling again must not raise "database vectors is already in use".
        attach_vector_store(self.conn, ":memory:")

    def test_store_embedding_writes_vector_and_sets_flag(self):
        self.conn.execute(
            "INSERT INTO asset_face_entity (id, asset_id) VALUES ('face-1', 'asset-1')"
        )

        store_embedding(self.conn, "face-1", _f32_bytes([0.1, 0.2, 0.3]))

        flag = self.conn.execute(
            "SELECT has_embedding FROM asset_face_entity WHERE id = 'face-1'"
        ).fetchone()
        self.assertEqual(flag["has_embedding"], 1)
        stored = self.conn.execute(
            "SELECT embedding FROM vectors.face_vectors WHERE face_id = 'face-1'"
        ).fetchone()
        self.assertEqual(stored["embedding"], _f32_bytes([0.1, 0.2, 0.3]))

    def test_build_sidecar_json_returns_none_when_no_faces_embedded(self):
        self.conn.execute(
            "INSERT INTO asset_face_entity (id, asset_id) VALUES ('face-1', 'asset-1')"
        )
        self.assertIsNone(build_sidecar_json(self.conn, "asset-1"))

    def test_build_sidecar_json_includes_every_embedded_face_for_that_image_only(self):
        self.conn.execute(
            "INSERT INTO asset_face_entity (id, asset_id) VALUES ('face-1', 'asset-1')"
        )
        self.conn.execute(
            "INSERT INTO asset_face_entity (id, asset_id) VALUES ('face-2', 'asset-1')"
        )
        self.conn.execute(
            "INSERT INTO asset_face_entity (id, asset_id) VALUES ('face-3', 'asset-2')"
        )
        store_embedding(self.conn, "face-1", _f32_bytes([1.0, 0.0]))
        store_embedding(self.conn, "face-2", _f32_bytes([0.0, 1.0]))
        store_embedding(self.conn, "face-3", _f32_bytes([1.0, 1.0]))

        gz = build_sidecar_json(self.conn, "asset-1")
        faces = sorted(json.loads(gzip.decompress(gz)), key=lambda f: f["faceId"])

        self.assertEqual(
            faces,
            [
                {"faceId": "face-1", "embedding": [1.0, 0.0]},
                {"faceId": "face-2", "embedding": [0.0, 1.0]},
            ],
        )


if __name__ == "__main__":
    unittest.main()
```

- [ ] **Step 2: Run to verify it fails**

Run: `python3 -m unittest takeout-importer.tests.test_face_sidecar -v` (run from the repo root so the `takeout-importer` package path resolves; `cd` into `takeout-importer` and run `python3 -m unittest tests.test_face_sidecar -v` also works).
Expected: FAIL / ImportError — `face_sidecar` module does not exist yet.

- [ ] **Step 3: Write the implementation**

Create `takeout-importer/face_sidecar.py`:

```python
"""Local-only face-vector storage and S3 sidecar JSON helpers.

Keeps raw face embeddings out of the synced SQLite DB (asset_face_entity
only carries a `has_embedding` flag, never the vector itself) and out of
the S3-uploaded DB entirely. Vectors live in a second, never-uploaded
SQLite file (`face_vectors.db`, ATTACHed to the main connection as
`vectors`) and are mirrored per source image as gzip'd JSON sidecar files
at `.faces/{asset_id}.json.gz` so other devices can pull them on demand.

Uses stdlib `struct` rather than numpy for the float32 <-> bytes
conversion — this module has no other reason to depend on numpy, and
callers (embed_existing_faces.py, face_cluster.py) already produce/consume
raw float32 bytes via their own numpy arrays' `.tobytes()`.
"""

import gzip
import json
import os
import sqlite3
import struct


def default_vectors_path(db_path: str) -> str:
    """face_vectors.db lives alongside the main DB file."""
    directory = os.path.dirname(os.path.abspath(db_path))
    return os.path.join(directory, "face_vectors.db")


def attach_vector_store(conn: sqlite3.Connection, vectors_path: str) -> None:
    """Idempotent: ATTACH the local vector store and ensure its table exists."""
    attached = {row[1] for row in conn.execute("PRAGMA database_list").fetchall()}
    if "vectors" not in attached:
        conn.execute(f"ATTACH DATABASE '{vectors_path}' AS vectors")
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS vectors.face_vectors (
          face_id TEXT PRIMARY KEY,
          embedding BLOB NOT NULL
        )
        """
    )


def store_embedding(conn: sqlite3.Connection, face_id: str, embedding: bytes) -> None:
    """Write the raw vector locally and flip the synced-DB flag."""
    conn.execute(
        "INSERT OR REPLACE INTO vectors.face_vectors (face_id, embedding) VALUES (?, ?)",
        (face_id, embedding),
    )
    conn.execute(
        "UPDATE asset_face_entity SET has_embedding = 1 WHERE id = ?",
        (face_id,),
    )


def build_sidecar_json(conn: sqlite3.Connection, asset_id: str) -> bytes | None:
    """gzip'd JSON array of every embedded face for one source image.

    Returns None if the image has no embedded faces (nothing to write).
    """
    rows = conn.execute(
        """
        SELECT f.id AS face_id, v.embedding AS embedding
        FROM asset_face_entity f
        JOIN vectors.face_vectors v ON v.face_id = f.id
        WHERE f.asset_id = ?
        """,
        (asset_id,),
    ).fetchall()
    if not rows:
        return None
    faces = [
        {
            "faceId": row["face_id"],
            "embedding": list(struct.unpack(
                f"<{len(row['embedding']) // 4}f", row["embedding"]
            )),
        }
        for row in rows
    ]
    return gzip.compress(json.dumps(faces).encode())
```

- [ ] **Step 4: Run to verify it passes**

Run: `cd takeout-importer && python3 -m unittest tests.test_face_sidecar -v`
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add takeout-importer/face_sidecar.py takeout-importer/tests/test_face_sidecar.py
git commit -m "feat: add local face-vector store and S3 sidecar JSON helpers"
```

---

### Task 2: Python — schema migration in `db_builder.py`

**Files:**
- Modify: `takeout-importer/db_builder.py`
- Test: `takeout-importer/tests/test_db_builder.py` (new)

**Interfaces:**
- Consumes: nothing new.
- Produces: `asset_face_entity` DDL with `has_embedding` instead of `face_embedding`; `DbBuilder.insert_face(face_id, asset_id, person_id, bbox)` (drops the `face_embedding` param — nothing in the codebase passes it since embeddings are only ever added later by `embed_existing_faces.py`, never at initial `migrate.py` insert time).

- [ ] **Step 1: Write the failing tests**

Create `takeout-importer/tests/test_db_builder.py`:

```python
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from db_builder import DbBuilder


class _BBox:
    def __init__(self, left, top, right, bottom):
        self.left, self.top, self.right, self.bottom = left, top, right, bottom


class DbBuilderFaceSchemaTest(unittest.TestCase):
    def test_asset_face_entity_has_flag_not_blob(self):
        db = DbBuilder(":memory:")
        cols = {r[1] for r in db.conn().execute("PRAGMA table_info(asset_face_entity)").fetchall()}
        self.assertNotIn("face_embedding", cols)
        self.assertIn("has_embedding", cols)
        db.close()

    def test_insert_face_defaults_has_embedding_to_zero(self):
        db = DbBuilder(":memory:")
        db.insert_owner("owner-1", "Test", "test@example.com")
        db.conn().execute(
            "INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id) "
            "VALUES ('asset-1', 'a.jpg', 1, 'sum', 'owner-1')"
        )
        db.insert_person("person-1", "owner-1", None)

        db.insert_face("face-1", "asset-1", "person-1", _BBox(0.1, 0.1, 0.5, 0.5))

        row = db.conn().execute(
            "SELECT has_embedding, bounding_box_x1 FROM asset_face_entity WHERE id = 'face-1'"
        ).fetchone()
        self.assertEqual(row["has_embedding"], 0)
        self.assertEqual(row["bounding_box_x1"], 1000)
        db.close()


if __name__ == "__main__":
    unittest.main()
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd takeout-importer && python3 -m unittest tests.test_db_builder -v`
Expected: FAIL — `face_embedding` column still present, `has_embedding` missing (first test fails on the `assertNotIn`/`assertIn` pair).

- [ ] **Step 3: Write the implementation**

In `takeout-importer/db_builder.py`, edit `_CREATE_ASSET_FACE_ENTITY`:

```python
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
```

Bump the schema version (cosmetic — nothing branches on it, but it should reflect the DDL change) — change both occurrences:

```python
def set_schema_version(conn: sqlite3.Connection, version: int = 29) -> None:
    conn.execute(f"PRAGMA user_version = {version}")
```

```python
        if create:
            self._create_schema()
            set_schema_version(self._conn, 29)
```

Replace `insert_face`:

```python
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
```

(`migrate.py`'s only call site — `db.insert_face(face_id, asset_id, person_id, bbox)` — passes no `face_embedding` argument today, so this signature change requires no caller update.)

- [ ] **Step 4: Run to verify it passes**

Run: `cd takeout-importer && python3 -m unittest tests.test_db_builder -v`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add takeout-importer/db_builder.py takeout-importer/tests/test_db_builder.py
git commit -m "feat: replace asset_face_entity.face_embedding BLOB with has_embedding flag"
```

---

### Task 3: Python — `face_cluster.py` reads vectors from the local store

**Files:**
- Modify: `takeout-importer/face_cluster.py`

**Interfaces:**
- Consumes: `face_sidecar.attach_vector_store`, `face_sidecar.default_vectors_path` (Task 1).
- Produces: `cluster_faces(db_path: str, threshold: float = 0.40, vectors_path: str | None = None) -> None` (adds one optional param; existing callers are unaffected).

`face_cluster.py` imports `numpy`/`sklearn` at module scope, which are not installed in this sandbox, so this task is a mechanical, carefully-matched edit verified with `python3 -m py_compile` rather than an executed test. The SQL and control flow it depends on (`attach_vector_store`, the `vectors.face_vectors` table shape) are already covered by Task 1's tests.

- [ ] **Step 1: Edit the imports and connection setup**

In `takeout-importer/face_cluster.py`, after the existing imports, add:

```python
from face_sidecar import attach_vector_store, default_vectors_path
```

Change the `cluster_faces` signature and connection setup:

```python
def cluster_faces(db_path: str, threshold: float = 0.40, vectors_path: str | None = None) -> None:
    """Cluster all faces in the DB and rewrite person_entity / asset_face_entity.

    Parameters
    ----------
    db_path:      path to the SQLite DB file
    threshold:    DBSCAN eps in cosine distance units (0 = identical, 1 = orthogonal)
    vectors_path: path to the local-only face_vectors.db; defaults to a file
                  named face_vectors.db alongside db_path.
    """
    try:
        from sklearn.cluster import DBSCAN
    except ImportError as exc:
        raise ImportError(
            "scikit-learn is not installed. "
            "Install it with: pip install scikit-learn>=1.4"
        ) from exc

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    attach_vector_store(conn, vectors_path or default_vectors_path(db_path))

    # ── 1. Load all faces that have embeddings ─────────────────────────────
    rows = conn.execute(
        """
        SELECT f.id AS id, f.person_id AS person_id, v.embedding AS face_embedding
        FROM asset_face_entity f
        JOIN vectors.face_vectors v ON v.face_id = f.id
        """
    ).fetchall()
```

Everything below this point in the function (building `face_ids`/`person_ids`/`embeddings`, DBSCAN, person creation, `UPDATE asset_face_entity SET person_id`) is unchanged — it already reads from the `rows` result set generically via column names (`r["id"]`, `r["person_id"]`, `r["face_embedding"]`), which the new query still provides under the same aliases.

- [ ] **Step 2: Verify the file still parses**

Run: `python3 -m py_compile takeout-importer/face_cluster.py`
Expected: no output, exit code 0.

- [ ] **Step 3: Commit**

```bash
git add takeout-importer/face_cluster.py
git commit -m "fix: face_cluster reads embeddings from the local vector store, not the synced DB"
```

---

### Task 4: Python — `embed_existing_faces.py` writes vectors + sidecars instead of the BLOB column

**Files:**
- Modify: `takeout-importer/embed_existing_faces.py`

**Interfaces:**
- Consumes: `face_sidecar.attach_vector_store`, `face_sidecar.default_vectors_path`, `face_sidecar.store_embedding`, `face_sidecar.build_sidecar_json` (Task 1); `local_writer.LocalWriter` (existing).
- Produces: no public interface change — same CLI (`--db`, `--thumbs-root`, `--model`, `--threshold`).

`MobileFaceNetEmbedder` (tflite) is not available in this sandbox, so `main()` cannot be executed end-to-end here. This task's storage/sidecar logic is exactly the Task-1-tested `face_sidecar` functions; verify this file with `python3 -m py_compile` and a manual read-through against the design's Section 4 write path.

- [ ] **Step 1: Edit imports**

At the top of `takeout-importer/embed_existing_faces.py`, after the existing `import` lines, add:

```python
from face_sidecar import attach_vector_store, build_sidecar_json, default_vectors_path, store_embedding
from local_writer import LocalWriter
```

- [ ] **Step 2: Replace the ad-hoc column check and query with the flag + vector store**

Replace this block:

```python
    # Add face_embedding column if the DB pre-dates the schema change.
    cols = {r[1] for r in conn.execute("PRAGMA table_info(asset_face_entity)").fetchall()}
    if "face_embedding" not in cols:
        conn.execute("ALTER TABLE asset_face_entity ADD COLUMN face_embedding BLOB")
        conn.commit()
        print("embed_existing_faces: added face_embedding column to asset_face_entity.")

    # Fetch all faces without embeddings, joining person_entity for face_asset_id.
    # face_asset_id in person_entity is stored as "faces/{person_id}.jpg".
    rows = conn.execute(
        """
        SELECT afe.id AS face_id,
               pe.face_asset_id AS face_asset_id
        FROM   asset_face_entity afe
        JOIN   person_entity pe ON pe.id = afe.person_id
        WHERE  afe.face_embedding IS NULL
          AND  pe.face_asset_id IS NOT NULL
        """
    ).fetchall()
```

with:

```python
    # Add has_embedding column if the DB pre-dates the sidecar-vector change.
    cols = {r[1] for r in conn.execute("PRAGMA table_info(asset_face_entity)").fetchall()}
    if "has_embedding" not in cols:
        conn.execute(
            "ALTER TABLE asset_face_entity ADD COLUMN has_embedding "
            "INTEGER NOT NULL DEFAULT 0 CHECK (has_embedding IN (0,1))"
        )
        conn.commit()
        print("embed_existing_faces: added has_embedding column to asset_face_entity.")
    attach_vector_store(conn, default_vectors_path(args.db))

    # One-time migration: this DB may already have face_embedding data from a
    # prior run of this same script, before the sidecar-vector change. Move it
    # into the local vector store, flip the flag, then drop the dead column.
    if "face_embedding" in cols:
        legacy_rows = conn.execute(
            "SELECT id, face_embedding FROM asset_face_entity WHERE face_embedding IS NOT NULL"
        ).fetchall()
        for legacy_row in legacy_rows:
            store_embedding(conn, legacy_row["id"], legacy_row["face_embedding"])
        conn.execute("UPDATE asset_face_entity SET face_embedding = NULL")
        try:
            conn.execute("ALTER TABLE asset_face_entity DROP COLUMN face_embedding")
        except sqlite3.OperationalError:
            pass  # bundled sqlite3 predates DROP COLUMN — leaving it NULL is safe.
        conn.commit()
        print(f"embed_existing_faces: migrated {len(legacy_rows)} legacy embeddings "
              "to the local vector store.")

    # Fetch all faces without embeddings, joining person_entity for face_asset_id.
    # face_asset_id in person_entity is stored as "faces/{person_id}.jpg".
    rows = conn.execute(
        """
        SELECT afe.id AS face_id,
               afe.asset_id AS asset_id,
               pe.face_asset_id AS face_asset_id
        FROM   asset_face_entity afe
        JOIN   person_entity pe ON pe.id = afe.person_id
        WHERE  afe.has_embedding = 0
          AND  pe.face_asset_id IS NOT NULL
        """
    ).fetchall()
```

- [ ] **Step 3: Store the vector instead of writing the BLOB column, and track touched assets**

Replace the per-row loop body:

```python
    for row in rows:
        face_id      = row["face_id"]
        face_asset_id = row["face_asset_id"]  # e.g. "faces/<uuid>.jpg"

        thumb_path = os.path.join(args.thumbs_root, ".thumbs", face_asset_id)

        if not os.path.isfile(thumb_path):
            print(f"  WARN: thumb not found, skipping: {thumb_path}", file=sys.stderr)
            skipped += 1
            continue

        try:
            with open(thumb_path, "rb") as fh:
                jpeg_bytes = fh.read()
            embedding = embedder.embed(jpeg_bytes)
            conn.execute(
                "UPDATE asset_face_entity SET face_embedding = ? WHERE id = ?",
                (embedding.tobytes(), face_id),
            )
        except Exception as exc:
            print(f"  WARN: failed to embed face {face_id}: {exc}", file=sys.stderr)
            skipped += 1
            continue

        processed += 1
        if processed % 100 == 0 or processed == total - skipped:
            print(f"  embedded {processed}/{total - skipped} faces "
                  f"(skipped {skipped})...")

    conn.commit()
    conn.close()
    embedder.close()
```

with:

```python
    touched_assets: set[str] = set()

    for row in rows:
        face_id       = row["face_id"]
        asset_id      = row["asset_id"]
        face_asset_id = row["face_asset_id"]  # e.g. "faces/<uuid>.jpg"

        thumb_path = os.path.join(args.thumbs_root, ".thumbs", face_asset_id)

        if not os.path.isfile(thumb_path):
            print(f"  WARN: thumb not found, skipping: {thumb_path}", file=sys.stderr)
            skipped += 1
            continue

        try:
            with open(thumb_path, "rb") as fh:
                jpeg_bytes = fh.read()
            embedding = embedder.embed(jpeg_bytes)
            store_embedding(conn, face_id, embedding.tobytes())
            touched_assets.add(asset_id)
        except Exception as exc:
            print(f"  WARN: failed to embed face {face_id}: {exc}", file=sys.stderr)
            skipped += 1
            continue

        processed += 1
        if processed % 100 == 0 or processed == total - skipped:
            print(f"  embedded {processed}/{total - skipped} faces "
                  f"(skipped {skipped})...")

    conn.commit()

    if touched_assets:
        print(f"embed_existing_faces: writing {len(touched_assets)} face sidecar files...")
        sink = LocalWriter(args.thumbs_root)
        for asset_id in touched_assets:
            gz = build_sidecar_json(conn, asset_id)
            if gz is not None:
                sink.put(f".faces/{asset_id}.json.gz", gz, "application/json")

    conn.close()
    embedder.close()
```

(`LocalWriter(args.thumbs_root).put(".faces/{asset_id}.json.gz", ...)` writes to `{thumbs_root}/.faces/{asset_id}.json.gz` — the same local-S3-mirror root that `.thumbs/` already lives under, per the `thumb_path` construction a few lines above.)

- [ ] **Step 4: Verify the file still parses**

Run: `python3 -m py_compile takeout-importer/embed_existing_faces.py`
Expected: no output, exit code 0.

- [ ] **Step 5: Commit**

```bash
git add takeout-importer/embed_existing_faces.py
git commit -m "feat: embed_existing_faces writes vectors to the local store + S3 sidecar files"
```

---

### Task 5: Dart — `FaceMlSchema` adds `has_embedding`, attaches the vector store, migrates legacy data

**Files:**
- Modify: `lib/infrastructure/ml/face_ml_schema.dart`
- Test: `test/infrastructure/ml/face_ml_schema_test.dart` (new)

**Interfaces:**
- Produces: `FaceMlSchema.ensureColumns(Drift db, {String? vectorsDbPath})`, `FaceMlSchema.ensureVectorsAttached(DatabaseConnectionUser db, {String? vectorsDbPath})`. Both take an optional path override so tests can pass `':memory:'` instead of touching `path_provider`. Task 6 (repository) and Task 8 (`DbSyncService`) both call `ensureVectorsAttached`.

- [ ] **Step 1: Write the failing tests**

Create `test/infrastructure/ml/face_ml_schema_test.dart`:

```dart
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

Future<void> _insertLegacyFace(Drift db, {required String id, required Float32List embedding}) async {
  await db.customStatement('''
    INSERT INTO asset_face_entity
      (id, asset_id, person_id, image_width, image_height,
       bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
       source_type, is_visible, face_embedding)
    VALUES (?, 'asset-1', NULL, 10000, 10000, 0, 0, 100, 100, 'ml_kit', 1, ?)
  ''', [id, embedding.buffer.asUint8List()]);
}

void main() {
  late Drift db;

  setUp(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
    await db.customStatement('PRAGMA foreign_keys = OFF');
  });

  tearDown(() async {
    await db.close();
  });

  group('FaceMlSchema.ensureColumns', () {
    test('adds has_embedding to asset_face_entity and face_processed to local_asset_entity', () async {
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');

      final faceCols = await db.customSelect('PRAGMA table_info(asset_face_entity)').get();
      expect(faceCols.map((r) => r.data['name'] as String), contains('has_embedding'));

      final assetCols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
      expect(assetCols.map((r) => r.data['name'] as String), contains('face_processed'));
    });

    test('is idempotent when called twice on the same connection', () async {
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');
      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');
      // Reaching here without throwing proves the ATTACH and ALTER TABLE
      // guards both held on the second call.
    });

    test('migrates existing face_embedding BLOB data into the local vector store', () async {
      // Simulate a device upgrading from the pre-sidecar schema: face_embedding
      // already has data, has_embedding does not exist yet.
      await db.customStatement('ALTER TABLE asset_face_entity ADD COLUMN face_embedding BLOB');
      await _insertLegacyFace(db, id: 'face-1', embedding: Float32List.fromList([1.0, 2.0]));

      await FaceMlSchema.ensureColumns(db, vectorsDbPath: ':memory:');

      final flagRow = await db.customSelect(
        'SELECT has_embedding FROM asset_face_entity WHERE id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      expect(flagRow.data['has_embedding'], 1);

      final vectorRow = await db.customSelect(
        'SELECT embedding FROM vectors.face_vectors WHERE face_id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      final blob = vectorRow.data['embedding'] as Uint8List;
      final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
      expect(floats, equals([1.0, 2.0]));

      final remainingCols = await db.customSelect('PRAGMA table_info(asset_face_entity)').get();
      final remainingNames = remainingCols.map((r) => r.data['name'] as String).toSet();
      if (remainingNames.contains('face_embedding')) {
        // DROP COLUMN unsupported by the bundled sqlite3 — acceptable, but
        // the leftover column must be NULLed out, never left with data.
        final leftover = await db.customSelect(
          'SELECT face_embedding FROM asset_face_entity WHERE face_embedding IS NOT NULL',
        ).get();
        expect(leftover, isEmpty);
      }
    });
  });
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `flutter test test/infrastructure/ml/face_ml_schema_test.dart`
Expected: FAIL — `ensureColumns` doesn't accept a `vectorsDbPath` named parameter yet, and `vectors.face_vectors` doesn't exist.

- [ ] **Step 3: Write the implementation**

Replace the full contents of `lib/infrastructure/ml/face_ml_schema.dart`:

```dart
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

class FaceMlSchema {
  FaceMlSchema._();

  /// Idempotent: adds has_embedding to asset_face_entity and face_processed
  /// to local_asset_entity if they don't exist yet, attaches the local-only
  /// face-vectors store, and — if this device still has data in the old
  /// face_embedding BLOB column — migrates it into the vector store.
  static Future<void> ensureColumns(Drift db, {String? vectorsDbPath}) async {
    final faceCols = await db.customSelect('PRAGMA table_info(asset_face_entity)').get();
    final faceColNames = faceCols.map((r) => r.data['name'] as String).toSet();
    if (!faceColNames.contains('has_embedding')) {
      await db.customStatement(
        'ALTER TABLE asset_face_entity ADD COLUMN has_embedding INTEGER NOT NULL DEFAULT 0 '
        'CHECK (has_embedding IN (0,1))',
      );
    }

    final assetCols = await db.customSelect('PRAGMA table_info(local_asset_entity)').get();
    final assetColNames = assetCols.map((r) => r.data['name'] as String).toSet();
    if (!assetColNames.contains('face_processed')) {
      await db.customStatement(
        'ALTER TABLE local_asset_entity ADD COLUMN face_processed INTEGER NOT NULL DEFAULT 0',
      );
    }

    await ensureVectorsAttached(db, vectorsDbPath: vectorsDbPath);

    if (faceColNames.contains('face_embedding')) {
      await _migrateFaceEmbeddingColumn(db);
    }
  }

  /// Idempotent: ATTACHes the local-only face_vectors store (as `vectors`)
  /// on [db] and ensures its table exists. Safe to call multiple times on
  /// the same connection and from multiple call sites (AssetFaceMlRepository,
  /// DbSyncService) — the second call is a no-op.
  static Future<void> ensureVectorsAttached(DatabaseConnectionUser db, {String? vectorsDbPath}) async {
    final attached = await db.customSelect('PRAGMA database_list').get();
    final alreadyAttached = attached.any((r) => r.data['name'] == 'vectors');
    if (!alreadyAttached) {
      final path = vectorsDbPath ?? p.join((await getApplicationDocumentsDirectory()).path, 'face_vectors.sqlite');
      await db.customStatement("ATTACH DATABASE '$path' AS vectors");
    }
    await db.customStatement('''
      CREATE TABLE IF NOT EXISTS vectors.face_vectors (
        face_id TEXT PRIMARY KEY,
        embedding BLOB NOT NULL
      )
    ''');
  }

  /// One-time migration for devices upgrading from the pre-sidecar schema:
  /// moves face_embedding BLOB data into the vector store, sets the flag,
  /// then nulls (and best-effort drops) the now-unused column.
  static Future<void> _migrateFaceEmbeddingColumn(Drift db) async {
    final rows = await db.customSelect(
      'SELECT id, face_embedding FROM asset_face_entity WHERE face_embedding IS NOT NULL',
    ).get();
    for (final row in rows) {
      final id = row.data['id'] as String;
      final blob = row.data['face_embedding'] as Uint8List;
      await db.customStatement(
        'INSERT OR REPLACE INTO vectors.face_vectors (face_id, embedding) VALUES (?, ?)',
        [id, blob],
      );
    }
    await db.customStatement(
      'UPDATE asset_face_entity SET has_embedding = 1 WHERE face_embedding IS NOT NULL',
    );
    await db.customStatement('UPDATE asset_face_entity SET face_embedding = NULL');
    try {
      await db.customStatement('ALTER TABLE asset_face_entity DROP COLUMN face_embedding');
    } catch (_) {
      // Bundled sqlite3 predates DROP COLUMN support — the column stays,
      // permanently NULL, which is still safe: the sync merge and the
      // repository never read or write it again.
    }
    await db.customStatement('VACUUM');
  }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `flutter test test/infrastructure/ml/face_ml_schema_test.dart`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/ml/face_ml_schema.dart test/infrastructure/ml/face_ml_schema_test.dart
git commit -m "feat: FaceMlSchema replaces face_embedding BLOB with has_embedding + local vector store"
```

---

### Task 6: Dart — `AssetFaceMlRepository` reads/writes vectors via the attached store

**Files:**
- Modify: `lib/infrastructure/repositories/asset_face_ml.repository.dart`
- Test: `test/infrastructure/repositories/asset_face_ml_repository_test.dart` (new)

**Interfaces:**
- Consumes: `FaceMlSchema.ensureColumns(db, vectorsDbPath: ...)` (Task 5).
- Produces: `AssetFaceMlRepository(Drift db, {String? vectorsDbPath})` (adds the optional param); new `Future<List<Map<String, dynamic>>> getEmbeddingsForSidecar(String assetId)`. Task 7 (`MlWorkerService`) consumes `getEmbeddingsForSidecar`.

- [ ] **Step 1: Write the failing tests**

Create `test/infrastructure/repositories/asset_face_ml_repository_test.dart`:

```dart
import 'dart:typed_data';
import 'dart:ui';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_face_ml.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;
  late AssetFaceMlRepository repo;

  setUp(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
    await db.customStatement('PRAGMA foreign_keys = OFF');
    repo = AssetFaceMlRepository(db, vectorsDbPath: ':memory:');
    // The constructor fires FaceMlSchema.ensureColumns as a discarded
    // future (matches existing behaviour); give it a tick to finish.
    await Future.delayed(Duration.zero);
  });

  tearDown(() async {
    await db.close();
  });

  test('assignOrCreatePerson stores the vector in the local store and flags has_embedding', () async {
    final faceId = await repo.insertFace(
      assetId: 'asset-1',
      normBoundingBox: const Rect.fromLTRB(0.1, 0.1, 0.5, 0.5),
    );

    final (personId, created) = await repo.assignOrCreatePerson(
      faceId: faceId,
      embedding: Float32List.fromList([1.0, 0.0]),
      remoteAssetId: 'asset-1',
      personId: 'person-1',
    );

    expect(created, isTrue);
    expect(personId, 'person-1');

    final flag = await db.customSelect(
      'SELECT has_embedding FROM asset_face_entity WHERE id = ?',
      variables: [drift.Variable.withString(faceId)],
    ).getSingle();
    expect(flag.data['has_embedding'], 1);

    final stored = await db.customSelect(
      'SELECT embedding FROM vectors.face_vectors WHERE face_id = ?',
      variables: [drift.Variable.withString(faceId)],
    ).getSingle();
    final blob = stored.data['embedding'] as Uint8List;
    final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
    expect(floats, equals([1.0, 0.0]));
  });

  test('assignOrCreatePerson matches an existing person within the threshold', () async {
    final firstFace = await repo.insertFace(
      assetId: 'asset-1',
      normBoundingBox: const Rect.fromLTRB(0.1, 0.1, 0.5, 0.5),
    );
    await repo.assignOrCreatePerson(
      faceId: firstFace,
      embedding: Float32List.fromList([1.0, 0.0]),
      remoteAssetId: 'asset-1',
      personId: 'person-1',
    );

    final secondFace = await repo.insertFace(
      assetId: 'asset-2',
      normBoundingBox: const Rect.fromLTRB(0.2, 0.2, 0.6, 0.6),
    );
    final (personId, created) = await repo.assignOrCreatePerson(
      faceId: secondFace,
      embedding: Float32List.fromList([0.99, 0.14]), // dot=0.99 -> distance 0.01 < 0.40
      remoteAssetId: 'asset-2',
      personId: 'person-2',
    );

    expect(created, isFalse);
    expect(personId, 'person-1');
  });

  test('getEmbeddingsForSidecar returns every embedded face for that image only', () async {
    final face1 = await repo.insertFace(
      assetId: 'asset-1',
      normBoundingBox: const Rect.fromLTRB(0.1, 0.1, 0.5, 0.5),
    );
    final face2 = await repo.insertFace(
      assetId: 'asset-1',
      normBoundingBox: const Rect.fromLTRB(0.2, 0.2, 0.6, 0.6),
    );
    final otherAssetFace = await repo.insertFace(
      assetId: 'asset-2',
      normBoundingBox: const Rect.fromLTRB(0.3, 0.3, 0.7, 0.7),
    );
    await repo.assignOrCreatePerson(
      faceId: face1, embedding: Float32List.fromList([1.0, 0.0]),
      remoteAssetId: 'asset-1', personId: 'person-1',
    );
    await repo.assignOrCreatePerson(
      faceId: face2, embedding: Float32List.fromList([0.0, 1.0]),
      remoteAssetId: 'asset-1', personId: 'person-2',
    );
    await repo.assignOrCreatePerson(
      faceId: otherAssetFace, embedding: Float32List.fromList([0.5, 0.5]),
      remoteAssetId: 'asset-2', personId: 'person-3',
    );

    final faces = await repo.getEmbeddingsForSidecar('asset-1');

    expect(faces.map((f) => f['faceId']).toSet(), {face1, face2});
  });
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `flutter test test/infrastructure/repositories/asset_face_ml_repository_test.dart`
Expected: FAIL — `AssetFaceMlRepository` doesn't accept `vectorsDbPath`, and `getEmbeddingsForSidecar` doesn't exist.

- [ ] **Step 3: Write the implementation**

In `lib/infrastructure/repositories/asset_face_ml.repository.dart`, change the constructor:

```dart
  final String? _vectorsDbPath;

  AssetFaceMlRepository(this._db, {String? vectorsDbPath}) : _vectorsDbPath = vectorsDbPath {
    // ignore: discarded_futures
    FaceMlSchema.ensureColumns(_db, vectorsDbPath: vectorsDbPath);
  }
```

Replace `assignOrCreatePerson`'s body (query + vector write):

```dart
  Future<(String, bool)> assignOrCreatePerson({
    required String faceId,
    required Float32List embedding,
    required String remoteAssetId,
    required String personId,
    double threshold = 0.40,
  }) async {
    final rows = await _db.customSelect('''
      SELECT f.person_id, v.embedding
      FROM asset_face_entity f
      JOIN vectors.face_vectors v ON v.face_id = f.id
      WHERE f.person_id IS NOT NULL
    ''').get();

    final personIds = rows.map((r) => r.data['person_id'] as String).toList();
    final blobs = rows.map((r) => r.data['embedding'] as Uint8List).toList();
    final result = await compute(_nearestNeighbourCompute, [personIds, blobs, embedding]);
    final matchedPersonId = result[0] as String?;
    final minDistance = result[1] as double;

    await _db.customStatement(
      'INSERT OR REPLACE INTO vectors.face_vectors (face_id, embedding) VALUES (?, ?)',
      [faceId, embedding.buffer.asUint8List()],
    );
    await _db.customStatement(
      'UPDATE asset_face_entity SET has_embedding = 1 WHERE id = ?',
      [faceId],
    );

    if (minDistance < threshold && matchedPersonId != null) {
      await _db.customStatement(
        'UPDATE asset_face_entity SET person_id = ? WHERE id = ?',
        [matchedPersonId, faceId],
      );
      return (matchedPersonId, false);
    }

    await createPersonForFace(
      faceId: faceId,
      remoteAssetId: remoteAssetId,
      personId: personId,
    );
    return (personId, true);
  }
```

Add the new method (near `getFacesForAsset`):

```dart
  /// Every embedded face detected in [assetId], for building that image's
  /// `.faces/{assetId}.json.gz` sidecar.
  Future<List<Map<String, dynamic>>> getEmbeddingsForSidecar(String assetId) async {
    final rows = await _db.customSelect(
      '''SELECT f.id AS face_id, v.embedding AS embedding
         FROM asset_face_entity f
         JOIN vectors.face_vectors v ON v.face_id = f.id
         WHERE f.asset_id = ?''',
      variables: [Variable.withString(assetId)],
    ).get();
    return rows.map((r) {
      final blob = r.data['embedding'] as Uint8List;
      final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
      return {'faceId': r.data['face_id'] as String, 'embedding': floats.toList()};
    }).toList();
  }
```

- [ ] **Step 4: Run to verify it passes**

Run: `flutter test test/infrastructure/repositories/asset_face_ml_repository_test.dart`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/repositories/asset_face_ml.repository.dart test/infrastructure/repositories/asset_face_ml_repository_test.dart
git commit -m "feat: AssetFaceMlRepository stores vectors in the local store, adds sidecar export"
```

---

### Task 7: Dart — `MlWorkerService` uploads the per-photo sidecar

**Files:**
- Modify: `lib/infrastructure/ml/ml_worker.service.dart`

**Interfaces:**
- Consumes: `AssetFaceMlRepository.getEmbeddingsForSidecar(String assetId)` (Task 6).
- Produces: no interface change — this is an internal addition to `_drain()`'s per-photo flow.

No new test file: `MlWorkerService` has zero existing test coverage today (verified — `test/infrastructure/ml/` only has `gcv_image_labeler_test.dart`), and mocking all seven of its constructor dependencies (face detector, embedder, two repositories, text recognizer, image labeler, Drift, S3) plus a real decodable JPEG just to assert one `putObject` call is high-effort, high-fragility relative to the value here. Verify this task via `flutter analyze` and the full `flutter test` regression run (Task 9).

- [ ] **Step 1: Add the sidecar upload after the per-photo face loop**

In `lib/infrastructure/ml/ml_worker.service.dart`, add an import:

```dart
import 'dart:convert';
```

(`dart:io`, already imported, provides `gzip`.)

In `_drain()`, right after the closing brace of `for (final bbox in faces) { ... }` and before `await _faceRepo.markFaceProcessed(assetId);`, add:

```dart
            if (_embedder.isAvailable && faces.isNotEmpty) {
              try {
                final sidecarFaces = await _faceRepo.getEmbeddingsForSidecar(remoteId);
                if (sidecarFaces.isNotEmpty) {
                  final gzipped = gzip.encode(utf8.encode(jsonEncode(sidecarFaces)));
                  await _s3.putObject('.faces/$remoteId.json.gz', gzipped, contentType: 'application/json');
                }
              } catch (e) {
                _log.warning('Face sidecar upload failed for $remoteId', e);
              }
            }
            await _faceRepo.markFaceProcessed(assetId);
            facesFound = faces.length;
```

(This replaces the existing two lines `await _faceRepo.markFaceProcessed(assetId); facesFound = faces.length;` — same two lines, now preceded by the sidecar upload block, still inside the `if (remoteId != null) { ... }` block.)

- [ ] **Step 2: Verify**

Run: `dart analyze lib/infrastructure/ml/ml_worker.service.dart`
Expected: no issues.

- [ ] **Step 3: Commit**

```bash
git add lib/infrastructure/ml/ml_worker.service.dart
git commit -m "feat: MlWorkerService uploads a gzip face-vector sidecar per processed photo"
```

---

### Task 8: Dart — `DbSyncService` merges `has_embedding` and rehydrates vectors from sidecars

**Files:**
- Modify: `lib/services/db_sync.service.dart`
- Test: `test/services/db_sync_service_test.dart` (extend)

**Interfaces:**
- Consumes: `FaceMlSchema.ensureVectorsAttached(DatabaseConnectionUser db)` (Task 5).
- Produces: no new public interface — extends `_mergeRemoteDb`'s existing face-merge block and adds a rehydration step, both reachable only via the existing public `pull()`.

- [ ] **Step 1: Write the failing test**

This test builds a real "remote" DB by reusing the app's own Drift schema (via a second `Drift` instance pointed at a temp file) rather than hand-writing DDL — this sidesteps the `_mergeRemoteDb` unconditional statements needing every referenced table to exist. Add to `test/services/db_sync_service_test.dart`:

Add these imports at the top (alongside the existing ones):

```dart
import 'dart:io';
import 'dart:typed_data';

import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
```

Add a new test inside the `group('DbSyncService', () { ... })` block:

```dart
    test('pull merges has_embedding and rehydrates missing vectors from the S3 sidecar', () async {
      final tempDir = await Directory.systemTemp.createTemp('db_sync_face_test');
      final remoteDbPath = '${tempDir.path}/remote.sqlite';
      addTearDown(() => tempDir.delete(recursive: true));

      // Build a "remote" DB using the app's real schema so every table the
      // unconditional merge statements reference already exists.
      final remoteDb = Drift(drift.DatabaseConnection(NativeDatabase(File(remoteDbPath))));
      await FaceMlSchema.ensureColumns(remoteDb, vectorsDbPath: ':memory:');
      await remoteDb.customStatement(
        "INSERT INTO user_entity (id, name, email) VALUES ('owner-1', 'Test', 't@example.com')",
      );
      await remoteDb.customStatement('''
        INSERT INTO remote_asset_entity (id, name, type, checksum, owner_id, visibility)
        VALUES ('asset-1', 'a.jpg', 1, 'sum', 'owner-1', 0)
      ''');
      await remoteDb.customStatement('''
        INSERT INTO person_entity (id, owner_id, name, is_favorite, is_hidden)
        VALUES ('person-1', 'owner-1', '', 0, 0)
      ''');
      await remoteDb.customStatement('''
        INSERT INTO asset_face_entity
          (id, asset_id, person_id, image_width, image_height,
           bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
           source_type, is_visible, has_embedding)
        VALUES ('face-1', 'asset-1', 'person-1', 10000, 10000, 0, 0, 100, 100, 'ml_kit', 1, 1)
      ''');
      await remoteDb.close();

      final localDb = Drift(drift.DatabaseConnection(NativeDatabase.memory()));
      await FaceMlSchema.ensureColumns(localDb, vectorsDbPath: ':memory:');
      final localSvc = DbSyncService(s3Service: s3, dbPath: '/tmp/test.db', db: localDb);

      final sidecarJson = utf8.encode(jsonEncode([
        {
          'faceId': 'face-1',
          'embedding': [1.0, 0.0],
        },
      ]));
      final sidecarGz = gzip.encode(sidecarJson);

      when(() => s3.getObject('.meta/db-status.json')).thenThrow(Exception('NoSuchKey'));
      when(() => s3.downloadAndDecompress('.meta/s3immich.db.gz', any())).thenAnswer((invocation) async {
        final destPath = invocation.positionalArguments[1] as String;
        await File(remoteDbPath).copy(destPath);
      });
      when(() => s3.getObject('.faces/asset-1.json.gz')).thenAnswer((_) async => sidecarGz);

      await localSvc.pull();

      final mergedFlag = await localDb.customSelect(
        'SELECT has_embedding FROM asset_face_entity WHERE id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      expect(mergedFlag.data['has_embedding'], 1);

      final rehydrated = await localDb.customSelect(
        'SELECT embedding FROM vectors.face_vectors WHERE face_id = ?',
        variables: [drift.Variable.withString('face-1')],
      ).getSingle();
      final blob = rehydrated.data['embedding'] as Uint8List;
      final floats = Float32List.view(blob.buffer, blob.offsetInBytes, blob.lengthInBytes ~/ 4);
      expect(floats, equals([1.0, 0.0]));

      await localDb.close();
    });
```

- [ ] **Step 2: Run to verify it fails**

Run: `flutter test test/services/db_sync_service_test.dart`
Expected: FAIL — `has_embedding` isn't in the merge column list yet, and no rehydration step exists, so both assertions fail (or the merge throws on the missing column and is swallowed by the existing try/catch, leaving `vectors.face_vectors` empty).

- [ ] **Step 3: Write the implementation**

In `lib/services/db_sync.service.dart`, add an import:

```dart
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
```

Replace the face-merge `INSERT OR REPLACE INTO asset_face_entity` statement's column/select lists (inside the existing `try { ... } catch (e, st) { print('[DbSync] face merge block failed: ...'); }` block) with:

```dart
        await db.customStatement('''
          INSERT OR REPLACE INTO asset_face_entity
            (id, asset_id, person_id, image_width, image_height,
             bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
             source_type, is_visible, deleted_at, has_embedding)
          SELECT f.id, f.asset_id, f.person_id, f.image_width, f.image_height,
             f.bounding_box_x1, f.bounding_box_y1, f.bounding_box_x2, f.bounding_box_y2,
             f.source_type, f.is_visible, f.deleted_at, f.has_embedding
          FROM remote.asset_face_entity f
          WHERE f.asset_id IN (SELECT id FROM remote_asset_entity)
        ''');
```

(Only the two column/select lists change — the rest of that try block, including the `face_processed` backfill statement after it, is unchanged.)

Immediately after that face-merge `try`/`catch` block (still inside `_mergeRemoteDb`, before the outer `} finally { await db.customStatement('DETACH DATABASE remote'); ... }`), add the rehydration step:

```dart
      // Rehydrate face vectors: any face pulled from another device with
      // has_embedding=1 but no local vector yet needs its sidecar fetched.
      try {
        await FaceMlSchema.ensureVectorsAttached(db);
        final missing = await db.customSelect('''
          SELECT DISTINCT f.asset_id AS asset_id
          FROM asset_face_entity f
          LEFT JOIN vectors.face_vectors v ON v.face_id = f.id
          WHERE f.has_embedding = 1 AND v.face_id IS NULL
        ''').get();
        for (final row in missing) {
          final assetId = row.data['asset_id'] as String;
          try {
            final gzBytes = await _s3Service.getObject('.faces/$assetId.json.gz');
            final jsonBytes = gzip.decode(gzBytes is Uint8List ? gzBytes : Uint8List.fromList(gzBytes));
            final faces = jsonDecode(utf8.decode(jsonBytes)) as List<dynamic>;
            for (final face in faces) {
              final map = face as Map<String, dynamic>;
              final faceId = map['faceId'] as String;
              final values = (map['embedding'] as List<dynamic>).cast<num>();
              final floats = Float32List.fromList(values.map((n) => n.toDouble()).toList());
              await db.customStatement(
                'INSERT OR IGNORE INTO vectors.face_vectors (face_id, embedding) VALUES (?, ?)',
                [faceId, floats.buffer.asUint8List()],
              );
            }
          } catch (e) {
            print('[DbSync] face sidecar rehydration failed for $assetId: $e');
          }
        }
      } catch (e, st) {
        print('[DbSync] face vector rehydration failed: $e\n$st');
      }
```

- [ ] **Step 4: Run to verify it passes**

Run: `flutter test test/services/db_sync_service_test.dart`
Expected: PASS (5 tests — the 4 existing plus the new one).

- [ ] **Step 5: Commit**

```bash
git add lib/services/db_sync.service.dart test/services/db_sync_service_test.dart
git commit -m "feat: DbSyncService merges has_embedding and rehydrates face vectors from S3 sidecars"
```

---

### Task 9: Full regression pass

**Files:** none (verification only).

- [ ] **Step 1: Dart analysis and full test suite**

Run: `flutter analyze --fatal-infos`
Expected: no issues introduced by this plan (pre-existing issues, if any, are out of scope).

Run: `flutter test`
Expected: all tests pass, including the new `face_ml_schema_test.dart`, `asset_face_ml_repository_test.dart`, and the extended `db_sync_service_test.dart`.

- [ ] **Step 2: Python syntax + unit tests**

Run:
```bash
cd takeout-importer
python3 -m py_compile db_builder.py face_cluster.py embed_existing_faces.py face_sidecar.py migrate.py
python3 -m unittest discover -s tests -v
```
Expected: no compile errors; all `tests/` unit tests pass.

- [ ] **Step 3: Commit (only if this step surfaces fixes)**

If either run above turns up an issue, fix it, re-run both commands, then:

```bash
git add -A
git commit -m "fix: address regressions found in full test pass"
```

If both runs are clean, no commit is needed for this task.
