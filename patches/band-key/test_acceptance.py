"""Dual-MCU RadioSim acceptance tests for patches/band-key (Menu 19-05)."""

from __future__ import annotations

from tools.acceptance import MAIN_PANEL_POPUP_FLAGS, RadioTestCase

BAND_PICKER = 0x40
MODE_PICKER = 0x20
BAND_OR_MODE = 0x60
MAIN_ECO_STAGE = 0xFF905C


class BandKeyAcceptanceTests(RadioTestCase):
    patches = ("key-bus", "menu-bus", "band-key")

    def _popup(self) -> int:
        return self.ram(MAIN_PANEL_POPUP_FLAGS)[0] & BAND_OR_MODE

    def test_default_picker(self) -> None:
        self.assertEqual(self.cat("EX1905;"), "EX19050;")
        self.assertEqual(self.cat("EX19052;"), "?;")
        self.tap("BAND")
        self.assertEqual(self._popup(), BAND_PICKER)
        self.tap("F")
        self.assert_on_operating_screen()

    def test_updn_step_chord_repeat_mode_select_and_tx_lockout(self) -> None:
        self.assertEqual(self.cat("EX19051;"), "")
        self.assertEqual(self.cat("EX1905;"), "EX19051;")

        # Short tap BAND -> step UP; FAST alone -> toggle FAST on release
        self.tap("BAND", hold_ms=100)
        self.assert_on_operating_screen()
        self.assert_cat("FA;", "FA010100000;")

        self.tap("FAST")
        self.assert_cat("FS;", "FS1;")
        self.tap("FAST")
        self.assert_cat("FS;", "FS0;")

        # FAST held + repeated BAND taps -> two DOWN steps, FAST stays OFF
        self.press("FAST")
        self.tap("BAND")
        self.assert_cat("FA;", "FA007000000;")
        self.tap("BAND")
        self.release("FAST")
        self.assert_cat("FA;", "FA005354000;")
        self.assert_cat("FS;", "FS0;")

        # Reverse press order (BAND pressed first, then FAST) -> steps DOWN cleanly too
        self.chord("BAND", "FAST", pre_ms=120, key_ms=120, settle_ms=260)
        self.assert_on_operating_screen()
        self.assert_cat("FA;", "FA003500000;")
        self.assert_cat("FS;", "FS0;")

        # Long hold BAND -> stock MODE SELECT opens cleanly
        self.press("BAND", settle_ms=1200)
        self.assertEqual(self._popup(), MODE_PICKER)
        self.release("BAND")
        self.tap("F")
        self.assert_on_operating_screen()

        # Inside Menu, band-key passes through to stock: [BAND] must not step bands
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu()
        self.tap("BAND")
        self.assert_cat("FA;", "FA003500000;")
        if not self.on_operating_screen():
            self.tap("F")
        self.assert_on_operating_screen()

        # TX blocks UP, DOWN, and MODE SELECT
        self.ptt(True, settle_ms=300)
        self.tap("BAND")
        self.assert_cat("FA;", "FA003500000;")
        self.chord("FAST", "BAND")
        self.assert_cat("FA;", "FA003500000;")
        self.ptt(False, settle_ms=300)
        self.assert_wdt_healthy()

    def test_menu_1905_picker_mode_toggle_and_persistence(self) -> None:
        # Check the edit-mode reset before saving UP-DN via Menu 19-05.
        fram = bytearray(self.sim.fram_bytes())
        fram[0x0156] = 0x9E  # 18-03
        fram[0x0157] = 3
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(1)  # 19-05
        row = self.ram(0xFF8CD7, 1)[0]
        raw = self.panel_ram(0xFF2A8C + row * 50, 50)
        self.assertEqual(raw[0:5], b"19-05")
        self.assertEqual(raw[5:15], b"MODS      ")
        self.assertEqual(raw[15:30], b"BAND KEY       ")
        self.assertEqual(raw[35:45], b"PICKER    ")
        self.tap("MULTI")
        self.turn_multi(1)
        value_addr = 0xFF2A8C + row * 50 + 35
        self.assertEqual(self.panel_ram(value_addr, 10), b"UP-DN     ")
        self.tap("CLAR")
        self.assertEqual(self.panel_ram(value_addr, 10), b"PICKER    ")
        self.turn_multi(1)
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()
        self.power_cycle()
        self.assertEqual(self.cat("EX1905;"), "EX19051;")
        self.tap("BAND")
        self.assert_on_operating_screen()
        self.assert_cat("FA;", "FA010100000;")

        # Switching back to PICKER via CAT must replace the saved UP-DN choice.
        self.assertEqual(self.cat("EX19050;"), "")
        self.power_cycle()
        self.assertEqual(self.cat("EX1905;"), "EX19050;")
        self.assert_wdt_healthy()


class BandKeyWithModeSelectTests(RadioTestCase):
    """Verify band-key coexists cleanly with mode-select in both PICKER and UP-DN."""

    patches = ("key-bus", "menu-bus", "mode-select", "band-key")

    def test_mode_select_works_in_both_updn_and_picker_modes(self) -> None:
        # UP-DN: tap BAND steps up, long-hold BAND opens enhanced MODE SELECT
        self.assertEqual(self.cat("EX19051;"), "")
        self.tap("BAND")
        self.assert_cat("FA;", "FA010100000;")
        self.press("BAND", settle_ms=1200)
        self.assertEqual(self.ram(MAIN_PANEL_POPUP_FLAGS)[0] & MODE_PICKER, MODE_PICKER)
        self.release("BAND")
        self.tap("F")
        self.assert_on_operating_screen()

        # PICKER mode: tap BAND opens BAND SELECT cleanly with mode-select active
        self.assertEqual(self.cat("EX19050;"), "")
        self.tap("BAND")
        self.assertEqual(self.ram(MAIN_PANEL_POPUP_FLAGS)[0] & BAND_PICKER, BAND_PICKER)
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()


class BandKeyWithEcoDimTests(RadioTestCase):
    """Verify key-bus band-key respects eco-dim Stage 2 dark first-press wake/swallow."""

    patches = ("key-bus", "lifecycle-bus", "menu-bus", "eco-dim", "band-key")

    def test_fast_and_fast_band_wake_eco_dim_without_blind_action(self) -> None:
        self.assert_cat("FA;", "FA007000000;")
        self.assert_cat("FS;", "FS0;")
        self.assertEqual(self.cat("EX19051;"), "")  # UP-DN enables FAST+BAND
        self.assertEqual(self.cat("EX19041;", wait_ms=150), "")  # 15 s eco-dim
        self.sim.step_ms(31000)
        self.assertEqual(self.ram(MAIN_ECO_STAGE, 1)[0], 2)
        dark = self.sim.snapshot()

        # 1. Tapping FAST in Stage 2 Dark wakes screen and swallows FAST toggle!
        self.tap("FAST")
        self.assertEqual(self.ram(MAIN_ECO_STAGE, 1)[0], 0)
        self.assert_cat("FS;", "FS0;")

        # 2. Pressing FAST+BAND in Stage 2 Dark wakes screen without stepping band or toggling FAST!
        self.sim.restore(dark)
        self.chord("FAST", "BAND")
        self.assertEqual(self.ram(MAIN_ECO_STAGE, 1)[0], 0)
        self.assert_cat("FA;", "FA007000000;")
        self.assert_cat("FS;", "FS0;")

        # 3. Once awake, FAST+BAND steps down cleanly as normal!
        self.chord("FAST", "BAND")
        self.assert_cat("FA;", "FA005354000;")
        self.assert_cat("FS;", "FS0;")
        self.assert_wdt_healthy()
