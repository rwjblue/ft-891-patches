"""Real-firmware dual-MCU acceptance tests for patches/quick-tune."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

MAIN_TX_POWER_BIAS_B_TARGET = 0xFF2401
MAIN_TX_POWER_ALC_TARGET = 0xFF2403
MAIN_RF_DAC_CH10_CACHE = 0xFF245F
MAIN_PANEL_METER_MODE_BYTE = 0xFF2C2E
MAIN_QT_ACTIVE = 0xFF9034


class QuickTuneAcceptanceTests(RadioTestCase):
    patches = ("key-bus", "quick-tune", "dual-tx-meter")

    def _main_u8(self, addr: int) -> int:
        return self.sim.read_main_ram_bytes(addr, 1)[0]

    def _measure_stock_cw_targets(self, watts: int) -> tuple[int, int]:
        """Measure actual CW bias & ALC targets via normal CW key-down."""
        self.cat(f"FA014200000;MD03;PC{watts:03d};BI1;", wait_ms=200)
        self.cw_key(dot=True, settle_ms=300)
        self.assertTrue(self.dsp().tx_active)
        bias = self._main_u8(MAIN_TX_POWER_BIAS_B_TARGET)
        alc = self._main_u8(MAIN_TX_POWER_ALC_TARGET)
        self.cw_key(dot=False, settle_ms=600)
        self.assertFalse(self.dsp().tx_active)
        return bias, alc

    def _seed_calibration(self):
        # Seed distinct synthetic 5-point TX power calibration curves (100/50/20/10/5 W)
        # into FRAM (mapped 1:1 to 0xFF8B80+ on boot) so 5 W, 10 W, and 50 W produce
        # distinct hardware ALC & bias targets instead of erased 0xFF bytes.
        fram = bytearray(self.sim.fram_bytes())
        # Each band's 15-byte entry (0xFF8BD4 + band*15 = FRAM 0x005A + band*15) stores
        # 5 triplets [bias, po_bar, alc] in descending order: 100W, 50W, 20W, 10W, 5W.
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
        for band in range(12):
            off = 0x005A + band * 15
            fram[off : off + 15] = curve
        self.sim.load_fram(bytes(fram))
        self.power_cycle()

    def test_abort_keeps_five_watt_targets_until_rx(self):
        self._seed_calibration()
        reference = self._measure_stock_cw_targets(5)
        self.assertNotEqual(reference, self._measure_stock_cw_targets(50))
        self.chord("F", "AB", settle_ms=350)
        self.assert_ram(0xFF23FC, b"\x03")
        keyed = self.sim.snapshot()
        # read_main_ram excludes MMIO. Locate MAIN in the in-memory RadioSim
        # snapshot, then skip its 48 KiB RAM and 4 KiB extended I/O arrays.
        base = keyed.index(self.ram(0xFF2000, 64)) - 0x2000
        phdr = base + 0xC000 + 0x1000 + (0xFFFBA4 - 0xFFF000)
        self.assertTrue(keyed[phdr] & 4)
        for action in ("CLAR", "toggle", "PTT", "CW", "TX-REQ"):
            with self.subTest(action=action):
                self.sim.restore(keyed)
                if action == "PTT":
                    self.sim.set_ptt(mic=True)
                elif action in ("CW", "TX-REQ"):
                    self.sim.set_cw_key(dot=action == "CW", tx_req=action == "TX-REQ")
                else:
                    self.sim.key_down("F" if action == "toggle" else "CLAR")
                for ms in range(1000):
                    if action == "toggle" and ms == 60:
                        self.sim.key_down("AB")
                    if ms == 150:
                        self.sim.set_ptt()
                        self.sim.set_cw_key()
                        if action == "toggle":
                            self.sim.key_up("AB")
                            self.sim.key_up("F")
                        elif action == "CLAR":
                            self.sim.key_up("CLAR")
                    self.advance(1)
                    state = self._main_u8(0xFF23FC)
                    gate = self.sim.snapshot()[phdr] & 4
                    tx = self._main_u8(0xFF2011) & 0x80
                    flags = self._main_u8(MAIN_QT_ACTIVE)
                    if state or gate or tx:
                        targets = (
                            self._main_u8(MAIN_TX_POWER_BIAS_B_TARGET),
                            self._main_u8(MAIN_TX_POWER_ALC_TARGET),
                        )
                        self.assertEqual(targets, reference, (ms, state, gate))
                        if not flags & 1:
                            self.assertTrue(flags & 2, (ms, state, gate))
                    if ms == 120:
                        self.assertFalse(flags & 1)
                        if action in ("PTT", "CW"):
                            self.assertTrue(gate)
                    if ms > 250 and not (state or gate or tx or flags):
                        break
                else:
                    self.fail("did not return to unlocked RX")

    def test_split_keeps_rx_record_and_returns_to_rx_frequency(self):
        self.cat("FA014200000;MD02;FB014100000;ST1;")
        rx = self.ram(0xFF20CA, 90)
        self.assertNotEqual(rx, self.ram(0xFF2124, 90))
        self.chord("F", "AB", settle_ms=350)
        self.assertTrue(self.dsp().tx_active)
        self.assert_ram(0xFF20CA, rx)
        self.tap("CLAR")
        self.assertEqual(self.cat("FA;FB;ST;"), "FA014200000;FB014100000;ST1;")
        self.assert_ram(0xFF20CA, rx)
        # Stock tasks alternate both buffers in SPLIT. Sample when RX is selected.
        self.wait_until(
            lambda: not self._main_u8(0xFF2012) & 8 and self.ram(0xFF2070, 90) == rx,
            poll_ms=1,
            timeout_ms=100,
        )

    def test_5w_cw_carrier_swr_meter_zero_atas_bias_and_zero_fram_writes(self) -> None:
        self.assert_on_operating_screen()
        self.assertFalse(self.dsp().tx_active)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 0)

        self._seed_calibration()

        # Reference stock 5 W vs 10 W vs 50 W CW power targets on 20 m
        ref_bias_5w, ref_alc_5w = self._measure_stock_cw_targets(5)
        ref_bias_10w, ref_alc_10w = self._measure_stock_cw_targets(10)
        ref_bias_50w, ref_alc_50w = self._measure_stock_cw_targets(50)
        self.assertNotEqual((ref_bias_5w, ref_alc_5w), (ref_bias_10w, ref_alc_10w))
        self.assertNotEqual((ref_bias_5w, ref_alc_5w), (ref_bias_50w, ref_alc_50w))

        # Configure USB at 50 W with PO meter (0), then snapshot full 32 KiB FRAM
        self.cat("FA014200000;MD02;PC050;MS0;", wait_ms=200)
        self.assertEqual(self.cat("MD0;"), "MD02;")
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertEqual(self.cat("MS;"), "MS0;")
        fram_before = self.fram(0, 0x8000)

        # Feed synthetic forward/reflected power so SWR & PO bars are non-zero
        self.set_meters(fwd_power=0x80, rev_power=0x18)

        popup = self.panel_ram(0xFF2965)[0]
        # Start Quick Tune via [F] + [A/B]
        self.chord("F", "AB", settle_ms=350)

        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 3)
        self.assertTrue(self.dsp().tx_active)
        self.assertEqual(self.dsp().tx_mode_name, "CW-U")
        self.assertTrue(self.sim.status().tx_led)

        # Effective power targets MUST match 5 W CW (NOT 10 W and NOT 50 W!)
        qt_bias = self._main_u8(MAIN_TX_POWER_BIAS_B_TARGET)
        qt_alc = self._main_u8(MAIN_TX_POWER_ALC_TARGET)
        self.assertEqual(qt_bias, ref_bias_5w)
        self.assertEqual(qt_alc, ref_alc_5w)

        # ATAS motor voltage DAC MUST stay 0 (0 V DC on SO-239 coax!)
        self.assertEqual(self._main_u8(MAIN_RF_DAC_CH10_CACHE), 0)

        # Primary meter badge forced to SWR (low nibble == 2) + dual-tx-meter auto-pairs PO!
        meter_mode = self._main_u8(MAIN_PANEL_METER_MODE_BYTE)
        self.assertEqual(meter_mode & 0x0F, 2)
        self.assertEqual(self.panel_ram(0xFF2967)[0] & 15, 2)
        self.assertEqual(self.panel_ram(0xFF2965)[0], popup)
        self.assert_dual_tx_meter("PO", min_bar=1)

        # Tap any front-panel key ([F]) -> instant abort with NO F-LIST popup!
        self.tap("F", settle_ms=350)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 0)
        self.assertFalse(self.dsp().tx_active)
        self.assertFalse(self.sim.status().tx_led)
        self.assert_on_operating_screen()

        # Mode, power, meter, and full 32 KiB FRAM must be completely untouched
        self.assertEqual(self.cat("MD0;"), "MD02;")
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertEqual(self.cat("MS;"), "MS0;")
        self.assertEqual(self.fram(0, 0x8000), fram_before)
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)

    def test_aborts_on_vfo_dial_spin_ptt_and_ten_second_timeout(self) -> None:
        self.cat("FA014200000;MD02;PC050;", wait_ms=200)

        # 1. VFO dial spin aborts immediately
        self.chord("F", "AB", settle_ms=300)
        self.assertTrue(self.dsp().tx_active)
        self.turn_vfo(1, step_ms=60, settle_ms=350)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 0)
        self.assertFalse(self.dsp().tx_active)

        # 2. Mic PTT aborts Quick Tune cleanly
        self.chord("F", "AB", settle_ms=300)
        self.assertTrue(self.dsp().tx_active)
        self.ptt(True, settle_ms=150)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE) & 1, 0)
        self.ptt(False, settle_ms=350)
        self.assertFalse(self.dsp().tx_active)

        # 3. Hard 10-second auto-stop timer drops TX without any user input
        self.chord("F", "AB", settle_ms=300)
        self.assertTrue(self.dsp().tx_active)
        self.sim.step_ms(5000)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 3)
        self.assertTrue(self.dsp().tx_active)
        self.sim.step_ms(5500)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 0)
        self.assertFalse(self.dsp().tx_active)
        self.assertFalse(self.sim.status().tx_led)
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)

    def test_out_of_band_and_menu_screen_reject_tx(self) -> None:
        # 1. Out-of-band (15.000 MHz WWV) must reject cleanly with zero TX
        self.cat("FA015000000;MD02;", wait_ms=200)
        self.chord("F", "AB", settle_ms=350)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 0)
        self.assertFalse(self.dsp().tx_active)
        self.assertFalse(self.sim.status().tx_led)

        # 2. Inside numbered Menu (in-band 14.200 MHz) must not start TX
        self.cat("FA014200000;MD02;", wait_ms=200)
        self.long_hold("F", hold_ms=2200, settle_ms=200)
        self.assert_in_menu()
        self.chord("F", "AB", settle_ms=250)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 0)
        self.assertFalse(self.dsp().tx_active)
        if not self.on_operating_screen():
            self.tap("F", settle_ms=200)
        self.assert_on_operating_screen()
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)
