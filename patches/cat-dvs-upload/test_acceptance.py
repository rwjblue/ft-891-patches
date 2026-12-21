"""Tri-MCU RadioSim acceptance tests for patches/cat-dvs-upload (DS01)."""

from __future__ import annotations

import importlib.util
import json
import math
import struct
import sys
import tempfile
import unittest
from dataclasses import replace
from pathlib import Path
from typing import Any

from tools.acceptance import ROOT, get_active_session
from tools.c674x import (
    DSP_TWO_SECTOR_CEILING,
    compose_dsp_dat,
    decode_dsp_l2_image,
    link_dsp_target,
)
from tools.patchbuild import binutils_dir, link_target, patch_document, read_spec

_DVS_UPLOAD_PATH = ROOT / "patches" / "cat-dvs-upload" / "dvs_upload.py"
_SPEC = importlib.util.spec_from_file_location(
    "cat_dvs_upload_accept", _DVS_UPLOAD_PATH
)
assert _SPEC is not None and _SPEC.loader is not None
dvs_upload = importlib.util.module_from_spec(_SPEC)
sys.modules[_SPEC.name] = dvs_upload
_SPEC.loader.exec_module(dvs_upload)


class _RadioSimCatTransport:
    """Adapter bridging Ds01Client to RadioSim's CAT UART."""

    def __init__(self, sim: Any, *, wait_ms: int = 80) -> None:
        self.sim = sim
        self.wait_ms = wait_ms

    def exchange(self, cmd: str) -> str:
        reply = self.sim.cat(cmd, wait_ms=self.wait_ms)
        if not reply:
            raise TimeoutError(f"no CAT reply for {cmd!r}")
        return reply

    def sleep(self, seconds: float) -> None:
        self.sim.step_ms(20)


def _build_patched_images(
    stock_main: bytes, stock_dsp: bytes
) -> tuple[bytes, bytes, dict[str, Any]]:
    spec = read_spec(ROOT / "patches" / "cat-dvs-upload" / "patch.toml")
    with tempfile.TemporaryDirectory() as td:
        main_regions = link_target(
            spec.targets["main"],
            spec.root,
            binutils_dir(),
            None,
            Path(td) / "main",
        )
    patched_main = bytearray(stock_main)
    for region in main_regions:
        patched_main[region.address : region.address + len(region.data)] = region.data

    dsp_regions, _, _ = link_dsp_target(spec.targets["dsp"], spec.root)
    dsp_only_spec = replace(spec, targets={"dsp": spec.targets["dsp"]})
    dsp_doc = patch_document(
        dsp_only_spec, {"dsp": dsp_regions}, {"dsp": stock_dsp}, stackable=True
    )
    patched_dsp = compose_dsp_dat(stock_dsp, [dsp_doc])
    return bytes(patched_main), patched_dsp, dsp_doc


