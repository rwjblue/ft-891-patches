"""MAIN-only, CPU-backed relay tests. No serial interface or hardware loader."""

import ctypes as c
import hashlib
import itertools
import json
import os
import random
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from tools.acceptance import (
    EmbeddedMainStack,
    ReportedMainStack,
    _apply_region_checked,
    get_active_session,
    patch_regions,
    read_upstream_patch,
)
from tools.bench_kit import _validate_stack
from tools.patchbuild import build_patch

HERE = Path(__file__).resolve().parent
# Historical inputs are raw files, not the current contents of the same URLs.
ARCHIVE = {
    "key-bus": "a2835f34e5a8e35e44fe95a21e16d8955b5ce9955da316858a47cead4e3602f6",
    "menu-favorites": "8b090ed69976956dc634068aa0728ff8d0b15e383176c5849ce05b22822d6dff",
    "idle-multi": "5e7769b3221f543052f593abd91840af188fb36dd477c065def1c2004c151632",
    "dual-tx-meter": "b2491b803a1636cd72db757fc6860ee97c1d9fe76c15c78e83680c6afdbe7164",
    "band-filters": "ba90458a75b6f377815e90c12e6038431c5a243ab106663884dc663ca963e53f",
    "softkey-pages": "7e9b167fc18bc4ff858590c82f69c3685487a8de03173767ca1a723af88d3f10",
    "data-wide-default": "cc31a1bc1333764c45a2356549e58912b9266f42e7fec732473e905b5bef639d",
}
INSTALLED = "c6c66ad1516b13a9b504e0d85d30119ba56be286199a485317e0a5217970c7f5"
INSTALLED_RELAY = "89cc520c62fd40e532e414fb3fa1b65d2fdeadaae611ba3b25c92f9a68044e07"
STOCK_RELAY = "6989b88b3053e345e7113c0abbada82c03d3e572c0d182a9f1e5eb7b61639153"
SYNTHETIC = random.Random(215).randbytes(0x60000)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def archived_pair(stock, archive, upstream, relay):
    """Rebuild both variants from pristine inputs. Never apply to a patched base."""
    docs = {}
    for name, expected in ARCHIVE.items():
        raw = (archive / f"{name}.patch.json").read_bytes()
        if digest(raw) != expected:
            raise ValueError(f"archived {name} SHA-256 mismatch")
        docs[name] = json.loads(raw)
    for name in ("ft891_voltmeter", "ft891_bandupdown"):
        docs[name] = json.loads(read_upstream_patch(upstream / f"{name}.patch.json"))
    docs["panel-relay"] = relay
    _validate_stack(docs)
    buf = bytearray(stock["main"])
    used = bytearray(len(buf))
    for name, doc in docs.items():
        if name == "panel-relay":
            original = bytes(buf)
            if digest(original) != INSTALLED:
                raise ValueError("not the installed MAIN")
        for region in patch_regions(doc, stock, name)["main"]:
            _apply_region_checked(buf, used, region, board="main", owner=name)
    if digest(buf) != INSTALLED_RELAY:
        raise ValueError("not the reviewed MAIN candidate")
    return original, bytes(buf)


class Metrics(c.Structure):
    _fields_ = [
        (name, c.c_uint)
        for name in (
            "power scheduler interrupts min_sp host_queue panel_queue "
            "errors error_sp overruns poll_gap release_wait "
            "kicks wdt_gap wdt_faults ms pc loops "
            "to_host to_panel p17_seen p16 p16_changed pending_at_tail"
        ).split()
    ]


