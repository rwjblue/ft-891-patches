"""Boot complete files from the kit. This does not model an interrupted write."""

from __future__ import annotations

import hashlib
import tempfile
from pathlib import Path

from tools.acceptance import RadioTestCase
from tools.bench_kit import BENCH_STAGES, build_bench_kit, ensure_outside_vcs


class BenchKitAcceptanceTests(RadioTestCase):
    def test_emitted_board_pairs(self):
        session = self._session
        with tempfile.TemporaryDirectory(prefix="ft891-pairs-") as tmp:
            root = ensure_outside_vcs(Path(tmp))
            main, panel = root / "main.bin", root / "panel.bin"
            main.write_bytes(session.stock_main)
            panel.write_bytes(session.stock_panel)
            kit = root / "kit"
            build_bench_kit(
                out_dir=kit,
                main_path=main,
                panel_path=panel,
                flash_dir=session.flash_patches_dir,
                gcc_image=session.gcc_image,
            )
            main_file = "AH065_M_V0110.bin"
            panel_file = "AH065_P_V0101.bin"
            commands = (kit / "BENCH_COMMANDS.md").read_text(encoding="utf-8")
            checksums = (kit / "SHA256SUMS.txt").read_text(encoding="utf-8")
            for name, expected in (
                (main_file, "0x060165E8"),
                (panel_file, "0x076605CC"),
            ):
                self.assertIn(f"| `stock/{name}` | `{expected}` |", commands)
                self.assertIn(
                    f"# Expected 0x4B User MAT {expected}  stock/{name}", checksums
                )
            mains = {"stock": (kit / "stock" / main_file).read_bytes()}
            panels = {"stock": (kit / "stock" / panel_file).read_bytes()}
            self.assertEqual(
                hashlib.sha256(mains["stock"]).hexdigest(),
                hashlib.sha256(session.stock_main).hexdigest(),
            )
            self.assertEqual(
                hashlib.sha256(panels["stock"]).hexdigest(),
                hashlib.sha256(session.stock_panel).hexdigest(),
            )
            for stage in BENCH_STAGES:
                if stage.upstream_patches and session.flash_patches_dir is None:
                    continue
                folder = kit / "stages" / stage.slug
                # Independently linked acceptance stack catches swapped or stale files.
                expected_main, expected_panel = session.build_stack(
                    stage.local_patches, stage.upstream_patches
                )
                mains[stage.slug] = (folder / main_file).read_bytes()
                self.assertEqual(
                    hashlib.sha256(mains[stage.slug]).hexdigest(),
                    hashlib.sha256(expected_main).hexdigest(),
                    stage.slug,
                )
                self.assertNotEqual(mains[stage.slug], session.stock_main)
                if stage.panel_patches:
                    panels[stage.slug] = (folder / panel_file).read_bytes()
                    self.assertEqual(
                        hashlib.sha256(panels[stage.slug]).hexdigest(),
                        hashlib.sha256(expected_panel).hexdigest(),
                        stage.slug,
                    )
                    self.assertNotEqual(panels[stage.slug], session.stock_panel)
                else:
                    self.assertFalse((folder / panel_file).exists())

            for m, main_image in mains.items():
                for p, panel_image in panels.items():
                    with (
                        self.subTest(main=m, panel=p),
                        session.radiosim.RadioSim(main_image, panel_image) as self.sim,
                    ):
                        session._arm_wdt(self.sim)
                        session._boot_to_settled_operating(self.sim)
                        self.assert_on_operating_screen()
                        self.assert_cat("FA014200000;", "", wait_ms=150)
                        self.assert_cat("FA;", "FA014200000;")
                        self.assertTrue(self.dsp().link_ready)
                        self.assertFalse(self.dsp().tx_active)
                        self.assert_wdt_healthy()
