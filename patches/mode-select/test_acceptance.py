"""Per-VFO sideband through the front panel, CAT and stock band records."""

from tools.acceptance import RadioTestCase

GRID = 0xFF2A19  # PANEL's received popup, not MAIN's outgoing buffer
BFO = 0xFF8D6C
MODE = 0xFF8CF8


class SelectTests(RadioTestCase):
    patches = ("key-bus", "mode-select")

    def mode(self, cursor=0):
        self.long_hold("BAND")
        self.assertEqual(
            self.panel_ram(GRID, 14), bytes([cursor, 7, 0]) + b"MODE SELECT"
        )

    def side(self, cursor=1):
        # PANEL marks the selected cell's length byte for reverse video.
        cells = bytearray(b"\x03LSB  \x04AUTO \x03USB  ")
        cells[6 * cursor] |= 0x80
        self.assertEqual(
            self.panel_ram(GRID, 37),
            bytes([cursor, 10, 0]) + b"SSB SIDEBAND    " + cells,
        )

    def expect_ssb(self, effective, *, setting=2):
        self.assert_on_operating_screen()
        self.assert_ram(BFO, bytes([0x0C | setting]))  # retain DATA and RTTY
        self.assert_fram(0x1EC, bytes([0x0C | setting]))
        # Only a fixed global override can disagree with the stored mode.
        if setting == 2:
            self.assert_cat("MD0;", f"MD0{effective + 1};")
            self.assertEqual(self.ram(0xFF2070)[0] & 15, effective)
            self.assertEqual(self.ram(0xFF2071)[0] >> 7, effective)
        self.assertEqual(self.dsp().rx_mode_name, ("LSB", "USB")[effective])
        self.assertEqual(self.operating_payload(board="panel")[1], effective)
        self.assert_wdt_healthy()

    def pick(self, step, *, from_cw=False):
        self.mode(int(from_cw))
        if from_cw:
            self.turn_multi(-1)
        self.tap("MULTI")
        self.side()
        if step:
            self.turn_multi(step)
            self.side(1 + step)
        self.tap("MULTI")

    def test_picker_isolated_across_bands_vfos_and_restart(self):
        self.pick(1)
        self.expect_ssb(1)
        self.cat("BS01;")
        self.assert_cat("FA;", "FA003500000;")
        self.expect_ssb(0)
        self.cat("BS03;")
        self.assert_cat("FA;", "FA007000000;")
        for restart in (False, True):
            if restart:
                self.power_cycle()
            self.expect_ssb(1)
            self.tap("AB")
            self.expect_ssb(0)
            self.tap("AB")
            self.expect_ssb(1)
        self.pick(0)
        self.expect_ssb(0)

    def test_cat_sideband_drives_synth_and_survives_band_recall(self):
        for band, standard in ((3, 0), (5, 1)):
            self.cat(f"BS0{band};")
            self.expect_ssb(standard)
            # Same frequency, different last-written first LO reference word.
            frequency = self.cat("FA;")
            lo = self.ram(0xFF2340, 4)
            self.cat(f"MD0{2 - standard};")
            self.expect_ssb(1 - standard)
            self.assert_cat("FA;", frequency)
            self.assertNotEqual(self.ram(0xFF2340, 4), lo)
        self.power_cycle()
        self.expect_ssb(0)
        self.cat("BS03;")
        self.expect_ssb(1)
        self.cat("BS05;")
        self.expect_ssb(0)
        self.pick(0)
        self.expect_ssb(1)

    def test_only_explicit_auto_reselects_at_frequency_boundaries(self):
        for hz, standard in ((5000000, 1), (5500000, 0), (10000000, 1)):
            self.cat(f"FA{hz - 10:09d};")
            self.turn_vfo(12)
            self.assertGreater(int(self.cat("FA;")[2:-1]), hz)
            self.expect_ssb(1 - standard)
            self.cat(f"FA{hz:09d};")
            self.pick(0)
            self.expect_ssb(standard)

    def test_fixed_bfo_is_global_until_picker_commit(self):
        for fixed in (0, 1):
            self.cat(f"EX1107{fixed};")
            for band in (5, 3):
                self.cat(f"BS0{band};")
                self.expect_ssb(1 - fixed, setting=fixed)
            self.pick(1 if fixed else -1)
            self.expect_ssb(fixed)
        self.cat("EX11070;")
        self.pick(0)
        self.expect_ssb(0)

    def test_pitch_and_direct_flips(self):
        # 07-11 CW FREQ DISPLAY: DIRECT or OFFSET (factory 700 Hz pitch).
        for offset in (0, 1):
            self.cat(f"EX0711{offset};")
            self.assert_cat("EX0711;", f"EX0711{offset};")
            for band, hz, standard in ((3, 7100000, 0), (5, 14200000, 1)):
                self.cat(f"BS0{band};")
                self.cat(f"FA{hz:09d};")
                for step in (-1, 1, -1):
                    self.pick(step)
                    self.expect_ssb(int(step > 0))
                    self.assert_cat("FA;", f"FA{hz:09d};")
                cw = hz + offset * (700 if standard else -700)
                self.cat("MD03;")
                for step, side in ((1, 1), (-1, 0), (0, standard)):
                    with self.subTest(offset=offset, band=band, step=step):
                        self.assert_cat("FA;", f"FA{cw:09d};")
                        self.pick(step, from_cw=True)
                        self.expect_ssb(side)
                        self.assert_cat("FA;", f"FA{hz:09d};")
                        self.cat("MD03;")
                        self.assert_cat("FA;", f"FA{cw:09d};")
                self.cat("MD02;")

    def test_unwind_forced_bfo_before_restoring_auto(self):
        self.cat("EX11070;MD03;")
        self.assert_cat("FA;", "FA007000700;")
        self.pick(-1, from_cw=True)
        self.expect_ssb(0)
        self.assert_cat("FA;", "FA007000000;")

    def test_qmb_and_memory_skip_sideband_picker(self):
        self.cat("MD02;")
        self.long_hold("QMB")
        self.tap("QMB")
        self.assertTrue(self.ram(0xFF8CE4)[0] & 1)
        self.mode()
        self.tap("MULTI")
        self.expect_ssb(1)
        self.tap("VM")
        self.assertTrue(self.ram(0xFF8CD0)[0] & 0x7E)
        self.mode()
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_ram(BFO, b"\x0e")

    def test_click_twice_and_abandon_on_usb(self):
        self.mode()
        self.tap("MULTI")
        self.side()
        auto = self.lcd()
        self.turn_multi(1)
        self.side(2)
        self.assertNotEqual(auto, self.lcd())
        self.assert_ram(BFO, b"\x0e")
        self.tap("MULTI")
        self.expect_ssb(1)
        self.power_cycle()
        self.expect_ssb(1)
        self.mode()
        self.tap("F")
        self.expect_ssb(1)
        self.mode()
        self.tap("MULTI", hold_ms=80, settle_ms=100)
        self.side()
        self.assert_ram(BFO, b"\x0e")
        self.tap("MULTI", hold_ms=80)
        self.expect_ssb(0)

    def test_vfo_only_cw_to_ssb_and_no_early_application(self):
        self.mode()
        self.turn_vfo(20, step_ms=10)
        self.assert_ram(MODE, b"\x01")
        self.tap("MULTI")
        self.assert_cat("MD0;", "MD03;")
        self.mode(1)
        self.turn_vfo(-20, step_ms=10)
        self.assert_ram(MODE, b"\0")
        self.tap("MULTI")
        self.side()
        self.assert_cat("MD0;", "MD03;")
        self.turn_vfo(20, step_ms=10)
        self.side(2)
        self.assert_ram(BFO, b"\x0e")
        self.tap("MULTI")
        self.expect_ssb(1)
        self.assert_cat("FA;", "FA007000000;")

    def test_mixed_knobs_held_click_and_untouched_sideband_cancel(self):
        self.mode()
        self.turn_multi(1)
        self.tap("MULTI")
        self.assert_cat("MD0;", "MD03;")
        self.mode(1)
        self.turn_multi(-1)
        self.long_hold("MULTI", hold_ms=1100, settle_ms=80)
        self.side()
        self.turn_vfo(-20, step_ms=10)
        self.side(0)
        self.turn_multi(-1)
        self.side(2)
        self.turn_multi(1)
        self.side(0)
        self.tap("MULTI")
        self.expect_ssb(0)
        self.cat("EX11070;")
        self.mode()
        self.turn_multi(1)
        self.turn_multi(-1)
        self.tap("MULTI")
        self.side()
        self.assert_ram(BFO, b"\x0c")
        self.tap("F")
        self.expect_ssb(1, setting=0)
        self.assert_cat("MD0;", "MD01;")

    def assert_list_open(self, bit):
        self.assertTrue(self.ram(0xFF2031)[0] & bit)

    def test_lists_wait_for_click(self):
        frequency = self.cat("FA;")
        self.tap("BAND")
        self.advance(10000)
        self.assert_list_open(0x40)
        self.turn_multi(1)
        self.advance(10000)
        self.assert_list_open(0x40)
        self.assert_cat("FA;", frequency)
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assertNotEqual(self.cat("FA;"), frequency)
        self.cat("BS03;")
        self.mode()
        self.turn_multi(1)
        self.advance(10000)
        self.assert_list_open(0x20)
        self.assert_cat("MD0;", "MD01;")
        self.turn_multi(-1)
        self.tap("MULTI")
        self.side()
        self.advance(10000)
        self.side()
        self.turn_multi(1)
        self.advance(10000)
        self.side(2)
        self.assert_cat("MD0;", "MD01;")
        self.tap("MULTI")
        self.expect_ssb(1)

    def test_cancel_changes_nothing(self):
        frequency = self.cat("FA;")
        for opener in (self.tap, self.long_hold):
            for closer in ("F", "PTT"):
                with self.subTest(opener=opener.__name__, closer=closer):
                    opener("BAND")
                    self.turn_multi(1)
                    if closer == "PTT":
                        self.ptt()
                        self.ptt(False)
                    else:
                        self.tap(closer)
                    self.assert_on_operating_screen()
                    self.assert_cat("FA;", frequency)
                    self.assert_cat("MD0;", "MD01;")

    def test_band_press_accepts_like_multi(self):
        # The list reopens on its last pick. A long press must not open MODE SELECT.
        for hold_ms, frequency in ((100, "FA010100000;"), (1500, "FA014000000;")):
            with self.subTest(hold_ms=hold_ms):
                self.tap("BAND")
                start = self.ram(MODE + 1)
                self.turn_vfo(20, step_ms=10)
                self.assertNotEqual(self.ram(MODE + 1), start)
                self.tap("BAND", hold_ms=hold_ms)
                self.assert_on_operating_screen()
                self.assert_cat("FA;", frequency)
        self.cat("BS03;")
        self.mode()
        self.turn_vfo(20, step_ms=10)
        self.tap("BAND")
        self.assert_on_operating_screen()
        self.assert_cat("MD0;", "MD03;")
        self.mode(1)
        self.turn_vfo(-20, step_ms=10)
        self.tap("BAND")
        self.side()
        self.assert_cat("MD0;", "MD03;")
        self.turn_vfo(20, step_ms=10)
        self.side(2)
        self.tap("BAND")
        self.expect_ssb(1)
        self.assert_cat("FA;", "FA007000000;")

    def test_dial_needs_sixteen_counts_both_ways(self):
        for opener, cursor in ((self.tap, MODE + 1), (self.long_hold, MODE)):
            with self.subTest(opener=opener.__name__):
                self.turn_vfo(7, step_ms=10)  # leftovers from normal tuning
                opener("BAND")
                start = self.ram(cursor)
                self.turn_multi(1)
                right = self.ram(cursor)
                self.assertNotEqual(right, start)
                self.turn_multi(-1)
                self.assert_ram(cursor, start)
                self.turn_vfo(15, step_ms=10)
                self.assert_ram(cursor, start)
                self.turn_vfo(1)
                self.assert_ram(cursor, right)
                self.turn_vfo(-15, step_ms=10)
                self.assert_ram(cursor, right)
                self.turn_vfo(-1)
                self.assert_ram(cursor, start)
                self.turn_vfo(1)
                self.assert_ram(cursor, start)
                self.tap("F")

    def test_fast_left_spin_has_no_rebound(self):
        # One 17-count sample. Stock keeps a leftover of 15 the wrong way.
        for opener, cursor in ((self.tap, MODE + 1), (self.long_hold, MODE)):
            with self.subTest(opener=opener.__name__):
                opener("BAND")
                start = self.ram(cursor)
                self.turn_multi(-1)
                left = self.ram(cursor)
                self.assertNotEqual(left, start)
                self.turn_multi(1)
                self.sim._lib.ft891_sim_turn_main_dial(self.sim._check_open(), -17)
                self.advance(120)
                self.assert_ram(cursor, left)
                self.turn_vfo(1)
                self.assert_ram(cursor, left)
                self.tap("F")

    def test_interruptions_do_not_commit(self):
        for key in ("F", "PTT"):
            self.mode()
            self.tap("MULTI")
            self.turn_multi(1)
            self.side(2)
            if key == "PTT":
                self.ptt()
                self.ptt(False)
            else:
                self.tap(key)
            self.advance(1800)
            self.expect_ssb(0)

    def test_band_picker_and_non_ssb_confirmation(self):
        self.tap("BAND")
        self.assertEqual(self.panel_ram(GRID + 3, 11), b"BAND SELECT")
        self.turn_multi(1)
        self.assert_ram(MODE + 1, b"\x04")
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assertNotEqual(self.cat("FA;"), "FA007000000;")
        self.tap("BAND")
        self.turn_multi(-1)
        self.tap("MULTI")
        self.assert_cat("FA;", "FA007000000;")
        self.mode()
        self.turn_multi(-2)
        self.assert_ram(MODE, b"\x04")
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_cat("MD0;", "MD0D;")  # AM-N on the factory fixture
        self.assert_wdt_healthy()

    def test_menu_edit_leaves_band_and_mode_select_working_and_guarded(self):
        self.edit_menu_setting_and_exit()

        # Stock BAND SELECT (without bandupdown) must stay open and commit cleanly.
        self.tap("BAND")
        self.assertEqual(self.panel_ram(GRID + 3, 11), b"BAND SELECT")
        self.advance(250)
        self.assertEqual(self.panel_ram(GRID + 3, 11), b"BAND SELECT")
        self.turn_multi(1)
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_cat("FA;", "FA010100000;")

        # MODE SELECT + SSB SIDEBAND must stay open and commit cleanly.
        self.cat("BS03;")
        self.pick(1)
        self.expect_ssb(1)

        # Active Menu (0x0a) and Menu edit (0x0e) must not open BAND/MODE popups.
        # Exiting Menu edit directly via BAND leaves stale bit 2 set (0x06), which
        # must also keep BAND SELECT and MODE SELECT working on RX.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.tap("BAND")
        self.assertEqual(self.ram(0xFF2031)[0] & 0x60, 0)
        if not self.menu_state().open:
            self.long_hold("F", hold_ms=2250)
            self.assert_in_menu(editing=False)
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        self.tap("BAND")
        self.assertEqual(self.ram(0xFF2031)[0] & 0x60, 0)
        self.assert_on_operating_screen()
        self.assertEqual(self.ram(0xFF2023)[0], 0x06)

        # Even with stale bit 2 + sticky bit 1 (0x06), MODE SELECT stays open and commits.
        self.pick(0)
        self.expect_ssb(0)

        # Alignment (0x80) and factory reset (0x01) still abort an open popup.
        for guard_flag in (0x80, 0x01):
            with self.subTest(guard_flag=hex(guard_flag)):
                self.mode()
                snap = bytearray(self.sim.snapshot())
                base = 0xFF2000
                block = self.ram(base, 0x600)
                self.assertEqual(snap.count(block), 1)
                pos = snap.index(block) + (0xFF2023 - base)
                snap[pos] = guard_flag | 0x02
                self.sim.restore(bytes(snap))
                self.advance(80)
                self.assertEqual(self.ram(0xFF2031)[0] & 0x60, 0)
                # Restore clean sticky-bit operating screen for the next subtest.
                snap[pos] = 0x02
                self.sim.restore(bytes(snap))
                self.tap("CLAR")
                self.assert_on_operating_screen()

        self.assert_wdt_healthy()


