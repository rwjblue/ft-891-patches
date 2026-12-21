"""Dual-MCU acceptance tests for patches/clar-xit."""

from tools.acceptance import RadioTestCase

MENU_CLAR_SELECT_RAM = 0xFF8D80
MENU_CLAR_SELECT_FRAM = 0x0200  # 0x01E6 + (0xFF8D80 - 0xFF8D66)
CLAR_XIT_STATE_RAM = 0xFF8F4E
DDS_1ST_LO_LAST = 0xFF2340


class ClarXitTests(RadioTestCase):
    patches = ("key-bus", "clar-xit")

    def _set_offset(self, hz: int) -> None:
        self.cat("RC;")
        if hz > 0:
            self.cat(f"RU{hz:04d};")
        elif hz < 0:
            self.cat(f"RD{-hz:04d};")
        self.advance(120)

    def _assert_saved_0518(self, expected: int) -> None:
        self.assert_cat("EX0518;", f"EX0518{expected};")
        self.assertEqual(self.ram(MENU_CLAR_SELECT_RAM)[0] & 0x03, expected)
        self.assertEqual(self.fram(MENU_CLAR_SELECT_FRAM)[0] & 0x03, expected)

    def _assert_clar_line(self, mode: str, offset: str) -> None:
        # Stock formats 14 ASCII chars ("CLAR RX  +0250") + 1 custom PANEL Hz glyph.
        expected = f"CLAR {mode:<3} {offset}"
        self.assertEqual(len(expected), 14)
        actual = self.sub_line(board="panel")
        self.assertIsNotNone(actual, self.format_screen_debug())
        assert actual is not None
        self.assertEqual(actual[:14], expected, self.format_screen_debug())

    def test_off_short_and_long_press_preserves_offset_and_saved_0518(self) -> None:
        self._assert_saved_0518(0)
        self._set_offset(250)
        lo_off = self.ram(DDS_1ST_LO_LAST, 4)

        # OFF -> short press -> ON in saved RX, offset preserved, RX LO shifted.
        self.tap("CLAR")
        self._assert_clar_line("RX", "+0250")
        self._assert_saved_0518(0)
        lo_rx = self.ram(DDS_1ST_LO_LAST, 4)
        self.assertNotEqual(lo_rx, lo_off)

        # ON -> short press -> OFF, offset preserved, RX LO back to carrier.
        self.tap("CLAR")
        self.assert_sub_line(None)
        self.assertEqual(self.ram(DDS_1ST_LO_LAST, 4), lo_off)

        # OFF -> long press (1 s) -> ON directly in temporary TX (XIT),
        # saved 05-18 stays RX (0), offset preserved, RX LO unshifted, TX LO shifted.
        self.long_hold("CLAR")
        self._assert_clar_line("TX", "+0250")
        self._assert_saved_0518(0)
        self.assertEqual(self.ram(DDS_1ST_LO_LAST, 4), lo_off)

        self.ptt(True)
        lo_tx_xit = self.ram(DDS_1ST_LO_LAST, 4)
        self.ptt(False)

        # Compare TX LO with XIT vs TX LO with Clarifier OFF.
        self.tap("CLAR")
        self.assert_sub_line(None)
        self._assert_saved_0518(0)
        self.assertEqual(self.ram(CLAR_XIT_STATE_RAM)[0] & 0x80, 0)

        self.ptt(True)
        lo_tx_off = self.ram(DDS_1ST_LO_LAST, 4)
        self.ptt(False)
        self.assertNotEqual(lo_tx_xit, lo_tx_off)

        # Next short press turns ON in saved RX with the same +0250 offset.
        self.tap("CLAR")
        self._assert_clar_line("RX", "+0250")
        self.assert_wdt_healthy()

    def test_on_long_press_toggles_rx_and_tx_and_preserves_zeroing(self) -> None:
        self._set_offset(500)
        lo_carrier = self.ram(DDS_1ST_LO_LAST, 4)

        self.tap("CLAR")
        self._assert_clar_line("RX", "+0500")
        lo_rit = self.ram(DDS_1ST_LO_LAST, 4)
        self.assertNotEqual(lo_rit, lo_carrier)

        # ON (RX) -> long press -> TX while keeping Clarifier ON & offset intact,
        # and immediately removing RX offset from synth.
        self.long_hold("CLAR")
        self._assert_clar_line("TX", "+0500")
        self._assert_saved_0518(0)
        self.assertEqual(self.ram(DDS_1ST_LO_LAST, 4), lo_carrier)

        # ON (TX) -> long press -> RX while keeping Clarifier ON & offset intact,
        # and immediately re-applying RX offset to synth.
        self.long_hold("CLAR")
        self._assert_clar_line("RX", "+0500")
        self.assertEqual(self.ram(CLAR_XIT_STATE_RAM)[0] & 0x80, 0)
        self.assertEqual(self.ram(DDS_1ST_LO_LAST, 4), lo_rit)

        # Stock MULTI long-hold still clears offset to 0 Hz when CLAR is focused.
        self.long_hold("MULTI")
        self._assert_clar_line("RX", " 0000")

        # Stock CAT RC; still clears offset to 0 Hz in XIT mode too.
        self.long_hold("CLAR")
        self._set_offset(-300)
        self._assert_clar_line("TX", "-0300")
        self.cat("RC;")
        self.advance(120)
        self._assert_clar_line("TX", " 0000")
        self.assert_wdt_healthy()

    def test_power_cycle_and_menu_save_never_persist_temp_xit(self) -> None:
        self._assert_saved_0518(0)
        self._set_offset(150)

        self.long_hold("CLAR")
        self._assert_clar_line("TX", "+0150")

        # Trigger a stock menu FRAM save (200-byte menu block) while temp XIT is active.
        self.cat("EX05011;")
        self.advance(120)
        self._assert_saved_0518(0)
        self._assert_clar_line("TX", "+0150")

        # Power cycle must never leave XIT unexpectedly armed.
        self.power_cycle()
        self._assert_saved_0518(0)
        self.assertEqual(self.ram(CLAR_XIT_STATE_RAM)[0], 0)
        self._assert_clar_line("RX", " 0000")
        self.assert_wdt_healthy()

    def test_saved_tx_and_trx_menu_0518_modes(self) -> None:
        # Saved Menu 05-18 = TX (1)
        self.cat("EX05181;")
        self.advance(120)
        self._assert_saved_0518(1)
        self._set_offset(100)

        self.long_hold("CLAR")
        self._assert_clar_line("TX", "+0100")
        self.long_hold("CLAR")
        self._assert_clar_line("RX", "+0100")
        self._assert_saved_0518(1)
        self.tap("CLAR")
        self.assert_sub_line(None)
        self.tap("CLAR")
        self._assert_clar_line("TX", "+0100")
        self.tap("CLAR")

        # Saved Menu 05-18 = TRX (2)
        self.cat("EX05182;")
        self.advance(120)
        self._assert_saved_0518(2)

        self.tap("CLAR")
        self._assert_clar_line("TRX", "+0100")
        self.long_hold("CLAR")
        self._assert_clar_line("TX", "+0100")
        self.long_hold("CLAR")
        self._assert_clar_line("RX", "+0100")
        self._assert_saved_0518(2)
        self.tap("CLAR")
        self.assert_sub_line(None)
        self.tap("CLAR")
        self._assert_clar_line("TRX", "+0100")
        self.assert_wdt_healthy()

    def test_popups_menus_tx_block_and_external_off_autoclear(self) -> None:
        # F-LIST popup: pressing [CLAR] dismisses F-LIST immediately without toggling Clarifier.
        self.tap("F")
        self.assert_in_flist()
        self.tap("CLAR")
        self.assert_on_operating_screen()
        self.assert_sub_line(None)

        # Long-press [CLAR] focuses CLAR so turning MULTI immediately adjusts XIT offset.
        self.long_hold("CLAR")
        self._assert_clar_line("TX", " 0000")
        self.turn_multi(3)
        actual = self.sub_line(board="panel")
        self.assertIsNotNone(actual, self.format_screen_debug())
        assert actual is not None
        self.assertTrue(actual.startswith("CLAR TX  +"), self.format_screen_debug())
        self.cat("RC;")
        self.advance(120)

        # External Clarifier OFF via CAT CF000; auto-clears temporary XIT override.
        self._assert_clar_line("TX", " 0000")
        self.cat("CF000;")
        self.advance(160)
        self.assert_sub_line(None)
        self.assertEqual(self.ram(CLAR_XIT_STATE_RAM)[0] & 0x80, 0)
        self.cat("CF010;")
        self.advance(160)
        self._assert_clar_line("RX", " 0000")

        # TX blocks both short-press and long-hold [CLAR] changes.
        self.ptt(True)
        self.tap("CLAR")
        self.long_hold("CLAR")
        self.ptt(False)
        self._assert_clar_line("RX", " 0000")
        self.assert_wdt_healthy()


