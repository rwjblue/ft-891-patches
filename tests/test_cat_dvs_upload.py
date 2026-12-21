"""Offline unit tests for patches/cat-dvs-upload (codec, WAV, DS01 protocol, static audit)."""

from __future__ import annotations

import importlib.util
import math
import struct
import sys
import tempfile
import unittest
import wave
from pathlib import Path

from tools.c674x import audit_dsp_target, link_dsp_target
from tools.patchbuild import ROOT, read_spec

_DVS_UPLOAD_PATH = ROOT / "patches" / "cat-dvs-upload" / "dvs_upload.py"
_SPEC = importlib.util.spec_from_file_location("cat_dvs_upload_cli", _DVS_UPLOAD_PATH)
assert _SPEC is not None and _SPEC.loader is not None
dvs_upload = importlib.util.module_from_spec(_SPEC)
sys.modules[_SPEC.name] = dvs_upload
_SPEC.loader.exec_module(dvs_upload)


class _MockRadioTransport:
    """In-memory DS01 radio simulator for exercising Ds01Client protocol flows."""

    def __init__(
        self,
        *,
        dsp_ready: bool = True,
        tx_active: bool = False,
        busy_on_seqs: set[int] | None = None,
    ) -> None:
        self.dsp_ready = dsp_ready
        self.tx_active = tx_active
        self.busy_on_seqs = set(busy_on_seqs or ())
        self.busy_seen: set[int] = set()
        self.upload_mode = 0
        self.dvs_stage = 0
        self.expected_seq = 0
        self.active_ch = 0
        self.adpcm_buf = bytearray()
        self.channels: dict[int, bytearray] = {
            ch: bytearray(b"\xff" * 4096) for ch in range(1, 6)
        }
        self.read_buf = b""
        self.read_polls_remaining = 0
        self.commands: list[str] = []

    def sleep(self, seconds: float) -> None:
        return None

    def exchange(self, cmd: str) -> str:
        self.commands.append(cmd)
        if not (cmd.startswith("DS01") and cmd.endswith(";")):
            return "?;"
        op = cmd[4]
        if op == "I":
            stat = (
                0x8000 | ((self.upload_mode & 3) << 13) | ((self.dvs_stage & 7) << 10)
                if self.dsp_ready
                else 0x0000
            )
            rdy = "1" if self.dsp_ready else "0"
            tx = "1" if self.tx_active else "0"
            rb = "8" if self.read_buf and self.read_polls_remaining == 0 else "0"
            return f"DS01I{rdy}{stat:04X}5F{tx}{rb};"

        if op == "E":
            if not self.dsp_ready or self.tx_active:
                return "?;"
            ch = int(cmd[5])
            self.channels[ch] = bytearray(b"\xff" * 4096)
            return f"DS01E{ch};"

        if op == "S":
            if not self.dsp_ready or self.tx_active:
                return "?;"
            ch = int(cmd[5])
            mode = cmd[6]
            self.active_ch = ch
            self.upload_mode = 1 if mode == "P" else 2
            self.dvs_stage = 0
            self.expected_seq = 0
            self.adpcm_buf = bytearray()
            return f"DS01S{ch}{mode};"

        if op == "W":
            if self.upload_mode == 0 or self.tx_active:
                return "?;"
            seq = int(cmd[5:7], 16)
            payload_hex = cmd[7:-3]
            csum = int(cmd[-3:-1], 16)
            raw = bytes.fromhex(payload_hex)
            calc = seq
            for b in raw:
                calc ^= b
            if calc != csum:
                return f"DS01W{seq:02X}E;"
            if seq == ((self.expected_seq - 1) & 0xFF):
                return f"DS01W{seq:02X}O5F;"
            if seq != self.expected_seq:
                return f"DS01W{seq:02X}Q;"
            if seq in self.busy_on_seqs and seq not in self.busy_seen:
                self.busy_seen.add(seq)
                return f"DS01W{seq:02X}B04;"
            self.adpcm_buf.extend(raw)
            self.expected_seq = (self.expected_seq + 1) & 0xFF
            return f"DS01W{seq:02X}O5F;"

        if op == "F":
            if self.upload_mode == 0:
                return "?;"
            decoded = dvs_upload.apply_stock_dvs_sentinel(
                dvs_upload.decode_ima_adpcm(bytes(self.adpcm_buf))
            )
            if self.upload_mode == 1:
                # Distinct transform for Processed mode in mock transport
                decoded = [max(-32768, min(32767, s // 2)) for s in decoded]
                decoded = dvs_upload.apply_stock_dvs_sentinel(decoded)
            packed = b"".join(struct.pack("<h", s) for s in decoded)
            buf = bytearray(b"\xff" * max(4096, len(packed) + 32))
            buf[: len(packed)] = packed
            self.channels[self.active_ch] = buf
            self.upload_mode = 0
            self.dvs_stage = 0
            return "DS01F0;"

        if op == "A":
            self.upload_mode = 0
            self.dvs_stage = 0
            self.read_buf = b""
            return "DS01A0;"

        if op == "R":
            if not self.dsp_ready:
                return "?;"
            ch = int(cmd[5])
            off = int(cmd[6:12], 16)
            mem = self.channels[ch]
            chunk = bytes(mem[off : off + 16])
            if len(chunk) < 16:
                chunk += b"\xff" * (16 - len(chunk))
            self.read_buf = chunk
            self.read_polls_remaining = 1  # exercise DS01GB; retry once
            return cmd

        if op == "G":
            if self.read_polls_remaining > 0:
                self.read_polls_remaining -= 1
                return "DS01GB;"
            return f"DS01G{self.read_buf.hex().upper()};"

        return "?;"


class ImaAdpcmAndWavTests(unittest.TestCase):
    def test_adpcm_roundtrip_sine_snr_and_alignment(self) -> None:
        samples = [
            int(round(14000 * math.sin(2.0 * math.pi * 800.0 * i / 12000.0)))
            for i in range(483)
        ]
        adpcm = dvs_upload.encode_ima_adpcm(samples)
        # Padded to multiple of 4 samples -> 484 nibbles = 242 bytes (121 16-bit words)
        self.assertEqual(len(adpcm), 242)
        decoded = dvs_upload.decode_ima_adpcm(adpcm)
        self.assertEqual(len(decoded), 484)
        # Verify steady-state fidelity after initial step-index ramp-up
        steady = samples[24:]
        steady_dec = decoded[24 : len(samples)]
        sig_pow = sum(s * s for s in steady)
        err_pow = sum((a - b) ** 2 for a, b in zip(steady, steady_dec))
        snr_db = 10.0 * math.log10(sig_pow / max(1, err_pow))
        self.assertGreater(snr_db, 20.0)

    def test_stock_dvs_sentinel_replaces_minus_one(self) -> None:
        self.assertEqual(
            dvs_upload.apply_stock_dvs_sentinel([-32768, -2, -1, 0, 1, 32767]),
            [-32768, -2, -2, 0, 1, 32767],
        )

    def test_wav_load_resample_stereo_and_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / "in_48k_stereo.wav"
            with wave.open(str(src), "wb") as wf:
                wf.setnchannels(2)
                wf.setsampwidth(2)
                wf.setframerate(48000)
                frames = bytearray()
                for i in range(4800):  # 100 ms @ 48 kHz -> 1200 samples @ 12 kHz
                    v = int(
                        round(10000 * math.sin(2.0 * math.pi * 600.0 * i / 48000.0))
                    )
                    frames.extend(struct.pack("<hh", v, v))
                wf.writeframes(bytes(frames))

            loaded = dvs_upload.load_wav_12k_mono(src, target_peak_db=-3.0)
            self.assertEqual(len(loaded), 1200)
            self.assertGreater(max(abs(s) for s in loaded), 9000)

            dst = Path(td) / "out_12k.wav"
            dvs_upload.write_wav_12k_mono(dst, loaded)
            reloaded = dvs_upload.load_wav_12k_mono(dst, target_peak_db=None)
            self.assertEqual(reloaded, loaded)

    def test_wav_rejects_clips_longer_than_20_seconds(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / "too_long.wav"
            with wave.open(str(src), "wb") as wf:
                wf.setnchannels(1)
                wf.setsampwidth(2)
                wf.setframerate(12000)
                wf.writeframes(b"\x00\x00" * (dvs_upload.DVS_MAX_SAMPLES + 16))
            with self.assertRaisesRegex(ValueError, "exceeding stock 20.0s"):
                dvs_upload.load_wav_12k_mono(src)

    def test_bandlimited_resampling_rejects_above_nyquist_aliases(self) -> None:
        # 48 kHz -> 12 kHz: 9 kHz tone would alias to 3 kHz without low-pass filtering
        n = 4800  # 100 ms @ 48 kHz
        tone_9k = [math.sin(2.0 * math.pi * 9000.0 * i / 48000.0) for i in range(n)]
        down_9k = dvs_upload.resample_bandlimited(tone_9k, 48000, 12000)
        # Skip edge transient (32 output samples on each side)
        steady_9k = down_9k[32:-32]
        rms_9k = math.sqrt(sum(x * x for x in steady_9k) / len(steady_9k))
        self.assertLess(rms_9k, 0.002)  # > 50 dB rejection of 9 kHz alias

        # In-band 1 kHz tone must pass with near-unity gain
        tone_1k = [math.sin(2.0 * math.pi * 1000.0 * i / 48000.0) for i in range(n)]
        down_1k = dvs_upload.resample_bandlimited(tone_1k, 48000, 12000)
        steady_1k = down_1k[32:-32]
        rms_1k = math.sqrt(sum(x * x for x in steady_1k) / len(steady_1k))
        self.assertGreater(rms_1k, 0.68)  # ideal sine RMS is 0.7071

        # Non-integer 44.1 kHz -> 12 kHz also rejects 9 kHz alias
        n44 = 4410
        tone_9k_44 = [
            math.sin(2.0 * math.pi * 9000.0 * i / 44100.0) for i in range(n44)
        ]
        down_9k_44 = dvs_upload.resample_bandlimited(tone_9k_44, 44100, 12000)
        steady_9k_44 = down_9k_44[32:-32]
        rms_9k_44 = math.sqrt(sum(x * x for x in steady_9k_44) / len(steady_9k_44))
        self.assertLess(rms_9k_44, 0.002)

    def test_documented_cli_commands_parse(self) -> None:
        parser = dvs_upload.build_parser()
        cases = [
            (["--port", "/dev/cu.SLAB_USBtoUART", "probe"], "probe"),
            (
                [
                    "--port",
                    "/dev/cu.SLAB_USBtoUART",
                    "download",
                    "--channel",
                    "1",
                    "backup_ch1.wav",
                ],
                "download",
            ),
            (
                [
                    "--port",
                    "/dev/cu.SLAB_USBtoUART",
                    "upload",
                    "--channel",
                    "1",
                    "cq_pota.wav",
                    "--verify",
                ],
                "upload",
            ),
            (
                [
                    "--port",
                    "/dev/cu.SLAB_USBtoUART",
                    "upload",
                    "--channel",
                    "1",
                    "cq_pota.wav",
                    "--mode",
                    "raw",
                    "--verify",
                ],
                "upload",
            ),
            (
                ["--port", "/dev/cu.SLAB_USBtoUART", "erase", "--channel", "1"],
                "erase",
            ),
        ]
        for argv, expected_cmd in cases:
            ns = parser.parse_args(argv)
            self.assertEqual(ns.cmd, expected_cmd)


class Ds01ProtocolClientTests(unittest.TestCase):
    def test_parse_ds01_info_and_write_framing(self) -> None:
        st = dvs_upload.parse_ds01_info("DS01I1A4125F08;")
        self.assertTrue(st.ready)
        self.assertEqual(st.dsp_stat, 0xA412)
        self.assertEqual(st.upload_mode, 1)
        self.assertEqual(st.dvs_stage, 1)
        self.assertEqual(st.ring_count, 0x12)
        self.assertEqual(st.qfree, 0x5F)
        self.assertFalse(st.tx_active)
        self.assertEqual(st.rb_count, 8)

        cmd = dvs_upload.format_ds01_write_cmd(0x05, bytes([0x12, 0x34, 0xAB, 0xCD]))
        expected_csum = 0x05 ^ 0x12 ^ 0x34 ^ 0xAB ^ 0xCD
        self.assertEqual(cmd, f"DS01W051234ABCD{expected_csum:02X};")
        self.assertLessEqual(len(cmd) - 3, 51)  # fits inside stock 51-byte CAT cap

    def test_raw_upload_with_busy_retry_and_readback_verify(self) -> None:
        tr = _MockRadioTransport(busy_on_seqs={0, 2})
        client = dvs_upload.Ds01Client(tr)
        samples = [
            int(round(9000 * math.sin(2.0 * math.pi * 700.0 * i / 12000.0)))
            for i in range(160)
        ]
        adpcm = client.upload_samples(3, samples, mode="raw", poll_delay=0.0)
        self.assertEqual(tr.busy_seen, {0, 2})

        expected = dvs_upload.apply_stock_dvs_sentinel(
            dvs_upload.decode_ima_adpcm(adpcm)
        )
        got, raw = client.download_samples(3, poll_delay=0.0)
        self.assertEqual(got, expected)
        self.assertEqual(len(raw), len(expected) * 2)

    def test_processed_upload_distinct_from_raw(self) -> None:
        tr = _MockRadioTransport()
        client = dvs_upload.Ds01Client(tr)
        samples = [
            int(round(10000 * math.sin(2.0 * math.pi * 700.0 * i / 12000.0)))
            for i in range(80)
        ]
        adpcm = client.upload_samples(1, samples, mode="processed", poll_delay=0.0)
        raw_expected = dvs_upload.apply_stock_dvs_sentinel(
            dvs_upload.decode_ima_adpcm(adpcm)
        )
        got, _ = client.download_samples(1, poll_delay=0.0)
        self.assertEqual(len(got), len(raw_expected))
        self.assertNotEqual(got, raw_expected)

    def test_probe_fails_cleanly_when_dsp_cave_missing(self) -> None:
        tr = _MockRadioTransport(dsp_ready=False)
        client = dvs_upload.Ds01Client(tr)
        with self.assertRaisesRegex(RuntimeError, "DSP cave signature not observed"):
            client.probe(attempts=2, poll_delay=0.0)

    def test_start_refused_during_tx(self) -> None:
        tr = _MockRadioTransport(tx_active=True)
        client = dvs_upload.Ds01Client(tr)
        with self.assertRaisesRegex(RuntimeError, "rejected"):
            client.upload_samples(1, [0, 100, -100, 0], mode="raw", poll_delay=0.0)

    def test_interrupted_upload_sends_abort_to_restore_stock_mode(self) -> None:
        class _InterruptingTransport(_MockRadioTransport):
            def __init__(self) -> None:
                super().__init__()
                self._writes = 0

            def exchange(self, cmd: str) -> str:
                if cmd.startswith("DS01W"):
                    self._writes += 1
                    if self._writes == 2:
                        raise KeyboardInterrupt("simulated Ctrl-C")
                return super().exchange(cmd)

        tr = _InterruptingTransport()
        client = dvs_upload.Ds01Client(tr)
        with self.assertRaises(KeyboardInterrupt):
            client.upload_samples(1, [100] * 120, mode="raw", poll_delay=0.0)
        self.assertIn("DS01A;", tr.commands)
        self.assertEqual(tr.upload_mode, 0)


class CatDvsUploadStaticAuditTests(unittest.TestCase):
    def test_dsp_target_assembles_and_passes_static_audit(self) -> None:
        spec = read_spec(ROOT / "patches" / "cat-dvs-upload" / "patch.toml")
        dsp_target = spec.targets["dsp"]
        self.assertTrue(dsp_target.allow_dvs_nor_reads)
        regions, _, _ = link_dsp_target(dsp_target, spec.root)
        self.assertEqual(len(regions), 4)  # 1 cave + 3 CALLP hooks
        self.assertGreater(audit_dsp_target(dsp_target, spec.root), 200)


if __name__ == "__main__":
    unittest.main()
