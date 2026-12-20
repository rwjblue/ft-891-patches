"""Acceptance tests for DSP 02-05 `.dat` solo and ft891_scope-stacked composition."""

from __future__ import annotations

import unittest

from tools.acceptance import (
    ROOT,
    get_active_session,
    verify_dsp_patch_composition,
)
from tools.patchbuild import read_spec


def _local_dsp_patches() -> list[str]:
    patches_dir = ROOT / "patches"
    if not patches_dir.is_dir():
        return []
    found: list[str] = []
    for pdir in sorted(patches_dir.iterdir()):
        spec_path = pdir / "patch.toml"
        if pdir.is_dir() and spec_path.is_file():
            if "dsp" in read_spec(spec_path).targets:
                found.append(pdir.name)
    return found


class DspCompositionAcceptanceTests(unittest.TestCase):
    def test_solo_and_scope_stacked_dsp_dat_composition(self) -> None:
        session = get_active_session()
        if session.stock_dsp is None:
            self.skipTest("stock AH065_V0205.dat not supplied (pass --zip or --dsp)")
        dsp_patches = _local_dsp_patches()
        if not dsp_patches:
            self.skipTest("no local [target.dsp] patches present yet")

        scope_path = None
        if session.flash_patches_dir is not None:
            cand = session.flash_patches_dir / "ft891_scope.patch.json"
            if cand.is_file():
                scope_path = cand

        for name in dsp_patches:
            with self.subTest(patch=name):
                summary = verify_dsp_patch_composition(
                    name, session.stock_dsp, scope_patch_path=scope_path
                )
                self.assertLessEqual(summary["solo_bytes"], 0x20000)
                if scope_path is not None and not summary["conflicts_with_scope"]:
                    self.assertLessEqual(summary["stacked_scope_first_bytes"], 0x20000)
                    self.assertLessEqual(summary["stacked_patch_first_bytes"], 0x20000)
                    self.assertIn("stacked_l2_sha256", summary)


if __name__ == "__main__":
    unittest.main()
