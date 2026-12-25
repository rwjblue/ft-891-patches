#!/usr/bin/env python3
"""Host CLI for FT-891 USB CAT DVS Voice-Memory Upload & Readback (DS01).

Uploads standard WAV audio clips to DVS channels CH1-CH5 (12 kHz mono, 4-bit
IMA-ADPCM over uppercase hex CAT frames) and reads back channel contents for
backup or bit-exact SHA-256 verification.

Standard library only for codec, WAV resampling, and protocol logic; optional
`pyserial` is imported lazily only when opening a hardware serial device.

Compatibility module retained for unmigrated `patches/cat-dvs-upload/test_acceptance.py`
until Tier 3 ports it to TypeScript (canonical implementation:
`patches/cat-dvs-upload/dvs-upload.ts`).
"""

from __future__ import annotations

import argparse
import hashlib
import math
import struct
import sys
import time
import wave
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

DVS_SAMPLE_RATE = 12000
DVS_MAX_GROUPS = 15000  # Stock DSP ceiling: 15,000 x 16 = 240,000 samples (20.0 s)
DVS_MAX_SAMPLES = DVS_MAX_GROUPS * 16
DVS_CHANNEL_BYTES = 0x80000  # 512 KiB per channel (8 x 64 KiB NOR sectors)
DVS_MAX_READBACK_BYTES = DVS_MAX_SAMPLES * 2  # 480,000 B (0x75300)
DS01_WORDS_PER_CHUNK = 10  # 10 x 16-bit ADPCM words = 40 samples = 47 CAT param chars

IMA_INDEX_TABLE: tuple[int, ...] = (-1, -1, -1, -1, 2, 4, 6, 8)
IMA_STEP_TABLE: tuple[int, ...] = (
    7,
    8,
    9,
    10,
    11,
    12,
    13,
    14,
    16,
    17,
    19,
    21,
    23,
    25,
    28,
    31,
    34,
    37,
    41,
    45,
    50,
    55,
    60,
    66,
    73,
    80,
    88,
    97,
    107,
    118,
    130,
    143,
    157,
    173,
    190,
    209,
    230,
    253,
    279,
    307,
    337,
    371,
    408,
    449,
    494,
    544,
    598,
    658,
    724,
    796,
    876,
    963,
    1060,
    1166,
    1282,
    1411,
    1552,
    1707,
    1878,
    2066,
    2272,
    2499,
    2749,
    3024,
    3327,
    3660,
    4026,
    4428,
    4871,
    5358,
    5894,
    6484,
    7132,
    7845,
    8630,
    9493,
    10442,
    11487,
    12635,
    13899,
    15289,
    16818,
    18500,
    20350,
    22385,
    24623,
    27086,
    29794,
    32767,
)


class CatTransport(Protocol):
    """Minimal CAT command/reply interface (serial port, RadioSim, or mock)."""

    def exchange(self, cmd: str) -> str:
        """Send one semicolon-terminated CAT command and return its reply."""

    def sleep(self, seconds: float) -> None:
        """Wait for radio / simulator time to advance."""


class SerialCatTransport:
    """Hardware CAT transport over USB serial (requires pyserial)."""

    def __init__(self, port: str, baud: int = 38400, timeout: float = 0.5) -> None:
        try:
            import serial  # type: ignore[import-not-found]
        except ImportError as exc:
            raise RuntimeError(
                "pyserial is required for hardware serial ports (pip install pyserial)"
            ) from exc
        self._ser = serial.Serial(port, baudrate=baud, timeout=timeout)

    def close(self) -> None:
        self._ser.close()

    def exchange(self, cmd: str) -> str:
        self._ser.reset_input_buffer()
        self._ser.write(cmd.encode("ascii"))
        self._ser.flush()
        buf = bytearray()
        while True:
            ch = self._ser.read(1)
            if not ch:
                raise TimeoutError(f"CAT timeout waiting for reply to {cmd!r}")
            buf.extend(ch)
            if ch == b";":
                return buf.decode("ascii", errors="replace")

    def sleep(self, seconds: float) -> None:
        time.sleep(seconds)


@dataclass(frozen=True)
class Ds01Status:
    ready: bool
    dsp_stat: int
    upload_mode: int
    dvs_stage: int
    ring_count: int
    qfree: int
    tx_active: bool
    rb_count: int


