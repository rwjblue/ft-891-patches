"""Dual-MCU RadioSim acceptance tests for patches/menu-bus."""

from __future__ import annotations

import tempfile
from pathlib import Path

from tools.acceptance import (
    UPSTREAM_RECOMMENDED,
    RadioTestCase,
    _apply_region_checked,
)
from tools.acceptance_contracts import ContractOverlaySpec
from tools.patchbuild import ROOT, binutils_dir, link_target, read_spec

PROBE = ROOT / "tests/acceptance/menu-probe/fixture.toml"
PANEL_MENU_ROWS_BASE = 0xFF2A8C
PANEL_MENU_ROW_STRIDE = 50
MAIN_MENU_SELECTED_INDEX = 0xFF8CD6
MAIN_MENU_CURSOR_ROW = 0xFF8CD7
MAIN_RADIO_MODE_FLAGS = 0xFF2023


def _read_panel_menu_row(
    case: RadioTestCase, row: int
) -> tuple[bytes, bytes, bytes, bytes]:
    raw = case.panel_ram(
        PANEL_MENU_ROWS_BASE + row * PANEL_MENU_ROW_STRIDE, PANEL_MENU_ROW_STRIDE
    )
    return raw[0:5], raw[5:15], raw[15:30], raw[35:45]


def _seed_menu_cursor(case: RadioTestCase, index: int, row: int = 3) -> None:
    fram = bytearray(case.sim.fram_bytes())
    fram[0x0156] = index
    fram[0x0157] = row
    case.sim.load_fram(bytes(fram))
    case.power_cycle()


class EmptyMenuBus(RadioTestCase):
    patches = ("menu-bus",)

    def test_empty_bus_matches_stock_and_rejects_ex19(self):
        def exercise():
            _seed_menu_cursor(self, 0x9C, 1)  # 18-01
            self.long_hold("F", hold_ms=1250)
            self.assert_in_menu(0x9C, editing=False)
            for _ in range(5):
                self.turn_multi(1)
            # Clamps at 18-03 (0x9e) when no consumers are registered.
            self.assert_in_menu(0x9E, editing=False)
            yield (
                self.lcd(),
                self.panel_ram(PANEL_MENU_ROWS_BASE, 4 * PANEL_MENU_ROW_STRIDE),
            )
            self.tap("F")
            self.assert_on_operating_screen()
            yield self.cat("EX1107;"), self.cat("EX1901;")
            self.assert_wdt_healthy()
            yield self.sim.fram_bytes(), self.sim.status().fram_write_count

        frames = list(exercise())
        self.assertEqual(frames[1][1], "?;")
        self.restore_baseline(self._session.boot_snapshot()[0])
        self.assertEqual(frames, list(exercise()))


