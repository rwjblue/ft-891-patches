"""Drive the published Band Up/Down JSON through the real PANEL key scanner."""

import hashlib
import json

from tools.acceptance import MAIN_PANEL_POPUP_FLAGS, RadioTestCase, read_upstream_patch

BAND_MODE = 0x60  # BAND SELECT / MODE SELECT
MODE = 0x20
MODE_CURSOR = 0xFF8CF8
HOLD_TIMER = 0xFF240B


class BandUpDownTests(RadioTestCase):
    upstream_patches = ("ft891_bandupdown",)

    def popup(self):
        return self.ram(MAIN_PANEL_POPUP_FLAGS)[0] & BAND_MODE

    def test_mode_while_held_then_main_dial_commit(self):
        self.assert_cat("FA007100000;", "")
        self.assert_cat("MD0;", "MD01;")
        # SSB -> CW -> SSB on VFO A. Stock accounts for the CW pitch offset.
        for steps, cursor, mode, before, after in (
            (80, 1, "MD03;", "FA007100000;", "FA007099300;"),
            (-80, 0, "MD01;", "FA007099300;", "FA007100000;"),
        ):
            self.press("BAND", settle_ms=1000)
            self.assertEqual(self.popup(), 0)
            self.assertIn(self.ram(HOLD_TIMER)[0], range(1, 16))
            self.advance(80)
            self.assertEqual(self.popup(), MODE)
            self.assert_ram(HOLD_TIMER, b"\0")
            self.advance(920)  # Physical report: two seconds, still held.
            self.assertEqual(self.popup(), MODE)
            self.release("BAND")
            self.assertEqual(self.popup(), MODE)
            self.assert_cat("FA;", before)
            self.turn_vfo(steps)
            self.assertEqual(self.ram(MODE_CURSOR)[0], cursor)
            self.advance(900)
            self.assert_on_operating_screen()
            self.assert_cat("MD0;", mode)
            self.assert_cat("FA;", after)
            self.assert_cat("FB;", "FB007000000;")
        self.assert_wdt_healthy()

    def test_taps_and_release_just_before_threshold(self):
        for hold_ms, expected in ((100, "FA010100000;"), (950, "FA014000000;")):
            self.tap("BAND", hold_ms=hold_ms)
            self.assert_on_operating_screen()
            self.assert_cat("FA;", expected)
        self.tap("FAST")
        self.assert_cat("FS;", "FS1;")
        self.long_hold("FAST")
        self.assert_cat("FS;", "FS0;")
        self.assert_cat("FA;", "FA014000000;")

    def test_chord_press_and_release_orders(self):
        for first, second in (("FAST", "BAND"), ("BAND", "FAST")):
            for up, last in ((first, second), (second, first)):
                with self.subTest(first=first, released_first=up):
                    self.sim.restore(self._boot_snapshot)
                    self.press(first, settle_ms=950)
                    self.press(second, settle_ms=200)
                    self.assertEqual(self.popup(), 0)
                    self.assert_cat("FA;", "FA007000000;")
                    self.release(up)
                    if up == "FAST":
                        self.advance(1100)  # Don't restart the hold timer.
                        self.assert_cat("FA;", "FA007000000;")
                    else:
                        self.assert_cat("FA;", "FA005354000;")
                    self.release(last)
                    self.assert_on_operating_screen()
                    self.assert_cat("FA;", "FA005354000;")
                    self.assert_cat("FS;", "FS0;")

    def test_simultaneous_then_repeat_with_fast_held(self):
        self.press("FAST", settle_ms=0)
        self.tap("BAND")
        self.assert_cat("FA;", "FA005354000;")
        self.tap("BAND", settle_ms=0)
        self.release("FAST")
        self.assert_cat("FA;", "FA003500000;")
        self.assert_cat("FS;", "FS0;")
        self.tap("BAND")
        self.assert_cat("FA;", "FA005354000;")

    def test_late_fast_cannot_reclaim_a_long_hold(self):
        self.press("BAND", settle_ms=1200)
        self.assertEqual(self.popup(), MODE)
        self.press("FAST")
        self.release("BAND")
        self.release("FAST")
        self.assertEqual(self.popup(), MODE)
        self.advance(3500)
        self.assert_on_operating_screen()
        self.assert_cat("FA;", "FA007000000;")
        self.assert_cat("FS;", "FS0;")

    def test_tx_blocks_both_directions_and_mode_popup(self):
        self.ptt(True, settle_ms=350)
        self.assertTrue(self.sim.status().tx_led)
        self.tap("BAND")
        self.assert_cat("FA;", "FA007000000;")
        self.chord("FAST", "BAND")
        self.assert_cat("FA;", "FA007000000;")
        with self.hold("BAND", hold_ms=1500):
            self.assertEqual(self.popup(), 0)
        self.assertTrue(self.sim.status().tx_led)
        self.ptt(False, settle_ms=350)
        self.assert_cat("FA;", "FA007000000;")
        self.assert_cat("FS;", "FS0;")


class ReportedStackTests(BandUpDownTests):
    # 0CC-000QW3: the installed MAIN stack, not the entire Recommended Pack.
    patches = (
        "key-bus",
        "menu-favorites",
        "idle-multi",
        "dual-tx-meter",
        "band-filters",
        "softkey-pages",
        "data-wide-default",
    )
    upstream_patches = ("ft891_voltmeter", "ft891_bandupdown")

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        # Voltmeter and dual-tx-meter also supply PANEL regions. The reported
        # radio had stock PANEL, not the companion image generated by the kit.
        session = cls._session
        main, _ = session.build_stack(cls.patches, cls.upstream_patches)
        with session.radiosim.RadioSim(main, session.stock_panel) as sim:
            session._arm_wdt(sim)
            session._boot_to_settled_operating(sim)
            cls._boot_snapshot = sim.snapshot()

    def test_shift_still_owns_its_gestures(self):
        self.tap("BAND")
        with self.hold("F"):
            self.assert_softkey(3, "PG2", inverted=True)
            self.tap("BAND")
        self.assert_cat("FA;", "FA010100000;")
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "DNR", "MON")
        self.chord("FAST", "BAND")
        self.assert_cat("FA;", "FA007000000;")


class BandArtifactTests(RadioTestCase):
    upstream_patches = ("ft891_bandupdown",)

    def test_single_image_matches_published_result(self):
        session = self._session
        path = session.flash_patches_dir / "ft891_bandupdown.patch.json"
        main = json.loads(read_upstream_patch(path))["targets"]["main"]
        image, panel = session.build_stack((), self.upstream_patches)
        self.assertEqual(hashlib.sha256(image).hexdigest(), main["result_sha256"])
        self.assertEqual(panel, session.stock_panel)