def driver(core, _tmp):
    optional_headers = tuple(
        src
        for src in ("c674x.h", "c674x_aot.h", "ft891_dsp_board.h")
        if (core / src).is_file()
    )
    optional_sources = tuple(
        src
        for src in ("c674x.c", "c674x_aot.c", "ft891_dsp_board.c")
        if (core / src).is_file()
    )
    sources = (
        *(
            core / src
            for src in (
                "h8sx.h",
                "fram.h",
                "dsp_mock.h",
                *optional_headers,
                "ft891_board.h",
                "ft891_api.h",
            )
        ),
        *(
            core / src
            for src in (
                "h8sx.c",
                "fram.c",
                "dsp_mock.c",
                *optional_sources,
                "ft891_board.c",
                "ft891_api.c",
            )
        ),
        core.parent / "tests" / "panel_bridge_timing.c",
        HERE / "wire.c",
    )
    h = hashlib.sha256()
    for path in sources:
        h.update(path.name.encode("ascii"))
        h.update(b"\0")
        h.update(path.read_bytes())
    h.update(os.environ.get("CC", "cc").encode("ascii"))
    cache_dir = Path(tempfile.gettempdir()) / "ft891-sim-cache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    library = cache_dir / f"panel-relay-{h.hexdigest()[:16]}.so"
    if not library.exists():
        tmp_out = cache_dir / f"panel-relay-{h.hexdigest()[:16]}.{os.getpid()}.so"
        cmd = [
            os.environ.get("CC", "cc"),
            "-std=c99",
            "-O3",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-fPIC",
            "-shared",
            f"-I{core}",
            f"-I{core.parent / 'tests'}",
            *(
                core / src
                for src in (
                    "h8sx.c",
                    "fram.c",
                    "dsp_mock.c",
                    *optional_sources,
                    "ft891_api.c",
                )
            ),
            HERE / "wire.c",
            "-o",
            tmp_out,
        ]
        if sys.platform.startswith("linux") and "c674x_aot.c" in optional_sources:
            cmd.append("-ldl")
        subprocess.run(cmd, check=True)
        tmp_out.replace(library)
    lib = c.CDLL(str(library))
    lib.bridge_boot.argtypes = [c.c_char_p, c.c_char_p, c.c_size_t]
    lib.restart.argtypes = [c.c_int, c.c_uint, c.c_uint]
    lib.restart.restype = None
    lib.wire.argtypes = [c.c_char_p, c.c_uint, c.c_char_p, c.c_int] + [c.c_uint] * 4
    lib.hold.argtypes = [c.c_uint, c.c_int]
    lib.set_p17.argtypes = [c.c_int]
    lib.set_p17.restype = None
    lib.summary.restype = Metrics
    return lib


def be(n):
    return struct.pack(">I", n)


def checked(frame, header, size):
    if (
        len(frame) != len(header) + size + 1
        or not frame.startswith(header)
        or sum(frame) % 256
    ):
        raise ValueError("bad frame")
    return frame[len(header) : -1]


def check_map(frame):
    blocks = checked(frame, b"\x36\x00\x71\x0e", 112)
    start = 0
    for i, (first, last) in enumerate(struct.iter_unpack(">II", blocks)):
        size = 4096 if i < 8 else 32768 if i == 8 else 65536
        if (first, last) != (start, start + size - 1):
            raise ValueError("wrong map bounds")
        start += size


def check_total(frame, image):
    if checked(frame, b"\x5b\x04", 4) != be(sum(image) + 0x1FE0000):
        raise ValueError("wrong total")


def compare(frame, expected):
    if checked(frame, b"\x52" + be(len(expected)), len(expected)) != expected:
        raise ValueError("readback mismatch")


