"""MODS navigation with real tools and simulation-only fixtures."""

import json
import tempfile
from dataclasses import replace
from pathlib import Path

from tools.acceptance import UPSTREAM_RECOMMENDED, RadioTestCase
from tools.patchbuild import Action, Place, Ptr, binutils_dir, link_target, read_spec

FIXTURES = Path(__file__).parents[2] / "tests/fixtures/fk-v1"
VECTORS = json.loads((FIXTURES / "vectors.json").read_text())
BASE = ("key-bus", "lifecycle-bus", "function-pages")
PAGE = 0xFF8CF1
STATE = 0xFF9050
GRID = 0xFF2A19
PROBE = 0xFF9054  # Test-only selected ID and call counter


def with_tools_images(session, patches, slots, action=None):
    main, panel = session.build_stack(patches)
    image = bytearray(main)
    root = Path(__file__).resolve().parent
    target = read_spec(root / "patch.toml").targets["main"]
    fixture = replace(
        target,
        places=(Place(0x49A00, ("probe.s",), (), "erased", None),),
        hooks=(),
        ptrs=tuple(Ptr(0x49000 + slot * 4, name, "erased") for slot, name in slots),
        symbols={"probe_selected": PROBE, "probe_calls": PROBE + 1},
    )
    with tempfile.TemporaryDirectory() as tmp:
        regions = link_target(
            fixture, root, binutils_dir(), None, Path(tmp) / "fixture"
        )
        if action:
            regions.append(action.descriptor(fixture.ptrs))
        for region in regions:
            span = slice(region.address, region.address + len(region.data))
            if image[span] != b"\xff" * len(region.data):
                raise ValueError("tool fixture collision")
            image[span] = region.data
    return bytes(image), panel


def with_tools(session, patches, slots, action=None):
    main, panel = with_tools_images(session, patches, slots, action)
    return session.snapshot_images(main, panel)[0]


HYBRID_BASE = 0x5BA0
RECORDS = 0x5BB4
PROBE_ACTION = Action("tool", "TEST", "QTUNE", True, 0xFE, "_qtune")
BANK_INFO = {
    1: ("SSB", 0),
    2: ("P2 ", 12),
    "SSB": ("SSB", 0),
    "CW": ("CW ", 3),
    "DATA": ("DAT", 6),
    "FM": ("FM ", 9),
    "P2": ("P2 ", 12),
}


class Assignments:
    def watch_rx(self, ms):
        for _ in range(ms):
            self.advance(1)
            self.assert_ram(0xFF9034, b"\0")  # TX Bus request and lock
            self.assertEqual(self.ram(0xFF2019)[0] & 2, 0)  # CW carrier
            self.assertEqual(self.ram(0xFF2018)[0] & 0x4F, 0)  # MOX/REQ/VOX
            self.assertEqual(self.ram(0xFF201C)[0] & 0x80, 0)  # TXW
            self.assert_ram(0xFF23FC, b"\0")
            self.assertFalse(self.sim.main_io_shadow(0xFFFBA4) & 4)
            self.assert_ram(0xFF9092, b"\0")  # no sweep arm, even before TX

    def exchange(self, request, reply):
        self.sim.cat_write(request)
        self.watch_rx(80)
        self.assertEqual(self.sim.cat_read(), reply.encode(), request)

    def assert_actions(self, dest, rows):
        for i, (value, flag) in enumerate(rows):
            prefix = f"FK01A,{dest},{i:03}"
            self.exchange(prefix + ";", f"{prefix},{value},{flag},{i + 1:03};")
            probe = f"FK01Q,{dest},{value}"
            self.exchange(probe + ";", f"{probe},{flag};")
        end = f"FK01A,{dest},{len(rows):03}"
        self.exchange(end + ";", end + ",END;")
        self.exchange(f"FK01A,{dest},{len(rows) + 1:03};", "FK01E,CURSOR;")

    def inert(self, key, ms=100):
        self.sim.key_down(key)
        self.watch_rx(ms)
        self.sim.key_up(key)
        self.watch_rx(260)

    def bind_mod(self, bank, letter, code):
        tag, base = BANK_INFO[bank]
        slot = base + "ABC".index(letter)
        before = bytearray(self.sim.fram_bytes())
        live = self.ram(0xFF8CEE, 3)
        writes = self.sim.status().fram_write_count
        self.inert(letter, 1400)
        expected = f"MODS {tag} {letter} " + ("SAVED" if code else "DENY ")
        self.assertEqual(self.panel_ram(GRID + 3, 16), expected.encode())
        offset = RECORDS + 4 * slot
        if code:
            if before[HYBRID_BASE] != ord("H"):
                page = 1 if base == 12 else 0
                before[HYBRID_BASE : HYBRID_BASE + 20] = (
                    bytes([ord("H"), page])
                    + bytes((10, 9, 16, 30, 31, 32, 6, 12, 9, 39, 36, 37, 4, 13, 7))
                    + b"\xff\xff\xff"
                )
                before[RECORDS + 4 * 14 : RECORDS + 4 * 15] = bytes(
                    [ord("M"), 14, 0xA0, 0xA0 ^ 255]
                )
                before[0x16E:0x171] = live
            before[offset : offset + 4] = bytes([ord("M"), slot, code, code ^ 255])
        else:
            self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), bytes(before))

    def prompt(self):
        self.inert("CLAR")
        self.assertEqual(self.panel_ram(GRID + 3, 16), b"BIND MODS: A B C")


