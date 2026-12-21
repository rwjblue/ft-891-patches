"""Dual-MCU RadioSim acceptance tests for FT-891 Eco Backlight Dimming (eco-dim)."""

from __future__ import annotations

from tools.acceptance import RadioTestCase

# MAIN RAM addresses
MAIN_CONTRAST_LCD = 0xFF8D8C
MAIN_LED_KEY = 0xFF8D8B
MAIN_SWR_DISPLAY_FLAGS = 0xFF2013
MAIN_RX_BUSY_FLAGS = 0xFF2017
MAIN_APO_BANNER_FLAGS = 0xFF2025
MAIN_TX_RX_SEQ_STATE = 0xFF23FC
MAIN_PAYLOAD_BYTE4 = 0xFF2498
MAIN_PAYLOAD_BYTE5 = 0xFF2499
MAIN_PAYLOAD_BYTE170 = 0xFF253E

MAIN_ECO_IDLE_TICKS = 0xFF9058
MAIN_ECO_MAGIC = 0xFF905A
MAIN_ECO_PRESET = 0xFF905B
MAIN_ECO_STAGE = 0xFF905C
MAIN_ECO_FLAGS = 0xFF908A

FRAM_ECO_BASE = 0x5B66

# PANEL RAM addresses
PANEL_OP_BYTE4 = 0xFF295F
PANEL_OP_BYTE5 = 0xFF2960
PANEL_OP_BYTE170 = 0xFF2A05
PANEL_PWM_CH3_CACHE = 0xFF2D22
PANEL_PWM_TMR1_CACHE = 0xFF2D23
PANEL_PWM_TMR0_CACHE = 0xFF2D24


class _EcoDimHelpers(RadioTestCase):
    @classmethod
    def stack_fram_setup(cls):
        def _seed_fram(fram: bytearray) -> None:
            # Synthetic SWR calibration table so stock meter_update_swr triggers HI-SWR.
            for band in range(12):
                offset = 0x5A + 15 * band
                fram[offset : offset + 15] = bytes(
                    [0xC0] * 3 + [0x90] * 3 + [0x60] * 3 + [0x40] * 3 + [0x20] * 3
                )
            fram[0xE3] = 128

        return _seed_fram, "eco-dim-swr-cal"

    def _u8(self, addr: int) -> int:
        return self.ram(addr, 1)[0]

    def _p8(self, addr: int) -> int:
        return self.panel_ram(addr, 1)[0]

    def _set_main_ram(self, addr: int, data: bytes) -> None:
        snapshot = bytearray(self.sim.snapshot())
        base = 0xFF2000
        block = self.ram(base, 0x600)
        self.assertEqual(snapshot.count(block), 1)
        pos = snapshot.index(block) + addr - base
        snapshot[pos : pos + len(data)] = data
        self.sim.restore(bytes(snapshot))
        self.assert_ram(addr, data)

    def _set_active_levels(
        self, contrast: int = 8, key: int = 6, lcd: int = 10, led: int = 7
    ) -> None:
        for item, val in (
            ("0201", contrast),
            ("0202", key),
            ("0203", lcd),
            ("0204", led),
        ):
            self.assertEqual(self.cat(f"EX{item}{val:02d};", wait_ms=150), "")
        self.assertEqual(self._u8(MAIN_CONTRAST_LCD), (contrast << 4) | lcd)
        self.assertEqual(self._u8(MAIN_LED_KEY), (led << 4) | key)

    def _select_eco_preset(self, steps_from_current: int) -> None:
        self.highlight_mod(b"ECO  ")
        self.tap("MULTI", settle_ms=260)
        if steps_from_current != 0:
            self.turn_multi(steps_from_current, settle_ms=200)
        self.tap("MULTI", settle_ms=300)


