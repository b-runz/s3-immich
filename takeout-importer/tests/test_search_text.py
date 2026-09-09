import os
import sys
import unittest
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from search_text import compute_label_text, fold_for_search, month_day_of


class FoldForSearchTest(unittest.TestCase):
    """Parity with lib/infrastructure/db/text_folding.dart's foldForSearch.
    If these diverge, an FTS5 MATCH the app builds silently finds nothing."""

    def test_strips_latin_diacritics_and_lowercases(self):
        self.assertEqual(fold_for_search("Été"), "ete")
        self.assertEqual(fold_for_search("Straße"), "strasse")
        self.assertEqual(fold_for_search("Ærø"), "aero")

    def test_replaces_non_alphanumeric_runs_with_one_space_and_trims(self):
        self.assertEqual(fold_for_search("IMG_2020(1).JPG"), "img 2020 1 jpg")
        self.assertEqual(fold_for_search("  hello,   world!! "), "hello world")

    def test_preserves_non_latin_letters_and_digits(self):
        self.assertEqual(fold_for_search("Привет 2020"), "привет 2020")
        self.assertEqual(fold_for_search("東京"), "東京")

    def test_none_and_empty_fold_to_empty(self):
        self.assertEqual(fold_for_search(None), "")
        self.assertEqual(fold_for_search(""), "")
        self.assertEqual(fold_for_search("---"), "")


class ComputeLabelTextTest(unittest.TestCase):
    """Parity with AssetWriter._computeLabelText: confidence-descending,
    folded, first occurrence of a folded term wins, single-space joined."""

    def test_orders_by_confidence_descending(self):
        self.assertEqual(compute_label_text([("dog", 0.5), ("cat", 0.9)]), "cat dog")

    def test_folds_each_label(self):
        self.assertEqual(compute_label_text([("Ice Cream", 0.9)]), "ice cream")

    def test_drops_duplicate_folded_terms_keeping_first_after_sort(self):
        self.assertEqual(compute_label_text([("Cat", 0.5), ("cat", 0.9), ("dog", 0.7)]), "cat dog")

    def test_empty_list_gives_empty_string(self):
        self.assertEqual(compute_label_text([]), "")


class MonthDayOfTest(unittest.TestCase):
    def test_formats_local_calendar_day_as_mm_dd(self):
        # Noon UTC: the local calendar day is the same anywhere within UTC-11..UTC+11.
        noon = int(datetime(2021, 6, 5, 12, 0, tzinfo=timezone.utc).timestamp() * 1000)
        self.assertEqual(month_day_of(noon), "06-05")


if __name__ == "__main__":
    unittest.main()
