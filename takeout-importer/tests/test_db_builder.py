import json
import os
import re
import sys
import time
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from db_builder import SCHEMA_VERSION, UNIONED_TABLES, DbBuilder, status_payload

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


if __name__ == "__main__":
    unittest.main()
