"""Full 13-mod Recommended Pack integration acceptance tests.

Stacks all 10 local rwjblue/ft-891-patches mods together with 3 upstream
pinned rwjblue/891flash mods (voltmeter, bandupdown, quickdial_fine)
and verifies they compose with zero byte collisions, pass strict WDT
watchdog timing guards, and coexist cleanly on the same booted virtual FT-891.
"""

from __future__ import annotations

from tools.acceptance import UPSTREAM_RECOMMENDED, RadioTestCase


class RecommendedPackAcceptanceTests(RadioTestCase):
    patches = (
        "key-bus",
        "menu-favorites",
        "softkey-pages",
        "idle-multi",
        "dual-tx-meter",
        "band-filters",
        "data-wide-default",
        "profiles",
        "quick-tune",
        "atas-tune",
    )
    upstream_patches = UPSTREAM_RECOMMENDED

    def test_erased_fram_cold_boot(self) -> None:
        self.cold_boot_erased_fram()
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()
        self.assert_ram(0xFF9038, bytes([0]))  # Default ATAS preset
        self.assert_fram(0x5B60, b"\xff\xff")
        with self.hold("F"):
            self.assert_softkey(3, "PG2", inverted=True)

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

    def test_profile_round_trip_with_idle_multi_and_band_filters(self):
        self.set_cat("MD02;", "PC037;", "KS025;")
        self.assert_cat("MD0;PC;KS;", "MD02;PC037;KS025;")
        self.chord("F", "QMB")
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P1:SSB", board="panel")
        self.set_cat("PC050;", "KS031;", "MD01;")
        self.assert_cat("MD0;PC;KS;", "MD01;PC050;KS031;")
        self.chord("F", "QMB")
        self.tap("MULTI")
        self.assert_sub_line("LOADED P1:SSB", board="panel")
        self.assertEqual(self.cat("MD0;PC;KS;"), "MD02;PC037;KS025;")

    def set_cat(self, *commands: str) -> None:
        # Pace writes across mode changes. A burst can return ?; and leave
        # the previous mode selected going into the Quick Tune check.
        for command in commands:
            self.assertEqual(self.cat(command, wait_ms=150), "", command)

    def test_all_mods_operate_together_without_interference(self) -> None:
        # 1. Flip softkey-pages to Page 2
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "DNR", "MON")

        # 2. Step TX power via idle-multi Dial 2 ([F] + turn MULTI)
        before_watts = int(self.cat("PC;")[2:5])
        with self.hold("F"):
            self.turn_multi(-2, step_ms=50, settle_ms=100)
            # MAIN may be rebuilding the next frame; read the displayed one.
            self.assert_toast("HF SSB PWR", board="panel")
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

        # 6. Open Operating Profiles ([F] + [QMB]), verify P1:SSB picker, and cancel cleanly
        self.chord("F", "QMB")
        self.assert_sub_line("P1:SSB", contains=True)
        self.tap("QMB")
        self.assert_on_operating_screen()

        # 7. Switch to CW with break-in and verify live CW paddle keying (IO_PORT2 bit 3)
        self.set_cat("FA014060000;", "MD03;", "BI1;")
        self.cw_key(dot=True, settle_ms=250)
        self.assertTrue(self.dsp().tx_active)
        self.assertTrue(self.sim.status().tx_led)
        self.cw_key(dot=False, settle_ms=600)
        self.assertFalse(self.dsp().tx_active)
        self.assertFalse(self.sim.status().tx_led)

        # 8. Verify DATA-U defaults to 3000 Hz via data-wide-default alongside band-filters
        self.set_cat("FA014074000;", "MD0C;")
        self.assertEqual(self.cat("SH0;"), "SH0017;")
        self.assertEqual(self.dsp().width_code[4], 16)

        # 9. Trigger 5 W Quick Tune via [F]+[A/B], verify SWR+PO dual meter, and abort on key
        self.set_cat("FA014200000;", "MD02;", "PC050;", "MS0;")
        self.set_meters(fwd_power=0x80, rev_power=0x18)
        popup = self.panel_ram(0xFF2965)
        self.chord("F", "AB", settle_ms=350)
        self.assertTrue(self.dsp().tx_active)
        self.assertEqual(self.sim.read_main_ram_bytes(0xFF2C2E, 1)[0] & 0x0F, 2)
        self.assertEqual(self.panel_ram(0xFF2967)[0] & 15, 2)
        self.assertEqual(self.panel_ram(0xFF2965), popup)
        self.assert_dual_tx_meter("PO", min_bar=1)
        self.tap("CLAR", settle_ms=350)
        self.assertFalse(self.dsp().tx_active)
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertEqual(self.cat("MD0;"), "MD02;")

        # 10. Cycle atas-tune SWR target via [F]+[V/M] and verify live banner
        self.cat("EX16152;")
        self.chord("F", "VM", settle_ms=100)
        self.assert_sub_line("ATAS SWR<=1.8", contains=True)
        self.assertEqual(self.fram(0x5B60, 2), bytes([0xA7, 1]))

        # 11. Confirm MAIN + PANEL watchdogs remained armed and within tight kick bounds
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)
