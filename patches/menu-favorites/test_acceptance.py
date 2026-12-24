"""Acceptance tests for patches/menu-favorites on the full dual-MCU simulator."""

from __future__ import annotations

import json
import tempfile
import tomllib
import unittest
from pathlib import Path

from tools.acceptance import (
    MAIN_SOFT_KEY_ASSIGNMENTS,
    OP_OFF_TOAST_CENTER,
    EmbeddedMainStack,
    RadioTestCase,
    _apply_region_checked,
    patch_regions,
    read_upstream_patch,
)
from tools.acceptance_contracts import ContractOverlaySpec
from tools.patchbuild import ROOT, binutils_dir, link_target, read_spec

FIXTURES = Path(__file__).parents[2] / "tests/fixtures/fk-v1"
MENU_PROBE = ROOT / "tests/acceptance/menu-probe/fixture.toml"
VECTORS = json.loads((FIXTURES / "vectors.json").read_text())
STOCK = tomllib.loads((FIXTURES / "actions.toml").read_text())["stock"]
FRAM_KEYS = 0x16E
FRAM_FAV_BASE = 0x5800
FRAM_FAV_MB_BASE = 0x5BF0
POWER_TITLES = (
    "HF SSB PWR",
    "HF AM PWR",
    "HF PWR",
    "50M SSB PWR",
    "50M AM PWR",
    "50M PWR",
)


class LiveFavorites:
    def seed_live_favorites(self):
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = b"F\x0c\x84\x62"
        self.sim.load_fram(bytes(image))
        self.power_cycle()

    def assert_choice(self, title, value):
        self.assert_on_operating_screen()
        self.assert_toast(title, board="panel")
        pos = OP_OFF_TOAST_CENTER
        self.assertEqual(
            self.operating_payload(board="panel")[pos : pos + 28],
            title.encode().ljust(14) + value.ljust(14),
        )

    def test_default_choices_match_stock_editor_and_panel(self):
        # Walk both ends and every choice via normal Menu edit, then replay
        # the same turns via Shift. Read the two packed bytes, not CAT MD
        # (which reports VFO mode, not the global BFO setting).
        for key, index, title, maximum in (
            ("A", 0x0C, "KEYER TYPE", 5),
            ("C", 0x62, "SSB BFO", 2),
        ):
            with self.subTest(title=title):
                self.sim.restore(self._boot_snapshot)
                image = bytearray(self.sim.fram_bytes())
                image[0x156] = index
                self.sim.load_fram(bytes(image))
                self.power_cycle()
                self.long_hold("F", hold_ms=2250)
                self.assert_in_menu(index, editing=False)
                self.tap("MULTI")
                self.assert_in_menu(index, editing=True)
                reference = []
                for step in [0] + [-1] * (maximum + 1) + [1] * (maximum + 1) + [-1]:
                    if step:
                        self.turn_multi(step)
                    row = self.ram(0xFF8CD7)[0]
                    field = self.panel_ram(0xFF2A91 + 50 * row + 10, 35)
                    self.assertEqual(field[:20].strip(), title.encode())
                    value = field[20:].rstrip()
                    self.assertTrue(0 < len(value) <= 14)
                    reference.append((step, self.ram(0xFF8D6C, 2), value))
                self.assertEqual(len({v for _, _, v in reference}), maximum + 1)

                self.sim.restore(self._boot_snapshot)
                self.seed_live_favorites()
                cursor = self.ram(0xFF8CD6, 2)
                # Shift MULTI seeds its own dial record on first F preview.
                # Isolate recall, including release, from that earlier event.
                with self.hold("F"):
                    before = self.sim.fram_bytes()
                    self.tap(key)
                previous = None
                for step, expected, value in reference:
                    if step:
                        old = self.lcd()
                        self.turn_multi(step)
                        if value != previous:
                            self.assert_lcd_changed(old, region=(36, 28, 88, 9))
                    else:
                        self.assertEqual(self.sim.fram_bytes(), before)
                    self.assert_choice(title, value)
                    self.assert_ram(0xFF8D6C, expected)
                    self.assert_ram(0xFF8CD6, cursor)
                    previous = value
                self.tap("MULTI")
                self.power_cycle()
                self.assert_ram(0xFF8D6C, reference[-1][1])
                self.assert_ram(0xFF8CD6, cursor)
                self.chord("F", key)
                self.assert_choice(title, reference[-1][2])
                self.assert_wdt_healthy()

    def test_choice_cancel_timeout_and_tx_never_edit(self):
        self.seed_live_favorites()
        original = self.ram(0xFF8D6C, 2)
        with self.hold("F"):
            before = self.sim.fram_bytes()
            self.tap("A")
        self.assert_choice("KEYER TYPE", b"ELEKEY-B")
        self.tap("F")
        self.assert_ram(0xFF9060, bytes(4))
        self.chord("F", "C")
        self.assert_choice("SSB BFO", b"AUTO")
        self.advance(3200)
        self.assert_ram(0xFF9060, bytes(4))
        self.assertEqual(self.sim.fram_bytes(), before)
        self.cat("FA014200000;")
        self.chord("F", "C")
        self.ptt(True)
        self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
        self.assert_ram(0xFF9060, bytes(4))
        self.turn_multi(-1)
        self.ptt(False)
        self.turn_multi(-1)
        self.assert_ram(0xFF8D6C, original)
        self.assert_wdt_healthy()

    def assert_power(self, title, watts):
        self.assert_on_operating_screen()
        self.assert_toast(title, board="panel")
        pos = OP_OFF_TOAST_CENTER
        payload = self.operating_payload(board="panel")
        self.assertEqual(
            payload[pos : pos + 28], f"{title:14}{str(watts) + 'W':14}".encode()
        )
        self.assert_ram(0xFF8DCC + POWER_TITLES.index(title), bytes([watts]))

    def test_release_turn_dismiss_and_restore_cursor(self):
        self.seed_live_favorites()
        cursor = self.ram(0xFF8CD6, 2)
        favorites = self.fram(FRAM_FAV_BASE, 4)
        self.chord("F", "B")
        self.assert_power("HF SSB PWR", 50)
        self.assert_fram(FRAM_FAV_BASE, favorites)
        for step, watts in ((-1, 49), (-1, 48), (1, 49)):
            before = self.lcd()
            self.turn_multi(step)
            self.assert_power("HF SSB PWR", watts)
            self.assert_lcd_changed(before, region=(36, 28, 88, 9))
            self.assert_cat("PC;", f"PC{watts:03};")
            self.assert_ram(0xFF8CD6, cursor)
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assertIsNone(self.toast(board="panel"))
        self.turn_multi(1)
        self.assert_cat("PC;", "PC049;")
        self.power_cycle()
        self.assert_cat("EX1601;", "EX1601049;")
        self.assert_ram(0xFF8CD6, cursor)
        self.assert_fram(FRAM_FAV_BASE, favorites)
        self.assert_wdt_healthy()

    def test_limits_timeout_and_next_f_tap(self):
        self.seed_live_favorites()
        self.chord("F", "B")
        # RadioSim factory defaults select the 50 W variant. Let the stock
        # editor decide both limits; don't assume the same cap on hardware.
        for step, watts in ((1, 50), (-46, 5), (-1, 5), (1, 6)):
            self.turn_multi(step)
            self.assert_power("HF SSB PWR", watts)
        self.advance(2200)
        self.assert_power("HF SSB PWR", 6)
        self.advance(1100)
        self.assertIsNone(self.toast(board="panel"))
        self.turn_multi(1)
        self.assert_cat("PC;", "PC006;")
        self.tap("F")
        self.assert_in_flist()
        self.assert_wdt_healthy()

    def test_tx_cancels_without_rearming_on_rx(self):
        self.seed_live_favorites()
        self.cat("FA014200000;")
        self.chord("F", "B")
        self.assert_power("HF SSB PWR", 50)
        self.ptt(True)
        self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
        self.assert_ram(0xFF9060, bytes(4))
        self.turn_multi(-1)
        self.assert_ram(0xFF8DCC, bytes([50]))
        self.ptt(False)
        self.turn_multi(-1)
        self.assert_cat("PC;", "PC050;")
        self.assertIsNone(self.toast(board="panel"))
        self.assert_wdt_healthy()