class CatDvsUploadAcceptanceTests(unittest.TestCase):
    _sim: Any = None
    _boot_snap: bytes | None = None
    _patched_main: bytes | None = None
    _patched_dsp: bytes | None = None
    _dsp_doc: dict[str, Any] | None = None

    @classmethod
    def setUpClass(cls) -> None:
        session = get_active_session()
        if session.stock_dsp is None:
            raise unittest.SkipTest(
                "stock AH065_V0205.dat not supplied (pass --zip or --dsp)"
            )
        radiosim_mod = session.radiosim
        if not hasattr(radiosim_mod.RadioSim, "read_dsp_dvs_nor"):
            raise unittest.SkipTest(
                "RadioSim lacks read_dsp_dvs_nor(); pull latest ft-891-firmware-study"
            )
        cls._patched_main, cls._patched_dsp, cls._dsp_doc = _build_patched_images(
            session.stock_main, session.stock_dsp
        )
        cls._sim = radiosim_mod.RadioSim(
            cls._patched_main,
            session.stock_panel,
            dsp_image=cls._patched_dsp,
            dsp_aot=True,
            dsp_allow_dvs_flash=True,
        )
        cls._sim.boot_to_operating()

    @classmethod
    def tearDownClass(cls) -> None:
        if cls._sim is not None:
            cls._sim.close()
            cls._sim = None

    def setUp(self) -> None:
        assert self._sim is not None
        self._sim.cat("TX0;", wait_ms=80)
        self._sim.cat("DS01A;", wait_ms=80)
        self._sim.step_ms(60)

    def _client(self) -> Any:
        return dvs_upload.Ds01Client(_RadioSimCatTransport(self._sim))

    def test_probe_non_ds01_fallback_and_erase(self) -> None:
        sim = self._sim
        self.assertEqual(sim.cat("ID;", wait_ms=80), "ID0650;")
        self.assertEqual(sim.cat("DS;", wait_ms=80), "?;")
        self.assertEqual(sim.cat("DS00;", wait_ms=80), "?;")

        client = self._client()
        info = client.probe(poll_delay=0.0)
        self.assertTrue(info.ready)
        self.assertTrue(info.dsp_stat & 0x8000)
        self.assertEqual(info.upload_mode, 0)
        self.assertEqual(info.dvs_stage, 0)

        before_writes = sim.dsp_rt_status().emifa_writes
        client.erase(1, poll_delay=0.0)
        rt = sim.dsp_rt_status()
        self.assertEqual(
            rt.emifa_writes - before_writes, 48
        )  # 8 x 64 KiB sectors x 6 CFI cycles
        self.assertEqual(rt.emifa_sbl_faults, 0)
        self.assertEqual(sim.read_dsp_dvs_nor(0x60180000, 32), b"\xff" * 32)

    def test_raw_bit_exact_upload_readback_and_stock_playback(self) -> None:
        sim = self._sim
        client = self._client()
        samples = [
            int(round(12000 * math.sin(2.0 * math.pi * 750.0 * i / 12000.0)))
            for i in range(480)
        ]
        adpcm = client.upload_samples(1, samples, mode="raw", poll_delay=0.0)
        expected = dvs_upload.apply_stock_dvs_sentinel(
            dvs_upload.decode_ima_adpcm(adpcm)
        )

        rt = sim.dsp_rt_status()
        self.assertEqual(rt.emifa_sbl_faults, 0)
        self.assertGreater(rt.emifa_writes, 48)

        nor_bytes = sim.read_dsp_dvs_nor(0x60180000, len(expected) * 2)
        nor_samples = list(struct.unpack(f"<{len(expected)}h", nor_bytes))
        self.assertEqual(nor_samples, expected)
        # First halfword past clip must remain erased 0xFFFF sentinel
        self.assertEqual(
            sim.read_dsp_dvs_nor(0x60180000 + len(expected) * 2, 4),
            b"\xff\xff\xff\xff",
        )

        dl_samples, _ = client.download_samples(
            1, max_bytes=(len(expected) + 16) * 2, poll_delay=0.0
        )
        self.assertEqual(dl_samples, expected)

        # Stock playback must execute cleanly with zero overruns or SBL faults
        sim.cat("PB01;", wait_ms=100)
        sim.step_ms(200)
        rt_pb = sim.dsp_rt_status()
        self.assertEqual(rt_pb.cpu_status, 0)
        self.assertEqual(rt_pb.audio_frame_overruns, 0)
        self.assertEqual(rt_pb.emifa_sbl_faults, 0)

    def test_processed_mode_runs_tx_chain_and_speech_processor(self) -> None:
        sim = self._sim
        client = self._client()
        samples = [
            int(round(10000 * math.sin(2.0 * math.pi * 750.0 * i / 12000.0)))
            for i in range(480)
        ]

        # Ensure SSB mode (USB = MD02) with Speech Processor OFF first -> CH2
        sim.cat("MD02;", wait_ms=80)
        sim.cat("PR00;", wait_ms=80)
        adpcm = client.upload_samples(2, samples, mode="processed", poll_delay=0.0)
        raw_expected = dvs_upload.apply_stock_dvs_sentinel(
            dvs_upload.decode_ima_adpcm(adpcm)
        )

        proc_off_bytes = sim.read_dsp_dvs_nor(0x60200000, len(raw_expected) * 2)
        proc_off_samples = list(struct.unpack(f"<{len(raw_expected)}h", proc_off_bytes))
        dl_ch2, _ = client.download_samples(
            2, max_bytes=(len(raw_expected) + 16) * 2, poll_delay=0.0
        )
        self.assertEqual(dl_ch2, proc_off_samples)
        self.assertNotEqual(proc_off_samples, raw_expected)
        self.assertGreater(sum(1 for s in proc_off_samples if abs(s) > 100), 300)

        # Enable TX Speech Processor (PR01; PL080;) -> CH3 and confirm waveform changes
        sim.cat("PR01;", wait_ms=80)
        sim.cat("PL080;", wait_ms=80)
        client.upload_samples(3, samples, mode="processed", poll_delay=0.0)
        proc_on_bytes = sim.read_dsp_dvs_nor(0x60280000, len(raw_expected) * 2)
        proc_on_samples = list(struct.unpack(f"<{len(raw_expected)}h", proc_on_bytes))
        self.assertNotEqual(proc_on_samples, proc_off_samples)
        # CH2 remained untouched when CH3 was erased & written
        self.assertEqual(
            sim.read_dsp_dvs_nor(0x60200000, len(raw_expected) * 2), proc_off_bytes
        )

        # Stock playback of CH3 runs cleanly
        sim.cat("PB03;", wait_ms=100)
        sim.step_ms(200)
        rt = sim.dsp_rt_status()
        self.assertEqual(rt.cpu_status, 0)
        self.assertEqual(rt.emifa_sbl_faults, 0)

    def test_tx_active_refusal_and_abort_recovery(self) -> None:
        sim = self._sim
        client = self._client()
        info = client.probe(poll_delay=0.0)
        self.assertTrue(info.ready)

        # Abort mid-upload must return cleanly to upload_mode=0, dvs_stage=0
        self.assertEqual(sim.cat("DS01S1R;", wait_ms=80), "DS01S1R;")
        self.assertEqual(sim.cat("DS01A;", wait_ms=80), "DS01A0;")
        sim.step_ms(100)
        st = client.probe(poll_delay=0.0)
        self.assertEqual(st.upload_mode, 0)
        self.assertEqual(st.dvs_stage, 0)

        # While TX is active, DS01S must refuse with ?;
        sim.cat("TX1;", wait_ms=100)
        try:
            self.assertEqual(sim.cat("DS01S1P;", wait_ms=80), "?;")
            self.assertEqual(sim.cat("DS01E1;", wait_ms=80), "?;")
        finally:
            sim.cat("TX0;", wait_ms=100)

    def test_unpatched_stock_dsp_refuses_upload_and_readback(self) -> None:
        session = get_active_session()
        assert self._patched_main is not None and session.stock_dsp is not None
        with session.radiosim.RadioSim(
            self._patched_main,
            session.stock_panel,
            dsp_image=session.stock_dsp,
            dsp_aot=True,
            dsp_allow_dvs_flash=True,
        ) as stock_dsp_sim:
            stock_dsp_sim.boot_to_operating()
            client = dvs_upload.Ds01Client(_RadioSimCatTransport(stock_dsp_sim))
            with self.assertRaisesRegex(RuntimeError, "DSP cave signature"):
                client.probe(attempts=3, poll_delay=0.0)
            self.assertEqual(stock_dsp_sim.cat("DS01E1;", wait_ms=80), "?;")
            self.assertEqual(stock_dsp_sim.cat("DS01S1P;", wait_ms=80), "?;")
            self.assertEqual(stock_dsp_sim.cat("DS01R1000000;", wait_ms=80), "?;")

    def test_three_way_dsp_stacking_with_dsp_idle_and_scope(self) -> None:
        session = get_active_session()
        assert session.stock_dsp is not None and self._dsp_doc is not None
        idle_spec = read_spec(ROOT / "patches" / "dsp-idle" / "patch.toml")
        idle_regions, _, _ = link_dsp_target(idle_spec.targets["dsp"], idle_spec.root)
        idle_doc = patch_document(
            idle_spec, {"dsp": idle_regions}, {"dsp": session.stock_dsp}, stackable=True
        )
        docs = [self._dsp_doc, idle_doc]
        if session.flash_patches_dir is not None:
            scope_path = session.flash_patches_dir / "ft891_scope.patch.json"
            if scope_path.is_file():
                docs.append(json.loads(scope_path.read_text(encoding="utf-8")))

        fwd = compose_dsp_dat(session.stock_dsp, docs)
        rev = compose_dsp_dat(session.stock_dsp, list(reversed(docs)))
        self.assertLessEqual(len(fwd), DSP_TWO_SECTOR_CEILING)
        self.assertLessEqual(len(rev), DSP_TWO_SECTOR_CEILING)
        _, fwd_l2 = decode_dsp_l2_image(fwd)
        _, rev_l2 = decode_dsp_l2_image(rev)
        self.assertEqual(fwd_l2, rev_l2)


if __name__ == "__main__":
    unittest.main()
