"""Dual-MCU RadioSim acceptance tests for FT-891 Spectrum Scope Band Switch Fix."""

from __future__ import annotations

from tools.acceptance import (
    RadioTestCase,
    RecommendedLayeredStack,
    get_active_session,
)

# Stock MAIN 01-10 RAM & I/O addresses.
MAIN_TUNER_ACTIVE_FLAGS = 0xFF202B  # bit 1 = band scope screen active
MAIN_PLL_VCO_BAND_SEL = 0xFF2388  # 1: <=13.9 MHz, 2: 13.9..33.0, 3: 33.0..56.0
MAIN_SYNTH_RX_BAND_INDEX = 0xFF23AC
MAIN_SYNTH_TX_LPF_BAND_INDEX = 0xFF23AD
MAIN_RF_SHIFT_REG_LAST = 0xFF23B4  # 3-byte cache (byte0, byte1, byte2)
MAIN_SCOPE_SWEEP_STATE = 0xFF8A57  # 0=idle, 1..3=sweeping, 4=restore
MAIN_IO_PADR = 0xFFFF59  # Port A serial bus (bit 6 DATA, bit 5 CLK, bits 4..3 mux, bits 2..0 latch)


def _decode_port_a_latch6_frames(events) -> list[tuple[int, int, int]]:
    """Decode every 24-bit RF shift-register frame latched via Port A latch 6.

    Stock port_a_select_rf_shift_reg (0x029244) sets bits 4..3 = 0b11,
    port_a_shift_byte_thunk (0x0292ee) shifts 24 bits MSB-first on rising
    edges of bit 5 (CLK) from bit 6 (DATA), and port_a_latch_rf_shift_reg
    (0x029284) pulses bits 2..0 = 6.
    """
    frames: list[tuple[int, int, int]] = []
    bits: list[int] = []
    prev = 0
    for ev in events:
        if ev.kind != "data_write" or ev.addr != MAIN_IO_PADR:
            continue
        val = ev.value & 0xFF
        bus_sel = (val >> 3) & 0x03
        # Capture MSB-first bits clocked while RF shift-register bus (11) is selected.
        if bus_sel == 0x03 and not (prev & 0x20) and (val & 0x20):
            bits.append(1 if (val & 0x40) else 0)
            if len(bits) > 24:
                bits = bits[-24:]
        # Latch 6 strobe rising edge (bits 2..0 transition into 6).
        if (prev & 0x07) != 6 and (val & 0x07) == 6 and len(bits) == 24:
            word = 0
            for b in bits:
                word = (word << 1) | b
            frames.append(((word >> 16) & 0xFF, (word >> 8) & 0xFF, word & 0xFF))
            bits.clear()
        prev = val
    return frames


class _ScopeBandSwitchHelpers:
    def _enter_scope(self) -> None:
        if not (self.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02):
            self.assert_softkey(1, "SCP")
            self.tap("B", settle_ms=300)
        self.wait_until(
            lambda: bool(self.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02),
            timeout_ms=1000,
            poll_ms=20,
            description="band scope screen active",
        )

    def _trigger_and_finish_sweep(self) -> list[bytes]:
        """Trigger a single-shot scope sweep and sample rf_shift_reg_last_bytes until idle."""
        seen: list[bytes] = []
        # Press [A] (SWP) to start a manual sweep on the scope screen.
        self.tap("A", settle_ms=40)
        started = False
        for _ in range(250):
            self.advance(10)
            st = self.ram(MAIN_SCOPE_SWEEP_STATE, 1)[0]
            cur = self.ram(MAIN_RF_SHIFT_REG_LAST, 3)
            if not seen or seen[-1] != cur:
                seen.append(cur)
            if st != 0:
                started = True
            elif started:
                # Allow one extra settle window for vfo_frequency_synth_task restore.
                self.advance(60)
                cur = self.ram(MAIN_RF_SHIFT_REG_LAST, 3)
                if seen[-1] != cur:
                    seen.append(cur)
                break
        self.assertTrue(started, "scope sweep never entered active state")
        self.assertEqual(
            self.ram(MAIN_SCOPE_SWEEP_STATE, 1)[0],
            0,
            "scope sweep did not return to idle",
        )
        return seen