class EmbeddedPowerTests(EmbeddedMainStack, LiveFavorites, RadioTestCase):
    patches = (*EmbeddedMainStack.patches, "panel-relay")

    def test_all_six_named_power_keys_and_shift_are_independent(self):
        image = bytearray(self.sim.fram_bytes())
        # Seed hybrid 2.0 header + default banks + SSB P1 (0..2) and P2 (12..14) records.
        keys = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
        image[0x5BA0:0x5BB4] = (
            b"H\x00" + keys * 4 + bytes((10, 15, 3)) + b"\xff\xff\xff"
        )
        for i, slot in enumerate((0, 1, 2, 12, 13, 14)):
            start = 0x5BB4 + slot * 4
            index = 0x84 + i
            image[start : start + 4] = bytes([ord("K"), slot, index, index ^ 255])
        image[0x5800:0x5804] = b"F\x89\x85\x88"  # 50M PWR, HF AM, 50M AM
        image[0x156] = 0x35  # unrelated saved Menu cursor
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        cursor = self.ram(0xFF8CD6, 2)
        settings = bytearray(self.ram(0xFF8DCC, 6))
        for page in (0, 1):
            if page:
                self.chord("F", "CLAR")
            for i, key in enumerate("ABC"):
                slot = page * 3 + i
                before = self.sim.fram_bytes()
                self.tap(key)
                self.assert_power(POWER_TITLES[slot], settings[slot])
                self.assertEqual(self.sim.fram_bytes(), before)
                self.turn_multi(-1)
                settings[slot] -= 1
                self.assert_power(POWER_TITLES[slot], settings[slot])
                self.assert_ram(0xFF8DCC, bytes(settings))
                self.assert_ram(0xFF8CD6, cursor)
                self.tap("MULTI")
            # Shared Shift slots must never dispatch the page key or Shift MULTI.
            for key, slot in zip("ABC", (5, 1, 4), strict=True):
                self.chord("F", key)
                self.assert_power(POWER_TITLES[slot], settings[slot])
                self.turn_multi(-1)
                settings[slot] -= 1
                self.assert_power(POWER_TITLES[slot], settings[slot])
                self.assert_ram(0xFF8DCC, bytes(settings))
                self.tap("F")
        self.tap("B")
        self.assert_power("50M AM PWR", settings[4])
        self.advance(3200)
        self.assert_ram(0xFF9060, bytes(4))
        self.turn_multi(-1)
        self.assert_ram(0xFF8DCC, bytes(settings))
        self.power_cycle()
        self.assert_ram(0xFF8CD6, cursor)
        self.assert_ram(0xFF8DCC, bytes(settings))
        self.assert_softkeys("6SP", "6AP", "6PW", board="panel")
        self.cat("FA014200000;")
        self.tap("C")
        self.assert_power("50M PWR", settings[5])
        self.ptt(True)
        self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
        self.assert_ram(0xFF9060, bytes(4))
        self.turn_multi(-1)
        self.ptt(False)
        self.turn_multi(-1)
        self.assert_ram(0xFF8DCC, bytes(settings))
        self.assert_wdt_healthy()

    def test_plain_choices_on_both_pages_and_global_sideband(self):
        image = bytearray(self.sim.fram_bytes())
        keys = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
        image[0x5BA0:0x5BB4] = (
            b"H\x00" + keys * 4 + bytes((10, 15, 3)) + b"\xff\xff\xff"
        )
        for slot, index in ((0, 0x0C), (1, 0x62), (12, 0x62), (13, 0x0C)):
            start = 0x5BB4 + slot * 4
            image[start : start + 4] = bytes([ord("K"), slot, index, index ^ 255])
        image[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = b"F\x0c\x84\x62"
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.assert_softkeys("KEY", "BFO", "DNF", board="panel")
        saved = self.sim.fram_bytes()
        self.tap("A")
        self.assert_choice("KEYER TYPE", b"ELEKEY-B")
        self.assertEqual(self.sim.fram_bytes(), saved)
        self.turn_multi(1)
        self.assert_choice("KEYER TYPE", b"ELEKEY-Y")
        self.tap("MULTI")
        self.tap("B")
        self.assert_choice("SSB BFO", b"AUTO")
        self.turn_multi(-1)
        self.assert_choice("SSB BFO", b"LSB")
        self.tap("F")
        self.chord("F", "CLAR")
        self.cat("FA014200000;")
        self.power_cycle()
        self.assert_softkeys("BFO", "KEY", "MON", board="panel")
        self.tap("A")
        self.assert_choice("SSB BFO", b"LSB")
        self.turn_multi(1)
        self.assert_choice("SSB BFO", b"AUTO")
        self.tap("MULTI")
        self.tap("B")
        self.assert_choice("KEYER TYPE", b"ELEKEY-Y")
        self.tap("F")
        with self.hold("F"):
            self.tap("A")
            self.turn_multi(-1)
            self.assert_choice("KEYER TYPE", b"ELEKEY-B")
        self.assert_ram(0xFF8DCC, bytes([50, 25, 50]))
        self.assert_wdt_healthy()

    def test_other_page_exact_setting_even_with_f_still_down(self):
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(0x86)
        self.assert_in_menu("16-03", editing=False)
        self.long_hold("A")
        self.tap("F")
        self.assert_fram(FRAM_FAV_BASE, b"F\x86\xc5\xca")
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "NAR", board="panel")
        with self.hold("F", hold_ms=400):
            self.assert_softkey(0, "HFP", inverted=True, board="panel")
            self.tap("A")
            self.assert_power("HF PWR", 50)
            self.turn_multi(-1)
            self.assert_power("HF PWR", 49)
        self.turn_multi(-2)
        self.assert_power("HF PWR", 47)
        self.assert_cat("EX1603;", "EX1603047;")
        self.assert_cat("PC;", "PC050;")  # SSB; the Shift MULTI binding didn't run
        self.tap("F")
        self.assert_on_operating_screen()
        self.assertIsNone(self.toast(board="panel"))
        self.cat("MD03;")
        self.assert_cat("PC;", "PC047;")
        self.power_cycle()
        self.assert_cat("PC;", "PC047;")
        self.assert_cat("EX1601;", "EX1601050;")
        self.chord("F", "A")
        self.assert_power("HF PWR", 47)
        self.assert_wdt_healthy()

    def test_return_to_stock_monitor_focus(self):
        self.seed_live_favorites()
        self.assert_cat("FK01W,PAGES,P2C,FUNC:03;", "FK01V,PAGES,P2C,FUNC:03;")
        self.chord("F", "CLAR")
        self.tap("C")
        self.assert_toast("MONITOR", board="panel")
        self.tap("F")  # stock closes the existing box first
        monitor = self.ram(0xFF8CE6)[0]
        self.chord("F", "B")
        self.assert_power("HF SSB PWR", 50)
        self.turn_multi(-1)
        self.assert_power("HF SSB PWR", 49)
        self.assert_ram(0xFF8CE6, bytes([monitor]))
        self.tap("MULTI")
        self.turn_multi(1)
        self.assert_toast("MONITOR", board="panel")
        self.assert_ram(0xFF8CE6, bytes([monitor + 1]))
        self.assert_cat("PC;", "PC049;")
        self.assert_wdt_healthy()

    def test_filled_identity_and_browse_only_version(self):
        self.assert_cat("VS;", self.vs_reply, wait_ms=500)
        image = bytearray(self.sim.fram_bytes())
        image[0x5800:0x5804] = b"F\x9c\x9b\x8a"  # MAIN, reset, SSB MIC GAIN
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        for key, item in (("A", "18-01"), ("B", "17-01"), ("C", "16-07")):
            self.chord("F", key)
            self.assert_in_menu(item, editing=False)
            self.assert_ram(0xFF9060, bytes(4))
            if key == "A":
                self.assertIn(b"0CC-000QW3", self.ram(0xFF254A, 385))
            self.tap("F")
        self.sim.cat_write("ZZPE089105;")
        self.wait_until(lambda: self.ram(0xFF254A) == b"\x71", timeout_ms=3000)
        self.assert_ram(0xFF255F, b"MAIN:0CC-000QW3+81CF")
        self.assertIn(b"LCD", self.ram(0xFF2587, 20))
        self.assert_wdt_healthy()