class ClarXitStackingTests(RadioTestCase):
    patches = ("key-bus", "softkey-pages", "menu-bus", "band-filters", "clar-xit")

    def test_stacks_with_softkey_pages_and_band_filters(self) -> None:
        # [F]+[CLAR] still toggles softkey-pages P1/P2 without activating Clarifier.
        self.chord("F", "CLAR")
        self.assert_on_operating_screen()
        self.assert_sub_line(None)

        # Long-press [CLAR] still activates temporary XIT cleanly.
        self.long_hold("CLAR")
        actual = self.sub_line(board="panel")
        self.assertIsNotNone(actual, self.format_screen_debug())
        assert actual is not None
        self.assertEqual(actual[:14], "CLAR TX   0000", self.format_screen_debug())

        # Long-press toggles to RX; short-press turns OFF.
        self.long_hold("CLAR")
        actual = self.sub_line(board="panel")
        self.assertIsNotNone(actual, self.format_screen_debug())
        assert actual is not None
        self.assertEqual(actual[:14], "CLAR RX   0000", self.format_screen_debug())
        self.tap("CLAR")
        self.assert_sub_line(None)
        self.assert_wdt_healthy()


class ClarXitUs60mTests(RadioTestCase):
    patches = ("key-bus", "display-bus", "badge-bus", "us-60m-vfo", "clar-xit")

    def _phdr(self) -> int:
        return int(self.sim.main_io_shadow(0xFFFBA4))

    def _band_ok(self) -> bool:
        return bool(self.ram(0xFF2017, 1)[0] & 0x20)

    def test_us_60m_tx_guard_blocks_temporary_xit(self) -> None:
        # USB at 5,351.5 kHz lower edge with saved 05-18=RX and -1000 Hz offset:
        # RIT (RX Clarifier) keeps TX on 5,351.5 kHz so 60 m TX is allowed;
        # temporary XIT shifts TX below 5,351.5 kHz so us-60m-vfo must inhibit TX.
        self.cat("MD02;FA005351500;EX05180;RC;RD1000;", wait_ms=120)
        self.tap("CLAR")
        actual = self.sub_line(board="panel")
        self.assertIsNotNone(actual, self.format_screen_debug())
        assert actual is not None
        self.assertEqual(actual[:14], "CLAR RX  -1000", self.format_screen_debug())
        self.assertIn(b"\xc060M\xe09W ", self.operating_payload(board="panel")[56:100])

        self.ptt(True, settle_ms=160)
        try:
            self.assertTrue(self._band_ok(), "RIT should still allow 60 m TX")
            self.assertTrue(self._phdr() & 0x04, "RIT should assert RF gate (PH2)")
        finally:
            self.ptt(False, settle_ms=160)

        # Toggle to temporary XIT via 1 s [CLAR] long-press -> must inhibit TX & drop 60M badge.
        self.long_hold("CLAR")
        actual = self.sub_line(board="panel")
        self.assertIsNotNone(actual, self.format_screen_debug())
        assert actual is not None
        self.assertEqual(actual[:14], "CLAR TX  -1000", self.format_screen_debug())
        self.assertNotIn(b"60M", self.operating_payload(board="panel")[56:100])

        self.ptt(True, settle_ms=0)
        try:
            for _ in range(40):
                self.advance(5)
                self.assertEqual(
                    self._phdr() & 0x06,
                    0,
                    "Temporary XIT must NOT assert PA/RF gate under us-60m-vfo",
                )
            self.assertFalse(
                self._band_ok(),
                "Temporary XIT must keep band_ok clear under us-60m-vfo",
            )
        finally:
            self.ptt(False, settle_ms=160)

        # Toggling back to RX Clarifier restores 60 m TX eligibility.
        self.long_hold("CLAR")
        self.assertIn(b"\xc060M\xe09W ", self.operating_payload(board="panel")[56:100])
        self.ptt(True, settle_ms=160)
        try:
            self.assertTrue(self._band_ok(), "Returning to RIT should restore 60 m TX")
            self.assertTrue(
                self._phdr() & 0x04, "Returning to RIT should assert RF gate"
            )
        finally:
            self.ptt(False, settle_ms=160)
        self.assert_wdt_healthy()
