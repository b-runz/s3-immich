import gzip
import json
import os
import struct
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from db_builder import DbBuilder
from face_sidecar import (
    attach_vector_store,
    build_sidecar_json,
    default_vectors_path,
    store_embedding,
)


def _vec(*floats) -> bytes:
    return struct.pack(f"<{len(floats)}f", *floats)


class _BBox:
    def __init__(self, left, top, right, bottom):
        self.left, self.top, self.right, self.bottom = left, top, right, bottom


def _db_with_asset(checksums=("sum1",)) -> DbBuilder:
    db = DbBuilder(":memory:")
    for checksum in checksums:
        db.conn().execute(
            "INSERT INTO gallery_asset (checksum, remote_key) VALUES (?, ?)", (checksum, f"key/{checksum}")
        )
    attach_vector_store(db.conn(), ":memory:")
    return db


def _face(db: DbBuilder, face_id: str, checksum: str = "sum1") -> None:
    db.insert_person(f"person-{face_id}")
    db.insert_face(face_id, checksum, f"person-{face_id}", _BBox(0.1, 0.1, 0.5, 0.5))


class FaceSidecarTest(unittest.TestCase):
    def test_default_vectors_path_sits_alongside_the_main_db(self):
        self.assertEqual(
            default_vectors_path(os.path.join("some", "dir", "x.db")),
            os.path.join(os.path.abspath(os.path.join("some", "dir")), "face_vectors.db"),
        )

    def test_attach_vector_store_is_idempotent(self):
        db = _db_with_asset()
        attach_vector_store(db.conn(), ":memory:")  # second call must not raise
        names = {r[1] for r in db.conn().execute("PRAGMA database_list").fetchall()}
        self.assertIn("vectors", names)
        db.close()

    def test_store_embedding_writes_vector_and_sets_flag(self):
        db = _db_with_asset()
        _face(db, "f1")
        store_embedding(db.conn(), "f1", _vec(0.1, 0.2))
        flag = db.conn().execute("SELECT has_embedding FROM gallery_face WHERE face_id = 'f1'").fetchone()[0]
        self.assertEqual(flag, 1)
        blob = db.conn().execute("SELECT embedding FROM vectors.face_vectors WHERE face_id = 'f1'").fetchone()[0]
        self.assertEqual(blob, _vec(0.1, 0.2))
        db.close()

    def test_build_sidecar_json_returns_none_when_no_faces_embedded(self):
        db = _db_with_asset()
        _face(db, "f1")
        self.assertIsNone(build_sidecar_json(db.conn(), "sum1"))
        db.close()

    def test_build_sidecar_json_includes_every_embedded_face_for_that_image_only(self):
        db = _db_with_asset(("sum1", "sum2"))
        _face(db, "f1", "sum1")
        _face(db, "f2", "sum1")
        _face(db, "f3", "sum2")
        store_embedding(db.conn(), "f1", _vec(1.0, 0.0))
        store_embedding(db.conn(), "f2", _vec(0.0, 1.0))
        store_embedding(db.conn(), "f3", _vec(0.5, 0.5))
        faces = json.loads(gzip.decompress(build_sidecar_json(db.conn(), "sum1")))
        self.assertEqual(
            sorted((f["faceId"], f["embedding"]) for f in faces),
            [("f1", [1.0, 0.0]), ("f2", [0.0, 1.0])],
        )
        db.close()

    def test_attach_vector_store_with_single_quote_in_path(self):
        tmp = tempfile.mkdtemp()
        path = os.path.join(tmp, "it's.db")
        db = DbBuilder(":memory:")
        attach_vector_store(db.conn(), path)
        self.assertTrue(os.path.exists(path))
        db.close()


if __name__ == "__main__":
    unittest.main()
