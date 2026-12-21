"""Dual-MCU RadioSim acceptance tests for FT-891 SWR Audio Tone (swr-tone)."""

from __future__ import annotations

from tools.acceptance import UPSTREAM_RECOMMENDED, RadioTestCase

MAIN_SIDETONE_ACTIVE_FLAGS = 0xFF2042
MAIN_TICK_ELAPSED_DELTA = 0xFF23C6
MAIN_TX_RX_SEQ_STATE = 0xFF23FC
MAIN_AUDIO_DAC_CH8_CACHE = 0xFF2455
MAIN_SCALE_MID = 0xFF8C7B
MAIN_ST_RAM_MAGIC = 0xFF900C
MAIN_ST_ENABLED = 0xFF900E
MAIN_ST_TOAST_TICKS = 0xFF900F
MAIN_ST_STATE = 0xFF9010
MAIN_TXB_ACTIVE = 0xFF9034
MAIN_SWEEP_PHASE = 0xFF9092

FRAM_ST_BASE = 0x5B64
ST_FRAM_MAGIC = 0x53

IO_PHDR = 0xFFFBA4
IO_TIER_3 = 0xFFFFF4

QT_SWEEP_STACK = (
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "tx-bus",
    "display-bus",
    "scratch-bus",
    "swr-meter",
    "swr-replay",
    "quick-tune",
    "swr-sweep",
    "menu-bus",
    "swr-tone",
)

FULL_LOCAL_STACK = (
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "tx-bus",
    "display-bus",
    "badge-bus",
    "menu-favorites",
    "scratch-bus",
    "swr-meter",
    "swr-replay",
    "quick-tune",
    "swr-sweep",
    "menu-bus",
    "scope-auto-level",
    "swr-tone",
)


