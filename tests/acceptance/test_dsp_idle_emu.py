"""Zero-Java native C674x behavioral acceptance tests for patches/dsp-idle."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

from tools.acceptance import (
    ROOT,
    AcceptanceConfigError,
    discover_study_dir,
    get_active_session,
)
from tools.c674x import decode_dsp_l2_image, link_dsp_target
from tools.patchbuild import patch_document, read_spec


def _has_native_dsp_emu(study_dir: Path) -> bool:
    """Return True when study_dir ships the native C674x DSP system emulator."""
    return (study_dir / "tools" / "check_dsp_sys_emu.py").is_file() and (
        study_dir / "sim" / "core" / "c674x.c"
    ).is_file()


def _replies_by_label(metrics: dict[str, Any]) -> dict[str, dict[str, Any]]:
    return {
        str(row["label"]): row
        for row in (metrics.get("uart0_replies") or [])
        if isinstance(row, dict) and "label" in row
    }


class DspIdleEmuAcceptanceTests(unittest.TestCase):
    """Run stock, solo dsp-idle, and ft891_scope + dsp-idle on native C674x emu."""

    _study_dir: Path
    _scope_patch_path: Path | None = None
    _tmpdir: tempfile.TemporaryDirectory[str] | None = None
    _stock_dat_path: Path
    _stock_l2_path: Path
    _dsp_idle_patch_path: Path
    _stock_metrics: dict[str, Any] | None = None

    @classmethod
    def setUpClass(cls) -> None:
        super().setUpClass()
        try:
            session = get_active_session()
        except AcceptanceConfigError as exc:
            raise unittest.SkipTest(str(exc)) from exc

        if session.stock_dsp is None:
            raise unittest.SkipTest(
                "stock AH065_V0205.dat not supplied (pass --zip or --dsp)"
            )

        study_dir = session.study_dir
        if study_dir is None:
            try:
                study_dir = discover_study_dir()
            except AcceptanceConfigError as exc:
                raise unittest.SkipTest(str(exc)) from exc

        if not _has_native_dsp_emu(study_dir):
            raise unittest.SkipTest(
                f"native C674x DSP emulator not available in {study_dir} "
                "(missing tools/check_dsp_sys_emu.py or sim/core/c674x.c)"
            )

        scope_patch_path: Path | None = None
        if session.flash_patches_dir is not None:
            cand = session.flash_patches_dir / "ft891_scope.patch.json"
            if cand.is_file():
                scope_patch_path = cand

        tmpdir = tempfile.TemporaryDirectory(prefix="ft891-dsp-idle-emu-")
        try:
            tmp_path = Path(tmpdir.name)
            stock_dat_path = tmp_path / "AH065_V0205.dat"
            stock_dat_path.write_bytes(session.stock_dsp)

            _, stock_l2 = decode_dsp_l2_image(session.stock_dsp)
            stock_l2_path = tmp_path / "AH065_V0205.bin"
            stock_l2_path.write_bytes(stock_l2)

            spec = read_spec(ROOT / "patches" / "dsp-idle" / "patch.toml")
            linked_regions, _, _ = link_dsp_target(spec.targets["dsp"], spec.root)
            patch_doc = patch_document(
                spec,
                {"dsp": linked_regions},
                {"dsp": session.stock_dsp},
                stackable=True,
            )
            dsp_idle_patch_path = tmp_path / "dsp-idle.patch.json"
            dsp_idle_patch_path.write_text(
                json.dumps(patch_doc, indent=2) + "\n", encoding="utf-8"
            )
        except Exception:
            tmpdir.cleanup()
            raise

        cls._study_dir = study_dir
        cls._scope_patch_path = scope_patch_path
        cls._tmpdir = tmpdir
        cls._stock_dat_path = stock_dat_path
        cls._stock_l2_path = stock_l2_path
        cls._dsp_idle_patch_path = dsp_idle_patch_path
        cls._stock_metrics = None

    @classmethod
    def tearDownClass(cls) -> None:
        if cls._tmpdir is not None:
            cls._tmpdir.cleanup()
            cls._tmpdir = None
        cls._stock_metrics = None
        super().tearDownClass()

    @classmethod
    def _run_emu(
        cls,
        *,
        patch_jsons: list[Path] | None = None,
        include_stock_dat: bool = False,
    ) -> dict[str, Any]:
        cmd = [
            sys.executable,
            "-m",
            "tools.check_dsp_sys_emu",
            str(cls._stock_l2_path),
            "--backend",
            "native",
            "--skip-stock-assertions",
            "--json",
        ]
        if include_stock_dat:
            cmd.extend(["--stock-dat", str(cls._stock_dat_path)])
        for patch_path in patch_jsons or []:
            cmd.extend(["--patch-json", str(patch_path)])

        env = {**os.environ, "PYTHONPATH": str(cls._study_dir)}
        proc = subprocess.run(
            cmd,
            cwd=cls._study_dir,
            env=env,
            capture_output=True,
            text=True,
            timeout=180,
            check=False,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip()
            raise AssertionError(
                f"check_dsp_sys_emu.py failed (rc={proc.returncode}): {detail}"
            )
        return json.loads(proc.stdout)

    @classmethod
    def _get_stock_metrics(cls) -> dict[str, Any]:
        if cls._stock_metrics is None:
            cls._stock_metrics = cls._run_emu()
        return cls._stock_metrics

    def _assert_common_invariants(self, metrics: dict[str, Any], *, label: str) -> None:
        self.assertEqual(metrics.get("status"), "ok", f"{label}: status != ok")
        self.assertTrue(
            metrics.get("reached_dsp_main"),
            f"{label}: DSP did not reach dsp_main",
        )
        self.assertGreaterEqual(
            int(metrics.get("int5_frames", 0)),
            40,
            f"{label}: expected >= 40 INT5 audio frames",
        )
        self.assertEqual(
            int(metrics.get("audio_frame_overruns", -1)),
            0,
            f"{label}: unexpected audio frame overruns",
        )
        self.assertLessEqual(
            float(metrics.get("uart0_max_reply_latency_us", float("inf"))),
            1000.0,
            f"{label}: UART0 max reply latency exceeded 1000 us",
        )
        self.assertTrue(
            metrics.get("tx_toggle_tested"),
            f"{label}: tx_toggle_tested was not True",
        )
        self.assertTrue(
            metrics.get("tx_active_observed"),
            f"{label}: tx_active_observed was not True",
        )
        self.assertTrue(
            metrics.get("rx_return_observed"),
            f"{label}: rx_return_observed was not True",
        )
        self.assertEqual(
            int(metrics.get("emifa_writes", -1)),
            0,
            f"{label}: unexpected EMIFA writes",
        )
        self.assertEqual(
            int(metrics.get("emifa_sbl_faults", -1)),
            0,
            f"{label}: unexpected EMIFA SBL faults",
        )

        replies = _replies_by_label(metrics)
        self.assertEqual(
            replies.get("version", {}).get("reply"),
            "0502",
            f"{label}: UART0 version reply mismatch",
        )
        self.assertEqual(
            replies.get("rx_mode_usb", {}).get("reply"),
            "06",
            f"{label}: UART0 rx_mode_usb reply mismatch",
        )

    def _assert_dsp_idle_invariants(
        self,
        metrics: dict[str, Any],
        stock: dict[str, Any],
        *,
        label: str,
    ) -> None:
        self._assert_common_invariants(metrics, label=label)

        # Bit-exact audio fidelity vs stock AH065_V0205
        self.assertGreater(
            int(metrics.get("tx_audio_blocks", 0)),
            0,
            f"{label}: expected > 0 TX audio blocks",
        )
        self.assertEqual(
            metrics.get("tx_audio_checksum"),
            stock.get("tx_audio_checksum"),
            f"{label}: tx_audio_checksum diverged from stock",
        )

        # Real MEGPD sleep savings
        total_cycles = int(metrics.get("total_cycles", 0))
        megpd_sleep = int(metrics.get("megpd_sleep_cycles", 0))
        idle_cycles = int(metrics.get("idle_cycles", 0))
        self.assertGreater(total_cycles, 0, f"{label}: total_cycles must be > 0")
        self.assertGreaterEqual(
            megpd_sleep / total_cycles,
            0.60,
            f"{label}: megpd_sleep_cycles / total_cycles below 0.60",
        )
        self.assertGreater(
            int(metrics.get("megpd_idle_entries", 0)),
            0,
            f"{label}: expected megpd_idle_entries > 0",
        )
        self.assertEqual(
            megpd_sleep,
            idle_cycles,
            f"{label}: megpd_sleep_cycles must equal idle_cycles",
        )

        # Throttled SPI1 / INT7 polling (~250 Hz, once per 4 ms audio frame)
        self.assertLessEqual(
            int(metrics.get("spi1_transfers", 999)),
            10,
            f"{label}: SPI1 transfers not throttled to <= 10",
        )
        spi_rate = float(metrics.get("spi1_rate_hz", 0.0))
        self.assertGreaterEqual(
            spi_rate, 200.0, f"{label}: spi1_rate_hz below 200.0 Hz"
        )
        self.assertLessEqual(spi_rate, 300.0, f"{label}: spi1_rate_hz above 300.0 Hz")

        # Fast S-meter readiness (ready in 4 ms -> "fe00" vs stock "ff00")
        replies = _replies_by_label(metrics)
        self.assertEqual(
            replies.get("smeter", {}).get("reply"),
            "fe00",
            f"{label}: UART0 0xa1 S-meter reply expected 'fe00'",
        )

    def test_stock_dsp_baseline(self) -> None:
        stock = self._get_stock_metrics()
        self._assert_common_invariants(stock, label="stock")
        self.assertEqual(stock.get("patches_applied"), [])
        self.assertGreaterEqual(
            int(stock.get("spi1_transfers", 0)),
            200,
            "stock: expected >= 200 SPI1 transfers at ~48 kHz",
        )
        self.assertEqual(int(stock.get("megpd_sleep_cycles", -1)), 0)
        self.assertEqual(int(stock.get("megpd_idle_entries", -1)), 0)
        replies = _replies_by_label(stock)
        self.assertEqual(
            replies.get("smeter", {}).get("reply"),
            "ff00",
            "stock: expected 'ff00' S-meter reply before 40 s warm-up",
        )

    def test_dsp_idle_solo(self) -> None:
        stock = self._get_stock_metrics()
        metrics = self._run_emu(patch_jsons=[self._dsp_idle_patch_path])
        self.assertEqual(metrics.get("patches_applied"), ["dsp-idle"])
        self._assert_dsp_idle_invariants(metrics, stock, label="dsp-idle solo")

    def test_dsp_idle_stacked_with_ft891_scope(self) -> None:
        if self._scope_patch_path is None:
            self.skipTest("ft891_scope.patch.json not available (set FT891_FLASH_DIR)")
        stock = self._get_stock_metrics()
        metrics = self._run_emu(
            patch_jsons=[self._scope_patch_path, self._dsp_idle_patch_path],
            include_stock_dat=True,
        )
        applied = metrics.get("patches_applied") or []
        self.assertEqual(len(applied), 2)
        self.assertIn("dsp-idle", applied)
        self._assert_dsp_idle_invariants(metrics, stock, label="ft891_scope + dsp-idle")


if __name__ == "__main__":
    unittest.main()
