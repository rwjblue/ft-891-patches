"""Dual-MCU acceptance tests for Momentary Band Badge (band-badge)."""

from tools.acceptance import (
    UPSTREAM_RECOMMENDED,
    RadioTestCase,
    lcd_region_diff_count,
)

BASE = ("lifecycle-bus", "display-bus", "badge-bus", "band-badge")
STATE = 0xFF9086

BAND_CYCLE_UP = (
    ("FA010100000;", b"\xc030M"),
    ("FA014000000;", b"\xc020M"),
    ("FA015000000;", b"\xc0GEN"),
    ("FA018068000;", b"\xc017M"),
    ("FA021000000;", b"\xc015M"),
    ("FA024890000;", b"\xc012M"),
    ("FA028000000;", b"\xc010M"),
    ("FA050000000;", b"\xe06M "),
    ("FA001000000;", b"\xe0MW "),
    ("FA001800000;", b"\xc0160"),
    ("FA003500000;", b"\xc080M"),
    ("FA005354000;", b"\xc060M"),
    ("FA007000000;", b"\xc040M"),
)


class BandBadgeTests(RadioTestCase):
    patches = BASE

    def badges(self) -> bytes:
        return self.operating_payload(board="panel")[56:100]

    def test_cold_boot_silent_and_cat_band_cycle_expires_cleanly(self):
        # Cold boot must not flash a stale band badge.
        self.assertEqual(self.ram(STATE)[0], 0)
        self.assertNotIn(b"\xc040M", self.badges())

        # Step through all 13 bands via CAT BU0; and confirm every badge label.
        for expected_fa, expected_badge in BAND_CYCLE_UP:
            with self.subTest(expected_fa=expected_fa):
                self.cat("BU0;", wait_ms=150)
                self.assertEqual(self.cat("FA;"), expected_fa)
                self.assertIn(expected_badge, self.badges())

        # Capture LCD with 40M badge visible, then let it expire on a stationary screen.
        shown_payload = self.operating_payload(board="panel")
        shown_lcd = self.lcd()
        self.assertIn(b"\xc040M", shown_payload[56:100])
        self.advance(2300)
        cleared_payload = self.operating_payload(board="panel")
        cleared_lcd = self.lcd()
        self.assertEqual(self.ram(STATE)[0], 0)
        self.assertNotIn(b"\xc040M", cleared_payload[56:100])
        # Only the side-badge strips should have changed on expiry.
        total_diff = lcd_region_diff_count(shown_lcd, cleared_lcd)
        strip_diff = lcd_region_diff_count(
            shown_lcd, cleared_lcd, region=(0, 0, 19, 40)
        ) + lcd_region_diff_count(shown_lcd, cleared_lcd, region=(141, 0, 19, 40))
        self.assertGreater(total_diff, 0)
        self.assertEqual(total_diff, strip_diff)
        self.assert_wdt_healthy()

    def test_stock_band_select_suppresses_redundant_badge(self):
        # Open stock BAND SELECT popup, turn to next band, and let it commit.
        self.tap("BAND")
        self.advance(150)
        self.turn_vfo(80)
        self.advance(3200)
        self.assert_on_operating_screen()
        self.assertEqual(self.cat("FA;"), "FA010100000;")
        self.assertEqual(self.ram(STATE)[0], 0)
        self.assertNotIn(b"\xc030M", self.badges())

        # Subsequent non-popup band change shows normally.
        self.cat("BU0;", wait_ms=150)
        self.assertEqual(self.cat("FA;"), "FA014000000;")
        self.assertIn(b"\xc020M", self.badges())
        self.assert_wdt_healthy()

    def test_tx_clears_and_hidden_flist_expiry(self):
        # Band change shows badge; PTT clears immediately and does not restore on RX.
        self.cat("BU0;", wait_ms=150)
        self.assertIn(b"\xc030M", self.badges())
        self.ptt(True, settle_ms=250)
        self.assertEqual(self.ram(STATE)[0], 0)
        self.assertNotIn(b"\xc030M", self.badges())
        self.ptt(False, settle_ms=250)
        self.assertNotIn(b"\xc030M", self.badges())

        # Hidden expiry while in F-LIST: badge must age out while off operating screen.
        self.cat("BU0;", wait_ms=150)
        self.assertIn(b"\xc020M", self.badges())
        self.tap("F")
        self.assertFalse(self.on_operating_screen())
        self.advance(2300)
        self.tap("CLAR")
        self.assert_on_operating_screen()
        self.assertEqual(self.ram(STATE)[0], 0)
        self.assertNotIn(b"\xc020M", self.badges())
        self.assert_wdt_healthy()

    def test_vfo_dial_boundary_crossing_shows_gen_and_10m(self):
        self.cat("FA029999000;FS1;", wait_ms=200)
        self.assertIn(b"\xc010M", self.badges())
        self.advance(2300)
        self.assertNotIn(b"\xc010M", self.badges())

        # Tune manually across 30.000 MHz into GEN HF.
        self.turn_vfo(30, step_ms=5, settle_ms=100)
        self.assertGreaterEqual(int(self.cat("FA;")[2:11]), 30_000_000)
        self.assertIn(b"\xc0GEN", self.badges())

        # Wait for GEN to expire, then tune back below 30.000 MHz into 10M.
        self.advance(2300)
        self.assertNotIn(b"\xc0GEN", self.badges())
        self.turn_vfo(-30, step_ms=5, settle_ms=100)
        self.assertLess(int(self.cat("FA;")[2:11]), 30_000_000)
        self.assertIn(b"\xc010M", self.badges())
        self.assert_wdt_healthy()

    def test_menu_edit_leaves_band_badge_working_and_menu_quiet(self):
        self.edit_menu_setting_and_exit()

        # Band change with sticky radio_mode_flags == 0x02 must still display badge.
        self.cat("BU0;", wait_ms=150)
        self.assertEqual(self.cat("FA;"), "FA010100000;")
        self.assertIn(b"\xc030M", self.badges())

        # Active Menu (0x0a) and Menu edit (0x0e) must clear and suppress the badge.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.assertEqual(self.ram(STATE)[0], 0)
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        self.assertEqual(self.ram(STATE)[0], 0)
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()
        self.assertEqual(self.ram(0xFF2023)[0], 0x02)

        # Next band change back on RX shows normally.
        self.cat("BU0;", wait_ms=150)
        self.assertEqual(self.cat("FA;"), "FA014000000;")
        self.assertIn(b"\xc020M", self.badges())
        self.assert_wdt_healthy()


