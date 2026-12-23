"""Acceptance tests for patches/shift-multi on the full dual-MCU simulator."""

from __future__ import annotations

import tempfile
from pathlib import Path

from tools.acceptance import (
    OP_OFF_TOAST_CENTER,
    ContractOverlaySpec,
    RadioTestCase,
    ReportedMainStack,
    _apply_region_checked,
)
from tools.patchbuild import binutils_dir, link_target, read_spec

FRAM_SM_BASE = 0x5804
HF_SSB_PWR = 0xFF8DCC  # Menu 16-01, even when PC reports another mode's power
MENU_PROBE = Path(__file__).parents[2] / "tests/acceptance/menu-probe/fixture.toml"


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
                self.assert_toast("AUTO:HF SSB", board="panel")
                offset = OP_OFF_TOAST_CENTER
                lines = self.operating_payload(board="panel")[offset : offset + 28]
                self.assertEqual(lines[:14].strip(), b"AUTO:HF SSB")
                self.assertEqual(lines[14:].strip(), f"{watts}W".encode())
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
            self.assert_softkeys("SPL", "SCP", "NAR")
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
        self.assert_no_toast(board="panel")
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
        self.assert_cat("FK01W,PAGES,P2B,FUNC:15;", "FK01V,PAGES,P2B,FUNC:15;")
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "DNR", "NAR")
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
        self.assert_cat("FK01W,PAGES,P2A,FUNC:10;", "FK01V,PAGES,P2A,FUNC:10;")
        self.assert_cat("FK01W,PAGES,P2B,FUNC:15;", "FK01V,PAGES,P2B,FUNC:15;")
        self.assert_cat("FK01W,PAGES,P2C,FUNC:03;", "FK01V,PAGES,P2C,FUNC:03;")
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
            ("FA014200000;", "MD02;", "MLT:HF SSB PWR", "AUTO:HF SSB", 0xFF8DCC, "PC;"),
            ("FA014060000;", "MD03;", "MLT:HF PWR", "AUTO:HF OTHER", 0xFF8DCE, "PC;"),
            ("FA050125000;", "MD03;", "MLT:50M PWR", "AUTO:50M OTHER", 0xFF8DD1, "PC;"),
            ("FA050400000;", "MD05;", "MLT:50M AM PWR", "AUTO:50M AM", 0xFF8DD0, None),
        ):
            self.cat(freq)
            self.cat(mode)
            before = self.ram(addr)[0]
            with self.hold("F"):
                self.assert_sub_line(sub, board="panel")
                self.turn_multi(-1)
                self.assert_toast(title, board="panel")
                offset = OP_OFF_TOAST_CENTER
                lines = self.operating_payload(board="panel")[offset : offset + 28]
                self.assertEqual(lines[:14].strip(), title.encode())
                self.assertEqual(lines[14:].strip(), f"{before - 1}W".encode())
                self.assert_ram(addr, bytes([before - 1]))
            self.assert_on_operating_screen()
            self.assert_no_toast(board="panel")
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
            self.assert_toast("AUTO:50M OTHER", board="panel")
        self.assert_on_operating_screen()
        self.assert_no_toast(board="panel")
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
            offset = OP_OFF_TOAST_CENTER
            lines = self.operating_payload(board="panel")[offset : offset + 28]
            self.assertEqual(lines[:14].strip(), b"HF SSB PWR")
            self.assertEqual(lines[14:].strip(), f"{hf_ssb_before - 1}W".encode())
        self.assert_on_operating_screen()
        self.assert_no_toast(board="panel")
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

    def test_non_rotary_flist_and_browse_menu_bind_and_invoke_on_f_push(self) -> None:
        # 1. Bind non-adjustable F-LIST SPL (func ID 4) via [F]+MULTI.
        self.tap("F")
        self.assert_in_flist()
        self.turn_multi(+4)  # SPL
        self.chord("F", "MULTI", pre_ms=150, key_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_SM_BASE, bytes([0x53, 0xCA, 0xC4]))
        self.assertEqual(self.cat("ST;"), "ST0;")
        # [F]+turn MULTI is a safe no-op; [F]+push MULTI toggles Split!
        with self.hold("F"):
            self.assert_sub_line("MLT:SPL", board="panel")
            self.turn_multi(1)
        self.assertEqual(self.cat("ST;"), "ST0;")
        self.chord("F", "MULTI")
        self.assertEqual(self.cat("ST;"), "ST1;")
        self.chord("F", "MULTI")
        self.assertEqual(self.cat("ST;"), "ST0;")

        # 2. Bind stock browse-only Menu 17-01 (index 0x9b) via [F]+MULTI.
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(self.menu_index("17-01"))
        self.assert_in_menu("17-01", editing=False)
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_fram(FRAM_SM_BASE, bytes([0x53, 0xCA, 0x9B]))
        self.tap("F")
        self.assert_on_operating_screen()
        # [F]+turn MULTI is a safe no-op; [F]+push MULTI opens Menu browse on 17-01!
        with self.hold("F"):
            self.turn_multi(1)
        self.assert_on_operating_screen()
        self.chord("F", "MULTI")
        self.assert_in_menu("17-01", editing=False)
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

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
                            self.assert_ram(0xFF900B, bytes([tag]))
                            if fid in (10, 14):  # stock popup, not a temporary toast
                                self.assertFalse(self.ram(0xFF2024)[0] & 2)
                                self.assertTrue(
                                    self.ram(0xFF2031)[0]
                                    & (0x08 if fid == 10 else 0x10)
                                )
                    else:
                        self.turn_multi(1)
                    if not shifted:
                        self.assertEqual(self.cat(query), before)
                        continue
                    self.assertNotEqual(self.cat(query), before)
                    # Releasing [F] immediately dismisses Shift MULTI's popup/toast.
                    self.assert_on_operating_screen()
                    self.assert_no_toast(board="panel")
                    self.assertEqual(self.ram(0xFF2031)[0] & 0x18, 0)
                    self.assertEqual(self.ram(0xFF247E, 2), b"\x00\x00")
                    if fid in (10, 14):
                        self.assert_ram(0xFF900B, b"\xff")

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
                    expected_toast = 0xB0 if target == 0x84 else target
                    self.assert_ram(0xFF900B, bytes([expected_toast]))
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

    def _bind_shift_multi_fram(self, entry: int, softkey_a: int = 9) -> None:
        """Set plain softkey A and Shift MULTI FRAM binding, then reboot."""
        image = bytearray(self.sim.fram_bytes())
        image[0x16E] = softkey_a  # plain [A] (focused on boot; FRAM_KEYS = 0x16E)
        image[FRAM_SM_BASE : FRAM_SM_BASE + 3] = bytes([0x53, 0xCA, entry])
        self.sim.load_fram(bytes(image))
        self.power_cycle()

    def test_shifted_dsp_bar_multi_turn_and_handback(self) -> None:
        # Verify all DSP-bar and AGC F-LIST bindings (WDH=10, DNR=15, SFT=9,
        # NCH=11, AGC=14, CNT=17, APF=32) across repeated detents (+1, +1, +1, -1)
        # while a *different* adjustable plain soft key is focused, plus immediate
        # plain MULTI handback after releasing [F] without needing a timeout.
        cases = (
            # (fid, mode_cmd, setup_cmds, query, plain_a_fid, plain_setup, plain_query)
            (
                10,
                "MD02;",
                ("SH0112;",),
                "SH0;",
                9,
                ("IS01+0000;",),
                "IS0;",
            ),  # WDH vs SFT
            (
                15,
                "MD02;",
                ("NR01;", "RL005;"),
                "RL0;",
                9,
                ("IS01+0000;",),
                "IS0;",
            ),  # DNR vs SFT
            (
                9,
                "MD02;",
                ("IS01+0000;",),
                "IS0;",
                10,
                ("SH0112;",),
                "SH0;",
            ),  # SFT vs WDH
            (
                11,
                "MD02;",
                ("BP00001;", "BP01100;"),
                "BP01;",
                9,
                ("IS01+0000;",),
                "IS0;",
            ),  # NCH vs SFT
            (14, "MD02;", ("GT02;",), "GT0;", 9, ("IS01+0000;",), "IS0;"),  # AGC vs SFT
            (
                17,
                "MD02;",
                ("CO000001;", "CO010500;"),
                "CO01;",
                9,
                ("IS01+0000;",),
                "IS0;",
            ),  # CNT vs SFT
            (
                32,
                "MD03;",
                ("CO020001;", "CO030000;"),
                "CO03;",
                9,
                ("IS01+0000;",),
                "IS0;",
            ),  # APF vs SFT
        )
        for (
            fid,
            mode_cmd,
            setup_cmds,
            query,
            plain_a_fid,
            plain_setup,
            plain_query,
        ) in cases:
            with self.subTest(fid=fid):
                self.sim.restore(self._boot_snapshot)
                self._bind_shift_multi_fram(0xC0 + fid, softkey_a=plain_a_fid)
                self.cat(mode_cmd)
                for cmd in (*setup_cmds, *plain_setup):
                    self.cat(cmd)

                plain_initial = self.cat(plain_query)
                v0 = self.cat(query)
                with self.hold("F"):
                    self.turn_multi(1)
                    v1 = self.cat(query)
                    self.assertNotEqual(
                        v1,
                        v0,
                        f"fid={fid}: click 1 did not change target (popup={self.ram(0xFF2031)[0]:#x})",
                    )
                    self.assertEqual(
                        self.cat(plain_query),
                        plain_initial,
                        f"fid={fid}: click 1 mutated plain soft key",
                    )

                    self.turn_multi(1)
                    v2 = self.cat(query)
                    self.assertNotEqual(
                        v2,
                        v1,
                        f"fid={fid}: click 2 did not change target (popup={self.ram(0xFF2031)[0]:#x}, plain={self.cat(plain_query)})",
                    )
                    self.assertEqual(
                        self.cat(plain_query),
                        plain_initial,
                        f"fid={fid}: click 2 mutated plain soft key",
                    )

                    self.turn_multi(1)
                    v3 = self.cat(query)
                    self.assertNotEqual(
                        v3, v2, f"fid={fid}: click 3 did not change target"
                    )
                    self.assertEqual(
                        self.cat(plain_query),
                        plain_initial,
                        f"fid={fid}: click 3 mutated plain soft key",
                    )

                    self.turn_multi(-1)
                    v4 = self.cat(query)
                    self.assertEqual(
                        v4, v2, f"fid={fid}: reversal (-1) did not return to v2"
                    )
                    self.assertEqual(
                        self.cat(plain_query),
                        plain_initial,
                        f"fid={fid}: reversal mutated plain soft key",
                    )

                # Immediately after releasing [F] (even while the Shift MULTI
                # DSP-bar or Meter/AGC popup is still visible), plain MULTI
                # must close our popup and adjust the focused plain soft key.
                self.turn_multi(1)
                self.assert_on_operating_screen()
                self.assertNotEqual(
                    self.cat(plain_query),
                    plain_initial,
                    f"fid={fid}: immediate plain MULTI did not adjust plain soft key",
                )
                self.assertEqual(
                    self.cat(query),
                    v4,
                    f"fid={fid}: immediate plain MULTI mutated Shift target",
                )

    def test_shifted_dsp_bar_from_active_plain_popup_and_toast(self) -> None:
        # 1. Active plain SFT DSP bar (bit 3, timer 200) -> [F]+turn MULTI
        #    works for DSP-bar (WDH), default TOOL:PWR, and toast (MON) targets,
        #    never mutating SFT and handing plain MULTI cleanly back to SFT.
        for binding, mode_cmd, setup_cmds, step, query in (
            (0xC0 + 10, "MD02;", ("SH0112;",), 1, "SH0;"),  # WDH (DSP bar)
            (0xA5, "MD02;", ("PC050;",), -1, "PC;"),  # TOOL:PWR (Menu)
            (0xC0 + 3, "MD02;", ("ML0001;", "ML1020;"), 1, "ML1;"),  # MON (toast)
        ):
            with self.subTest(binding=hex(binding)):
                self.sim.restore(self._boot_snapshot)
                self._bind_shift_multi_fram(binding, softkey_a=9)  # A=SFT
                self.cat(mode_cmd)
                self.cat("IS01+0000;")
                for cmd in setup_cmds:
                    self.cat(cmd)

                # Open plain SFT DSP bar with a plain MULTI turn.
                self.turn_multi(1)
                sft_after_plain = self.cat("IS0;")
                self.assertNotEqual(sft_after_plain, "IS01+0000;")
                self.assertTrue(self.ram(0xFF2031)[0] & 0x08)

                # While SFT bar is open, hold [F] and turn MULTI twice.
                target0 = self.cat(query)
                with self.hold("F"):
                    self.turn_multi(step)
                    target1 = self.cat(query)
                    self.assertNotEqual(target1, target0)
                    self.assertEqual(self.cat("IS0;"), sft_after_plain)

                    self.turn_multi(step)
                    target2 = self.cat(query)
                    self.assertNotEqual(target2, target1)
                    self.assertEqual(self.cat("IS0;"), sft_after_plain)

                # Immediate plain MULTI returns to SFT, not the Shift target.
                self.turn_multi(1)
                self.assertNotEqual(self.cat("IS0;"), sft_after_plain)
                self.assertEqual(self.cat(query), target2)

        # 2. Active plain toast (MON on [C]) -> [F]+turn MULTI (WDH) -> plain MULTI
        #    returns cleanly to MON without touching WDH.
        self.sim.restore(self._boot_snapshot)
        image = bytearray(self.sim.fram_bytes())
        image[0x16E:0x171] = bytes([9, 15, 3])  # A=SFT, B=DNR, C=MON (FRAM_KEYS=0x16E)
        image[FRAM_SM_BASE : FRAM_SM_BASE + 3] = bytes(
            [0x53, 0xCA, 0xC0 + 10]
        )  # Shift=WDH
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.cat("MD02;SH0112;ML0000;ML1020;")
        self.tap("C")  # focus C and turn MON ON, opening its toast
        self.turn_multi(1)
        self.assert_cat("ML1;", "ML1021;")
        self.assertNotEqual(self.toast_timer(), 0)
        with self.hold("F"):
            self.turn_multi(1)
            w1 = self.cat("SH0;")
            self.assertNotEqual(w1, "SH0112;")
            self.turn_multi(1)
            w2 = self.cat("SH0;")
            self.assertNotEqual(w2, w1)
            self.assert_cat("ML1;", "ML1021;")
        self.turn_multi(1)
        self.assert_cat("ML1;", "ML1022;")
        self.assert_cat("SH0;", w2)

        # 3. Releasing [F] immediately closes Shift MULTI's WDH DSP bar (0x534d),
        #    and tapping plain [B] (DNR) opens a stock DSP bar (timer 200) that
        #    stays open across frames and plain MULTI turns.
        self.cat("NR00;RL005;IS01+0000;")
        with self.hold("F"):
            self.turn_multi(1)
            self.assertEqual(self.ram(0xFF247E, 2), b"SM")
            self.assertTrue(self.ram(0xFF2031)[0] & 0x08)
        w3 = self.cat("SH0;")
        self.assertEqual(self.ram(0xFF247E, 2), b"\x00\x00")
        self.assertEqual(self.ram(0xFF2031)[0] & 0x08, 0)
        self.tap("B")  # focuses DNR and turns it ON (timer = 200)
        self.advance(200)
        self.assertTrue(self.ram(0xFF2031)[0] & 0x08)
        self.turn_multi(1)
        self.assertEqual(self.cat("SH0;"), w3)
        self.assertNotEqual(self.cat("RL0;"), "RL005;")