class SelectWithBandUpDownTests(RadioTestCase):
    """An accepting BAND press must not also step the band on release."""

    patches = ("key-bus", "mode-select")
    upstream_patches = ("ft891_bandupdown",)

    def test_band_accept_does_not_step_band(self):
        self.tap("BAND")
        self.assert_on_operating_screen()
        self.assert_cat("FA;", "FA010100000;")  # Band Up/Down is active
        for hold_ms in (100, 1500):
            with self.subTest(hold_ms=hold_ms):
                self.cat("BS03;")
                self.cat("MD01;")
                frequency = self.cat("FA;")

                self.long_hold("BAND")
                self.assert_ram(MODE, b"\0")
                self.tap("BAND", hold_ms=hold_ms)  # SSB opens SSB SIDEBAND
                self.assertEqual(self.panel_ram(GRID + 3, 12), b"SSB SIDEBAND")
                self.assert_cat("FA;", frequency)
                self.turn_multi(1)
                self.tap("BAND", hold_ms=hold_ms)
                self.assert_on_operating_screen()
                self.assert_cat("MD0;", "MD02;")
                self.assert_cat("FA;", frequency)

                self.long_hold("BAND")
                self.turn_multi(-2)
                self.assert_ram(MODE, b"\x04")
                self.tap("BAND", hold_ms=hold_ms)
                self.assert_on_operating_screen()
                self.assert_cat("MD0;", "MD0D;")
                self.assert_cat("FA;", "FA006999300;")  # pitch offset, not a band step

        before = self.cat("FA;")
        self.tap("BAND")  # the next tap steps the band again
        self.assert_on_operating_screen()
        self.assertNotEqual(self.cat("FA;"), before)
        self.assert_wdt_healthy()

    def test_menu_edit_leaves_mode_select_working_with_bandupdown(self):
        self.edit_menu_setting_and_exit()
        self.cat("BS03;")
        self.cat("MD01;")
        frequency = self.cat("FA;")

        self.long_hold("BAND")
        self.assertEqual(self.panel_ram(GRID + 3, 11), b"MODE SELECT")
        self.advance(250)
        self.assertEqual(self.panel_ram(GRID + 3, 11), b"MODE SELECT")
        self.tap("MULTI")
        self.assertEqual(self.panel_ram(GRID + 3, 12), b"SSB SIDEBAND")
        self.turn_multi(1)
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_cat("MD0;", "MD02;")
        self.assert_cat("FA;", frequency)
        self.assert_wdt_healthy()
