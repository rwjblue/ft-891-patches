"""Real-firmware dual-MCU acceptance tests for patches/dynamic-power (TOOL:PWR)."""

from __future__ import annotations

from tools.acceptance import OP_OFF_TOAST_CENTER, RadioTestCase

FRAM_FAV_BASE = 0x5800
FRAM_SM_BASE = 0x5804
FRAM_SKP_OVERRIDES = 0x5BB4
POWER_REGS = 0xFF8DCC  # 16-01..16-06 live watt bytes (6 B)

BUCKETS = (
    # (freq_cat, mode_cat, menu_id, title, slot_idx)
    ("FA014200000;", "MD02;", "16-01", "HF SSB PWR", 0),
    ("FA007150000;", "MD05;", "16-02", "HF AM PWR", 1),
    ("FA014060000;", "MD03;", "16-03", "HF PWR", 2),
    ("FA014074000;", "MD0C;", "16-03", "HF PWR", 2),
    ("FA050125000;", "MD02;", "16-04", "50M SSB PWR", 3),
    ("FA050400000;", "MD05;", "16-05", "50M AM PWR", 4),
    ("FA050090000;", "MD03;", "16-06", "50M PWR", 5),
    ("FA052525000;", "MD04;", "16-06", "50M PWR", 5),
)


