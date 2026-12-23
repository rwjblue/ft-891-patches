"""Acceptance tests for patches/softkey-pages on the full dual-MCU simulator."""

from __future__ import annotations

import json
import tempfile
import tomllib
from pathlib import Path

from tools.acceptance import (
    MAIN_SOFT_KEY_ASSIGNMENTS,
    ContractOverlaySpec,
    EmbeddedMainStack,
    RadioTestCase,
    ReportedMainStack,
    _apply_region_checked,
    lcd_region_diff_count,
)
from tools.patchbuild import binutils_dir, link_target, read_spec

FIXTURES = Path(__file__).parents[2] / "tests/fixtures/fk-v1"
MENU_PROBE = Path(__file__).parents[2] / "tests/acceptance/menu-probe/fixture.toml"
VECTORS = json.loads((FIXTURES / "vectors.json").read_text())
STOCK = tomllib.loads((FIXTURES / "actions.toml").read_text())["stock"]
FRAM_SKP_BASE = 0x5BA0
LEGACY_V1_BASE = 0x5807
LEGACY_V1_OVERRIDES = 0x5B80
LEGACY_MK_BASE = 0x5600


# Hybrid 2.0 override records: 15 slots x 4 B at 0x5BB4..0x5BEF
# (0..2 SSB, 3..5 CW, 6..8 DATA, 9..11 FM, 12..14 P2).
OVERRIDES = 0x5BB4
BANK_TAG = {
    1: "SSB",
    2: "P2 ",
    "SSB": "SSB",
    "CW": "CW ",
    "DATA": "DAT",
    "FM": "FM ",
    "P2": "P2 ",
}
BANK_BASE = {1: 0, 2: 12, "SSB": 0, "CW": 3, "DATA": 6, "FM": 9, "P2": 12}


def record(slot, index):
    return bytes([ord("K"), slot, index, index ^ 0xFF])


def hybrid_header(active_page, ssb, cw=None, data=None, fm=None, p2=(4, 13, 7)):
    cw = ssb if cw is None else cw
    data = ssb if data is None else data
    fm = ssb if fm is None else fm
    return (
        bytes([ord("H"), active_page])
        + bytes(ssb)
        + bytes(cw)
        + bytes(data)
        + bytes(fm)
        + bytes(p2)
        + b"\xff\xff\xff"
    )


class NumberedKeys:
    def assert_header(self, group):
        row = self.ram(0xFF8CD7)[0]
        self.assertLess(row, 4)
        self.assertEqual(self.panel_ram(0xFF2A91 + row * 50, 10), group.encode())

    def bind(self, bank, letter):
        tag = BANK_TAG[bank]
        slot = BANK_BASE[bank] + "ABC".index(letter)
        before = self.fram(OVERRIDES, 60)
        index = self.menu_state().index
        original = self.lcd()
        self.tap(letter)
        self.assert_header(f"{tag} {letter}?{letter}=OK")
        self.assert_lcd_changed(original, region=(98, 0, 62, 9))
        self.assert_fram(OVERRIDES, before)
        self.tap(letter)
        self.assert_header(f"{tag} {letter} DONE")
        self.assert_in_menu(index, editing=False)
        expected = bytearray(before)
        expected[4 * slot : 4 * slot + 4] = record(slot, index)
        self.assert_fram(OVERRIDES, bytes(expected))

    def test_all_six_plain_slots_and_stock_replacement(self):
        image = bytearray(self.sim.fram_bytes())
        image[0x156] = 0x84  # saved numbered Menu cursor
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        original = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu("16-01", editing=False)
        for page in (1, 2):
            for letter in "ABC":
                self.bind(page, letter)
                if page == 1 or letter != "C":
                    self.turn_multi(1)
            self.tap("F")
            if page == 1:
                self.assert_softkeys("HSP", "AMP", "HFP", board="panel")
                self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, original)
                self.chord("F", "CLAR")
                self.long_hold("F", hold_ms=2250)
                self.assert_in_menu("16-04", editing=False)
        self.assert_softkeys("6SP", "6AP", "6PW", board="panel")
        self.assert_ram(0xFF8DCC, bytes([50, 25, 50, 50, 25, 50]))
        self.power_cycle()
        self.assert_softkeys("6SP", "6AP", "6PW", board="panel")
        self.tap("C")
        if "menu-favorites" in self.patches:
            self.assert_toast("50M PWR", board="panel")
            self.assert_toast("50W", board="panel")
        else:
            self.assert_in_menu("16-06", editing=False)
        self.tap("F")
        for i, letter in enumerate("ABC"):
            # Watch the actual record, not just a change of label.
            self.tap("F")
            self.assert_in_flist()
            self.long_hold(letter)
            self.assert_on_operating_screen()
            self.assert_fram(OVERRIDES + 4 * (12 + i), b"\xff" * 4)
            self.assert_softkey(i, "TNR", board="panel")
        self.power_cycle()
        self.assert_softkeys("TNR", "TNR", "TNR", board="panel")
        self.chord("F", "CLAR")
        self.assert_softkeys("HSP", "AMP", "HFP", board="panel")
        self.tap("B")
        if "menu-favorites" in self.patches:
            self.assert_toast("HF AM PWR", board="panel")
            self.assert_toast("25W", board="panel")
        else:
            self.assert_in_menu("16-02", editing=False)
        self.assert_wdt_healthy()

    def test_prompt_cancels_and_does_not_capture_an_edit(self):
        self.long_hold("F", hold_ms=2250)
        before = self.fram(OVERRIDES, 60)
        self.advance(1000)
        self.assert_header("SSB: A B C")
        self.tap("C", hold_ms=70, settle_ms=60)
        self.tap("C", hold_ms=70, settle_ms=260)
        self.assert_fram(OVERRIDES, before)
        self.assert_header("SSB C?C=OK")
        self.advance(2700)
        self.tap("C")
        self.assert_header("SSB C?C=OK")
        self.turn_multi(1)
        self.turn_multi(-1)
        self.tap("C")
        self.assert_header("SSB C?C=OK")
        self.tap("B")
        self.assert_header("SSB B?B=OK")
        self.tap("MULTI")
        self.assert_in_menu("01-01", editing=True)
        self.tap("B")
        self.assert_fram(OVERRIDES, before)
        self.assert_wdt_healthy()