def encode_ima_adpcm(samples: list[int]) -> bytes:
    """Encode signed 16-bit PCM samples into 4-bit IMA-ADPCM (2 nibbles/byte, LE nibble order).

    Pads to a multiple of 4 samples (16-bit word) with 0 so every word packs
    exactly 4 nibbles matching `dsp_entry.s`.
    """
    padded = list(samples)
    while len(padded) % 4 != 0:
        padded.append(0)

    pred = 0
    idx = 0
    nibbles: list[int] = []
    for sample in padded:
        s = max(-32768, min(32767, int(sample)))
        step = IMA_STEP_TABLE[idx]
        diff = s - pred
        nib = 0
        if diff < 0:
            nib = 8
            diff = -diff
        delta = step >> 3
        if diff >= step:
            nib |= 4
            diff -= step
            delta += step
        if diff >= (step >> 1):
            nib |= 2
            diff -= step >> 1
            delta += step >> 1
        if diff >= (step >> 2):
            nib |= 1
            delta += step >> 2
        if nib & 8:
            pred -= delta
        else:
            pred += delta
        pred = max(-32768, min(32767, pred))
        idx = max(0, min(88, idx + IMA_INDEX_TABLE[nib & 7]))
        nibbles.append(nib)

    out = bytearray()
    for i in range(0, len(nibbles), 2):
        out.append((nibbles[i] & 0x0F) | ((nibbles[i + 1] & 0x0F) << 4))
    return bytes(out)


def decode_ima_adpcm(data: bytes) -> list[int]:
    """Decode packed 4-bit IMA-ADPCM bytes into signed 16-bit PCM (bit-exact with DSP cave)."""
    pred = 0
    idx = 0
    out: list[int] = []
    for byte in data:
        for nib in (byte & 0x0F, (byte >> 4) & 0x0F):
            step = IMA_STEP_TABLE[idx]
            diff = step >> 3
            if nib & 4:
                diff += step
            if nib & 2:
                diff += step >> 1
            if nib & 1:
                diff += step >> 2
            if nib & 8:
                pred -= diff
            else:
                pred += diff
            pred = max(-32768, min(32767, pred))
            idx = max(0, min(88, idx + IMA_INDEX_TABLE[nib & 7]))
            out.append(pred)
    return out


def apply_stock_dvs_sentinel(samples: list[int]) -> list[int]:
    """Match stock dsp_dvs_record_append: replace 0xFFFF (-1) with 0xFFFE (-2)."""
    return [-2 if s == -1 else s for s in samples]


def resample_bandlimited(
    mono: list[float], src_rate: int, dst_rate: int
) -> list[float]:
    """Resample mono float audio using a Blackman-windowed sinc anti-alias filter."""
    if not mono or src_rate == dst_rate:
        return list(mono)
    n_in = len(mono)
    out_len = max(1, int(round(n_in * dst_rate / src_rate)))
    ratio = src_rate / dst_rate
    # Cutoff at 0.42 * min(src_rate, dst_rate) keeps 0..3.4 kHz voice flat while
    # rejecting >6 kHz aliases by >55 dB before 12 kHz decimation.
    fc = 0.42 / ratio if ratio > 1.0 else 0.42
    lobes = 8
    radius = max(lobes, int(math.ceil(lobes * max(1.0, ratio))))
    two_pi = 2.0 * math.pi
    four_pi = 4.0 * math.pi

    def _sinc_kernel(delta: float) -> float:
        if abs(delta) >= radius:
            return 0.0
        # Normalized window coordinate u in [0, 1] across [-radius, +radius]
        u = (delta + radius) / (2.0 * radius)
        win = 0.42 - 0.5 * math.cos(two_pi * u) + 0.08 * math.cos(four_pi * u)
        if abs(delta) < 1e-12:
            return 2.0 * fc * win
        x = two_pi * fc * delta
        return (math.sin(x) / (math.pi * delta)) * win

    # Fast path for exact integer decimation/interpolation ratios (e.g. 48 kHz -> 12 kHz)
    if src_rate % dst_rate == 0:
        step = src_rate // dst_rate
        taps = [_sinc_kernel(float(k)) for k in range(-radius, radius + 1)]
        norm = sum(taps) or 1.0
        taps = [t / norm for t in taps]
        resampled = [0.0] * out_len
        for i in range(out_len):
            center = i * step
            lo = center - radius
            hi = center + radius
            acc = 0.0
            if lo >= 0 and hi < n_in:
                for k, w in enumerate(taps):
                    acc += mono[lo + k] * w
            else:
                for k, w in enumerate(taps):
                    idx = lo + k
                    if idx < 0:
                        idx = 0
                    elif idx >= n_in:
                        idx = n_in - 1
                    acc += mono[idx] * w
            resampled[i] = acc
        return resampled

    resampled = [0.0] * out_len
    for i in range(out_len):
        src = i * ratio
        k_min = int(math.floor(src)) - radius + 1
        k_max = int(math.floor(src)) + radius
        acc = 0.0
        w_sum = 0.0
        for k in range(k_min, k_max + 1):
            w = _sinc_kernel(src - k)
            if w == 0.0:
                continue
            idx = 0 if k < 0 else (n_in - 1 if k >= n_in else k)
            acc += mono[idx] * w
            w_sum += w
        resampled[i] = acc / w_sum if w_sum != 0.0 else 0.0
    return resampled