class DynamicPowerFullStackTests(RadioTestCase):
    patches = (
        "key-bus",
        "lifecycle-bus",
        "display-bus",
        "function-pages",
        "menu-favorites",
        "softkey-pages",
        "shift-multi",
        "dynamic-power",
    )

    def _set_band_mode(self, freq_cmd: str, mode_cmd: str) -> None:
        self.assertEqual(self.cat(freq_cmd, wait_ms=150), "", freq_cmd)
        self.assertEqual(self.cat(mode_cmd, wait_ms=150), "", mode_cmd)

    def _assert_live_power(self, title: str, watts: int) -> None:
        self.assert_on_operating_screen()
        self.assert_toast(title, board="panel")
        pos = OP_OFF_TOAST_CENTER
        payload = self.operating_payload(board="panel")
        self.assertEqual(
            payload[pos : pos + 28], f"{title:14}{str(watts) + 'W':14}".encode()
        )

    def test_mods_pwr_plain_key_and_fav_resolve_all_six_buckets_and_split(self):
        # 1. Open MODS -> PWR and bind to plain SSB A (hold A), FAV B (F+B), and Shift MULTI (F+MULTI).
        self.highlight_mod(b"PWR  ")
        self.hold_key_in_mods("A")
        self.assert_fram(FRAM_SKP_OVERRIDES, bytes([ord("M"), 0, 0xA5, 0xA5 ^ 0xFF]))

        self.chord("F", "B", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_FAV_BASE, bytes([ord("F"), 0x0C, 0xA5, 0x62]))

        self.highlight_mod(b"PWR  ")
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_SM_BASE, bytes([ord("S"), 0xCA, 0xA5]))

        # Verify plain A shows "PWR" and Shift B shows inverted "PWR".
        self.assert_softkey(0, "PWR", board="panel")
        with self.hold("F"):
            self.assert_softkeys(
                "KEY", "PWR", "BFO", "PG2", inverted=(True,) * 4, board="panel"
            )
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

        # 2. Walk every band/mode bucket and verify plain key, FAV, and Shift MULTI resolve & edit it.
        expected = bytearray(self.ram(POWER_REGS, 6))
        for freq_cmd, mode_cmd, _, title, slot in BUCKETS:
            with self.subTest(title=title, mode=mode_cmd):
                self._set_band_mode(freq_cmd, mode_cmd)
                # Shift preview shows exact resolved bucket untruncated
                with self.hold("F"):
                    self.assert_sub_line(f"MLT:{title}", board="panel")
                # FAV F+B opens live overlay for resolved bucket
                self.chord("F", "B")
                self._assert_live_power(title, expected[slot])
                self.turn_multi(-1)
                expected[slot] -= 1
                self._assert_live_power(title, expected[slot])
                self.assert_ram(POWER_REGS, bytes(expected))
                self.tap("MULTI")

        # 3. Verify MODS -> PWR direct select & plain P1 A shortcut on 50 MHz CW (16-06).
        self._set_band_mode("FA050090000;", "MD03;")
        self.highlight_mod(b"PWR  ")
        self.tap("MULTI")
        self._assert_live_power("50M PWR", expected[5])
        self.turn_multi(-1)
        expected[5] -= 1
        self._assert_live_power("50M PWR", expected[5])
        self.tap("F")

        # 4. Cross-band / cross-mode Split: VFO-A RX 40m CW, VFO-B TX 6m SSB -> edits 16-04 (50M SSB PWR)!
        self._set_band_mode("FA007030000;", "MD03;")
        self.assertEqual(self.cat("FB050125000;", wait_ms=150), "")
        self.assertEqual(self.cat("ST1;", wait_ms=150), "")
        # Ensure VFO-B is USB by swapping, setting MD02, swapping back.
        self.assertEqual(self.cat("SV;", wait_ms=150), "")
        self.assertEqual(self.cat("MD02;", wait_ms=150), "")
        self.assertEqual(self.cat("SV;", wait_ms=150), "")
        # Confirm Split is active with RX=40m CW and TX=6m USB
        self.assertEqual(self.cat("ST;"), "ST1;")
        self.assertEqual(self.cat("MD0;"), "MD03;")
        # Invoke FAV F+B: MUST target TX VFO bucket (50M SSB PWR, slot 3), leaving HF CW (slot 2) untouched!
        with self.hold("F"):
            self.assert_sub_line("MLT:50M SSB PWR", board="panel")
        self.chord("F", "B")
        self._assert_live_power("50M SSB PWR", expected[3])
        self.turn_multi(-1)
        expected[3] -= 1
        self._assert_live_power("50M SSB PWR", expected[3])
        self.assert_ram(POWER_REGS, bytes(expected))
        self.tap("MULTI")
        self.assertEqual(self.cat("ST0;", wait_ms=150), "")

        # 5. CAT FK v1 round-trip across FAV, MULTI,SHIFT, MODEKEYS, and PAGES.
        for dest in ("FAV,A", "MULTI,SHIFT", "MODEKEYS,SSBA", "PAGES,P2A"):
            self.assert_cat(f"FK01Q,{dest},TOOL:PWR;", f"FK01Q,{dest},TOOL:PWR,Y;")
            self.assert_cat(f"FK01W,{dest},TOOL:PWR;", f"FK01V,{dest},TOOL:PWR;")
            self.assert_cat(f"FK01R,{dest};", f"FK01V,{dest},TOOL:PWR;")
        self.assert_cat("FK01A,FAV,A,000;", "FK01A,FAV,A,000,TOOL:PWR,Y,001;")
        self.assert_cat("FK01A,FAV,A,001;", "FK01A,FAV,A,001,END;")
        self.assert_cat("FK01A,FAV,A,002;", "FK01E,CURSOR;")
        self.assert_cat(
            "FK01A,MULTI,SHIFT,000;", "FK01A,MULTI,SHIFT,000,TOOL:PWR,Y,001;"
        )
        self.assert_cat("FK01A,MULTI,SHIFT,001;", "FK01A,MULTI,SHIFT,001,END;")
        self.assert_cat("FK01A,MULTI,SHIFT,002;", "FK01E,CURSOR;")

        # 6. BIND MODS prompt cancels cleanly on F+A without modifying FAV.
        self.highlight_mod(b"PWR  ")
        self.tap("CLAR")
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"BIND MODS: A B C")
        fav_before = self.fram(FRAM_FAV_BASE, 4)
        self.chord("F", "A", pre_ms=150)
        self.assert_fram(FRAM_FAV_BASE, fav_before)
        self.long_hold("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

    def hold_key_in_mods(self, letter: str) -> None:
        self.sim.key_down(letter)
        self.advance(1400)
        self.sim.key_up(letter)
        self.advance(260)


class DynamicPowerRemovedTests(RadioTestCase):
    """If dynamic-power is removed after saving 0xa5 on a plain key, it shows N/A and stays inert."""

    patches = (
        "key-bus",
        "lifecycle-bus",
        "display-bus",
        "function-pages",
        "menu-favorites",
        "softkey-pages",
    )

    def test_removed_dynamic_power_shows_na_on_plain_key_and_reads_tool_pwr(self):
        # First initialize hybrid SKP FRAM header (0x5BA0), then plant a saved
        # 0xa5 (TOOL:PWR) override as if dynamic-power had been installed earlier.
        self.chord("F", "CLAR")
        self.chord("F", "CLAR")
        image = bytearray(self.sim.fram_bytes())
        image[FRAM_SKP_OVERRIDES : FRAM_SKP_OVERRIDES + 4] = bytes(
            [ord("M"), 0, 0xA5, 0xA5 ^ 0xFF]
        )
        self.sim.load_fram(bytes(image))
        self.power_cycle()
        self.assert_softkey(0, "N/A", board="panel")
        self.tap("A")
        self.assert_on_operating_screen()
        self.assert_no_toast()
        self.assert_cat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,TOOL:PWR;")
        self.assert_cat(
            "FK01Q,MODEKEYS,SSBA,TOOL:PWR;", "FK01Q,MODEKEYS,SSBA,TOOL:PWR,N;"
        )
        self.assert_cat("FK01Q,FAV,A,TOOL:PWR;", "FK01Q,FAV,A,TOOL:PWR,Y;")
        self.assert_wdt_healthy()


class DynamicPowerFallbackTests(RadioTestCase):
    """Without menu-favorites (FPW1 absent), TOOL:PWR falls back to stock Menu browse."""

    patches = (
        "key-bus",
        "lifecycle-bus",
        "function-pages",
        "softkey-pages",
        "dynamic-power",
    )

    def test_mods_and_plain_key_fallback_to_menu_browse_without_favorites(self):
        self.cat("FA050090000;MD03;", wait_ms=200)
        # Bind PWR to plain CW A (slot 3) from MODS
        self.highlight_mod(b"PWR  ")
        self.sim.key_down("A")
        self.advance(1400)
        self.sim.key_up("A")
        self.advance(260)
        self.long_hold("F")
        self.assert_softkey(0, "PWR", board="panel")

        # Tapping plain A opens stock Menu browse on 16-06 (50M PWR)
        self.tap("A")
        self.assert_in_menu("16-06", editing=False)
        self.tap("F")
        self.assert_on_operating_screen()

        # Selecting MODS -> PWR on HF AM opens stock Menu browse on 16-02
        self.cat("FA007150000;MD05;", wait_ms=200)
        self.highlight_mod(b"PWR  ")
        self.tap("MULTI")
        self.assert_in_menu("16-02", editing=False)
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()
