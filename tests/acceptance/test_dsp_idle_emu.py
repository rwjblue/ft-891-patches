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
from tools.c674x import compose_dsp_dat, decode_dsp_l2_image, link_dsp_target
from tools.patchbuild import patch_document, read_spec

_CLAMP_SPECIAL: tuple[tuple[int, int], ...] = (
    (0x40200000, 0x3F666666),  # +2.5f -> +0.9f
    (0x3F666667, 0x3F666666),  # nextafter(+0.9f, +inf) -> +0.9f
    (0x3F666666, 0x3F666666),  # +0.9f -> +0.9f
    (0x3F000000, 0x3F000000),  # +0.5f -> +0.5f
    (0x00000000, 0x00000000),  # +0.0f -> +0.0f
    (0x80000000, 0x80000000),  # -0.0f -> -0.0f
    (0xBF000000, 0xBF000000),  # -0.5f -> -0.5f
    (0xBF666666, 0xBF666666),  # -0.9f -> -0.9f
    (0xBF666667, 0xBF666666),  # nextafter(-0.9f, -inf) -> -0.9f
    (0xC0200000, 0xBF666666),  # -2.5f -> -0.9f
    (0x7F800000, 0x3F666666),  # +inf -> +0.9f
    (0xFF800000, 0xBF666666),  # -inf -> -0.9f
    (0x7FC00000, 0x7FC00000),  # qNaN -> untouched
    (0x00000001, 0x00000001),  # tiny subnormal -> untouched
)