class MenuBusProbe(RadioTestCase):
    patches = ("menu-bus",)
    menu_hold_ms = 1250
    # softkey-pages temporarily flashes its 1 s bank hint over the selected
    # row's 10-byte group header right after Menu open; unselected 19-xx rows
    # always retain "MODS      ".
    selected_group_headers = (b"MODS      ",)
    contract_overlays = (
        ContractOverlaySpec(
            name="menu-bus:probe",
            code_ranges=((0x52000, 0x521B8),),
            ram_ranges=((0xFF8FFC, 0xFF9000),),
            fram_ranges=((0x5BF0, 0x5BF4),),
        ),
    )

    @classmethod
    def stack_images(cls, session):
        main, panel = session.build_stack(cls.patches, cls.upstream_patches)
        image, written = bytearray(main), bytearray(len(main))
        spec = read_spec(PROBE)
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

    def open_menu_at(self, stock_index: int, row: int = 3) -> None:
        _seed_menu_cursor(self, stock_index, row)
        self.long_hold("F", hold_ms=self.menu_hold_ms)
        self.assert_in_menu(stock_index, editing=False)

    def test_scroll_render_edit_reset_commit_and_rollback_safe_cursor(self):
        self.open_menu_at(0x9E, row=3)  # Start on 18-03 LCD VERSION

        # Scroll CW through non-contiguous slots: 19-01 -> 19-03 -> 19-06 -> 19-08, then clamp
        expected = [
            (159, b"19-01", b"PROBE BOOL     ", b"OFF       "),
            (160, b"19-03", b"PROBE ENUM     ", b"UP-DN     "),
            (161, b"19-06", b"PROBE CB       ", b"<=1.5     "),
            (162, b"19-08", b"PROBE RO       ", b"42        "),
        ]
        for idx, num, title, val in expected:
            self.turn_multi(1)
            self.assertEqual(self.ram(MAIN_MENU_SELECTED_INDEX)[0], idx)
            row = self.ram(MAIN_MENU_CURSOR_ROW)[0]
            r_num, r_grp, r_title, r_val = _read_panel_menu_row(self, row)
            self.assertEqual(r_num, num)
            self.assertIn(r_grp, self.selected_group_headers)
            self.assertEqual(r_title, title)
            self.assertEqual(r_val, val)
        # Once 4 custom items fill the window, unselected rows still carry "MODS      ".
        self.assertEqual(_read_panel_menu_row(self, 0)[1], b"MODS      ")

        # Extra CW turn clamps cleanly at 162 (19-08)
        self.turn_multi(1)
        self.assertEqual(self.ram(MAIN_MENU_SELECTED_INDEX)[0], 162)

        # READ_ONLY item (19-08): MULTI edit + turn + CLAR leaves value 42 unchanged
        self.tap("MULTI")
        self.assertTrue(bool(self.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x04))
        self.turn_multi(1)
        self.tap("CLAR")
        _, _, _, ro_val = _read_panel_menu_row(self, self.ram(MAIN_MENU_CURSOR_ROW)[0])
        self.assertEqual(ro_val, b"42        ")
        self.tap("MULTI")
        self.assertFalse(bool(self.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x04))

        # Step back to 19-03 (idx 160), edit -> CW to HYBRID -> CLAR reset to UP-DN -> CW to HYBRID -> MULTI commit
        self.turn_multi(-1)  # 19-06
        self.turn_multi(-1)  # 19-03
        self.assertEqual(self.ram(MAIN_MENU_SELECTED_INDEX)[0], 160)
        self.tap("MULTI")
        self.assertTrue(bool(self.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x04))

        before_lcd = self.lcd()
        self.turn_multi(1)  # UP-DN (1) -> HYBRID (2)
        self.assert_lcd_changed(before_lcd)
        row = self.ram(MAIN_MENU_CURSOR_ROW)[0]
        self.assertEqual(_read_panel_menu_row(self, row)[3], b"HYBRID    ")

        self.tap("CLAR")  # Reset to default (1 = UP-DN)
        self.assertEqual(_read_panel_menu_row(self, row)[3], b"UP-DN     ")

        self.turn_multi(1)  # Back to HYBRID (2)
        self.tap("MULTI")  # Commit to FRAM + clear edit bit 2
        flags = self.ram(MAIN_RADIO_MODE_FLAGS)[0]
        self.assertFalse(bool(flags & 0x04))
        # Custom edit must NOT set stock's sticky bit 1 (0x02) dirty flag
        self.assertFalse(bool(flags & 0x02))

        # Exit Menu with [F] while on 19-03: FRAM 0x0156 must clamp <= 0x9e (rollback safety)
        self.tap("F")
        self.assert_on_operating_screen()
        fram = self.sim.fram_bytes()
        self.assertLessEqual(fram[0x0156], 0x9E)
        self.assertEqual(fram[0x5BF0:0x5BF4], bytes([0x4D, 0x00, 0x02, 0x00]))

        # Power cycle and confirm persisted HYBRID value via CAT EX1903;
        self.power_cycle()
        self.assertEqual(self.cat("EX1903;"), "EX19032;")
        self.assert_wdt_healthy()

    def test_cat_ex19_read_write_errors_and_live_menu_refresh(self):
        # Initial reads across populated, uninstalled, and out-of-range slots
        self.assertEqual(self.cat("EX1901;"), "EX19010;")
        self.assertEqual(self.cat("EX1903;"), "EX19031;")
        self.assertEqual(self.cat("EX1906;"), "EX19060;")
        self.assertEqual(self.cat("EX1908;"), "EX1908042;")
        self.assertEqual(self.cat("EX1902;"), "?;")  # uninstalled slot 1
        self.assertEqual(self.cat("EX1900;"), "?;")
        self.assertEqual(self.cat("EX1997;"), "?;")

        # Reject invalid writes (out of range, wrong width, READ_ONLY)
        self.assertEqual(self.cat("EX19012;"), "?;")
        self.assertEqual(self.cat("EX190302;"), "?;")
        self.assertEqual(self.cat("EX1908050;"), "?;")
        self.assertEqual(self.cat("EX1908;"), "EX1908042;")

        # Stock EX passes through untouched
        self.assertTrue(self.cat("EX1107;").startswith("EX1107"))

        # Valid CAT writes persist immediately across power cycle
        self.assertEqual(self.cat("EX19011;"), "")
        self.assertEqual(self.cat("EX19063;"), "")
        self.assertEqual(self.cat("EX1901;"), "EX19011;")
        self.assertEqual(self.cat("EX1906;"), "EX19063;")
        self.power_cycle()
        self.assertEqual(self.cat("EX1901;"), "EX19011;")
        self.assertEqual(self.cat("EX1906;"), "EX19063;")

        # Live LCD Menu screen refreshes when CAT EX19010; arrives while Menu is open
        self.open_menu_at(0x9E, row=3)
        self.turn_multi(1)  # 19-01 (currently ON)
        row = self.ram(MAIN_MENU_CURSOR_ROW)[0]
        self.assertEqual(_read_panel_menu_row(self, row)[3], b"ON        ")
        self.assertEqual(self.cat("EX19010;", wait_ms=250), "")
        self.assertEqual(_read_panel_menu_row(self, row)[3], b"OFF       ")
        self.assert_wdt_healthy()


