import json
import os
import re
import sys
import time
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from db_builder import SCHEMA_VERSION, UNIONED_TABLES, DbBuilder, status_payload

import tempfile
from datetime import datetime, timezone

from PIL import Image

from scanner import TakeoutPhoto
from sidecar import TakeoutSidecar

# lib/infrastructure/db/gallery_schema.dart in the same checkout, when present.
_DART_SCHEMA = Path(__file__).resolve().parents[2] / "lib" / "infrastructure" / "db" / "gallery_schema.dart"

_TABLE_NAME_RE = re.compile(r"String get tableName => '(\w+)';")
_COLUMN_RE = re.compile(r"^\s+(?:Text|Int|Real|Bool|Blob)Column get (\w+)\s*=>", re.M)


def _camel_to_snake(name: str) -> str:
    return re.sub(r"([A-Z])", r"_\1", name).lower()


def _dart_tables() -> dict[str, list[str]]:
    """{table_name: [snake_case column, ...] in declaration order} parsed from
    the Drift table classes. Declaration order is the physical column order
    Drift creates, which is what the phone's positional union relies on."""
    src = _DART_SCHEMA.read_text(encoding="utf-8")
    tables: dict[str, list[str]] = {}
    for chunk in re.split(r"^class ", src, flags=re.M)[1:]:
        name_match = _TABLE_NAME_RE.search(chunk)
        if name_match is None:
            continue
        tables[name_match.group(1)] = [_camel_to_snake(c) for c in _COLUMN_RE.findall(chunk)]
    return tables


def _table_columns(conn, table: str) -> list[str]:
    return [r[1] for r in conn.execute(f"PRAGMA table_info({table})").fetchall()]


