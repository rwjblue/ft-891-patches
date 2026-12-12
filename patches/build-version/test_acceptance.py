"""Acceptance tests for patches/build-version on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

# MAIN RAM addresses (MAIN 01-10)
MAIN_PANEL_SCREEN_STAGE_BUF = 0xFF254A
MAIN_VER_INFO_LINE1 = 0xFF255F
MAIN_VER_INFO_LINE2 = 0xFF2573
MAIN_VER_INFO_LINE3 = 0xFF2587
MAIN_MENU_CURSOR_ROW = 0xFF8CD7

MENU_INDEX_MAIN_VER = 0x9C  # Menu 18-01 MAIN
MENU_INDEX_DSP_VER = 0x9D  # Menu 18-02 DSP


class BuildVersionAcceptanceTests(RadioTestCase):
    patches = ("build-version",)

    def _menu_row(self, row: int) -> tuple[str, str]:
        """Decode (label_35, value_15) for row 0..3 of the active 0x40 menu frame."""
        stage = self.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385)
        self.assertEqual(stage[0], 0x40, f"expected 0x40 menu frame, got {stage[0]:#x}")
        base = 1 + 182 + 2 + row * 50
        label = stage[base : base + 35].decode("ascii", "replace")
        value = stage[base + 35 : base + 50].decode("ascii", "replace")
        return label, value

    def test_cat_vs_returns_default_identity_and_rejects_writes(self) -> None:
        self.assert_on_operating_screen()
        self.assertEqual(self.cat("VS;"), "VS000-000000,0000,stock;")
        # Strictly read-only: any parameter must return ?;
        self.assertEqual(self.cat("VS1;"), "?;")
        self.assertEqual(self.cat("VS0;"), "?;")
        # Stock CAT commands continue functioning normally alongside VS;
        self.assertEqual(self.cat("ID;"), "ID0650;")

    def test_menu_18_01_shows_build_code_while_dsp_stays_stock(self) -> None:
        self.assert_on_operating_screen()
        # Long-press [F] to open the Menu list (stock behavior, no key-bus needed)
        self.long_hold("F", hold_ms=1300, settle_ms=300)
        self.assertTrue(self.menu_state().open, self.format_screen_debug())

        # Step MULTI forward from 01-01 (0x00) to 18-01 MAIN (0x9c).
        self.turn_multi(MENU_INDEX_MAIN_VER, step_ms=35, settle_ms=250)
        for _ in range(10):
            delta = MENU_INDEX_MAIN_VER - self.menu_state().index
            if delta == 0:
                break
            self.turn_multi(delta, step_ms=35, settle_ms=150)
        self.assertEqual(
            self.menu_state().index, MENU_INDEX_MAIN_VER, self.format_screen_debug()
        )
        self.advance(200)

        row = self.ram(MAIN_MENU_CURSOR_ROW, 1)[0]
        self.assertIn(row, range(4))
        label, value = self._menu_row(row)
        self.assertIn("18-01", label)
        self.assertEqual(value, "000-000000     ")

        # Next item (18-02 DSP) must continue rendering its stock Vxx-xx version.
        self.turn_multi(1, settle_ms=180)
        self.assertEqual(
            self.menu_state().index, MENU_INDEX_DSP_VER, self.format_screen_debug()
        )
        dsp_row = self.ram(MAIN_MENU_CURSOR_ROW, 1)[0]
        dsp_label, dsp_value = self._menu_row(dsp_row)
        self.assertIn("18-02", dsp_label)
        self.assertTrue(
            dsp_value.startswith("V"),
            f"expected stock DSP version on 18-02, got {dsp_value!r}",
        )

    def test_version_info_0x71_screen_shows_extended_code(self) -> None:
        self.assert_on_operating_screen()
        # Trigger stock boot_key_mode_id=5 (0x71 Version Info screen) via stock ZZPE089105;
        self.sim.cat_write("ZZPE089105;")
        self.wait_until(
            lambda: self.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 1)[0] == 0x71,
            timeout_ms=3000,
            poll_ms=50,
            description="0x71 Version Info frame after ZZPE089105;",
        )

        line1 = self.ram(MAIN_VER_INFO_LINE1, 20).decode("ascii", "replace")
        line2 = self.ram(MAIN_VER_INFO_LINE2, 20).decode("ascii", "replace")
        line3 = self.ram(MAIN_VER_INFO_LINE3, 20).decode("ascii", "replace")

        self.assertEqual(line1, "MAIN:000-000000+0000")
        self.assertIn("DSP", line2)
        self.assertIn("LCD", line3)
        self.assertIn("V01-01", line3)
