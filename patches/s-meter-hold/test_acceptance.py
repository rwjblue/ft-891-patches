"""Run the normal FM ADC and SSB DSP meter paths through MAIN and PANEL."""

from tools.acceptance import UPSTREAM_RECOMMENDED, RadioTestCase

BASE = ("display-bus", "badge-bus", "menu-bus", "s-meter-hold")
STATE = 0xFF8F50


class ReceivePeak(RadioTestCase):
    patches = BASE

    def badges(self):
        return self.operating_payload(board="panel")[56:100]

    def test_fm_rolling_window_and_frozen_deadline(self):
        self.cat("FA014200000;MD04;")
        self.set_meters(smeter=100, settle_ms=350)
        self.set_meters(smeter=148, settle_ms=250)
        self.set_meters(smeter=100, settle_ms=4800)
        self.assertNotIn(b"PK ", self.badges())
        self.ptt(True)
        self.assertIn(b"\xe0S9 \xc0+10", self.badges())
        self.set_meters(smeter=0, settle_ms=4600)
        self.assertIn(b"\xe0S9 \xc0+10", self.badges())
        self.advance(400)
        self.assertNotIn(b"+10", self.badges())
        self.ptt(False)
        self.set_meters(smeter=148, settle_ms=250)
        self.set_meters(smeter=100, settle_ms=5200)
        self.ptt(True)
        self.assertIn(b"\xe0PK \xe0S7 ", self.badges())
        self.ptt(False)
        self.assertNotIn(b"PK ", self.badges())
        self.assert_wdt_healthy()

    def test_ssb_split_and_recovery(self):
        self.cat("FA014200000;MD02;FB014210000;ST1;")
        self.set_meters(smeter=32, settle_ms=300)
        self.assert_ram(0xFF2446, b"\xff")
        self.ptt(True)
        self.assertIn(b"\xe0S9 \xc0+60", self.badges())
        self.assertIn(b"SPL", self.badges())
        self.ptt(False, settle_ms=60)
        self.ptt(True)
        self.assertNotIn(b"+60", self.badges())
        self.assert_ram(STATE + 10, b"\0")
        self.ptt(False)
        self.assert_wdt_healthy()

    def test_retune_and_mode_change_discard_old_peak(self):
        self.cat("FA014200000;MD02;")
        self.set_meters(smeter=32, settle_ms=500)
        self.cat("MD04;")
        self.set_meters(smeter=0, settle_ms=300)
        self.turn_vfo(5, settle_ms=350)
        self.ptt(True)
        self.assertIn(b"\xe0PK \xe0S0 ", self.badges())
        self.assertNotIn(b"+60", self.badges())
        self.assert_wdt_healthy()

    def test_menu_1909_off_3s_and_fram_persistence(self):
        # Default 2 (5s)
        self.assertEqual(self.cat("EX1909;"), "EX19092;")
        self.assertEqual(self.cat("EX19094;"), "?;")

        # Set 1 (3s) -> persists across power cycle and expires after ~3 s during TX
        self.assertEqual(self.cat("EX19091;"), "")
        self.power_cycle()
        self.assertEqual(self.cat("EX1909;"), "EX19091;")
        self.cat("FA014200000;MD02;", wait_ms=150)
        self.set_meters(smeter=32, settle_ms=300)
        self.ptt(True)
        self.assertIn(b"\xe0S9 \xc0+60", self.badges())
        self.advance(2500)
        self.assertIn(b"\xe0S9 \xc0+60", self.badges())
        self.advance(600)
        self.assertNotIn(b"+60", self.badges())
        self.ptt(False)

        # Set 0 (OFF) -> no TX badge
        self.assertEqual(self.cat("EX19090;"), "")
        self.set_meters(smeter=32, settle_ms=300)
        self.ptt(True)
        self.assertNotIn(b"+60", self.badges())
        self.assertNotIn(b"PK ", self.badges())
        self.ptt(False)
        self.assert_wdt_healthy()


class StackedReceivePeak(ReceivePeak):
    patches = (*BASE, "key-bus", "softkey-pages", "dual-tx-meter")
    upstream_patches = UPSTREAM_RECOMMENDED
