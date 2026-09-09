import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

try:
    import sklearn  # noqa: F401
    _HAVE_SKLEARN = True
except ImportError:
    _HAVE_SKLEARN = False

import numpy as np

from db_builder import DbBuilder
from face_sidecar import attach_vector_store, store_embedding
from face_cluster import cluster_faces


class _BBox:
    def __init__(self, left, top, right, bottom):
        self.left, self.top, self.right, self.bottom = left, top, right, bottom


def _unit(*xs) -> bytes:
    v = np.array(xs, dtype=np.float32)
    return (v / np.linalg.norm(v)).astype(np.float32).tobytes()


@unittest.skipUnless(_HAVE_SKLEARN, "scikit-learn not installed")
class ClusterFacesTest(unittest.TestCase):
    def setUp(self):
        self.db = DbBuilder(":memory:")
        self.conn = self.db.conn()
        self.conn.execute("INSERT INTO gallery_asset (checksum, remote_key) VALUES ('sum1', 'k1')")
        attach_vector_store(self.conn, ":memory:")
        # One person per face, as the pipeline mints them before clustering.
        for face_id in ("f1", "f2", "f3", "f4"):
            self.db.insert_person(f"p-{face_id}")
            self.db.insert_face(face_id, "sum1", f"p-{face_id}", _BBox(0, 0, 0.5, 0.5))
        # Two tight clusters: {f1, f2} and {f3, f4}.
        store_embedding(self.conn, "f1", _unit(1.0, 0.0, 0.0))
        store_embedding(self.conn, "f2", _unit(0.98, 0.05, 0.0))
        store_embedding(self.conn, "f3", _unit(0.0, 1.0, 0.0))
        store_embedding(self.conn, "f4", _unit(0.0, 0.97, 0.08))

    def tearDown(self):
        self.db.close()

    def _face_persons(self) -> dict[str, str]:
        rows = self.conn.execute("SELECT face_id, person_id FROM gallery_face").fetchall()
        return {r["face_id"]: r["person_id"] for r in rows}

    def test_reuses_existing_person_ids_and_merges_each_cluster(self):
        before = {r[0] for r in self.conn.execute("SELECT person_id FROM person").fetchall()}
        surviving = cluster_faces(self.conn, threshold=0.40)

        faces = self._face_persons()
        self.assertEqual(faces["f1"], faces["f2"])
        self.assertEqual(faces["f3"], faces["f4"])
        self.assertNotEqual(faces["f1"], faces["f3"])
        # No id was minted: every survivor existed before clustering.
        self.assertTrue(surviving <= before, surviving - before)
        self.assertEqual(surviving, set(faces.values()))
        self.assertEqual(len(surviving), 2)

    def test_deletes_persons_no_face_points_at(self):
        cluster_faces(self.conn, threshold=0.40)
        persons = {r[0] for r in self.conn.execute("SELECT person_id FROM person").fetchall()}
        self.assertEqual(persons, set(self._face_persons().values()))
        self.assertEqual(len(persons), 2)

    def test_no_embedded_faces_is_a_no_op_returning_current_persons(self):
        self.conn.execute("DELETE FROM vectors.face_vectors")
        self.conn.execute("UPDATE gallery_face SET has_embedding = 0")
        surviving = cluster_faces(self.conn, threshold=0.40)
        self.assertEqual(surviving, {"p-f1", "p-f2", "p-f3", "p-f4"})
        self.assertEqual(self.conn.execute("SELECT COUNT(*) FROM person").fetchone()[0], 4)


if __name__ == "__main__":
    unittest.main()