class EcoDimAcceptanceTests(_EcoDimHelpers):
    """Full MAIN + PANEL eco-dim stack with softkey-pages, menu-favorites, and quick-tune."""

    patches = (
        "key-bus",
        "lifecycle-bus",
        "function-pages",
        "softkey-pages",
        "menu-favorites",
        "tx-bus",
        "display-bus",
        "swr-meter",
        "quick-tune",
        "menu-bus",
        "eco-dim",
    )

    def test_auto_dim_progression_fram_persistence_and_power_cycle(self) -> None:
        self.assert_on_operating_screen()
        self._set_active_levels(contrast=8, key=6, lcd=10, led=7)

        # Fresh boot defaults to OFF (preset 0), Active (stage 0), no FRAM write yet.
        self.assertEqual(self._u8(MAIN_ECO_MAGIC), 0x45)
        self.assertEqual(self._u8(MAIN_ECO_PRESET), 0)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)

        # Configure 15s via F -> MODS -> ECO -> turn +1 -> MULTI tap.
        self._select_eco_preset(1)
        self.assert_on_operating_screen()
        self.assertEqual(self._u8(MAIN_ECO_PRESET), 1)
        self.assert_fram(FRAM_ECO_BASE, bytes([0x45, 0x01, 0x00, 0xFE]))

        # Advance past 15s -> Stage 1 (Dim: min(user, 1), byte 170 == 0, PANEL caches == 1).
        self.sim.step_ms(16000)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 1)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE4), 0x81)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE5), 0x71)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE170), 0x00)
        self.assertEqual(self._p8(PANEL_OP_BYTE170), 0x00)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 1)
        self.assertEqual(self._p8(PANEL_PWM_TMR1_CACHE), 1)
        self.assertEqual(self._p8(PANEL_PWM_TMR0_CACHE), 7)

        # Advance another 15s (total > 30s) -> Stage 2 (Off: nibbles 1, byte 170 == 0x03).
        self.sim.step_ms(16000)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE4), 0x81)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE5), 0x11)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE170), 0x03)
        self.assertEqual(self._p8(PANEL_OP_BYTE170), 0x03)
        # Patched PANEL stopped ch3 and TMR1 cleanly to 0%, keeping TX/BUSY LED at 1.
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 0)
        self.assertEqual(self._p8(PANEL_PWM_TMR1_CACHE), 0)
        self.assertEqual(self._p8(PANEL_PWM_TMR0_CACHE), 1)

        # Stock saved RAM settings must remain untouched!
        self.assertEqual(self._u8(MAIN_CONTRAST_LCD), 0x8A)
        self.assertEqual(self._u8(MAIN_LED_KEY), 0x76)

        # Power cycle always boots awake with saved 15s preset restored from FRAM!
        self.power_cycle()
        self.assertEqual(self._u8(MAIN_ECO_PRESET), 1)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.assertEqual(self._u8(MAIN_CONTRAST_LCD), 0x8A)
        self.assertEqual(self._u8(MAIN_LED_KEY), 0x76)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 10)
        self.assertEqual(self._p8(PANEL_PWM_TMR1_CACHE), 6)

    def test_cat_poll_and_smeter_immunity(self) -> None:
        self._set_active_levels(contrast=8, key=6, lcd=10, led=7)
        self._select_eco_preset(1)  # 15s

        # Poll CAT FA;/IF;/SM0; and vary S-meter + AF pot continuously over 33 seconds.
        for i in range(11):
            self.set_meters(smeter=20 + (i % 5) * 30)
            self.sim.set_af_pot(40 + (i % 4) * 10)
            self.assertTrue(self.cat("FA;", wait_ms=60).startswith("FA"))
            self.assertTrue(self.cat("IF;", wait_ms=60).startswith("IF"))
            self.assertTrue(self.cat("SM0;", wait_ms=60).startswith("SM0"))
            self.sim.step_ms(2820)

        # Must still have progressed cleanly to Stage 2 Dark!
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 0)
        self.assertEqual(self._p8(PANEL_PWM_TMR1_CACHE), 0)

        # Explicit CAT DA write wakes immediately back to Active.
        self.assertEqual(self.cat("DA08061007;", wait_ms=200), "")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 10)

    def test_first_press_swallow_vs_stage1_passthrough_and_hardware_inputs(
        self,
    ) -> None:
        self._set_active_levels(contrast=8, key=6, lcd=10, led=7)
        self.cat("FA014200000;", wait_ms=150)
        self.cat("MD02;", wait_ms=150)  # USB

        # Bind P1 [A] to TOOL:QTUNE over CAT FK01W so a blind misfire would transmit!
        self.assert_cat(
            "FK01W,MODEKEYS,SSBA,TOOL:QTUNE;", "FK01V,MODEKEYS,SSBA,TOOL:QTUNE;"
        )
        # Bind P1 [B] to TOOL:ECO over CAT FK01W too!
        self.assert_cat(
            "FK01W,MODEKEYS,SSBB,TOOL:ECO;", "FK01V,MODEKEYS,SSBB,TOOL:ECO;"
        )

        # Jump straight to Stage 2 Dark via [F] + [FAST].
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 0)

        # Press [A] (bound to QTUNE) in Stage 2 Dark: wakes screen, ZERO TX!
        self.tap("A", hold_ms=100, settle_ms=260)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.assertEqual(self._u8(MAIN_TX_RX_SEQ_STATE), 0)
        self.assertFalse(self.sim.status().tx_led)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 10)

        # Also test [B] (TOOL:ECO) quick toggle: Active -> Dark, Dark -> Active (no double toggle!).
        self.tap("B", hold_ms=100, settle_ms=260)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 0)

        self.tap("B", hold_ms=100, settle_ms=260)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 10)

        # Test Stage 1 Dim pass-through: configure 15s, wait 16s -> Stage 1, tap [B] (TOOL:ECO)
        # stays Active (no double-darken), and tap [A] in Stage 1 wakes AND runs QTUNE!
        self._select_eco_preset(1)
        self.sim.step_ms(16000)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 1)
        self.tap("B", hold_ms=100, settle_ms=260)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)

        self.sim.step_ms(16000)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 1)
        # Tap [A] (QTUNE) in Stage 1: wakes AND immediately starts QTUNE TX!
        self.sim.key_down("A")
        self.wait_until(
            lambda: (
                self._u8(MAIN_ECO_STAGE) == 0 and self._u8(MAIN_TX_RX_SEQ_STATE) != 0
            ),
            timeout_ms=600,
        )
        self.sim.key_up("A")
        self.sim.step_ms(300)
        # Cancel QTUNE with a clean tap so we return to RX.
        if self._u8(MAIN_TX_RX_SEQ_STATE) != 0:
            self.tap("A", hold_ms=100, settle_ms=400)
        self.assertEqual(self._u8(MAIN_TX_RX_SEQ_STATE), 0)

        # Stage 2 Dark pass-through checks: VFO dial, MULTI knob, enc3, [PWR/LOCK], Mic PTT, DATA PTT, CW key.
        # 1. VFO dial wakes AND tunes frequency immediately!
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        freq_before = self.cat("FA;", wait_ms=80)
        self.turn_vfo(4, settle_ms=200)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.assertNotEqual(self.cat("FA;", wait_ms=80), freq_before)

        # 2. RF/SQL ring (enc3) wakes!
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.sim.turn_enc3(2)
        self.sim.step_ms(200)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)

        # 3. [PWR/LOCK] wakes!
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.tap("POWER", hold_ms=80, settle_ms=200)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        # Unlock if tap toggled lock
        self.tap("POWER", hold_ms=80, settle_ms=200)

        # 4. Non-DATA Mic PTT wakes (USB and AM)!
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.ptt(True, data=False, settle_ms=250)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.ptt(False, settle_ms=250)

        self.cat("MD05;", wait_ms=150)  # AM (stock operating_mode == 4)
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.ptt(True, data=False, settle_ms=250)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.ptt(False, settle_ms=250)

        # 5. RTTY-L Mic PTT and DATA-U PTT keep screen dark while TX LED shines at level 7!
        self.cat("MD06;", wait_ms=150)  # RTTY-L (stock operating_mode == 6)
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.ptt(True, data=False, settle_ms=250)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.ptt(False, settle_ms=250)

        self.cat("MD0C;", wait_ms=150)  # DATA-U (stock operating_mode == 9)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.ptt(True, data=True, settle_ms=300)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 0)
        self.assertEqual(self._p8(PANEL_PWM_TMR1_CACHE), 0)
        self.assertEqual(self._p8(PANEL_PWM_TMR0_CACHE), 7)
        self.assertTrue(self.sim.status().tx_led)
        self.ptt(False, data=True, settle_ms=250)

        # 6. CW paddle keeps screen dark while TX LED shines at full user level!
        self.cat("MD03;", wait_ms=150)  # CW-U
        self.cat("BK1;", wait_ms=150)  # Break-in ON
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.cw_key(dot=True, settle_ms=250)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 0)
        self.cw_key(dot=False, settle_ms=400)

    def test_safety_alarms_wake_stage2(self) -> None:
        self._set_active_levels(contrast=8, key=6, lcd=10, led=7)

        # 1. Real HI-SWR alarm during DATA TX wakes Stage 2 Dark immediately.
        self.cat("FA014200000;", wait_ms=150)
        self.cat("MD0C;", wait_ms=150)  # DATA-U
        self.set_meters(fwd_power=0xC0, rev_power=0x04)
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.ptt(True, data=True, settle_ms=250)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)  # Good SWR stays dark
        self.set_meters(fwd_power=0xC0, rev_power=0xB0, settle_ms=300)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0, "HI-SWR must wake Stage 2")
        self.set_meters(fwd_power=0xC0, rev_power=0x04)
        self.ptt(False, data=True, settle_ms=250)

        # 2. TOT warning and APO 1-min warning flags wake Stage 2 Dark immediately.
        for name, addr, mask in (
            ("TOT", MAIN_RX_BUSY_FLAGS, 0x04),
            ("APO", MAIN_APO_BANNER_FLAGS, 0x40),
        ):
            self.chord("F", "FAST")
            self.assertEqual(self._u8(MAIN_ECO_STAGE), 2, name)
            cur = self._u8(addr)
            self._set_main_ram(addr, bytes([cur | mask]))
            self.sim.step_ms(120)
            self.assertEqual(self._u8(MAIN_ECO_STAGE), 0, f"{name} must wake Stage 2")
            self._set_main_ram(addr, bytes([cur]))
            self.sim.step_ms(100)

    def test_manual_zero_cat_da_and_ex_with_contrast_guard(self) -> None:
        self.assert_on_operating_screen()

        # CAT DA accepts 00 for 02-02 (Key), 02-03 (LCD), 02-04 (LED) while keeping 02-01 >= 01.
        self.assertEqual(self.cat("DA08000000;", wait_ms=200), "")
        self.assert_cat("DA;", "DA08000000;")
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE4), 0x81)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE5), 0x11)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE170), 0x07)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 0)
        self.assertEqual(self._p8(PANEL_PWM_TMR1_CACHE), 0)
        self.assertEqual(self._p8(PANEL_PWM_TMR0_CACHE), 0)

        # 02-01 Contrast = 00 MUST be rejected on both DA and EX!
        self.assertEqual(self.cat("DA00050505;", wait_ms=150), "?;")
        self.assertEqual(self.cat("EX020100;", wait_ms=150), "?;")

        # Manual 02-03=00 in Active mode MUST NOT swallow front-panel keys!
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.assertEqual(self.cat("FA014200000;", wait_ms=150), "")
        self.tap("BAND", hold_ms=100, settle_ms=260)
        # BAND opens band select popup (proving press was NOT swallowed!).
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.tap("F", hold_ms=100, settle_ms=260)

        # CAT EX0202..0204 accept 00..15 and read back cleanly.
        self.assertEqual(self.cat("EX020200;", wait_ms=150), "")
        self.assertEqual(self.cat("EX020300;", wait_ms=150), "")
        self.assertEqual(self.cat("EX020400;", wait_ms=150), "")
        self.assert_cat("EX0202;", "EX020200;")
        self.assert_cat("EX0203;", "EX020300;")
        self.assert_cat("EX0204;", "EX020400;")
        self.assertEqual(self.cat("EX020407;", wait_ms=150), "")
        self.assert_cat("EX0204;", "EX020407;")

    def test_menu_1904_and_cat_ex1904_sync_wake_and_persist(self) -> None:
        self._set_active_levels(contrast=8, key=6, lcd=10, led=7)
        self.assertEqual(self.cat("EX1904;"), "EX19040;")
        self.assertEqual(self.cat("EX19045;"), "?;")

        # Set 30 SEC (2) via CAT EX19042; -> persists immediately in FRAM
        self.assertEqual(self.cat("EX19042;"), "")
        self.assertEqual(self.cat("EX1904;"), "EX19042;")
        self.assertEqual(self._u8(MAIN_ECO_PRESET), 2)
        self.assert_fram(FRAM_ECO_BASE, bytes([0x45, 0x02, 0x00, 0xFD]))

        # Open Menu 19-04, verify 30 SEC, edit CCW to 15 SEC, commit, and verify persistence
        fram = bytearray(self.sim.fram_bytes())
        fram[0x0156] = 0x9E  # 18-03
        fram[0x0157] = 3
        self.sim.load_fram(bytes(fram))
        self.power_cycle()
        self.long_hold("F", hold_ms=2250)
        self.assert_in_menu(0x9E, editing=False)
        self.turn_multi(1)  # 19-04
        row = self.ram(0xFF8CD7, 1)[0]
        raw = self.panel_ram(0xFF2A8C + row * 50, 50)
        self.assertEqual(raw[0:5], b"19-04")
        self.assertEqual(raw[15:30], b"ECO DIM        ")
        self.assertEqual(raw[35:45], b"30 SEC    ")
        self.tap("MULTI")
        self.turn_multi(-1)  # 15 SEC
        self.assertEqual(self.panel_ram(0xFF2A8C + row * 50 + 35, 10), b"15 SEC    ")
        self.tap("MULTI")
        self.tap("F")
        self.assert_on_operating_screen()
        self.power_cycle()
        self.assertEqual(self.cat("EX1904;"), "EX19041;")
        self.assertEqual(self._u8(MAIN_ECO_PRESET), 1)

        # Dim to Stage 1 after 16 s, then write EX19040; (OFF) -> immediately wakes display!
        self.sim.step_ms(16000)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 1)
        self.assertEqual(self.cat("EX19040;", wait_ms=200), "")
        self.assertEqual(self._u8(MAIN_ECO_PRESET), 0)
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 0)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 10)

        # Change via MODS -> ECO picker (+1 step to 15 SEC = 1) -> reflected in CAT EX1904;
        self._select_eco_preset(1)
        self.assertEqual(self.cat("EX1904;"), "EX19041;")
        self.assert_wdt_healthy()