class _SwrToneBase(RadioTestCase):
    @classmethod
    def stack_fram_setup(cls):
        def _seed_fram(fram: bytearray) -> None:
            # Distinct synthetic 5/10/20/50/100 W curves & unity Q7 scale (128).
            for band in range(12):
                offset = 0x5A + 15 * band
                fram[offset : offset + 15] = bytes(
                    [0xC0] * 3 + [0x90] * 3 + [0x60] * 3 + [0x40] * 3 + [0x20] * 3
                )
            fram[0xE3] = 128

        return _seed_fram, "swr-tone-scale-128"

    def _u8(self, addr: int) -> int:
        return self.ram(addr, 1)[0]

    def _set_main_ram(self, addr: int, data: bytes) -> None:
        snapshot = bytearray(self.sim.snapshot())
        base = 0xFF2000
        block = self.ram(base, 0x600)
        self.assertEqual(snapshot.count(block), 1)
        pos = snapshot.index(block) + addr - base
        snapshot[pos : pos + len(data)] = data
        self.sim.restore(bytes(snapshot))
        self.assert_ram(addr, data)

    def _setup_usb_20m(self) -> None:
        for cmd in ("FA014200000;", "MD02;", "ML0000;", "EX0504050;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)

    def _toggle_swr_tone(self, *, expect_enabled: int) -> None:
        self.chord("F", "A_TO_M", pre_ms=350, key_ms=120, settle_ms=150)
        self.assert_ram(MAIN_ST_ENABLED, bytes([expect_enabled]))
        self.assert_fram(FRAM_ST_BASE, bytes([ST_FRAM_MAGIC, expect_enabled]))

    def _start_quick_tune(self) -> None:
        self.highlight_mod(b"QTUNE")
        self.press("MULTI", settle_ms=0)
        self.wait_until(
            lambda: (
                self._u8(MAIN_TXB_ACTIVE) == 3 and self._u8(MAIN_TX_RX_SEQ_STATE) == 3
            ),
            timeout_ms=600,
            poll_ms=5,
            description="Quick Tune active TX",
        )
        self.release("MULTI", settle_ms=120)

    def _assert_clean_stopped(self, *, expected_rx_dac: int | None = None) -> None:
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.wait_until(
            lambda: (
                self._u8(MAIN_ST_STATE) == 0
                and (self.sim.main_io_shadow(IO_TIER_3) & 1) == 0
                and (self._u8(MAIN_SIDETONE_ACTIVE_FLAGS) & 0x20) == 0
            ),
            timeout_ms=250,
            poll_ms=5,
            description="SWR tone STOPPING failsafe restored TPU3 cleanly",
        )
        if expected_rx_dac is not None:
            self.wait_until(
                lambda: self._u8(MAIN_TX_RX_SEQ_STATE) == 0,
                timeout_ms=600,
                poll_ms=10,
                description="TX sequencer returned to RX idle",
            )
            self.advance(20)
            self.assertEqual(self._u8(MAIN_AUDIO_DAC_CH8_CACHE), expected_rx_dac)


class SwrToneAcceptanceTests(_SwrToneBase):
    patches = QT_SWEEP_STACK

    def test_default_off_toggle_toast_and_fram_persistence(self) -> None:
        self._setup_usb_20m()
        self.assert_ram(MAIN_ST_RAM_MAGIC, b"ST")
        self.assert_ram(MAIN_ST_ENABLED, b"\x00")

        # Default OFF: Quick Tune transmits completely silently.
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self._start_quick_tune()
        for _ in range(120):
            self.advance(5)
            self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.tap("MULTI", settle_ms=100)

        # While Quick Tune's 1.5 s CANCEL banner (payload[7] bit 1) is up,
        # Display Bus Slot 3 yields cleanly, then displays once CANCEL clears.
        self._toggle_swr_tone(expect_enabled=1)
        self.assert_no_toast(board="panel")
        self.wait_until(
            lambda: self.toast(board="panel") is not None,
            timeout_ms=1800,
            poll_ms=50,
            description="SWR TONE ON toast appears after CANCEL clears",
        )
        self.assert_toast("SWR TONE", board="panel")
        self.assert_toast("ON", board="panel")

        # Toast expires naturally after 1.5 s.
        self.wait_until(
            lambda: self.toast(board="panel") is None,
            timeout_ms=2200,
            poll_ms=50,
            description="SWR TONE ON toast expiry",
        )

        # Survives power cycle ON.
        self.power_cycle()
        self.assert_ram(MAIN_ST_ENABLED, b"\x01")
        self.assert_fram(FRAM_ST_BASE, bytes([ST_FRAM_MAGIC, 1]))

        # Toggle OFF: OFF toast displays immediately in clean RX and expires while disabled.
        self._toggle_swr_tone(expect_enabled=0)
        self.assert_toast("SWR TONE", board="panel")
        self.assert_toast("OFF", board="panel")
        self.wait_until(
            lambda: self.toast(board="panel") is None,
            timeout_ms=2200,
            poll_ms=50,
            description="SWR TONE OFF toast expiry",
        )

        # Survives power cycle OFF.
        self.power_cycle()
        self.assert_ram(MAIN_ST_ENABLED, b"\x00")
        self.assert_wdt_healthy()

    def test_menu_edit_leaves_swr_tone_chord_working_and_menu_guarded(self) -> None:
        self._setup_usb_20m()
        self.edit_menu_setting_and_exit()

        # [F]+[A>M] toggles ON and OFF cleanly with sticky radio_mode_flags == 0x02.
        self._toggle_swr_tone(expect_enabled=1)
        self.assert_toast("SWR TONE", board="panel")
        self._toggle_swr_tone(expect_enabled=0)

        # Active Menu (0x0a) and Menu edit (0x0e) must block [F]+[A>M] toggling.
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(editing=False)
        self.chord("F", "A_TO_M", pre_ms=350, key_ms=120, settle_ms=150)
        self.assert_ram(MAIN_ST_ENABLED, b"\x00")
        if not self.menu_state().open:
            self.long_hold("F", hold_ms=2250)
            self.assert_in_menu(editing=False)
        self.tap("MULTI")
        self.assert_in_menu(editing=True)
        self.chord("F", "A_TO_M", pre_ms=350, key_ms=120, settle_ms=150)
        self.assert_ram(MAIN_ST_ENABLED, b"\x00")
        if self.menu_state().editing:
            self.tap("MULTI")
        if self.menu_state().open:
            self.tap("F")
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

    def test_quick_tune_falling_pitch_usb_moni_off_and_beep_volume(self) -> None:
        self._setup_usb_20m()
        # Capture stock RX audio DAC ch 8 value before any key beep (ML1 default 50 -> 30).
        stock_rx_dac = self._u8(MAIN_AUDIO_DAC_CH8_CACHE)
        self.assertGreater(stock_rx_dac, 0)

        # Set Menu 05-04 GENERAL BEEP LEVEL = 100 (distinct from stock RX monitor level 50).
        self.assertEqual(self.cat("EX0504100;", wait_ms=150), "")
        self._toggle_swr_tone(expect_enabled=1)
        self.advance(200)

        # Start at 3.0:1 (fwd=100, rev=50 -> 804 Hz) in USB with MONI=OFF.
        self.set_meters(fwd_power=100, rev_power=50, settle_ms=0)
        self._start_quick_tune()

        # Verify exact falling pitch curve and Menu 05-04 volume tracking.
        phdr_before = self.sim.main_io_shadow(IO_PHDR)
        self.wait_until(
            lambda: self.sim.status().sidetone_hz == 804,
            timeout_ms=300,
            poll_ms=5,
            description="Quick Tune fresh start at 3.0:1 -> 804 Hz",
        )
        dac_at_100 = self._u8(MAIN_AUDIO_DAC_CH8_CACHE)
        self.assertGreater(dac_at_100, stock_rx_dac)
        # Never modifies stock speaker mute GPIO (io_phdr bit 4).
        self.assertEqual(self.sim.main_io_shadow(IO_PHDR) & 0x10, phdr_before & 0x10)

        # Step through 2.0:1 -> 1.5:1 -> 1.0:1 (reflected == 0 IS audible at 480 Hz).
        for fwd, rev, expected_hz in (
            (120, 40, 621),
            (100, 20, 546),
            (100, 0, 480),
        ):
            self.set_meters(fwd_power=fwd, rev_power=rev, settle_ms=0)
            self.wait_until(
                lambda hz=expected_hz: self.sim.status().sidetone_hz == hz,
                timeout_ms=350,
                poll_ms=5,
                description=f"Quick Tune slew to {expected_hz} Hz (fwd={fwd}, rev={rev})",
            )

        # Pressing [F] during active Quick Tune aborts TX without toggling SWR Tone.
        self.press("F", settle_ms=100)
        self.assertEqual(self._u8(MAIN_TXB_ACTIVE) & 3, 0)
        self.release("F", settle_ms=50)
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)
        self.assert_ram(MAIN_ST_ENABLED, b"\x01")
        self.assert_fram(FRAM_ST_BASE, bytes([ST_FRAM_MAGIC, 1]))

        # Menu 05-04 = 0 silences DAC ch 8 cleanly while tone runs, then restores RX DAC.
        self.assertEqual(self.cat("EX0504000;", wait_ms=150), "")
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self._start_quick_tune()
        self.wait_until(
            lambda: self.sim.status().sidetone_hz == 546,
            timeout_ms=300,
            poll_ms=5,
            description="Quick Tune active with 05-04 = 0",
        )
        self.assertEqual(self._u8(MAIN_AUDIO_DAC_CH8_CACHE), 0)
        self.press("MULTI", settle_ms=0)
        self.wait_until(
            lambda: (self._u8(MAIN_TXB_ACTIVE) & 3) == 0,
            timeout_ms=250,
            poll_ms=1,
            description="Quick Tune cancel with 05-04 = 0",
        )
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.release("MULTI", settle_ms=120)
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)
        self.assert_wdt_healthy()

    def test_quick_tune_fault_invalid_cancel_timeout_and_ptt_silence(self) -> None:
        self._setup_usb_20m()
        stock_rx_dac = self._u8(MAIN_AUDIO_DAC_CH8_CACHE)
        self.assertEqual(self.cat("EX0504100;", wait_ms=150), "")
        self._toggle_swr_tone(expect_enabled=1)
        self.advance(200)

        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self._start_quick_tune()
        self.wait_until(
            lambda: self.sim.status().sidetone_hz == 546,
            timeout_ms=300,
            poll_ms=5,
            description="Quick Tune playing 546 Hz",
        )
        playing = self.sim.snapshot()

        # 1. Weak forward (fwd < 10) -> immediate silence
        self.set_meters(fwd_power=9, rev_power=0, settle_ms=25)
        self.assertEqual(self.sim.status().sidetone_hz, 0)

        # 2. Clipped ADC (fwd == 255 and rev == 255) -> immediate silence
        for fwd, rev in ((255, 20), (100, 255)):
            self.sim.restore(playing)
            self.set_meters(fwd_power=fwd, rev_power=rev, settle_ms=25)
            self.assertEqual(self.sim.status().sidetone_hz, 0)

        # 3. Erased/invalid band scale (0 and 255) -> immediate silence
        for bad_scale in (0, 255):
            self.sim.restore(playing)
            self._set_main_ram(MAIN_SCALE_MID, bytes([bad_scale]))
            self.advance(5)
            self.assertEqual(self.sim.status().sidetone_hz, 0)

        # 4. Stale tick (tick_elapsed_delta >= 150) -> immediate silence
        self.sim.restore(playing)
        self._set_main_ram(MAIN_TICK_ELAPSED_DELTA, bytes([150]))
        self.advance(2)
        self.assertEqual(self.sim.status().sidetone_hz, 0)

        # 5. HI-SWR (>= 5.0:1 -> stock swr_display_flags bit 3) -> immediate silence
        self.sim.restore(playing)
        self.set_meters(fwd_power=100, rev_power=70, settle_ms=30)
        self.assertEqual(self.sim.status().sidetone_hz, 0)

        # 6. Competing MIC PTT -> immediate silence & clean restore
        self.sim.restore(playing)
        self.ptt(True, settle_ms=50)
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.ptt(False, settle_ms=200)
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)

        # 7. Cancel via MULTI -> immediate 0 ms same-pass silence & clean restore
        self.sim.restore(playing)
        self.press("MULTI", settle_ms=0)
        self.wait_until(
            lambda: (self._u8(MAIN_TXB_ACTIVE) & 3) == 0,
            timeout_ms=250,
            poll_ms=1,
            description="Quick Tune cancel via MULTI",
        )
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.release("MULTI", settle_ms=120)
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)

        # 8. 10 s Quick Tune timeout -> immediate silence & clean restore
        self.sim.restore(playing)
        self.wait_until(
            lambda: (self._u8(MAIN_TXB_ACTIVE) & 3) == 0,
            timeout_ms=11_000,
            poll_ms=50,
            description="Quick Tune 10 s timeout",
        )
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)
        self.assert_wdt_healthy()

    def test_swr_sweep_live_dip_chirps_gaps_abort_and_frozen_review_silence(
        self,
    ) -> None:
        self._setup_usb_20m()
        stock_rx_dac = self._u8(MAIN_AUDIO_DAC_CH8_CACHE)
        self.assertEqual(self.cat("EX0504100;", wait_ms=150), "")
        self._toggle_swr_tone(expect_enabled=1)
        self.advance(200)

        self.highlight_mod(b"SWEEP")
        self.press("MULTI", settle_ms=110)
        self.release("MULTI", settle_ms=1)

        # Feed a synthetic V-shaped SWR dip across the 41-point sweep, including
        # a reflected == 0 gap near the middle.
        chirp_by_freq: dict[int, int] = {}
        saw_gap_silent = False
        saw_inter_point_silent = False
        gap_hz = 14_200_000

        def rev_for_freq(hz: int) -> int:
            if hz == gap_hz:
                return 0  # gap must stay silent in SWR Sweep!
            dist = abs(hz - 14_200_000)
            if dist <= 15_000:
                return 14  # ~1.3:1 (low pitch)
            if dist <= 45_000:
                return 25  # ~1.7:1 (mid pitch)
            return 42  # ~2.5:1 (higher pitch, < 3.0:1)

        for _ in range(1800):
            phase = self._u8(MAIN_SWEEP_PHASE)
            if phase == 8:  # RESULT (frozen review)
                break
            tx_hz = int.from_bytes(self.ram(0xFF23A6, 4))
            self.set_meters(fwd_power=100, rev_power=rev_for_freq(tx_hz), settle_ms=0)
            self.advance(5)
            hz = self.sim.status().sidetone_hz
            if phase in (5, 6, 2) and hz == 0:
                saw_inter_point_silent = True
            if phase == 4 and tx_hz == gap_hz:
                self.assertEqual(hz, 0)
                saw_gap_silent = True
            elif hz > 0:
                chirp_by_freq[tx_hz] = hz

        self.assertEqual(self._u8(MAIN_SWEEP_PHASE), 8)
        self.assertTrue(saw_inter_point_silent)
        self.assertTrue(saw_gap_silent)
        self.assertNotIn(gap_hz, chirp_by_freq)

        # Verify pitch actually dipped near 14.200 MHz vs edges!
        dip_pitches = [
            hz for f, hz in chirp_by_freq.items() if abs(f - 14_200_000) <= 15_000
        ]
        edge_pitches = [
            hz for f, hz in chirp_by_freq.items() if abs(f - 14_200_000) > 45_000
        ]
        self.assertTrue(dip_pitches and edge_pitches)
        self.assertLess(max(dip_pitches), min(edge_pitches))

        # Frozen review: scrolling MULTI cursor stays completely silent!
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)
        for steps in (3, -5, 4):
            self.turn_multi(steps, settle_ms=100)
            self.assertEqual(self.sim.status().sidetone_hz, 0)

        # Start a second sweep directly from frozen review (MULTI push) and verify
        # pause & clipped rev==255 abort silence.
        self.press("MULTI", settle_ms=110)
        self.release("MULTI", settle_ms=1)
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self.wait_until(
            lambda: self.sim.status().sidetone_hz == 546,
            timeout_ms=1000,
            poll_ms=5,
            description="SWR Sweep chirp active",
        )
        sweep_active = self.sim.snapshot()

        # Pause with MULTI -> immediate 0 ms same-pass silence & clean restore
        self.press("MULTI", settle_ms=0)
        self.wait_until(
            lambda: (self._u8(MAIN_TXB_ACTIVE) & 3) == 0,
            timeout_ms=250,
            poll_ms=1,
            description="SWR Sweep pause via MULTI",
        )
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.release("MULTI", settle_ms=120)
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)

        # Clipped reflected == 255 -> immediate silence & clean restore
        self.sim.restore(sweep_active)
        self.set_meters(fwd_power=100, rev_power=255, settle_ms=15)
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)
        self.assert_wdt_healthy()

    def test_stock_rx_key_beeps_and_cw_sidetone_non_interference(self) -> None:
        self._setup_usb_20m()
        self._toggle_swr_tone(expect_enabled=1)
        self.advance(200)

        # Stock CW TX sidetone plays normal CW pitch (700 Hz default) cleanly when swr-tone is ON.
        for cmd in ("FA014050000;", "MD03;", "BI1;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        self.cw_key(dot=True, settle_ms=120)
        cw_hz = self.sim.status().sidetone_hz
        self.assertGreater(cw_hz, 0)
        self.assertNotEqual(cw_hz, 480)
        # Our state machine stayed completely IDLE during normal CW TX!
        self.assert_ram(MAIN_ST_STATE, b"\x00")
        self.cw_key(dot=False, settle_ms=500)
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.assert_wdt_healthy()

    def test_menu_1902_and_cat_ex1902_sync_with_chord_and_persist(self) -> None:
        self.assertEqual(self.cat("EX1902;"), "EX19020;")
        self.assertEqual(self.cat("EX19022;"), "?;")

        # Enable via CAT EX19021; -> persists across power cycle
        self.assertEqual(self.cat("EX19021;"), "")
        self.assertEqual(self.cat("EX1902;"), "EX19021;")
        self.assert_ram(MAIN_ST_ENABLED, b"\x01")
        self.assert_fram(FRAM_ST_BASE, bytes([ST_FRAM_MAGIC, 1]))
        self.power_cycle()
        self.assertEqual(self.cat("EX1902;"), "EX19021;")

        # [F]+[A>M] toggles OFF, immediately reflected in CAT EX1902;
        self._toggle_swr_tone(expect_enabled=0)
        self.assertEqual(self.cat("EX1902;"), "EX19020;")

        # Open Menu 19-02, toggle ON via Menu UI, commit, and verify persistence
        fram = bytearray(self.sim.fram_bytes())
        fram[0x0156] = 0x9E  # 18-03
        fram[0x0157] = 3
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.long_hold("F", hold_ms=2250)
        self.turn_multi(1)  # 19-02
        row = self.ram(0xFF8CD7, 1)[0]
        raw = self.panel_ram(0xFF2A8C + row * 50, 50)
        self.assertEqual(raw[0:5], b"19-02")
        self.assertEqual(raw[5:15], b"MODS      ")
        self.assertEqual(raw[15:30], b"SWR TONE       ")
        self.assertEqual(raw[35:45], b"OFF       ")
        self.tap("MULTI")
        self.turn_multi(1)
        self.assertEqual(self.panel_ram(0xFF2A8C + row * 50 + 35, 10), b"ON        ")
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()
        self.power_cycle()
        self.assertEqual(self.cat("EX1902;"), "EX19021;")
        self.assert_ram(MAIN_ST_ENABLED, b"\x01")
        self.assert_wdt_healthy()


class SwrToneLocalFullStackAcceptanceTests(_SwrToneBase):
    patches = FULL_LOCAL_STACK

    def test_full_local_stack_with_favorites_scope_quick_tune_and_sweep(self) -> None:
        self._setup_usb_20m()
        stock_rx_dac = self._u8(MAIN_AUDIO_DAC_CH8_CACHE)
        self._toggle_swr_tone(expect_enabled=1)
        self.assert_toast("SWR TONE", board="panel")

        # Quick Tune in full local stack plays live falling pitch cleanly.
        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self._start_quick_tune()
        self.wait_until(
            lambda: self.sim.status().sidetone_hz == 546,
            timeout_ms=300,
            poll_ms=5,
            description="Full local stack Quick Tune SWR tone at 546 Hz",
        )
        self.press("MULTI", settle_ms=0)
        self.wait_until(
            lambda: (self._u8(MAIN_TXB_ACTIVE) & 3) == 0,
            timeout_ms=250,
            poll_ms=1,
            description="Full local stack Quick Tune cancel",
        )
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.release("MULTI", settle_ms=120)
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)
        self.assert_wdt_healthy()