class MenuFavoritesAcceptanceTests(LiveFavorites, RadioTestCase):
    patches = ("key-bus", "display-bus", "menu-favorites")

    def test_all_power_slots_match_normal_menu_edit(self):
        # RadioSim's 50 W configuration: AM starts at 25 W but can reach 40 W.
        # The stock row supplies the reference text; use actual encoders for
        # the endpoints, reversals and the single/double digit transitions.
        for slot, title in enumerate(POWER_TITLES):
            with self.subTest(title=title):
                index = 0x84 + slot
                self.sim.restore(self._boot_snapshot)
                image = bytearray(self.sim.fram_bytes())
                image[0x156] = index
                image[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = bytes(
                    [ord("F"), 12, index, 98]
                )
                image[0x24C + slot] = 9
                self.sim.load_fram(bytes(image))
                self.power_cycle()
                saved = self.sim.snapshot()
                initial = self.ram(0xFF8DCC, 6)
                self.assertEqual(initial[slot], 9)
                self.long_hold("F", hold_ms=2250)
                self.assert_in_menu(index, editing=False)
                self.tap("MULTI")
                self.assert_in_menu(index, editing=True)
                reference = []
                maximum = 40 if slot in (1, 4) else 50
                for step in (0, 1, -1, -4, -1, 1, maximum - 7, 1, 1, -1):
                    if step:
                        self.turn_multi(step)
                    row = self.ram(0xFF8CD7)[0]
                    field = self.panel_ram(0xFF2A91 + 50 * row + 10, 35)
                    self.assertEqual(field[:20].rstrip(), title.encode())
                    watts = int(field[20:])
                    expected = bytearray(initial)
                    expected[slot] = watts
                    self.assert_ram(0xFF8DCC, bytes(expected))
                    reference.append((step, watts, bytes(expected)))
                self.assertEqual(
                    [w for _, w, _ in reference],
                    [9, 10, 9, 5, 5, 6, maximum - 1, maximum, maximum, maximum - 1],
                )

                self.sim.restore(saved)
                before = self.sim.fram_bytes()
                self.chord("F", "B")
                self.assertEqual(self.sim.fram_bytes(), before)
                for step, watts, settings in reference:
                    if step:
                        self.turn_multi(step)
                    self.assert_power(title, watts)
                    self.assert_ram(0xFF8DCC, settings)
                    self.assert_fram(0x24C, settings)
                self.tap("MULTI")
                self.power_cycle()
                self.assert_ram(0xFF8DCC, reference[-1][2])
                self.assert_wdt_healthy()

    def test_shift_preview_shows_default_inverted_labels_and_restores_on_release(
        self,
    ) -> None:
        self.assert_on_operating_screen()
        stock_labels = tuple(k.label for k in self.softkeys()[:3])

        with self.hold("F"):
            self.assert_softkeys("DNR", "IPO", "WDH", inverted=(True, True, True))
            # PANEL MCU receives the same inverted preview labels over the wire link.
            self.assert_softkeys(
                "DNR", "IPO", "WDH", inverted=(True, True, True), board="panel"
            )

        self.assert_on_operating_screen()
        self.assert_softkeys(*stock_labels, inverted=(False, False, False))

    def test_rebind_menu_favorite_on_radio_persists_across_power_cycle(self) -> None:
        # Open Menu via 2s [F] hold and scroll from 01-01 to 02-01 (+3 detents).
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu("01-01", editing=False)
        self.turn_multi(+3)
        self.assert_in_menu("02-01", editing=False)
        bound = self.menu_state()

        # Long-hold [A] in Menu browse mode to bind slot 0.
        self.long_hold("A")
        # FRAM should now record magic 'F' (0x46) and slot 0 = bound.index.
        self.assert_fram(FRAM_FAV_BASE, bytes([0x46, bound.index]))

        # Exit Menu back to operating screen and power-cycle the radio.
        self.tap("F")
        self.assert_on_operating_screen()
        self.power_cycle()

        # After cold boot from FRAM, [F]+[A] recalls 02-01 and previews its abbreviation.
        with self.hold("F"):
            self.assert_softkey(0, "CTR", inverted=True)
        self.chord("F", "A")
        self.assert_in_menu("02-01", editing=False)

    def test_rebind_flist_favorite_and_recall_from_operating_screen(self) -> None:
        # Open F-LIST and bind the highlighted function to slot B via [F] + [B].
        self.tap("F")
        self.assert_in_flist()
        self.chord("F", "B", pre_ms=150, key_ms=150)

        # Binding from F-LIST closes F-LIST automatically and stores 0xC0 + func_id in slot B.
        self.assert_on_operating_screen()
        slot_b = self.fram(FRAM_FAV_BASE + 2, 1)[0]
        self.assertGreaterEqual(slot_b, 0xC0)
        self.assertLessEqual(slot_b, 0xEA)

        # Power cycle and confirm the bound F-LIST label persists on Shift preview.
        self.power_cycle()
        with self.hold("F"):
            sk_b = self.softkeys()[1]
            self.assertTrue(sk_b.inverted)
            self.assertNotEqual(sk_b.label, "HSP")

    def test_recall_adjustable_favorites_and_turn_multi(self):
        for slot, fid in enumerate((3, 8, 10)):  # MON, NB, WDH
            with self.subTest(fid=fid):
                self.sim.restore(self._boot_snapshot)
                key = "ABC"[slot]
                self.tap("F")
                self.turn_multi(fid)
                self.chord("F", key, pre_ms=150)
                self.assert_fram(FRAM_FAV_BASE + 1 + slot, bytes([0xC0 + fid]))
                self.assert_on_operating_screen()
                self.chord("F", key)
                self.assert_ram(0xFF2426, bytes([fid]))
                self.assertTrue(self.ram(0xFF2024)[0] & 2)
                if fid == 10:
                    self.assertNotEqual(self.ram(0xFF247E, 2), bytes(2))
                    before = self.cat("SH0;")
                    self.turn_multi(1)
                    after1 = self.cat("SH0;")
                    self.assertNotEqual(after1, before)
                    self.turn_multi(1)
                    self.assertNotEqual(self.cat("SH0;"), after1)
                else:
                    addr = 0xFF8CE6 if fid == 3 else 0xFF8DC5
                    level = self.ram(addr)[0]
                    self.turn_multi(1)
                    self.assertEqual(self.ram(addr)[0], level + 1)
                    self.assertTrue(self.ram(0xFF2024)[0] & 2)
                    self.turn_multi(1)
                    self.assertEqual(self.ram(addr)[0], level + 2)
                    self.assertTrue(self.ram(0xFF2024)[0] & 2)
                self.assert_ram(0xFF2426, bytes([fid]))

    def test_recall_cw_speed_from_flist_stays_focused_across_multi_turns(self):
        # Exact repro of ft-891-firmware-study#658: bind F-LIST SPD (30) to slot A
        # from F-LIST while plain [A] is SFT (IF Shift), recall [F]+[A], and turn
        # MULTI multiple detents without jumping to SHIFT after the first click.
        self.cat("MD03;")  # CW-U
        self.cat("KS012;")
        self.assertEqual(self.cat("IS0;"), "IS00+0000;")
        self.assertEqual(self.softkeys()[0].label, "SFT")

        # Open F-LIST -> page 2 (starts at func_id 30 = SPD) -> bind [F]+[A].
        for _ in range(3):
            self.tap("F")
        self.assert_in_flist()
        self.chord("F", "A", pre_ms=150)
        self.assert_fram(FRAM_FAV_BASE + 1, bytes([0xC0 + 30]))
        self.assert_on_operating_screen()

        # Recall [F]+[A] and turn MULTI across multiple detents in both directions.
        self.chord("F", "A")
        self.assert_ram(0xFF2426, bytes([30]))
        self.assertTrue(self.ram(0xFF2024)[0] & 2)
        self.assert_toast("SPEED", board="panel")
        self.assert_toast("12wpm", board="panel")

        for delta, expected_ks, expected_toast in (
            (1, "KS013;", "13wpm"),
            (1, "KS014;", "14wpm"),
            (1, "KS015;", "15wpm"),
            (-1, "KS014;", "14wpm"),
        ):
            self.turn_multi(delta)
            self.assertEqual(self.cat("KS;"), expected_ks)
            self.assertTrue(self.ram(0xFF2024)[0] & 2)
            self.assert_ram(0xFF2426, bytes([30]))
            self.assert_toast("SPEED", board="panel")
            self.assert_toast(expected_toast, board="panel")
            self.assertEqual(self.cat("IS0;"), "IS00+0000;")

        # Tapping MULTI dismisses the toast and clears temporary focus cleanly.
        self.tap("MULTI")
        self.assertEqual(self.ram(0xFF247A, 2), bytes(2))
        self.assertFalse(self.ram(0xFF2024)[0] & 2)

    def test_all_toast_flist_favorites_stay_focused_across_multiple_turns(self):
        # Audit coverage for all 9 toast-based adjustable F-LIST functions whose
        # stock MULTI handlers invoke softkey_clear_temp_and_arm (0x00bcb6).
        cases = (
            (2, "MD02;", ("PL010;",), "PL;", True),  # PRC (Speech Processor)
            (3, "MD02;", ("ML1010;",), "ML1;", True),  # MON (Monitor level)
            (8, "MD02;", ("NL0002;",), "NL0;", True),  # NB (Noise Blanker)
            (30, "MD03;", ("KS012;",), "KS;", True),  # SPD (CW speed)
            (33, "MD03;", ("KP05;",), "KP;", True),  # PTC (CW pitch)
            (36, "MD04;", ("CT00;",), "CT0;", False),  # T/D (FM Tone/DCS mode)
            (37, "MD04;", ("CN00001;",), "CN00;", False),  # TNE (CTCSS tone)
            (38, "MD04;", ("CN01001;",), "CN01;", False),  # DCS (DCS code)
            (39, "MD04;", ("OS00;",), "OS0;", False),  # RPT (Repeater shift)
        )
        for fid, mode_cmd, setup_cmds, query, check_shift in cases:
            with self.subTest(fid=fid):
                self.sim.restore(self._boot_snapshot)
                self.cat(mode_cmd)
                for cmd in setup_cmds:
                    self.cat(cmd)
                if check_shift:
                    shift_before = self.cat("IS0;")
                self.assert_cat(
                    f"FK01W,FAV,A,FUNC:{fid:02d};",
                    f"FK01V,FAV,A,FUNC:{fid:02d};",
                )
                self.chord("F", "A")
                self.assert_ram(0xFF2426, bytes([fid]))
                self.assertTrue(self.ram(0xFF2024)[0] & 2)
                self.assertNotEqual(self.ram(0xFF247A, 2), bytes(2))

                v0 = self.cat(query)
                self.turn_multi(1)
                v1 = self.cat(query)
                self.assertNotEqual(v1, v0)
                self.assertTrue(self.ram(0xFF2024)[0] & 2)
                self.assert_ram(0xFF2426, bytes([fid]))

                self.turn_multi(1)
                v2 = self.cat(query)
                self.assertNotEqual(v2, v1)
                self.assertTrue(self.ram(0xFF2024)[0] & 2)
                self.assert_ram(0xFF2426, bytes([fid]))
                if check_shift:
                    self.assertEqual(self.cat("IS0;"), shift_before)

    def test_dsp_bar_favorite_dismissed_by_toggle_key_clears_temp_focus(self):
        # Secondary audit regression: dismissing an aux DSP-bar favorite (WDH=10)
        # with a non-adjustable toggle key (IPO=5) closes panel_popup_aux without
        # calling toast_overlay_clear; bit 1 must be cleared so subsequent MULTI
        # turns no longer adjust WDH.
        self.assert_cat("FK01W,KEYS,A,FUNC:00;", "FK01V,KEYS,A,FUNC:00;")  # TNR
        self.assert_cat("FK01W,KEYS,B,FUNC:05;", "FK01V,KEYS,B,FUNC:05;")  # IPO
        self.assert_cat("FK01W,FAV,A,FUNC:10;", "FK01V,FAV,A,FUNC:10;")  # WDH

        self.chord("F", "A")
        self.assert_ram(0xFF2426, bytes([10]))
        self.assertTrue(self.ram(0xFF2024)[0] & 2)
        self.assertNotEqual(self.ram(0xFF247E, 2), bytes(2))

        w0 = self.cat("SH0;")
        self.turn_multi(1)
        w1 = self.cat("SH0;")
        self.assertNotEqual(w1, w0)
        self.turn_multi(1)
        w2 = self.cat("SH0;")
        self.assertNotEqual(w2, w1)

        # Dismiss the WDH DSP bar with plain [B] (IPO).
        self.tap("B")
        self.assertEqual(self.ram(0xFF247E, 2), bytes(2))
        self.assertFalse(self.ram(0xFF2024)[0] & 2)

        # Next MULTI turn must not re-open or change WDH.
        self.turn_multi(1)
        self.assertEqual(self.cat("SH0;"), w2)
        self.assertEqual(self.ram(0xFF247E, 2), bytes(2))

    def test_recall_toggle_and_short_release_flist_favorites(self):
        # Recall toggle and short-release F-LIST favorites (SPL, NAR, IPO, ATT, BKI):
        # each toggles ON and OFF cleanly without disturbing plain [A]/[B]/[C] or
        # stealing MULTI focus from the focused plain soft key (SFT).
        cases = (
            ("SPL", 4, "MD02;", "ST;", "ST0;", "ST1;"),
            ("NAR", 7, "MD02;", "NA0;", "NA00;", "NA01;"),
            ("IPO", 5, "MD02;", "PA0;", "PA01;", "PA00;"),
            ("ATT", 6, "MD02;", "RA0;", "RA00;", "RA01;"),
            ("BKI", 35, "MD03;", "BI;", "BI0;", "BI1;"),
        )
        for name, fid, mode_cmd, query, off_val, on_val in cases:
            with self.subTest(favorite=name, fid=fid):
                self.sim.restore(self._boot_snapshot)
                self.cat(mode_cmd)
                plain_before = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3)
                labels_before = tuple(k.label for k in self.softkeys()[:3])
                self.assertEqual(labels_before[0], "SFT")

                # Focus plain [A] (SFT) and dismiss its bar so MULTI belongs to SFT.
                self.tap("A")
                self.tap("F")
                shift_start = self.cat("IS0;")
                self.assertEqual(shift_start, "IS01+0000;")

                # Bind SPL via on-panel F-LIST [F]+[A] and the rest via CAT FK.
                if fid == 4:
                    self.tap("F")
                    self.turn_multi(fid)
                    self.chord("F", "A", pre_ms=150)
                    self.assert_on_operating_screen()
                else:
                    self.assert_cat(
                        f"FK01W,FAV,A,FUNC:{fid:02d};",
                        f"FK01V,FAV,A,FUNC:{fid:02d};",
                    )

                self.assertEqual(self.cat(query), off_val)

                # First recall: toggles ON without touching plain keys or MULTI focus.
                self.chord("F", "A")
                self.assert_on_operating_screen()
                self.assertEqual(self.cat(query), on_val)
                self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, plain_before)
                self.assert_softkeys(*labels_before)
                self.assertFalse(self.ram(0xFF2024)[0] & 2)

                # Plain MULTI still drives focused plain [A] (SFT), not the toggled item.
                self.turn_multi(1)
                shift_mid = self.cat("IS0;")
                self.assertNotEqual(shift_mid, shift_start)
                self.assertEqual(self.cat(query), on_val)
                self.tap("F")  # dismiss SFT bar

                # Second recall: toggles OFF cleanly, plain keys & MULTI focus undisturbed.
                self.chord("F", "A")
                self.assert_on_operating_screen()
                self.assertEqual(self.cat(query), off_val)
                self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, plain_before)
                self.assert_softkeys(*labels_before)
                self.assertFalse(self.ram(0xFF2024)[0] & 2)
                self.turn_multi(-1)
                self.assertEqual(self.cat("IS0;"), shift_start)
                self.assertEqual(self.cat(query), off_val)
        self.assert_wdt_healthy()

    def test_live_favorite_3s_timeout_hands_back_to_focused_plain_key(self):
        # After 3-second timeout expiry of live Menu favorites (16-01 PWR, 04-01 KEY,
        # 11-07 BFO), turning plain MULTI hands back cleanly to focused plain [A] (SFT).
        for key, menu_id, title, step in (
            ("B", "1601", "HF SSB PWR", -1),
            ("A", "0401", "KEYER TYPE", 1),
            ("C", "1107", "SSB BFO", -1),
        ):
            with self.subTest(title=title):
                self.sim.restore(self._boot_snapshot)
                self.assert_cat(
                    f"FK01W,FAV,{key},MENU:{menu_id};",
                    f"FK01V,FAV,{key},MENU:{menu_id};",
                )
                self.tap("A")
                self.tap("F")
                shift_before = self.cat("IS0;")
                self.assertEqual(shift_before, "IS01+0000;")

                self.chord("F", key)
                self.assert_toast(title, board="panel")
                self.turn_multi(step)
                self.assertEqual(self.cat("IS0;"), shift_before)
                pwr_after = self.ram(0xFF8DCC, 6)
                choices_after = self.ram(0xFF8D6C, 2)

                # Wait past the 3-second live-overlay timeout.
                self.advance(3300)
                self.assert_ram(0xFF9060, bytes(4))
                self.assertIsNone(self.toast(board="panel"))

                # Plain MULTI now adjusts previously focused plain [A] (SFT) cleanly.
                self.turn_multi(1)
                self.assertNotEqual(self.cat("IS0;"), shift_before)
                self.assert_ram(0xFF8DCC, pwr_after)
                self.assert_ram(0xFF8D6C, choices_after)
        self.assert_wdt_healthy()

    def test_recalled_flist_favorites_hand_back_to_sft_on_dismissal_and_survive_pause(
        self,
    ):
        # Stock MAIN 01-10 F-LIST toasts (0xFF247A) and DSP bars (0xFF247E) stay open
        # until explicitly dismissed (MULTI or F). Verify recalled SPD, MON, WDH, and
        # DNR keep editing cleanly across a 3.3s pause and then hand MULTI back to the
        # previously focused plain soft key (SFT) once dismissed.
        cases = (
            ("SPD", 30, "MD03;", ("KS012;",), "KS;", 0xFF247A, True),
            ("MON", 3, "MD02;", ("ML1010;",), "ML1;", 0xFF247A, True),
            ("WDH", 10, "MD02;", (), "SH0;", 0xFF247E, False),
            ("DNR", 15, "MD02;", (), "RL0;", 0xFF247E, False),
        )
        for name, fid, mode_cmd, setup_cmds, query, timer_addr, is_toast in cases:
            for dismiss_key in ("MULTI", "F"):
                with self.subTest(favorite=name, dismiss=dismiss_key):
                    self.sim.restore(self._boot_snapshot)
                    self.cat(mode_cmd)
                    for cmd in setup_cmds:
                        self.cat(cmd)
                    self.assertEqual(self.softkeys()[0].label, "SFT")
                    # Focus plain [A] (SFT), then dismiss its bar so focus rests on SFT.
                    self.tap("A")
                    self.tap("F")
                    shift_before = self.cat("IS0;")
                    self.assertEqual(shift_before, "IS01+0000;")

                    self.assert_cat(
                        f"FK01W,FAV,A,FUNC:{fid:02d};",
                        f"FK01V,FAV,A,FUNC:{fid:02d};",
                    )
                    self.chord("F", "A")
                    self.assert_ram(0xFF2426, bytes([fid]))
                    self.assertTrue(self.ram(0xFF2024)[0] & 2)

                    # Multi-detent turns edit the favorite while leaving SFT untouched.
                    v0 = self.cat(query)
                    self.turn_multi(1)
                    v1 = self.cat(query)
                    self.assertNotEqual(v1, v0)
                    self.turn_multi(1)
                    v2 = self.cat(query)
                    self.assertNotEqual(v2, v1)
                    self.turn_multi(-1)
                    v3 = self.cat(query)
                    self.assertEqual(v3, v1)
                    self.assertEqual(self.cat("IS0;"), shift_before)

                    # After a 3.3s pause, stock overlay remains active until dismissed.
                    self.advance(3300)
                    self.assertNotEqual(self.ram(timer_addr, 2), bytes(2))
                    if is_toast:
                        self.assertTrue(self.ram(0xFF2024)[0] & 2)
                    else:
                        self.assertTrue(self.ram(0xFF2031)[0] & 8)

                    # Dismiss cleanly and verify plain MULTI hands back to SFT.
                    self.tap(dismiss_key)
                    self.assertEqual(self.ram(timer_addr, 2), bytes(2))
                    self.assertFalse(self.ram(0xFF2024)[0] & 2)
                    self.assertFalse(self.ram(0xFF2031)[0] & 8)

                    self.turn_multi(1)
                    self.assertEqual(self.cat(query), v3)
                    self.assertNotEqual(self.cat("IS0;"), shift_before)
        self.assert_wdt_healthy()

    def test_dsp_bar_flist_favorites_multi_detent_and_dismissal(self):
        # Exercise SFT, DNR, NCH, and APF recalled from OFF via FAV across multi-detent
        # turns and dismissal while plain [A] is bound to non-adjustable TNR (FUNC:00).
        cases = (
            ("SFT", 9, "MD02;", "IS0;", (1, 1, -1)),
            ("DNR", 15, "MD02;", "RL0;", (1, 1, -1)),
            ("NCH", 11, "MD02;", "BP01;", (1, 1, -1)),
            ("APF", 32, "MD03;", "CO03;", (-1, -1, 1)),
        )
        for name, fid, mode_cmd, query, steps in cases:
            with self.subTest(favorite=name, fid=fid):
                self.sim.restore(self._boot_snapshot)
                self.cat(mode_cmd)
                self.assert_cat("FK01W,KEYS,A,FUNC:00;", "FK01V,KEYS,A,FUNC:00;")  # TNR
                self.assert_cat(
                    f"FK01W,FAV,A,FUNC:{fid:02d};",
                    f"FK01V,FAV,A,FUNC:{fid:02d};",
                )

                self.chord("F", "A")
                self.assert_ram(0xFF2426, bytes([fid]))
                self.assertTrue(self.ram(0xFF2024)[0] & 2)
                self.assertTrue(self.ram(0xFF2031)[0] & 8)
                self.assertNotEqual(self.ram(0xFF247E, 2), bytes(2))

                v0 = self.cat(query)
                self.turn_multi(steps[0])
                v1 = self.cat(query)
                self.assertNotEqual(v1, v0)
                self.assertTrue(self.ram(0xFF2031)[0] & 8)
                self.assertNotEqual(self.ram(0xFF247E, 2), bytes(2))

                self.turn_multi(steps[1])
                v2 = self.cat(query)
                self.assertNotEqual(v2, v1)
                self.assertTrue(self.ram(0xFF2031)[0] & 8)
                self.assertNotEqual(self.ram(0xFF247E, 2), bytes(2))

                self.turn_multi(steps[2])
                v3 = self.cat(query)
                self.assertEqual(v3, v1)
                self.assertTrue(self.ram(0xFF2031)[0] & 8)

                # Dismiss cleanly via MULTI tap; next MULTI turn must not edit the favorite.
                self.tap("MULTI")
                self.assertEqual(self.ram(0xFF247E, 2), bytes(2))
                self.assertFalse(self.ram(0xFF2031)[0] & 8)
                self.assertFalse(self.ram(0xFF2024)[0] & 2)
                self.turn_multi(steps[0])
                self.assertEqual(self.cat(query), v3)
                self.assertEqual(self.ram(0xFF247E, 2), bytes(2))
        self.assert_wdt_healthy()

    def test_momentary_bind_rejected(self):
        for fid in (18, 19):
            with self.subTest(fid=fid):
                self.sim.restore(self._boot_snapshot)
                with self.hold("F"):
                    self.assert_softkey(0, "DNR", inverted=True)
                saved = self.fram(FRAM_FAV_BASE, 4)
                self.tap("F")
                self.tap("F")  # second grid starts at function 12
                self.turn_multi(fid - 12)
                self.assert_ram(0xFF8CF3, bytes([fid - 12]))
                self.chord("F", "A", pre_ms=150)
                self.assert_fram(FRAM_FAV_BASE, saved)
                self.assertFalse(self.ram(0xFF2018)[0] & 0x40)
                self.assertFalse(self.dsp().tx_active)

    def test_old_momentary_slots_cannot_key_or_hold_tx_watch(self):
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = bytes([0x46, 0xD2, 0xD3, 0x0C])
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.cat("ST1;")
        for key in ("B", "A"):
            with self.subTest(key=key):
                self.chord("F", key)
                self.assertFalse(self.ram(0xFF2018)[0] & 0x40)
                self.assertFalse(self.ram(0xFF201C)[0] & 0x80)
                self.assertNotIn(self.ram(0xFF241C)[0], (18, 19))
                self.assertFalse(self.dsp().tx_active)
                self.assert_on_operating_screen()

    def test_ptt_after_shift_blocks_recall(self):
        for key in "ABC":
            with self.subTest(key=key):
                self.sim.restore(self._boot_snapshot)
                with self.hold("F", hold_ms=300):
                    self.ptt(True)
                    self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
                    self.tap(key, settle_ms=50)
                    self.assertFalse(self.ram(0xFF2023)[0] & 8)
                self.ptt(False)
                self.assert_on_operating_screen()

    def test_menu_edit_leaves_live_rx_overlay_working_and_menu_guarded(self):
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = bytes([ord("F"), 0x0C, 0x84, 0x62])
        self.sim.load_fram(bytes(image))
        self.power_cycle()

        self.edit_menu_setting_and_exit()

        # Live RX power overlay still opens and edits cleanly with radio_mode_flags == 0x02.
        before_watts = self.ram(0xFF8DCC)[0]
        self.chord("F", "B")
        self.assert_power("HF SSB PWR", before_watts)
        self.turn_multi(-1)
        self.assert_power("HF SSB PWR", before_watts - 1)
        self.assertEqual(self.ram(0xFF8DCC)[0], before_watts - 1)
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_no_toast(board="panel")

        # Active Menu (0x0a) and Menu edit (0x0e) must not arm live RX focus.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.assert_ram(0xFF9060, bytes(4))
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        self.assert_ram(0xFF9060, bytes(4))
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()


