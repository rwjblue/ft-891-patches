"""Real-firmware dual-MCU acceptance tests for patches/quick-tune."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

MAIN_TX_POWER_BIAS_B_TARGET = 0xFF2401
MAIN_TX_POWER_ALC_TARGET = 0xFF2403
MAIN_RF_DAC_CH10_CACHE = 0xFF245F
MAIN_PANEL_METER_MODE_BYTE = 0xFF2C2E
MAIN_QT_ACTIVE = 0xFF9034
MAIN_QT_TICKS = 0xFF9032
QT_REPORT_TAG = 0x80
PANEL_OVERLAY_FLAGS = 0xFF2962
PANEL_METER_MODE = 0xFF2967
PANEL_TOP_CENTER = 0xFF29F3


def top_center(case: RadioTestCase) -> str | None:
    if case.panel_ram(PANEL_OVERLAY_FLAGS)[0] & 2:
        return case.panel_ram(PANEL_TOP_CENTER, 10).decode("ascii").strip()
    return None


class QuickTuneAcceptanceTests(RadioTestCase):
    patches = (
        "key-bus",
        "lifecycle-bus",
        "function-pages",
        "dual-tx-meter",
        "menu-bus",
        "tx-bus",
        "display-bus",
        "swr-meter",
        "quick-tune",
    )

    def _watch_rx(self, ms):
        for _ in range(ms):
            self.advance(1)
            self.assertEqual(self._main_u8(MAIN_QT_ACTIVE) & 3, 0)
            self.assertEqual(self._main_u8(0xFF2019) & 2, 0)  # CW carrier source
            self.assertEqual(self._main_u8(0xFF2018) & 0x4F, 0)  # MOX/REQ/VOX
            self.assertEqual(self._main_u8(0xFF201C) & 0x80, 0)  # TXW
            self.assertEqual(self._main_u8(0xFF23FC), 0)  # sequencer

    def test_old_chord_behaves_like_stack_without_quick_tune(self):
        def gesture():
            self.press("F", settle_ms=0)
            self._watch_rx(400)
            self.press("AB", settle_ms=0)
            self._watch_rx(150)
            self.release("AB", settle_ms=0)
            self._watch_rx(80)
            self.release("F", settle_ms=0)
            self._watch_rx(260)
            return self.lcd(), self.sim.fram_bytes(), self.cat("FA;FB;")

        observed = gesture()
        self.restore_baseline(self._session.boot_snapshot(self.patches[:-1])[0])
        self.assertEqual(gesture(), observed)

    def test_single_press_starts_before_release_and_does_not_retrigger(self):
        self.cat("FA014200000;MD02;")
        self.highlight_mod(b"QTUNE")
        before = self.sim.fram_bytes()
        self._watch_rx(500)  # highlighting alone is inert
        self.press("MULTI", settle_ms=0)
        for _ in range(150):
            self.advance(1)
            if self._main_u8(MAIN_QT_ACTIVE):
                break
        self.assert_ram(MAIN_QT_ACTIVE, b"\x03")
        self.assert_ram(0xFF9050, b"\0")  # MODS has relinquished input
        self.assert_on_operating_screen()
        self.advance(1400)
        self.assertTrue(self.dsp().tx_active)
        self.assertLess(int.from_bytes(self.ram(MAIN_QT_TICKS, 2)), 900)
        self.release("MULTI")
        self.assertTrue(self.dsp().tx_active)
        self.tap("MULTI")  # a new press aborts instead of toggling back on
        self.assertEqual(top_center(self), "CANCEL")
        self._watch_rx(300)
        self.assertEqual(self.sim.fram_bytes(), before)

    def test_abort_during_opening_press_does_not_restart(self):
        self.cat("FA014200000;MD02;")
        self.highlight_mod(b"QTUNE")
        self.press("MULTI", settle_ms=300)
        self.assertTrue(self.dsp().tx_active)
        keyed = self.sim.snapshot()
        for action in ("dial", "F", "AB"):
            with self.subTest(action=action):
                self.sim.restore(keyed)
                if action == "dial":
                    self.turn_vfo(1, settle_ms=350)
                else:
                    self.press(action, settle_ms=350)
                    self.assert_ram(MAIN_QT_ACTIVE, b"\0")
                    self.release(action)
                self._watch_rx(1100)
                self.release("MULTI")
                self._watch_rx(250)
                self.assert_on_operating_screen()

    def _main_u8(self, addr: int) -> int:
        return self.sim.read_main_ram_bytes(addr, 1)[0]

    def _measure_stock_cw_targets(self, watts: int) -> tuple[int, int]:
        """Measure actual CW bias & ALC targets via normal CW key-down."""
        # A burst across the mode change can return ?; after a power cycle,
        # leaving the radio on the startup band without CW break-in.
        for command in ("FA014200000;", "MD03;", f"PC{watts:03d};", "BI1;"):
            self.assertEqual(self.cat(command, wait_ms=200), "", command)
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

    def test_settings_menu_cat_and_corrupt_record(self):
        self.assert_cat("EX1911;EX1912;", "EX191105;EX19126;")
        for invalid in ("EX19115;", "EX191104;", "EX191111;", "EX19127;"):
            self.assert_cat(invalid, "?;")
        self.assert_cat("EX191110;EX19125;", "")
        fram = bytearray(self.sim.fram_bytes())
        fram[0x156:0x158] = bytes([0x9E, 3])
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.assert_cat("EX1911;EX1912;", "EX191110;EX19125;")
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu("18-03", editing=False)
        for number, title, reset in (
            (b"19-11", b"QTUNE PWR (W)", b"5"),
            (b"19-12", b"QTUNE TIME", b"AUTO"),
        ):
            self.turn_multi(1)
            row = 0xFF2A8C + 50 * self.ram(0xFF8CD7)[0]
            self.assertEqual(
                self.panel_ram(row, 30), number + b"MODS      " + title.ljust(15)
            )
            self.tap("MULTI")
            self.turn_multi(-1)
            self.tap("CLAR")
            self.assertEqual(self.panel_ram(row + 35, 10), reset.ljust(10))
            self.tap("MULTI")
        self.tap("F")
        self.assertFalse(self.dsp().tx_active)
        self.power_cycle()
        self.assert_cat("EX1911;EX1912;", "EX191105;EX19126;")
        fram[0x5B7B] ^= 1
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.assert_cat("EX1911;EX1912;", "EX191105;EX19126;")
        self.assert_fram(0x5B78, bytes(fram[0x5B78:0x5B7C]))

    def test_fixed_setting_from_previous_version_survives_upgrade(self):
        fram = bytearray(self.sim.fram_bytes())
        fram[0x5B78:0x5B7C] = bytes([0xA6, 8, 3, 0x7C])  # 2.4: 8 W, 10 s
        fram[0xE3] = 128
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.assert_cat("EX1911;EX1912;", "EX191108;EX19123;")
        self.cat("FA014200000;MD02;")
        self.set_meters(fwd_power=100, rev_power=0)
        self.start_quick_tune()
        self.advance(1500)
        self.assert_ram(MAIN_QT_ACTIVE, b"\x03")
        self.assertTrue(top_center(self).startswith("TUNE "))
        self.tap("MULTI")

    def test_configured_request_latches_both_limits(self):
        self._seed_calibration()
        reference = self._measure_stock_cw_targets(10)
        self.assert_cat("PC050;EX191110;EX19125;", "")
        self.start_quick_tune()
        self.assertEqual(top_center(self), "TUNE 20s")
        self.assert_cat("EX191105;EX19120;", "")
        self.assertGreater(int.from_bytes(self.ram(MAIN_QT_TICKS, 2)), 1500)
        self.assertEqual(
            (
                self._main_u8(MAIN_TX_POWER_BIAS_B_TARGET),
                self._main_u8(MAIN_TX_POWER_ALC_TARGET),
            ),
            reference,
        )
        self.tap("MULTI", settle_ms=400)
        self.start_quick_tune()
        self.assertEqual(top_center(self), "TUNE 2s")
        self.advance(2000)
        self.assertEqual(top_center(self), "TIMEOUT")
        self.assertFalse(self.dsp().tx_active)

    def test_abort_keeps_five_watt_targets_until_rx(self):
        self._seed_calibration()
        reference = self._measure_stock_cw_targets(5)
        self.assertNotEqual(reference, self._measure_stock_cw_targets(50))
        self.start_quick_tune()
        self.assert_ram(0xFF23FC, b"\x03")
        keyed = self.sim.snapshot()
        # read_main_ram excludes MMIO. Locate MAIN in the in-memory RadioSim
        # snapshot, then skip its 48 KiB RAM and 4 KiB extended I/O arrays.
        base = keyed.index(self.ram(0xFF2000, 64)) - 0x2000
        phdr = base + 0xC000 + 0x1000 + (0xFFFBA4 - 0xFFF000)
        self.assertTrue(keyed[phdr] & 4)
        for action in ("CLAR", "old chord", "PTT", "CW", "TX-REQ"):
            with self.subTest(action=action):
                self.sim.restore(keyed)
                if action == "PTT":
                    self.sim.set_ptt(mic=True)
                elif action in ("CW", "TX-REQ"):
                    self.sim.set_cw_key(dot=action == "CW", tx_req=action == "TX-REQ")
                else:
                    self.sim.key_down("F" if action == "old chord" else "CLAR")
                for ms in range(1000):
                    if action == "old chord" and ms == 60:
                        self.sim.key_down("AB")
                    if ms == 150:
                        self.sim.set_ptt()
                        self.sim.set_cw_key()
                        if action == "old chord":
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
        for command in ("FA014200000;", "MD02;", "FB014100000;", "ST1;"):
            self.assertEqual(self.cat(command, wait_ms=150), "", command)
        rx = self.ram(0xFF20CA, 90)
        self.assertNotEqual(rx, self.ram(0xFF2124, 90))
        self.start_quick_tune()
        self.assertTrue(self.dsp().tx_active)
        self.assert_ram(0xFF20CA, rx)
        self.tap("CLAR")
        self.assertEqual(self.cat("FA;"), "FA014200000;")
        self.assertEqual(self.cat("FB;"), "FB014100000;")
        self.assertEqual(self.cat("ST;"), "ST1;")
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

        # Configure USB at 50 W with PO meter (0), then snapshot full 32 KiB FRAM.
        # Send commands separately across the mode change: a multi-command CAT
        # burst can return ?; depending on stock CAT task phase alignment.
        for command in ("FA014200000;", "MD02;", "PC050;", "MS0;"):
            self.assertEqual(self.cat(command, wait_ms=200), "", command)
        self.assertEqual(self.cat("MD0;"), "MD02;")
        self.assertEqual(self.cat("PC;"), "PC050;")
        self.assertEqual(self.cat("MS;"), "MS0;")
        # Stock F-LIST navigation saves the last real page. Snapshot after it.
        popup = self.panel_ram(0xFF2965)[0]
        self.highlight_mod(b"QTUNE")
        fram_before = self.fram(0, 0x8000)
        writes_before = self.sim.status().fram_write_count

        # Feed synthetic forward/reflected power so SWR & PO bars are non-zero
        self.set_meters(fwd_power=0x80, rev_power=0x18)

        self.tap("MULTI", settle_ms=350)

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
        self.assertEqual(top_center(self), "AUTO 10s")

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
        self.assertEqual(self.sim.status().fram_write_count, writes_before)
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)

    def test_aborts_on_vfo_dial_spin_ptt_and_ten_second_timeout(self) -> None:
        self.cat("FA014200000;MD02;PC050;", wait_ms=200)

        # 1. VFO dial spin aborts immediately
        self.start_quick_tune()
        self.assertTrue(self.dsp().tx_active)
        self.turn_vfo(1, step_ms=60, settle_ms=350)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 0)
        self.assertFalse(self.dsp().tx_active)
        self.assertEqual(top_center(self), "CANCEL")

        # 2. Mic PTT aborts Quick Tune cleanly
        self.start_quick_tune()
        self.assertTrue(self.dsp().tx_active)
        self.ptt(True, settle_ms=250)
        self.assert_ram(MAIN_QT_ACTIVE, b"\x02")
        self.assertTrue(self.sim.status().tx_led)
        self.assertTrue(self.dsp().tx_active)
        self.assertEqual(top_center(self), "INTERRUPT")
        self.ptt(False, settle_ms=350)
        self.assertFalse(self.dsp().tx_active)

        # 3. Hard 10-second auto-stop timer drops TX without any user input
        self.start_quick_tune()
        self.assertTrue(self.dsp().tx_active)
        self.advance(5000)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 3)
        self.assertTrue(self.dsp().tx_active)
        self.assertEqual(top_center(self), "AUTO 5s")
        self.advance(4000)
        self.assertEqual(top_center(self), "AUTO 1s")
        self.assertTrue(self.dsp().tx_active)
        self.advance(850)
        self.assertEqual(self._main_u8(MAIN_QT_ACTIVE), 0)
        self.assertEqual(top_center(self), "TIMEOUT")
        self.assertFalse(self.dsp().tx_active)
        self.assertFalse(self.sim.status().tx_led)
        self.advance(1500)
        self.assertIsNone(top_center(self))
        self.assert_wdt_healthy(max_main_gap_ms=150, max_panel_gap_ms=25)

    def test_high_swr_abort_and_stock_warning_priority(self):
        self.cat("FA014200000;MD02;")
        self.set_meters(fwd_power=100, rev_power=10)
        self.start_quick_tune()
        self.set_meters(fwd_power=100, rev_power=90, settle_ms=150)
        self.assert_ram(MAIN_QT_ACTIVE, b"\0")
        self.assertEqual(top_center(self), "STOPPED")
        self.assertFalse(self.dsp().tx_active)

        # With no remaining RF, the genuine Hi-SWR flag can clear before the
        # 50 ms screen task can sample it. Hold just that stock latch in the
        # simulator while the stop notice is pending and let stock draw it.
        saved = self.sim.snapshot()
        flags = 0xFF2013
        offset = saved.index(self.ram(0xFF2000, 64)) + flags - 0xFF2000
        for _ in range(180):
            snapshot = bytearray(self.sim.snapshot())
            snapshot[offset] |= 0x10
            self.sim.restore(bytes(snapshot))
            self.advance(1)
            if top_center(self) == "Hi-SWR":
                break
        self.assertEqual(top_center(self), "Hi-SWR")
        self.assertTrue(self.ram(MAIN_QT_TICKS)[0] & QT_REPORT_TAG)
        self.advance(1600)
        self.assertIsNone(top_center(self))

    def test_out_of_band_and_menu_screen_reject_tx(self) -> None:
        # 1. Out-of-band (15.000 MHz WWV) must reject cleanly with zero TX
        for _ in range(5):
            self.cat("MD02;", wait_ms=150)
            self.cat("FA015000000;", wait_ms=150)
            if self.cat("FA;MD0;") == "FA015000000;MD02;":
                break
        else:
            self.fail("Could not establish FA015000000;MD02;")
        self.highlight_mod(b"QTUNE")
        self.press("MULTI", settle_ms=0)
        self._watch_rx(200)
        self.release("MULTI", settle_ms=0)
        self._watch_rx(300)
        self.assert_on_operating_screen()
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


class QuickTuneStockPanelTests(RadioTestCase):
    patches = (
        "key-bus",
        "lifecycle-bus",
        "function-pages",
        "menu-bus",
        "tx-bus",
        "display-bus",
        "swr-meter",
        "quick-tune",
    )

    def test_countdown_keeps_swr_visible_through_low_reading_then_restores_display(
        self,
    ):
        self.cat("FA014200000;MD02;MS0;")
        self.assert_cat("EX19123;", "")  # fixed 10 s
        idle_lcd = self.lcd()
        self.set_meters(fwd_power=100, rev_power=18)
        self.highlight_mod(b"QTUNE")
        self.assert_ram(MAIN_QT_TICKS, b"\0\0")
        writes = self.sim.status().fram_write_count
        self.tap("MULTI", settle_ms=350)
        self.assertEqual(top_center(self), "TUNE 10s")
        self.assertEqual(self.panel_ram(PANEL_METER_MODE)[0] & 0x1F, 0x12)
        self.set_meters(fwd_power=100, rev_power=0, settle_ms=200)
        self.assert_ram(MAIN_QT_ACTIVE, b"\x03")
        self.set_meters(fwd_power=100, rev_power=18, settle_ms=2850)
        self.assertEqual(top_center(self), "TUNE 7s")
        self.assertEqual(self.panel_ram(PANEL_METER_MODE)[0] & 0x1F, 0x12)
        self.tap("CLAR", settle_ms=350)
        self.assertEqual(top_center(self), "CANCEL")
        self.advance(1600)
        self.assertIsNone(top_center(self))
        self.assertEqual(self.lcd(), idle_lcd)
        self.assertEqual(self.sim.status().fram_write_count, writes)

    def test_power_cycle_clears_recent_stop_without_restart(self):
        self.cat("FA014200000;MD02;")
        self.start_quick_tune()
        self.tap("CLAR", settle_ms=350)
        self.assertEqual(top_center(self), "CANCEL")
        self.power_cycle()
        self.assert_ram(MAIN_QT_TICKS, b"\0\0")
        self.assert_ram(MAIN_QT_ACTIVE, b"\0")
        self.assertFalse(self.dsp().tx_active)
        self.assertIsNone(top_center(self))


class QuickTuneAutoTests(RadioTestCase):
    patches = QuickTuneStockPanelTests.patches
    auto = 0xFF9580

    @classmethod
    def stack_fram_setup(cls):
        def unity(fram):
            fram[0xE3] = 128  # synthetic unity correction on 20 m

        return unity, "qtune-auto-unity"

    def start_auto(self, reverse=20):
        self.cat("FA014200000;MD02;")
        self.set_meters(fwd_power=100, rev_power=reverse)
        self.start_quick_tune()
        self.assertEqual(top_center(self), "AUTO 10s")
        self.assert_ram(0xFF243B, bytes([100, reverse]))
        self.assert_ram(self.auto, b"\x01")

    def test_startup_then_fifty_full_low_intervals_on_two_requests(self):
        self.start_auto()
        for attempt in range(2):
            if attempt:
                self.start_quick_tune()
            self.assert_ram(self.auto + 7, b"\0")  # still in startup
            writes = self.sim.status().fram_write_count
            self.wait_until(
                lambda: self.ram(self.auto + 7) == b"\1", poll_ms=1, timeout_ms=700
            )
            self.assert_ram(self.auto + 8, bytes([15, 15]))
            self.advance(490)
            self.assert_ram(MAIN_QT_ACTIVE, b"\x03")
            self.advance(160)
            self.assertFalse(self.dsp().tx_active)
            self.assertEqual(top_center(self), "STABLE")
            self.assertEqual(self.sim.status().fram_write_count, writes)

    def test_fresh_pairs_and_gaps_not_meter_zeros(self):
        self.start_auto(50)  # flat 3:1
        self.advance(1100)
        self.assert_ram(MAIN_QT_ACTIVE, b"\x03")
        self.assert_ram(self.auto + 8, bytes(2))
        for forward, reverse in ((9, 0), (255, 0), (100, 21), (60, 0)):
            # A good dip, followed by a weak, clipped, >1.5 or collapsed pair.
            self.set_meters(fwd_power=100, rev_power=20, settle_ms=450)
            self.assert_ram(self.auto + 8, bytes([15, 15]))
            self.set_meters(fwd_power=forward, rev_power=reverse, settle_ms=60)
            self.assert_ram(0xFF243B, bytes([forward, reverse]))
            self.assert_ram(self.auto + 8, bytes(2))
            self.assert_ram(MAIN_QT_ACTIVE, b"\x03")
        # Zero reflected is legitimate with fresh, strong forward input.
        self.set_meters(fwd_power=100, rev_power=0, settle_ms=650)
        self.assertEqual(top_center(self), "STABLE")

    def test_drift_restarts_window_and_cat_edit_applies_next_time(self):
        self.start_auto(50)
        self.assert_cat("EX19123;", "")
        self.advance(500)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=350)
        self.set_meters(fwd_power=100, rev_power=0, settle_ms=300)
        self.assert_ram(MAIN_QT_ACTIVE, b"\x03")
        self.assert_ram(self.auto + 8, bytes([10, 10]))
        self.advance(350)
        self.assertEqual(top_center(self), "STABLE")
        self.start_quick_tune()
        self.advance(1200)
        self.assertTrue(top_center(self).startswith("TUNE "))
        self.tap("MULTI")


class QuickTuneSweepStackTests(RadioTestCase):
    patches = (
        *QuickTuneStockPanelTests.patches,
        "menu-favorites",
        "profiles",
        "dual-tx-meter",
        "scratch-bus",
        "swr-replay",
        "swr-sweep",
    )

    def test_tune_feedback_coexists_with_profiles_and_does_not_leak_into_sweep(self):
        fram = bytearray(self.sim.fram_bytes())
        fram[0xE3] = 128  # synthetic SWR scale, not a calibration recommendation
        fram[0x5800:0x5804] = bytes(
            [0x46, 0xCF, 0x84, 0xCA]
        )  # FAV B = 16-01 HF SSB PWR
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.open_profiles()
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P1:SSB", board="panel")
        # Order and verify the setup after saving the profile.
        self.cat("FA014200000;", wait_ms=200)
        self.cat("MD02;MS0;")
        self.assertEqual(self.cat("FA;"), "FA014200000;")
        self.set_meters(fwd_power=100, rev_power=18)
        self.start_quick_tune()
        self.assertEqual(top_center(self), "AUTO 10s")
        self.assert_dual_tx_meter("PO", min_bar=1)
        self.tap("CLAR", settle_ms=180)
        self.assertEqual(top_center(self), "CANCEL")
        self.chord("F", "B", settle_ms=150)
        self.assert_toast("HF SSB PWR", board="panel")
        self.assertTrue(self.ram(MAIN_QT_TICKS)[0] & QT_REPORT_TAG)
        self.assertIsNone(
            top_center(self)
        )  # Favorites takes priority over a pending notice
        self.tap("F")  # dismiss Favorites without editing a setting
        self.assertEqual(self.cat("FA;"), "FA014200000;")
        self.highlight_mod(b"SWEEP")
        self.press("MULTI", settle_ms=110)
        self.release("MULTI", settle_ms=1)
        self.wait_until(lambda: self.ram(MAIN_QT_ACTIVE) == b"\x07", poll_ms=2)
        self.assertFalse(self.ram(MAIN_QT_TICKS)[0] & QT_REPORT_TAG)
        self.wait_until(lambda: self.ram(0xFF9092) == b"\x08", timeout_ms=12000)
        self.advance(250)
        self.assertEqual(self.panel_ram(0xFF2A1B, 5), b"SPLT1")  # Sweep review
        self.assert_ram(MAIN_QT_ACTIVE, b"\0")
        self.assert_ram(MAIN_QT_TICKS, b"\0\0")
        self.assertFalse(self.dsp().tx_active)
        self.tap("F")  # review -> MODS
        self.assertEqual(self.panel_ram(0xFF2A1C, 4), b"MODS")
        self.long_hold("F")
        self.assert_on_operating_screen()
        self.assertIsNone(top_center(self))