def _has_native_dsp_emu(study_dir: Path) -> bool:
    """Return True when study_dir ships the native C674x DSP system emulator."""
    return (study_dir / "tools" / "check_dsp_sys_emu.py").is_file() and (
        study_dir / "ft891study" / "simbuild.py"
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
    _v02_l2_path: Path
    _v01_l2_path: Path
    _gates_only_l2_path: Path
    _placed_syms: dict[str, int]
    _phase2_probe_bin: Path | None = None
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
                "(missing tools/check_dsp_sys_emu.py or ft891study/simbuild.py)"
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
            linked_regions, _, placed_syms = link_dsp_target(
                spec.targets["dsp"], spec.root
            )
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

            # Compose v0.2.0, v0.1.0-equivalent (without Phase 2 DNR/DNF hooks),
            # and gates-only (without SPI1/IDLE) L2 binaries for Phase 2 emu tests.
            v02_dat = compose_dsp_dat(session.stock_dsp, [patch_doc])
            _, v02_l2 = decode_dsp_l2_image(v02_dat)
            v02_l2_path = tmp_path / "dsp-idle-v02.bin"
            v02_l2_path.write_bytes(v02_l2)

            v01_doc = json.loads(json.dumps(patch_doc))
            v01_doc["targets"]["dsp"]["regions"] = [
                row
                for row in v01_doc["targets"]["dsp"]["regions"]
                if row["offset"] not in ("0x1180928c", "0x11809294")
            ]
            v01_dat = compose_dsp_dat(session.stock_dsp, [v01_doc])
            _, v01_l2 = decode_dsp_l2_image(v01_dat)
            v01_l2_path = tmp_path / "dsp-idle-v01.bin"
            v01_l2_path.write_bytes(v01_l2)

            gates_doc = json.loads(json.dumps(patch_doc))
            gates_doc["targets"]["dsp"]["regions"] = [
                row
                for row in gates_doc["targets"]["dsp"]["regions"]
                if row["offset"] in ("0x1180928c", "0x11809294")
            ]
            gates_dat = compose_dsp_dat(session.stock_dsp, [gates_doc])
            _, gates_l2 = decode_dsp_l2_image(gates_dat)
            gates_only_l2_path = tmp_path / "dsp-idle-gates-only.bin"
            gates_only_l2_path.write_bytes(gates_l2)
        except Exception:
            tmpdir.cleanup()
            raise

        cls._study_dir = study_dir
        cls._scope_patch_path = scope_patch_path
        cls._tmpdir = tmpdir
        cls._stock_dat_path = stock_dat_path
        cls._stock_l2_path = stock_l2_path
        cls._dsp_idle_patch_path = dsp_idle_patch_path
        cls._v02_l2_path = v02_l2_path
        cls._v01_l2_path = v01_l2_path
        cls._gates_only_l2_path = gates_only_l2_path
        cls._placed_syms = placed_syms
        cls._phase2_probe_bin = None
        cls._stock_metrics = None

    @classmethod
    def tearDownClass(cls) -> None:
        if cls._tmpdir is not None:
            cls._tmpdir.cleanup()
            cls._tmpdir = None
        cls._stock_metrics = None
        super().tearDownClass()

    @classmethod
    def _emu_supports_fail_on_overrun(cls) -> bool:
        script = cls._study_dir / "tools" / "check_dsp_sys_emu.py"
        return "--fail-on-overrun" in script.read_text(encoding="utf-8")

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
        if cls._emu_supports_fail_on_overrun():
            cmd.append("--fail-on-overrun")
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
        if "dvs_state_unexpected_writes" in metrics:
            self.assertEqual(
                int(metrics["dvs_state_unexpected_writes"]),
                0,
                f"{label}: unexpected dsp_dvs_state writes",
            )
        profile = metrics.get("profile")
        if isinstance(profile, dict):
            self.assertEqual(
                int(profile.get("int5_overruns", -1)),
                0,
                f"{label}: unexpected INT5 CPU budget overruns",
            )
            self.assertEqual(
                int(profile.get("frame4ms_overruns", -1)),
                0,
                f"{label}: unexpected 4 ms AF-frame CPU budget overruns",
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

    @classmethod
    def _ensure_c674x_call(cls) -> Path:
        if cls._phase2_probe_bin is not None and cls._phase2_probe_bin.is_file():
            return cls._phase2_probe_bin
        study_str = str(cls._study_dir.resolve())
        if study_str not in sys.path:
            sys.path.insert(0, study_str)
        import ft891study.simbuild as simbuild_mod

        bin_path = Path(
            simbuild_mod.cargo_build_artifact(
                ["--release", "-p", "ft891-sim-cli", "--bin", "c674x-call"],
                target_name="c674x-call",
                kind="bin",
                repo_root=cls._study_dir,
            )
        ).resolve()
        cls._phase2_probe_bin = bin_path
        return bin_path

    @classmethod
    def _run_c674x_call(
        cls, img_path: Path, commands: list[str]
    ) -> list[dict[str, Any]]:
        runner = cls._ensure_c674x_call()
        script = "\n".join([*commands, "quit"]) + "\n"
        proc = subprocess.run(
            [str(runner), str(img_path)],
            input=script,
            capture_output=True,
            text=True,
            timeout=180,
            check=False,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip()
            raise AssertionError(
                f"c674x-call failed on {img_path.name} (rc={proc.returncode}): {detail}"
            )
        return [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]

    @classmethod
    def _run_phase2_probe(cls, *args: str) -> dict[str, Any]:
        mode = args[0]
        img_path = Path(args[1])
        if mode == "unmuted":
            min_int5 = int(args[2], 0) if len(args) >= 3 else 120
            rows = cls._run_c674x_call(
                img_path,
                [
                    "board_reset",
                    "board_rx_unmuted 1",
                    "board_default_uart",
                    f"board_run {min_int5} 40000000 100",
                    "board_read16 0x1182f5c4",
                    "board_read16 0x1182f5c6",
                    "board_read16 0x11822006",
                ],
            )
            run_row, dnr_cur, dnr_prev, dnf_cache = rows
            if int(run_row["status"]) != 0:
                raise AssertionError(f"phase2 unmuted board_run failed: {run_row}")
            return {
                **run_row,
                "dnr_cur": int(dnr_cur["val"], 16),
                "dnr_prev": int(dnr_prev["val"], 16),
                "dnf_cache": int(dnf_cache["val"], 16),
            }
        if mode in ("toggle-dnr", "toggle-dnf"):
            test_dnf = mode == "toggle-dnf"
            on_cmd = "dnf_on 460100 1" if test_dnf else "dnr_on 450500 1"
            off_cmd = "dnf_off 460000 1" if test_dnf else "dnr_off 450000 1"
            re_on_cmd = "dnf_re_on 460100 1" if test_dnf else "dnr_re_on 450500 1"
            rows = cls._run_c674x_call(
                img_path,
                [
                    "board_reset",
                    "board_rx_unmuted 1",
                    "board_default_uart",
                    # Phase 1: OFF
                    "board_run 72 25000000 100",
                    # Phase 2: ON
                    f"board_uart_cmd {on_cmd}",
                    "board_run 168 60000000 100",
                    "board_read16 0x1182f5c4",
                    "board_read16 0x1182f5c6",
                    "board_read32 0x1182f5d0",
                    "board_read16 0x11822006",
                    "board_read32 0x11835e74",
                    # Phase 3: OFF
                    f"board_uart_cmd {off_cmd}",
                    "board_run 264 95000000 100",
                    "board_read16 0x1182f5c4",
                    "board_read16 0x1182f5c6",
                    "board_read32 0x1182f5d0",
                    "board_read16 0x11822006",
                    # Phase 4: RE-ON (2 frames)
                    f"board_uart_cmd {re_on_cmd}",
                    "board_run 288 110000000 100",
                    "board_read16 0x1182f5c6",
                    "board_read32 0x1182f5d0",
                    "board_read16 0x11822006",
                    "board_read32 0x11835e74",
                ],
            )
            it = iter(rows)
            p1 = next(it)
            p2 = next(it)
            p2_dnr_cur = int(next(it)["val"], 16)
            p2_dnr_prev = int(next(it)["val"], 16)
            p2_dnr_ramp = int(next(it)["val"], 16)
            p2_dnf_cache = int(next(it)["val"], 16)
            p2_dnf_fcnt = int(next(it)["val"], 16)
            p3 = next(it)
            p3_dnr_cur = int(next(it)["val"], 16)
            p3_dnr_prev = int(next(it)["val"], 16)
            p3_dnr_ramp = int(next(it)["val"], 16)
            p3_dnf_cache = int(next(it)["val"], 16)
            p4 = next(it)
            p4_dnr_prev = int(next(it)["val"], 16)
            p4_dnr_ramp = int(next(it)["val"], 16)
            p4_dnf_cache = int(next(it)["val"], 16)
            p4_dnf_fcnt = int(next(it)["val"], 16)
            for idx, phase in enumerate((p1, p2, p3, p4), start=1):
                if int(phase["status"]) != 0:
                    raise AssertionError(f"phase2 {mode} phase {idx} failed: {phase}")
            c1, m1 = int(p1["total_cycles"]), int(p1["megpd_sleep_cycles"])
            c2, m2 = int(p2["total_cycles"]), int(p2["megpd_sleep_cycles"])
            c3, m3 = int(p3["total_cycles"]), int(p3["megpd_sleep_cycles"])
            return {
                "p1_megpd_ratio": m1 / c1,
                "p2_megpd_ratio": (m2 - m1) / (c2 - c1),
                "p3_megpd_ratio": (m3 - m2) / (c3 - c2),
                "p2_dnr_cur": p2_dnr_cur,
                "p2_dnr_prev": p2_dnr_prev,
                "p2_dnr_ramp": p2_dnr_ramp,
                "p3_dnr_cur": p3_dnr_cur,
                "p3_dnr_prev": p3_dnr_prev,
                "p3_dnr_ramp": p3_dnr_ramp,
                "p4_dnr_prev": p4_dnr_prev,
                "p4_dnr_ramp": p4_dnr_ramp,
                "p2_dnf_cache": p2_dnf_cache,
                "p2_dnf_fcnt": p2_dnf_fcnt,
                "p3_dnf_cache": p3_dnf_cache,
                "p4_dnf_cache": p4_dnf_cache,
                "p4_dnf_fcnt": p4_dnf_fcnt,
                "overruns": int(p4["audio_frame_overruns"]),
                "emifa_writes": int(p4["emifa_writes"]),
            }
        if mode == "gate-unit":
            dnr_gate_pc = int(args[2], 0)
            dnf_gate_pc = int(args[3], 0)
            buf_addr = 0x1183D000
            ret_addr = 0x1183D200
            exp_bits: list[int] = []
            cmds: list[str] = ["reset"]
            for i in range(48):
                if i < len(_CLAMP_SPECIAL):
                    in_w, exp_w = _CLAMP_SPECIAL[i]
                elif i == 47:
                    in_w, exp_w = 0x41200000, 0x3F666666
                else:
                    in_w, exp_w = 0x3E800000, 0x3E800000
                exp_bits.append(exp_w)
                cmds.append(f"write32 0x{buf_addr + i * 4:08x} 0x{in_w:08x}")
            cmds.extend(["write16 0x11832098 0", "write16 0x11822006 1"])
            for r in range(10, 16):
                cmds.append(f"reg A{r} 0x{0xA0000000 | r:08x}")
                cmds.append(f"reg B{r} 0x{0xB0000000 | r:08x}")
            cmds.extend(
                [
                    f"reg A4 0x{buf_addr:08x}",
                    f"reg B3 0x{ret_addr:08x}",
                    f"run 0x{dnf_gate_pc:08x} 0x{ret_addr:08x} 50000",
                ]
            )
            for i in range(48):
                cmds.append(f"read32 0x{buf_addr + i * 4:08x}")
            for r in range(10, 16):
                cmds.append(f"read_reg A{r}")
                cmds.append(f"read_reg B{r}")
            cmds.append("read16 0x11822006")

            for lvl, prev, bp in (
                (5, 0, 0x1180DA0C),
                (0, 5, 0x1180D800),
                (0, 0, ret_addr),
            ):
                cmds.extend(
                    [
                        "reset",
                        f"write16 0x11832096 {lvl}",
                        f"write16 0x1182f5c6 {prev}",
                        f"reg A4 0x{buf_addr:08x}",
                        f"reg B3 0x{ret_addr:08x}",
                        f"run 0x{dnr_gate_pc:08x} 0x{bp:08x} 1000",
                    ]
                )

            rows = cls._run_c674x_call(img_path, cmds)
            it = iter(rows)
            clamp_run = next(it)
            clamp_mismatches = sum(
                1 for exp_w in exp_bits if int(next(it)["val"], 16) != exp_w
            )
            callee_clobbers = 0
            for r in range(10, 16):
                if int(next(it)["val"], 16) != (0xA0000000 | r):
                    callee_clobbers += 1
                if int(next(it)["val"], 16) != (0xB0000000 | r):
                    callee_clobbers += 1
            dnf_cached_after = int(next(it)["val"], 16)
            dnr_runs = [next(it), next(it), next(it)]
            for idx, rrow in enumerate(dnr_runs):
                if int(rrow["status"]) != 0 or not rrow.get("stopped"):
                    raise AssertionError(
                        f"phase2 gate-unit DNR case {idx} failed: {rrow}"
                    )
            return {
                "clamp_rc": int(clamp_run["status"]),
                "clamp_cycles": int(clamp_run["cycles"]),
                "clamp_mismatches": clamp_mismatches,
                "callee_clobbers": callee_clobbers,
                "dnf_cached_after": dnf_cached_after,
                "dnr_on_pc": dnr_runs[0]["pc"],
                "dnr_on_a4": dnr_runs[0]["a4"],
                "dnr_on_b3": dnr_runs[0]["b3"],
                "dnr_reset_pc": dnr_runs[1]["pc"],
                "dnr_reset_a4": dnr_runs[1]["a4"],
                "dnr_reset_b3": dnr_runs[1]["b3"],
                "dnr_off_pc": dnr_runs[2]["pc"],
            }
        raise ValueError(f"unsupported phase2 probe mode: {mode}")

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

    def test_dsp_idle_phase2_unmuted_rx_sleep_boost_and_audio_parity(self) -> None:
        """Verify Phase 2 DNR/DNF gating boosts active-RX MEGPD sleep with bit-exact audio."""
        stock = self._run_phase2_probe("unmuted", str(self._stock_l2_path), "120")
        gates = self._run_phase2_probe("unmuted", str(self._gates_only_l2_path), "120")
        v01 = self._run_phase2_probe("unmuted", str(self._v01_l2_path), "120")
        v02 = self._run_phase2_probe("unmuted", str(self._v02_l2_path), "120")

        for label, row in (
            ("stock", stock),
            ("gates", gates),
            ("v01", v01),
            ("v02", v02),
        ):
            self.assertEqual(row["status"], 0, f"{label}: CPU status != C674X_OK")
            self.assertEqual(row["audio_frame_overruns"], 0, f"{label}: audio overruns")
            self.assertEqual(row["emifa_writes"], 0, f"{label}: EMIFA writes")
            self.assertEqual(row["emifa_sbl_faults"], 0, f"{label}: EMIFA SBL faults")

        # DNR/DNF gates alone are 100% bit-identical to stock in active unmuted RX.
        self.assertEqual(
            gates["tx_audio_checksum"],
            stock["tx_audio_checksum"],
            "DNR/DNF gates diverged from stock audio in active unmuted RX",
        )
        # Full v0.2.0 is 100% bit-identical to v0.1.0 in active unmuted RX.
        self.assertEqual(
            v02["tx_audio_checksum"],
            v01["tx_audio_checksum"],
            "dsp-idle v0.2.0 diverged from v0.1.0 audio in active unmuted RX",
        )

        # Significant MEGPD sleep gain when AF chain is active (DNR=OFF, DNF=OFF):
        # v0.1.0 ~53.1% -> v0.2.0 ~70.9% (+17.7% absolute sleep gain).
        v01_ratio = v01["megpd_sleep_cycles"] / v01["total_cycles"]
        v02_ratio = v02["megpd_sleep_cycles"] / v02["total_cycles"]
        self.assertGreaterEqual(
            v02_ratio, 0.70, f"v0.2.0 unmuted MEGPD ratio too low: {v02_ratio:.4f}"
        )
        self.assertGreaterEqual(
            v02_ratio - v01_ratio,
            0.15,
            f"v0.2.0 Phase 2 sleep gain too small: v01={v01_ratio:.4f}, v02={v02_ratio:.4f}",
        )
        self.assertEqual(v02["megpd_sleep_cycles"], v02["idle_cycles"])
        self.assertEqual(v02["dnr_cur"], 999)
        self.assertEqual(v02["dnr_prev"], 0)
        self.assertEqual(v02["dnf_cache"], 0)

    def test_dsp_idle_phase2_dnr_and_dnf_toggle_resets(self) -> None:
        """Verify live UART0 0x45 (DNR) and 0x46 (DNF) OFF->ON->OFF->RE-ON transitions."""
        dnr = self._run_phase2_probe("toggle-dnr", str(self._v02_l2_path))
        self.assertEqual(dnr["overruns"], 0)
        self.assertEqual(dnr["emifa_writes"], 0)
        self.assertGreater(dnr["p1_megpd_ratio"], 0.68)
        self.assertLess(dnr["p2_megpd_ratio"], dnr["p1_megpd_ratio"] - 0.08)
        self.assertGreater(dnr["p3_megpd_ratio"], dnr["p2_megpd_ratio"] + 0.06)
        self.assertEqual(dnr["p2_dnr_cur"], 5)
        self.assertEqual(dnr["p2_dnr_prev"], 5)
        self.assertGreater(dnr["p2_dnr_ramp"], 0)
        # Disabling DNR (5 -> 0) triggers dsp_dnr_init once: resets cur=999, prev=0, ramp=0.
        self.assertEqual(dnr["p3_dnr_cur"], 999)
        self.assertEqual(dnr["p3_dnr_prev"], 0)
        self.assertEqual(dnr["p3_dnr_ramp"], 0)
        # Re-enabling DNR (0 -> 5) starts cleanly from 0 ramp (strictly below phase 2's ramp).
        self.assertEqual(dnr["p4_dnr_prev"], 5)
        self.assertGreater(dnr["p4_dnr_ramp"], 0)
        self.assertLess(dnr["p4_dnr_ramp"], dnr["p2_dnr_ramp"])

        dnf = self._run_phase2_probe("toggle-dnf", str(self._v02_l2_path))
        self.assertEqual(dnf["overruns"], 0)
        self.assertEqual(dnf["emifa_writes"], 0)
        self.assertGreater(dnf["p1_megpd_ratio"], 0.68)
        self.assertLess(dnf["p2_megpd_ratio"], dnf["p1_megpd_ratio"] - 0.05)
        self.assertGreater(dnf["p3_megpd_ratio"], dnf["p2_megpd_ratio"] + 0.04)
        self.assertEqual(dnf["p2_dnf_cache"], 1)
        self.assertGreater(dnf["p2_dnf_fcnt"], 1)
        # Disabling DNF (1 -> 0) clears 0x11822006 so next 0 -> 1 triggers full stock LMS reset.
        self.assertEqual(dnf["p3_dnf_cache"], 0)
        self.assertEqual(dnf["p4_dnf_cache"], 1)
        self.assertLess(dnf["p4_dnf_fcnt"], dnf["p2_dnf_fcnt"])

    def test_dsp_idle_phase2_gate_clamp_and_dispatch_units(self) -> None:
        """Execute dsp_auto_notch_gate and dsp_dnr_gate directly on native C674x core."""
        res = self._run_phase2_probe(
            "gate-unit",
            str(self._v02_l2_path),
            hex(self._placed_syms["dsp_dnr_gate"]),
            hex(self._placed_syms["dsp_auto_notch_gate"]),
        )
        self.assertEqual(res["clamp_rc"], 0)
        self.assertEqual(res["clamp_mismatches"], 0)
        self.assertEqual(res["callee_clobbers"], 0)
        self.assertEqual(res["dnf_cached_after"], 0)
        self.assertLess(res["clamp_cycles"], 1000)
        # DNR gate tail-branch targets and A4/B3 preservation
        self.assertEqual(res["dnr_on_pc"], "0x1180da0c")
        self.assertEqual(res["dnr_on_a4"], "0x1183d000")
        self.assertEqual(res["dnr_on_b3"], "0x1183d200")
        self.assertEqual(res["dnr_reset_pc"], "0x1180d800")
        self.assertEqual(res["dnr_reset_a4"], "0x1183d000")
        self.assertEqual(res["dnr_reset_b3"], "0x1183d200")
        self.assertEqual(res["dnr_off_pc"], "0x1183d200")


if __name__ == "__main__":
    unittest.main()
