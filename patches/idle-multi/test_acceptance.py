"""Acceptance tests for patches/idle-multi on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

FRAM_IM_BASE = 0x5804


class IdleMultiAcceptanceTests(RadioTestCase):
    patches = ("key-bus", "idle-multi")

    def test_shift_preview_renders_dial2_label_on_page4(self) -> None:
        self.assert_on_operating_screen()
        with self.hold("F"):
            self.assert_sub_line("MLT:HF SSB PWR")
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

        # Releasing [F] without turning MULTI cancels cleanly to operating screen.
        self.assert_on_operating_screen()

    def test_dial2_f_plus_turn_multi_steps_tx_power_with_live_toast(self) -> None:
        # Read current HF TX power via CAT PC command (e.g., "PC050;").
        before_pc = self.cat("PC;")
        self.assertTrue(
            before_pc.startswith("PC"), f"unexpected PC reply: {before_pc!r}"
        )
        before_watts = int(before_pc[2:5])

        # Hold [F] and turn MULTI CCW to step 16-01 HF SSB PWR down cleanly.
        with self.hold("F"):
            self.turn_multi(-3, step_ms=50, settle_ms=100)
            self.assert_toast("HF SSB PWR")

        # Releasing [F] after turning MULTI stays on operating screen (no F-LIST/Menu).
        self.assert_on_operating_screen()
        after_pc = self.cat("PC;")
        after_watts = int(after_pc[2:5])
        self.assertLess(after_watts, before_watts)

        # Persisted to stock FRAM via menu_save_if_dirty across power cycle.
        self.power_cycle()
        self.assertEqual(self.cat("PC;"), after_pc)

    def test_dial1_rebind_in_menu_and_idle_multi_fallback(self) -> None:
        # Open Menu via 2s [F] hold, navigate to 02-01 (LCD CONTRAST), and long-hold MULTI
        # to bind Dial 1 (slot 0).
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu("01-01", editing=False)
        target_idx = self.menu_index("02-01")
        self.turn_multi(target_idx)
        self.assert_in_menu("02-01", editing=False)
        self.long_hold("MULTI")
        self.assert_fram(FRAM_IM_BASE, bytes([0x4D, target_idx, 0x84]))

        # Exit Menu and assign a non-adjustable toggle (TNR, F-LIST slot 0) to [A] via
        # stock F-LIST long-hold so plain MULTI is genuinely idle on the operating screen.
        self.tap("F")
        self.assert_on_operating_screen()
        self.tap("F")
        self.assert_in_flist()
        self.long_hold("A")
        self.assert_on_operating_screen()
        before_softkeys = tuple(k.label for k in self.softkeys()[:3])
        self.assertEqual(before_softkeys[0], "TNR")

        # Turning MULTI idle now triggers Dial 1 (02-01 LCD CONTRAST) with a live toast
        # without touching [A]/[B]/[C].
        self.turn_multi(+2, step_ms=50, settle_ms=100)
        self.assert_toast("LCD CONTRAST")
        self.assert_softkeys(*before_softkeys)

        # Verify Dial 1 binding persists across power cycle.
        self.power_cycle()
        self.assert_fram(FRAM_IM_BASE, bytes([0x4D, target_idx, 0x84]))

    def test_rebind_dial2_in_flist_persists_across_power_cycle(self) -> None:
        # Open F-LIST, scroll to MON (func ID 3, adjustable), and bind Dial 2 via [F]+MULTI.
        self.tap("F")
        self.assert_in_flist()
        self.turn_multi(+3)
        self.chord("F", "MULTI", pre_ms=150, key_ms=150)

        # Binding from F-LIST closes F-LIST automatically and stores 0xC0 + 3 (MON) in Dial 2.
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_IM_BASE, bytes([0x4D, 0xCA, 0xC3]))

        # Power cycle and confirm Shift preview updates to "MLT:MON".
        self.power_cycle()
        with self.hold("F"):
            self.assert_sub_line("MLT:MON")

    def idle_screen(self, dial1=0xCA, dial2=0x84):
        # Put non-adjustable TNR on focused A. With the factory SFT assignment
        # stock takes precedence and the idle dispatch is never reached.
        image = bytearray(self.sim.fram_bytes())
        image[0x16D:0x16F] = bytes(2)
        image[0x156] = 3  # nonzero saved menu cursor
        if dial1 is not None:
            image[0x5804:0x5807] = bytes([0x4D, dial1, dial2])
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
                self.assert_fram(0x5804, bytes([0x4D, 0xCA, 0x84]))
                self.assertEqual(self.ram(0xFF2024)[0] & 2, 0)
                self.assert_ram(0xFF900B, b"\xff")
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
        self.idle_screen(dial2=0xCA)  # WIDTH off: no toast to track the hold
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

    def test_adjustable_ids_survive_both_dials(self):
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

    def test_ptt_blocks_menu_writes_on_both_dials(self):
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