class SchemaTest(unittest.TestCase):
    def test_creates_exactly_the_seven_unioned_tables(self):
        db = DbBuilder(":memory:")
        tables = {
            r[0] for r in db.conn().execute(
                "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            ).fetchall()
        }
        self.assertEqual(tables, set(UNIONED_TABLES))
        self.assertEqual(
            UNIONED_TABLES,
            ["gallery_asset", "gallery_label", "gallery_face", "person", "album",
             "gallery_album_asset", "label_embedding"],
        )
        db.close()

    def test_no_fts_table_and_no_triggers(self):
        # The app creates gallery_fts and its triggers itself on open (ensureFts);
        # shipping them would only add bytes to every download.
        db = DbBuilder(":memory:")
        kinds = {
            r[0] for r in db.conn().execute(
                "SELECT type FROM sqlite_master WHERE type IN ('trigger', 'view')"
            ).fetchall()
        }
        self.assertEqual(kinds, set())
        names = {r[0] for r in db.conn().execute("SELECT name FROM sqlite_master").fetchall()}
        self.assertNotIn("gallery_fts", names)
        self.assertNotIn("import_failure", names)
        db.close()

    def test_user_version_matches_the_phones_drift_schema_version(self):
        db = DbBuilder(":memory:")
        self.assertEqual(SCHEMA_VERSION, 1)
        self.assertEqual(db.conn().execute("PRAGMA user_version").fetchone()[0], 1)
        db.close()

    def test_month_day_is_the_last_gallery_asset_column(self):
        # Production phones got month_day via ALTER TABLE ADD COLUMN, which
        # appends; the union is positional, so a fresh schema must agree.
        db = DbBuilder(":memory:")
        self.assertEqual(_table_columns(db.conn(), "gallery_asset")[-1], "month_day")
        db.close()

    def test_expected_indexes_exist(self):
        db = DbBuilder(":memory:")
        names = {
            r[0] for r in db.conn().execute("SELECT name FROM sqlite_master WHERE type = 'index'").fetchall()
        }
        for expected in ("idx_asset_sort", "idx_asset_backup", "idx_asset_label_scan", "idx_asset_local",
                         "idx_asset_remote", "idx_asset_month_day", "idx_face_person",
                         "idx_album_asset_checksum"):
            self.assertIn(expected, names)
        db.close()

    @unittest.skipUnless(_DART_SCHEMA.exists(), "gallery_schema.dart not in this checkout")
    def test_column_names_and_order_match_the_dart_schema_for_every_unioned_table(self):
        dart = _dart_tables()
        db = DbBuilder(":memory:")
        for table in UNIONED_TABLES:
            with self.subTest(table=table):
                self.assertIn(table, dart, f"{table} missing from gallery_schema.dart")
                self.assertEqual(_table_columns(db.conn(), table), dart[table])
        db.close()


class StatusPayloadTest(unittest.TestCase):
    def test_includes_asset_count_when_known(self):
        payload = json.loads(status_payload(asset_count=7075, now_ms=1788164967329))
        self.assertEqual(payload, {"lastModified": 1788164967329, "assetCount": 7075})

    def test_omits_asset_count_when_unknown(self):
        payload = json.loads(status_payload(now_ms=1788164967329))
        self.assertEqual(payload, {"lastModified": 1788164967329})

    def test_defaults_last_modified_to_now(self):
        before = int(time.time() * 1000)
        payload = json.loads(status_payload(asset_count=1))
        after = int(time.time() * 1000)
        self.assertGreaterEqual(payload["lastModified"], before)
        self.assertLessEqual(payload["lastModified"], after)


class _BBox:
    def __init__(self, left, top, right, bottom):
        self.left, self.top, self.right, self.bottom = left, top, right, bottom


def _jpeg(path: str, make="Canon", model="EOS R5", orientation=6) -> None:
    img = Image.new("RGB", (40, 30))
    exif = Image.Exif()
    exif[0x010F] = make
    exif[0x0110] = model
    exif[0x0112] = orientation
    img.save(path, format="JPEG", exif=exif.tobytes())


def _photo(path: str, favorited=False, with_sidecar=True) -> TakeoutPhoto:
    sidecar = None
    if with_sidecar:
        sidecar = TakeoutSidecar(
            title="a.jpg",
            photo_taken_at=datetime(2021, 6, 5, 12, 0, tzinfo=timezone.utc),
            latitude=55.6761, longitude=12.5683, altitude=None,
            description=None, favorited=favorited,
        )
    return TakeoutPhoto(local_path=path, filename="Été Photo(1).JPG", extension="jpg",
                        is_video=False, sidecar=sidecar)


_TAKEN_MS = int(datetime(2021, 6, 5, 12, 0, tzinfo=timezone.utc).timestamp() * 1000)
_NOW_MS = 1700000000000


class InsertAssetTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.path = os.path.join(self.dir, "a.jpg")
        _jpeg(self.path)
        self.db = DbBuilder(":memory:")

    def tearDown(self):
        self.db.close()

    def _row(self, checksum="sum1"):
        return self.db.conn().execute("SELECT * FROM gallery_asset WHERE checksum = ?", (checksum,)).fetchone()

    def test_writes_identity_keys_and_derived_text(self):
        self.db.insert_asset("2021/06/05/a.jpg", "sum1", _photo(self.path), _NOW_MS)
        row = self._row()
        self.assertEqual(row["type"], 1)
        self.assertEqual(row["name"], "Été Photo(1).JPG")
        self.assertEqual(row["name_normalized"], "ete photo 1 jpg")
        self.assertEqual(row["local_id"], "")
        self.assertEqual(row["remote_key"], "2021/06/05/a.jpg")
        self.assertEqual(row["thumb_key"], ".thumbs/2021/06/05/a.jpg")
        self.assertEqual(row["live_photo_key"], "")
        self.assertEqual(row["face_sidecar_key"], "")
        self.assertEqual(row["mime_type"], "image/jpeg")
        self.assertEqual(row["file_size_bytes"], os.path.getsize(self.path))

    def test_writes_times_and_month_day(self):
        self.db.insert_asset("k", "sum1", _photo(self.path), _NOW_MS)
        row = self._row()
        self.assertEqual(row["sort_time_utc_ms"], _TAKEN_MS)
        self.assertEqual(row["added_at_utc_ms"], _NOW_MS)
        self.assertEqual(row["file_modified_utc_ms"], int(os.path.getmtime(self.path) * 1000))
        self.assertEqual(row["month_day"], "06-05")

    def test_falls_back_to_file_mtime_without_sidecar(self):
        self.db.insert_asset("k", "sum1", _photo(self.path, with_sidecar=False), _NOW_MS)
        row = self._row()
        self.assertEqual(row["sort_time_utc_ms"], int(os.path.getmtime(self.path) * 1000))
        self.assertEqual(row["has_location"], 0)
        self.assertEqual(row["latitude"], 0.0)

    def test_writes_geo_favorite_and_backup_state(self):
        self.db.insert_asset("k", "sum1", _photo(self.path, favorited=True), _NOW_MS)
        row = self._row()
        self.assertEqual(row["has_location"], 1)
        self.assertAlmostEqual(row["latitude"], 55.6761)
        self.assertAlmostEqual(row["longitude"], 12.5683)
        self.assertEqual(row["is_favorite"], 1)
        self.assertEqual(row["visibility"], 0)
        self.assertEqual(row["backup_state"], 1)
        self.assertEqual(row["backed_up_at_utc_ms"], _NOW_MS)

    def test_writes_image_header_fields_and_camera_text(self):
        self.db.insert_asset("k", "sum1", _photo(self.path), _NOW_MS)
        row = self._row()
        self.assertEqual((row["width"], row["height"], row["orientation"]), (40, 30, 6))
        self.assertEqual(row["camera_make"], "Canon")
        self.assertEqual(row["camera_model"], "EOS R5")
        self.assertEqual(row["camera_text"], "canon eos r5")

    def test_scan_timestamps_start_at_zero(self):
        self.db.insert_asset("k", "sum1", _photo(self.path), _NOW_MS)
        row = self._row()
        self.assertEqual((row["face_scanned_at_ms"], row["ocr_scanned_at_ms"], row["label_scanned_at_ms"]), (0, 0, 0))

    def test_video_type_and_no_image_probe(self):
        vid = os.path.join(self.dir, "v.mp4")
        with open(vid, "wb") as f:
            f.write(b"\x00" * 16)
        photo = TakeoutPhoto(local_path=vid, filename="v.mp4", extension="mp4", is_video=True, sidecar=None)
        self.db.insert_asset("k", "sum1", photo, _NOW_MS)
        row = self._row()
        self.assertEqual(row["type"], 2)
        self.assertEqual(row["mime_type"], "video/mp4")
        self.assertEqual((row["width"], row["height"], row["duration_ms"]), (0, 0, 0))

    def test_duplicate_checksum_is_ignored_and_lookups_work(self):
        self.db.insert_asset("first", "sum1", _photo(self.path), _NOW_MS)
        self.db.insert_asset("second", "sum1", _photo(self.path), _NOW_MS)
        self.assertTrue(self.db.has_checksum("sum1"))
        self.assertFalse(self.db.has_checksum("nope"))
        self.assertEqual(self.db.remote_key_for("sum1"), "first")
        self.assertIsNone(self.db.remote_key_for("nope"))
        count = self.db.conn().execute("SELECT COUNT(*) FROM gallery_asset").fetchone()[0]
        self.assertEqual(count, 1)

    def test_rejects_non_int_now_ms(self):
        with self.assertRaises(AssertionError):
            self.db.insert_asset("k", "sum1", _photo(self.path), "1700000000000")


class _WithAsset(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.path = os.path.join(self.dir, "a.jpg")
        _jpeg(self.path)
        self.db = DbBuilder(":memory:")
        self.db.insert_asset("k", "sum1", _photo(self.path), _NOW_MS)

    def tearDown(self):
        self.db.close()

    def asset(self, column: str):
        return self.db.conn().execute(f"SELECT {column} FROM gallery_asset WHERE checksum = 'sum1'").fetchone()[0]


class LabelsAndOcrTest(_WithAsset):
    def test_set_labels_writes_rows_and_label_text(self):
        self.db.set_labels("sum1", [("Dog", 0.5), ("Cat", 0.9)])
        rows = self.db.conn().execute(
            "SELECT label, confidence FROM gallery_label WHERE checksum = 'sum1' ORDER BY label"
        ).fetchall()
        self.assertEqual([(r["label"], r["confidence"]) for r in rows], [("Cat", 0.9), ("Dog", 0.5)])
        self.assertEqual(self.asset("label_text"), "cat dog")

    def test_set_labels_dedupes_by_max_confidence(self):
        self.db.set_labels("sum1", [("cat", 0.3), ("cat", 0.8)])
        rows = self.db.conn().execute("SELECT confidence FROM gallery_label WHERE checksum = 'sum1'").fetchall()
        self.assertEqual([r["confidence"] for r in rows], [0.8])

    def test_set_labels_replaces_earlier_rows(self):
        self.db.set_labels("sum1", [("cat", 0.9)])
        self.db.set_labels("sum1", [("dog", 0.9)])
        rows = self.db.conn().execute("SELECT label FROM gallery_label WHERE checksum = 'sum1'").fetchall()
        self.assertEqual([r["label"] for r in rows], ["dog"])
        self.assertEqual(self.asset("label_text"), "dog")

    def test_set_labels_with_empty_list_clears(self):
        self.db.set_labels("sum1", [("cat", 0.9)])
        self.db.set_labels("sum1", [])
        self.assertEqual(self.asset("label_text"), "")
        self.assertEqual(self.db.conn().execute("SELECT COUNT(*) FROM gallery_label").fetchone()[0], 0)

    def test_set_ocr_stores_text_unfolded(self):
        self.db.set_ocr("sum1", "Café  Menu, 2021")
        self.assertEqual(self.asset("ocr_text"), "Café  Menu, 2021")


class MarkScannedTest(_WithAsset):
    def test_stamps_non_zero_timestamp_per_kind_independently(self):
        # A scan that found nothing must still be distinguishable from one
        # that never ran: zero here means the phone re-runs paid labelling.
        self.db.mark_scanned("sum1", "label", _NOW_MS)
        self.assertEqual(self.asset("label_scanned_at_ms"), _NOW_MS)
        self.assertEqual(self.asset("face_scanned_at_ms"), 0)
        self.assertEqual(self.asset("ocr_scanned_at_ms"), 0)
        self.db.mark_scanned("sum1", "face", _NOW_MS + 1)
        self.db.mark_scanned("sum1", "ocr", _NOW_MS + 2)
        self.assertEqual(self.asset("face_scanned_at_ms"), _NOW_MS + 1)
        self.assertEqual(self.asset("ocr_scanned_at_ms"), _NOW_MS + 2)

    def test_rejects_unknown_kind_and_zero_timestamp(self):
        with self.assertRaises(ValueError):
            self.db.mark_scanned("sum1", "labels", _NOW_MS)
        with self.assertRaises(AssertionError):
            self.db.mark_scanned("sum1", "label", 0)


class FacesTest(_WithAsset):
    def test_insert_person_and_face_defaults(self):
        self.db.insert_person("p1")
        self.db.insert_face("f1", "sum1", "p1", _BBox(0.1, 0.2, 0.5, 0.6))
        person = self.db.conn().execute("SELECT * FROM person WHERE person_id = 'p1'").fetchone()
        self.assertEqual((person["name"], person["cover_face_id"], person["is_confirmed"]), ("", "", 0))
        face = self.db.conn().execute("SELECT * FROM gallery_face WHERE face_id = 'f1'").fetchone()
        self.assertEqual(face["checksum"], "sum1")
        self.assertEqual(face["person_id"], "p1")
        self.assertEqual((face["image_width"], face["image_height"]), (10000, 10000))
        self.assertEqual(
            (face["bounding_box_x1"], face["bounding_box_y1"], face["bounding_box_x2"], face["bounding_box_y2"]),
            (1000, 2000, 5000, 6000),
        )
        self.assertEqual(face["has_embedding"], 0)

    def test_insert_person_is_idempotent(self):
        self.db.insert_person("p1")
        self.db.insert_person("p1")
        self.assertEqual(self.db.conn().execute("SELECT COUNT(*) FROM person").fetchone()[0], 1)

    def test_set_face_sidecar_key(self):
        self.db.set_face_sidecar_key("sum1", ".faces/k.json.gz")
        self.assertEqual(self.asset("face_sidecar_key"), ".faces/k.json.gz")


class AlbumsTest(_WithAsset):
    def test_album_and_membership_rows(self):
        self.db.insert_album("alb-1", "Vacation")
        self.db.link_asset_album("sum1", "alb-1")
        self.db.link_asset_album("sum1", "alb-1")  # duplicate file in the same folder: idempotent
        album = self.db.conn().execute("SELECT * FROM album WHERE album_id = 'alb-1'").fetchone()
        self.assertEqual(album["name"], "Vacation")
        rows = self.db.conn().execute("SELECT album_id, checksum FROM gallery_album_asset").fetchall()
        self.assertEqual([tuple(r) for r in rows], [("alb-1", "sum1")])

    def test_insert_album_is_idempotent(self):
        self.db.insert_album("alb-1", "Vacation")
        self.db.insert_album("alb-1", "Vacation")
        self.assertEqual(self.db.conn().execute("SELECT COUNT(*) FROM album").fetchone()[0], 1)


if __name__ == "__main__":
    unittest.main()
