"""Local-only face-vector storage and S3 sidecar JSON helpers.

Keeps raw face embeddings out of the synced SQLite DB (gallery_face only
carries a `has_embedding` flag, never the vector itself) and out of the
S3-uploaded DB entirely. Vectors live in a second, never-uploaded SQLite
file (`face_vectors.db`, ATTACHed to the main connection as `vectors`) and
are mirrored per source image as gzip'd JSON sidecar files at
`.faces/{remote_key}.json.gz` so other devices can pull them on demand.

Uses stdlib `struct` rather than numpy for the float32 <-> bytes
conversion — this module has no other reason to depend on numpy, and
callers (migrate.py, face_cluster.py) already produce/consume raw float32
bytes via their own numpy arrays' `.tobytes()`.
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
        conn.execute("ATTACH DATABASE ? AS vectors", (vectors_path,))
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
        "UPDATE gallery_face SET has_embedding = 1 WHERE face_id = ?",
        (face_id,),
    )


def build_sidecar_json(conn: sqlite3.Connection, checksum: str) -> bytes | None:
    """gzip'd JSON array of every embedded face for one source image — the
    shape ml_worker.service.dart's _uploadFaceSidecar writes:
    [{"faceId": ..., "embedding": [floats]}]. None if nothing is embedded."""
    rows = conn.execute(
        """
        SELECT f.face_id AS face_id, v.embedding AS embedding
        FROM gallery_face f
        JOIN vectors.face_vectors v ON v.face_id = f.face_id
        WHERE f.checksum = ?
        """,
        (checksum,),
    ).fetchall()
    if not rows:
        return None
    faces = [
        {
            "faceId": row["face_id"],
            "embedding": list(struct.unpack(f"<{len(row['embedding']) // 4}f", row["embedding"])),
        }
        for row in rows
    ]
    return gzip.compress(json.dumps(faces).encode())