class EmbeddedKeys(EmbeddedMainStack, NumberedKeys, RadioTestCase):
    def test_plain_hfp_width_and_shared_key_across_pages_and_restart(self):
        self.assert_cat("VS;", self.vs_reply, wait_ms=500)
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(0x86)
        self.assert_in_menu("16-03", editing=False)
        shared = self.fram(0x5800, 4)
        self.bind(1, "A")
        self.tap("F")
        self.assert_softkeys("HFP", "SFT", "DNF", "CLA", board="panel")
        self.assert_ram(0xFF8DCC, bytes([50, 25, 50]))
        focus = self.ram(0xFF8CED, 4)
        self.tap("A")
        self.assert_on_operating_screen()
        self.assert_toast("HF PWR", board="panel")
        self.assert_toast("50W", board="panel")
        self.assert_cat("EX1603;", "EX1603050;")
        self.turn_multi(-1)
        self.assert_toast("49W", board="panel")
        self.assert_cat("EX1603;", "EX1603049;")
        self.assert_cat("PC;", "PC050;")
        self.tap("MULTI")
        self.assert_ram(0xFF8CED, focus)
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "NAR", "CLA", board="panel")
        self.power_cycle()
        self.assert_softkeys("SPL", "SCP", "NAR", "CLA", board="panel")
        self.chord("F", "C")
        self.assertTrue(self.ram(0xFF2031)[0] & 8)
        self.tap("F")
        with self.hold("F"):
            self.assert_softkeys(
                "DNR", "IPO", "WDH", "PG1", inverted=(True,) * 4, board="panel"
            )
        self.chord("F", "A")
        self.assertEqual(self.cat("NR0;"), "NR01;")
        self.tap("F")
        self.chord("F", "CLAR")
        self.power_cycle()
        self.assert_softkey(0, "HFP", board="panel")
        self.tap("A")
        self.assert_toast("49W", board="panel")
        self.tap("F")
        self.chord("F", "A")
        self.assertEqual(self.cat("NR0;"), "NR00;")
        self.assert_fram(0x5800, shared)
        self.assert_wdt_healthy()

    def test_long_hold_preserves_shift_gesture_even_after_a_preview(self):
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(0x62)
        self.tap("A")
        self.assert_header("SSB A?A=OK")
        self.long_hold("A", hold_ms=1250)
        self.assert_fram(0x5800, b"F\x62\xc5\xca")
        self.assert_fram(OVERRIDES, b"\xff" * 60)
        self.tap("F")
        self.chord("F", "A")
        self.assert_toast("SSB BFO", board="panel")
        self.assert_toast("AUTO", board="panel")
        self.assert_wdt_healthy()

    def test_restoring_the_same_underlying_function_and_focus(self):
        image = bytearray(self.sim.fram_bytes())
        keys = bytes((9, 13, 8))
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(0, keys)
        image[OVERRIDES : OVERRIDES + 4] = record(0, 0x86)
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.tap("C")  # NB, then close the box; retain normal C focus
        self.tap("F")
        focus = self.ram(0xFF8CED, 4)
        self.assertEqual(focus[0] & 3, 2)
        self.tap("A")
        self.assert_toast("HF PWR", board="panel")
        self.tap("MULTI")
        self.assert_ram(0xFF8CED, focus)
        self.tap("F")
        self.assert_in_flist()
        self.turn_multi(9)  # SFT was already underneath the menu key
        self.long_hold("A")
        self.assert_softkey(0, "SFT", board="panel")
        self.assert_fram(OVERRIDES, b"\xff" * 4)
        self.power_cycle()
        self.assert_softkey(0, "SFT", board="panel")
        self.assert_wdt_healthy()

    def test_tx_never_recalls_or_dispatches_the_hidden_key(self):
        image = bytearray(self.sim.fram_bytes())
        keys = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(0, keys)
        image[OVERRIDES : OVERRIDES + 8] = record(0, 0x84) + record(1, 0x0C)
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.cat("FA014200000;")
        self.ptt(True)
        self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
        self.tap("A")
        self.tap("B")
        self.turn_multi(-1)
        self.assert_ram(0xFF9060, bytes(4))
        self.assertFalse(self.menu_state().open)
        self.assertFalse(self.ram(0xFF202B)[0] & 2)  # no underlying scope
        self.ptt(False)
        self.assert_cat("PC;", "PC050;")
        self.tap("A")
        self.assert_toast("HF SSB PWR", board="panel")
        self.ptt(True)
        self.assert_ram(0xFF9060, bytes(4))
        self.ptt(False)
        self.assert_wdt_healthy()

    def test_direct_menu_edit_exit_keeps_plain_menu_pin_and_mods_working(self):
        # Bind 16-01 (0x84) to SSB P1 [A] so plain [A] opens live HF SSB PWR.
        image = bytearray(self.sim.fram_bytes())
        keys = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(0, keys)
        image[OVERRIDES : OVERRIDES + 4] = record(0, 0x84)
        self.sim.load_fram(bytes(image))
        self.power_cycle()

        # 1. Enter Menu edit and exit directly via B without editing -> leaves 0x04 on RX.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        self.tap("B")
        self.assert_on_operating_screen()
        self.assertEqual(self.ram(0xFF2023)[0], 0x04)

        # Plain pinned Menu key [A] must still recall the live power overlay.
        self.tap("A")
        self.assert_toast("HF SSB PWR", board="panel")
        self.tap("MULTI")
        self.assert_no_toast(board="panel")

        # 2. Enter Menu edit, turn MULTI (+1 -> sticky bit 1), then exit directly via F
        #    without pressing MULTI -> leaves 0x06 on RX.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        self.turn_multi(1)
        self.tap("F")
        self.assert_on_operating_screen()
        self.assertEqual(self.ram(0xFF2023)[0], 0x06)

        # Both plain pinned Menu key [A] and Page 2 MODS [C] (when function-pages is loaded) work.
        self.tap("A")
        self.assert_toast("HF SSB PWR", board="panel")
        self.tap("MULTI")
        self.assert_no_toast(board="panel")

        if "function-pages" in self.patches:
            self.chord("F", "CLAR")
            self.assert_softkeys("SPL", "SCP", "MODS", board="panel")
            self.tap("C")
            self.assertEqual(self.panel_ram(0xFF2A1C, 4), b"MODS")
            self.long_hold("F")
            self.assert_on_operating_screen()
        self.assert_wdt_healthy()