class FavoritesCATTests(RadioTestCase):
    patches = ("key-bus", "display-bus", "menu-favorites")

    def test_fk_example_no_invocation_unchanged_write_and_restart(self):
        exchange = VECTORS["exchange"]
        self.assert_cat("AI;", "AI0;")
        settings = self.ram(0xFF8DCC, 6)
        cursor = self.ram(0xFF8CD6, 2)
        # Fresh uninitialized defaults report DNR/IPO/WDH with zero FRAM writes.
        writes = self.sim.status().fram_write_count
        self.assert_cat("FK01R,FAV,A;", "FK01V,FAV,A,FUNC:15;")
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;")
        self.assert_cat("FK01R,FAV,C;", "FK01V,FAV,C,FUNC:10;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        # Seed prior saved 04-01/16-01/11-07 for the pinned v1 conformance exchange.
        seeded = bytearray(self.sim.fram_bytes())
        seeded[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = b"F\x0c\x84\x62"
        self.sim.load_fram(bytes(seeded))
        self.power_cycle()
        original = self.sim.fram_bytes()
        writes = self.sim.status().fram_write_count
        self.assert_cat("FK01C,00;", exchange["resources"][0])
        self.assert_cat("FK01C,01;", "FK01C,01,KEYS,007,02;")
        self.assert_cat("FK01C,02;", "FK01C,02,END;")
        for slot in "ABC":
            self.assert_cat(
                f"FK01A,FAV,{slot},000;", f"FK01A,FAV,{slot},000,TOOL:PWR,Y,001;"
            )
            self.assert_cat(f"FK01A,FAV,{slot},001;", f"FK01A,FAV,{slot},001,END;")
        self.assert_cat(*exchange["probe"])
        self.assert_cat(*exchange["before"])
        self.assert_cat("FK01W,FAV,B,MENU:1601;", exchange["before"][1])
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), original)
        self.assert_cat(*exchange["change"])
        self.assert_cat(*exchange["verify"])
        self.assert_cat(*exchange["change"])
        self.assertEqual(self.sim.status().fram_write_count, writes + 4)
        record = b"F\x0c\x86\x62"
        self.assertEqual(
            self.sim.fram_bytes(),
            original[:FRAM_FAV_BASE] + record + original[FRAM_FAV_BASE + 4 :],
        )
        self.assert_ram(0xFF9002, record)
        self.assert_ram(0xFF8DCC, settings)
        self.assert_ram(0xFF8CD6, cursor)
        self.assert_ram(0xFF9060, bytes(4))
        self.assert_on_operating_screen()
        self.assertFalse(self.dsp().tx_active)
        with self.hold("F"):
            self.assert_softkeys(
                "KEY", "HFP", "BFO", inverted=(True, True, True), board="panel"
            )
        self.power_cycle()
        self.assert_cat(*exchange["verify"])
        self.assert_ram(0xFF8DCC, settings)
        self.assert_fram(FRAM_FAV_BASE, record)
        self.chord("F", "B")
        self.assert_toast("HF PWR", board="panel")
        self.assert_wdt_healthy()

    def test_fk_keys_live_labels_unchanged_write_panel_rebind_and_restart(self):
        self.assert_cat(*VECTORS["exchange"]["change"])
        image = bytearray(self.sim.fram_bytes())
        writes = self.sim.status().fram_write_count
        for letter, code in zip("ABC", (9, 13, 8), strict=True):
            self.assert_cat(
                f"FK01A,KEYS,{letter},000;", f"FK01A,KEYS,{letter},000,END;"
            )
            self.assert_cat(
                f"FK01R,KEYS,{letter};", f"FK01V,KEYS,{letter},FUNC:{code:02};"
            )
        self.assert_cat("FK01Q,KEYS,B,FUNC:00;", "FK01Q,KEYS,B,FUNC:00,Y;")
        self.assert_cat("FK01W,KEYS,B,FUNC:13;", "FK01V,KEYS,B,FUNC:13;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), image)
        self.assert_softkeys("SFT", "SCP", "NB", board="panel")
        for letter, code in (("B", 0), ("A", 10), ("C", 3)):
            reply = f"FK01V,KEYS,{letter},FUNC:{code:02};"
            for _ in range(2):
                self.assert_cat(f"FK01W,KEYS,{letter},FUNC:{code:02};", reply)
                self.assert_cat(f"FK01R,KEYS,{letter};", reply)
            image[FRAM_KEYS + "ABC".index(letter)] = code
            writes += 2  # one stock word, never a second save for the same ID
            self.assertEqual(self.sim.status().fram_write_count, writes)
            self.assertEqual(self.sim.fram_bytes(), image)
            self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, image[FRAM_KEYS : FRAM_KEYS + 4])
        self.assert_softkeys("WDH", "TNR", "MON", board="panel")
        self.assert_cat(*VECTORS["exchange"]["verify"])
        with self.hold("F"):
            self.assert_softkeys(
                "DNR", "HFP", "WDH", inverted=(True,) * 3, board="panel"
            )
        self.power_cycle()
        self.assert_softkeys("WDH", "TNR", "MON", board="panel")
        self.assert_cat("FK01R,KEYS,B;", "FK01V,KEYS,B,FUNC:00;")
        self.tap("F")
        self.tap("F")  # second F-LIST grid
        self.turn_multi(6)  # MOX is assignable on a plain button, not F+B
        self.assert_in_flist()
        self.assert_cat("FK01W,KEYS,B,FUNC:10;", "FK01E,BUSY;")
        self.long_hold("B")
        self.assert_cat("FK01R,KEYS,B;", "FK01V,KEYS,B,FUNC:18;")
        self.assert_cat("FK01W,KEYS,C,FUNC:08;", "FK01V,KEYS,C,FUNC:08;")
        self.assert_fram(FRAM_KEYS, bytes((10, 18, 8, 1)))  # C shares the page byte
        self.power_cycle()
        self.assert_softkeys("WDH", "MOX", "NB", board="panel")
        self.assert_cat("FK01R,KEYS,B;", "FK01V,KEYS,B,FUNC:18;")
        self.assert_cat(*VECTORS["exchange"]["verify"])
        self.assert_wdt_healthy()

    def test_fk_keys_all_stock_ids_without_invocation(self):
        # MAIN saves the ID before testing whether it runs in this mode.
        # Plain buttons have matching releases, unlike FAV.
        active = self.ram(0xFF241C)
        image = bytearray(self.sim.fram_bytes())
        for code in STOCK["functions"].values():
            value = f"FUNC:{code:02}"
            reply = f"FK01V,KEYS,A,{value};"
            self.assert_cat(
                f"FK01Q,KEYS,A,{value};", f"FK01Q,KEYS,A,{value},Y;", wait_ms=30
            )
            self.assert_cat(f"FK01W,KEYS,A,{value};", reply, wait_ms=30)
            self.assert_cat("FK01R,KEYS,A;", reply, wait_ms=30)
            image[FRAM_KEYS] = code
            self.assertEqual(self.sim.fram_bytes(), image)
            self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((code, 13, 8)))
            self.assert_ram(0xFF241C, active)
            self.assert_ram(0xFF23FC, b"\0")
            self.assertFalse(self.dsp().tx_active)
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

    def test_fk_corrupt_record_uses_panel_defaults_without_repair(self):
        image = bytearray(self.sim.fram_bytes())
        record = b"F\x9f\xca\x03"  # one invalid slot invalidates the whole panel record
        image[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = record
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        writes = self.sim.status().fram_write_count
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;")
        self.assert_cat("FK01W,FAV,B,FUNC:05;", "FK01V,FAV,B,FUNC:05;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assert_fram(FRAM_FAV_BASE, record)
        with self.hold("F"):
            self.assert_softkeys("DNR", "IPO", "WDH", inverted=(True, True, True))

    def test_fk_panel_rebinds_visible_without_restart(self):
        self.assert_cat(*VECTORS["exchange"]["change"])
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(3)
        self.assert_in_menu("02-01", editing=False)
        self.long_hold("B")
        self.tap("F")
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,MENU:0201;")
        self.tap("F")
        self.assert_cat("FK01W,FAV,B,FUNC:00;", "FK01E,BUSY;")
        self.turn_multi(10)
        self.chord("F", "B", pre_ms=150)
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:10;")
        for bank, *_, request, reply in VECTORS["bindings"]:
            if bank in {"favorites", "plain"}:
                self.assert_cat(request, reply)
            else:
                self.assert_cat(request, "FK01E,RESOURCE;")
        self.assert_fram(FRAM_FAV_BASE, b"F\xca\x86\xe4")
        with self.hold("F"):
            self.assert_softkey(0, "WDH", inverted=True, board="panel")
        self.assertFalse(self.dsp().tx_active)

    def test_fk_transport_and_stock_gates(self):
        for request, reply in VECTORS["transport"]:
            expected = "FK01V,FAV,B,FUNC:05;" if request == "fk01r,fav,b;" else reply
            self.assert_cat(request, expected)
        # Stock's CAT queue pop decrements count before advancing head while RX
        # interrupts stay enabled, so a back-to-back second command whose
        # terminator lands inside that narrow copy window (~5% of ms phases at
        # RadioSim's fast SCI4 feed rate) returns `?;` for the second command.
        # Shift phase slightly if that exact drop signature occurs, while still
        # requiring both pipelined commands to succeed together in one burst.
        for command, first_reply, full_reply in (
            ("FK01C,00;ID;", "FK01C,00,FAV,007,01;", "FK01C,00,FAV,007,01;ID0650;"),
            ("FK02W,FAV,B,MENU:1603;ID;", "FK01E,VERSION;", "FK01E,VERSION;ID0650;"),
        ):
            reply = self.cat(command)
            for _ in range(2):
                if reply == full_reply or not reply.endswith("?;"):
                    break
                self.advance(4)
                reply = self.cat(command)
            self.assertEqual(
                reply,
                full_reply,
                f"CAT {command!r} replied {reply!r}, expected {full_reply!r}",
            )
        for direction, request, code in VECTORS["reject"]:
            if (
                direction == "request"
                and request.isupper()
                and request.endswith(";")
                and request.count(";") == 1
            ):
                self.assert_cat(request, f"FK01E,{code};")
        # A long gap expires the partial frame in stock RX. A split within
        # the inter-byte timeout goes through as one write, never two.
        for gap, reply in ((50, "?;"), (5, VECTORS["exchange"]["change"][1])):
            self.sim.cat_write("FK01W,FAV,B,ME")
            self.advance(gap)
            self.assertEqual(self.sim.cat_read(), b"")
            self.assert_fram(FRAM_FAV_BASE, b"\xff" * 4)
            self.assert_cat("NU:1603;", reply)
        self.cat("ST1;")
        self.cat("TS1;")
        self.assert_cat("TS;", "TS1;")
        self.assert_cat("FK02W,INVALID;", "?;")
        self.cat("TS0;")
        self.cat("AI1;")
        self.assert_cat("AI;", "AI1;")
        self.assert_cat(*VECTORS["exchange"]["verify"])
        self.assert_cat("AI;", "AI1;")  # the client, not FK, enforces AI0
        self.assert_wdt_healthy()

    def test_fk_errors_do_not_mutate_or_persist_defaults(self):
        writes = self.sim.status().fram_write_count
        for request, code in (
            ("FK;", "VERSION"),
            ("FK0;", "VERSION"),
            ("FK0XW,FAV,A,FUNC:10;", "VERSION"),
            ("FK01C,0;", "FORMAT"),
            ("FK01C,03;", "CURSOR"),
            ("FK01A,FAV,B,002;", "CURSOR"),
            ("FK01A,FAV,B,100;", "CURSOR"),
            ("FK01A,FAV,P1B,999;", "SLOT"),
            ("FK01A,KEYS,P1B,999;", "SLOT"),
            ("FK01A,KEYS,B,001;", "CURSOR"),
            ("FK01R,KEYS,D;", "SLOT"),
            ("FK01R,KEYS,CWA;", "SLOT"),
            ("FK01R,KEYS1,A;", "RESOURCE"),
            ("FK01W,KEYS,A,FUNC:18,;", "FORMAT"),
            ("FK01W,KEYS,A,FUNC:1;", "FORMAT"),
            ("FK01W,KEYS,A,MENU:123;", "FORMAT"),
            ("FK01R,FAV,;", "FORMAT"),
            ("FK01R,FAV,A,;", "FORMAT"),
            ("FK01W,FAV,A,MENU:1603,;", "FORMAT"),
            ("FK01W,FAV,B,FUNC:5;", "FORMAT"),
            ("FK01W,KEYS,D,MENU:1X01;", "FORMAT"),
            ("FK01Q,FAV,D,TOOL:1;", "FORMAT"),
            ("FK01Q,FAV,D,TOOL:A_A;", "FORMAT"),
            ("FK01R,FAV,AAAAAAA;", "FORMAT"),
            ("FK01R,ABCDEFGHI,A;", "FORMAT"),
            ("FK01W,FAV,B,ITEM:1603;", "FORMAT"),
            ("FK01W,FAV,D,FUNC:18;", "SLOT"),
            (VECTORS["limits"]["write"], "RESOURCE"),
            (VECTORS["limits"]["request"], "RESOURCE"),
            (VECTORS["blocked"]["request"], "RESOURCE"),
        ):
            self.assert_cat(request, f"FK01E,{code};")
        for action in (
            "MENU:0001",
            "MENU:0100",
            "MENU:1624",
            "MENU:1901",
            "FUNC:43",
            "FUNC:99",
            "PAGE:MODS",
            "TOOL:ABCDEFGHIJKLMNOPQR",
            *(f"FUNC:{i:02}" for i in STOCK["fav_excluded"]),
        ):
            self.assert_cat(f"FK01Q,FAV,B,{action};", f"FK01Q,FAV,B,{action},N;")
            self.assert_cat(f"FK01W,FAV,B,{action};", "FK01E,VALUE;")
        for action in (
            "MENU:1603",
            "PAGE:MODS",
            "TOOL:QTUNE",
            "TOOL:SWEEP",
            "FUNC:43",
            "FUNC:99",
        ):
            self.assert_cat(f"FK01Q,KEYS,B,{action};", f"FK01Q,KEYS,B,{action},N;")
            self.assert_cat(f"FK01W,KEYS,B,{action};", "FK01E,VALUE;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((9, 13, 8)))
        self.assert_ram(0xFF9000, bytes(6))
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;")
        self.assertFalse(self.dsp().tx_active)

    def test_fk_busy_all_operations_and_precedence(self):
        def busy():
            for body in (
                "C,00",
                "Q,FAV,B,FUNC:10",
                "A,FAV,B,000",
                "R,FAV,B",
                "W,FAV,B,MENU:1603",
                "W,KEYS,D,FUNC:18",
                "W,KEYS,A,FUNC:18",
                "Q,KEYS,C,FUNC:10",
                "A,KEYS,C,000",
                "R,KEYS,A",
            ):
                self.assert_cat(f"FK01{body};", "FK01E,BUSY;")
            self.assert_cat("FK02W,INVALID;", "FK01E,VERSION;")
            self.assert_cat("FK01W,KEYS,D,MENU:;", "FK01E,FORMAT;")

        with self.hold("F"):
            busy()
        self.long_hold("F", hold_ms=2250)
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        busy()
        self.tap("MULTI")
        self.tap("F")
        self.chord("F", "C")
        self.assertTrue(self.ram(0xFF2031)[0] & 8)
        busy()
        self.tap("F")
        self.cat("FA014200000;")
        self.ptt(True)
        self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
        busy()
        self.ptt(False)
        self.cat("MD03;")
        self.cat("CS1;")
        self.assert_cat("CS;", "CS1;")
        self.assert_ram(0xFF23FC, b"\0")  # Spot is active without TX sequencing.
        busy()
        self.cat("CS0;")
        self.assert_fram(FRAM_FAV_BASE, b"\xff" * 4)
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;")

    def test_fk_all_assignable_wire_ids_match_panel_bytes(self):
        menus = [
            f"MENU:{section:02}{row:02}"
            for section, count in enumerate(STOCK["menu_counts"], 1)
            for row in range(1, count + 1)
        ]
        entries = dict(enumerate(menus))
        entries.update(
            {
                0xC0 + n: f"FUNC:{n:02}"
                for n in STOCK["functions"].values()
                if n not in STOCK["fav_excluded"]
            }
        )
        for entry, action in entries.items():
            self.assert_cat(
                f"FK01Q,FAV,A,{action};", f"FK01Q,FAV,A,{action},Y;", wait_ms=10
            )
            self.assert_cat(
                f"FK01W,FAV,A,{action};", f"FK01V,FAV,A,{action};", wait_ms=10
            )
            self.assert_fram(FRAM_FAV_BASE, bytes((0x46, entry, 0xC5, 0xCA)))
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

    def test_fk_fav_dynamic_power_standalone(self):
        # TOOL:PWR works natively on FAV even without function-pages or dynamic-power.
        self.assert_cat("FK01Q,FAV,B,TOOL:PWR;", "FK01Q,FAV,B,TOOL:PWR,Y;")
        self.assert_cat("FK01W,FAV,B,TOOL:PWR;", "FK01V,FAV,B,TOOL:PWR;")
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,TOOL:PWR;")
        self.assert_fram(FRAM_FAV_BASE, b"F\xcf\xa5\xca")
        with self.hold("F"):
            self.assert_softkeys(
                "DNR", "PWR", "WDH", inverted=(True, True, True), board="panel"
            )
        self.power_cycle()
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,TOOL:PWR;")
        for freq, mode, title in (
            ("FA014200000;", "MD02;", "AUTO:HF SSB"),
            ("FA014060000;", "MD03;", "AUTO:HF OTHER"),
            ("FA050125000;", "MD03;", "AUTO:50M OTHER"),
            ("FA050400000;", "MD05;", "AUTO:50M AM"),
        ):
            self.cat(freq)
            self.cat(mode)
            self.chord("F", "B")
            self.assert_toast(title, board="panel")
            self.tap("MULTI")
        self.assert_wdt_healthy()


class OwnedLayout:
    def assert_no_global_keys(self, *, pages=False, modes=False):
        image = self.sim.fram_bytes()
        live = self.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 4)
        writes = self.sim.status().fram_write_count
        resources = VECTORS["exchange"]["resources"]
        if pages and modes:
            resources = [
                resources[0],
                "FK01C,01,MODEKEYS,FFF,02;",
                "FK01C,02,PAGES,038,03;",
                "FK01C,03,END;",
            ]
            self.assert_cat("FK01R,PAGES,P1A;", "FK01E,SLOT;")
        elif pages:
            resources = [resources[0], "FK01C,01,PAGES,03F,02;", "FK01C,02,END;"]
            self.assert_cat("FK01R,MODEKEYS,CWA;", "FK01E,RESOURCE;")
        elif modes:
            resources = [resources[0], "FK01C,01,MODEKEYS,FFF,02;", "FK01C,02,END;"]
            self.assert_cat("FK01R,PAGES,P1A;", "FK01E,RESOURCE;")
            self.assert_cat("FK01W,PAGES,P2B,MENU:1603;", "FK01E,RESOURCE;")
        else:
            self.assert_cat("FK01R,PAGES,P1A;", "FK01E,RESOURCE;")
            self.assert_cat("FK01W,PAGES,P2B,MENU:1603;", "FK01E,RESOURCE;")
            self.assert_cat("FK01R,MODEKEYS,CWA;", "FK01E,RESOURCE;")
        for i, reply in enumerate(resources):
            self.assert_cat(f"FK01C,{i:02};", reply)
        self.assert_cat(f"FK01C,{len(resources):02};", "FK01E,CURSOR;")
        for body in (
            "A,KEYS,A,000",
            "Q,KEYS,B,FUNC:00",
            "R,KEYS,C",
            "W,KEYS,A,FUNC:10",
            "W,KEYS,P1A,MENU:1603",
        ):
            self.assert_cat(f"FK01{body};", "FK01E,RESOURCE;")
        self.assert_cat("FK01W,KEYS,B,FUNC:0;", "FK01E,FORMAT;")
        self.assert_cat("FK01R,MULTI,NORMAL;", "FK01E,RESOURCE;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), image)
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, live)
        self.assert_cat(*VECTORS["exchange"]["change"])
        self.assert_cat(*VECTORS["exchange"]["verify"])
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, live)


class PagedCATTests(OwnedLayout, RadioTestCase):
    patches = (*FavoritesCATTests.patches, "softkey-pages")

    def test_fk_keys_absent_on_both_pages(self):
        self.assert_no_global_keys(pages=True, modes=True)
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "NAR", board="panel")
        self.assert_no_global_keys(pages=True, modes=True)