class StackedMenuBusProbe(MenuBusProbe):
    patches = (
        "key-bus",
        "display-bus",
        "lifecycle-bus",
        "function-pages",
        "softkey-pages",
        "menu-favorites",
        "shift-multi",
        "build-version",
        "mode-select",
        "eco-dim",
        "menu-bus",
    )
    upstream_patches = UPSTREAM_RECOMMENDED
    menu_hold_ms = 2250  # key-bus extends [F] Menu hold to 2.0 s
    selected_group_headers = (b"MODS      ", b"SSB: A B C")

    def test_build_version_1801_and_menu_mods_coexist_with_19xx(self):
        # Open at 18-03 (row 3) -> turn CW once -> 4-row screen shows 18-01, 18-02, 18-03, 19-01
        self.open_menu_at(0x9E, row=3)
        self.turn_multi(1)
        self.assertEqual(self.ram(MAIN_MENU_SELECTED_INDEX)[0], 159)
        self.assertEqual(self.ram(MAIN_MENU_CURSOR_ROW)[0], 3)

        # Row 0 is 18-01 MAIN: build-version's live 0x0253a2 hook must still populate its code
        num0, _, _, val0 = _read_panel_menu_row(self, 0)
        self.assertEqual(num0, b"18-01")
        # Stock 18-01 starts with "V01-10"; build-version replaces with 10-char DDD-MMMMMM
        self.assertNotEqual(val0[:6], b"V01-10")
        self.assertEqual(val0[3:4], b"-")

        # Row 3 is 19-01
        num3, _, title3, _ = _read_panel_menu_row(self, 3)
        self.assertEqual(num3, b"19-01")
        self.assertEqual(title3, b"PROBE BOOL     ")

        # Holding A/B/C on 19-01 must not corrupt menu-favorites FRAM (0x5800..0x5804)
        fav_before = self.sim.fram_bytes()[0x5800:0x5804]
        self.long_hold("A", hold_ms=1100)
        self.assertEqual(self.sim.fram_bytes()[0x5800:0x5804], fav_before)

        # Edit 19-01, commit, exit Menu, and verify MODE SELECT (long hold BAND) still opens cleanly
        self.tap("MULTI")
        self.turn_multi(1)
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()

        self.long_hold("BAND", hold_ms=1200)
        self.assertTrue(bool(self.ram(0xFF2031)[0] & 0x20))  # MODE SELECT open
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()