class PanelRelay(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        session = get_active_session()
        # The acceptance runner selects the companion checkout before import.
        from sim.tests import verify_panel_bridge as bridge

        work = tempfile.TemporaryDirectory()
        cls.addClassCleanup(work.cleanup)
        tmp = Path(work.name)
        cls.lib = driver(session.radiosim.SIM_CORE_DIR, tmp)
        cls.peer = bridge.silent_peer()
        cls.geometry = bridge.synthetic_map()
        cls.packet = staticmethod(bridge.packet)
        cls.panel = session.stock_panel
        base = session.stock_main
        source = tmp / "main.bin"
        source.write_bytes(base)
        out = build_patch(
            HERE / "patch.toml", tmp / "relay.json", images=[source], stackable=True
        )
        relay = json.loads(out.read_bytes())
        stock = {"main": base, "panel": cls.panel}
        targets = patch_regions(relay, stock, "panel-relay")
        if targets.keys() != {"main"} or any(not r.expect for r in targets["main"]):
            raise ValueError("expected guarded MAIN regions only")
        cls.pairs = {}
        for name, local, upstream in (
            ("stock", (), ()),
            ("current", ReportedMainStack.patches, ReportedMainStack.upstream_patches),
            (
                "same-label",
                EmbeddedMainStack.patches,
                EmbeddedMainStack.upstream_patches,
            ),
        ):
            control, panel = session.build_stack(local, upstream)
            candidate, after = session.build_stack((*local, "panel-relay"), upstream)
            if after != panel:
                raise ValueError("relay changed PANEL")
            if name == "same-label":
                # Deliberately identical historical labels on different bytes.
                # Negative control, NOT a browser build or installation record.
                control = EmbeddedMainStack.fill_slots(control)
                candidate = EmbeddedMainStack.fill_slots(candidate)
            # Discard both meters' PANEL outputs. Normal boot uses stock PANEL.
            cls.pairs[name] = control, candidate
        if archive := os.environ.get("FT891_RELAY_ARCHIVE"):
            cls.pairs["installed"] = archived_pair(
                stock, Path(archive), session.flash_patches_dir, relay
            )
        cls.regions = targets["main"]

    def test_scope_and_normal_boot(self):
        self.assertEqual(digest(self.pairs["stock"][1]), STOCK_RELAY)
        self.assertEqual(
            [(r.address, len(r.data)) for r in self.regions],
            [(0x26330, 4), (0x48000, 258)],
        )
        self.assertEqual(
            [digest(r.data) for r in self.regions],
            [
                "ba9be272abb9ce8208653909467a39b0ce3b8c21159eeb3bb74a4226093d7af1",
                "13f34efba6dc084b6b441ca01e0666b63662700f66990f7f5ea3716f92c86af6",
            ],
        )
        for name, (before, after) in self.pairs.items():
            with self.subTest(base=name):
                expected = bytearray(before)
                for r in self.regions:
                    span = slice(r.address, r.address + len(r.data))
                    self.assertEqual(expected[span], r.expect)
                    expected[span] = r.data
                self.assertEqual(after, bytes(expected))
                for image in (before, after):
                    with get_active_session().radiosim.RadioSim(
                        image, self.panel
                    ) as sim:
                        sim.step_ms(7000)
                        self.assertFalse(sim.read_main_ram(0xFF204C) & 2)
                        self.assertGreater(sim.status().lcd_write_count, 0)
                        self.assertEqual(sim.cat("ID;"), "ID0650;")
                        if name == "same-label":
                            self.assertEqual(sim.cat("VS;"), EmbeddedMainStack.vs_reply)

    def boot(self, image, patched=True):
        self.assertEqual(self.lib.bridge_boot(image, self.peer, len(self.peer)), 0)
        self.lib.restart(patched, 36, 215)

    def send(
        self, data, host=False, *, spacing=160, jitter=0, lead=0, fault=0, partial=False
    ):
        dst = c.create_string_buffer(len(data))
        n = self.lib.wire(
            data, len(data), dst, host, 176 if host else spacing, jitter, lead, fault
        )
        self.assertGreaterEqual(n, 0, hex(self.lib.summary().pc))
        if not partial:
            self.assertEqual(n, len(data))
        self.assertEqual(dst.raw[:n], data[:n])
        return dst.raw[:n]

    def healthy(self):
        s = self.lib.summary()
        self.assertEqual(s.errors + s.overruns + s.wdt_faults, 0)
        self.assertEqual(s.interrupts, s.ms)
        self.assertGreater(min(s.loops, s.power, s.scheduler, s.kicks), s.ms)
        self.assertLessEqual(s.wdt_gap, 2)
        self.assertLess(s.poll_gap, 152)
        self.assertGreaterEqual(s.min_sp, 0xFFBDE6)
        return s

    def inquiry(self, client):
        # Synthetic successful prefixes only. Model the two positions of the
        # 100 ms sync pause, not the USB stack or an actual host executable.
        replies = {
            0x00: b"\x00",
            0x55: b"\xe6",
            0x20: self.packet(b"\x30\x0f\x01\x0d4C03R5F61653R"),
            0x27: self.packet(b"\x37\x02\x00\x80"),
            0x25: self.packet(b"\x35\x09\x01" + be(0) + be(0x5FFFF)),
            0x26: self.geometry,
        }
        count = {"vendor": 4, "upstream": 4, "short": 5, "map": 6}[client]
        seen = []
        for i, (command, reply) in enumerate(list(replies.items())[:count]):
            self.lib.set_p17(i % 2)
            if command == 0x55 and client != "vendor":
                self.assertEqual(self.lib.hold(30720, 0), 0)
            if command >= 0x20:
                self.assertEqual(self.lib.hold(3072, 0), 0)
            self.send(bytes([command]), True)
            seen.append(self.send(reply, spacing=174))
            if command == 0x55 and client == "vendor":
                self.assertEqual(self.lib.hold(30720, 0), 0)
        self.assertEqual(self.lib.hold(3072, 0), 0)
        s = self.healthy()
        self.assertEqual((s.to_panel, s.to_host), (count, sum(map(len, seen))))
        self.assertEqual(s.p17_seen, 3)
        self.assertFalse(s.p16_changed)
        if client == "map":
            check_map(seen[-1])
            self.assertEqual(s.pending_at_tail, 2)
        return seen, s.p16, s.ms

    def test_preselection_collision(self):
        # Each checkpoint is taken seven simulated seconds after reset.
        # No banner at boot or on late join. Neither the inquiry transcript
        # nor the observed flow-control register state identifies the loop.
        for name, pair in self.pairs.items():
            controls = {}
            for patched, image in enumerate(pair):
                self.boot(image, patched)
                for client in ("vendor", "upstream", "short", "map"):
                    with self.subTest(base=name, patched=patched, client=client):
                        self.lib.restart(patched, 36, 215)
                        self.lib.set_p17(1)
                        self.assertEqual(self.lib.hold(30720, 0), 0)
                        s = self.lib.summary()
                        self.assertEqual((s.to_host, s.to_panel), (0, 0))
                        observation = self.inquiry(client)
                        if not patched:
                            controls[client] = observation
                        else:
                            self.assertEqual(observation, controls[client])

                # Same cadence, separate transport-only experiment. No loader
                # command: the passing map does not predict a long response.
                self.lib.restart(patched, 36, 215)
                reply = self.packet(b"\x52" + be(1024) + SYNTHETIC[:1024])
                got = self.send(reply, spacing=174, partial=True)
                if patched:
                    compare(got, SYNTHETIC[:1024])
                    self.healthy()
                else:
                    self.assertEqual(len(got), 262)
                    self.assertEqual(self.lib.summary().errors, 1)

    def test_fast_map_exposes_buffering_only_on_both_links(self):
        # Count completed inputs minus output starts at the last arrival.
        # Only the simulator or a synchronized two-link capture sees both.
        self.boot(self.pairs["stock"][1])
        self.send(b"\x26", True)
        check_map(self.send(self.geometry, spacing=160))
        self.assertEqual(self.healthy().pending_at_tail, 11)

    def test_map_has_no_boot_binding(self):
        # An old prefix retained by a host plus a new suffix can pass every
        # map check, even with different MAINs on either side of the reset.
        stock, relay = self.pairs["stock"]
        self.boot(relay)
        self.send(b"\x26", True)
        prefix = self.send(self.geometry[:32])
        self.boot(stock, False)
        self.send(b"\x26", True)
        fresh = self.send(self.geometry, spacing=174)
        check_map(prefix + fresh[len(prefix) :])
        for bad in (
            fresh[1:],
            fresh[:32] + fresh[33:],
            fresh[:32] + fresh[31:],
            fresh[:32] + bytes([fresh[32] ^ 1]) + fresh[33:],
            prefix + fresh,
        ):
            self.lib.restart(0, 36, 215)
            with self.assertRaises(ValueError):
                check_map(self.send(bad, spacing=174))

    def test_timing_controls(self):
        for name, pair in self.pairs.items():
            for patched, image in enumerate(pair):
                self.boot(image, patched)
                for lead, size in itertools.product((0, 16, 32), (18, 32, 117, 1030)):
                    with self.subTest(base=name, patched=patched, lead=lead, size=size):
                        self.lib.restart(patched, 36, 215)
                        data = self.geometry if size == 117 else SYNTHETIC[:size]
                        sent = self.send(data, lead=lead, partial=True)
                        want = size if patched else min(size, 32 + lead // 16)
                        self.assertEqual(len(sent), want)
                        s = self.lib.summary()
                        self.assertEqual(s.errors, int(want < size))
                        self.assertEqual(bool(s.overruns), want < size)

    def test_wrap_and_jitter(self):
        for name, (_, image) in self.pairs.items():
            self.boot(image)
            settings = itertools.product((36, 9, 3), (152, 160, 174, 176), (0, 16, 32))
            for i, (speed, spacing, lead) in enumerate(settings):
                with self.subTest(base=name, speed=speed, spacing=spacing, lead=lead):
                    self.lib.restart(1, speed, 215 + i)
                    for _ in range(3):
                        for data, host in (
                            (self.geometry, False),
                            (SYNTHETIC[:134], True),
                            (b"\x06", False),
                            (SYNTHETIC[:1030], False),
                        ):
                            self.send(data, host, spacing=spacing, jitter=6, lead=lead)
                    self.healthy()

    def test_terminal_errors_and_power(self):
        for name, pair in self.pairs.items():
            for patched, image in enumerate(pair):
                self.boot(image, patched)
                self.assertEqual(self.lib.hold(30720, 0), 0)
                self.assertEqual(self.lib.hold(614400, 1), 0)
                self.assertEqual(self.lib.hold(307200, 0), 0)
                s = self.lib.summary()
                self.assertGreater(s.release_wait, 0)
                self.assertGreaterEqual(s.min_sp, 0xFFBDDE)
                self.assertEqual(s.wdt_faults, 0)
            for host, fault in itertools.product((False, True), (1, 2, 8, 16, 32)):
                with self.subTest(base=name, host=host, fault=fault):
                    self.lib.restart(1, 36, 215)
                    prefix = self.send(
                        SYNTHETIC[:1030], host, fault=fault, partial=True
                    )
                    # A blocked transmitter sends nothing. For all injected
                    # receive faults, not even the fifth byte may get out.
                    self.assertLessEqual(len(prefix), 0 if fault == 1 else 4)
                    s = self.lib.summary()
                    self.assertEqual((s.errors, s.error_sp), (1, 0xFFBFFC))
                    queued = s.host_queue if host else s.panel_queue
                    self.assertEqual(queued == 255, fault == 1)
                    self.assertEqual(bool(s.overruns), fault == 2)
                    self.assertEqual(self.send(b"\x06", not host, partial=True), b"")
                    self.assertEqual(self.lib.hold(30720, 0), 0)
                    later = self.lib.summary()
                    self.assertGreater(later.power, s.power)
                    self.assertGreater(later.kicks, s.kicks)
                    self.assertEqual((later.errors, later.wdt_faults), (1, 0))

    def test_not_a_verifier(self):
        # The bridge transports bad input too. Only the host can reject it.
        self.boot(self.pairs["stock"][1])
        for bad in (
            self.geometry[:32],
            self.geometry[:-1],
            self.packet(self.geometry[:4] + be(1) + self.geometry[8:-1]),
        ):
            with self.assertRaises(ValueError):
                check_map(self.send(bad))
        data = SYNTHETIC[:128]
        with self.assertRaisesRegex(ValueError, "wrong total"):
            check_total(self.send(self.packet(b"\x5b\x04" + be(sum(data)))), data)
        good = self.packet(b"\x52" + be(128) + data)
        for bad in (
            good[:-1],
            good[:-1] + bytes([good[-1] ^ 1]),
            self.packet(b"\x52" + be(127) + data),
            self.packet(b"\x52" + be(128) + data[::-1]),
        ):
            with self.assertRaises(ValueError):
                compare(self.send(bad), data)
        self.healthy()

    def test_protocol(self):
        # Short CI run by default. Full runs never reset at block boundaries.
        full = os.environ.get("FT891_RELAY_FULL") == "1"
        data = SYNTHETIC if full else SYNTHETIC[:2048]
        for name, (_, image) in self.pairs.items():
            self.boot(image)
            for size in (1024, 128, 16):
                with self.subTest(base=name, size=size):
                    self.lib.restart(1, 9, 215)
                    self.exchange(data, size)
                    s = self.healthy()
                    if full:
                        print(
                            f"{name}: {len(data) // 128} writes, {len(data) // size} x {size} verified, peak sampled queue {s.panel_queue}, min SP {s.min_sp:#x}, {s.interrupts} IRQs",
                            flush=True,
                        )

    def exchange(self, image, size):
        # Synthetic sink, not a model of boot state entry, erase or support.
        def transfer(frame, host=False):
            return self.send(frame, host, jitter=4 if size < 1024 else 0)

        transfer(b"\x26", True)
        check_map(transfer(self.geometry))
        stored = bytearray()
        for addr in range(0, len(image), 128):
            msg = self.packet(b"\x50" + be(addr) + image[addr : addr + 128])
            stored += checked(transfer(msg, True), b"\x50" + be(len(stored)), 128)
            transfer(b"\x06")
        transfer(self.packet(b"\x50" + be(0xFFFFFFFF)), True)
        transfer(b"\x06")
        transfer(b"\x4b", True)
        total = self.packet(b"\x5b\x04" + be(sum(stored) + 0x1FE0000))
        check_total(transfer(total), image)
        matched = 0
        while matched < len(image):
            req = self.packet(b"\x52\x09\x01" + be(matched) + be(size))
            addr, count = struct.unpack(
                ">II", checked(transfer(req, True), b"\x52\x09\x01", 8)
            )
            self.assertEqual((addr, count), (matched, size))
            reply = self.packet(b"\x52" + be(count) + stored[addr : addr + count])
            compare(transfer(reply), image[matched : matched + size])
            matched += count
        self.assertEqual(matched, len(image))