class CurrentPage:
    def test_same_assignments_still_show_current_page_after_restart(self):
        # Seed a 2.0 hybrid bank with identical P1/P2 assignments and check P1/P2 badge.
        keys = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
        fram = bytearray(self.sim.fram_bytes())
        fram[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(0, keys, p2=keys)
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        labels = tuple(k.label for k in self.softkeys(board="panel")[:3])

        def check_page(page):
            self.assert_on_operating_screen()
            self.assert_softkeys(*labels, "CLA", board="panel")
            self.assert_fram(FRAM_SKP_BASE, hybrid_header(page - 1, keys, p2=keys))
            badge = b"\xa0P1 " if page == 1 else b"\xa0P2 "
            self.assertEqual(self.operating_payload(board="panel")[72:76], badge)
            screen = self.lcd()
            with self.hold("F"):
                self.assertEqual(self.operating_payload(board="panel")[72:76], badge)
                self.assert_softkey(3, f"PG{3 - page}", inverted=True, board="panel")
            self.assert_lcd_unchanged(screen)
            return screen

        first = check_page(1)
        self.chord("F", "CLAR")
        second = check_page(2)
        # Only the digit changes on the real 160x48 PANEL framebuffer.
        digit = lcd_region_diff_count(first, second, region=(10, 33, 5, 5))
        self.assertGreater(digit, 0)
        self.assertEqual(lcd_region_diff_count(first, second), digit)
        self.power_cycle()
        self.assertEqual(check_page(2), second)
        self.chord("F", "CLAR")
        self.assertEqual(check_page(1), first)


class ReportedPageTests(ReportedMainStack, CurrentPage, RadioTestCase):
    pass


class SoftkeyPagesAcceptanceTests(CurrentPage, NumberedKeys, RadioTestCase):
    patches = ("key-bus", "softkey-pages")

    def test_fk_pages_without_handler(self):
        image = self.sim.fram_bytes()
        self.assert_cat("FK01C,00;", "?;")
        self.assert_cat("FK01W,PAGES,P1A,MENU:1603;", "?;")
        self.assertEqual(self.sim.fram_bytes(), image)

    def test_without_live_handler_and_with_invalid_neighbors(self):
        image = bytearray(self.sim.fram_bytes())
        keys = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(0, keys)
        image[OVERRIDES : OVERRIDES + 12] = (
            record(0, 0x86) + record(0, 0x84) + b"K\x02\x86\x00"
        )
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.assert_softkeys("HFP", "SFT", "DNF", board="panel")
        self.tap("A")
        self.assert_in_menu("16-03", editing=False)
        self.turn_multi(-1)
        self.assert_in_menu("16-02", editing=False)
        self.assert_ram(0xFF8DCC, bytes([50, 25, 50]))
        self.assert_fram(OVERRIDES, image[OVERRIDES : OVERRIDES + 12])
        self.assert_wdt_healthy()

    def test_shift_preview_and_page_toggle_between_page1_and_page2(self) -> None:
        self.assert_on_operating_screen()
        page1_labels = tuple(k.label for k in self.softkeys()[:3])
        self.assertEqual(page1_labels, ("WDH", "SFT", "DNF"))

        # On Page 1, holding [F] previews inverted "PG2" above [CLAR].
        with self.hold("F", hold_ms=560):
            self.assert_softkey(3, "PG2", inverted=True)
            self.assert_softkey(3, "PG2", inverted=True, board="panel")

        # [F] + [CLAR] flips to Page 2 default soft keys: SPL, SCP, NAR (no FPA1).
        self.chord("F", "CLAR")
        self.assert_on_operating_screen()
        self.assert_softkeys("SPL", "SCP", "NAR")
        self.assert_softkeys("SPL", "SCP", "NAR", board="panel")

        # On Page 2, holding [F] previews inverted "PG1" above [CLAR].
        with self.hold("F"):
            self.assert_softkey(3, "PG1", inverted=True)

        # Flipping back restores the original Page 1 soft keys.
        self.chord("F", "CLAR")
        self.assert_on_operating_screen()
        self.assert_softkeys(*page1_labels)

    def test_status_and_scope_do_not_accumulate_page_badges(self) -> None:
        self.chord("F", "CLAR")
        self.assert_softkey(1, "SCP")
        self.tap("B")
        self.advance(500)
        self.assertTrue(self.ram(0xFF202B)[0] & 2)
        # Scope can reuse the previous RX payload across multiple frames.
        self.assertLessEqual(
            self.operating_payload(board="panel")[56:76].count(b"\xa0P"), 1
        )

    def test_monitor_badge_and_f_list(self) -> None:
        self.chord("F", "CLAR")
        self.tap("F")
        self.turn_multi(3)  # MON
        self.long_hold("C")
        self.tap("C")
        self.assertEqual(
            self.operating_payload(board="panel")[68:76], b"\xc0MON\xa0P2 "
        )
        self.tap("F")  # close MON
        self.tap("F")  # open F-LIST
        self.assertEqual(
            self.operating_payload(board="panel")[68:76], b"\xc0MON" + bytes(4)
        )

    def test_active_page_persists_across_power_cycle(self) -> None:
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "NAR")
        # FRAM header: magic 'H' (0x48), active_page = 1.
        self.assert_fram(FRAM_SKP_BASE, bytes([0x48, 0x01]))

        self.power_cycle()
        self.assert_softkeys("SPL", "SCP", "NAR")
        with self.hold("F"):
            self.assert_softkey(3, "PG1", inverted=True)

    def test_tx_started_while_f_held_blocks_page_flip(self) -> None:
        self.cat("FA014200000;MD02;")
        before = self.fram(FRAM_SKP_BASE, 80), self.fram(0x16E, 3)
        with self.hold("F"):
            self.ptt()
            self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
            self.assertNotIn(b"\xa0P", self.operating_payload(board="panel")[56:76])
            self.tap("CLAR")
        self.ptt(False)
        self.assertEqual((self.fram(FRAM_SKP_BASE, 80), self.fram(0x16E, 3)), before)

    def _set_main_ram(self, addr: int, data: bytes) -> None:
        # RadioSim has no RAM setter. Locate MAIN RAM by content, not by offsets
        # into the simulator's private snapshot layout. Never persist the snapshot.
        snapshot = bytearray(self.sim.snapshot())
        base = 0xFF2000
        block = self.ram(base, 0x600)
        self.assertEqual(snapshot.count(block), 1)
        pos = snapshot.index(block) + addr - base
        snapshot[pos : pos + len(data)] = data
        self.sim.restore(bytes(snapshot))
        self.assert_ram(addr, data)

    def test_version_info_blocks_key_bus_preview_and_chord(self) -> None:
        # Isolate Version Info from the normal menu guard (which also blocks Shift).
        before = self.fram(FRAM_SKP_BASE, 80)
        self._set_main_ram(0xFF2045, bytes([self.ram(0xFF2045)[0] | 2]))
        with self.hold("F"):
            self.assertTrue(self.ram(0xFF2045)[0] & 2)
            self.assertNotEqual(self.softkeys()[3].label, "PG2")
            self.tap("CLAR")
        self.assertEqual(self.fram(FRAM_SKP_BASE, 80), before)

    def test_page_flip_closes_width_bar(self) -> None:
        self.assert_softkey(0, "WDH")
        self.tap("A")
        self.assertTrue(self.ram(0xFF2031)[0] & 8)
        self.assertNotEqual(self.ram(0xFF247E, 2), bytes(2))
        timer = self.ram(0xFF247E, 2)
        self.tap("F")  # stock dismisses the bar on the first press
        with self.hold("F"):
            self.assert_softkey(3, "PG2", inverted=True)
            # Re-arm the auxiliary bar between the two keys of the chord.
            self._set_main_ram(0xFF247E, timer)
            self._set_main_ram(0xFF2031, bytes([self.ram(0xFF2031)[0] | 8]))
            self.tap("CLAR")
        self.assert_fram(FRAM_SKP_BASE, bytes([0x48, 1]))
        self.assertFalse(self.ram(0xFF2031)[0] & 8)
        self.assert_ram(0xFF247E, bytes(2))

    def test_plain_clar_remains_stock_and_does_not_flip_pages(self) -> None:
        page1_labels = tuple(k.label for k in self.softkeys()[:3])
        self.tap("CLAR")
        self.assert_on_operating_screen()
        self.assert_softkeys(*page1_labels, "CLA", board="panel")
        payload = self.operating_payload(board="panel")
        self.assertTrue(payload[6] & 0x80)
        self.assertEqual(payload[72:76], b"\xa0P1 ")

    def test_per_mode_page1_switching_and_universal_page2_immunity(self) -> None:
        # Seed distinct banks for SSB, CW, DATA, FM and universal P2.
        # 9=SFT, 13=SCP, 8=NB; 0=TNR, 20=KEY/BK-IN(24=BKI), 18=MOX;
        # 10=WDH, 15=DNR, 3=MON; 1=VOX, 4=SPL, 2=DMR
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(
            0,
            ssb=(9, 13, 8),  # SFT, SCP, NB
            cw=(20, 22, 23),  # SPD, KYP(KP), ZIN (let's assert exact IDs in RAM!)
            data=(10, 11, 12),  # WDH, NCH, CNT
            fm=(0, 1, 4),  # TNR, VOX, SPL
            p2=(10, 15, 3),  # WDH, DNR, MON
        )
        # Put a CW-only Menu override on CW A (slot 3 -> 16-03 HFP).
        image[OVERRIDES + 12 : OVERRIDES + 16] = record(3, 0x86)
        self.sim.load_fram(bytes(image))
        self.power_cycle()

        # Boot in SSB: SSB P1 active.
        self.cat("MD02;")
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((9, 13, 8)))
        self.assert_softkeys("SFT", "SCP", "NB", board="panel")

        # Switch to CW -> immediate CW P1 bank + CW A Menu label HFP!
        self.cat("MD03;")
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((20, 22, 23)))
        self.assert_softkey(0, "HFP", board="panel")
        # Menu browse hint in CW says "CW:  A B C".
        self.long_hold("F", hold_ms=2250)
        self.advance(1000)
        self.assert_header("CW:  A B C")
        self.tap("F")

        # Switch to DATA-U -> DATA P1 bank (no CW override leaks!).
        self.cat("MD0C;")
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((10, 11, 12)))
        self.assert_softkeys("WDH", "NCH", "MTR", board="panel")

        # Switch to FM -> FM P1 bank.
        self.cat("MD04;")
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((0, 1, 4)))
        self.assert_softkeys("TNR", "VOX", "SPL", board="panel")

        # Flip to universal Page 2, then cycle modes: Page 2 MUST stay active!
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "DNR", "MON", board="panel")
        for cmd in ("MD02;", "MD03;", "MD0C;", "MD01;"):
            self.cat(cmd)
            self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((10, 15, 3)))
            self.assert_softkeys("WDH", "DNR", "MON", board="panel")

        # Flip back to Page 1 while in LSB (class 0): loads SSB P1, NOT FM!
        self.chord("F", "CLAR")
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((9, 13, 8)))
        self.assert_softkeys("SFT", "SCP", "NB", board="panel")
        self.assert_wdt_healthy()

    def test_nondestructive_migration_from_v1_and_modekeys(self) -> None:
        # 1) Migrate from softkey-pages 1.x (0x5807 + 0x5B80) without writing 0x5BA0,
        #    preserving an unflipped F-LIST edit (stock FRAM 0x16E..0x170) on active P1.
        v1_bank = bytes(
            [0x50, 0, 0, 1, 4, 10, 15, 3]
        )  # stale P1=TNR/VOX/SPL, P2=WDH/DNR/MON
        v1_recs = bytearray(b"\xff" * 24)
        v1_recs[0:4] = record(0, 0x86)  # old P1 A -> HFP
        v1_recs[16:20] = record(4, 0x84)  # old P2 B -> PWR
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 80] = b"\xff" * 80
        image[LEGACY_V1_BASE : LEGACY_V1_BASE + 8] = v1_bank
        image[LEGACY_V1_OVERRIDES : LEGACY_V1_OVERRIDES + 24] = v1_recs
        # Simulate user having edited P1 B from VOX (1) to NB (8) in F-LIST without flipping.
        image[0x16E] = 0
        image[0x16F] = 8
        image[0x170] = 4
        self.sim.load_fram(bytes(image))
        self.power_cycle()

        # Boot + mode switch stay purely in RAM (non-destructive) and preserve live NB on B!
        self.assert_fram(FRAM_SKP_BASE, b"\xff" * 80)
        self.assert_softkeys("HFP", "NB", "SPL", board="panel")
        self.cat("MD03;")  # CW also received replicated P1 A override + live NB / SPL
        self.assert_softkeys("HFP", "NB", "SPL", board="panel")
        self.assert_fram(FRAM_SKP_BASE, b"\xff" * 80)
        # First real mutation (flip to P2) flushes 0x5BA0..0x5BEF and preserves legacy FRAM.
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "HSP", "MON", board="panel")
        self.assert_fram(FRAM_SKP_BASE, bytes([0x48, 1]))
        self.assert_fram(OVERRIDES + 13 * 4, record(13, 0x84))
        self.assert_fram(LEGACY_V1_BASE, v1_bank)
        self.assert_fram(LEGACY_V1_OVERRIDES, bytes(v1_recs))

        # 2) Migrate from upstream modekeys 1.0 (0x5600) when 0x5BA0 and 0x5807 are empty.
        mk_bank = bytes([0x4D, 0, 9, 13, 8, 20, 22, 23, 10, 11, 12, 0, 1, 4])
        image2 = bytearray(self.sim.fram_bytes())
        image2[FRAM_SKP_BASE : FRAM_SKP_BASE + 80] = b"\xff" * 80
        image2[LEGACY_V1_BASE : LEGACY_V1_BASE + 8] = b"\xff" * 8
        image2[LEGACY_V1_OVERRIDES : LEGACY_V1_OVERRIDES + 24] = b"\xff" * 24
        image2[LEGACY_MK_BASE : LEGACY_MK_BASE + 14] = mk_bank
        self.sim.load_fram(bytes(image2))
        self.power_cycle()

        self.cat("MD02;")
        self.assert_softkeys("SFT", "SCP", "NB", board="panel")
        self.cat("MD04;")
        self.assert_softkeys("TNR", "VOX", "SPL", board="panel")
        self.assert_fram(FRAM_SKP_BASE, b"\xff" * 80)
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "NAR", board="panel")
        self.assert_fram(FRAM_SKP_BASE, bytes([0x48, 1]))
        self.assert_fram(LEGACY_MK_BASE, mk_bank)
        self.assert_wdt_healthy()


