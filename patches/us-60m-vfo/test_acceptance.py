"""Dual-MCU RadioSim acceptance tests for US 60 m VFO operation (us-60m-vfo)."""

import struct

from tools.acceptance import UPSTREAM_RECOMMENDED, RadioTestCase

BASE = ("display-bus", "badge-bus", "us-60m-vfo")

PHDR = 0xFFFBA4
RX_BUSY_FLAGS = 0xFF2017
JUMPER_LO = 0xFF200B
REGION_FLAGS = 0xFF200C
TX_POWER_BIAS_B = 0xFF2401
TX_POWER_ALC = 0xFF2403


def _seed_power_calibration(case: RadioTestCase) -> None:
    # Seed distinct synthetic 5-point TX power curves (100/50/20/10/5 W) into FRAM
    # (0x005A + band * 15 -> 0xFF8BD4+) so 5 W, 9 W, 10 W, and 50 W produce distinct
    # hardware bias-B (0xFF2401) and ALC (0xFF2403) DAC targets.
    fram = bytearray(case.sim.fram_bytes())
    curve = bytes(
        [
            0xC0,
            0xC0,
            0xC0,  # 100 W
            0x90,
            0x90,
            0x90,  # 50 W
            0x60,
            0x60,
            0x60,  # 20 W
            0x40,
            0x40,
            0x40,  # 10 W
            0x20,
            0x20,
            0x20,  # 5 W
        ]
    )
    for band in range(11):
        off = 0x005A + band * 15
        fram[off : off + 15] = curve
    case.sim.load_fram(bytes(fram))
    case.power_cycle()


