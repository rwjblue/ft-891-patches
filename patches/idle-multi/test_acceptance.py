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