class PagesCATTests(RadioTestCase):
    patches = ("key-bus", "display-bus", "menu-favorites", "softkey-pages")

    def check_binding(self, dest, value, *, write_bytes=0):
        writes = self.sim.status().fram_write_count
        reply = f"FK01V,{dest},{value};"
        self.assert_cat(f"FK01Q,{dest},{value};", f"FK01Q,{dest},{value},Y;")
        for _ in range(2):
            self.assert_cat(f"FK01W,{dest},{value};", reply)
            self.assert_cat(f"FK01R,{dest};", reply)
        self.assertEqual(self.sim.status().fram_write_count, writes + write_bytes)

    def test_fk_pages_active_and_inactive_then_restart(self):
        image = bytearray(self.sim.fram_bytes())
        # Default no-op reads/writes write zero FRAM bytes.
        self.check_binding("PAGES,P2A", "FUNC:04")
        self.check_binding("PAGES,P2B", "FUNC:13")
        self.check_binding("PAGES,P2C", "FUNC:07")
        self.check_binding("MODEKEYS,SSBA", "FUNC:10")
        self.check_binding("MODEKEYS,CWA", "FUNC:30")
        self.check_binding("MODEKEYS,DATAA", "FUNC:06")
        self.check_binding("MODEKEYS,FMA", "FUNC:39")
        self.assertEqual(self.sim.fram_bytes(), image)
        # First active write: initial 80-byte hybrid flush + 3 B stock sync + stock word (2 B) + bank byte (1 B)!
        self.check_binding("MODEKEYS,SSBA", "FUNC:08", write_bytes=86)
        image[0x16E:0x171] = bytes((8, 9, 16))
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(
            0,
            ssb=(8, 9, 16),
            cw=(30, 31, 32),
            data=(6, 12, 9),
            fm=(39, 36, 37),
        )
        self.assertEqual(self.sim.fram_bytes(), image)
        # Subsequent inactive bank writes touch only 1 byte each!
        self.check_binding("PAGES,P2B", "FUNC:00", write_bytes=1)
        image[FRAM_SKP_BASE + 2 + 13] = 0
        self.check_binding("PAGES,P2C", "FUNC:18", write_bytes=1)
        image[FRAM_SKP_BASE + 2 + 14] = 18
        self.check_binding("MODEKEYS,CWC", "FUNC:04", write_bytes=1)
        image[FRAM_SKP_BASE + 2 + 5] = 4
        self.check_binding("MODEKEYS,SSBB", "MENU:1603", write_bytes=4)
        image[OVERRIDES + 4 : OVERRIDES + 8] = record(1, 0x86)
        self.check_binding("MODEKEYS,CWA", "MENU:1601", write_bytes=4)
        image[OVERRIDES + 12 : OVERRIDES + 16] = record(3, 0x84)
        self.assertEqual(self.sim.fram_bytes(), image)
        self.assert_softkeys("NB", "HFP", "DNF", board="panel")
        self.power_cycle()
        self.assert_softkeys("NB", "HFP", "DNF", board="panel")
        # Switch to CW to confirm CW P1 got its cross-mode Menu + FUNC writes!
        self.cat("MD03;")
        self.assert_softkeys("HSP", "ZIN", "SPL", board="panel")
        self.cat("MD02;")
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "TNR", "MOX", board="panel")
        self.check_binding("MODEKEYS,SSBB", "FUNC:09", write_bytes=4)
        self.check_binding("PAGES,P2C", "MENU:1601", write_bytes=4)
        # Clearing P2C override + writing FUNC:03: stock word (2 B) + bank byte (1 B) + 4 B clear = 7 B.
        self.check_binding("PAGES,P2C", "FUNC:03", write_bytes=7)
        self.check_binding("MODEKEYS,SSBA", "FUNC:10", write_bytes=1)
        self.assert_softkeys("SPL", "TNR", "MON", board="panel")
        self.power_cycle()
        self.assert_softkeys("SPL", "TNR", "MON", board="panel")
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "SFT", "DNF", board="panel")
        self.assert_wdt_healthy()

    def test_fk_pages_bounded_discovery_and_busy_precedence(self):
        image = self.sim.fram_bytes()
        writes = self.sim.status().fram_write_count
        self.assert_cat("FK01C,01;", "FK01C,01,MODEKEYS,FFF,02;")
        self.assert_cat("FK01C,02;", "FK01C,02,PAGES,038,03;")
        self.assert_cat("FK01C,03;", "FK01C,03,END;")
        self.assert_cat("FK01C,04;", "FK01E,CURSOR;")
        for dest in (
            "MODEKEYS,SSBA",
            "MODEKEYS,CWB",
            "MODEKEYS,DATAC",
            "MODEKEYS,FMA",
            "PAGES,P2A",
            "PAGES,P2B",
            "PAGES,P2C",
        ):
            self.assert_cat(f"FK01A,{dest},000;", f"FK01A,{dest},000,END;")
            self.assert_cat(f"FK01A,{dest},999;", "FK01E,CURSOR;")
        blocked = VECTORS["blocked"]
        self.assert_cat(blocked["request"], "FK01E,SLOT;")
        self.assert_cat("FK01W,MODEKEYS,SSBB,TOOL:PROFL;", blocked["error"])
        for action in (
            "MENU:0001",
            "MENU:1624",
            "FUNC:43",
            "FUNC:99",
            "TOOL:NEW",
            "PAGE:MODS",
        ):
            self.assert_cat(
                f"FK01Q,MODEKEYS,SSBB,{action};", f"FK01Q,MODEKEYS,SSBB,{action},N;"
            )
            self.assert_cat(f"FK01W,MODEKEYS,SSBB,{action};", "FK01E,VALUE;")
        for slot in ("A", "P1", "P1A", "P1B", "P1C", "P1D", "P0A", "P2CC", "P3C"):
            self.assert_cat(f"FK01W,PAGES,{slot},FUNC:00;", "FK01E,SLOT;")
        for slot in ("FOO", "SSBD", "P2A", "CWAA"):
            self.assert_cat(f"FK01W,MODEKEYS,{slot},FUNC:00;", "FK01E,SLOT;")
        with self.hold("F"):
            for body in (
                "C,00",
                "A,PAGES,P2C,000",
                "R,MODEKEYS,SSBA",
                "Q,MODEKEYS,SSBB,MENU:0101",
                "W,MODEKEYS,SSBC,FUNC:18",
                "W,PAGES,P2A,MENU:1603",
                "R,PAGES,P1A",
            ):
                self.assert_cat(f"FK01{body};", "FK01E,BUSY;")
            self.assert_cat("FK01W,PAGES,P3A,MENU:123;", "FK01E,FORMAT;")
        self.assertEqual(self.sim.fram_bytes(), image)
        self.assertEqual(self.sim.status().fram_write_count, writes)

    def test_fk_pages_panel_rebind_is_live_before_snapshot(self):
        self.chord("F", "CLAR")
        saved = self.fram(FRAM_SKP_BASE, 20)
        self.check_binding("PAGES,P2B", "MENU:1603", write_bytes=4)
        self.tap("F")
        self.assert_in_flist()
        self.assert_cat("FK01W,MODEKEYS,SSBA,FUNC:18;", "FK01E,BUSY;")
        self.long_hold("B")
        self.assert_cat("FK01R,PAGES,P2B;", "FK01V,PAGES,P2B,FUNC:00;")
        expected_saved = bytearray(saved)
        expected_saved[2 + 13] = 0
        self.assert_fram(FRAM_SKP_BASE, bytes(expected_saved))
        self.check_binding("MODEKEYS,SSBB", "FUNC:10", write_bytes=1)
        self.power_cycle()
        self.assert_cat("FK01R,PAGES,P2B;", "FK01V,PAGES,P2B,FUNC:00;")
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu("01-01", editing=False)
        self.tap("B")
        self.assert_cat("FK01W,PAGES,P2B,FUNC:10;", "FK01E,BUSY;")
        self.tap("B")
        self.tap("F")
        self.assert_cat("FK01R,PAGES,P2B;", "FK01V,PAGES,P2B,MENU:0101;")
        self.chord("F", "CLAR")
        self.assert_cat("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:10;")
        self.check_binding("PAGES,P2B", "FUNC:03", write_bytes=5)
        self.assert_fram(OVERRIDES + 13 * 4, b"\xff" * 4)
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "MON", "NAR", board="panel")
        self.assert_wdt_healthy()

    def test_fk_pages_unavailable_unknown_and_damaged_records_on_upgrade(self):
        image = bytearray(self.sim.fram_bytes())
        # Corrupt hybrid bank + damaged SSB records + valid unavailable MODS P2 records.
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = (
            b"H\x01\x01\x02\xff" + b"\x04" * 12 + b"\xff\xff\xff"
        )
        image[OVERRIDES : OVERRIDES + 12] = b"K\x00\x86\x00M\x01\xa1\x00M\x02\xfe\x01"
        for slot, code in enumerate((0xA0, 0xA1, 0xA2), 12):
            image[OVERRIDES + 4 * slot : OVERRIDES + 4 * slot + 4] = bytes(
                [ord("M"), slot, code, code ^ 255]
            )
        # Note: invalid bank byte 0xff at 0x5ba4 triggers fresh seed; instead test
        # valid header with damaged records directly.
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(
            0, ssb=(9, 13, 8), cw=(9, 13, 8), data=(9, 13, 8), fm=(9, 13, 8)
        )
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.assert_softkeys("SFT", "N/A", "N/A", board="panel")
        before = bytearray(self.sim.fram_bytes())
        writes = self.sim.status().fram_write_count
        self.assert_cat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,FUNC:09;")
        self.assert_cat("FK01R,MODEKEYS,SSBB;", "FK01E,SAVE;")
        self.assert_cat("FK01R,MODEKEYS,SSBC;", "FK01E,SAVE;")
        for bank, slot, _, _, request, reply in VECTORS["bindings"]:
            if bank == "pages":
                self.assert_cat(f"FK01R,PAGES,{slot};", reply)
                self.assert_cat(request, "FK01E,VALUE;")
        self.assertEqual(self.sim.fram_bytes(), before)
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.check_binding("MODEKEYS,SSBB", "MENU:1603", write_bytes=4)
        self.check_binding("MODEKEYS,SSBC", "FUNC:08", write_bytes=4)
        before[OVERRIDES + 4 : OVERRIDES + 12] = record(1, 0x86) + b"\xff" * 4
        self.assertEqual(self.sim.fram_bytes(), before)
        # Clearing P2C MODS + setting FUNC:00: 1 B bank byte + 4 B clear = 5 B.
        self.check_binding("PAGES,P2C", "FUNC:00", write_bytes=5)
        self.power_cycle()
        self.assert_softkeys("SFT", "HFP", "NB", board="panel")
        self.chord("F", "CLAR")
        self.assert_softkeys("N/A", "N/A", "TNR", board="panel")
        self.assert_wdt_healthy()

    def test_fk_pages_every_stock_action_and_all_fifteen_overrides(self):
        menus = [
            f"MENU:{section:02}{row:02}"
            for section, count in enumerate(STOCK["menu_counts"], 1)
            for row in range(1, count + 1)
        ]
        slots = [
            *(f"MODEKEYS,{m}{k}" for m in ("SSB", "CW", "DATA", "FM") for k in "ABC"),
            *(f"PAGES,P2{k}" for k in "ABC"),
        ]
        image = bytearray(self.sim.fram_bytes())
        live = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
        active = self.ram(0xFF241C)
        for index, action in enumerate(menus):
            n = index % 15
            dest = slots[n]
            self.assert_cat(
                f"FK01Q,{dest},{action};",
                f"FK01Q,{dest},{action},Y;",
                wait_ms=80,
            )
            self.assert_cat(
                f"FK01W,{dest},{action};",
                f"FK01V,{dest},{action};",
                wait_ms=80,
            )
            if image[FRAM_SKP_BASE] != ord("H"):
                image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(
                    0,
                    ssb=(10, 9, 16),
                    cw=(30, 31, 32),
                    data=(6, 12, 9),
                    fm=(39, 36, 37),
                )
                image[0x16E:0x171] = live
            image[OVERRIDES + n * 4 : OVERRIDES + n * 4 + 4] = record(n, index)
            self.assertEqual(self.sim.fram_bytes(), image)
        for code in STOCK["functions"].values():
            value = f"FUNC:{code:02}"
            self.assert_cat(
                f"FK01Q,MODEKEYS,SSBC,{value};",
                f"FK01Q,MODEKEYS,SSBC,{value},Y;",
                wait_ms=80,
            )
            self.assert_cat(
                f"FK01W,MODEKEYS,SSBC,{value};",
                f"FK01V,MODEKEYS,SSBC,{value};",
                wait_ms=80,
            )
            image[OVERRIDES + 8 : OVERRIDES + 12] = b"\xff" * 4
            image[0x170] = code
            image[FRAM_SKP_BASE + 2 + 2] = code
            self.assertEqual(self.sim.fram_bytes(), image)
            self.assert_ram(0xFF241C, active)
            self.assertFalse(self.dsp().tx_active)
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()