class ScopeBandSwitchAcceptance(_ScopeBandSwitchHelpers, RadioTestCase):
    patches = ("scope-band-switch",)

    def test_sweep_across_13_9_mhz_vco_and_9_9_mhz_bpf_updates_and_restores(
        self,
    ) -> None:
        # 1. Operating VFO at 13.880 MHz (VCO 1, 9.9-20.9 MHz BPF -> byte1 = 0x41).
        #    Default 100 kHz span sweeps ~13.830..13.930 MHz: crosses 13.9 MHz
        #    into VCO 2 (byte1 = 0x42), ends in VCO 2, then state 4 restores 0x41.
        self.assertEqual(self.cat("FA013880000;MD02;", wait_ms=200), "")
        pre_13880 = self.ram(MAIN_RF_SHIFT_REG_LAST, 3)
        self.assertEqual(pre_13880[1], 0x41)
        tx_lpf_before = self.ram(MAIN_SYNTH_TX_LPF_BAND_INDEX, 1)[0]

        self._enter_scope()
        seen_vco = self._trigger_and_finish_sweep()
        seen_b1 = [b[1] for b in seen_vco]
        self.assertIn(0x41, seen_b1, f"expected VCO1 (0x41) in {seen_vco!r}")
        self.assertIn(0x42, seen_b1, f"expected VCO2 (0x42) in {seen_vco!r}")
        # Operating VFO shift register and TX LPF index restored cleanly in state 4.
        self.assertEqual(self.ram(MAIN_RF_SHIFT_REG_LAST, 3), pre_13880)
        self.assertEqual(self.ram(MAIN_SYNTH_TX_LPF_BAND_INDEX, 1)[0], tx_lpf_before)
        self.assertEqual(self.ram(MAIN_PLL_VCO_BAND_SEL, 1)[0], 1)

        # 2. Operating VFO at 9.880 MHz (VCO 1, 1.7-9.9 MHz BPF -> byte1 = 0x21).
        #    Sweeping across 9.9 MHz switches RX BPF into 9.9-20.9 MHz (0x41),
        #    then state 4 restores 0x21.
        self.assertEqual(self.cat("FA009880000;", wait_ms=200), "")
        pre_9880 = self.ram(MAIN_RF_SHIFT_REG_LAST, 3)
        self.assertEqual(pre_9880[1], 0x21)

        seen_bpf = self._trigger_and_finish_sweep()
        seen_bpf_b1 = [b[1] for b in seen_bpf]
        self.assertIn(0x21, seen_bpf_b1, f"expected 1.7-9.9 BPF (0x21) in {seen_bpf!r}")
        self.assertIn(
            0x41, seen_bpf_b1, f"expected 9.9-20.9 BPF (0x41) in {seen_bpf!r}"
        )
        self.assertEqual(self.ram(MAIN_RF_SHIFT_REG_LAST, 3), pre_9880)

        # 3. Operating VFO at 32.980 MHz (VCO 2, 20.9-33.0 MHz BPF -> byte0&1=0, byte1=0x82).
        #    Sweeping across 33.0 MHz switches BOTH RX BPF (>33 MHz: byte0 bit 0=1,
        #    byte1 upper nibble=0) AND VCO 3 (byte1 low nibble=4 -> byte1=0x04),
        #    then state 4 restores (0, 0x82).
        self.assertEqual(self.cat("FA032980000;", wait_ms=200), "")
        pre_32980 = self.ram(MAIN_RF_SHIFT_REG_LAST, 3)
        self.assertEqual(pre_32980[0] & 0x01, 0)
        self.assertEqual(pre_32980[1], 0x82)

        seen_33 = self._trigger_and_finish_sweep()
        self.assertTrue(
            any((b[0] & 0x01) == 1 and b[1] == 0x04 for b in seen_33),
            f"expected >33 MHz BPF+VCO3 (byte0&1=1, byte1=0x04) in {seen_33!r}",
        )
        self.assertEqual(self.ram(MAIN_RF_SHIFT_REG_LAST, 3), pre_32980)
        self.assert_wdt_healthy()

    def test_port_a_latch6_hardware_bus_shifts_updated_bits_during_sweep(self) -> None:
        # Import lazily so offline acceptance-harness discovery works without ft891study.
        from ft891study.radiosim import (
            OBS_BOARD_MAIN,
            OBS_WATCH_DEST,
            OBS_WATCH_WRITE,
            ObsRule,
            RadioSim,
        )

        # Run a fresh observed RadioSim from cold boot watching Port A (0xffff59)
        # to prove real 24-bit frames are shifted and latched on Port A latch 6
        # across both 13.9 MHz (VCO) and 9.9 MHz (RX BPF) boundaries.
        session = get_active_session()
        main_img, panel_img = self.stack_images(session)
        sim = RadioSim(main_img, panel_img)
        try:
            sim.enable_observer(
                [
                    ObsRule(
                        OBS_BOARD_MAIN,
                        OBS_WATCH_WRITE | OBS_WATCH_DEST,
                        MAIN_IO_PADR,
                        MAIN_IO_PADR + 1,
                    )
                ],
                max_events=262144,
            )
            sim.boot_to_operating()
            sim.step_ms(200)

            # Tune to 13.880 MHz USB, record pre-sweep RF shift-register bytes,
            # then open Band Scope and drain the initial entry sweep until idle.
            self.assertEqual(sim.cat("FA013880000;MD02;", wait_ms=200), "")
            pre_vco = tuple(sim.read_main_ram_bytes(MAIN_RF_SHIFT_REG_LAST, 3))
            self.assertEqual(pre_vco[1], 0x41)
            sim.key_tap("B")
            for _ in range(250):
                sim.step_ms(10)
                sim.drain_observer_events()
                if (
                    sim.read_main_ram(MAIN_TUNER_ACTIVE_FLAGS) & 0x02
                    and sim.read_main_ram(MAIN_SCOPE_SWEEP_STATE) == 0
                ):
                    sim.step_ms(60)
                    sim.drain_observer_events()
                    break
            self.assertTrue(bool(sim.read_main_ram(MAIN_TUNER_ACTIVE_FLAGS) & 0x02))
            self.assertEqual(
                tuple(sim.read_main_ram_bytes(MAIN_RF_SHIFT_REG_LAST, 3)), pre_vco
            )

            # Trigger sweep across 13.9 MHz and collect every Port A latch-6 frame.
            sim.key_tap("A")
            vco_events = []
            started = False
            for _ in range(250):
                sim.step_ms(10)
                vco_events.extend(sim.drain_observer_events())
                st = sim.read_main_ram(MAIN_SCOPE_SWEEP_STATE)
                if st != 0:
                    started = True
                elif started:
                    sim.step_ms(60)
                    vco_events.extend(sim.drain_observer_events())
                    break
            self.assertTrue(started)
            self.assertFalse(sim.observer_status().overflow)
            vco_frames = _decode_port_a_latch6_frames(vco_events)
            self.assertIn(
                (pre_vco[0], 0x42, pre_vco[2]),
                vco_frames,
                f"expected Port A latch-6 VCO2 frame during sweep, got {vco_frames!r}",
            )
            self.assertEqual(
                vco_frames[-1],
                pre_vco,
                f"expected final Port A latch-6 frame to restore VFO {pre_vco!r}, got {vco_frames!r}",
            )

            # Now tune to 9.880 MHz and verify Port A latch-6 RX BPF switch across 9.9 MHz.
            self.assertEqual(sim.cat("FA009880000;", wait_ms=200), "")
            pre_bpf = tuple(sim.read_main_ram_bytes(MAIN_RF_SHIFT_REG_LAST, 3))
            self.assertEqual(pre_bpf[1], 0x21)
            sim.drain_observer_events()

            sim.key_tap("A")
            bpf_events = []
            started = False
            for _ in range(250):
                sim.step_ms(10)
                bpf_events.extend(sim.drain_observer_events())
                st = sim.read_main_ram(MAIN_SCOPE_SWEEP_STATE)
                if st != 0:
                    started = True
                elif started:
                    sim.step_ms(60)
                    bpf_events.extend(sim.drain_observer_events())
                    break
            self.assertTrue(started)
            self.assertFalse(sim.observer_status().overflow)
            bpf_frames = _decode_port_a_latch6_frames(bpf_events)
            self.assertIn(
                (pre_bpf[0], 0x41, pre_bpf[2]),
                bpf_frames,
                f"expected Port A latch-6 9.9-20.9 MHz BPF frame during sweep, got {bpf_frames!r}",
            )
            self.assertEqual(
                bpf_frames[-1],
                pre_bpf,
                f"expected final Port A latch-6 frame to restore VFO {pre_bpf!r}, got {bpf_frames!r}",
            )
        finally:
            sim.close()


class ScopeBandSwitchRecommendedStackAcceptance(
    _ScopeBandSwitchHelpers, RecommendedLayeredStack, RadioTestCase
):
    """Coexistence of scope-band-switch with the full Recommended stack (including scope-auto-level)."""

    extra_patches = ("scope-band-switch",)

    def test_stacks_cleanly_with_recommended_pack(self) -> None:
        self.assert_on_operating_screen()
        self.assertEqual(self.cat("FA013880000;MD02;", wait_ms=200), "")
        pre = self.ram(MAIN_RF_SHIFT_REG_LAST, 3)
        self.assertEqual(pre[1], 0x41)

        # In RecommendedLayeredStack, softkey-pages puts SCP on Page 2 [B].
        self.chord("F", "CLAR")
        self._enter_scope()
        seen = self._trigger_and_finish_sweep()
        self.assertIn(0x42, [b[1] for b in seen])
        self.assertEqual(self.ram(MAIN_RF_SHIFT_REG_LAST, 3), pre)
        self.assert_wdt_healthy()