class InertShortcut(Assignments, RadioTestCase):
    patches = (*BASE, "softkey-pages")

    @classmethod
    def stack_images(cls, session):
        return with_tools_images(
            session, cls.patches, [(0, "_sweep"), (5, "_qtune")], PROBE_ACTION
        )

    def test_sparse_page_and_one_press_only(self):
        self.highlight_mod(b"QTUNE")
        for key in ("A", "F", "CLAR", "MULTI"):
            self.prompt()
            self.inert(key)
            self.assert_ram(STATE, bytes([1, 1, 2]))
        self.prompt()
        self.bind_mod(1, "A", 0xA0)
        self.bind_mod(1, "C", 0xFE)
        self.turn_multi(1)
        self.bind_mod(1, "C", None)  # Legacy entry without metadata.
        self.turn_multi(1)
        self.long_hold("F")
        self.assert_softkey(0, "MODS", board="panel")
        self.assert_softkey(2, "QTUNE", board="panel")
        writes = self.sim.status().fram_write_count
        self.inert("A", 1700)
        self.assert_ram(STATE, bytes([1, 1, 2]))
        self.assert_ram(PROBE, bytes(2))
        self.long_hold("F")
        self.press("C", settle_ms=130)
        self.assert_ram(PROBE, bytes([2, 1]))
        self.watch_rx(2200)
        self.release("C")
        self.assert_ram(PROBE, bytes([2, 1]))
        self.assertEqual(self.sim.status().fram_write_count, writes)

    def test_missing_revoked_returning_and_reordered(self):
        self.highlight_mod(b"QTUNE")
        self.bind_mod(1, "B", 0xFE)
        self.long_hold("F")
        saved = self.sim.fram_bytes()
        for stack in (
            self._session.boot_snapshot(("key-bus", "softkey-pages"))[0],
            self._session.boot_snapshot(self.patches)[0],
            with_tools(self._session, self.patches, [(5, "_sweep")]),
            with_tools(
                self._session,
                self.patches,
                [(5, "_qtune")],
                replace(PROBE_ACTION, assignable=False),
            ),
        ):
            self.restore_baseline(stack)
            self.sim.load_fram(saved)
            self.power_cycle()
            self.assert_softkey(1, "N/A", board="panel")
            writes = self.sim.status().fram_write_count
            self.inert("B", 1300)
            self.assertEqual(self.sim.status().fram_write_count, writes)
            self.assert_ram(PROBE, bytes(2))
            self.assertFalse(self.ram(0xFF202B)[0] & 2)  # no stock scope
            self.assert_fram(RECORDS, saved[RECORDS : RECORDS + 60])
        self.restore_baseline(
            with_tools(
                self._session,
                self.patches,
                [(1, "_qtune"), (4, "_sweep")],
                replace(PROBE_ACTION, label="NEW"),
            )
        )
        self.sim.load_fram(saved)
        self.power_cycle()
        self.assert_softkey(1, "NEW", board="panel")
        self.assert_ram(PROBE, bytes(2))
        self.inert("B")
        self.assert_ram(PROBE, bytes([2, 1]))

    def test_interrupted_binding_and_loss_of_grid_never_leak_the_hold(self):
        self.highlight_mod(b"QTUNE")
        before = self.sim.fram_bytes()
        self.press("C")
        self.turn_multi(1)
        self.watch_rx(1300)
        self.release("C")
        self.assert_ram(STATE, bytes([1, 1, 2]))
        self.prompt()
        self.press("A")
        self.ptt(True)
        self.assertFalse(self.in_flist())
        self.ptt(False)
        self.watch_rx(1300)
        self.release("A")
        self.assert_on_operating_screen()
        self.assert_ram(PROBE, bytes(2))
        self.assertEqual(self.sim.fram_bytes(), before)


class EmptyPages(RadioTestCase):
    patches = BASE

    def test_no_entries_is_stock(self):
        def walk():
            for _ in range(4):
                self.tap("F")
                yield self.lcd(), self.ram(PAGE, 8)
            yield self.sim.fram_bytes(), self.sim.status().fram_write_count

        actual = list(walk())
        self.assert_ram(STATE, bytes(3))
        self.restore_baseline(self._session.boot_snapshot(BASE[:-1])[0])
        self.assertEqual(actual, list(walk()))


