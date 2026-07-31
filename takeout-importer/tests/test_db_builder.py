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
