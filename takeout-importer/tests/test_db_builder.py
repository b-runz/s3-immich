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


class DbBuilderScanPresenceTableTest(unittest.TestCase):
    """Regression coverage for the "attempted vs found" gap: a photo the PC
    importer scanned and genuinely found nothing in (no face/text/label rows)
    must still be distinguishable from a photo that was never scanned. The
    presence tables (asset_face_scan_entity / asset_ocr_scan_entity /
    asset_label_scan_entity) are how migrate.py records "attempted"
    independently of whatever the scan happened to find.
    """

    def test_scan_presence_tables_exist(self):
        db = DbBuilder(":memory:")
        tables = {
            r[0]
            for r in db.conn().execute(
                "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')"
            ).fetchall()
        }
        self.assertIn("asset_face_scan_entity", tables)
        self.assertIn("asset_ocr_scan_entity", tables)
        self.assertIn("asset_label_scan_entity", tables)
        db.close()

    def test_mark_face_scanned_records_presence_even_with_no_faces_found(self):
        db = DbBuilder(":memory:")
        # No insert_face call at all — simulates a photo where face
        # detection ran and found zero faces.
        db.mark_face_scanned("asset-1")

        row = db.conn().execute(
            "SELECT asset_id FROM asset_face_scan_entity WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertIsNotNone(row)
        face_rows = db.conn().execute(
            "SELECT COUNT(*) AS cnt FROM asset_face_entity WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertEqual(face_rows["cnt"], 0)
        db.close()

    def test_mark_ocr_scanned_records_presence_even_with_no_text_found(self):
        db = DbBuilder(":memory:")
        db.mark_ocr_scanned("asset-1")

        row = db.conn().execute(
            "SELECT asset_id FROM asset_ocr_scan_entity WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertIsNotNone(row)
        fts_rows = db.conn().execute(
            "SELECT COUNT(*) AS cnt FROM asset_fts WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertEqual(fts_rows["cnt"], 0)
        db.close()

    def test_mark_label_scanned_records_presence_even_with_no_labels_found(self):
        db = DbBuilder(":memory:")
        db.mark_label_scanned("asset-1")

        row = db.conn().execute(
            "SELECT asset_id FROM asset_label_scan_entity WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertIsNotNone(row)
        label_rows = db.conn().execute(
            "SELECT COUNT(*) AS cnt FROM asset_label_entity WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertEqual(label_rows["cnt"], 0)
        db.close()

    def test_mark_face_scanned_is_idempotent(self):
        db = DbBuilder(":memory:")
        db.mark_face_scanned("asset-1")
        db.mark_face_scanned("asset-1")  # must not raise (INSERT OR IGNORE)

        rows = db.conn().execute(
            "SELECT COUNT(*) AS cnt FROM asset_face_scan_entity WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertEqual(rows["cnt"], 1)
        db.close()


if __name__ == "__main__":
    unittest.main()