class Us60mVfoAcceptance(RadioTestCase):
    patches = BASE

    def badges(self) -> bytes:
        return self.operating_payload(board="panel")[56:100]

    def phdr(self) -> int:
        return int(self.sim.main_io_shadow(PHDR))

    def band_ok(self) -> bool:
        return bool(self.ram(RX_BUSY_FLAGS, 1)[0] & 0x20)

    def assert_tx_allowed(self, *, cw: bool, label: str) -> None:
        if cw:
            # DATA PTT (rear key/tune line) keys a steady CW carrier in CW mode
            self.ptt(True, data=True, settle_ms=160)
        else:
            self.ptt(True, settle_ms=160)
        try:
            self.assertTrue(self.band_ok(), f"{label}: band_ok bit 5 clear")
            ph = self.phdr()
            self.assertTrue(ph & 0x02, f"{label}: PA relay (PH1) low (phdr={ph:#x})")
            self.assertTrue(ph & 0x04, f"{label}: RF gate (PH2) low (phdr={ph:#x})")
        finally:
            self.ptt(False, settle_ms=160)
        self.assertEqual(
            self.phdr() & 0x06, 0, f"{label}: PH1/PH2 stuck high after release"
        )

    def assert_tx_denied_zero_transient(
        self, *, cw: bool = False, via_cat: bool = False, label: str
    ) -> None:
        if via_cat:
            self.cat("TX1;", wait_ms=10)
        elif cw:
            self.ptt(True, data=True, settle_ms=0)
        else:
            self.ptt(True, settle_ms=0)
        try:
            for step in range(40):  # 40 * 5 ms = 200 ms across full sequencer startup
                self.advance(5)
                ph = self.phdr()
                self.assertEqual(
                    ph & 0x06,
                    0,
                    f"{label}: transient PA/RF gate at {(step + 1) * 5} ms (phdr={ph:#x})",
                )
            self.assertFalse(self.band_ok(), f"{label}: band_ok unexpectedly set")
        finally:
            if via_cat:
                self.cat("TX0;", wait_ms=120)
            else:
                self.ptt(False, settle_ms=120)

    def test_cw_channels_subband_edges_and_badges(self) -> None:
        self.cat("PC050;BI1;")
        # All 4 discrete 100 W channels in CW-U (MD03) and CW-L (MD07)
        discrete = (
            ("005332000", b"\xc060M\xc0CH1", "CH1"),
            ("005348000", b"\xc060M\xc0CH2", "CH2"),
            ("005373000", b"\xc060M\xc0CH4", "CH4"),
            ("005405000", b"\xc060M\xc0CH5", "CH5"),
        )
        for mode_cmd in ("MD03;", "MD07;"):
            self.cat(mode_cmd, wait_ms=100)
            for freq, badge, tag in discrete:
                self.cat(f"FA{freq};", wait_ms=120)
                self.assertEqual(self.cat("PC;"), "PC050;", f"{mode_cmd} {tag}")
                self.assertIn(badge, self.badges(), f"{mode_cmd} {tag} badge missing")
                self.assert_tx_allowed(cw=True, label=f"{mode_cmd} {tag}")

            # Off-by-10-Hz from discrete channel denied with no badge
            self.cat("FA005332010;", wait_ms=120)
            self.assertNotIn(b"60M", self.badges())
            self.assert_tx_denied_zero_transient(cw=True, label=f"{mode_cmd} Ch1+10Hz")

            # Contiguous sub-band guarded edges [5351.8, 5366.2] kHz
            for freq in ("005351800", "005358500", "005366200"):
                self.cat(f"FA{freq};", wait_ms=120)
                self.assertEqual(self.cat("PC;"), "PC009;", f"{mode_cmd} {freq}")
                self.assertIn(b"\xc060M\xe09W ", self.badges(), f"{mode_cmd} {freq}")
                self.assert_tx_allowed(cw=True, label=f"{mode_cmd} {freq}")

            # Guard zone and gaps denied with zero transient RF
            for freq in ("005351790", "005366210", "005340000", "005390000"):
                self.cat(f"FA{freq};", wait_ms=120)
                self.assertNotIn(b"60M", self.badges(), f"{mode_cmd} {freq}")
                self.assert_tx_denied_zero_transient(
                    cw=True, label=f"{mode_cmd} {freq}"
                )

        # Physical CW keyer paddle (dot) also transmits cleanly in sub-band
        self.cat("MD03;FA005358500;BI1;", wait_ms=120)
        self.cw_key(dot=True, settle_ms=160)
        try:
            self.assertTrue(self.phdr() & 0x04, "CW paddle did not key RF gate")
        finally:
            self.cw_key(dot=False, settle_ms=260)
        self.assert_wdt_healthy()

    def test_usb_and_data_u_channels_edges_and_badges(self) -> None:
        self.cat("PC050;")
        discrete = (
            ("005330500", b"\xc060M\xc0CH1", "CH1"),
            ("005346500", b"\xc060M\xc0CH2", "CH2"),
            ("005371500", b"\xc060M\xc0CH4", "CH4"),
            ("005403500", b"\xc060M\xc0CH5", "CH5"),
        )
        for mode_cmd in ("MD02;", "MD0C;"):  # USB, DATA-U
            self.cat(mode_cmd, wait_ms=100)
            for freq, badge, tag in discrete:
                self.cat(f"FA{freq};", wait_ms=120)
                self.assertEqual(self.cat("PC;"), "PC050;", f"{mode_cmd} {tag}")
                self.assertIn(badge, self.badges(), f"{mode_cmd} {tag}")
                self.assert_tx_allowed(cw=False, label=f"{mode_cmd} {tag}")

            # Center frequency (1.5 kHz high) denied in USB/DATA-U
            self.cat("FA005332000;", wait_ms=120)
            self.assertNotIn(b"60M", self.badges())
            self.assert_tx_denied_zero_transient(label=f"{mode_cmd} center 5332")

            # Contiguous sub-band [5351.5, 5363.5] kHz allowed + 9 W cap + badge
            for freq in ("005351500", "005357000", "005363500"):
                self.cat(f"FA{freq};", wait_ms=120)
                self.assertEqual(self.cat("PC;"), "PC009;", f"{mode_cmd} {freq}")
                self.assertIn(b"\xc060M\xe09W ", self.badges(), f"{mode_cmd} {freq}")
                self.assert_tx_allowed(cw=False, label=f"{mode_cmd} {freq}")

            # Above 5363.5 (upper sideband would spill past 5366.5) & below 5351.5 denied
            for freq in ("005351490", "005363510", "005365000"):
                self.cat(f"FA{freq};", wait_ms=120)
                self.assertNotIn(b"60M", self.badges(), f"{mode_cmd} {freq}")
                self.assert_tx_denied_zero_transient(label=f"{mode_cmd} {freq}")

        self.assert_wdt_healthy()

    def test_disallowed_modes_split_clarifier_cw_auto_and_non_us(self) -> None:
        # Disallowed modes: LSB(01), FM(04), AM(05), RTTY-L(06), DATA-L(08), RTTY-U(09)
        for mode_cmd in ("MD01;", "MD04;", "MD05;", "MD06;", "MD08;", "MD09;"):
            self.cat(f"{mode_cmd}FA005357000;", wait_ms=120)
            self.assertNotIn(b"60M", self.badges(), f"{mode_cmd} should not show badge")
            self.assert_tx_denied_zero_transient(label=f"disallowed {mode_cmd}")
            # Rear DATA PTT also stays inhibited in disallowed modes
            self.assert_tx_denied_zero_transient(cw=True, label=f"data-ptt {mode_cmd}")

        # CW AUTO MODE (07-12 = ON) from USB at 5365.0 (outside USB, inside CW) stays denied
        self.cat("EX07121;MD02;FA005365000;BI1;", wait_ms=120)
        self.cw_key(dot=True, settle_ms=0)
        try:
            for _ in range(40):
                self.advance(5)
                self.assertEqual(
                    self.phdr() & 0x06, 0, "CW AUTO MODE bypassed USB bound"
                )
        finally:
            self.cw_key(dot=False, settle_ms=150)
            self.cat("EX07120;", wait_ms=80)

        # SPLIT denied even when both VFOs are inside the CW sub-band
        self.cat("MD03;FA005358500;FB005360000;ST1;", wait_ms=120)
        self.assertNotIn(b"60M", self.badges())
        self.assert_tx_denied_zero_transient(cw=True, label="SPLIT")
        self.cat("ST0;", wait_ms=100)

        # RIT (05-18 = RX CLAR) allowed; XIT (TX CLAR) and TRX CLAR denied
        self.cat("MD03;FA005358500;EX05180;CF010;RU0200;", wait_ms=120)
        self.assertIn(b"\xc060M\xe09W ", self.badges())
        self.assert_tx_allowed(cw=True, label="RIT allowed")

        for clar_mode, tag in (("EX05181;", "XIT"), ("EX05182;", "TRX")):
            self.cat(f"{clar_mode}", wait_ms=120)
            self.assertNotIn(b"60M", self.badges(), f"{tag} badge")
            self.assert_tx_denied_zero_transient(cw=True, label=tag)
        self.cat("CF000;EX05180;", wait_ms=100)

        # CAT TX1; denied on gap
        self.cat("MD02;FA005340000;", wait_ms=120)
        self.assert_tx_denied_zero_transient(via_cat=True, label="CAT TX1 gap")

        # Real Japan boot via FRAM jumper_config_lo = 0x01 -> patch is a complete no-op
        self.cat("MD03;FA005358500;PC050;", wait_ms=120)
        self.assertEqual(self.cat("PC;"), "PC009;")
        fr = bytearray(self.sim.fram_bytes())
        fr[7] = 0x01  # Japan region
        self.sim.load_fram(bytes(fr))
        self.power_cycle()
        self.assertEqual(self.ram(JUMPER_LO, 1)[0], 0x01)
        self.assertEqual(self.ram(REGION_FLAGS, 1)[0] & 0xE0, 0xC0)
        self.cat("MD03;FA005358500;", wait_ms=120)
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertNotIn(b"60M", self.badges())
        self.assert_tx_denied_zero_transient(cw=True, label="Japan unit")

        # Real MARS-unlocked US boot via FRAM jumper_config_lo = 0x40 -> patch stays no-op
        fr[7] = 0x40  # US region 0 + MARS bit 6
        self.sim.load_fram(bytes(fr))
        self.power_cycle()
        self.assertEqual(self.ram(JUMPER_LO, 1)[0], 0x40)
        self.cat("MD03;FA005358500;", wait_ms=120)
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertNotIn(b"60M", self.badges())
        self.assert_wdt_healthy()

    def _measure_dac_targets(self, *, cw: bool = True) -> tuple[int, int]:
        if cw:
            self.ptt(True, data=True, settle_ms=180)
        else:
            self.ptt(True, settle_ms=180)
        try:
            bias = self.ram(TX_POWER_BIAS_B, 1)[0]
            alc = self.ram(TX_POWER_ALC, 1)[0]
        finally:
            self.ptt(False, settle_ms=180)
        return bias, alc

    def test_power_cap_cat_ai_fram_and_factory_memories(self) -> None:
        _seed_power_calibration(self)
        # Configure 50 W on HF SSB and CW, verify FRAM bytes before/after
        self.cat("MD03;FA014060000;PC050;MD02;PC050;MD03;", wait_ms=150)
        self.assertEqual(self.cat("PC;"), "PC050;")
        fram_before = self.fram(0x0250, 0x30)

        # Capture reference DAC targets on 60 m Ch 1 at explicit 9 W vs 50 W
        self.cat("MD03;FA005332000;PC009;", wait_ms=150)
        dac_9w = self._measure_dac_targets(cw=True)
        self.cat("PC050;", wait_ms=150)
        dac_50w = self._measure_dac_targets(cw=True)
        self.assertNotEqual(dac_9w, dac_50w)

        # Enable CAT Auto Information (AI1;) and tune into 5358.5 kHz -> emits PC009;
        self.cat("AI1;", wait_ms=120)
        reply_in = self.cat("FA005358500;", wait_ms=250)
        self.assertIn(
            "PC009;", reply_in, f"expected AI PC009; on entry, got {reply_in!r}"
        )
        self.assertEqual(self.cat("PC;"), "PC009;")
        self.assertEqual(self._measure_dac_targets(cw=True), dac_9w)

        # Lower setting (6 W) stays 6 W inside sub-band, then restore 50 W
        self.cat("PC006;", wait_ms=120)
        self.assertEqual(self.cat("PC;"), "PC006;")
        self.cat("PC050;", wait_ms=120)
        self.assertEqual(self.cat("PC;"), "PC009;")

        # Tune out to Ch 1 (5332.0 kHz) -> emits PC050; and restores 50 W DAC target
        reply_out = self.cat("FA005332000;", wait_ms=250)
        self.assertIn(
            "PC050;", reply_out, f"expected AI PC050; on exit, got {reply_out!r}"
        )
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertEqual(self._measure_dac_targets(cw=True), dac_50w)
        self.cat("AI0;", wait_ms=100)

        # Factory memories: M-503 & M-508 capped to 9 W + 60M/9W badge; M-501 stays 50 W, no badge
        self.cat("MC503;", wait_ms=150)
        self.assertEqual(self.cat("PC;"), "PC009;")
        self.assertIn(b"\xc060M\xe09W ", self.badges())
        self.assertEqual(self._measure_dac_targets(cw=False), dac_9w)

        self.cat("MC508;", wait_ms=150)
        self.assertEqual(self.cat("PC;"), "PC009;")
        self.assertIn(b"\xc060M\xe09W ", self.badges())
        self.assertEqual(self._measure_dac_targets(cw=True), dac_9w)

        self.cat("MC501;", wait_ms=150)
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertNotIn(b"60M", self.badges())
        self.assertEqual(self._measure_dac_targets(cw=False), dac_50w)

        # Return to VFO 20 m: FRAM power preferences untouched even across power cycle
        self.cat("VM;MD03;FA014060000;", wait_ms=150)
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertEqual(self.fram(0x0250, 0x30), fram_before)
        self.power_cycle()
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assert_wdt_healthy()

    def test_live_tx_dial_clamp_on_edges_and_discrete_channels(self) -> None:
        # At CW lower guard edge 5351.8 kHz, stepping down while keyed cannot cross edge
        self.cat("MD03;FA005351800;", wait_ms=120)
        self.ptt(True, data=True, settle_ms=160)
        try:
            self.assertTrue(self.phdr() & 0x04)
            self.turn_vfo(-3, settle_ms=160)
            freq_after_down = struct.unpack(">I", self.ram(0xFF20BA, 4))[0]
            self.assertEqual(freq_after_down, 5351800)

            # Stepping up inside sub-band moves smoothly
            self.turn_vfo(3, settle_ms=160)
            freq_after_up = struct.unpack(">I", self.ram(0xFF20BA, 4))[0]
            self.assertGreater(freq_after_up, 5351800)
            self.assertLessEqual(freq_after_up, 5366200)
        finally:
            self.ptt(False, settle_ms=160)

        # At USB upper edge 5363.5 kHz, stepping up while keyed cannot cross edge
        self.cat("MD02;FA005363500;", wait_ms=120)
        self.ptt(True, settle_ms=160)
        try:
            self.assertTrue(self.phdr() & 0x04)
            self.turn_vfo(3, settle_ms=160)
            self.assertEqual(struct.unpack(">I", self.ram(0xFF20BA, 4))[0], 5363500)
            # Stock rejects CAT FA out-of-band change during TX
            self.assertEqual(self.cat("FA005340000;", wait_ms=100), "?;")
            self.assertEqual(struct.unpack(">I", self.ram(0xFF20BA, 4))[0], 5363500)
        finally:
            self.ptt(False, settle_ms=160)

        # On discrete Ch 1 (5332.0 CW), turning dial while keyed refuses to step off-channel
        self.cat("MD03;FA005332000;", wait_ms=120)
        self.ptt(True, data=True, settle_ms=160)
        try:
            self.assertTrue(self.phdr() & 0x04)
            self.turn_vfo(2, settle_ms=160)
            self.assertEqual(struct.unpack(">I", self.ram(0xFF20BA, 4))[0], 5332000)
            self.turn_vfo(-2, settle_ms=160)
            self.assertEqual(struct.unpack(">I", self.ram(0xFF20BA, 4))[0], 5332000)
        finally:
            self.ptt(False, settle_ms=160)
        self.assert_wdt_healthy()