class LegacyPagesStack:
    patches = PagedCATTests.patches
    contract_ignored_byte_spans = ((0x461F4, 0x46200),)

    @classmethod
    def stack_images(cls, session):
        # Simulate a panel-only owner, including SKA2 but no FKH1 API.
        main, panel = session.build_stack(cls.patches)
        image = bytearray(main)
        assert main[0x461FC:0x46200] == b"FKH1"
        image[0x461F4:0x46200] = b"\xff" * 12
        return bytes(image), panel


class LegacyPagesCATTests(LegacyPagesStack, OwnedLayout, RadioTestCase):
    def test_fk_old_pages_suppress_both_plain_resources(self):
        self.assert_no_global_keys()


class MultiLayout:
    """Exercise the same owner with each plain layout, including no plain API."""

    multi_actions = (("TOOL:PWR", "Y"),)

    def test_fk_multi_walk_and_independent_writes(self):
        image = bytearray(self.sim.fram_bytes())
        writes = self.sim.status().fram_write_count
        state = self.ram(0xFF9006, 6)
        resources = ["FAV,007"]
        layouts = (
            (self.layout,) if isinstance(self.layout, str) else tuple(self.layout or ())
        )
        resources.extend(layouts)
        resources.append("MULTI,002")
        for i, resource in enumerate(resources):
            self.assert_cat(f"FK01C,{i:02};", f"FK01C,{i:02},{resource},{i + 1:02};")
        end = len(resources)
        self.assert_cat(f"FK01C,{end:02};", f"FK01C,{end:02},END;")
        self.assert_cat(f"FK01C,{end + 1:02};", "FK01E,CURSOR;")
        for request in (
            "A,MULTI,NORMAL,000",
            "Q,MULTI,NORMAL,FUNC:10",
            "R,MULTI,NORMAL",
            "W,MULTI,NORMAL,FUNC:10",
        ):
            self.assert_cat(f"FK01{request};", "FK01E,SLOT;")
        for cursor, (action, flag) in enumerate(self.multi_actions):
            self.assert_cat(
                f"FK01A,MULTI,SHIFT,{cursor:03};",
                f"FK01A,MULTI,SHIFT,{cursor:03},{action},{flag},{cursor + 1:03};",
            )
        end_cursor = len(self.multi_actions)
        self.assert_cat(
            f"FK01A,MULTI,SHIFT,{end_cursor:03};",
            f"FK01A,MULTI,SHIFT,{end_cursor:03},END;",
        )
        self.assert_cat("FK01Q,MULTI,SHIFT,TOOL:PWR;", "FK01Q,MULTI,SHIFT,TOOL:PWR,Y;")
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:PWR;")
        self.assert_cat("FK01W,MULTI,SHIFT,TOOL:PWR;", "FK01V,MULTI,SHIFT,TOOL:PWR;")
        self.assert_ram(0xFF9006, state)
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), image)
        # No preview yet: even a changed first write must not seed twice.
        record = b"S\xca\xc3"
        for _ in range(2):
            self.assert_cat("FK01W,MULTI,SHIFT,FUNC:03;", "FK01V,MULTI,SHIFT,FUNC:03;")
            self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;")
        image[0x5804:0x5807] = record
        self.assertEqual(self.sim.status().fram_write_count, writes + 3)
        self.assertEqual(self.sim.fram_bytes(), image)
        self.assert_ram(0xFF9006, b"\x1d\x1e" + record)
        self.assertIsNone(self.sub_line(board="panel"))
        self.assertEqual(self.toast_timer(), 0)
        self.assert_on_operating_screen()
        self.assertFalse(self.dsp().tx_active)
        with self.hold("F"):
            self.assert_sub_line("MLT:MON", board="panel")
        self.assert_cat(*VECTORS["exchange"]["change"])
        if layouts:
            targets = [
                {
                    "KEYS,007": "KEYS,B",
                    "PAGES,03F": "PAGES,P2B",
                    "PAGES,038": "PAGES,P2B",
                    "MODEKEYS,FFF": "MODEKEYS,CWB",
                }[item]
                for item in layouts
            ]
            for target in targets:
                self.assert_cat(f"FK01W,{target},FUNC:10;", f"FK01V,{target},FUNC:10;")
        else:
            targets = []
            self.assert_cat("FK01R,KEYS,B;", "FK01E,RESOURCE;")
            self.assert_cat("FK01R,PAGES,P2B;", "FK01E,RESOURCE;")
        self.power_cycle()
        self.assert_cat("FK01R,MULTI,NORMAL;", "FK01E,SLOT;")
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;")
        for bank, *_, request, reply in VECTORS["bindings"]:
            if bank == "multi" and ",SHIFT," in request:
                self.assert_cat(request, reply)
        self.assert_fram(0x5804, b"S\xca\x84")
        self.assert_cat(*VECTORS["exchange"]["verify"])
        for target in targets:
            self.assert_cat(f"FK01R,{target};", f"FK01V,{target},FUNC:10;")
        self.assert_cat("EX1601;", "EX1601050;")
        self.assert_wdt_healthy()