class SoftkeyPagesMenuBusTests(RadioTestCase):
    """End-to-end Menu 19-xx bindings on softkey-pages with menu-bus + menu-favorites."""

    patches = (
        "key-bus",
        "display-bus",
        "menu-bus",
        "swr-tone",  # 19-02 (slot 1 -> live 159)
        "swr-hold",  # 19-08 (slot 7 -> live 160)
        "menu-favorites",
        "softkey-pages",
    )
    contract_overlays = (
        ContractOverlaySpec(
            name="softkey-pages:menu-probe",
            code_ranges=((0x52000, 0x521B8),),
            ram_ranges=((0xFF8FFC, 0xFF9000),),
            fram_ranges=((0x5CF0, 0x5CF4),),
        ),
    )

    @classmethod
    def stack_images(cls, session):
        main, panel = session.build_stack(cls.patches, cls.upstream_patches)
        image, written = bytearray(main), bytearray(len(main))
        spec = read_spec(MENU_PROBE)
        with tempfile.TemporaryDirectory() as tmp:
            for region in link_target(
                spec.targets["main"],
                spec.root,
                binutils_dir(),
                None,
                Path(tmp) / "probe",
            ):
                _apply_region_checked(
                    image, written, region, board="main", owner=spec.root.name
                )
        return bytes(image), panel

    def test_double_tap_bind_plain_label_live_recall_ro_browse_and_cat_fkb1(self):
        # 1. Open Menu at 18-03 -> scroll to 19-08 (editable, slot_k=7, live=160).
        image = bytearray(self.sim.fram_bytes())
        image[0x156] = 0x9E  # 18-03
        image[0x157] = 3
        self.sim.load_fram(bytes(image))
        self.power_cycle()

        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu("18-03", editing=False)
        self.turn_multi(1)  # 159 = 19-02 (swr-tone)
        self.turn_multi(1)  # 160 = 19-08 (swr-hold)
        self.assert_in_menu(160, editing=False)

        # Tap A -> prompt "SSB A?A=OK"; tap A again -> "SSB A DONE", writes ['B', 0, 7, ~7].
        self.tap("A")
        row = self.ram(0xFF8CD7)[0]
        self.assertEqual(self.panel_ram(0xFF2A91 + row * 50, 10), b"SSB A?A=OK")
        self.tap("A")
        self.assertEqual(self.panel_ram(0xFF2A91 + row * 50, 10), b"SSB A DONE")
        self.assert_fram(OVERRIDES, bytes([ord("B"), 0, 7, 7 ^ 0xFF]))

        # Scroll to 19-96 READ_ONLY probe (19-91=161, 19-93=162, 19-95=163, 19-96=164).
        for _ in range(4):
            self.turn_multi(1)
        self.assert_in_menu(164, editing=False)

        # Long-hold B on 19-96 passes through softkey-pages to menu-favorites!
        self.long_hold("B", hold_ms=1100)
        self.assert_fram(0x5800, b"F\xcf\x9f\xca")
        self.assert_fram(0x5BF0, bytes([ord("B"), 0xFF, 95, 0xFF]))

        # Double-tap C on 19-96 (RO) -> binds ['B', 2, 95, ~95] on SSB [C].
        self.tap("C")
        self.tap("C")
        self.assert_fram(OVERRIDES + 8, bytes([ord("B"), 2, 95, 95 ^ 0xFF]))

        # 2. Exit Menu: plain soft-key labels show "19-08" on A and "19-96" on C.
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_softkeys("19-08", "SFT", "19-96", "CLA", board="panel")

        # 3. Tap A on RX -> FMB1 opens live overlay for editable 19-08, turn MULTI edits & commits!
        before_val = self.cat("EX1908;")
        self.tap("A")
        self.assert_toast("SWR HOLD", board="panel")
        self.turn_multi(1)
        after_val = self.cat("EX1908;")
        self.assertNotEqual(after_val, before_val)
        self.tap("MULTI")
        self.assert_no_toast(board="panel")

        # 4. Tap C on RX -> FMB1 falls back to Menu browse on READ_ONLY 19-96 (live 164).
        self.tap("C")
        self.assert_in_menu(164, editing=False)
        self.tap("F")
        self.assert_on_operating_screen()

        # 5. CAT FK v1 (FKB1) reads and writes MENU:19XX on MODEKEYS and PAGES.
        self.assert_cat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,MENU:1908;")
        self.assert_cat("FK01R,MODEKEYS,SSBC;", "FK01V,MODEKEYS,SSBC,MENU:1996;")
        self.assert_cat("FK01Q,PAGES,P2A,MENU:1902;", "FK01Q,PAGES,P2A,MENU:1902,Y;")
        self.assert_cat("FK01W,PAGES,P2A,MENU:1902;", "FK01V,PAGES,P2A,MENU:1902;")
        self.assert_fram(OVERRIDES + 12 * 4, bytes([ord("B"), 12, 1, 1 ^ 0xFF]))
        self.assert_cat("FK01R,PAGES,P2A;", "FK01V,PAGES,P2A,MENU:1902;")

        # Uninstalled slot 19-01 rejected on Q/W; clearing via F-LIST restores stock key.
        self.assert_cat("FK01Q,PAGES,P2A,MENU:1901;", "FK01Q,PAGES,P2A,MENU:1901,N;")
        self.assert_cat("FK01W,PAGES,P2A,MENU:1901;", "FK01E,VALUE;")
        self.assert_cat("FK01W,MODEKEYS,SSBA,FUNC:10;", "FK01V,MODEKEYS,SSBA,FUNC:10;")
        self.assert_fram(OVERRIDES, b"\xff" * 4)
        self.assert_softkey(0, "WDH", board="panel")
        self.assert_wdt_healthy()


