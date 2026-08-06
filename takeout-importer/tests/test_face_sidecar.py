import gzip
import json
import os
import shutil
import sqlite3
import sys
import tempfile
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

    def test_attach_vector_store_with_single_quote_in_path(self):
        # Regression test: attach_vector_store must handle paths with single quotes
        # (e.g., /data/o'brien/face_vectors.db) using parameter binding, not f-string.
        temp_base = tempfile.mkdtemp()
        try:
            # Create a directory with a single quote in the name
            temp_dir = os.path.join(temp_base, "o'brien_data")
            os.makedirs(temp_dir, exist_ok=True)
            vectors_db_path = os.path.join(temp_dir, "face_vectors.db")

            # Create a fresh connection and attach the vectors DB with quoted path
            conn = sqlite3.connect(":memory:")
            conn.row_factory = sqlite3.Row
            conn.execute(
                """
                CREATE TABLE asset_face_entity (
                  id TEXT PRIMARY KEY,
                  asset_id TEXT NOT NULL,
                  has_embedding INTEGER NOT NULL DEFAULT 0
                )
                """
            )

            # This should succeed without syntax error
            attach_vector_store(conn, vectors_db_path)

            # Verify the table was created and is usable
            conn.execute(
                "INSERT INTO asset_face_entity (id, asset_id) VALUES ('face-1', 'asset-1')"
            )
            store_embedding(conn, "face-1", _f32_bytes([1.0, 2.0]))

            # Verify we can read back the embedding
            stored = conn.execute(
                "SELECT embedding FROM vectors.face_vectors WHERE face_id = 'face-1'"
            ).fetchone()
            self.assertEqual(stored["embedding"], _f32_bytes([1.0, 2.0]))

            conn.close()
        finally:
            shutil.rmtree(temp_base, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
