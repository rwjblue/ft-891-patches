"""Dual-MCU RadioSim acceptance tests for FT-891 Smart Quick Dial (smart-quick-dial)."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

MAIN_PANEL_SCREEN_STAGE_BUF = 0xFF254A
MAIN_MENU_CURSOR_ROW = 0xFF8CD7
MAIN_SOFTKEY_AND_SCOPE_FLAGS = 0xFF8CED
MAIN_VFO_MEMORY_MODE_FLAGS = 0xFF8CD0
MAIN_MENU_QUICK_DIAL = 0xFF8DAA
FRAM_MENU_QUICK_DIAL = 0x022A


def _parse_hz(reply: str, prefix: str = "FA") -> int:
    if not (reply.startswith(prefix) and reply.endswith(";")):
        raise AssertionError(f"Expected {prefix}<digits>;, got {reply!r}")
    return int(reply[len(prefix) : -1])


class SmartQuickDialAcceptance(RadioTestCase):
    patches = ("smart-quick-dial",)

    def _menu_row_and_default(self, row: int) -> tuple[str, str, bool]:
        """Return (label_35, value_15, is_default) for row 0..3 of the 0x40 menu frame."""
        stage = self.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385)
        self.assertEqual(stage[0], 0x40, f"expected 0x40 menu frame, got {stage[0]:#x}")
        default_mask = stage[1 + 182 + 1]
        base = 1 + 182 + 2 + row * 50
        label = stage[base : base + 35].decode("ascii", "replace")
        value = stage[base + 35 : base + 50].decode("ascii", "replace")
        return label, value, bool(default_mask & (1 << row))

    def _open_menu_14_01(self) -> int:
        target = self.menu_index("14-01")
        self.long_hold("F", hold_ms=1300, settle_ms=300)
        self.assertTrue(self.menu_state().open, self.format_screen_debug())
        # Menu list does not wrap below 01-01; step directly toward target.
        for _ in range(12):
            delta = target - self.menu_state().index
            if delta == 0:
                break
            self.turn_multi(delta, step_ms=35, settle_ms=220)
        self.assert_in_menu("14-01", editing=False)
        self.advance(160)
        return self.ram(MAIN_MENU_CURSOR_ROW, 1)[0]

    def _cur_menu_value(self) -> tuple[str, bool]:
        row = self.ram(MAIN_MENU_CURSOR_ROW, 1)[0]
        label, value, is_def = self._menu_row_and_default(row)
        self.assertIn("14-01", label)
        return value, is_def

    def _focus_quick_dial(self) -> None:
        for _ in range(4):
            flags = self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0
            if flags == 0x80:
                return
            self.tap("MULTI")
        self.assertEqual(
            self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0,
            0x80,
            "Failed to enter VFO-A Quick Dial",
        )

    def test_menu_14_01_labels_scroll_default_reset_cat_and_persistence(self) -> None:
        # Stock factory byte is 2 -> 10kHz (not AUTO, so default indicator is clear)
        self.assert_cat("EX1401;", "EX14012;")
        self._open_menu_14_01()
        val, is_def = self._cur_menu_value()
        self.assertEqual(val, "10kHz          ")
        self.assertFalse(is_def, "10kHz (2) must not show default indicator")

        # Enter edit mode and scroll down to AUTO, checking non-wrapping clamp
        self.tap("MULTI")
        self.assert_in_menu("14-01", editing=True)

        for expected, expect_def in (
            ("5kHz           ", False),
            ("1kHz           ", False),
            ("AUTO           ", True),
        ):
            self.turn_multi(-1, step_ms=45, settle_ms=180)
            val, is_def = self._cur_menu_value()
            self.assertEqual(val, expected)
            self.assertEqual(
                is_def,
                expect_def,
                f"{expected.strip()} default indicator mismatch",
            )

        # Non-wrapping clamp at bottom (AUTO)
        self.turn_multi(-2, step_ms=45, settle_ms=180)
        self.assertEqual(self._cur_menu_value(), ("AUTO           ", True))

        # Scroll up through 1kHz..500kHz and verify top clamp
        for expected in (
            "1kHz           ",
            "5kHz           ",
            "10kHz          ",
            "50kHz          ",
            "100kHz         ",
            "500kHz         ",
        ):
            self.turn_multi(1, step_ms=45, settle_ms=180)
            val, is_def = self._cur_menu_value()
            self.assertEqual(val, expected)
            self.assertFalse(is_def)
        self.turn_multi(2, step_ms=45, settle_ms=180)
        self.assertEqual(self._cur_menu_value(), ("500kHz         ", False))

        # [CLAR] reset from 500kHz (5, bit 2 set) resets cleanly to AUTO (6)
        self.tap("CLAR")
        self.assertEqual(self._cur_menu_value(), ("AUTO           ", True))

        # [CLAR] reset from 10kHz (2) also resets to AUTO (6)
        self.turn_multi(3, step_ms=45, settle_ms=200)
        self.assertEqual(self._cur_menu_value(), ("10kHz          ", False))
        self.tap("CLAR")
        self.assertEqual(self._cur_menu_value(), ("AUTO           ", True))

        # Commit AUTO and exit Menu
        self.tap("MULTI")  # commit value
        self.long_hold("F", hold_ms=1300, settle_ms=300)
        self.assert_on_operating_screen()

        # CAT EX1401 round-trip 0..6 and rejection of 7..9
        self.assert_cat("EX1401;", "EX14016;")
        for d in range(7):
            self.assertEqual(self.cat(f"EX1401{d};", wait_ms=120), "")
            self.assert_cat("EX1401;", f"EX1401{d};")
        for bad in ("EX14017;", "EX14018;", "EX14019;"):
            self.assertEqual(self.cat(bad, wait_ms=100), "?;", bad)
        self.assert_cat("EX1401;", "EX14016;")

        # FRAM persistence across power cycle
        self.power_cycle()
        self.assert_cat("EX1401;", "EX14016;")

        # Invalid stored value 7 in FRAM clamps cleanly to AUTO (6)
        fr = bytearray(self.sim.fram_bytes())
        fr[FRAM_MENU_QUICK_DIAL] = (fr[FRAM_MENU_QUICK_DIAL] & 0xF8) | 7
        self.sim.load_fram(bytes(fr))
        self.power_cycle()
        self.assert_cat("EX1401;", "EX14016;")
        self.cat("MD03;FA014045700;", wait_ms=120)
        self._focus_quick_dial()
        self.turn_multi(-1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 14045500)
        self.assert_wdt_healthy()

    def test_auto_mode_grid_snapping_fixed_steps_and_am_fm_fast(self) -> None:
        self.assertEqual(self.cat("EX14016;", wait_ms=120), "")

        # CW-U (MD03) and CW-L (MD07): 500 Hz grid snapping (14.045.700 example)
        for mode_cmd in ("MD03;", "MD07;"):
            self.cat(f"{mode_cmd}FA014045700;", wait_ms=140)
            self._focus_quick_dial()
            # Off-grid down -> 14.045.500, next down -> 14.045.000
            self.turn_multi(-1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14045500, f"{mode_cmd} dn1")
            self.turn_multi(-1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14045000, f"{mode_cmd} dn2")
            # Off-grid up -> 14.046.000, next up -> 14.046.500
            self.cat("FA014045700;", wait_ms=120)
            self.turn_multi(1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14046000, f"{mode_cmd} up1")
            self.turn_multi(1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14046500, f"{mode_cmd} up2")

        # 14.000.000 MHz boundary in CW
        self.cat("MD03;FA014000000;", wait_ms=120)
        self._focus_quick_dial()
        self.turn_multi(-1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 13999500)
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 14000000)

        # FAST must NOT scale CW Quick Dial step
        self.cat("FS1;", wait_ms=100)
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 14000500)
        self.cat("FS0;", wait_ms=100)

        # LSB (MD01) and USB (MD02): 1 kHz grid snapping
        for mode_cmd in ("MD01;", "MD02;"):
            self.cat(f"{mode_cmd}FA014234700;", wait_ms=140)
            self._focus_quick_dial()
            self.turn_multi(-1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14234000, f"{mode_cmd} dn1")
            self.turn_multi(-1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14233000, f"{mode_cmd} dn2")
            self.cat("FA014234700;", wait_ms=120)
            self.turn_multi(1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14235000, f"{mode_cmd} up1")
            self.turn_multi(1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14236000, f"{mode_cmd} up2")

        # RTTY-L (MD06), RTTY-U (MD09), DATA-L (MD08), DATA-U (MD0C): 500 Hz grid
        for mode_cmd in ("MD06;", "MD09;", "MD08;", "MD0C;"):
            self.cat(f"{mode_cmd}FA014074300;", wait_ms=140)
            self._focus_quick_dial()
            self.turn_multi(-1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14074000, f"{mode_cmd} dn")
            self.turn_multi(1, step_ms=50, settle_ms=180)
            self.assertEqual(_parse_hz(self.cat("FA;")), 14074500, f"{mode_cmd} up")

        # Fixed steps 0..5 (including 100kHz bit 1 and 500kHz bit 2, then back to AUTO bit 0)
        self.cat("MD03;", wait_ms=100)
        for ex_val, step_hz in (
            (0, 1000),
            (1, 5000),
            (2, 10000),
            (3, 50000),
            (4, 100000),
            (5, 500000),
        ):
            self.cat(f"EX1401{ex_val};FA014000000;", wait_ms=120)
            self._focus_quick_dial()
            self.turn_multi(1, step_ms=50, settle_ms=180)
            self.assertEqual(
                _parse_hz(self.cat("FA;")),
                14000000 + step_hz,
                f"EX1401{ex_val} step",
            )
        # Transitioning directly from 500kHz (bit 2) back to AUTO (bit 0) clears stale bit 2
        self.cat("EX14016;FA014045700;", wait_ms=120)
        self._focus_quick_dial()
        self.turn_multi(-1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 14045500)

        # AM (14-06) and FM (14-07) remain untouched stock Quick Dial paths
        self.cat("MD05;EX14062;FA007200000;", wait_ms=140)  # AM 14-06=2 -> 9 kHz
        self._focus_quick_dial()
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(
            _parse_hz(self.cat("FA;")), 7209000, "AM must keep stock 14-06 (9 kHz)"
        )

        self.cat("MD04;EX14072;FA029600000;", wait_ms=140)  # FM 14-07=2 -> 10 kHz
        self._focus_quick_dial()
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(
            _parse_hz(self.cat("FA;")), 29610000, "FM must keep stock 14-07"
        )
        self.assert_wdt_healthy()

    def test_sticky_quick_dial_vfo_b_toggle_clar_exit_and_memory_mt(self) -> None:
        self.cat("EX14016;MD03;FA007030000;FB014060000;", wait_ms=140)
        self._focus_quick_dial()

        # Coarse step up with MULTI, then fine-tune with Main VFO dial
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 7030500)
        self.turn_vfo(3, step_ms=40, settle_ms=180)
        after_fine = _parse_hz(self.cat("FA;"))
        self.assertGreater(after_fine, 7030500)
        self.assertLess(after_fine, 7031000)

        # Sticky Quick Dial must still be armed after main VFO tuning
        self.assertEqual(
            self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0,
            0x80,
            "Main VFO turn cleared VFO-A Quick Dial in plain VFO",
        )
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 7031000)

        # 2nd MULTI short press switches to VFO-B (bit 7=1, bit 6=1); 3rd returns to VFO-A
        self.tap("MULTI")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0xC0)
        fb_before = _parse_hz(self.cat("FB;"), "FB")
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 7031000)
        self.assertGreater(_parse_hz(self.cat("FB;"), "FB"), fb_before)

        self.tap("MULTI")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)
        self.turn_multi(-1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 7030500)

        # Adjustable control ([CLAR]) exits Quick Dial cleanly; one MULTI press returns
        self.tap("CLAR")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0x80, 0)
        self.tap("CLAR")  # turn CLAR off again
        self.tap("MULTI")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 7031000)

        # Memory -> MT preserves stock softkey_clear_focus_flags on main-dial turn
        self.cat("MC001;", wait_ms=160)
        self.assertNotEqual(
            self.ram(MAIN_VFO_MEMORY_MODE_FLAGS, 1)[0] & 0x7E,
            0,
            "Expected Memory mode after MC001;",
        )
        # Ensure VFO-A/Memory focus flag bit7=1, bit6=0 before turning main VFO into MT
        if (self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0) != 0x80:
            self.tap("MULTI")
        self.turn_vfo(3, step_ms=40, settle_ms=200)
        self.assertEqual(
            self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0,
            0x00,
            "Main VFO turn out of Memory into MT must clear focus like stock",
        )
        self.assert_wdt_healthy()


class SmartQuickDialRollbackAcceptance(RadioTestCase):
    """Stock firmware boots and operates safely if rolled back from 14-01 = AUTO (6)."""

    patches = ()

    def test_stock_rollback_from_auto_value_6(self) -> None:
        fr = bytearray(self.sim.fram_bytes())
        fr[FRAM_MENU_QUICK_DIAL] = (fr[FRAM_MENU_QUICK_DIAL] & 0xF8) | 6
        self.sim.load_fram(bytes(fr))
        self.power_cycle()
        # Stock masks bits 1..0: 6 & 3 == 2 (stock 500 kHz)
        self.assert_cat("EX1401;", "EX14012;")
        self.cat("MD03;FA014000000;", wait_ms=120)
        self.tap("MULTI")
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 14500000)
        self.assert_wdt_healthy()


class StackedSmartQuickDialAcceptance(RadioTestCase):
    """Verify coexistence with shift-multi, menu-favorites, softkey-pages, mode-select, bandupdown, and profiles."""

    patches = (
        "key-bus",
        "display-bus",
        "lifecycle-bus",
        "function-pages",
        "menu-favorites",
        "shift-multi",
        "softkey-pages",
        "mode-select",
        "dynamic-power",
        "menu-bus",
        "band-filters",
        "data-wide-default",
        "profiles",
        "smart-quick-dial",
    )
    upstream_patches = ("ft891_voltmeter", "ft891_bandupdown")

    def _focus_quick_dial(self) -> None:
        for _ in range(4):
            if (self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0) == 0x80:
                return
            self.tap("MULTI")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)

    def test_stacking_coexistence(self) -> None:
        for command in ("EX14016;", "MD03;", "FA007030000;", "PC050;"):
            self.assertEqual(self.cat(command, wait_ms=160), "", command)
        # Bind CW P1 [A]=WDH (DSP bar, FUNC:10), [B]=IPO (toggle, FUNC:05), [C]=SPD (adjustable, FUNC:30)
        self.assert_cat("FK01W,MODEKEYS,CWA,FUNC:10;", "FK01V,MODEKEYS,CWA,FUNC:10;")
        self.assert_cat("FK01W,MODEKEYS,CWB,FUNC:05;", "FK01V,MODEKEYS,CWB,FUNC:05;")
        self.assert_cat("FK01W,MODEKEYS,CWC,FUNC:30;", "FK01V,MODEKEYS,CWC,FUNC:30;")
        # Bind Shift favorite [F]+[A] to 16-01 (HF SSB PWR live overlay)
        self.assert_cat("FK01W,FAV,A,MENU:1601;", "FK01V,FAV,A,MENU:1601;")

        self._focus_quick_dial()

        # 1. Toggle soft key (IPO on [B]) preserves Sticky Quick Dial
        self.tap("B")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 7030500)

        # 2. Adjustable soft key exits Quick Dial:
        #    - WDH ([A]) opens DSP bar (1st MULTI closes bar, next MULTI re-arms Quick Dial)
        #    - SPD ([C]) opens SPD toast (1st MULTI dismisses toast, next MULTI re-arms Quick Dial)
        self.tap("A")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0x80, 0)
        self.tap("MULTI")  # close WDH DSP bar
        self.tap("MULTI")  # re-enter VFO-A Quick Dial
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)

        self.tap("C")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0x80, 0)
        self.tap("MULTI")  # dismiss SPD toast
        self.tap("MULTI")  # re-enter VFO-A Quick Dial
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)

        # 3. Shift MULTI ([F] + turn MULTI) adjusts TOOL:PWR without losing Quick Dial
        freq_before_shift = _parse_hz(self.cat("FA;"))
        with self.hold("F"):
            self.turn_multi(-2, step_ms=50, settle_ms=180)
        self.assertLess(_parse_hz(self.cat("PC;"), "PC"), 50)
        self.assertEqual(_parse_hz(self.cat("FA;")), freq_before_shift)
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), freq_before_shift + 500)

        # 4. Soft-key pages ([F]+[CLAR]) preserves Sticky Quick Dial across P1 <-> P2
        self.chord("F", "CLAR")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)
        self.chord("F", "CLAR")
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)

        # 5. Menu Favorites live overlay ([F]+[A] = 16-01) leaves Quick Dial intact on close
        self.chord("F", "A")
        self.turn_multi(-1, step_ms=50, settle_ms=150)
        self.tap("F")  # close live overlay
        self.assert_on_operating_screen()
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)

        # 6. bandupdown (BAND tap) preserves Sticky Quick Dial across band switch
        band_before = _parse_hz(self.cat("FA;"))
        self.tap("BAND")
        self.assertNotEqual(_parse_hz(self.cat("FA;")), band_before)
        self.assertEqual(self.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xC0, 0x80)

        # 7. Mode switch CW -> USB switches AUTO step immediately to 1 kHz
        self.cat("MD02;FA014200300;", wait_ms=140)
        self._focus_quick_dial()
        self.turn_multi(1, step_ms=50, settle_ms=180)
        self.assertEqual(_parse_hz(self.cat("FA;")), 14201000)

        # 8. Profiles save/recall preserves Menu 14-01 (AUTO vs 50kHz)
        self.cat("EX14016;", wait_ms=120)
        self.open_profiles()
        self.long_hold("MULTI")  # save P1 with AUTO
        self.assert_on_operating_screen()
        self.cat("EX14013;", wait_ms=120)  # change to 50kHz
        self.assert_cat("EX1401;", "EX14013;")
        self.open_profiles()
        self.tap("MULTI")  # recall P1 -> restores AUTO (6)
        self.assert_on_operating_screen()
        self.assert_cat("EX1401;", "EX14016;")
        self.assert_wdt_healthy()
