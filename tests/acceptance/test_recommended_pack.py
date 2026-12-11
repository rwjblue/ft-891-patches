"""Full 10-mod Recommended Pack integration acceptance tests.

Stacks all 6 local rwjblue/ft-891-patches mods together with 4 upstream
fventuri/891flash mods (voltmeter, bandupdown, quickdial_fine, waitdefer)
and verifies they compose with zero byte collisions and coexist cleanly on
the same booted virtual FT-891.
"""

from __future__ import annotations

from tools.acceptance import RadioTestCase


class RecommendedPackAcceptanceTests(RadioTestCase):
    patches = (
        "key-bus",
        "menu-favorites",
        "softkey-pages",
        "idle-multi",
        "dual-tx-meter",
        "band-filters",
    )
    upstream_patches = (
        "ft891_voltmeter",
        "ft891_bandupdown",
        "ft891_quickdial_fine",
        "ft891_waitdefer",
    )

    def test_all_shift_preview_plugins_render_simultaneously(self) -> None:
        self.assert_on_operating_screen()

        # Voltmeter renders live supply voltage into Page 0 without touching stock Page 4.
        self.assert_lcd_diff_against_stock(region=(0, 0, 160, 8), min_diff_pixels=10)

        # Holding [F] activates menu-favorites + softkey-pages + idle-multi previews at once!
        with self.hold("F"):
            self.assert_softkeys(
                "KEY", "PWR", "BFO", "PG2", inverted=(True, True, True, True)
            )
            self.assert_sub_line("MLT:HF SSB PWR")
            self.assert_softkeys(
                "KEY",
                "PWR",
                "BFO",
                "PG2",
                inverted=(True, True, True, True),
                board="panel",
            )
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

        self.assert_on_operating_screen()

    def test_all_mods_operate_together_without_interference(self) -> None:
        # 1. Flip softkey-pages to Page 2
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "DNR", "MON")

        # 2. Step TX power via idle-multi Dial 2 ([F] + turn MULTI)
        before_watts = int(self.cat("PC;")[2:5])
        with self.hold("F"):
            self.turn_multi(-2, step_ms=50, settle_ms=100)
            self.assert_toast("HF SSB PWR")
        self.assertLess(int(self.cat("PC;")[2:5]), before_watts)
        # Dismiss the active live toast cleanly (stock FT-891 uses the first keypress
        # while a toast is open to clear softkey_focus_timer rather than open F-LIST).
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_no_toast()

        # 3. Recall a favorite via menu-favorites ([F] + [A] -> 04-01) and return
        self.chord("F", "A")
        self.assert_in_menu("04-01", editing=False)
        self.tap("F")
        self.assert_on_operating_screen()

        # 4. Preserve per-band DSP settings via band-filters across band switch
        self.cat("BS02;")
        self.cat("NR01;")
        self.cat("BS05;")
        self.assertEqual(self.cat("NR0;"), "NR00;")
        self.cat("BS02;")
        self.assertEqual(self.cat("NR0;"), "NR01;")

        # 5. Key PTT and verify dual-tx-meter (Page 4) coexists with voltmeter (Page 0)
        self.cat("FA014200000;")
        rx_lcd = self.lcd()
        self.set_meters(fwd_power=0xC0, rev_power=0x10)
        self.ptt(True, settle_ms=350)
        self.assert_dual_tx_meter("SWR", min_bar=50)
        self.assert_lcd_changed(rx_lcd, region=(20, 32, 120, 8), min_diff_pixels=20)
        self.ptt(False, settle_ms=350)
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)