class TwoTools(Assignments, RadioTestCase):
    patches = (
        *BASE,
        "scratch-bus",
        "tx-bus",
        "swr-meter",
        "quick-tune",
        "menu-bus",
        "atas-tune",
        "display-bus",
        "menu-favorites",
        "shift-multi",
        "softkey-pages",
    )

    @classmethod
    def stack_images(cls, session):
        return with_tools_images(session, cls.patches, [(0, "_sweep")])

    def open_page(self):
        self.assert_ram(STATE, bytes([0, 0, 2]))
        for _ in range(4):
            self.tap("F")
        self.assert_in_flist()
        self.assertEqual(
            self.panel_ram(GRID, 31),
            b"\0\x05\0" + b"MODS  CLAR:BIND " + b"\x05SWEEP\x05QTUNE",
        )

    def test_full_stack_turn_select_and_wrap(self):
        self.cat("FA014200000;MD02;")
        self.open_page()
        before = self.sim.fram_bytes()
        writes = self.sim.status().fram_write_count
        first = self.lcd()
        self.turn_multi(-1)
        self.assertEqual(self.panel_ram(GRID), b"\x01")
        self.assertNotEqual(self.lcd(), first)
        self.tap("MULTI")
        self.assert_ram(0xFF9034, b"\x03")
        self.assertTrue(self.dsp().tx_active)
        self.tap("F")
        self.assert_ram(0xFF9034, b"\0")
        self.assert_on_operating_screen()
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), before)
        self.tap("F")  # last real page
        self.tap("F")
        self.assert_ram(STATE, bytes([1, 1, 2]))
        writes = self.sim.status().fram_write_count
        self.turn_multi(1)
        self.assertEqual(self.lcd(), first)
        self.long_hold("MULTI")
        self.assert_ram(PROBE, bytes([1, 1]))
        self.assert_ram(PAGE, b"\x02")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), before)
        self.assert_ram(0xFF909A, b"\x01")  # scratch is still FREE
        self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 3, 10), b"FUNCTION-1")
        self.assert_ram(PAGE, b"\0")

    def test_no_hidden_assignment_or_chord_and_long_f_closes(self):
        self.open_page()
        before = self.sim.fram_bytes()
        for key in ("A", "B", "C"):
            self.inert(key)
            self.inert(key, 1600)  # No descriptor: still grid-only.
            self.chord("F", key)
        for key in ("MULTI", "QMB", "AB", "CLAR"):
            self.chord("F", key)
            self.assertFalse(self.dsp().tx_active)
        self.assert_ram(PROBE, bytes(2))
        self.assertEqual(self.sim.fram_bytes(), before)
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
        self.long_hold("F")
        self.assert_on_operating_screen()
        self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 3, 10), b"CW SETTING")

    def test_selection_and_shift_turn_never_request_tx(self):
        self.open_page()
        before = self.sim.fram_bytes()
        # Sample requests through the gesture, not just the settled LED.
        for key in ("MULTI", "F"):
            self.sim.key_down(key)
            for ms in range(450):
                if ms == 100 and key == "F":
                    self.sim.turn_multi(1, step_ms=1)
                if ms == 240:
                    self.sim.key_up(key)
                self.advance(1)
                self.assertEqual(self.ram(0xFF2018)[0] & 0x4F, 0)  # MOX/REQ/VOX
                self.assertEqual(self.ram(0xFF201C)[0] & 0x80, 0)  # TXW
                self.assert_ram(0xFF23FC, b"\0")  # sequencer
                self.assert_ram(0xFF9034, b"\0")  # Quick Tune
        self.assert_ram(PROBE, bytes([1, 1]))
        self.assert_ram(STATE, bytes([1, 0, 2]))
        self.assertEqual(self.sim.fram_bytes(), before)

    def test_restart_restores_stock_cursor(self):
        self.open_page()
        self.turn_multi(1)
        before = self.fram(0x16E, 12)
        self.power_cycle()
        self.assert_ram(STATE, bytes([0, 0, 2]))
        self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 3, 10), b"CW SETTING")
        self.assertEqual(self.fram(0x16E, 12), before)

    def test_all_optional_page_combinations(self):
        for bits in range(8):
            with self.subTest(bits=bits):
                self.sim.restore(self._boot_snapshot)
                image = bytearray(self.sim.fram_bytes())
                image[0x220] = (image[0x220] & 0x1F) | (bits << 5)
                self.sim.load_fram(bytes(image))
                self.power_cycle()
                pages = [0, 1, 2] + [p for p in (3, 4, 5) if bits & (1 << (5 - p))]
                for page in pages:
                    self.tap("F", settle_ms=170)
                    self.assert_ram(PAGE, bytes([page]))
                    self.assertEqual(self.panel_ram(GRID + 1), bytes([page]))
                writes = self.sim.status().fram_write_count
                self.tap("F")
                self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
                self.assert_ram(PAGE, bytes([pages[-1]]))
                self.assertEqual(self.sim.status().fram_write_count, writes)
                self.tap("F")
                self.assertEqual(self.panel_ram(GRID + 3, 10), b"FUNCTION-1")


class ProfileSubpage(RadioTestCase):
    patches = (*TwoTools.patches, "profiles")

    @classmethod
    def stack_images(cls, session):
        return with_tools_images(session, cls.patches, [(5, "_sweep")])

    def test_back_returns_to_profl_between_two_other_tools(self):
        for _ in range(4):
            self.tap("F")
        self.turn_multi(1)
        root = self.lcd()
        before = self.sim.fram_bytes()
        self.assertEqual(self.panel_ram(GRID + 25, 6), b"\x85PROFL")  # inverted
        self.long_hold("MULTI")
        self.assertEqual(self.panel_ram(GRID + 3, 16), b"PROFILE 1: EMPTY")
        self.turn_multi(-1)
        self.assertEqual(self.panel_ram(GRID + 3, 16), b"PROFILE 4: EMPTY")
        self.tap("F")
        self.assertEqual(self.lcd(), root)
        self.assert_ram(STATE, bytes([1, 1, 3]))
        self.turn_multi(1)
        self.tap("MULTI")
        self.assert_ram(PROBE, bytes([1, 1]))
        self.assert_ram(0xFF909A, b"\x01")  # scratch still FREE
        self.assertEqual(self.sim.fram_bytes(), before)
        self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 3, 10), b"FUNCTION-1")