class MultiCATTests(MultiLayout, RadioTestCase):
    patches = (*FavoritesCATTests.patches, "shift-multi")
    layout = "KEYS,007"

    def test_fk_multi_panel_eligibility_and_no_invocation(self):
        # All non-momentary F-LIST IDs, all stock Menu 01-01..18-03 items, and TOOL:PWR.
        momentary = {18, 19, 41, 42}
        choices = [
            (f"FUNC:{n:02}", 0xC0 + n if n not in momentary else None)
            for n in STOCK["functions"].values()
        ]
        choices.extend(
            (
                f"MENU:{section:02}{row:02}",
                self.menu_index(f"{section:02}-{row:02}"),
            )
            for section, count in enumerate(STOCK["menu_counts"], 1)
            for row in range(1, count + 1)
        )
        choices.append(("TOOL:PWR", 0xA5))
        image = bytearray(self.sim.fram_bytes())
        settings = self.ram(0xFF8DCC, 6)
        cursor = self.ram(0xFF8CD6, 2)
        focus = self.ram(0xFF8CED, 4)
        active = self.ram(0xFF241C)
        for value, entry in choices:
            flag = "N" if entry is None else "Y"
            self.assert_cat(
                f"FK01Q,MULTI,SHIFT,{value};",
                f"FK01Q,MULTI,SHIFT,{value},{flag};",
                wait_ms=15,
            )
            reply = "FK01E,VALUE;" if entry is None else f"FK01V,MULTI,SHIFT,{value};"
            self.assert_cat(f"FK01W,MULTI,SHIFT,{value};", reply, wait_ms=15)
            if entry is not None:
                image[0x5804:0x5807] = bytes((0x53, 0xCA, entry))
            self.assertEqual(self.sim.fram_bytes(), image)
            self.assert_ram(0xFF241C, active)
            self.assert_ram(0xFF8DCC, settings)
            self.assert_ram(0xFF8CD6, cursor)
            self.assert_ram(0xFF8CED, focus)
            self.assert_ram(0xFF9060, bytes(4))
            self.assertEqual(self.toast_timer(), 0)
            self.assertFalse(self.dsp().tx_active)
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

    def test_fk_multi_invalid_and_busy_are_read_only(self):
        writes = self.sim.status().fram_write_count
        for value in (
            "MENU:0000",
            "MENU:1624",
            "FUNC:43",
            "FUNC:99",
            "PAGE:MODS",
            "TOOL:QTUNE",
            "TOOL:ABCDEFGHIJKLMNOPQR",
        ):
            self.assert_cat(
                f"FK01Q,MULTI,SHIFT,{value};", f"FK01Q,MULTI,SHIFT,{value},N;"
            )
            self.assert_cat(f"FK01W,MULTI,SHIFT,{value};", "FK01E,VALUE;")
        for body, error in (
            ("A,MULTI,SHIFT,999", "CURSOR"),
            ("A,MULTI,NORMA,999", "SLOT"),
            ("W,MULTI,SHIFTA,FUNC:43", "SLOT"),
            ("R,MULTI,SHIFT01", "FORMAT"),
            ("Q,MULTI,SHIFT,TOOL:ABCDEFGHIJKLMNOPQRS", "FORMAT"),
            ("R,MULTIX,NORMAL", "RESOURCE"),
            ("R,MULTI,SHIF", "SLOT"),
        ):
            self.assert_cat(f"FK01{body};", f"FK01E,{error};")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assert_fram(0x5804, b"\xff" * 3)
        with self.hold("F"):
            # Shift MULTI 0.5+ lazy-seeds in RAM only; preview leaves FRAM untouched.
            self.assert_fram(0x5804, b"\xff" * 3)
            image = self.sim.fram_bytes()
            writes = self.sim.status().fram_write_count
            for body in (
                "C,02",
                "A,MULTI,NORMAL,002",
                "R,MULTI,SHIFT",
                "Q,MULTI,NORMAL,FUNC:04",
                "W,MULTI,X,FUNC:10",
                "W,MULTI,SHIFT,FUNC:03",
            ):
                self.assert_cat(f"FK01{body};", "FK01E,BUSY;")
            self.assert_cat("FK02R,MULTI,SHIFT;", "FK01E,VERSION;")
            self.assert_cat("FK01W,MULTI,NORMAL,FUNC:0;", "FK01E,FORMAT;")
        self.assert_cat("FK01W,MULTI,SHIFT,TOOL:PWR;", "FK01V,MULTI,SHIFT,TOOL:PWR;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), image)
        self.cat("FA014200000;")
        self.ptt(True)
        self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
        self.assert_cat("FK01W,MULTI,NORMAL,MENU:1603;", "FK01E,BUSY;")
        self.ptt(False)
        self.assert_fram(0x5804, b"\xff" * 3)

    def test_fk_multi_panel_edits_and_divergence(self):
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(self.menu_index("02-01"))
        self.assert_cat("FK01W,MULTI,SHIFT,FUNC:03;", "FK01E,BUSY;")
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_in_menu("02-01", editing=False)
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:0201;")
        self.tap("F")
        self.turn_multi(3)
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;")
        image = bytearray(self.sim.fram_bytes())
        image[0x5806] = 0xCA
        self.sim.load_fram(bytes(image))
        writes = self.sim.status().fram_write_count
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;")
        self.assert_cat("FK01W,MULTI,SHIFT,FUNC:03;", "FK01E,SAVE;")
        self.assert_cat("FK01W,MULTI,SHIFT,MENU:1601;", "FK01E,SAVE;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), image)
        self.assert_ram(0xFF9008, b"S\xca\xc3")

    def test_fk_multi_bad_magic_or_shift_defaults_without_seeding(self):
        for invalid in (b"X\x03\xc3", b"M\x03\xff", b"M\x03\xe9", b"M\x03\xa5"):
            self.sim.restore(self._boot_snapshot)
            image = bytearray(self.sim.fram_bytes())
            image[0x5804:0x5807] = invalid
            self.sim.load_fram(bytes(image))
            writes = self.sim.status().fram_write_count
            self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:PWR;")
            self.assert_cat(
                "FK01W,MULTI,SHIFT,TOOL:PWR;", "FK01V,MULTI,SHIFT,TOOL:PWR;"
            )
            self.assertEqual(self.sim.status().fram_write_count, writes)
            self.assertEqual(self.sim.fram_bytes(), image)
            self.assert_cat(
                "FK01W,MULTI,SHIFT,MENU:1623;", "FK01V,MULTI,SHIFT,MENU:1623;"
            )
            image[0x5804:0x5807] = b"S\xca\x9a"
            self.assertEqual(self.sim.status().fram_write_count, writes + 3)
            self.assertEqual(self.sim.fram_bytes(), image)

    def test_shift_multi_takes_over_from_recalled_toast_favorite(self):
        self.cat("MD03;")
        self.cat("KS012;")
        self.assert_cat("FK01W,FAV,A,FUNC:30;", "FK01V,FAV,A,FUNC:30;")
        self.assert_cat("FK01W,MULTI,SHIFT,MENU:1603;", "FK01V,MULTI,SHIFT,MENU:1603;")
        pwr_before = self.cat("EX1603;")

        # Recall SPD and verify plain MULTI adjusts CW speed across turns.
        self.chord("F", "A")
        self.turn_multi(1)
        self.assertEqual(self.cat("KS;"), "KS013;")
        self.assertTrue(self.ram(0xFF2024)[0] & 2)

        # Pressing [F] dismisses the SPD toast; a fresh [F]+turn MULTI hands
        # off cleanly to shift-multi (sentinel 0xfe) without interference.
        self.tap("F")
        self.assertFalse(self.ram(0xFF2024)[0] & 2)
        with self.hold("F"):
            self.turn_multi(-1)
            self.assertNotEqual(self.cat("EX1603;"), pwr_before)
            self.assert_ram(0xFF2426, bytes([0xFE]))
            self.assertTrue(self.ram(0xFF2024)[0] & 2)
            self.assertEqual(self.cat("KS;"), "KS013;")
            # Subsequent ticks while [F] stays held leave shift-multi's 0xfe sentinel intact.
            self.advance(50)
            self.assert_ram(0xFF2426, bytes([0xFE]))
            self.assertTrue(self.ram(0xFF2024)[0] & 2)
        # Releasing [F] immediately dismisses shift-multi's 0xfe toast.
        self.assertFalse(self.ram(0xFF2024)[0] & 2)
        self.assert_no_toast(board="panel")


class IncompatibleMultiCATTests(RadioTestCase):
    patches = MultiCATTests.patches
    contract_ignored_byte_spans = ((0x469FC, 0x46A00),)

    @classmethod
    def stack_images(cls, session):
        main, panel = session.build_stack(cls.patches)
        assert main[0x469FC:0x46A00] == b"FKM2"
        image = bytearray(main)
        image[0x469FC:0x46A00] = b"FKM1"
        return bytes(image), panel

    def test_fk_multi_unknown_abi_not_discoverable_or_callable(self):
        with self.hold("F"):
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")
        writes = self.sim.status().fram_write_count
        self.assert_cat("FK01C,01;", "FK01C,01,KEYS,007,02;")
        self.assert_cat("FK01C,02;", "FK01C,02,END;")
        for body in (
            "R,MULTI,NORMAL",
            "A,MULTI,BAD,001",
            "Q,MULTI,SHIFT,FUNC:10",
            "W,MULTI,SHIFT,FUNC:10",
        ):
            self.assert_cat(f"FK01{body};", "FK01E,RESOURCE;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assert_fram(0x5804, b"\xff" * 3)


class MultiLegacyPagesCATTests(MultiLayout, LegacyPagesStack, RadioTestCase):
    patches = (*LegacyPagesStack.patches, "shift-multi")
    layout = None


class ModeKeysStack:
    patches = FavoritesCATTests.patches
    upstream_patches = ("ft891_modekeys",)


class ModeKeysCATTests(ModeKeysStack, OwnedLayout, RadioTestCase):
    def test_fk_keys_absent_with_community_modekeys(self):
        self.assert_no_global_keys(modes=True)
        self.cat("MD03;")
        self.assert_cat("MD0;", "MD03;")
        self.assert_no_global_keys(modes=True)

    def test_fk_modes_all_slots_and_mode_transitions(self):
        before = self.ram(0xFF2070)
        image = bytearray(self.sim.fram_bytes())
        writes = self.sim.status().fram_write_count
        for bank, prefix in enumerate(("SSB", "CW", "DATA", "FM")):
            for i, letter in enumerate("ABC"):
                slot = prefix + letter
                self.assert_cat(
                    f"FK01A,MODEKEYS,{slot},000;", f"FK01A,MODEKEYS,{slot},000,END;"
                )
                offset = 0x5602 + 3 * bank + i
                initial = image[offset]
                self.assert_cat(
                    f"FK01R,MODEKEYS,{slot};",
                    f"FK01V,MODEKEYS,{slot},FUNC:{initial:02};",
                )
                code = 20 + 3 * bank + i
                value = f"FUNC:{code:02}"
                reply = f"FK01V,MODEKEYS,{slot},{value};"
                self.assert_cat(
                    f"FK01Q,MODEKEYS,{slot},{value};",
                    f"FK01Q,MODEKEYS,{slot},{value},Y;",
                )
                for _ in range(2):
                    self.assert_cat(f"FK01W,MODEKEYS,{slot},{value};", reply)
                    self.assert_cat(f"FK01R,MODEKEYS,{slot};", reply)
                image[offset] = code
                writes += 3
                self.assertEqual(self.sim.status().fram_write_count, writes)
                self.assertEqual(self.sim.fram_bytes(), image)
                self.assert_ram(0xFF2070, before)
                self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, image[0x5602:0x5605])
        self.power_cycle()
        # Both sidebands, CW/R, RTTY-L/U, DATA-L/U and FM/AM.
        for command, bank in (
            ("3", 1),
            ("7", 1),
            ("6", 2),
            ("9", 2),
            ("8", 2),
            ("C", 2),
            ("4", 3),
            ("5", 3),
            ("1", 0),
            ("2", 0),
        ):
            self.cat(f"MD0{command};")
            self.assert_ram(0xFF8F08, bytes([bank]))
            self.assert_ram(
                MAIN_SOFT_KEY_ASSIGNMENTS, bytes(range(20 + bank * 3, 23 + bank * 3))
            )
            self.assert_fram(0x5602, bytes(range(20, 32)))
        self.assert_wdt_healthy()

    def test_fk_modes_live_panel_edits_and_snapshot(self):
        self.tap("F")
        self.tap("F")
        self.turn_multi(6)
        self.assert_in_flist()
        self.assert_cat("FK01W,MODEKEYS,SSBC,FUNC:10;", "FK01E,BUSY;")
        self.long_hold("B")
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((9, 18, 8, 1)))
        # modekeys 1.1 persists an in-mode F-LIST edit to FRAM immediately.
        self.assert_fram(0x5602, bytes((9, 18, 8)))
        self.power_cycle()
        self.assert_softkeys("SFT", "MOX", "NB", board="panel")
        self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((9, 18, 8, 1)))
        writes = self.sim.status().fram_write_count
        stock = self.fram(FRAM_KEYS, 4)
        self.assert_cat("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:18;")
        self.assert_cat("FK01W,MODEKEYS,SSBB,FUNC:18;", "FK01V,MODEKEYS,SSBB,FUNC:18;")
        self.assert_cat("FK01W,MODEKEYS,SSBA,FUNC:09;", "FK01V,MODEKEYS,SSBA,FUNC:09;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assert_cat("FK01W,MODEKEYS,CWC,FUNC:03;", "FK01V,MODEKEYS,CWC,FUNC:03;")
        self.assert_softkeys("SFT", "MOX", "NB", board="panel")
        self.assert_fram(0x5602, bytes((9, 18, 8, 9, 13, 3)))
        self.assert_cat("FK01W,MODEKEYS,SSBC,FUNC:10;", "FK01V,MODEKEYS,SSBC,FUNC:10;")
        self.assert_fram(0x5602, bytes((9, 18, 10, 9, 13, 3)))
        self.assert_fram(FRAM_KEYS, stock)
        self.assertEqual(self.sim.status().fram_write_count, writes + 6)
        self.assert_softkeys("SFT", "MOX", "WDH", board="panel")
        self.power_cycle()
        self.assert_softkeys("SFT", "MOX", "WDH", board="panel")
        self.cat("MD03;")
        self.assert_softkeys("SFT", "SCP", "MON", board="panel")
        self.assert_cat("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:18;")
        self.assert_cat("FK01W,MODEKEYS,SSBB,FUNC:15;", "FK01V,MODEKEYS,SSBB,FUNC:15;")
        self.cat("MD02;")
        self.assert_softkeys("SFT", "DNR", "WDH", board="panel")
        self.assert_wdt_healthy()

    def test_fk_modes_invalid_seed_or_partial_triple_does_not_repair(self):
        original = self.sim.fram_bytes()
        for address in (0x5600, 0x5607):
            image = bytearray(original)
            image[address] = 0xFF
            self.sim.load_fram(bytes(image))
            writes = self.sim.status().fram_write_count
            self.assert_cat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,FUNC:09;")
            self.assert_cat("FK01R,MODEKEYS,CWA;", "FK01E,SAVE;")
            self.assert_cat("FK01W,MODEKEYS,CWA,FUNC:10;", "FK01E,SAVE;")
            if address == 0x5600:
                self.assert_cat("FK01W,MODEKEYS,SSBB,FUNC:10;", "FK01E,SAVE;")
            self.assertEqual(self.sim.status().fram_write_count, writes)
            self.assertEqual(self.sim.fram_bytes(), image)
            self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((9, 13, 8)))