def load_wav_12k_mono(path: Path, *, target_peak_db: float | None = -3.0) -> list[int]:
    """Load an uncompressed PCM WAV file and resample cleanly to 12 kHz mono int16."""
    with wave.open(str(path), "rb") as wf:
        nch = wf.getnchannels()
        sampwidth = wf.getsampwidth()
        rate = wf.getframerate()
        nframes = wf.getnframes()
        raw = wf.readframes(nframes)

    if nch < 1 or rate <= 0:
        raise ValueError(f"{path}: invalid WAV header (channels={nch}, rate={rate})")

    mono: list[float] = []
    frame_bytes = nch * sampwidth
    for off in range(0, len(raw), frame_bytes):
        acc = 0.0
        for ch in range(nch):
            pos = off + ch * sampwidth
            if sampwidth == 1:
                acc += (raw[pos] - 128) / 128.0
            elif sampwidth == 2:
                val = struct.unpack_from("<h", raw, pos)[0]
                acc += val / 32768.0
            elif sampwidth == 3:
                b0, b1, b2 = raw[pos], raw[pos + 1], raw[pos + 2]
                v = b0 | (b1 << 8) | (b2 << 16)
                if v & 0x800000:
                    v -= 0x1000000
                acc += v / 8388608.0
            elif sampwidth == 4:
                val = struct.unpack_from("<i", raw, pos)[0]
                acc += val / 2147483648.0
            else:
                raise ValueError(f"{path}: unsupported sample width {sampwidth} bytes")
        mono.append(acc / nch)

    if not mono:
        return []

    if rate != DVS_SAMPLE_RATE:
        mono = resample_bandlimited(mono, rate, DVS_SAMPLE_RATE)

    if len(mono) > DVS_MAX_SAMPLES:
        raise ValueError(
            f"{path}: resampled clip is {len(mono)} samples ({len(mono) / DVS_SAMPLE_RATE:.2f}s), "
            f"exceeding stock 20.0s ({DVS_MAX_SAMPLES} sample) DVS limit"
        )

    if target_peak_db is not None:
        peak = max(abs(x) for x in mono)
        if peak > 0.0:
            target_lin = 10.0 ** (target_peak_db / 20.0)
            if peak > target_lin:
                gain = target_lin / peak
                mono = [x * gain for x in mono]

    return [max(-32768, min(32767, int(round(x * 32767.0)))) for x in mono]


def write_wav_12k_mono(path: Path, samples: list[int]) -> None:
    """Write signed 16-bit 12 kHz mono PCM samples to a standard WAV file."""
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(DVS_SAMPLE_RATE)
        wf.writeframes(
            b"".join(
                struct.pack("<h", max(-32768, min(32767, int(s)))) for s in samples
            )
        )


