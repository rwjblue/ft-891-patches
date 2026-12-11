"""Offline unit tests for tools/gen_menu_labels.py and shift-labels.toml."""

import tempfile
import unittest
from pathlib import Path

from tools.gen_menu_labels import (
    SPEC_PATH,
    load_and_validate,
    outputs_for,
)


class MenuLabelsTests(unittest.TestCase):
    def test_checked_in_spec_is_valid_unique_disjoint_and_in_sync(self):
        parsed = load_and_validate(SPEC_PATH)
        self.assertEqual(len(parsed["menus"]), 159)
        self.assertEqual(len(parsed["flist"]), 44)
        for path, expected in outputs_for(parsed, out_dir=SPEC_PATH.parent).items():
            self.assertTrue(path.is_file(), f"missing generated file {path}")
            self.assertEqual(
                path.read_text(encoding="utf-8"),
                expected,
                f"stale generated file {path}",
            )

    def test_rejects_duplicate_menu_abbreviation(self):
        text = SPEC_PATH.read_text(encoding="utf-8").replace(
            'abbr = "AGM"', 'abbr = "AGF"', 1
        )
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "shift-labels.toml"
            bad.write_text(text, encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "duplicate menu abbr 'AGF'"):
                load_and_validate(bad)

    def test_rejects_flist_or_reserved_collision(self):
        base = SPEC_PATH.read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory() as tmp:
            bad_flist = Path(tmp) / "flist.toml"
            bad_flist.write_text(
                base.replace('abbr = "KEY"', 'abbr = "KYR"', 1), encoding="utf-8"
            )
            with self.assertRaisesRegex(
                ValueError, "collides with F-LIST or reserved label"
            ):
                load_and_validate(bad_flist)

            bad_res = Path(tmp) / "reserved.toml"
            bad_res.write_text(
                base.replace('abbr = "AGF"', 'abbr = "PG2"', 1), encoding="utf-8"
            )
            with self.assertRaisesRegex(
                ValueError, "collides with F-LIST or reserved label"
            ):
                load_and_validate(bad_res)

    def test_rejects_wrong_length_or_bad_chars(self):
        base = SPEC_PATH.read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "short.toml"
            bad.write_text(
                base.replace('abbr = "AGF"', 'abbr = "AG"', 1), encoding="utf-8"
            )
            with self.assertRaisesRegex(ValueError, "3 safe printable ASCII"):
                load_and_validate(bad)


if __name__ == "__main__":
    unittest.main()
