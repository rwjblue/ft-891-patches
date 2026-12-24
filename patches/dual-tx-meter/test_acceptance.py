"""Acceptance tests for patches/dual-tx-meter on the full dual-MCU simulator."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

# Page 4 LCD strip where dual-tx-meter draws badge (x=21..39) + framed bar (x=41..138).
PAGE4_METER_REGION = (20, 32, 120, 8)

FRAM_DTM_ADDR = 0x5B7E
DTM_FRAM_MAGIC = 0xAB
PANEL_MENU_ROWS_BASE = 0xFF2A8C
PANEL_MENU_ROW_STRIDE = 50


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


class DualTxMeterAcceptanceTests(RadioTestCase):
    patches = ("menu-bus", "dual-tx-meter")

    def test_rx_keeps_wire_bytes_zero_and_page4_stock(self) -> None:
        self.assert_on_operating_screen()
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)

    def test_tx_pairs_swr_below_po_and_restores_cleanly_on_rx(self) -> None:
        self.assert_on_operating_screen()
        self.cat("FA014200000;")
        rx_lcd = self.lcd()

        # Inject forward + reflected power so both PO and SWR meters read non-zero.
        self.set_meters(fwd_power=0xC0, rev_power=0x10, alc=0x70, id_current=0x60)
        self.ptt(True, settle_ms=350)

        # Stock default TX meter is PO -> dual-tx-meter pairs SWR on Page 4 across MAIN -> PANEL.
        self.assertTrue(self.sim.status().tx_led)
        self.assert_dual_tx_meter("SWR", min_bar=50)
        self.assert_lcd_changed(rx_lcd, region=PAGE4_METER_REGION, min_diff_pixels=20)

        # Returning to RX clears the wire bytes immediately and restores Page 4.
        self.ptt(False, settle_ms=350)
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)

    def test_secondary_swr_bar_tracks_reflected_power_adc(self) -> None:
        self.cat("FA014200000;")
        self.set_meters(fwd_power=0xC0, rev_power=0x04)
        self.ptt(True, settle_ms=350)
        low_swr = self.dual_tx_meter()
        self.assertEqual(low_swr.main_secondary_name, "SWR")
        self.assertEqual(low_swr.panel_secondary_name, "SWR")

        self.set_meters(fwd_power=0xC0, rev_power=0x10, settle_ms=350)
        mid_swr = self.dual_tx_meter()
        self.assertEqual(mid_swr.main_secondary_name, "SWR")
        self.assertEqual(mid_swr.panel_secondary_name, "SWR")
        self.assertGreater(mid_swr.panel_secondary_bar, low_swr.panel_secondary_bar)

        self.set_meters(fwd_power=0xC0, rev_power=0x20, settle_ms=350)
        high_swr = self.dual_tx_meter()
        self.assertGreater(high_swr.panel_secondary_bar, mid_swr.panel_secondary_bar)

        self.ptt(False, settle_ms=250)

    def test_menu_19_14_ui_cat_erased_fram_and_persistence(self) -> None:
        # Erased FRAM defaults to AUTO (0) without touching FRAM on read.
        self.assert_fram(FRAM_DTM_ADDR, b"\xff\xff")
        self.assert_cat("EX1914;", "EX19140;")
        self.assert_fram(FRAM_DTM_ADDR, b"\xff\xff")

        # Out-of-range CAT write is rejected cleanly.
        self.assert_cat("EX19146;", "?;")
        self.assert_cat("EX1914;", "EX19140;")

        # Navigate Menu 18-03 -> 19-14 DUAL TX MTR, step to ALC (2), commit, verify FRAM.
        _seed_menu_cursor(self, 0x9E, 3)  # 18-03
        self.long_hold("F", hold_ms=1250)
        self.assert_in_menu(0x9E, editing=False)
        self.turn_multi(1)  # 19-14 (only installed 19-xx item -> live index 159)
        self.assert_in_menu(159, editing=False)
        num, grp, title, val = _read_panel_menu_row(self, 3)
        self.assertEqual(num, b"19-14")
        self.assertEqual(grp.strip(), b"MODS")
        self.assertEqual(title.strip(), b"DUAL TX MTR")
        self.assertEqual(val.strip(), b"AUTO")

        self.tap("MULTI")
        self.assert_in_menu(159, editing=True)
        self.turn_multi(2)  # AUTO -> PO -> ALC
        _, _, _, val = _read_panel_menu_row(self, 3)
        self.assertEqual(val.strip(), b"ALC")
        self.tap("MULTI")  # commit
        self.assert_in_menu(159, editing=False)
        self.assert_fram(FRAM_DTM_ADDR, bytes([DTM_FRAM_MAGIC, 2]))
        self.assert_cat("EX1914;", "EX19142;")

        # Exit menu, power cycle, and confirm persistence across reboot.
        self.tap("F")
        self.assert_on_operating_screen()
        self.power_cycle()
        self.assert_cat("EX1914;", "EX19142;")

        # Verify [CLAR] inside Menu 19-14 edit mode resets to default AUTO (0).
        _seed_menu_cursor(self, 0x9E, 3)
        self.long_hold("F", hold_ms=1250)
        self.turn_multi(1)
        self.tap("MULTI")
        self.tap("CLAR")
        _, _, _, val = _read_panel_menu_row(self, 3)
        self.assertEqual(val.strip(), b"AUTO")
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_cat("EX1914;", "EX19140;")
        self.assert_fram(FRAM_DTM_ADDR, bytes([DTM_FRAM_MAGIC, 0]))
        self.assert_wdt_healthy()

    def test_all_secondary_meter_choices_on_live_tx_including_swr_plus_alc(
        self,
    ) -> None:
        # USB mode with Speech Processor ON so COMP meter is live alongside PO/ALC/SWR/ID.
        for cmd in ("FA014200000;", "MD02;", "PR01;", "PL050;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        # Set primary TX meter to SWR (MS3;) — the exact #293 station setup (SWR + ALC).
        self.assert_cat("MS3;", "")
        self.set_meters(
            fwd_power=0xC0,
            rev_power=0x18,
            alc=0x78,
            tx_comp=20,
            id_current=0x68,
            settle_ms=250,
        )

        # Exercise every Menu 19-14 setting on live TX with SWR as primary:
        #   0=AUTO -> PO, 1=PO, 2=ALC (SWR+ALC!), 3=SWR (same-as-primary), 4=COMP, 5=ID
        cases = (
            (0, "PO"),
            (1, "PO"),
            (2, "ALC"),
            (3, "SWR"),
            (4, "COMP"),
            (5, "ID"),
        )
        for cfg_val, expected_sec in cases:
            with self.subTest(ex1914=cfg_val, secondary=expected_sec):
                self.assert_cat(f"EX1914{cfg_val};", "")
                self.assert_cat("EX1914;", f"EX1914{cfg_val};")
                rx_lcd = self.lcd()
                self.ptt(True, settle_ms=450)
                try:
                    self.assertTrue(self.sim.status().tx_led)
                    self.wait_until(
                        lambda want=expected_sec: (
                            self.dual_tx_meter().main_secondary_name == want
                            and self.dual_tx_meter().panel_secondary_name == want
                            and self.dual_tx_meter().panel_secondary_bar >= 1
                        ),
                        timeout_ms=1000,
                        poll_ms=37,
                        description=f"EX1914={cfg_val} PANEL secondary {expected_sec}",
                    )
                    # Primary stays SWR (scale 2) throughout.
                    self.assertEqual(self.dual_tx_meter().primary_mode_byte & 0x07, 2)
                    self.assert_lcd_changed(
                        rx_lcd, region=PAGE4_METER_REGION, min_diff_pixels=20
                    )
                finally:
                    self.ptt(False, settle_ms=450)
                self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)
                self.assertEqual(
                    self.lcd()[4 * 160 + 20 : 4 * 160 + 140],
                    rx_lcd[4 * 160 + 20 : 4 * 160 + 140],
                )

        # Verify SWR + ALC persists across power cycle and works immediately on TX.
        self.assert_cat("EX19142;", "")
        self.power_cycle()
        self.assert_cat("EX1914;", "EX19142;")
        self.assert_cat("FA014200000;", "")
        self.assert_cat("MS3;", "")
        self.set_meters(fwd_power=0xC0, rev_power=0x18, alc=0x78, settle_ms=200)
        self.ptt(True, settle_ms=400)
        self.assert_dual_tx_meter("ALC", min_bar=1)
        self.ptt(False, settle_ms=350)
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)
        self.assert_wdt_healthy()


class DualTxMeterHotkeyTests(RadioTestCase):
    """Verify Menu 19-14 binds cleanly to A/B/C, F+A/B/C, and F+MULTI hotkeys (#290/#293)."""

    patches = (
        "key-bus",
        "display-bus",
        "menu-bus",
        "dual-tx-meter",
        "menu-favorites",
        "softkey-pages",
        "shift-multi",
    )

    def test_bind_and_live_adjust_across_all_hotkey_surfaces(self) -> None:
        self.assert_on_operating_screen()
        self.assert_cat("FA014200000;MD02;", "")
        self.assert_cat("EX1914;", "EX19140;")

        # 1. Plain [A] via softkey-pages (MODEKEYS): query, bind, tap -> live edit -> step -> commit
        self.assert_cat(
            "FK01Q,MODEKEYS,SSBA,MENU:1914;", "FK01Q,MODEKEYS,SSBA,MENU:1914,Y;"
        )
        self.assert_cat(
            "FK01W,MODEKEYS,SSBA,MENU:1914;", "FK01V,MODEKEYS,SSBA,MENU:1914;"
        )
        self.tap("A")
        self.assert_toast("DUAL TX MTR", board="panel")
        self.turn_multi(1)  # AUTO (0) -> PO (1)
        self.assert_cat("EX1914;", "EX19141;")
        self.tap("MULTI")
        self.assert_no_toast(board="panel")

        # 2. Shift [F]+[B] via menu-favorites (FAV): bind, recall -> live edit -> step -> ALC (2)
        self.assert_cat("FK01Q,FAV,B,MENU:1914;", "FK01Q,FAV,B,MENU:1914,Y;")
        self.assert_cat("FK01W,FAV,B,MENU:1914;", "FK01V,FAV,B,MENU:1914;")
        self.chord("F", "B")
        self.assert_toast("DUAL TX MTR", board="panel")
        self.turn_multi(1)  # PO (1) -> ALC (2)
        self.assert_cat("EX1914;", "EX19142;")
        self.tap("MULTI")
        self.assert_no_toast(board="panel")

        # 3. Shift [F]+MULTI via shift-multi: bind, preview "MLT:DUAL TX MTR", F+turn live-steps -> SWR (3)
        self.assert_cat(
            "FK01Q,MULTI,SHIFT,MENU:1914;", "FK01Q,MULTI,SHIFT,MENU:1914,Y;"
        )
        self.assert_cat("FK01W,MULTI,SHIFT,MENU:1914;", "FK01V,MULTI,SHIFT,MENU:1914;")
        with self.hold("F", hold_ms=550):
            self.assert_sub_line("MLT:DUAL TX MTR", board="panel")
            self.turn_multi(1)  # ALC (2) -> SWR (3)
            self.assert_toast("DUAL TX MTR", board="panel")
        self.assert_no_toast(board="panel")
        self.assert_cat("EX1914;", "EX19143;")

        # Verify persisted SWR (3) survives reboot and drives live TX secondary meter.
        self.power_cycle()
        self.assert_cat("EX1914;", "EX19143;")
        self.assert_cat("FA014200000;MS1;", "")  # Primary ALC, explicit secondary SWR
        self.set_meters(fwd_power=0xC0, rev_power=0x18, alc=0x78, settle_ms=200)
        self.ptt(True, settle_ms=400)
        self.assert_dual_tx_meter("SWR", min_bar=1)
        self.ptt(False, settle_ms=350)
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)
        self.assert_wdt_healthy()
