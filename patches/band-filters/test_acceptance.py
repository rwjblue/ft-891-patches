"""Acceptance tests for patches/band-filters on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

# Stock MAIN 01-10 per-band SSB IF width byte inside the 90-byte VFO record (0xff2070..0xff20c9).
MAIN_SSB_WIDTH_NORM = 0xFF2081


class BandFiltersAcceptanceTests(RadioTestCase):
    patches = ("menu-bus", "band-filters")

    def test_filters_and_dsp_preserved_independently_across_band_changes(self) -> None:
        self.assert_on_operating_screen()

        # Select 40 m (band 02) in USB and dial in custom IF width, IF shift, DNR, and Contour.
        self.cat("BS02;")
        self.cat("MD02;")  # USB
        self.cat("SH0010;")  # IF width index 10 (0x09 in 0xff2081)
        self.cat("IS01+0200;")  # IF shift ON, +200 Hz
        self.cat("NR01;")  # DNR ON
        self.cat("RL008;")  # DNR level 8
        self.cat("CO000001;")  # Contour ON

        self.assert_ram(MAIN_SSB_WIDTH_NORM, b"\x09")
        self.assertEqual(self.cat("IS0;"), "IS01+0200;")
        self.assertEqual(self.cat("NR0;"), "NR01;")
        self.assertEqual(self.cat("RL0;"), "RL008;")
        self.assertEqual(self.cat("CO00;"), "CO000001;")
        self.assertEqual(self.dsp().dnr_level, 8)

        # Switch to 20 m (band 05) — 20 m starts with its own clean defaults.
        self.cat("BS05;")
        self.assertEqual(self.cat("IS0;"), "IS00+0000;")
        self.assertEqual(self.cat("NR0;"), "NR00;")
        self.assertEqual(self.cat("CO00;"), "CO000000;")

        # Return to 40 m (band 02) — all filter & DSP settings must still be intact!
        self.cat("BS02;")
        self.assert_ram(MAIN_SSB_WIDTH_NORM, b"\x09")
        self.assertEqual(self.cat("IS0;"), "IS01+0200;")
        self.assertEqual(self.cat("NR0;"), "NR01;")
        self.assertEqual(self.cat("RL0;"), "RL008;")
        self.assertEqual(self.cat("CO00;"), "CO000001;")
        self.assertEqual(self.dsp().dnr_level, 8)

    def test_filters_preserved_across_ab_swap_and_power_cycle(self) -> None:
        self.cat("BS02;")
        self.cat("MD02;")
        self.cat("IS01-0160;")
        self.cat("NR01;")
        self.cat("RL006;")

        # Swap VFO A <-> VFO B via front-panel [A/B] button and swap back.
        self.tap("AB")
        self.tap("AB")
        self.assertEqual(self.cat("IS0;"), "IS01-0160;")
        self.assertEqual(self.cat("NR0;"), "NR01;")
        self.assertEqual(self.cat("RL0;"), "RL006;")

        # Power cycle and verify the FRAM band record restores intact.
        self.power_cycle()
        self.assertEqual(self.cat("IS0;"), "IS01-0160;")
        self.assertEqual(self.cat("NR0;"), "NR01;")
        self.assertEqual(self.cat("RL0;"), "RL006;")

    def test_clarifier_stays_isolated_per_band(self) -> None:
        self.cat("BS02;")
        self.cat("CF010;")  # Enable RX Clarifier on 40 m
        self.assertEqual(self.cat("CF0;"), "CF010;")

        # Switch to 20 m: Clarifier should NOT bleed onto 20 m.
        self.cat("BS05;")
        self.assertEqual(self.cat("CF0;"), "CF000;")

        # Switch back to 40 m: Clarifier is restored ON.
        self.cat("BS02;")
        self.assertEqual(self.cat("CF0;"), "CF010;")

    def test_menu_1906_sft_wdh_and_off_modes_with_persistence(self) -> None:
        # Default 2 (ALL)
        self.assertEqual(self.cat("EX1906;"), "EX19062;")
        self.assertEqual(self.cat("EX19063;"), "?;")

        # Mode 1 (SFT+WDH): keeps IF WIDTH + IF SHIFT on 40 m, resets DNR/Contour/Clarifier
        self.assertEqual(self.cat("EX19061;"), "")
        self.power_cycle()
        self.assertEqual(self.cat("EX1906;"), "EX19061;")
        self.cat("BS02;MD02;SH0010;IS01+0200;NR01;RL008;CO000001;CF010;", wait_ms=150)
        self.cat("BS05;", wait_ms=150)
        self.cat("BS02;", wait_ms=150)
        self.assert_ram(MAIN_SSB_WIDTH_NORM, b"\x09")
        self.assertEqual(self.cat("IS0;"), "IS01+0200;")
        self.assertEqual(self.cat("NR0;"), "NR00;")
        self.assertEqual(self.cat("CO00;"), "CO000000;")
        self.assertEqual(self.cat("CF0;"), "CF000;")

        # Mode 0 (OFF): stock filter_reset clears IF SHIFT + IF WIDTH too
        self.assertEqual(self.cat("EX19060;"), "")
        self.cat("BS02;MD02;SH0010;IS01+0200;", wait_ms=150)
        self.cat("BS05;", wait_ms=150)
        self.cat("BS02;", wait_ms=150)
        self.assertEqual(self.cat("IS0;"), "IS00+0000;")
        self.assert_ram(MAIN_SSB_WIDTH_NORM, b"\x0d")  # stock SSB 2400 Hz
        self.assert_wdt_healthy()