class StackedUs60mWithTxBus(RadioTestCase):
    patches = (
        *BASE,
        "key-bus",
        "lifecycle-bus",
        "function-pages",
        "tx-bus",
        "menu-bus",
        "swr-meter",
        "quick-tune",
    )
    upstream_patches = UPSTREAM_RECOMMENDED

    def badges(self) -> bytes:
        return self.operating_payload(board="panel")[56:100]

    def test_quick_tune_composes_with_60m_and_5w_cap(self) -> None:
        _seed_power_calibration(self)
        # Eligible 60 m CW sub-band: Quick Tune keys at 5 W (not 9 W!) and badge stays clean
        self.cat("MD03;FA005358500;PC050;", wait_ms=120)
        self.assertEqual(self.cat("PC;"), "PC009;")
        self.assertIn(b"\xc060M\xe09W ", self.badges())
        self.start_quick_tune()
        self.assertTrue(
            self.sim.main_io_shadow(PHDR) & 0x04, "Quick Tune did not key on 60 m CW"
        )
        self.assertEqual(self.ram(TX_POWER_BIAS_B, 1)[0], 0x20)
        self.assertEqual(self.ram(TX_POWER_ALC, 1)[0], 0x20)
        self.tap("MULTI", settle_ms=200)
        self.assertEqual(self.sim.main_io_shadow(PHDR) & 0x04, 0)

        # Raising the tune ceiling cannot bypass the earlier 9 W clamp.
        self.assert_cat("EX191109;", "")
        self.start_quick_tune()
        reference = self.ram(TX_POWER_BIAS_B), self.ram(TX_POWER_ALC)
        self.tap("MULTI", settle_ms=200)
        self.assert_cat("EX191110;", "")
        self.start_quick_tune()
        self.assertEqual((self.ram(TX_POWER_BIAS_B), self.ram(TX_POWER_ALC)), reference)
        self.assertNotEqual(reference, (b"\x20", b"\x20"))
        self.tap("MULTI", settle_ms=200)

        # Disallowed mode (LSB) on 60 m: Quick Tune is rejected with zero RF gate
        self.cat("MD01;FA005358500;", wait_ms=120)
        self.highlight_mod(b"QTUNE")
        self.press("MULTI", settle_ms=0)
        for _ in range(30):
            self.advance(5)
            self.assertEqual(self.sim.main_io_shadow(PHDR) & 0x06, 0)
        self.release("MULTI", settle_ms=150)
        self.assert_wdt_healthy()
