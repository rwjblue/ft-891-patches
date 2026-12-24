"""Full Recommended Pack integration acceptance tests.

Resolves the latest published Recommended distribution from
``ft-891-firmware-study/data/firmware-distributions`` and verifies all local
and pinned upstream ``rwjblue/891flash`` patches compose with zero byte
collisions, pass strict WDT watchdog timing guards, and coexist cleanly on the
same booted virtual FT-891.
"""

from __future__ import annotations

from tools.acceptance import (
    RadioTestCase,
    RecommendedDistStack,
    RecommendedLayeredStack,
    lcd_region_diff_count,
)
from tools.patchbuild import ROOT


class RecommendedPackAcceptanceTests(RecommendedDistStack, RadioTestCase):
    """Latest published Recommended distribution stack (MAIN + PANEL)."""

    def test_build_version_cat_identity(self) -> None:
        self.assert_on_operating_screen()
        self.assert_cat("VS;", self.vs_reply)
        self.assert_wdt_healthy()

    def test_mode_picker_and_global_bfo_favorite(self):
        self.long_hold("BAND")
        self.tap("MULTI")
        self.turn_multi(1)
        self.assertEqual(self.panel_ram(0xFF2A19, 3), b"\x02\x0a\0")
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assertEqual(self.operating_payload(board="panel")[1], 1)
        self.assert_cat("EX1905;", "EX19050;")  # PICKER by default
        self.assert_cat("EX19051;", "")  # UP-DN for the round trip
        self.tap("BAND")
        self.assert_cat("FA;", "FA010100000;")
        self.chord("FAST", "BAND")
        self.assert_cat("FA;", "FA007000000;")
        self.assert_cat("MD0;", "MD02;")
        self.assert_cat("FK01W,FAV,C,MENU:1107;", "FK01V,FAV,C,MENU:1107;")
        self.chord("F", "C")
        self.assert_toast("SSB BFO", board="panel")
        self.assertIn(b"AUTO", self.operating_payload(board="panel"))
        self.turn_multi(-1)
        self.assertEqual(self.ram(0xFF8D6C)[0] & 3, 1)
        self.tap("MULTI")
        self.assertEqual(self.operating_payload(board="panel")[1], 0)
        self.assert_cat("MD0;", "MD02;")
        self.assert_wdt_healthy()

    def test_erased_fram_cold_boot(self) -> None:
        self.cold_boot_erased_fram()
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()
        self.assert_cat("VS;", self.vs_reply)
        with self.hold("F"):
            self.assert_softkey(3, "PG2", inverted=True, board="panel")
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

    def test_all_shift_preview_plugins_render_simultaneously(self) -> None:
        self.assert_on_operating_screen()

        # Voltmeter renders live supply voltage into Page 0 without touching stock Page 4.
        self.assert_lcd_diff_against_stock(region=(0, 0, 160, 8), min_diff_pixels=10)

        # Holding [F] activates menu-favorites + softkey-pages + shift-multi previews at once!
        with self.hold("F", hold_ms=560):
            self.assert_softkeys(
                "DNR", "IPO", "WDH", "PG2", inverted=(True, True, True, True)
            )
            self.assert_sub_line("MLT:HF SSB PWR")
            self.assert_softkeys(
                "DNR",
                "IPO",
                "WDH",
                "PG2",
                inverted=(True, True, True, True),
                board="panel",
            )
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

        self.assert_on_operating_screen()

    def test_voltmeter_yields_to_dvs_play_box(self) -> None:
        self.assert_on_operating_screen()
        self.assertEqual(self.panel_ram(0xFF2962)[0] & 0x04, 0)
        self.assert_lcd_diff_against_stock(region=(140, 0, 20, 8), min_diff_pixels=20)

        # Start DVS voice playback (PB01;): voltmeter v1.1 must yield to the
        # top-right PLAY status box across initial draw and subsequent flushes.
        self.assertEqual(self.cat("PB01;", wait_ms=350), "")
        self.assertNotEqual(self.panel_ram(0xFF2962)[0] & 0x04, 0)
        patched_play_lcd = self.lcd()
        self.advance(300)
        patched_play_flushed_lcd = self.lcd()

        # Stop playback (PB00;) and confirm NN.NV restores cleanly.
        self.assertEqual(self.cat("PB00;", wait_ms=350), "")
        self.assertEqual(self.panel_ram(0xFF2962)[0] & 0x04, 0)
        self.assert_lcd_diff_against_stock(region=(140, 0, 20, 8), min_diff_pixels=20)
        self.assert_wdt_healthy()

        # Capture stock LCD under the exact same PB01; sequence and confirm zero
        # pixel corruption inside the top-right PLAY box (cols 108..160, pages 0..1).
        self.restore_baseline(self._session.boot_snapshot((), ())[0])
        stock_idle_lcd = self.lcd()
        self.assertEqual(self.cat("PB01;", wait_ms=350), "")
        stock_play_lcd = self.lcd()
        self.advance(300)
        stock_play_flushed_lcd = self.lcd()

        self.assertGreaterEqual(
            lcd_region_diff_count(
                stock_idle_lcd, stock_play_lcd, region=(108, 0, 52, 16)
            ),
            30,
        )
        self.assertEqual(
            lcd_region_diff_count(
                stock_play_lcd, patched_play_lcd, region=(108, 0, 52, 16)
            ),
            0,
        )
        self.assertEqual(
            lcd_region_diff_count(
                stock_play_flushed_lcd,
                patched_play_flushed_lcd,
                region=(108, 0, 52, 16),
            ),
            0,
        )

    def test_profile_round_trip_with_shift_multi_and_band_filters(self):
        self.set_cat("MD02;", "PC037;", "KS025;")
        self.assert_profile("MD02;", "PC037;", "KS025;")
        self.open_profiles()
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P1:SSB", board="panel")
        self.set_cat("PC050;", "KS031;", "MD01;")
        self.assert_profile("MD01;", "PC050;", "KS031;")
        self.open_profiles()
        self.tap("MULTI")
        self.assert_sub_line("LOADED P1:SSB", board="panel")
        self.assert_profile("MD02;", "PC037;", "KS025;")

    def assert_profile(self, mode: str, power: str, speed: str) -> None:
        # Wait for each reply. With either version of softkey-pages, a burst
        # can lose PC and return ?; depending on when the display refreshes.
        self.assert_cat("MD0;", mode)
        self.assert_cat("PC;", power)
        self.assert_cat("KS;", speed)

    def set_cat(self, *commands: str) -> None:
        # Pace writes across mode changes. A burst can return ?; and leave
        # the previous mode selected going into the Quick Tune check.
        for command in commands:
            self.assertEqual(self.cat(command, wait_ms=150), "", command)

    def test_all_mods_operate_together_without_interference(self) -> None:
        # 1. Fresh SSB Page 1 defaults, then flip softkey-pages to universal Page 2
        self.assert_softkeys("WDH", "SFT", "DNF")
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "MODS")

        # 2. Step TX power via Shift MULTI ([F] + turn MULTI)
        before_watts = int(self.cat("PC;")[2:5])
        with self.hold("F"):
            self.turn_multi(-2, step_ms=50, settle_ms=100)
            # MAIN may be rebuilding the next frame; read the displayed one.
            self.assert_toast("AUTO:HF SSB", board="panel")
        self.assertLess(int(self.cat("PC;")[2:5]), before_watts)
        # Releasing [F] immediately dismisses Shift MULTI's live toast cleanly.
        self.assert_on_operating_screen()
        self.assert_no_toast(board="panel")

        # 3. Recall default favorite via menu-favorites ([F] + [A] -> DNR) and restore
        self.assertEqual(self.cat("NR0;"), "NR00;")
        self.chord("F", "A")
        self.assert_on_operating_screen()
        self.assertEqual(self.cat("NR0;"), "NR01;")
        self.tap("F")
        self.chord("F", "A")
        self.assertEqual(self.cat("NR0;"), "NR00;")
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

        # 6. Open the four-slot picker through MODS and cancel cleanly.
        self.open_profiles()
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 1: EMPTY")
        self.long_hold("F")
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

        # 9. Start Quick Tune from MODS, verify SWR+PO dual meter, and abort on key
        self.set_cat("FA014200000;", "MD02;", "PC050;", "MS0;")
        self.set_meters(fwd_power=0x80, rev_power=0x18)
        popup = self.panel_ram(0xFF2965)
        self.start_quick_tune()
        self.assertTrue(self.dsp().tx_active)
        self.assertEqual(self.sim.read_main_ram_bytes(0xFF2C2E, 1)[0] & 0x0F, 2)
        self.assertEqual(self.panel_ram(0xFF2967)[0] & 15, 2)
        self.assertEqual(self.panel_ram(0xFF2965), popup)
        self.assert_dual_tx_meter("PO", min_bar=1)
        self.tap("CLAR", settle_ms=350)
        self.assertFalse(self.dsp().tx_active)
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertEqual(self.cat("MD0;"), "MD02;")

        # 10. Confirm MAIN + PANEL watchdogs remained armed and within tight kick bounds
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)

    def test_post_menu_edit_recommended_journey(self) -> None:
        """Editing Menu (saved exit 0x02 or direct BAND exit 0x06) keeps all Recommended mods working."""
        self.assert_cat("EX19051;", "")  # UP-DN for the band badge checks
        # A. Normal Menu edit -> MULTI save -> F exit leaves radio_mode_flags == 0x02.
        self.edit_menu_setting_and_exit()
        self.assertEqual(self.menu_state().open, False)
        self.assertEqual(self.menu_state().editing, False)

        # Band Up/Down + Momentary Band Badge
        self.tap("BAND")
        self.advance(150)
        self.assert_cat("FA;", "FA010100000;")
        self.assertIn(b"\xc030M", self.operating_payload(board="panel")[56:100])

        # Mode & Sideband Select
        self.cat("BS03;", wait_ms=150)
        self.long_hold("BAND")
        self.assertEqual(self.panel_ram(0xFF2A1C, 11), b"MODE SELECT")
        self.tap("MULTI")
        self.turn_multi(1)
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_cat("MD0;", "MD02;")

        # Menu Favorites live RX overlay (11-07 SSB BFO) + Shift MULTI dynamic power
        self.assert_cat("FK01W,FAV,C,MENU:1107;", "FK01V,FAV,C,MENU:1107;")
        self.chord("F", "C")
        self.assert_toast("SSB BFO", board="panel")
        self.tap("MULTI")
        self.assert_no_toast(board="panel")

        before_watts = int(self.cat("PC;")[2:5])
        with self.hold("F"):
            self.turn_multi(-1, step_ms=50, settle_ms=100)
            self.assert_toast("AUTO:HF SSB", board="panel")
        self.assertEqual(int(self.cat("PC;")[2:5]), before_watts - 1)
        self.assert_no_toast(board="panel")

        # MODS -> PWR (dynamic-power) and MODS -> PROFL (profiles)
        self.highlight_mod(b"PWR  ")
        self.tap("MULTI")
        self.assert_toast("AUTO:HF SSB", board="panel")
        self.tap("MULTI")
        self.assert_no_toast(board="panel")

        self.open_profiles()
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 1: EMPTY")
        self.long_hold("F")
        self.assert_on_operating_screen()

        # Quick Tune starts and cancels cleanly
        self.set_cat("FA014200000;", "MD02;", "PC050;", "MS0;")
        self.start_quick_tune()
        self.assertTrue(self.dsp().tx_active)
        self.tap("CLAR", settle_ms=350)
        self.assertFalse(self.dsp().tx_active)

        # B. Direct Menu-edit exit via BAND without turning MULTI leaves stale bit 2 (0x04);
        #    turning MULTI then exiting via BAND leaves stale bit 2 + sticky bit 1 (0x06).
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        self.tap("BAND")
        self.assert_on_operating_screen()
        self.assertEqual(self.ram(0xFF2023)[0], 0x04)
        self.assertFalse(self.menu_state().open)
        self.assertFalse(self.menu_state().editing)

        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        self.turn_multi(1)
        self.tap("BAND")
        self.assert_on_operating_screen()
        self.assertEqual(self.ram(0xFF2023)[0], 0x06)
        self.assertFalse(self.menu_state().open)
        self.assertFalse(self.menu_state().editing)

        # Recommended mods still work cleanly with radio_mode_flags == 0x06.
        self.tap("BAND")
        self.advance(150)
        self.assertIn(b"\xc0GEN", self.operating_payload(board="panel")[56:100])

        self.cat("BS03;", wait_ms=150)
        self.long_hold("BAND")
        self.assertEqual(self.panel_ram(0xFF2A1C, 11), b"MODE SELECT")
        self.tap("MULTI")
        self.turn_multi(0)
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_cat("MD0;", "MD01;")

        self.open_profiles()
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 1: EMPTY")
        self.long_hold("F")
        self.assert_on_operating_screen()

        self.highlight_mod(b"PWR  ")
        self.tap("MULTI")
        self.assert_toast("AUTO:HF SSB", board="panel")
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)