class SoftkeyPagesMenuBusNoFavTests(RadioTestCase):
    """Menu 19-xx on softkey-pages WITHOUT menu-favorites falls back to Menu browse."""

    patches = (
        "key-bus",
        "menu-bus",
        "swr-tone",  # 19-02 (slot 1 -> live 159)
        "swr-hold",  # 19-08 (slot 7 -> live 160)
        "softkey-pages",
    )

    def test_recall_without_menu_favorites_opens_menu_browse(self):
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_SKP_BASE : FRAM_SKP_BASE + 20] = hybrid_header(0, (10, 9, 16))
        image[OVERRIDES : OVERRIDES + 8] = bytes(
            [ord("B"), 0, 7, 7 ^ 0xFF, ord("B"), 1, 5, 5 ^ 0xFF]
        )
        self.sim.load_fram(bytes(image))
        self.power_cycle()

        # Slot A = installed 19-08 -> "19-08"; slot B = uninstalled 19-06 -> "N/A".
        self.assert_softkeys("19-08", "N/A", "DNF", "CLA", board="panel")

        # Tapping uninstalled slot B stays inert on operating screen (never runs SFT).
        self.tap("B")
        self.assert_on_operating_screen()

        # Tapping installed slot A opens Menu browse directly on 19-08 (live=160).
        self.tap("A")
        self.assert_in_menu(160, editing=False)
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()