class MixedModeKeysCATTests(MultiLayout, ModeKeysStack, RadioTestCase):
    layout = "MODEKEYS,FFF"
    multi_actions = (
        ("PAGE:MODS", "Y"),
        ("TOOL:QTUNE", "Y"),
        ("TOOL:PWR", "Y"),
        ("TOOL:MODE", "Y"),
    )
    patches = (
        *ModeKeysStack.patches,
        "shift-multi",
        "function-pages",
        "lifecycle-bus",
        "tx-bus",
        "menu-bus",
        "swr-meter",
        "quick-tune",
        "mode-select",
    )
    upstream_patches = (
        *ModeKeysStack.upstream_patches,
        "ft891_bandupdown",
        "ft891_voltmeter",
    )

    def test_fk_modes_all_stock_ids_no_invocation(self):
        image = bytearray(self.sim.fram_bytes())
        active = self.ram(0xFF241C)
        for code in STOCK["functions"].values():
            value = f"FUNC:{code:02}"
            reply = f"FK01V,MODEKEYS,SSBA,{value};"
            self.assert_cat(
                f"FK01Q,MODEKEYS,SSBA,{value};",
                f"FK01Q,MODEKEYS,SSBA,{value},Y;",
                wait_ms=80,
            )
            self.assert_cat(f"FK01W,MODEKEYS,SSBA,{value};", reply, wait_ms=80)
            self.assert_cat("FK01R,MODEKEYS,SSBA;", reply, wait_ms=80)
            image[0x5602] = code
            self.assertEqual(self.sim.fram_bytes(), image)
            self.assert_ram(MAIN_SOFT_KEY_ASSIGNMENTS, bytes((code, 13, 8)))
            self.assert_ram(0xFF241C, active)
            self.assert_ram(0xFF23FC, b"\0")
            self.assertFalse(self.dsp().tx_active)
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

    def test_fk_modes_busy_precedence_and_denials(self):
        with self.hold("F"):
            # The first Shift MULTI preview seeds its own three bytes.
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")
            image = self.sim.fram_bytes()
            writes = self.sim.status().fram_write_count
            for body in (
                "C,01",
                "A,MODEKEYS,CWA,001",
                "Q,MODEKEYS,FMB,FUNC:13",
                "R,MODEKEYS,SSBA",
                "W,MODEKEYS,DATAC,FUNC:36",
                "W,MODEKEYS,X,FUNC:99",
            ):
                self.assert_cat(f"FK01{body};", "FK01E,BUSY;")
            self.assert_cat("FK02R,MODEKEYS,SSBA;", "FK01E,VERSION;")
            self.assert_cat("FK01W,MODEKEYS,X,FUNC:1;", "FK01E,FORMAT;")
        for value in (
            "FUNC:43",
            "FUNC:99",
            "MENU:1603",
            "PAGE:MODS",
            "TOOL:QTUNE",
            "TOOL:ABCDEFGHIJKLMNOPQR",
        ):
            self.assert_cat(
                f"FK01Q,MODEKEYS,DATAC,{value};", f"FK01Q,MODEKEYS,DATAC,{value},N;"
            )
            self.assert_cat(f"FK01W,MODEKEYS,DATAC,{value};", "FK01E,VALUE;")
        for slot in ("SSB", "SSBD", "CWAA", "RTTYA", "AMA", "DATAAA", "DATABX"):
            self.assert_cat(f"FK01W,MODEKEYS,{slot},FUNC:99;", "FK01E,SLOT;")
        self.assert_cat("FK01R,MODEKEYX,CWA;", "FK01E,RESOURCE;")
        self.assert_cat("FK01A,MODEKEYS,FMB,001;", "FK01E,CURSOR;")
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:PWR;")
        self.assertEqual(self.sim.status().fram_write_count, writes)
        self.assertEqual(self.sim.fram_bytes(), image)
        self.assert_cat(*VECTORS["exchange"]["change"])
        self.assert_cat(
            "FK01W,MODEKEYS,DATAC,FUNC:36;", "FK01V,MODEKEYS,DATAC,FUNC:36;"
        )
        self.assert_cat(*VECTORS["exchange"]["verify"])
        self.assert_wdt_healthy()