class RecommendedWithAtasTests(RecommendedLayeredStack, RadioTestCase):
    """Latest Recommended stack plus optional Smart ATAS Tune."""

    extra_patches = ("menu-bus", "atas-tune")

    def test_atas_menu_1901_coexists_with_recommended_stack(self) -> None:
        self.cold_boot_erased_fram()
        self.assert_on_operating_screen()
        self.assert_ram(0xFF9038, bytes([0]))
        self.assert_fram(0x5B60, b"\xff\xff")
        self.cat("EX16152;")
        self.assert_cat("EX1901;", "EX19010;")
        self.cat("EX19011;", wait_ms=150)
        self.assert_cat("EX1901;", "EX19011;")
        self.assertEqual(self.fram(0x5B60, 2), bytes([0xA7, 1]))
        self.assert_wdt_healthy()


class RecommendedWithBadges(RecommendedLayeredStack, RadioTestCase):
    # The two badge clients can land independently. Exercise whichever are
    # present together on top of the latest Recommended stack.
    _badge_extras: list[str] = ["badge-bus", "menu-bus"]
    if (ROOT / "patches/swr-hold/patch.toml").is_file():
        _badge_extras.extend(("swr-meter", "swr-hold"))
    if (ROOT / "patches/s-meter-hold/patch.toml").is_file():
        _badge_extras.append("s-meter-hold")
    extra_patches = tuple(_badge_extras)

    def test_only_requested_badges_change_on_split(self):
        def exercise(mods):
            fram = bytearray(self.sim.fram_bytes())
            fram[0xE3] = 128  # Synthetic unity scale for the simulator only.
            self.sim.load_fram(bytes(fram))
            self.power_cycle()
            self.advance(600)
            for cmd in ("FA014200000;", "MD02;", "FB014210000;", "ST1;"):
                self.assertEqual(self.cat(cmd, wait_ms=250), "", cmd)
            self.set_meters(smeter=32, fwd_power=128, rev_power=27, settle_ms=450)
            for tx, client, badge in (
                (True, "s-meter-hold", b"\xe0S9 \xc0+60"),
                (False, "swr-hold", b"\xc0SWR\xc01.5"),
            ):
                self.ptt(tx, settle_ms=500)
                frame = self.operating_payload(board="panel")
                self.assertEqual(frame[60:68], badge if client in mods else bytes(8))
                self.assertEqual(frame[72:76], b"\xc0SPL")
                self.assertEqual(bool(frame[168] & 0x80), tx)
                self.assertEqual(bool(self.sim.main_io_shadow(0xFFFBA4) & 4), tx)
                lcd = self.lcd()
                # Exclude L1/L2 only: 19 columns at the start of pages 1/2.
                yield frame[:60] + frame[68:182], lcd[:160] + lcd[179:320] + lcd[339:]
                for query in ("TX;", "MS;", "ST;", "SM0;", "RM6;"):
                    reply = self.cat(query, wait_ms=150)
                    self.assertTrue(reply.startswith(query[:-1]), reply)
                    yield reply
            self.assert_wdt_healthy()
            yield self.sim.fram_bytes(), self.sim.status().fram_write_count

        actual = list(exercise(self.resolved_patches))
        baseline = tuple(
            p
            for p in self.baseline_patches
            if p not in ("swr-meter", "swr-hold", "s-meter-hold")
        )
        self.restore_baseline(
            self._session.boot_snapshot(baseline, self.resolved_upstream_patches)[0]
        )
        self.assertEqual(actual, list(exercise(baseline)))
