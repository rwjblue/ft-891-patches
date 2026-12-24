"""Manifest-to-firmware contracts for MODS and the v1 preset registry."""

import tempfile
import unittest
from dataclasses import replace
from pathlib import Path

from tools.patchbuild import (
    MODS_DESCRIPTORS,
    MODS_DESCRIPTORS_EXT,
    Ptr,
    read_spec,
    validate_actions,
)
from tools.verify_patches import verify_patch_structure

PATCHES = Path(__file__).parents[1] / "patches"


class ModsActionsTests(unittest.TestCase):
    def test_frozen_v1_ids_and_storage_codes(self):
        # Never recycle a code, including after retiring an action.
        actions = [
            a for p in PATCHES.glob("*/patch.toml") for a in read_spec(p).actions
        ]
        validate_actions(actions)
        codes = {f"{a.type.upper()}:{a.id}": a.code for a in actions}
        self.assertEqual(codes["PAGE:MODS"], 0xA0)
        self.assertEqual(codes["TOOL:QTUNE"], 0xA1)
        self.assertEqual(codes["TOOL:SWEEP"], 0xA2)
        self.assertEqual(codes["TOOL:PROFL"], 0xA3)
        self.assertEqual(codes["TOOL:PLOT"], 0xA4)
        self.assertEqual(codes["TOOL:PWR"], 0xA5)
        # 0xA6 (TOOL:ECO) retired in eco-dim 0.3.0; never recycle.
        self.assertNotIn("TOOL:ECO", codes)
        self.assertNotIn(0xA6, codes.values())
        self.assertEqual(codes["TOOL:CWDEC"], 0xA7)
        self.assertEqual(codes["TOOL:MODE"], 0xA8)

    def test_duplicate_id_or_code_across_providers(self):
        action = read_spec(PATCHES / "profiles/patch.toml").actions[0]
        for other in (replace(action, code=0xFE), replace(action, id="OTHER")):
            with self.assertRaisesRegex(ValueError, "duplicate MODS"):
                validate_actions([action, other])

    def test_policy_and_label_come_from_owner_not_slot_or_callback(self):
        spec = read_spec(PATCHES / "quick-tune/patch.toml")
        action = spec.actions[0]
        target = spec.targets["main"]
        self.assertEqual(target.edits[-1], action.descriptor(target.ptrs))
        self.assertEqual(target.edits[-1].data, b"\xa1\x01\x05QTUNE")
        moved = replace(action, label="NEW", assignable=False, callback="_moved")
        row = moved.descriptor([Ptr(0x49014, "_moved", "erased")])
        self.assertEqual(row.address, MODS_DESCRIPTORS + 5 * 8)
        self.assertEqual(row.data, b"\xa1\x00\x03NEW  ")
        self.assertEqual(row.expect, b"\xff" * 8)
        ext_row = moved.descriptor([Ptr(0x49E80, "_moved", "erased")])
        self.assertEqual(ext_row.address, MODS_DESCRIPTORS_EXT)
        ext_last = moved.descriptor([Ptr(0x49E94, "_moved", "erased")])
        self.assertEqual(ext_last.address, MODS_DESCRIPTORS_EXT + 5 * 8)
        with self.assertRaisesRegex(ValueError, "matching MODS"):
            moved.descriptor(target.ptrs)

    def test_legacy_grid_only_but_new_entries_require_explicit_policy(self):
        original = (PATCHES / "profiles/patch.toml").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "profiles"
            root.mkdir()
            (root / "entry.s").touch()
            path = root / "patch.toml"
            for invalid in ("", "assignable = 1", 'assignable = "true"'):
                path.write_text(original.replace("assignable = true", invalid))
                with self.assertRaisesRegex(ValueError, "explicit boolean"):
                    read_spec(path)
            for invalid in ('id = "bad"', 'id = "012"', 'id = "A123456789012345678"'):
                path.write_text(original.replace('id = "PROFL"', invalid))
                with self.assertRaisesRegex(ValueError, "invalid v1 ID"):
                    read_spec(path)
            path.write_text(
                original.split("[[actions]]")[0]
                + original[original.index("[testing]") :]
            )
            legacy = read_spec(path)
            self.assertFalse(legacy.actions)
            self.assertFalse(legacy.targets["main"].edits)
            with self.assertRaisesRegex(ValueError, "explicit action policy"):
                verify_patch_structure(root.parent, root / "README.md")
