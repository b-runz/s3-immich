import os
import re
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from db_builder import DbBuilder, iso8601_from_epoch_ms
from scanner import TakeoutPhoto

_ISO8601_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.000Z$")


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
    single `asset_scan_entity(asset_id, kind)` table is how migrate.py
    records "attempted" independently of whatever the scan happened to find,
    for all three kinds ('face' | 'ocr' | 'label').
    """

    def test_asset_scan_entity_exists_and_old_per_kind_tables_are_gone(self):
        db = DbBuilder(":memory:")
        tables = {
            r[0]
            for r in db.conn().execute(
                "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')"
            ).fetchall()
        }
        self.assertIn("asset_scan_entity", tables)
        self.assertNotIn("asset_face_scan_entity", tables)
        self.assertNotIn("asset_ocr_scan_entity", tables)
        self.assertNotIn("asset_label_scan_entity", tables)
        db.close()

    def test_asset_scan_entity_has_composite_primary_key(self):
        db = DbBuilder(":memory:")
        cols = db.conn().execute("PRAGMA table_info(asset_scan_entity)").fetchall()
        by_name = {r[1]: r for r in cols}
        self.assertIn("asset_id", by_name)
        self.assertIn("kind", by_name)
        # PRAGMA table_info's `pk` field is the 1-based position in the PK,
        # 0 if not part of it — both columns must be part of a composite key.
        self.assertGreater(by_name["asset_id"][5], 0)
        self.assertGreater(by_name["kind"][5], 0)
        db.close()

    def test_schema_version_bumped_for_the_breaking_scan_tracking_format_change(self):
        # Regression test: this redesign is a breaking, coordinated format
        # change (epoch-ms -> ISO-8601 dates; three per-kind presence tables
        # -> one asset_scan_entity table). The phone's DbSyncService merge
        # code refuses to merge a remote DB below its own minimum required
        # version, so the schema version this DB reports must have been
        # bumped past the pre-redesign value (29) for that guard to work.
        db = DbBuilder(":memory:")
        version = db.conn().execute("PRAGMA user_version").fetchone()[0]
        self.assertEqual(version, 30)
        self.assertGreater(version, 29)
        db.close()

    def test_mark_scanned_records_presence_even_with_no_results_found(self):
        db = DbBuilder(":memory:")
        # No insert_face/insert_label/insert_ocr_text call at all — simulates
        # a photo where each scan ran and found nothing.
        for kind in ("face", "ocr", "label"):
            db.mark_scanned("asset-1", kind)

        rows = db.conn().execute(
            "SELECT kind FROM asset_scan_entity WHERE asset_id = 'asset-1' ORDER BY kind"
        ).fetchall()
        self.assertEqual([r["kind"] for r in rows], ["face", "label", "ocr"])
        face_rows = db.conn().execute(
            "SELECT COUNT(*) AS cnt FROM asset_face_entity WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertEqual(face_rows["cnt"], 0)
        db.close()

    def test_mark_scanned_is_idempotent(self):
        db = DbBuilder(":memory:")
        db.mark_scanned("asset-1", "face")
        db.mark_scanned("asset-1", "face")  # must not raise (INSERT OR IGNORE)

        rows = db.conn().execute(
            "SELECT COUNT(*) AS cnt FROM asset_scan_entity "
            "WHERE asset_id = 'asset-1' AND kind = 'face'"
        ).fetchone()
        self.assertEqual(rows["cnt"], 1)
        db.close()

    def test_mark_scanned_keeps_kinds_independent_per_asset(self):
        db = DbBuilder(":memory:")
        db.mark_scanned("asset-1", "face")
        # Marking a different kind for the same asset must be a distinct row
        # (composite PK), not silently ignored as a duplicate.
        db.mark_scanned("asset-1", "ocr")

        rows = db.conn().execute(
            "SELECT COUNT(*) AS cnt FROM asset_scan_entity WHERE asset_id = 'asset-1'"
        ).fetchone()
        self.assertEqual(rows["cnt"], 2)
        db.close()


class LocalAssetEntitySchemaTest(unittest.TestCase):
    def test_face_processed_column_is_removed(self):
        db = DbBuilder(":memory:")
        cols = {r[1] for r in db.conn().execute("PRAGMA table_info(local_asset_entity)").fetchall()}
        self.assertNotIn("face_processed", cols)
        db.close()


class DbBuilderDateFormatTest(unittest.TestCase):
    """The PC importer must write dates in the exact ISO-8601 shape the
    phone's Drift schema already stores them in — millisecond-precision
    UTC with a literal '.000Z' suffix (not real sub-second precision) — so
    the phone no longer has to sniff/convert epoch-ms integers on merge.
    """

    def test_iso8601_from_epoch_ms_matches_phone_format(self):
        # 2021-01-01T00:00:00Z == 1609459200000 ms since epoch.
        self.assertEqual(
            iso8601_from_epoch_ms(1609459200000), "2021-01-01T00:00:00.000Z"
        )

    def test_iso8601_from_epoch_ms_has_no_real_sub_second_precision(self):
        # 500ms into the second must still format as :00.000Z, matching the
        # phone's strftime('%Y-%m-%dT%H:%M:%S.000Z', epoch_ms/1000, 'unixepoch')
        # which only has second resolution.
        self.assertEqual(
            iso8601_from_epoch_ms(1609459200500), "2021-01-01T00:00:00.000Z"
        )

    def test_insert_asset_writes_iso8601_text_dates(self):
        db = DbBuilder(":memory:")
        db.insert_owner("owner-1", "Test", "test@example.com")
        with tempfile.NamedTemporaryFile(suffix=".jpg", delete=False) as f:
            f.write(b"fake-image-bytes")
            tmp_path = f.name
        try:
            photo = TakeoutPhoto(
                local_path=tmp_path, filename="a.jpg", extension="jpg",
                is_video=False, sidecar=None,
            )
            db.insert_asset("asset-1", photo, "sum", "owner-1", 1609459200000)

            row = db.conn().execute(
                "SELECT created_at, updated_at, local_date_time, uploaded_at "
                "FROM remote_asset_entity WHERE id = 'asset-1'"
            ).fetchone()
            for col in ("created_at", "updated_at", "local_date_time", "uploaded_at"):
                self.assertRegex(row[col], _ISO8601_RE, msg=f"{col}={row[col]!r}")

            exif_row = db.conn().execute(
                "SELECT date_time_original FROM remote_exif_entity WHERE asset_id = 'asset-1'"
            ).fetchone()
            self.assertRegex(exif_row["date_time_original"], _ISO8601_RE)
        finally:
            db.close()
            os.unlink(tmp_path)

    def test_insert_album_writes_iso8601_text_dates(self):
        db = DbBuilder(":memory:")
        db.insert_owner("owner-1", "Test", "test@example.com")
        db.insert_album("album-1", "Vacation", "owner-1")

        row = db.conn().execute(
            "SELECT created_at, updated_at FROM remote_album_entity WHERE id = 'album-1'"
        ).fetchone()
        self.assertRegex(row["created_at"], _ISO8601_RE)
        self.assertRegex(row["updated_at"], _ISO8601_RE)
        db.close()


if __name__ == "__main__":
    unittest.main()
