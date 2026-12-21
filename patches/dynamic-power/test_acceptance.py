"""Real-firmware dual-MCU acceptance tests for patches/dynamic-power (TOOL:PWR)."""

from __future__ import annotations

from tools.acceptance import OP_OFF_TOAST_CENTER, RadioTestCase

FRAM_FAV_BASE = 0x5800
FRAM_SM_BASE = 0x5804
FRAM_SKP_OVERRIDES = 0x5BB4
POWER_REGS = 0xFF8DCC  # 16-01..16-06 live watt bytes (6 B)

BUCKETS = (
    # (freq_cat, mode_cat, menu_id, preview_title, auto_toast_title, slot_idx)
    ("FA014200000;", "MD02;", "16-01", "HF SSB PWR", "AUTO:HF SSB", 0),
    ("FA007150000;", "MD05;", "16-02", "HF AM PWR", "AUTO:HF AM", 1),
    ("FA014060000;", "MD03;", "16-03", "HF PWR", "AUTO:HF OTHER", 2),
    ("FA014074000;", "MD0C;", "16-03", "HF PWR", "AUTO:HF OTHER", 2),
    ("FA050125000;", "MD02;", "16-04", "50M SSB PWR", "AUTO:50M SSB", 3),
    ("FA050400000;", "MD05;", "16-05", "50M AM PWR", "AUTO:50M AM", 4),
    ("FA050090000;", "MD03;", "16-06", "50M PWR", "AUTO:50M OTHER", 5),
    ("FA052525000;", "MD04;", "16-06", "50M PWR", "AUTO:50M OTHER", 5),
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

    def _assert_shift_multi_power(self, title: str, watts: int) -> None:
        self._assert_live_power(title, watts)

    def _set_split_rx_tx(
        self, rx_freq: str, rx_mode: str, tx_freq: str, tx_mode: str
    ) -> None:
        self._set_band_mode(rx_freq, rx_mode)
        self.assertEqual(self.cat(tx_freq, wait_ms=150), "", tx_freq)
        self.assertEqual(self.cat("ST1;", wait_ms=150), "")
        self.assertEqual(self.cat("SV;", wait_ms=150), "")
        self.assertEqual(self.cat(tx_mode, wait_ms=150), "", tx_mode)
        self.assertEqual(self.cat("SV;", wait_ms=150), "")
        self.assertEqual(self.cat("ST;"), "ST1;")
        self.assertEqual(self.cat("MD0;"), rx_mode)

    def _step_and_assert_live_power(
        self,
        title: str,
        slot: int,
        expected: bytearray,
        steps: tuple[int, ...] = (-1, -1, 1),
        cursor: bytes | None = None,
    ) -> None:
        self._assert_live_power(title, expected[slot])
        for step in steps:
            self.turn_multi(step)
            expected[slot] += step
            self._assert_live_power(title, expected[slot])
            self.assert_ram(POWER_REGS, bytes(expected))
            if cursor is not None:
                self.assert_ram(0xFF8CD6, cursor)

    def _step_and_assert_shift_multi_power(
        self,
        preview_title: str,
        auto_title: str,
        slot: int,
        expected: bytearray,
        steps: tuple[int, ...] = (-1, -1, 1),
    ) -> None:
        with self.hold("F"):
            self.assert_sub_line(f"MLT:{preview_title}", board="panel")
            for step in steps:
                self.turn_multi(step)
                expected[slot] += step
                self._assert_shift_multi_power(auto_title, expected[slot])
                self.assert_ram(POWER_REGS, bytes(expected))
        self.assert_on_operating_screen()
        self.assert_no_toast(board="panel")

    def test_mods_pwr_plain_key_and_fav_resolve_all_six_buckets_and_split(self):
        # 1. Open MODS -> PWR and bind to plain SSB A (hold A), FAV B (F+B), and Shift MULTI (F+MULTI).
        self.highlight_mod(b"PWR  ")
        self.hold_key_in_mods("A")
        self.assert_fram(FRAM_SKP_OVERRIDES, bytes([ord("M"), 0, 0xA5, 0xA5 ^ 0xFF]))

        self.chord("F", "B", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_FAV_BASE, bytes([ord("F"), 0xCF, 0xA5, 0xCA]))

        self.highlight_mod(b"PWR  ")
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_SM_BASE, bytes([ord("S"), 0xCA, 0xA5]))

        # Verify plain A shows "PWR" and Shift B shows inverted "PWR".
        self.assert_softkey(0, "PWR", board="panel")
        with self.hold("F"):
            self.assert_softkeys(
                "DNR", "PWR", "WDH", "PG2", inverted=(True,) * 4, board="panel"
            )
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")

        # 2. Walk every band/mode bucket and verify plain key, FAV, and Shift MULTI resolve & edit it.
        expected = bytearray(self.ram(POWER_REGS, 6))
        for freq_cmd, mode_cmd, _, preview_title, auto_title, slot in BUCKETS:
            with self.subTest(title=auto_title, mode=mode_cmd):
                self._set_band_mode(freq_cmd, mode_cmd)
                # Shift preview shows exact resolved bucket untruncated
                with self.hold("F"):
                    self.assert_sub_line(f"MLT:{preview_title}", board="panel")
                # FAV F+B opens live overlay with AUTO:... title + W suffix
                self.chord("F", "B")
                self._assert_live_power(auto_title, expected[slot])
                self.turn_multi(-1)
                expected[slot] -= 1
                self._assert_live_power(auto_title, expected[slot])
                self.assert_ram(POWER_REGS, bytes(expected))
                self.tap("MULTI")

        # 3. Verify MODS -> PWR direct select & plain P1 A shortcut on 50 MHz CW (16-06).
        self._set_band_mode("FA050090000;", "MD03;")
        self.highlight_mod(b"PWR  ")
        self.tap("MULTI")
        self._assert_live_power("AUTO:50M OTHER", expected[5])
        self.turn_multi(-1)
        expected[5] -= 1
        self._assert_live_power("AUTO:50M OTHER", expected[5])
        self.tap("F")

        # 4. Cross-band / cross-mode Split: VFO-A RX 40m CW, VFO-B TX 6m SSB -> edits 16-04 (AUTO:50M SSB)!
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
        # Invoke FAV F+B: MUST target TX VFO bucket (AUTO:50M SSB, slot 3), leaving HF CW (slot 2) untouched!
        with self.hold("F"):
            self.assert_sub_line("MLT:50M SSB PWR", board="panel")
        self.chord("F", "B")
        self._assert_live_power("AUTO:50M SSB", expected[3])
        self.turn_multi(-1)
        expected[3] -= 1
        self._assert_live_power("AUTO:50M SSB", expected[3])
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

    def test_plain_key_tool_pwr_multi_detent_across_buckets_and_split(self):
        # Bind TOOL:PWR to plain P1 [A] in SSB via MODS long-hold, and to CW/DATA/FM P1 [A]
        # via CAT FK so tapping plain [A] is exercised across every band/mode bucket and Split.
        self.highlight_mod(b"PWR  ")
        self.hold_key_in_mods("A")
        self.long_hold("F")
        self.assert_on_operating_screen()
        self.assert_softkey(0, "PWR", board="panel")
        for slot in ("CWA", "DATAA", "FMA"):
            self.assert_cat(
                f"FK01W,MODEKEYS,{slot},TOOL:PWR;",
                f"FK01V,MODEKEYS,{slot},TOOL:PWR;",
            )

        # Confirm unrelated plain key [C] (NB) and Menu cursor stay untouched throughout.
        self._set_band_mode("FA014200000;", "MD02;")
        self.assertEqual(self.cat("NL0003;", wait_ms=150), "")
        nb_before = self.cat("NL0;")
        cursor = self.ram(0xFF8CD6, 2)
        expected = bytearray(self.ram(POWER_REGS, 6))

        for freq_cmd, mode_cmd, _, _, auto_title, slot in BUCKETS:
            with self.subTest(title=auto_title, mode=mode_cmd):
                self._set_band_mode(freq_cmd, mode_cmd)
                self.assert_softkey(0, "PWR", board="panel")
                self.tap("A")
                self._step_and_assert_live_power(
                    auto_title, slot, expected, steps=(-1, -1, 1), cursor=cursor
                )
                self.tap("MULTI")
                self.assert_on_operating_screen()
                self.assertIsNone(self.toast(board="panel"))
                # Turning MULTI after dismissal must not modify any power register.
                self.turn_multi(1)
                self.assert_ram(POWER_REGS, bytes(expected))
                if self.toast(board="panel") is not None:
                    self.tap("MULTI")
                    self.assertIsNone(self.toast(board="panel"))

        # Cross-band / cross-mode Split: 40m CW RX / 6m USB TX -> plain [A] edits AUTO:50M SSB (16-04).
        self._set_split_rx_tx("FA007030000;", "MD03;", "FB050125000;", "MD02;")
        self.assert_softkey(0, "PWR", board="panel")
        self.tap("A")
        self._step_and_assert_live_power(
            "AUTO:50M SSB", 3, expected, steps=(-1, -1, 1), cursor=cursor
        )
        self.tap("MULTI")
        self.assertIsNone(self.toast(board="panel"))
        self.turn_multi(1)
        self.assert_ram(POWER_REGS, bytes(expected))
        self.assertEqual(self.cat("ST0;", wait_ms=150), "")

        self._set_band_mode("FA014200000;", "MD02;")
        self.assertEqual(self.cat("NL0;"), nb_before)
        self.assert_ram(0xFF8CD6, cursor)
        self.assert_wdt_healthy()

    def test_shift_multi_tool_pwr_across_buckets_vfo_swap_and_split(self):
        # Bind MODS -> PWR explicitly to Shift MULTI via [F]+MULTI.
        self.highlight_mod(b"PWR  ")
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_SM_BASE, bytes([ord("S"), 0xCA, 0xA5]))

        expected = bytearray(self.ram(POWER_REGS, 6))
        for freq_cmd, mode_cmd, _, preview_title, auto_title, slot in (
            ("FA014200000;", "MD02;", "16-01", "HF SSB PWR", "AUTO:HF SSB", 0),
            ("FA007150000;", "MD05;", "16-02", "HF AM PWR", "AUTO:HF AM", 1),
            ("FA014060000;", "MD03;", "16-03", "HF PWR", "AUTO:HF OTHER", 2),
            ("FA050125000;", "MD02;", "16-04", "50M SSB PWR", "AUTO:50M SSB", 3),
            ("FA050400000;", "MD05;", "16-05", "50M AM PWR", "AUTO:50M AM", 4),
            ("FA050090000;", "MD03;", "16-06", "50M PWR", "AUTO:50M OTHER", 5),
        ):
            with self.subTest(title=auto_title):
                self._set_band_mode(freq_cmd, mode_cmd)
                self._step_and_assert_shift_multi_power(
                    preview_title, auto_title, slot, expected, steps=(-1, -1, 1)
                )

        # Simplex VFO swap (SV;): VFO-A 20m USB <-> VFO-B 6m CW.
        self._set_band_mode("FA014200000;", "MD02;")
        self.assertEqual(self.cat("ST0;", wait_ms=150), "")
        self.assertEqual(self.cat("FB050090000;", wait_ms=150), "")
        self.assertEqual(self.cat("SV;", wait_ms=150), "")
        self.assertEqual(self.cat("MD03;", wait_ms=150), "")
        self.assertEqual(self.cat("SV;", wait_ms=150), "")

        self._step_and_assert_shift_multi_power(
            "HF SSB PWR", "AUTO:HF SSB", 0, expected, steps=(-1, -1, 1)
        )
        self.assertEqual(self.cat("SV;", wait_ms=150), "")
        self._step_and_assert_shift_multi_power(
            "50M PWR", "AUTO:50M OTHER", 5, expected, steps=(-1, -1, 1)
        )
        self.assertEqual(self.cat("SV;", wait_ms=150), "")
        self._step_and_assert_shift_multi_power(
            "HF SSB PWR", "AUTO:HF SSB", 0, expected, steps=(1,)
        )

        # Cross-band / cross-mode Split: 40m CW RX / 6m USB TX -> edits 16-04 (AUTO:50M SSB).
        self._set_split_rx_tx("FA007030000;", "MD03;", "FB050125000;", "MD02;")
        self._step_and_assert_shift_multi_power(
            "50M SSB PWR", "AUTO:50M SSB", 3, expected, steps=(-1, -1, 1)
        )
        self.assertEqual(self.cat("ST0;", wait_ms=150), "")
        self.assert_wdt_healthy()

    def test_universal_p2_tool_pwr_across_mode_switches(self):
        # Flip to universal Page 2, bind MODS -> PWR to P2 [A] on-panel, and verify
        # plain [A] stays PWR and resolves the active mode bucket across SSB -> CW -> DATA-U.
        self.chord("F", "CLAR")
        self.assert_softkeys("SPL", "SCP", "MODS", board="panel")
        self.highlight_mod(b"PWR  ")
        self.hold_key_in_mods("A")
        self.long_hold("F")
        self.assert_on_operating_screen()
        self.assert_softkeys("PWR", "SCP", "MODS", board="panel")
        self.assert_cat("FK01R,PAGES,P2A;", "FK01V,PAGES,P2A,TOOL:PWR;")

        expected = bytearray(self.ram(POWER_REGS, 6))
        for freq_cmd, mode_cmd, title, slot in (
            ("FA014200000;", "MD02;", "AUTO:HF SSB", 0),
            ("FA014060000;", "MD03;", "AUTO:HF OTHER", 2),
            ("FA014074000;", "MD0C;", "AUTO:HF OTHER", 2),
        ):
            with self.subTest(mode=mode_cmd):
                self._set_band_mode(freq_cmd, mode_cmd)
                self.assert_softkeys("PWR", "SCP", "MODS", board="panel")
                self.tap("A")
                self._step_and_assert_live_power(
                    title, slot, expected, steps=(-1, -1, 1)
                )
                self.tap("MULTI")
                self.assertIsNone(self.toast(board="panel"))
        self.assert_wdt_healthy()

    def test_ptt_aborts_live_pwr_and_blocks_plain_and_shift_multi_during_tx(self):
        self._set_band_mode("FA014200000;", "MD02;")
        self.highlight_mod(b"PWR  ")
        self.hold_key_in_mods("A")
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_on_operating_screen()

        expected = bytearray(self.ram(POWER_REGS, 6))
        self.tap("A")
        self._assert_live_power("AUTO:HF SSB", expected[0])

        # Key PTT mid-overlay: aborts live PWR immediately and blocks turns/re-entry while TXing.
        self.ptt(True)
        self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
        self.assert_ram(0xFF9060, bytes(4))
        self.turn_multi(-1)
        self.assert_ram(POWER_REGS, bytes(expected))

        # Plain [A] bound to TOOL:PWR is blocked during TX.
        self.tap("A")
        self.assert_ram(0xFF9060, bytes(4))
        self.turn_multi(-1)
        self.assert_ram(POWER_REGS, bytes(expected))

        # [F]+turn MULTI bound to TOOL:PWR is blocked during TX.
        with self.hold("F"):
            self.turn_multi(-1)
        self.assert_ram(POWER_REGS, bytes(expected))

        # Releasing PTT returns to RX without rearming live PWR.
        self.ptt(False)
        self.assert_ram(0xFF9060, bytes(4))
        self.assertIsNone(self.toast(board="panel"))
        self.turn_multi(-1)
        self.assert_ram(POWER_REGS, bytes(expected))
        self.assert_wdt_healthy()

    def test_power_cycle_persists_mods_pwr_bindings_and_edited_watts(self):
        # Bind TOOL:PWR to P1 SSB [A], FAV [B], Shift MULTI, and P2 [A].
        self.highlight_mod(b"PWR  ")
        self.hold_key_in_mods("A")
        self.chord("F", "B", pre_ms=150)
        self.highlight_mod(b"PWR  ")
        self.chord("F", "MULTI", pre_ms=150)
        self.chord("F", "CLAR")
        self.highlight_mod(b"PWR  ")
        self.hold_key_in_mods("A")
        self.long_hold("F")
        self.chord("F", "CLAR")  # back to P1

        expected = bytearray(self.ram(POWER_REGS, 6))
        # Edit HF SSB via plain P1 [A]
        self._set_band_mode("FA014200000;", "MD02;")
        self.tap("A")
        self._step_and_assert_live_power("AUTO:HF SSB", 0, expected, steps=(-2,))
        self.tap("MULTI")

        # Edit HF CW via universal P2 [A]
        self.chord("F", "CLAR")
        self._set_band_mode("FA014060000;", "MD03;")
        self.tap("A")
        self._step_and_assert_live_power("AUTO:HF OTHER", 2, expected, steps=(-3,))
        self.tap("MULTI")
        self.chord("F", "CLAR")

        # Edit 6m SSB via FAV [F]+[B]
        self._set_band_mode("FA050125000;", "MD02;")
        self.chord("F", "B")
        self._step_and_assert_live_power("AUTO:50M SSB", 3, expected, steps=(-4,))
        self.tap("MULTI")

        # Edit 6m CW via [F]+turn MULTI
        self._set_band_mode("FA050090000;", "MD03;")
        self._step_and_assert_shift_multi_power(
            "50M PWR", "AUTO:50M OTHER", 5, expected, steps=(-5,)
        )

        self.power_cycle()

        self.assert_ram(POWER_REGS, bytes(expected))
        self.assert_fram(FRAM_FAV_BASE, bytes([ord("F"), 0xCF, 0xA5, 0xCA]))
        self.assert_fram(FRAM_SM_BASE, bytes([ord("S"), 0xCA, 0xA5]))
        for dest in ("MODEKEYS,SSBA", "PAGES,P2A", "FAV,B", "MULTI,SHIFT"):
            self.assert_cat(f"FK01R,{dest};", f"FK01V,{dest},TOOL:PWR;")

        # Verify persisted FAV [B] and Shift MULTI preview on 6m CW.
        with self.hold("F"):
            self.assert_softkey(1, "PWR", inverted=True, board="panel")
            self.assert_sub_line("MLT:50M PWR", board="panel")
        self.chord("F", "B")
        self._assert_live_power("AUTO:50M OTHER", expected[5])
        self.tap("MULTI")

        # Switch back to 20m USB and verify persisted plain P1 [A] opens at saved watts.
        self._set_band_mode("FA014200000;", "MD02;")
        self.assert_softkey(0, "PWR", board="panel")
        self.tap("A")
        self._assert_live_power("AUTO:HF SSB", expected[0])
        self.tap("MULTI")
        self.assert_wdt_healthy()

    def test_menu_edit_leaves_dynamic_power_working(self):
        self.edit_menu_setting_and_exit()
        self._set_band_mode("FA014200000;", "MD02;")
        expected = bytearray(self.ram(POWER_REGS, 6))
        self.highlight_mod(b"PWR  ")
        self.tap("MULTI")
        self._step_and_assert_live_power("AUTO:HF SSB", 0, expected, steps=(-1, 1))
        self.tap("MULTI")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

    def hold_key_in_mods(self, letter: str) -> None:
        self.sim.key_down(letter)
        self.advance(1400)
        self.sim.key_up(letter)
        self.advance(260)


