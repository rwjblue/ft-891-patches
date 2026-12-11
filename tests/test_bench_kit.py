"""Offline unit tests for tools/bench_kit.py (zero Yaesu firmware required)."""

from __future__ import annotations

import hashlib
import json
import os
import tempfile
import unittest
from pathlib import Path

from tools.bench_kit import (
    BENCH_STAGES,
    BenchStage,
    _clean_managed_outputs,
    _ensure_safe_output_path,
    _format_bench_commands,
    compose_stage_images,
    ensure_outside_vcs,
)
from tools.patchbuild import ROOT, Region


class BenchKitTests(unittest.TestCase):
    def test_ensure_outside_vcs_rejects_repo_and_symlinks(self) -> None:
        with self.assertRaises(ValueError):
            ensure_outside_vcs(ROOT / "out-inside-repo")

        with tempfile.TemporaryDirectory() as tmp:
            td = Path(tmp)
            # Clean external dir is allowed
            ok = ensure_outside_vcs(td / "bench-kit")
            self.assertEqual(ok, (td / "bench-kit").resolve())

            # Symlink pointing inside repo must be rejected
            link = td / "sneaky-link"
            os.symlink(ROOT, link)
            with self.assertRaises(ValueError):
                ensure_outside_vcs(link / "kit")

            # Nested .git or .jj marker must be rejected
            fake_repo = td / "fake-repo"
            (fake_repo / ".jj").mkdir(parents=True)
            with self.assertRaises(ValueError):
                ensure_outside_vcs(fake_repo / "sub" / "kit")

    def test_compose_stage_images_applies_local_and_upstream_without_collision(
        self,
    ) -> None:
        stock_main = bytearray(b"\xff" * 64)
        stock_panel = bytearray(b"\xff" * 64)
        stock_main[0x04] = 0xAA
        stock_panel[0x08] = 0xBB

        compiled = {
            "p1": {"main": [Region(0x04, b"\x11", expect=b"\xaa")]},
            "p2": {"panel": [Region(0x08, b"\x22", expect=b"\xbb")]},
        }
        with tempfile.TemporaryDirectory() as tmp:
            up_dir = Path(tmp)
            (up_dir / "up1.patch.json").write_text(
                json.dumps(
                    {
                        "name": "up1",
                        "targets": {
                            "main": {
                                "base_size": 64,
                                "base_sha256": hashlib.sha256(stock_main).hexdigest(),
                                "regions": [
                                    {"offset": "0x10", "expect": "ff", "hex": "33"}
                                ],
                            }
                        },
                    }
                ),
                encoding="utf-8",
            )
            stage = BenchStage(
                slug="stage-test",
                title="Test Stage",
                local_patches=("p1", "p2"),
                upstream_patches=("up1",),
                writes_panel=True,
                requires_upstream=True,
            )
            out_m, out_p = compose_stage_images(
                bytes(stock_main), bytes(stock_panel), compiled, stage, up_dir
            )
            self.assertEqual(out_m[0x04], 0x11)
            self.assertEqual(out_m[0x10], 0x33)
            self.assertEqual(out_p[0x08], 0x22)

            # Collision between local and upstream must raise ValueError
            (up_dir / "up_collide.patch.json").write_text(
                json.dumps(
                    {
                        "name": "up_collide",
                        "targets": {
                            "main": {
                                "base_size": 64,
                                "regions": [{"offset": "0x04", "hex": "99"}],
                            }
                        },
                    }
                ),
                encoding="utf-8",
            )
            bad_stage = BenchStage(
                slug="stage-bad",
                title="Bad Stage",
                local_patches=("p1",),
                upstream_patches=("up_collide",),
                writes_panel=False,
                requires_upstream=True,
            )
            with self.assertRaises(ValueError):
                compose_stage_images(
                    bytes(stock_main), bytes(stock_panel), compiled, bad_stage, up_dir
                )

    def test_format_bench_commands_covers_stages_and_revert(self) -> None:
        md = _format_bench_commands(
            Path("/tmp/ft891-bench-kit"), BENCH_STAGES, has_upstream=True
        )
        self.assertIn("shasum -a 256 -c SHA256SUMS.txt", md)
        self.assertIn("891flash -patches", md)
        self.assertIn("stage-2a-band-filters/AH065_M_V0110.bin", md)
        self.assertIn("stage-2d-recommended-13mod/AH065_P_V0101.bin", md)
        self.assertIn("stock/AH065_M_V0110.bin", md)
        self.assertNotIn("Stage 2D (13-mod Recommended Pack) was omitted", md)

        md_no_up = _format_bench_commands(
            Path("/tmp/ft891-bench-kit"), BENCH_STAGES[:3], has_upstream=False
        )
        self.assertIn("Stage 2D (13-mod Recommended Pack) was omitted", md_no_up)

    def test_clean_managed_outputs_and_reject_descendant_symlinks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve() / "kit"
            stale = root / "stages" / "stage-2d-recommended-13mod" / "AH065_M_V0110.bin"
            stale.parent.mkdir(parents=True)
            stale.write_bytes(b"stale")
            stale_patch = root / "patches" / "ft891_voltmeter.patch.json"
            stale_patch.parent.mkdir(parents=True)
            stale_patch.write_text("{}", encoding="utf-8")
            keep_me = root / "notes.txt"
            keep_me.write_text("keep", encoding="utf-8")

            _clean_managed_outputs(root)
            self.assertFalse(stale.exists())
            self.assertFalse(stale_patch.exists())
            self.assertTrue(keep_me.exists())

            # Symlinked managed subdirectory pointing into repo must be rejected
            os.symlink(ROOT, root / "stock")
            with self.assertRaises(ValueError):
                _clean_managed_outputs(root)
            with self.assertRaises(ValueError):
                _ensure_safe_output_path(root, root / "stock" / "AH065_M_V0110.bin")
            (root / "stock").unlink()

            # Symlinked leaf file must also be rejected
            (root / "stock").mkdir()
            os.symlink(ROOT / "README.md", root / "stock" / "AH065_M_V0110.bin")
            with self.assertRaises(ValueError):
                _ensure_safe_output_path(root, root / "stock" / "AH065_M_V0110.bin")
            (root / "stock" / "AH065_M_V0110.bin").unlink()

            # Nested Git/jj checkout inside a managed tree must abort before deleting anything
            (root / "stock" / "keep.bin").write_bytes(b"ok")
            nested_git = root / "stages" / "my-repo" / ".git"
            nested_git.mkdir(parents=True)
            with self.assertRaises(ValueError):
                _clean_managed_outputs(root)
            self.assertTrue((root / "stock" / "keep.bin").exists())
            self.assertTrue(nested_git.exists())


if __name__ == "__main__":
    unittest.main()