class SwrToneRecommendedPackAcceptanceTests(_SwrToneBase):
    patches = FULL_LOCAL_STACK
    upstream_patches = UPSTREAM_RECOMMENDED

    def test_full_stack_with_upstream_recommended_pack(self) -> None:
        self._setup_usb_20m()
        stock_rx_dac = self._u8(MAIN_AUDIO_DAC_CH8_CACHE)
        self._toggle_swr_tone(expect_enabled=1)
        self.assert_toast("SWR TONE", board="panel")

        self.set_meters(fwd_power=100, rev_power=20, settle_ms=0)
        self._start_quick_tune()
        self.wait_until(
            lambda: self.sim.status().sidetone_hz == 546,
            timeout_ms=300,
            poll_ms=5,
            description="Recommended Pack + full stack Quick Tune SWR tone at 546 Hz",
        )
        self.press("MULTI", settle_ms=0)
        self.wait_until(
            lambda: (self._u8(MAIN_TXB_ACTIVE) & 3) == 0,
            timeout_ms=250,
            poll_ms=1,
            description="Recommended Pack Quick Tune cancel",
        )
        self.assertEqual(self.sim.status().sidetone_hz, 0)
        self.release("MULTI", settle_ms=120)
        self._assert_clean_stopped(expected_rx_dac=stock_rx_dac)
        self.assert_wdt_healthy()
