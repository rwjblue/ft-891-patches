"""Offline unit tests for tools/bench_kit.py (zero Yaesu firmware required)."""

from __future__ import annotations

import hashlib
import os
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from tools.bench_kit import (
    BENCH_STAGES,
    FLASH_REVISION,
    FLASH_SIZE,
    BenchStage,
    _clean_managed_outputs,
    _ensure_safe_output_path,
    _extract_stock_sfls,
    _flash_sum,
    _format_bench_commands,
    compose_stage_images,
    ensure_outside_vcs,
)
from tools.patchbuild import ROOT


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

        def doc(board, image, offset, value):
            return {
                "targets": {
                    board: {
                        "base_size": len(image),
                        "base_sha256": hashlib.sha256(image).hexdigest(),
                        "regions": [
                            {
                                "offset": hex(offset),
                                "hex": value,
                                "expect": image[offset : offset + 1].hex(),
                            }
                        ],
                    }
                }
            }

        docs = {
            "p1": doc("main", stock_main, 4, "11"),
            "p2": doc("main", stock_main, 8, "22"),
            "ft891_up1": doc("main", stock_main, 16, "33"),
        }
        docs["p2"]["targets"].update(doc("panel", stock_panel, 8, "22")["targets"])
        stage = BenchStage("test", "Test Stage", ("p1", "p2"), ("ft891_up1",), ("p2",))
        docs["p1"]["requires"] = ["up1"]
        out_m, out_p = compose_stage_images(stock_main, stock_panel, docs, stage)
        self.assertEqual(out_m[4], 0x11)
        self.assertEqual(out_m[16], 0x33)
        self.assertEqual(out_p[8], 0x22)
        with self.assertRaisesRegex(ValueError, "unexpected board"):
            compose_stage_images(
                stock_main, stock_panel, docs, BenchStage("test", "Test", ("p2",))
            )
        docs["ft891_up1"]["targets"]["main"]["base_size"] = 63
        with self.assertRaisesRegex(ValueError, "expected 63 bytes"):
            compose_stage_images(stock_main, stock_panel, docs, stage)
        docs["ft891_up1"]["targets"]["main"]["base_size"] = 64
        docs["ft891_up1"]["targets"]["main"]["base_sha256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
            compose_stage_images(stock_main, stock_panel, docs, stage)
        docs["ft891_up1"] = doc("main", stock_main, 4, "99")
        with self.assertRaisesRegex(ValueError, "collision"):
            compose_stage_images(stock_main, stock_panel, docs, stage)

    def test_stage_metadata_is_checked_before_any_writes(self):
        stage = BenchStage(
            "test", "Test", ("band-filters",), ("ft891_ifshift_preserve",)
        )
        local, upstream = {}, {}
        docs = {
            "band-filters": local,
            "ft891_ifshift_preserve": upstream,
            "key-bus": {},
        }
        local["requires"] = ["key-bus"]  # available but not in the stage
        with self.assertRaisesRegex(ValueError, "requires key-bus"):
            compose_stage_images(b"", b"", docs, stage)
        local.clear()
        local["conflicts"] = ["ifshift_preserve"]
        with self.assertRaisesRegex(
            ValueError, "conflicts with ft891_ifshift_preserve"
        ):
            compose_stage_images(b"", b"", docs, stage)
        local.clear()
        upstream["conflicts"] = ["band-filters"]
        with self.assertRaisesRegex(ValueError, "conflicts with band-filters"):
            compose_stage_images(b"", b"", docs, stage)
        upstream.clear()
        for bucket in ("main_ram", "fram", "main_slots", "panel_slots"):
            local["allocations"] = {bucket: [{"start": 1, "end": 3}]}
            upstream["allocations"] = {bucket: [{"start": 2, "end": 4}]}
            with self.assertRaisesRegex(ValueError, f"{bucket}: overlap"):
                compose_stage_images(b"", b"", docs, stage)

    def test_raw_sfl_integrity_and_duplicate_basenames(self):
        profile = {
            "component": [
                {
                    "name": f"{board}.SFL",
                    "board": board,
                    "bytes": 3,
                    "sha256": hashlib.sha256(b"raw").hexdigest(),
                }
                for board in ("MAIN", "PANEL")
            ]
        }
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch("tools.bench_kit.load_profile", return_value=profile),
        ):
            path = Path(tmp) / "fixture.zip"
            for data in (b"raw", b"bad"):
                with zipfile.ZipFile(path, "w") as zf:
                    zf.writestr("MAIN.SFL", b"raw")
                    zf.writestr("folder/panel.sfl", data)
                if data == b"raw":
                    self.assertEqual(
                        _extract_stock_sfls(path)["panel"], ("PANEL.SFL", data)
                    )
                    with zipfile.ZipFile(path, "a") as zf:
                        zf.writestr("PANEL.SFL", data)
                    with self.assertRaisesRegex(ValueError, "duplicate"):
                        _extract_stock_sfls(path)
                else:
                    with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                        _extract_stock_sfls(path)

    def test_mcu_total_requires_a_complete_decoded_image(self) -> None:
        # Synthetic bytes with the raw sum of the study #190 MAIN candidate.
        count, remainder = divmod(0x03F60950, 255)
        image = (b"\xff" * count + bytes([remainder])).ljust(FLASH_SIZE, b"\0")
        self.assertEqual(_flash_sum(image), "0x05F40950")
        for invalid in (image[:-1], image + b"\xff"):
            with self.assertRaisesRegex(ValueError, "decoded MCU bytes"):
                _flash_sum(invalid)

    def test_format_bench_commands_covers_stages_and_revert(self) -> None:
        md = _format_bench_commands(
            Path("/tmp/ft891-bench-kit"),
            BENCH_STAGES,
            has_upstream=True,
            flash_sums={"example.bin": _flash_sum(bytes(FLASH_SIZE))},
        )
        self.assertIn("shasum -a 256 -c SHA256SUMS.txt", md)
        self.assertIn("891flash -patches", md)
        self.assertIn(f"rwjblue/891flash@{FLASH_REVISION}", md)
        for expected in (
            "PGM LEFT",
            "PSU OFF",
            "PANEL writes are blocked in the kit",
            "hosted study's experimental checksum path is separate",
            "Neither a complete map nor a checksum qualifies PANEL readback",
            "0CC-000QC7",
            "not a kit stage",
            "checksum only, not full readback",
            "Do not start a paired install",
            "0x4B",
            "| `example.bin` | `0x01FE0000` |",
            "keep power on and USB connected",
            "Do not retry or power-cycle",
        ):
            self.assertIn(expected, md)
        commands = [s for s in md.splitlines() if s.startswith("ft891flash ")]
        self.assertTrue(commands[0].startswith("ft891flash --dry-run --main "))
        self.assertNotIn("--readback", commands[0])
        writes = [s for s in commands[1:] if "--preflight" not in s]
        self.assertTrue(any("/stages/" in s for s in writes))
        self.assertTrue(any("/stock/" in s for s in writes))
        for command in writes:
            self.assertIn('--main --readback "$PORT"', command)
            self.assertNotIn("--panel", command)
        self.assertEqual(
            BENCH_STAGES[-1].upstream_patches,
            ("ft891_voltmeter", "ft891_bandupdown"),
        )
        self.assertEqual(
            [s.main_patches for s in BENCH_STAGES[:-1]],
            [
                ("menu-bus", "band-filters"),
                ("menu-bus", "data-wide-default"),
                (
                    "key-bus",
                    "display-bus",
                    "menu-favorites",
                    "shift-multi",
                    "softkey-pages",
                ),
                ("key-bus", "lifecycle-bus", "function-pages", "profiles"),
                (
                    "key-bus",
                    "lifecycle-bus",
                    "function-pages",
                    "tx-bus",
                    "display-bus",
                    "menu-bus",
                    "swr-meter",
                    "quick-tune",
                ),
                ("key-bus", "menu-bus", "atas-tune"),
                ("menu-bus", "dual-tx-meter"),
            ],
        )
        self.assertEqual(
            [s.panel_patches for s in BENCH_STAGES],
            [()] * 6 + [("dual-tx-meter",), ("dual-tx-meter", "ft891_voltmeter")],
        )
        for stage in BENCH_STAGES:
            section = md.split("### " + stage.title + "\n")[1].split("\n#")[0]
            self.assertIn("- MAIN: " + ", ".join(stage.main_patches) + "\n", section)
            self.assertIn(f"{stage.slug}/AH065_M_V0110.bin", section)
            if stage.panel_patches:
                self.assertIn(
                    "- PANEL: " + ", ".join(stage.panel_patches) + "\n", section
                )
                self.assertIn(f"{stage.slug}/AH065_P_V0101.bin", section)
                self.assertIn("Offline only", section)
                self.assertNotIn("$PORT", section)
                self.assertEqual(section.count("--preflight"), 2)
            else:
                self.assertIn("restore stock MAIN only", section)
                self.assertNotIn("--panel", section)
        self.assertIn(
            "mixed pair of complete images is not an interrupted-write test", md
        )
        self.assertIn("stage-2a-band-filters/AH065_M_V0110.bin", md)
        self.assertIn("stage-2d-recommended-16mod/AH065_P_V0101.bin", md)
        self.assertIn("stock/AH065_M_V0110.bin", md)
        self.assertNotIn("Stage 2D (16-mod Recommended Pack) was omitted", md)

        md_no_up = _format_bench_commands(
            Path("/tmp/ft891-bench-kit"),
            BENCH_STAGES[:3],
            has_upstream=False,
            flash_sums={},
        )
        self.assertIn(f"rwjblue/891flash@{FLASH_REVISION}", md_no_up)
        self.assertNotIn("--panel", md_no_up)
        self.assertIn("Stage 2D (16-mod Recommended Pack) was omitted", md_no_up)
        self.assertNotIn("Optional DSP 02-05", md_no_up)

        md_dsp = _format_bench_commands(
            Path("/tmp/ft891-bench-kit"),
            BENCH_STAGES[:1],
            has_upstream=False,
            flash_sums={},
            dsp_0205_patches=("dsp-idle",),
            dsp_sha256s={"stock": "a" * 64, "dsp-idle": "b" * 64},
        )
        self.assertIn("Optional DSP 02-05 (CS4270-only) stages", md_dsp)
        self.assertIn("Menu 18-02 == 02-05", md_dsp)
        self.assertIn('ft891flash --check-versions "$PORT"', md_dsp)
        self.assertIn(
            f'--dsp --installed-version 02-05 --expect-sha256 "dsp:{"b" * 64}"',
            md_dsp,
        )
        self.assertIn(
            f'--dsp --installed-version 02-05 --expect-sha256 "dsp:{"a" * 64}"',
            md_dsp,
        )
        self.assertIn("stages/dsp-0205-dsp-idle/AH065_V0205.dat", md_dsp)
        self.assertIn("stock/AH065_V0205.dat", md_dsp)

    def test_clean_managed_outputs_and_reject_descendant_symlinks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve() / "kit"
            stale = root / "stages" / "stage-2d-recommended-14mod" / "AH065_M_V0110.bin"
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