def parse_ds01_info(reply: str) -> Ds01Status:
    """Parse `DS01I<ready1><stat4><qfree2><txrx1><rb1>;`."""
    if not (reply.startswith("DS01I") and reply.endswith(";") and len(reply) == 15):
        raise ValueError(f"unexpected DS01I reply: {reply!r}")
    ready = reply[5] == "1"
    dsp_stat = int(reply[6:10], 16)
    qfree = int(reply[10:12], 16)
    tx_active = reply[12] != "0"
    rb_count = int(reply[13], 16)
    return Ds01Status(
        ready=ready,
        dsp_stat=dsp_stat,
        upload_mode=(dsp_stat >> 13) & 0x3,
        dvs_stage=(dsp_stat >> 10) & 0x7,
        ring_count=dsp_stat & 0x3FF,
        qfree=qfree,
        tx_active=tx_active,
        rb_count=rb_count,
    )


def format_ds01_write_cmd(seq: int, adpcm_bytes: bytes) -> str:
    """Build `DS01W<seq2><HEX><csum2>;` for 1..10 16-bit ADPCM words (2..20 bytes)."""
    if len(adpcm_bytes) == 0 or len(adpcm_bytes) % 2 != 0 or len(adpcm_bytes) > 20:
        raise ValueError(
            f"ADPCM chunk must be 2..20 even bytes, got {len(adpcm_bytes)}"
        )
    seq &= 0xFF
    csum = seq
    for b in adpcm_bytes:
        csum ^= b
    return f"DS01W{seq:02X}{adpcm_bytes.hex().upper()}{csum:02X};"