class FavoritesCATBusTests(RadioTestCase):
    patches = (
        *FavoritesCATTests.patches,
        "lifecycle-bus",
        "function-pages",
        "tx-bus",
        "menu-bus",
        "swr-meter",
        "quick-tune",
    )

    def test_fk_rejects_write_during_quick_tune(self):
        self.assert_cat("FK01C,01;", "FK01C,01,KEYS,007,02;")
        self.assert_cat("FK01Q,KEYS,B,TOOL:QTUNE;", "FK01Q,KEYS,B,TOOL:QTUNE,N;")
        self.assert_cat("FK01W,KEYS,B,TOOL:QTUNE;", "FK01E,VALUE;")
        self.cat("FA014200000;MD02;")
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;")
        self.start_quick_tune()
        self.assert_cat(VECTORS["exchange"]["change"][0], "FK01E,BUSY;")
        self.assert_cat("FK01W,KEYS,B,FUNC:00;", "FK01E,BUSY;")
        self.assert_ram(0xFF9034, b"\x03")  # FK did not cancel the bus owner.
        self.tap("F")
        self.assert_ram(0xFF9034, b"\0")
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;")
        self.assert_fram(FRAM_FAV_BASE, b"\xff" * 4)
        self.assert_wdt_healthy()


class FavoritesCATStackTests(MultiLayout, EmbeddedMainStack, RadioTestCase):
    layout = ("MODEKEYS,FFF", "PAGES,038")
    patches = (*EmbeddedMainStack.patches, "tx-bus")

    @classmethod
    def stack_images(cls, session):
        # Scope also patches DSP, which RadioSim doesn't execute. Exercise
        # just its pinned MAIN parser hook alongside VS and the other mods.
        path = session.flash_patches_dir / "ft891_scope.patch.json"
        if not path.exists():
            raise unittest.SkipTest(
                "needs ft891_scope from the pinned 891flash revision"
            )
        raw = read_upstream_patch(path)
        scope = {"targets": {"main": json.loads(raw)["targets"]["main"]}}
        regions = patch_regions(scope, {"main": session.stock_main}, "scope")["main"]
        main, _ = session.build_stack(cls.patches, cls.upstream_patches)
        image = bytearray(cls.fill_slots(main))
        written = bytearray(
            a != b for a, b in zip(image, session.stock_main, strict=True)
        )
        for region in regions:
            _apply_region_checked(image, written, region, board="main", owner="scope")
        return bytes(image), session.stock_panel

    def test_fk_coexists_with_id_ex_vs_zs(self):
        self.assert_cat("FK01W,FAV,B,MENU:1601;", "FK01V,FAV,B,MENU:1601;")
        for request, reply in VECTORS["transport"]:
            self.assert_cat(request, reply)
        for pair in (VECTORS["exchange"]["change"], VECTORS["exchange"]["verify"]):
            self.assert_cat("ID;", "ID0650;")
            self.assert_cat("EX1601;", "EX1601050;")
            self.assert_cat("VS;", self.vs_reply, wait_ms=250)
            self.assert_cat("ZS300;", "ZS00;")
            self.assert_cat(*pair)
        with self.hold("F"):
            self.assert_softkey(1, "HFP", inverted=True, board="panel")
        self.assert_wdt_healthy()


class MenuFavoritesMenuBusTests(RadioTestCase):
    """End-to-end Menu 19-xx binding, preview, live overlay, RO browse, and CAT FK."""

    patches = (
        "key-bus",
        "display-bus",
        "menu-bus",
        "swr-tone",  # 19-02 (slot 1)
        "swr-hold",  # 19-08 (slot 7)
        "menu-favorites",
    )
    contract_overlays = (
        ContractOverlaySpec(
            name="menu-favorites:menu-probe",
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

    def test_bind_preview_live_edit_ro_browse_and_cat_fk(self):
        # Seed menu cursor at 18-03 (0x9e) so Menu browse opens right before 19-02.
        fram = bytearray(self.sim.fram_bytes())
        fram[0x0156] = 0x9E
        fram[0x0157] = 3
        self.sim.load_fram(bytes(fram))
        self.power_cycle()

        # Open Menu (key-bus 2.0 s hold), scroll to 19-08 (slot 7 -> live 160), long-hold A.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(0x9E, editing=False)
        self.turn_multi(1)  # 19-02 (159)
        self.turn_multi(1)  # 19-08 (160)
        self.assert_in_menu(160, editing=False)
        self.long_hold("A", hold_ms=1100)

        # Scroll to 19-96 READ_ONLY probe (19-91=161, 19-93=162, 19-95=163, 19-96=164), long-hold B.
        for _ in range(4):
            self.turn_multi(1)
        self.assert_in_menu(164, editing=False)
        self.long_hold("B", hold_ms=1100)
        self.tap("F")
        self.assert_on_operating_screen()

        # Verify FRAM persistence (primary 0x5800 + sidecar 0x5bf0) and Shift preview labels.
        self.assert_fram(FRAM_FAV_BASE, bytes([0x46, 0x9F, 0x9F, 0xCA]))
        self.assert_fram(FRAM_FAV_MB_BASE, bytes([0x42, 7, 95, 0xFF]))
        with self.hold("F"):
            self.assert_softkey(0, "19-08", inverted=True, board="panel")
            self.assert_softkey(1, "19-96", inverted=True, board="panel")

        # Recall [F]+[A] -> editable 19-08 opens live RX MULTI overlay, step CW commits across reboot.
        before_val = self.cat("EX1908;")
        self.chord("F", "A")
        self.assert_on_operating_screen()
        self.assert_toast("SWR HOLD", board="panel")
        self.turn_multi(1)
        after_val = self.cat("EX1908;")
        self.assertNotEqual(after_val, before_val)
        self.tap("MULTI")  # dismiss overlay
        self.power_cycle()
        self.assertEqual(self.cat("EX1908;"), after_val)

        # Recall [F]+[B] -> READ_ONLY 19-96 opens Menu browse at live index 164 (never live overlay).
        self.chord("F", "B")
        self.assert_in_menu(164, editing=False)
        self.tap("F")
        self.assert_on_operating_screen()

        # CAT FK v1: Q/W/R for installed 19-xx, zero-write no-op, and invalid/uninstalled rejections.
        self.assert_cat("FK01R,FAV,A;", "FK01V,FAV,A,MENU:1908;")
        self.assert_cat("FK01R,FAV,B;", "FK01V,FAV,B,MENU:1996;")
        self.assert_cat("FK01Q,FAV,C,MENU:1902;", "FK01Q,FAV,C,MENU:1902,Y;")
        self.assert_cat("FK01Q,FAV,C,MENU:1901;", "FK01Q,FAV,C,MENU:1901,N;")
        self.assert_cat("FK01Q,FAV,C,MENU:1900;", "FK01Q,FAV,C,MENU:1900,N;")
        self.assert_cat("FK01Q,FAV,C,MENU:1997;", "FK01Q,FAV,C,MENU:1997,N;")
        self.assert_cat("FK01W,FAV,C,MENU:1901;", "FK01E,VALUE;")
        self.assert_cat("FK01Q,KEYS,A,MENU:1902;", "FK01Q,KEYS,A,MENU:1902,N;")
        self.assert_cat("FK01W,FAV,C,MENU:1902;", "FK01V,FAV,C,MENU:1902;")
        writes_before = self.sim.status().fram_write_count
        self.assert_cat("FK01W,FAV,C,MENU:1902;", "FK01V,FAV,C,MENU:1902;")
        self.assertEqual(self.sim.status().fram_write_count, writes_before)

        # Uninstalled slot (pre-seed slot 0 / 19-01 in FAV A): Shift preview shows N/A,
        # recall does not open Menu, and FK01R still reports MENU:1901.
        fram = bytearray(self.sim.fram_bytes())
        fram[FRAM_FAV_BASE : FRAM_FAV_BASE + 4] = bytes([0x46, 0x9F, 0x9F, 0x9F])
        fram[FRAM_FAV_MB_BASE : FRAM_FAV_MB_BASE + 4] = bytes([0x42, 0, 95, 1])
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        with self.hold("F"):
            self.assert_softkey(0, "N/A", inverted=True, board="panel")
        self.chord("F", "A")
        self.assert_on_operating_screen()
        self.assert_cat("FK01R,FAV,A;", "FK01V,FAV,A,MENU:1901;")
        self.assert_wdt_healthy()
