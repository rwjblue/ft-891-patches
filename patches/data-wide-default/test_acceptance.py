"""Acceptance tests for patches/data-wide-default on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

# Stock MAIN 01-10 DATA mode filter RAM addresses inside the 90-byte VFO record.
MAIN_DATA_FILTER_FLAGS = 0xFF2099  # bit 1 = WDH enabled
MAIN_DATA_WIDTH_NAR = 0xFF209E
MAIN_DATA_WIDTH_NORM = 0xFF209F


class DataWideDefaultAcceptanceTests(RadioTestCase):
    patches = ("menu-bus", "data-wide-default")

    def test_data_u_and_data_l_default_to_3000hz_with_wdh_off(self) -> None:
        self.assert_on_operating_screen()

        # Switch to 20 m DATA-U: WDH is OFF, NAR is OFF -> must select 3000 Hz (index 16).
        self.cat("FA014074000;MD0C;", wait_ms=150)
        self.assertEqual(self.cat("SH0;"), "SH0017;")
        self.assertEqual(self.dsp().width_code[4], 16)
        self.assert_ram(MAIN_DATA_WIDTH_NORM, b"\x10")

        # Toggle NAR ON -> drops to stock 300 Hz (index 5); NAR OFF restores 3000 Hz (16).
        self.cat("NA01;", wait_ms=150)
        self.assertEqual(self.cat("SH0;"), "SH0006;")
        self.assertEqual(self.dsp().width_code[4], 5)
        self.assert_ram(MAIN_DATA_WIDTH_NAR, b"\x05")

        self.cat("NA00;", wait_ms=150)
        self.assertEqual(self.cat("SH0;"), "SH0017;")
        self.assertEqual(self.dsp().width_code[4], 16)

        # DATA-L also defaults to 3000 Hz.
        self.cat("MD08;", wait_ms=150)
        self.assertEqual(self.cat("SH0;"), "SH0017;")
        self.assertEqual(self.dsp().width_code[4], 16)

    def test_cat_reset_restores_saved_normal_width_but_not_narrow(self) -> None:
        for mode in ("C", "8"):
            with self.subTest(mode=mode):
                self.cat(f"FA014074000;MD0{mode};NA00;SH0010;", wait_ms=150)
                self.assert_ram(MAIN_DATA_WIDTH_NORM, bytes([9]))
                self.cat("SH0000;", wait_ms=150)
                # WDH-off alone would mask a stale 500 Hz manual setting.
                self.assert_ram(MAIN_DATA_WIDTH_NORM, bytes([16]))
                self.assertEqual(self.cat("SH0;"), "SH0017;")
                self.assertEqual(self.dsp().width_code[4], 16)
                self.cat("NA01;SH0000;", wait_ms=150)
                self.assert_ram(MAIN_DATA_WIDTH_NAR, bytes([5]))
                self.assertEqual(self.dsp().width_code[4], 5)
                self.cat("NA00;")

    def test_band_change_resets_data_normal_width_to_3000hz_and_other_modes_unchanged(
        self,
    ) -> None:
        # On 40 m DATA-U, modify data_normal_width via CAT SH0010; (500 Hz), then change bands.
        self.cat("BS02;MD0C;SH0010;", wait_ms=150)
        self.assert_ram(MAIN_DATA_WIDTH_NORM, b"\x09")

        # Switching away and back (without band-filters) triggers filter_reset -> resets to 0x10 (3000 Hz).
        self.cat("BS05;", wait_ms=150)
        self.cat("BS02;", wait_ms=150)
        self.assert_ram(MAIN_DATA_WIDTH_NORM, b"\x10")
        self.assertEqual(self.cat("SH0;"), "SH0017;")
        self.assertEqual(self.dsp().width_code[4], 16)

        # Verify SSB (2400 Hz = index 13), CW (2400 Hz = index 15), and RTTY (500 Hz = index 9) are untouched.
        self.cat("FA014200000;MD02;", wait_ms=150)
        self.assertEqual(self.dsp().width_code[1], 13)
        self.cat("FA014060000;MD03;", wait_ms=150)
        self.assertEqual(self.dsp().width_code[2], 15)
        self.cat("FA014085000;MD06;", wait_ms=150)
        self.assertEqual(self.dsp().width_code[3], 9)

        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)

    def test_menu_1907_live_vfo_refresh_cat_reset_and_persistence(self) -> None:
        # Default 7 (3000Hz)
        self.assertEqual(self.cat("EX1907;"), "EX19077;")
        self.assertEqual(self.cat("EX19078;"), "?;")

        self.cat("FA014074000;MD0C;NA00;", wait_ms=150)
        self.assertEqual(self.dsp().width_code[4], 16)  # 3000 Hz

        # Switch to 3 (1400Hz -> code 12) via CAT EX19073; -> live VFO refresh updates DSP immediately!
        self.assertEqual(self.cat("EX19073;", wait_ms=200), "")
        self.assertEqual(self.cat("EX1907;"), "EX19073;")
        self.assertEqual(self.dsp().width_code[4], 12)
        self.assertEqual(self.cat("SH0;"), "SH0013;")

        # Manual WDH=ON override (SH0110; = 500 Hz) + SH0000; reset restores 1400 Hz (12), NAR still 300 Hz (5)
        self.cat("SH0110;", wait_ms=150)
        self.assertEqual(self.dsp().width_code[4], 9)
        self.assert_ram(MAIN_DATA_WIDTH_NORM, bytes([9]))
        self.cat("SH0000;", wait_ms=150)
        self.assertEqual(self.dsp().width_code[4], 12)
        self.assert_ram(MAIN_DATA_WIDTH_NORM, bytes([12]))
        self.cat("NA01;", wait_ms=150)
        self.assertEqual(self.dsp().width_code[4], 5)
        self.cat("NA00;", wait_ms=150)
        self.assertEqual(self.dsp().width_code[4], 12)

        # Survives power cycle
        self.power_cycle()
        self.assertEqual(self.cat("EX1907;"), "EX19073;")
        self.assertEqual(self.dsp().width_code[4], 12)
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)