class ShiftMultiMenuBusTests(RadioTestCase):
    """End-to-end Menu 19-xx support on shift-multi with menu-bus + menu-favorites."""

    patches = (
        "key-bus",
        "display-bus",
        "menu-bus",
        "swr-tone",  # 19-02 (slot 1 -> live 159)
        "swr-hold",  # 19-08 (slot 7 -> live 160)
        "menu-favorites",
        "shift-multi",
    )
    contract_overlays = (
        ContractOverlaySpec(
            name="shift-multi:menu-probe",
            code_ranges=((0x52000, 0x521B8),),
            ram_ranges=((0xFF8FFC, 0xFF9000),),
            fram_ranges=((0x5CF0, 0x5CF4),),
        ),
    )

    @classmethod
    def stack_images(cls, session):
        main, panel = session.build_stack(cls.patches, cls.upstream_patches)
        image, written = bytearray(main), bytearray(len(main))
        spec = read_spec(MENU_PROBE)
        with tempfile.TemporaryDirectory() as tmp:
            for region in link_target(
                spec.targets["main"],
                spec.root,
                binutils_dir(),
                None,
                Path(tmp) / "probe",
            ):
                _apply_region_checked(
                    image, written, region, board="main", owner=spec.root.name
                )
        return bytes(image), panel

    def test_bind_preview_live_turn_ro_reject_and_cat_fk(self):
        fram = bytearray(self.sim.fram_bytes())
        fram[0x0156] = 0x9E  # 18-03
        fram[0x0157] = 3
        self.sim.load_fram(bytes(fram))
        self.power_cycle()

        # 1. Open Menu, scroll to editable 19-08 (live=160), bind via [F]+push MULTI.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(0x9E, editing=False)
        self.turn_multi(1)  # 19-02 (159)
        self.turn_multi(1)  # 19-08 (160)
        self.assert_in_menu(160, editing=False)
        self.chord("F", "MULTI")
        self.assert_fram(FRAM_SM_BASE, bytes([ord("B"), 0xCA, 7]))

        # 2. Scroll to READ_ONLY 19-96 (live=164): [F]+MULTI binds ['B', 0xca, 95],
        #    [F]+turn MULTI is a safe no-op, and [F]+push MULTI on RX opens Menu browse at 164.
        for _ in range(4):
            self.turn_multi(1)
        self.assert_in_menu(164, editing=False)
        self.chord("F", "MULTI")
        self.assert_fram(FRAM_SM_BASE, bytes([ord("B"), 0xCA, 95]))
        self.tap("F")
        self.assert_on_operating_screen()
        with self.hold("F", hold_ms=550):
            self.turn_multi(1)
            self.assert_no_toast(board="panel")
        self.chord("F", "MULTI")
        self.assert_in_menu(164, editing=False)
        self.tap("F")
        self.assert_on_operating_screen()

        # Re-bind 19-08 via CAT FK for live-turn test below.
        self.assert_cat(
            "FK01Q,MULTI,SHIFT,MENU:1996;", "FK01Q,MULTI,SHIFT,MENU:1996,Y;"
        )
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:1996;")
        self.assert_cat("FK01W,MULTI,SHIFT,MENU:1908;", "FK01V,MULTI,SHIFT,MENU:1908;")
        self.assert_fram(FRAM_SM_BASE, bytes([ord("B"), 0xCA, 7]))

        # 3. [F]-hold previews "MLT:SWR HOLD"; [F]+turn MULTI live-steps & commits 19-08.
        before_val = self.cat("EX1908;")
        with self.hold("F", hold_ms=550):
            self.assert_sub_line("MLT:SWR HOLD", board="panel")
            self.turn_multi(1)
            self.assert_toast("SWR HOLD", board="panel")
        # Releasing [F] dismisses Shift MULTI toast cleanly.
        self.assert_no_toast(board="panel")
        after_val = self.cat("EX1908;")
        self.assertNotEqual(after_val, before_val)
        self.power_cycle()
        self.assertEqual(self.cat("EX1908;"), after_val)

        # 4. CAT FK v1 (FKM2): R/Q/W for Menu 19 (including RO 19-96), uninstalled rejection, zero-write no-op.
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:1908;")
        self.assert_cat(
            "FK01Q,MULTI,SHIFT,MENU:1902;", "FK01Q,MULTI,SHIFT,MENU:1902,Y;"
        )
        self.assert_cat(
            "FK01Q,MULTI,SHIFT,MENU:1996;", "FK01Q,MULTI,SHIFT,MENU:1996,Y;"
        )
        self.assert_cat("FK01W,MULTI,SHIFT,MENU:1996;", "FK01V,MULTI,SHIFT,MENU:1996;")
        self.assert_cat(
            "FK01Q,MULTI,SHIFT,MENU:1901;", "FK01Q,MULTI,SHIFT,MENU:1901,N;"
        )
        self.assert_cat("FK01W,MULTI,SHIFT,MENU:1902;", "FK01V,MULTI,SHIFT,MENU:1902;")
        self.assert_fram(FRAM_SM_BASE, bytes([ord("B"), 0xCA, 1]))
        writes = self.sim.status().fram_write_count
        self.assert_cat("FK01W,MULTI,SHIFT,MENU:1902;", "FK01V,MULTI,SHIFT,MENU:1902;")
        self.assertEqual(self.sim.status().fram_write_count, writes)

        # 5. Uninstalled slot (pre-seed ['B', 0xca, 0] for 19-01): preview shows MLT:19-XX N/A,
        #    shifted turn is clean no-op, and FK01R still reports MENU:1901.
        fram = bytearray(self.sim.fram_bytes())
        fram[FRAM_SM_BASE : FRAM_SM_BASE + 3] = bytes([ord("B"), 0xCA, 0])
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        with self.hold("F", hold_ms=550):
            self.assert_sub_line("MLT:19-XX N/A", board="panel")
            self.turn_multi(1)
            self.assert_no_toast(board="panel")
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:1901;")
        self.assert_wdt_healthy()