class Ds01Client:
    """High-level DS01 protocol client over any CatTransport."""

    def __init__(self, transport: CatTransport) -> None:
        self.transport = transport

    def probe(self, *, attempts: int = 10, poll_delay: float = 0.02) -> Ds01Status:
        """Query DS01I until the DSP cave signature (bit 15) is confirmed."""
        last: Ds01Status | None = None
        for _ in range(attempts):
            reply = self.transport.exchange("DS01I;")
            if reply == "?;":
                raise RuntimeError(
                    "radio returned ?; to DS01I — cat-dvs-upload MAIN patch is not installed"
                )
            st = parse_ds01_info(reply)
            last = st
            if st.ready:
                return st
            self.transport.sleep(poll_delay)
        raise RuntimeError(
            f"DSP cave signature not observed in DS01I (last={last!r}); "
            "verify DSP 02-05 cat-dvs-upload patch is flashed"
        )

    def status(self) -> Ds01Status:
        return parse_ds01_info(self.transport.exchange("DS01I;"))

    def erase(
        self, channel: int, *, timeout_polls: int = 200, poll_delay: float = 0.05
    ) -> None:
        if not 1 <= channel <= 5:
            raise ValueError(f"channel must be 1..5, got {channel}")
        reply = self.transport.exchange(f"DS01E{channel};")
        if reply != f"DS01E{channel};":
            raise RuntimeError(f"DS01E{channel} rejected: {reply!r}")
        # Wait for erase to enter & complete (stage returns to 0 and queue empty)
        self.transport.sleep(poll_delay)
        for _ in range(timeout_polls):
            st = self.status()
            if st.dvs_stage == 0 and st.qfree >= 95:
                return
            self.transport.sleep(poll_delay)
        raise TimeoutError(f"timed out waiting for CH{channel} erase to complete")

    def abort(self) -> None:
        reply = self.transport.exchange("DS01A;")
        if reply != "DS01A0;":
            raise RuntimeError(f"DS01A failed: {reply!r}")

    def upload_samples(
        self,
        channel: int,
        samples: list[int],
        *,
        mode: str = "processed",
        erase_first: bool = True,
        poll_delay: float = 0.015,
    ) -> bytes:
        """Encode and stream 12 kHz mono int16 samples into DVS channel 1..5.

        Returns the packed IMA-ADPCM bytes sent to the radio.
        """
        if not 1 <= channel <= 5:
            raise ValueError(f"channel must be 1..5, got {channel}")
        mode_code = {"processed": "P", "raw": "R"}.get(mode.lower())
        if mode_code is None:
            raise ValueError(f"mode must be 'processed' or 'raw', got {mode!r}")
        if not samples:
            raise ValueError("cannot upload an empty clip")
        if len(samples) > DVS_MAX_SAMPLES:
            raise ValueError(f"clip has {len(samples)} samples (max {DVS_MAX_SAMPLES})")

        self.probe()
        if erase_first:
            self.erase(channel, poll_delay=max(poll_delay, 0.02))

        adpcm = encode_ima_adpcm(samples)
        start_reply = self.transport.exchange(f"DS01S{channel}{mode_code};")
        if start_reply != f"DS01S{channel}{mode_code};":
            raise RuntimeError(f"DS01S{channel}{mode_code} rejected: {start_reply!r}")

        completed = False
        try:
            seq = 0
            chunk_bytes = DS01_WORDS_PER_CHUNK * 2
            for off in range(0, len(adpcm), chunk_bytes):
                chunk = adpcm[off : off + chunk_bytes]
                cmd = format_ds01_write_cmd(seq, chunk)
                for attempt in range(200):
                    reply = self.transport.exchange(cmd)
                    prefix = f"DS01W{seq:02X}"
                    if reply.startswith(prefix + "O") and reply.endswith(";"):
                        break
                    if reply.startswith(prefix + "B") and reply.endswith(";"):
                        self.transport.sleep(poll_delay)
                        continue
                    if reply == prefix + "E;" and attempt < 5:
                        self.transport.sleep(poll_delay)
                        continue
                    raise RuntimeError(f"DS01W failed at seq={seq:#04x}: {reply!r}")
                else:
                    raise TimeoutError(f"DS01W queue remained busy at seq={seq:#04x}")
                seq = (seq + 1) & 0xFF

            # Wait for MAIN->DSP queue and DSP PCM ring to drain before flushing NOR
            for _ in range(400):
                st = self.status()
                if st.ring_count == 0 and st.qfree >= 95:
                    break
                self.transport.sleep(poll_delay)
            else:
                raise TimeoutError(
                    "timed out waiting for DSP ring to drain before DS01F"
                )

            fin_reply = self.transport.exchange("DS01F;")
            if fin_reply != "DS01F0;":
                raise RuntimeError(f"DS01F failed: {fin_reply!r}")

            for _ in range(200):
                st = self.status()
                if st.dvs_stage == 0 and st.upload_mode == 0 and st.qfree >= 95:
                    completed = True
                    return adpcm
                self.transport.sleep(poll_delay)
            raise TimeoutError("timed out waiting for DVS NOR flush to complete")
        finally:
            if not completed:
                try:
                    self.abort()
                except Exception:
                    pass

    def readback_bytes(
        self,
        channel: int,
        offset: int,
        length: int,
        *,
        poll_delay: float = 0.01,
    ) -> bytes:
        """Read `length` bytes (rounded up to 16 B) from DVS channel 1..5."""
        if not 1 <= channel <= 5:
            raise ValueError(f"channel must be 1..5, got {channel}")
        if offset < 0 or offset % 2 != 0 or offset + length > DVS_CHANNEL_BYTES:
            raise ValueError(
                f"invalid readback range offset={offset:#x} length={length:#x}"
            )
        out = bytearray()
        cur = offset
        end = offset + length
        while cur < end:
            req = f"DS01R{channel}{cur:06X};"
            r = self.transport.exchange(req)
            if r != req:
                raise RuntimeError(f"{req} rejected: {r!r}")
            for _ in range(200):
                self.transport.sleep(poll_delay)
                g = self.transport.exchange("DS01G;")
                if g == "DS01GB;":
                    continue
                if g.startswith("DS01G") and g.endswith(";") and len(g) == 38:
                    out.extend(bytes.fromhex(g[5:37]))
                    break
                raise RuntimeError(f"unexpected DS01G reply: {g!r}")
            else:
                raise TimeoutError(f"timed out waiting for DS01G at {cur:#08x}")
            cur += 16
        return bytes(out[:length])

    def download_samples(
        self,
        channel: int,
        *,
        max_bytes: int = DVS_MAX_READBACK_BYTES,
        poll_delay: float = 0.01,
    ) -> tuple[list[int], bytes]:
        """Read back a DVS channel until the first 0xFFFF terminator halfword."""
        self.probe(poll_delay=poll_delay)
        samples: list[int] = []
        raw_bytes = bytearray()
        off = 0
        while off < max_bytes:
            chunk = self.readback_bytes(channel, off, 16, poll_delay=poll_delay)
            done = False
            for pos in range(0, 16, 2):
                hw_u = struct.unpack_from("<H", chunk, pos)[0]
                if hw_u == 0xFFFF:
                    done = True
                    break
                raw_bytes.extend(chunk[pos : pos + 2])
                samples.append(struct.unpack_from("<h", chunk, pos)[0])
            if done:
                break
            off += 16
        return samples, bytes(raw_bytes)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="FT-891 USB CAT DVS voice-memory upload & readback (DS01)"
    )
    parser.add_argument(
        "--port", required=True, help="CAT serial port (e.g. /dev/cu.SLAB_USBtoUART)"
    )
    parser.add_argument(
        "--baud", type=int, default=38400, help="CAT baud rate (default: 38400)"
    )
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("probe", help="Check DS01 MAIN + DSP cave status")

    p_erase = sub.add_parser("erase", help="Erase a DVS channel (1-5)")
    p_erase.add_argument("--channel", type=int, choices=range(1, 6), required=True)

    p_up = sub.add_parser("upload", help="Upload a WAV clip to a DVS channel (1-5)")
    p_up.add_argument(
        "wav", type=Path, help="Input PCM WAV file (auto-resampled to 12 kHz mono)"
    )
    p_up.add_argument("--channel", type=int, choices=range(1, 6), required=True)
    p_up.add_argument(
        "--mode",
        choices=("processed", "raw"),
        default="processed",
        help="processed = stock PROC+EQ+Passband (default); raw = bit-exact bypass",
    )
    p_up.add_argument(
        "--no-erase",
        action="store_true",
        help="Skip DS01E erase (channel must already be empty)",
    )
    p_up.add_argument(
        "--no-normalize",
        action="store_true",
        help="Disable -3 dBFS peak headroom limiter",
    )
    p_up.add_argument(
        "--verify",
        action="store_true",
        help="Read back NOR flash and report/verify SHA-256",
    )

    p_dl = sub.add_parser(
        "download", help="Read back a DVS channel (1-5) to a 12 kHz WAV file"
    )
    p_dl.add_argument("wav", type=Path, help="Output 12 kHz mono 16-bit WAV file")
    p_dl.add_argument("--channel", type=int, choices=range(1, 6), required=True)
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    transport = SerialCatTransport(args.port, baud=args.baud)
    try:
        client = Ds01Client(transport)
        if args.cmd == "probe":
            st = client.probe()
            print(
                f"DS01 ready: dsp_stat=0x{st.dsp_stat:04X} stage={st.dvs_stage} "
                f"mode={st.upload_mode} ring={st.ring_count} qfree={st.qfree}"
            )
            return 0
        if args.cmd == "erase":
            client.probe()
            client.erase(args.channel)
            print(f"CH{args.channel} erased.")
            return 0
        if args.cmd == "upload":
            samples = load_wav_12k_mono(
                args.wav, target_peak_db=None if args.no_normalize else -3.0
            )
            adpcm = client.upload_samples(
                args.channel,
                samples,
                mode=args.mode,
                erase_first=not args.no_erase,
            )
            print(
                f"Uploaded {len(samples)} samples ({len(samples) / DVS_SAMPLE_RATE:.2f}s) "
                f"to CH{args.channel} in {args.mode} mode."
            )
            if args.verify:
                rb_samples, rb_raw = client.download_samples(args.channel)
                digest = hashlib.sha256(rb_raw).hexdigest()
                print(
                    f"Readback CH{args.channel}: {len(rb_samples)} samples, sha256={digest}"
                )
                if args.mode == "raw":
                    expected = apply_stock_dvs_sentinel(decode_ima_adpcm(adpcm))
                    if rb_samples != expected:
                        print(
                            f"VERIFY MISMATCH: readback {len(rb_samples)} vs expected {len(expected)} samples",
                            file=sys.stderr,
                        )
                        return 2
                    print("Raw mode bit-exact verification PASSED.")
            return 0
        if args.cmd == "download":
            samples, raw = client.download_samples(args.channel)
            write_wav_12k_mono(args.wav, samples)
            digest = hashlib.sha256(raw).hexdigest()
            print(
                f"Downloaded CH{args.channel}: {len(samples)} samples "
                f"({len(samples) / DVS_SAMPLE_RATE:.2f}s) -> {args.wav} (sha256={digest})"
            )
            return 0
        return 1
    finally:
        transport.close()


if __name__ == "__main__":
    raise SystemExit(main())