class SixTools(RadioTestCase):
    patches = BASE

    @classmethod
    def stack_images(cls, session):
        return with_tools_images(
            session,
            cls.patches,
            [(i, "_qtune" if i % 2 else "_sweep") for i in range(6)],
        )

    def test_short_f_leaving_mods_plays_key_click(self):
        for _ in range(4):
            self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.press("F", settle_ms=100)
        self.release("F", settle_ms=0)
        self.wait_until(
            lambda: self.sim.status().sidetone_hz == 880,
            timeout_ms=200,
            poll_ms=1,
            description="the stock key click when leaving MODS",
        )
        self.advance(260)
        self.assertEqual(self.panel_ram(GRID + 3, 10), b"FUNCTION-1")

    def test_two_rows_and_remembered_cursor(self):
        for _ in range(4):
            self.tap("F")
        self.assertEqual(self.panel_ram(GRID + 1), b"\x02")
        for index, slot in enumerate((0, 1, 2, 5, 6, 7)):
            expected = b"\x05QTUNE" if index % 2 else b"\x05SWEEP"
            self.assertEqual(self.panel_ram(GRID + 19 + slot * 6, 6), expected)
        frames = set()
        for i in range(6):
            self.assertEqual(self.panel_ram(GRID), bytes([i]))
            frames.add(self.lcd())
            self.turn_multi(1)
        self.assertEqual(len(frames), 6)
        self.turn_multi(-1)
        self.assertEqual(self.panel_ram(GRID), b"\x05")
        for _ in range(4):
            self.tap("F")
        self.assertEqual(self.panel_ram(GRID), b"\x05")
        self.tap("MULTI")
        self.assert_ram(PROBE, bytes([2, 1]))


class QuickShortcut(Assignments, RadioTestCase):
    patches = (
        *BASE,
        "softkey-pages",
        "tx-bus",
        "display-bus",
        "menu-bus",
        "swr-meter",
        "quick-tune",
    )

    def setup_key(self):
        self.cat("FA014200000;MD02;")
        self.highlight_mod(b"QTUNE")
        self.bind_mod(1, "B", 0xA1)
        self.prompt()
        self.bind_mod(1, "A", 0xA0)
        self.inert("F", 1200)
        self.assert_softkeys("MODS", "QTUNE", "DNF", board="panel")

    def test_bind_cancel_page_recall_then_one_guarded_request(self):
        self.setup_key()
        before = self.sim.fram_bytes()
        self.inert("A", 1250)
        self.assert_ram(STATE, bytes([1, 0, 1]))
        self.prompt()
        self.inert("MULTI")
        self.inert("F", 1250)
        self.assert_on_operating_screen()
        self.press("B", settle_ms=180)
        self.assert_ram(0xFF9034, b"\x03")
        self.assertTrue(self.dsp().tx_active)
        self.advance(1250)
        self.assertLess(int.from_bytes(self.ram(0xFF9032, 2)), 900)
        self.press("F", settle_ms=300)  # Abort even with opening B held.
        self.watch_rx(200)
        self.release("F")
        self.release("B", settle_ms=0)
        self.watch_rx(350)
        self.assertEqual(self.sim.fram_bytes(), before)
        self.tap("B")
        self.assertTrue(self.dsp().tx_active)
        self.tap("B")
        self.watch_rx(300)
        self.assert_wdt_healthy()

    def test_rejection_does_not_queue_or_leak_scope(self):
        self.setup_key()
        self.ptt(True)
        self.assertTrue(self.dsp().tx_active)
        self.press("B")
        self.assert_ram(0xFF9034, b"\0")
        self.ptt(False)
        self.watch_rx(1300)
        self.release("B", settle_ms=0)
        self.watch_rx(300)
        self.assertFalse(self.ram(0xFF202B)[0] & 2)
        self.cat("FA010000000;")
        self.assert_cat("FA;", "FA010000000;")
        self.inert("B", 1500)
        self.assert_on_operating_screen()