class BandUpDownBandBadgeTests(RadioTestCase):
    patches = (
        *BASE,
        "key-bus",
        "softkey-pages",
        "dual-tx-meter",
        "swr-meter",
        "menu-bus",
        "swr-hold",
        "s-meter-hold",
    )
    upstream_patches = UPSTREAM_RECOMMENDED

    def badges(self) -> bytes:
        return self.operating_payload(board="panel")[56:100]

    def test_bandupdown_taps_and_chords_with_full_badge_stack(self):
        # Cold boot silent even with full stack + voltmeter + P1/P2.
        self.assertEqual(self.ram(STATE)[0], 0)
        self.assertIn(b"\xa0P1 ", self.badges())

        # Tap [BAND] up: 40M -> 30M -> 20M -> GEN (15M) -> ... -> 6M -> MW.
        for expected_fa, expected_badge in BAND_CYCLE_UP[:9]:
            with self.subTest(expected_fa=expected_fa):
                self.tap("BAND")
                self.advance(150)
                self.assertEqual(self.cat("FA;"), expected_fa)
                self.assertIn(expected_badge, self.badges())
                self.assertIn(b"\xa0P1 ", self.badges())

        # [FAST]+[BAND] down from MW -> 6M -> 10M.
        self.chord("FAST", "BAND")
        self.advance(150)
        self.assertEqual(self.cat("FA;"), "FA050000000;")
        self.assertIn(b"\xe06M ", self.badges())

        self.chord("FAST", "BAND")
        self.advance(150)
        self.assertEqual(self.cat("FA;"), "FA028000000;")
        self.assertIn(b"\xc010M", self.badges())

        # Let badge expire cleanly without touching P1.
        self.advance(2300)
        self.assertEqual(self.ram(STATE)[0], 0)
        self.assertNotIn(b"\xc010M", self.badges())
        self.assertIn(b"\xa0P1 ", self.badges())
        self.assert_wdt_healthy()