class DynamicPowerMultiToolCoexistenceTests(RadioTestCase):
    """In multi-tool MODS, [F]+[A] and [F]+MULTI stay inert on non-eligible tools."""

    patches = (
        "key-bus",
        "lifecycle-bus",
        "display-bus",
        "function-pages",
        "menu-favorites",
        "softkey-pages",
        "shift-multi",
        "dual-tx-meter",
        "tx-bus",
        "profiles",
        "menu-bus",
        "swr-meter",
        "quick-tune",
        "dynamic-power",
    )

    def test_non_eligible_mods_tools_ignore_fav_and_shift_multi_chords(self):
        # Position the hidden stock F-LIST cursor on MON (fid 3, eligible for both FAV
        # and Shift MULTI) so any chord leak into stock F-LIST would overwrite FRAM.
        self.tap("F")
        self.assert_in_flist()
        self.turn_multi(3)
        self.assert_ram(0xFF8CF2, bytes([3]))
        self.long_hold("F")
        self.assert_on_operating_screen()

        fav_before = self.fram(FRAM_FAV_BASE, 4)
        sm_before = self.fram(FRAM_SM_BASE, 3)

        for label in (b"PROFL", b"QTUNE"):
            with self.subTest(tool=label):
                self.highlight_mod(label)
                self.chord("F", "A", pre_ms=150)
                self.assert_fram(FRAM_FAV_BASE, fav_before)
                self.assert_fram(FRAM_SM_BASE, sm_before)
                self.assertFalse(self.dsp().tx_active)

                if self.in_flist():
                    self.long_hold("F")
                    self.assert_on_operating_screen()
                self.highlight_mod(label)
                self.chord("F", "MULTI", pre_ms=150)
                self.assert_fram(FRAM_FAV_BASE, fav_before)
                self.assert_fram(FRAM_SM_BASE, sm_before)
                self.assertFalse(self.dsp().tx_active)

                if self.in_flist():
                    self.long_hold("F")
                    self.assert_on_operating_screen()

        # Eligible MODS -> PWR still binds cleanly to both FAV [A] and Shift MULTI.
        self.highlight_mod(b"PWR  ")
        self.chord("F", "A", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_FAV_BASE, bytes([ord("F"), 0xA5, 0xC5, 0xCA]))

        self.highlight_mod(b"PWR  ")
        self.chord("F", "MULTI", pre_ms=150)
        self.assert_on_operating_screen()
        self.assert_fram(FRAM_SM_BASE, bytes([ord("S"), 0xCA, 0xA5]))
        self.assert_wdt_healthy()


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
        self.assertEqual(self.cat("FA050090000;", wait_ms=150), "")
        self.assertEqual(self.cat("MD03;", wait_ms=150), "")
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
        self.assertEqual(self.cat("FA007150000;", wait_ms=150), "")
        self.assertEqual(self.cat("MD05;", wait_ms=150), "")
        self.highlight_mod(b"PWR  ")
        self.tap("MULTI")
        self.assert_in_menu("16-02", editing=False)
        self.tap("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()