class CrossPatchOrdinalStabilityTests(RadioTestCase):
    """Verify physical slot_k stability across all three shortcut patches when Menu 19 mods shift."""

    patches = (
        "key-bus",
        "display-bus",
        "menu-bus",
        "swr-tone",  # 19-02 (slot 1)
        "eco-dim",  # 19-04 (slot 3) — inserted before 19-08, shifting live index 160 -> 161!
        "swr-hold",  # 19-08 (slot 7 -> live 161)
        "menu-favorites",
        "softkey-pages",
        "shift-multi",
    )

    def test_bindings_for_1908_survive_lower_slot_insertion_across_all_three_patches(
        self,
    ):
        # Pre-seed FRAM bindings as captured when ONLY 19-02 + 19-08 were installed (slot_k=7):
        #   - menu-favorites slot A: primary 0x9f at 0x5801, sidecar ['B', 7, 0xff, 0xff] at 0x5bf0
        #   - softkey-pages SSB P1 A: hybrid header at 0x5ba0 + ['B', 0, 7, ~7] at 0x5bb4
        #   - shift-multi: ['B', 0xca, 7] at 0x5804
        fram = bytearray(self.sim.fram_bytes())
        fram[0x5800:0x5804] = bytes([ord("F"), 0x9F, 0xC5, 0xCA])
        fram[0x5BF0:0x5BF4] = bytes([ord("B"), 7, 0xFF, 0xFF])
        fram[0x5804:0x5807] = bytes([ord("B"), 0xCA, 7])
        fram[0x5BA0:0x5BB4] = (
            bytes([ord("H"), 0])
            + bytes([10, 9, 16, 30, 31, 32, 6, 12, 9, 39, 36, 37, 4, 13, 7])
            + b"\xff\xff\xff"
        )
        fram[0x5BB4:0x5BB8] = bytes([ord("B"), 0, 7, 7 ^ 0xFF])
        self.sim.load_fram(bytes(fram))
        self.power_cycle()

        # Despite eco-dim (19-04) now occupying live index 160, ALL THREE patches resolve 19-08 (SWR HOLD)!
        self.assert_softkey(0, "19-08", board="panel")
        with self.hold("F", hold_ms=550):
            self.assert_softkey(0, "19-08", inverted=True, board="panel")
            self.assert_sub_line("MLT:SWR HOLD", board="panel")

        # 1. Plain A (softkey-pages -> FMB1) edits SWR HOLD (EX1908), NOT ECO DIM (EX1904).
        eco_before = self.cat("EX1904;")
        hold_0 = self.cat("EX1908;")
        self.tap("A")
        self.assert_toast("SWR HOLD", board="panel")
        self.turn_multi(1)
        self.tap("MULTI")
        hold_1 = self.cat("EX1908;")
        self.assertNotEqual(hold_1, hold_0)
        self.assertEqual(self.cat("EX1904;"), eco_before)

        # 2. [F]+[A] (menu-favorites) edits SWR HOLD (EX1908), NOT ECO DIM.
        self.chord("F", "A")
        self.assert_toast("SWR HOLD", board="panel")
        self.turn_multi(-1)
        self.tap("MULTI")
        self.assertEqual(self.cat("EX1908;"), hold_0)
        self.assertEqual(self.cat("EX1904;"), eco_before)

        # 3. [F]+turn MULTI (shift-multi) edits SWR HOLD (EX1908), NOT ECO DIM.
        with self.hold("F", hold_ms=550):
            self.turn_multi(1)
            self.assert_toast("SWR HOLD", board="panel")
        self.assertEqual(self.cat("EX1908;"), hold_1)
        self.assertEqual(self.cat("EX1904;"), eco_before)

        # 4. CAT FK v1 reports MENU:1908 on all three resources.
        self.assert_cat("FK01R,FAV,A;", "FK01V,FAV,A,MENU:1908;")
        self.assert_cat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,MENU:1908;")
        self.assert_cat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:1908;")
        self.assert_wdt_healthy()