class EcoDimMainOnlyMixedFlashTests(_EcoDimHelpers):
    """Patched MAIN + Stock PANEL: zero ROM underflow, safe level 1 minimum dim."""

    patches = ("key-bus", "lifecycle-bus", "function-pages", "menu-bus", "eco-dim")
    stock_panel = True

    def test_patched_main_with_stock_panel_renders_level_1_without_underflow(
        self,
    ) -> None:
        self._set_active_levels(contrast=8, key=6, lcd=10, led=7)
        self.chord("F", "FAST")
        self.assertEqual(self._u8(MAIN_ECO_STAGE), 2)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE4), 0x81)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE5), 0x11)
        self.assertEqual(self._u8(MAIN_PAYLOAD_BYTE170), 0x03)

        # Stock PANEL ignores byte 170 and safely caches level 1 (never 0 / underflow!).
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 1)
        self.assertEqual(self._p8(PANEL_PWM_TMR1_CACHE), 1)
        self.assertEqual(self._p8(PANEL_PWM_TMR0_CACHE), 1)


class EcoDimPanelOnlyMixedFlashTests(_EcoDimHelpers):
    """Stock MAIN + Patched PANEL: 100% stock behavior (byte 170 stays 0)."""

    patches = ()

    @classmethod
    def stack_images(cls, session):
        _, panel = session.build_stack(
            ("key-bus", "lifecycle-bus", "function-pages", "menu-bus", "eco-dim"), ()
        )
        return session.stock_main, panel

    def test_stock_main_with_patched_panel_stays_stock(self) -> None:
        self.assert_on_operating_screen()
        self._set_active_levels(contrast=8, key=6, lcd=10, led=7)
        self.assertEqual(self._p8(PANEL_OP_BYTE170), 0x00)
        self.assertEqual(self._p8(PANEL_PWM_CH3_CACHE), 10)
        self.assertEqual(self._p8(PANEL_PWM_TMR1_CACHE), 6)
        self.assertEqual(self._p8(PANEL_PWM_TMR0_CACHE), 7)
