"""Acceptance tests for patches/shift-multi on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import OP_OFF_TOAST_CENTER, RadioTestCase, ReportedMainStack

FRAM_SM_BASE = 0x5804
HF_SSB_PWR = 0xFF8DCC  # Menu 16-01, even when PC reports another mode's power


class DialFeedback:
    """Exercise real key and encoder events on both MAIN selections."""

    def test_power_value_replaces_preview_and_updates_on_each_detent(self):
        self.assert_cat("PC;", "PC050;")
        previous = self.lcd()
        with self.hold("F", hold_ms=550):
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")
            # Lazy seed: preview and turning the default leave FRAM untouched.
            self.assert_fram(FRAM_SM_BASE, b"\xff" * 3)
            for step, watts in ((-1, 49), (-1, 48), (1, 49)):
                self.turn_multi(step)
                self.assertIsNone(self.sub_line(board="panel"))
                self.assert_toast("HF SSB PWR", board="panel")
                offset = OP_OFF_TOAST_CENTER
                lines = self.operating_payload(board="panel")[offset : offset + 28]
                self.assertEqual(lines[:14].strip(), b"HF SSB PWR")
                self.assertEqual(lines[14:].strip(), str(watts).encode())
                self.assert_ram(HF_SSB_PWR, bytes([watts]))
                self.assert_lcd_changed(previous, region=(36, 16, 88, 22))
                previous = self.lcd()
        self.assert_on_operating_screen()
        self.assert_cat("PC;", "PC049;")
        self.power_cycle()
        self.assert_cat("PC;", "PC049;")
        self.assert_fram(FRAM_SM_BASE, b"\xff" * 3)

    def test_turn_before_preview_or_late_in_shift_window(self):
        for delay in (150, 1650):
            with self.subTest(delay=delay):
                self.sim.restore(self._boot_snapshot)
                with self.hold("F", hold_ms=delay):
                    if delay < 250:
                        self.assertIsNone(self.sub_line(board="panel"))
                    else:
                        self.assert_sub_line("MLT:HF SSB PWR", board="panel")
                    self.turn_multi(-1)
                    self.assert_ram(HF_SSB_PWR, bytes([49]))
                    self.advance(2100)
                    self.turn_multi(-1)
                self.assert_on_operating_screen()
                self.assert_cat("PC;", "PC048;")

    def test_enabled_cw_speed_on_shift_leaves_power_alone(self):
        self.cat("MD03;")
        if "softkey-pages" in self.patches:
            self.chord("F", "CLAR")
            self.assert_softkeys("WDH", "DNR", "MON")
        for _ in range(3):  # CW SETTING, first slot SPEED
            self.tap("F")
        self.tap("MULTI")  # Activate SPEED; binding alone does not enable it.
        self.assert_toast("20wpm", board="panel")
        self.tap("F")  # dismiss the value, stay in the grid
        self.assert_in_flist()
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_SM_BASE, b"S\xca\xde")
        with self.hold("F"):
            self.assert_sub_line("MLT:SPD", board="panel")
            for speed in (21, 22):
                before = self.lcd()
                self.turn_multi(1)
                self.assert_cat("KS;", f"KS{speed:03};")
                self.assert_toast(f"{speed}wpm", board="panel")
                self.assert_lcd_changed(before, region=(36, 16, 92, 22))
        self.assert_on_operating_screen()
        self.assert_ram(HF_SSB_PWR, bytes([50]))
        self.power_cycle()
        self.assert_cat("KS;", "KS022;")
        self.assert_ram(HF_SSB_PWR, bytes([50]))
        with self.hold("F"):
            self.assert_sub_line("MLT:SPD", board="panel")

    def test_plain_turn_does_not_adjust_enabled_width_on_a_toggle(self):
        self.cat("MD03;")
        self.tap("F")
        self.long_hold("A")
        self.assert_softkey(0, "TNR")
        self.cat("SH0110;")
        self.turn_multi(1)
        self.assert_cat("SH0;", "SH0110;")


class ReportedDialTests(ReportedMainStack, DialFeedback, RadioTestCase):
    def test_speed_shortcut_hands_the_next_plain_turn_back_to_dnr(self):
        self.cat("MD03;")
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "DNR", "MON")
        for _ in range(3):
            self.tap("F")
        self.tap("MULTI")  # Enable SPEED.
        self.tap("F")
        self.chord("F", "MULTI", pre_ms=150)
        self.tap("B")
        self.turn_multi(1)
        self.tap("F")  # Dismiss the value box, not the DNR assignment.
        self.assert_cat("RL0;", "RL002;")
        with self.hold("F"):
            self.assert_sub_line("MLT:SPD", board="panel")
            self.turn_multi(1)
            self.assert_cat("KS;", "KS021;")
            self.assert_cat("RL0;", "RL002;")
        self.turn_multi(1)
        self.assert_cat("RL0;", "RL003;")
        self.assert_cat("KS;", "KS021;")

    def test_page_two_keeps_stock_adjustments(self):
        self.cat("MD03;")
        self.chord("F", "CLAR")
        self.assert_softkeys("WDH", "DNR", "MON", board="panel")
        self.turn_multi(1)  # focused WDH, off
        self.assert_cat("SH0;", "SH0016;")
        self.tap("A")
        self.turn_multi(-1)
        self.assert_cat("SH0;", "SH0115;")
        self.tap("B")
        self.turn_multi(1)
        self.assert_cat("RL0;", "RL002;")
        self.tap("C")
        self.turn_multi(-1)
        self.assert_toast("MONITOR", board="panel")
        self.assert_cat("ML1;", "ML1029;")
        self.assert_cat("SH0;", "SH0115;")
        self.assert_ram(0xFF900B, b"\xff")  # no shifted dispatch


class ShiftMultiAcceptanceTests(DialFeedback, RadioTestCase):
    patches = ("key-bus", "shift-multi")

    def test_fk_multi_without_favorites_has_no_cat_handler(self):
        self.assert_cat("FK01C,00;", "?;")
        self.assert_cat("FK01W,MULTI,SHIFT,FUNC:03;", "?;")
        self.assert_fram(FRAM_SM_BASE, b"\xff" * 3)

    def test_shift_preview_renders_binding_on_page4(self) -> None:
        self.assert_on_operating_screen()
        with self.hold("F"):
            self.assert_sub_line("MLT:HF SSB PWR")
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

        # Releasing [F] without turning MULTI cancels cleanly to operating screen.
        self.assert_on_operating_screen()

    def test_menu_exit_and_shift_binding_use_real_key_timing(self):
        self.long_hold("F", hold_ms=2250)
        target = self.menu_index("02-01")
        self.turn_multi(target)
        menu = self.sim.snapshot()
        for ms in (120, 600, 1300):
            with self.subTest(hold_ms=ms):
                self.sim.restore(menu)
                self.tap("F", hold_ms=ms)
                self.assert_on_operating_screen()
                self.assert_fram(FRAM_SM_BASE, b"\xff" * 3)
        self.sim.restore(menu)
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_in_menu("02-01", editing=False)
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_SM_BASE, bytes([0x53, 0xCA, target]))
        self.power_cycle()
        with self.hold("F"):
            self.assert_sub_line("MLT:LCD CONTRAS", board="panel")

    def test_plain_multi_holds_leave_binding_alone(self):
        self.idle_screen(0xCA, 0xDE)
        self.tap("F")
        self.turn_multi(3)  # MON
        self.long_hold("MULTI")
        self.assert_in_flist()
        self.assert_fram(FRAM_SM_BASE, b"M\xca\xde")
        self.power_cycle()
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(self.menu_index("02-01"))
        self.long_hold("MULTI")
        self.assert_fram(FRAM_SM_BASE, b"M\xca\xde")

    def test_upgrade_keeps_speed_even_with_an_invalid_retired_byte(self):
        self.idle_screen(0xFF, 0xDE)
        self.cat("MD03;")
        with self.hold("F"):
            self.assert_sub_line("MLT:SPD", board="panel")
        self.assert_fram(FRAM_SM_BASE, b"M\xff\xde")
        self.tap("F")
        self.turn_multi(3)
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_fram(FRAM_SM_BASE, b"S\xff\xc3")

    def test_dynamic_default_and_legacy_migration(self):
        # Erased FRAM defaults to TOOL:PWR and tracks band/mode with zero FRAM writes.
        for freq, mode, sub, title, addr, cat_check in (
            ("FA014200000;", "MD02;", "MLT:HF SSB PWR", "HF SSB PWR", 0xFF8DCC, "PC;"),
            ("FA014060000;", "MD03;", "MLT:HF PWR", "HF PWR", 0xFF8DCE, "PC;"),
            ("FA050125000;", "MD03;", "MLT:50M PWR", "50M PWR", 0xFF8DD1, "PC;"),
            ("FA050400000;", "MD05;", "MLT:50M AM PWR", "50M AM PWR", 0xFF8DD0, None),
        ):
            self.cat(freq)
            self.cat(mode)
            before = self.ram(addr)[0]
            with self.hold("F"):
                self.assert_sub_line(sub, board="panel")
                self.turn_multi(-1)
                self.assert_toast(title, board="panel")
                self.assert_ram(addr, bytes([before - 1]))
            self.tap("F")  # dismiss the active toast before the next preview
            self.assert_fram(FRAM_SM_BASE, b"\xff" * 3)
            if cat_check:
                self.assert_cat(cat_check, f"PC{before - 1:03};")

        # Legacy v0.4 ('M', 0xca, 0x84) migrates seamlessly to dynamic TOOL:PWR without writing FRAM.
        self.idle_screen(0xCA, 0x84)
        self.cat("FA050125000;")
        self.cat("MD03;")
        with self.hold("F"):
            self.assert_sub_line("MLT:50M PWR", board="panel")
            self.turn_multi(-1)
            self.assert_toast("50M PWR", board="panel")
        self.tap("F")
        self.assert_fram(FRAM_SM_BASE, b"M\xca\x84")

        # Explicit v0.5 ('S', 0xca, 0x84) stays fixed to 16-01 even on 6m CW across reboot.
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_SM_BASE : FRAM_SM_BASE + 3] = b"S\xca\x84"
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.cat("FA050125000;")
        self.cat("MD03;")
        hf_ssb_before = self.ram(HF_SSB_PWR)[0]
        sixm_cw_before = self.ram(0xFF8DD1)[0]
        with self.hold("F"):
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")
            self.turn_multi(-1)
            self.assert_toast("HF SSB PWR", board="panel")
        self.assert_ram(HF_SSB_PWR, bytes([hf_ssb_before - 1]))
        self.assert_ram(0xFF8DD1, bytes([sixm_cw_before]))
        self.assert_fram(FRAM_SM_BASE, b"S\xca\x84")

    def test_rebind_shift_in_flist_persists_across_power_cycle(self) -> None:
        # Open F-LIST, scroll to MON (func ID 3, adjustable), and bind Shift MULTI via [F]+MULTI.
        self.tap("F")
        self.assert_in_flist()
        self.turn_multi(+3)
        self.chord("F", "MULTI", pre_ms=150, key_ms=150)

        # Binding from F-LIST closes F-LIST automatically and stores 0xC0 + 3 (MON) in Shift MULTI.
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_SM_BASE, bytes([0x53, 0xCA, 0xC3]))

        # Power cycle and confirm Shift preview updates to "MLT:MON".
        self.power_cycle()
        with self.hold("F"):
            self.assert_sub_line("MLT:MON")

    def idle_screen(self, reserved=0xCA, binding=0x84):
        # Put non-adjustable TNR on focused A. With the factory SFT assignment
        # stock handles an adjustable function instead of a no-op.
        image = bytearray(self.sim.fram_bytes())
        image[0x16D:0x16F] = bytes(2)
        image[0x156] = 3  # nonzero saved menu cursor
        if reserved is not None:
            image[0x5804:0x5807] = bytes([0x4D, reserved, binding])
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.assertEqual(self.softkeys()[0].label, "TNR")

    def test_first_turn_with_width_off_does_not_capture_stock_focus(self):
        self.idle_screen(None)
        idle = self.sim.snapshot()
        for mode in ("MD01;", "MD04;"):
            with self.subTest(mode=mode):
                self.sim.restore(idle)
                self.cat(mode)
                self.turn_multi(1)
                self.assert_fram(0x5804, b"\xff" * 3)
                self.assertEqual(self.ram(0xFF2024)[0] & 2, 0)
                self.assertNotEqual(self.ram(0xFF9006, 2), b"\x1d\x1e")
                for vfo in ("FA;", "FB;"):
                    self.tap("MULTI")
                    before = self.cat(vfo)
                    self.turn_multi(1)
                    self.assertNotEqual(self.cat(vfo), before)
                # NB is unavailable in FM; check focused C back in LSB.
                self.cat("MD01;")
                self.tap("C")
                level = self.ram(0xFF8DC5)
                self.turn_multi(1)
                self.assertNotEqual(self.ram(0xFF8DC5), level)

    def test_held_shift_keeps_quick_dial_out_between_turns(self):
        self.idle_screen(binding=0xCA)  # WIDTH off: no toast to track the hold
        self.tap("MULTI")  # Quick Dial
        before = self.cat("FA;")
        with self.hold("F"):
            self.turn_multi(-1)
            self.assertEqual(self.toast_timer(), 0)
            self.advance(2250)
            self.turn_multi(-1)
            self.assertEqual(self.cat("FA;"), before)
        self.turn_multi(-1)
        self.assertNotEqual(self.cat("FA;"), before)

    def test_only_shift_turn_adjusts_the_binding(self):
        for fid, setup, query in (
            (10, "SH0114;", "SH0;"),
            (3, "ML0001;", "ML1;"),
            (14, "GT02;", "GT0;"),
        ):
            self.sim.restore(self._boot_snapshot)
            tag = 0xC0 + fid
            self.idle_screen(tag, tag)
            self.cat(setup)
            idle = self.sim.snapshot()
            for shifted in (False, True):
                with self.subTest(fid=fid, shifted=shifted):
                    self.sim.restore(idle)
                    before = self.cat(query)
                    if shifted:
                        with self.hold("F"):
                            self.turn_multi(1)
                    else:
                        self.turn_multi(1)
                    if not shifted:
                        self.assertEqual(self.cat(query), before)
                        continue
                    self.assertNotEqual(self.cat(query), before)
                    self.assert_ram(0xFF900B, bytes([tag]))
                    if fid in (10, 14):  # stock bar, not a temporary toast
                        self.assertFalse(self.ram(0xFF2024)[0] & 2)

    def test_shifted_menu_edits_preserve_cursor(self):
        for target in (0x84, 0x0C):  # 16-01, 04-01
            with self.subTest(target=target):
                self.sim.restore(self._boot_snapshot)
                self.idle_screen(0xCA, target)
                cursor = self.ram(0xFF8CD6)
                self.assertLessEqual(cursor[0], 0x9E)
                self.assertNotEqual(cursor[0], target)
                before = self.fram(0x1E6, 200)
                with self.hold("F"):
                    self.turn_multi(-1 if target == 0x84 else 1)
                    self.assert_ram(0xFF8CD6, cursor)
                    self.assert_ram(0xFF900B, bytes([target]))
                self.assertNotEqual(self.fram(0x1E6, 200), before)

    def test_ptt_blocks_menu_writes(self):
        self.idle_screen(0x84, 0x84)
        idle = self.sim.snapshot()
        for shifted in (False, True):
            with self.subTest(shifted=shifted):
                self.sim.restore(idle)
                if shifted:
                    self.press("F", settle_ms=300)
                self.ptt(True)
                self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
                before = self.fram(0x1E6, 200)
                self.turn_multi(-1)
                self.assert_fram(0x1E6, before)
                self.assertNotEqual(self.ram(0xFF900B)[0], 0x84)
                self.ptt(False)
                if shifted:
                    self.release("F")