class StackedAssignments(Assignments, RadioTestCase):
    patches = (
        *TwoTools.patches,
        "profiles",
        "swr-replay",
        "swr-plot",
        "swr-sweep",
    )
    upstream_patches = UPSTREAM_RECOMMENDED

    def test_both_banks_cold_boot_replacement_and_shift(self):
        self.cat("FA014200000;MD02;")
        original = self.ram(0xFF8CEE, 3)
        favorites = self.fram(0x5800, 4)
        self.highlight_mod(b"QTUNE")
        self.bind_mod(1, "A", 0xA1)
        self.turn_multi(1)  # PLOT (assignable -> binds and launches direct picker)
        self.bind_mod(1, "A", 0xA4)
        self.turn_multi(1)  # PROFL (assignable -> binds and launches direct picker)
        self.bind_mod(1, "A", 0xA3)
        self.turn_multi(-2)  # restore QTUNE on A
        self.bind_mod(1, "A", 0xA1)
        self.prompt()
        self.bind_mod(1, "C", 0xA0)
        self.inert("F", 1200)
        self.assert_softkeys("QTUNE", "SFT", "MODS", board="panel")
        self.assert_ram(0xFF8CEE, original)
        self.chord("F", "A")
        self.assertEqual(self.cat("NR0;"), "NR01;")
        self.inert("F")
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "MODS", board="panel")
        self.highlight_mod(b"SWEEP")
        self.bind_mod(2, "C", 0xA2)
        self.prompt()
        self.bind_mod(2, "A", 0xA0)
        self.inert("F", 1200)
        self.assert_softkeys("MODS", "SCP", "SWEEP", board="panel")
        saved = self.fram(RECORDS, 60)
        self.power_cycle()
        self.assert_fram(RECORDS, saved)
        self.assert_softkeys("MODS", "SCP", "SWEEP", board="panel")
        self.inert("A")
        self.assert_ram(STATE, bytes([1, 0, 4]))  # QTUNE highlighted
        self.assertEqual(self.panel_ram(GRID + 20, 5), b"QTUNE")
        self.inert("F", 1200)
        self.long_hold("F", hold_ms=2250)
        index = self.menu_state().index
        self.tap("C")
        self.tap("C")
        self.tap("F")
        self.assert_fram(RECORDS + 56, bytes([ord("K"), 14, index, index ^ 255]))
        self.assert_fram(RECORDS, saved[:56])
        self.chord("F", "CLAR")
        self.assert_softkeys("QTUNE", "SFT", "MODS", board="panel")
        self.inert("C")
        self.tap("F")  # wrap from MODS to FUNCTION-1
        self.assertEqual(self.panel_ram(GRID + 3, 10), b"FUNCTION-1")
        self.turn_multi(10)
        self.inert("A", 1300)  # restore WDH, the same underlying ID
        self.assert_softkey(0, "WDH", board="panel")
        self.assert_fram(RECORDS, b"\xff" * 4)
        self.assert_fram(RECORDS + 4, saved[4:56])
        self.assert_fram(0x5800, favorites)
        self.power_cycle()
        self.assert_softkeys("WDH", "SFT", "MODS", board="panel")
        self.assert_wdt_healthy()

    def test_fk_pages_panel_shortcuts_are_readable_not_invoked_or_queued(self):
        self.cat("FA014200000;MD02;")
        self.highlight_mod(b"QTUNE")
        self.bind_mod(1, "A", 0xA1)
        self.prompt()
        self.bind_mod(1, "C", 0xA0)
        self.inert("F", 1200)
        self.chord("F", "CLAR")
        self.highlight_mod(b"SWEEP")
        self.bind_mod(2, "C", 0xA2)
        self.inert("F", 1200)

        before = bytearray(self.sim.fram_bytes())
        writes = self.sim.status().fram_write_count
        for dest, value in (
            ("MODEKEYS,SSBA", "TOOL:QTUNE"),
            ("MODEKEYS,SSBC", "PAGE:MODS"),
            ("PAGES,P2C", "TOOL:SWEEP"),
        ):
            self.exchange(f"FK01R,{dest};", f"FK01V,{dest},{value};")
            self.exchange(f"FK01Q,{dest},{value};", f"FK01Q,{dest},{value},Y;")
            self.exchange(f"FK01W,{dest},{value};", f"FK01V,{dest},{value};")
        self.exchange(
            "FK01A,MODEKEYS,SSBA,000;", "FK01A,MODEKEYS,SSBA,000,PAGE:MODS,Y,001;"
        )
        self.exchange("FK01W,PAGES,P2B,TOOL:CWDEC;", "FK01E,VALUE;")
        self.exchange("FK01W,PAGES,P2B,FUNC:13;", "FK01V,PAGES,P2B,FUNC:13;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), before)
        self.exchange("FK01W,PAGES,P2B,FUNC:18;", "FK01V,PAGES,P2B,FUNC:18;")
        before[0x16F] = 18
        before[HYBRID_BASE + 2 + 13] = 18
        self.assertEqual(self.sim.fram_bytes(), before)
        self.exchange("FK01W,MODEKEYS,SSBA,FUNC:10;", "FK01V,MODEKEYS,SSBA,FUNC:10;")
        before[RECORDS : RECORDS + 4] = b"\xff" * 4
        self.exchange("FK01W,PAGES,P2C,MENU:1603;", "FK01V,PAGES,P2C,MENU:1603;")
        before[RECORDS + 56 : RECORDS + 60] = b"K\x0e\x86\x79"
        self.assertEqual(self.sim.fram_bytes(), before)
        self.watch_rx(500)
        self.assert_softkeys("SPL", "MOX", "HFP", board="panel")
        self.power_cycle()
        self.watch_rx(500)
        self.exchange("FK01R,MODEKEYS,SSBC;", "FK01V,MODEKEYS,SSBC,PAGE:MODS;")
        self.assert_softkeys("SPL", "MOX", "HFP", board="panel")
        self.assert_wdt_healthy()

    def test_fk_dynamic_both_pages_and_shift_multi(self):
        rows = [
            ("PAGE:MODS", "Y"),
            ("TOOL:QTUNE", "Y"),
            ("TOOL:SWEEP", "Y"),
            ("TOOL:PROFL", "Y"),
            ("TOOL:PLOT", "Y"),
        ]
        fav_rows = [*rows, ("TOOL:PWR", "Y")]
        self.exchange("FK01C,01;", "FK01C,01,MODEKEYS,FFF,02;")
        self.exchange("FK01C,02;", "FK01C,02,PAGES,038,03;")
        self.exchange("FK01C,03;", "FK01C,03,MULTI,002,04;")
        self.exchange("FK01C,04;", "FK01C,04,END;")
        self.exchange("FK01W,MULTI,SHIFT,FUNC:03;", "FK01V,MULTI,SHIFT,FUNC:03;")
        before = bytearray(self.sim.fram_bytes())
        live = self.ram(0xFF8CEE, 3)
        state = self.ram(STATE, 4)
        writes = self.sim.status().fram_write_count
        for destination in ("MULTI,SHIFT", "FAV,A"):
            self.assert_actions(destination, fav_rows)
            for action in (
                "PAGE:MODS",
                "TOOL:QTUNE",
                "TOOL:SWEEP",
                "TOOL:PROFL",
                "TOOL:PLOT",
            ):
                self.exchange(
                    f"FK01Q,{destination},{action};",
                    f"FK01Q,{destination},{action},Y;",
                )
            self.exchange(
                f"FK01Q,{destination},TOOL:CWDEC;",
                f"FK01Q,{destination},TOOL:CWDEC,N;",
            )
            self.exchange(f"FK01W,{destination},TOOL:CWDEC;", "FK01E,VALUE;")
        for value in (
            "TOOL:CWDEC",
            "TOOL:MODS",
            "PAGE:QTUNE",
            "TOOL:QTUN",
            "TOOL:QTUNE2",
            "PAGE:ABCDEFGHIJKLMNOPQR",
        ):
            self.exchange(f"FK01Q,PAGES,P2A,{value};", f"FK01Q,PAGES,P2A,{value},N;")
            self.exchange(f"FK01W,PAGES,P2A,{value};", "FK01E,VALUE;")
        self.exchange("FK01Q,PAGES,P1A,TOOL:QTUNE;", "FK01E,SLOT;")
        self.exchange("FK01Q,MODEKEYS,SSBA,TOOL:ABCDEFGHIJKLMNOPQRS;", "FK01E,FORMAT;")
        self.exchange("FK01A,PAGES,P2C,100;", "FK01E,CURSOR;")
        self.exchange("FK01A,PAGES,P2C,-01;", "FK01E,FORMAT;")
        for dest_prefix, base in (("PAGES,P2", 12), ("MODEKEYS,SSB", 0)):
            for bank, slot, _, _, request, reply in VECTORS["bindings"]:
                if bank != "pages":
                    continue
                letter = slot[2]
                dest = f"{dest_prefix}{letter}"
                self.assert_actions(dest, rows)
                index = "ABC".index(letter)
                target = base + index
                code = 0xA0 + index
                action = request.rsplit(",", 1)[1].rstrip(";")
                write = f"FK01W,{dest},{action};"
                effective = f"FK01V,{dest},{action};"
                self.exchange(write, effective)
                self.exchange(write, effective)
                self.exchange(f"FK01R,{dest};", effective)
                if before[HYBRID_BASE] != ord("H"):
                    before[HYBRID_BASE : HYBRID_BASE + 20] = (
                        b"H\x00"
                        + bytes((10, 9, 16, 30, 31, 32, 6, 12, 9, 39, 36, 37, 4, 13, 7))
                        + b"\xff\xff\xff"
                    )
                    before[RECORDS + 4 * 14 : RECORDS + 4 * 15] = bytes(
                        [ord("M"), 14, 0xA0, 0xA0 ^ 255]
                    )
                    before[0x16E:0x171] = live
                    writes += 83
                else:
                    writes += 4
                offset = RECORDS + 4 * target
                before[offset : offset + 4] = bytes(
                    [ord("M"), target, code, code ^ 255]
                )
                self.assertEqual(self.sim.status().fram_write_count, writes)
                self.assertEqual(self.sim.fram_bytes(), before)
                self.assert_ram(0xFF8CEE, live)
                self.assert_ram(STATE, state)
            if base == 12:
                self.assert_softkeys("WDH", "SFT", "DNF", board="panel")
        self.watch_rx(300)
        self.assert_softkeys("MODS", "QTUNE", "SWEEP", board="panel")
        self.chord("F", "CLAR")
        self.assert_softkeys("MODS", "QTUNE", "SWEEP", board="panel")
        self.highlight_mod(b"QTUNE")
        self.bind_mod(2, "C", 0xA1)
        self.inert("F", 1200)
        self.exchange("FK01R,PAGES,P2C;", "FK01V,PAGES,P2C,TOOL:QTUNE;")
        self.exchange("FK01R,MODEKEYS,SSBC;", "FK01V,MODEKEYS,SSBC,TOOL:SWEEP;")
        self.power_cycle()
        self.watch_rx(300)
        self.assert_softkeys("MODS", "QTUNE", "QTUNE", board="panel")
        self.exchange("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;")
        self.chord("F", "CLAR")
        self.assert_softkeys("MODS", "QTUNE", "SWEEP", board="panel")
        self.assert_wdt_healthy()

    def test_profl_and_sweep_direct_shortcuts_across_all_hotkey_banks(self):
        self.cat("FA014200000;MD02;")
        # Bind PROFL to plain P1 [A], FAV [B], and Shift MULTI via CAT FK.
        for dest in ("MODEKEYS,SSBA", "FAV,B", "MULTI,SHIFT"):
            self.exchange(f"FK01W,{dest},TOOL:PROFL;", f"FK01V,{dest},TOOL:PROFL;")
        # Plain [A] opens PROFILE child picker directly; hold [F] closes back to RX.
        self.tap("A")
        self.assertEqual(self.panel_ram(GRID + 3, 16), b"PROFILE 1: EMPTY")
        self.long_hold("F")
        self.assert_on_operating_screen()
        # FAV [F]+[B] opens PROFILE child picker directly.
        with self.hold("F"):
            self.assert_softkey(1, "PROFL", inverted=True, board="panel")
            self.assert_sub_line("MLT:PROFL", board="panel")
        self.chord("F", "B")
        self.assertEqual(self.panel_ram(GRID + 3, 16), b"PROFILE 1: EMPTY")
        self.long_hold("F")
        self.assert_on_operating_screen()
        # Shift MULTI [F]+turn is a safe no-op; [F]+push opens PROFILE child picker directly.
        with self.hold("F"):
            self.turn_multi(1)
        self.assert_on_operating_screen()
        self.assertFalse(self.dsp().tx_active)
        self.chord("F", "MULTI")
        self.assertEqual(self.panel_ram(GRID + 3, 16), b"PROFILE 1: EMPTY")
        self.long_hold("F")
        self.assert_on_operating_screen()
        # Bind SWEEP to FAV [C] and Shift MULTI: seed SWR cal so SWEEP runs live,
        # verify [F]+turn no-ops, and verify [F]+[C] and [F]+push MULTI start a sweep!
        self.exchange("FK01W,FAV,C,TOOL:SWEEP;", "FK01V,FAV,C,TOOL:SWEEP;")
        self.exchange("FK01W,MULTI,SHIFT,TOOL:SWEEP;", "FK01V,MULTI,SHIFT,TOOL:SWEEP;")
        fram = bytearray(self.sim.fram_bytes())
        for offset in (0xDF, 0xE3, 0xE7):
            fram[offset] = 128
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.cat("FA014200000;MD02;")
        with self.hold("F"):
            self.assert_softkey(2, "SWEEP", inverted=True, board="panel")
            self.assert_sub_line("MLT:SWEEP", board="panel")
            self.turn_multi(1)
        self.assertFalse(self.dsp().tx_active)
        self.chord("F", "C", pre_ms=80, key_ms=80, settle_ms=200)
        self.wait_until(lambda: self.dsp().tx_active, timeout_ms=2500)
        self.tap("MULTI")  # pause/stop sweep
        self.long_hold("F")
        self.watch_rx(300)
        self.chord("F", "MULTI", pre_ms=80, key_ms=80, settle_ms=200)
        self.wait_until(lambda: self.dsp().tx_active, timeout_ms=2500)
        self.tap("MULTI")  # pause/stop sweep
        self.long_hold("F")
        self.watch_rx(300)
        self.assert_wdt_healthy()


class StandaloneShiftShortcutsWithoutSoftkeyPages(Assignments, RadioTestCase):
    """Verify QTUNE and PAGE:MODS bind and invoke on FAV and Shift MULTI WITHOUT softkey-pages."""

    patches = (
        *BASE,
        "tx-bus",
        "display-bus",
        "menu-bus",
        "swr-meter",
        "quick-tune",
        "menu-favorites",
        "shift-multi",
    )

    def test_qtune_and_page_mods_bind_preview_and_invoke_without_softkey_pages(self):
        self.cat("FA014200000;MD02;")
        # 1. On-panel MODS -> QTUNE + F+A binds to FAV A (0x5801 = 0xa1).
        self.highlight_mod(b"QTUNE")
        self.chord("F", "A", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(0x5800, bytes([ord("F"), 0xA1, 0xC5, 0xCA]))

        # 2. CLAR -> BIND MODS: F+KEY + F+B binds PAGE:MODS to FAV B without softkey-pages.
        self.highlight_mod(b"QTUNE")
        self.tap("CLAR")
        self.assertEqual(self.panel_ram(GRID + 3, 16), b"BIND MODS: F+KEY")
        self.chord("F", "B", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(0x5800, bytes([ord("F"), 0xA1, 0xA0, 0xCA]))

        # 3. MODS -> QTUNE + F+MULTI binds to Shift MULTI (0x5804 = ['S', 0xca, 0xa1]).
        self.highlight_mod(b"QTUNE")
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(0x5804, bytes([ord("S"), 0xCA, 0xA1]))

        # 4. [F]-hold previews inverted QTUNE, MODS, and MLT:QTUNE; [F]+turn MULTI never keys TX!
        with self.hold("F"):
            self.assert_softkey(0, "QTUNE", inverted=True, board="panel")
            self.assert_softkey(1, "MODS", inverted=True, board="panel")
            self.assert_sub_line("MLT:QTUNE", board="panel")
            self.turn_multi(1)
            self.assertFalse(self.dsp().tx_active)
        self.assertFalse(self.dsp().tx_active)

        # 5. [F]+[B] opens MODS grid directly.
        self.chord("F", "B")
        self.assert_ram(STATE, bytes([1, 0, 1]))
        self.assertEqual(self.panel_ram(GRID + 3, 4), b"MODS")
        self.long_hold("F")
        self.assert_on_operating_screen()

        # 6. [F]+[A] starts Quick Tune and survives chord release; next tap cancels.
        self.chord("F", "A", pre_ms=80, key_ms=80, settle_ms=250)
        self.assert_ram(0xFF9034, b"\x03")
        self.assertTrue(self.dsp().tx_active)
        self.advance(300)
        self.assertTrue(self.dsp().tx_active)
        self.tap("A")
        self.watch_rx(300)
        self.assert_ram(0xFF9034, b"\0")

        # 7. [F]+push MULTI starts Quick Tune and survives chord release; next tap cancels.
        self.chord("F", "MULTI", pre_ms=80, key_ms=80, settle_ms=250)
        self.assert_ram(0xFF9034, b"\x03")
        self.assertTrue(self.dsp().tx_active)
        self.advance(300)
        self.assertTrue(self.dsp().tx_active)
        self.tap("F")
        self.watch_rx(300)
        self.assert_ram(0xFF9034, b"\0")

        # 8. CAT FK v1 round-trip works for FAV and MULTI,SHIFT without softkey-pages.
        expected_actions = [
            ("PAGE:MODS", "Y"),
            ("TOOL:QTUNE", "Y"),
            ("TOOL:PWR", "Y"),
        ]
        for dest in ("FAV,A", "MULTI,SHIFT"):
            self.assert_actions(dest, expected_actions)
        self.exchange("FK01R,FAV,A;", "FK01V,FAV,A,TOOL:QTUNE;")
        self.exchange("FK01R,FAV,B;", "FK01V,FAV,B,PAGE:MODS;")
        self.exchange("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:QTUNE;")
        self.exchange("FK01W,MULTI,SHIFT,PAGE:MODS;", "FK01V,MULTI,SHIFT,PAGE:MODS;")
        self.exchange("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,PAGE:MODS;")
        self.assert_wdt_healthy()


class DynamicCATTests(Assignments, RadioTestCase):
    patches = (*BASE, "display-bus", "menu-favorites", "softkey-pages")

    def assert_no_quick(self, rows):
        writes = self.sim.status().fram_write_count
        self.assert_actions("MODEKEYS,SSBB", rows)
        self.exchange(
            "FK01Q,MODEKEYS,SSBB,TOOL:QTUNE;", "FK01Q,MODEKEYS,SSBB,TOOL:QTUNE,N;"
        )
        self.exchange("FK01W,MODEKEYS,SSBB,TOOL:QTUNE;", "FK01E,VALUE;")
        self.assertEqual(self.sim.status().fram_write_count, writes)

    def test_fk_dynamic_empty_or_legacy_only_grid(self):
        self.assert_no_quick([])
        self.exchange(
            "FK01Q,MODEKEYS,SSBB,PAGE:MODS;", "FK01Q,MODEKEYS,SSBB,PAGE:MODS,N;"
        )
        self.exchange("FK01W,MODEKEYS,SSBB,PAGE:MODS;", "FK01E,VALUE;")
        self.restore_baseline(with_tools(self._session, self.patches, [(5, "_qtune")]))
        self.assert_no_quick([("PAGE:MODS", "Y")])
        self.exchange(
            "FK01W,MODEKEYS,SSBB,PAGE:MODS;", "FK01V,MODEKEYS,SSBB,PAGE:MODS;"
        )
        self.assert_ram(PROBE, bytes(2))
        self.assert_ram(STATE, bytes([0, 0, 1]))

    def test_fk_dynamic_moved_renamed_then_revoked(self):
        root = Path(__file__).parents[1]
        quick = read_spec(root / "quick-tune/patch.toml").actions[0]
        action = replace(quick, callback="_qtune", label="NEW")
        slots = [(0, "_sweep"), (5, "_qtune")]
        self.restore_baseline(with_tools(self._session, self.patches, slots, action))
        self.assert_actions("MODEKEYS,SSBB", [("PAGE:MODS", "Y"), ("TOOL:QTUNE", "Y")])
        self.exchange("FK01W,MODEKEYS,SSBB,TOOL:NEW;", "FK01E,VALUE;")
        self.exchange(
            "FK01W,MODEKEYS,SSBB,TOOL:QTUNE;", "FK01V,MODEKEYS,SSBB,TOOL:QTUNE;"
        )
        self.watch_rx(300)
        self.assert_softkey(1, "NEW", board="panel")
        self.assert_ram(PROBE, bytes(2))
        before = self.sim.fram_bytes()
        self.restore_baseline(
            with_tools(
                self._session, self.patches, slots, replace(action, assignable=False)
            )
        )
        self.sim.load_fram(before)
        self.power_cycle()
        self.assert_no_quick([("PAGE:MODS", "Y"), ("TOOL:QTUNE", "N")])
        self.exchange("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,TOOL:QTUNE;")
        self.assert_softkey(1, "N/A", board="panel")
        self.assert_fram(RECORDS + 4, b"M\x01\xa1\x5e")
        self.assert_ram(PROBE, bytes(2))

    def test_fk_dynamic_incompatible_owners_and_malformed_rows(self):
        main, panel = self._session.build_stack(
            (*self.patches, "tx-bus", "menu-bus", "swr-meter", "quick-tune", "profiles")
        )
        installed = [("PAGE:MODS", "Y"), ("TOOL:PROFL", "Y")]
        for address, change, rows in (
            (0x46BFC, b"FKA2", []),
            (0x46BF8, b"\xff" * 4, []),
            (0x4901C, b"FPA2", []),
            (0x49004, b"\x00\x04\x00\x01", installed),  # odd pointer
            (0x49E08, b"\xa0", installed[1:]),  # page code collision
            (0x49E09, b"\x02", installed),  # malformed policy
            (0x49E0A, b"\x06", installed),  # invalid label length
            (0x49E18, b"\xa1\xff", installed[:1]),  # malformed duplicate
        ):
            with self.subTest(address=address):
                image = bytearray(main)
                image[address : address + len(change)] = change
                self.restore_baseline(
                    self._session.snapshot_images(bytes(image), panel)[0]
                )
                self.assert_no_quick(rows)
                if ("PAGE:MODS", "Y") not in rows:
                    self.exchange("FK01W,PAGES,P2C,PAGE:MODS;", "FK01E,VALUE;")
                self.exchange("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:09;")
                self.assert_wdt_healthy()

    def test_fk_dynamic_busy_precedence_and_stale_record(self):
        self.restore_baseline(
            self._session.boot_snapshot((*self.patches, "profiles"))[0]
        )
        self.tap("F")
        writes = self.sim.status().fram_write_count
        for request in (
            "A,MODEKEYS,SSBB,000",
            "A,MODEKEYS,SSBB,999",
            "Q,MODEKEYS,SSBB,PAGE:MODS",
            "W,MODEKEYS,SSBB,PAGE:MODS",
            "W,PAGES,P1X,TOOL:PROFL",
        ):
            self.exchange(f"FK01{request};", "FK01E,BUSY;")
        self.exchange("FK01A,MODEKEYS,SSBB,-01;", "FK01E,FORMAT;")
        self.exchange("FK02A,MODEKEYS,SSBB,-01;", "FK01E,VERSION;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.inert("F", 1200)
        self.assert_no_quick([("PAGE:MODS", "Y"), ("TOOL:PROFL", "Y")])
        self.exchange("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:09;")
        # Persist header first, then corrupt FRAM behind RAM's back.
        self.exchange(
            "FK01W,MODEKEYS,SSBA,PAGE:MODS;", "FK01V,MODEKEYS,SSBA,PAGE:MODS;"
        )
        image = bytearray(self.sim.fram_bytes())
        image[RECORDS + 4 : RECORDS + 8] = b"M\x01\xa3\x5c"
        self.sim.load_fram(bytes(image))
        writes = self.sim.status().fram_write_count
        self.exchange("FK01W,MODEKEYS,SSBB,PAGE:MODS;", "FK01E,SAVE;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), image)
