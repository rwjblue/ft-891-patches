"""Dual-MCU RadioSim acceptance tests for Runtime CPU Idle Sleep (idle-sleep)."""

from __future__ import annotations

from tools.acceptance import (
    MAIN_TX_RX_SEQ_STATE,
    RadioTestCase,
    RecommendedLayeredStack,
)

H8SX_SLEEP = 1

# MAIN 01-10 I/O & RAM addresses
MAIN_IO_SBYCR = 0xFFFDC6
MAIN_IO_MSTPCRA_HI = 0xFFFDC8
MAIN_IO_MSTPCRC_LO = 0xFFFDCD
MAIN_PANEL_LINK_FLAGS = 0xFF202F  # bit 4 = retry pending

# PANEL 01-01 hook & cave locations
PANEL_IRQ0_HOOK_ADDR = 0x001074
PANEL_CAVE_START = 0x010A00
PANEL_CAVE_END = 0x010AA0

# RadioSim executes up to 16 slices/ms * 691 insns/slice = 11,056 insns/ms when busy-spinning.
MAX_BUSY_INSNS_PER_MS = 16 * 691


class IdleSleepAcceptanceTests(RadioTestCase):
    patches = ("idle-sleep",)

    def test_runtime_sleep_engages_on_both_mcus_with_ssby_clear(self) -> None:
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()

        # Sample quiet RX 1 ms at a time: both CPUs must enter H8SX_SLEEP
        # repeatedly, and MAIN SBYCR.SSBY (bit 7) must be 0 on every sleep.
        main_sleep_hits = 0
        panel_sleep_hits = 0
        for _ in range(100):
            self.advance(1)
            st = self.sim.status()
            if st.main_status == H8SX_SLEEP:
                main_sleep_hits += 1
                sbycr = self.sim.main_io_shadow(MAIN_IO_SBYCR)
                self.assertEqual(
                    sbycr & 0x80,
                    0,
                    f"MAIN entered runtime SLEEP with SSBY=1 (io_sbycr={sbycr:#04x})",
                )
                self.assertEqual(sbycr, 0x48)
            if st.panel_status == H8SX_SLEEP:
                panel_sleep_hits += 1

        self.assertGreaterEqual(main_sleep_hits, 50)
        self.assertGreaterEqual(panel_sleep_hits, 50)

        # Measure instruction count over 500 ms of quiet RX: sleeping must cut
        # executed instructions well below stock busy-spin on both MCUs
        # (~50% reduction on MAIN where 1 tick pass is ~5.2k / 11k insns in
        # RadioSim, and ~97% reduction on PANEL).
        before = self.sim.status()
        self.advance(500)
        after = self.sim.status()

        budget = 500 * MAX_BUSY_INSNS_PER_MS
        main_delta = after.main_insns - before.main_insns
        panel_delta = after.panel_insns - before.panel_insns
        self.assertLess(
            main_delta,
            (budget * 60) // 100,
            f"MAIN executed too many insns during quiet RX ({main_delta} vs {budget})",
        )
        self.assertLess(
            panel_delta,
            (budget * 10) // 100,
            f"PANEL executed too many insns during quiet RX ({panel_delta} vs {budget})",
        )
        self.assert_wdt_healthy()

    def test_sustained_rx_tuning_cat_menus_tx_and_qsk_zero_regressions(self) -> None:
        self.assert_on_operating_screen()
        start_ms = self.sim.status().sim_ms
        dsp_before = self.sim.dsp_summary()

        # 1. Sustained quiet RX soak (15 simulated seconds) with zero WDT faults
        #    and zero PANEL ACK retries.
        for _ in range(15):
            self.advance(1000)
            self.assertEqual(self.ram(MAIN_PANEL_LINK_FLAGS)[0] & 0x10, 0)
        self.assert_wdt_healthy()

        # 2. Rapid VFO dial and MULTI tuning.
        self.cat("FA014200000;", wait_ms=100)
        self.assertEqual(self.cat("FA;"), "FA014200000;")
        self.turn_vfo(40, step_ms=10, settle_ms=120)
        tuned_fa = self.cat("FA;")
        self.assertTrue(tuned_fa.startswith("FA") and tuned_fa.endswith(";"))
        self.assertGreater(int(tuned_fa[2:11]), 14_200_000)

        # 3. CAT FA;/IF;/DA; bursts at 38,400 bps with zero dropped bytes.
        for _ in range(10):
            reply = self.cat("FA;IF;DA;", wait_ms=120)
            self.assertIn("FA", reply)
            self.assertIn("IF", reply)
            self.assertIn("DA", reply)
            self.assertNotIn("?;", reply)
            self.assertEqual(reply.count(";"), 3, f"incomplete CAT burst: {reply!r}")

        # 4. Softkey / F-LIST and Menu navigation.
        self.tap("F", settle_ms=250)
        self.assertFalse(self.on_operating_screen())
        self.turn_multi(2, step_ms=40)
        self.tap("CLAR", settle_ms=250)
        self.assert_on_operating_screen()

        self.long_hold("F", hold_ms=2100, settle_ms=250)
        self.assert_in_menu()
        self.turn_multi(3, step_ms=40)
        self.long_hold("F", hold_ms=2100, settle_ms=250)
        self.assert_on_operating_screen()

        # 5. Band scope sweep stays responsive while active and returns cleanly.
        self.tap("B", settle_ms=300)
        self.advance(1500)
        self.tap("CLAR", settle_ms=300)
        self.assert_on_operating_screen()

        # 6. SSB PTT TX/RX transitions (TX disables sleep; RX re-engages it).
        self.cat("MD02;FA014250000;", wait_ms=120)
        self.ptt(True, settle_ms=350)
        self.assertTrue(self.sim.status().tx_led)
        self.assertNotEqual(self.ram(MAIN_TX_RX_SEQ_STATE)[0], 0)
        self.ptt(False, settle_ms=350)
        self.assertFalse(self.sim.status().tx_led)
        self.assertEqual(self.ram(MAIN_TX_RX_SEQ_STATE)[0], 0)

        # 7. CW QSK keying transitions (CW-U + break-in ON + short hang + key pulses).
        self.cat("MD03;", wait_ms=100)
        self.cat("BI1;", wait_ms=100)
        self.cat("SD0030;", wait_ms=100)
        self.cat("KS020;", wait_ms=100)
        for _ in range(4):
            self.sim.set_cw_key(dot=True)
            self.advance(120)
            self.assertTrue(self.sim.status().tx_led)
            self.sim.set_cw_key(dot=False)
            self.advance(450)
        self.assertFalse(self.sim.status().tx_led)
        self.assertEqual(self.ram(MAIN_TX_RX_SEQ_STATE)[0], 0)

        # 8. Finish out >= 30 simulated seconds of active + quiet workload and
        #    confirm DSP polling, WDT health, and resumed idle sleep.
        remaining_ms = max(0, 30_000 - (self.sim.status().sim_ms - start_ms))
        if remaining_ms > 0:
            self.advance(remaining_ms)

        st = self.sim.status()
        self.assertGreaterEqual(st.sim_ms - start_ms, 30_000)
        self.assertEqual(st.main_wdt_overflows, 0)
        self.assertEqual(st.panel_wdt_overflows, 0)
        self.assert_wdt_healthy()
        self.assertGreater(self.sim.dsp_summary().poll_count, dsp_before.poll_count)
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_SBYCR) & 0x80, 0)

    def test_power_off_standby_restores_ssby_and_stops_modules(self) -> None:
        self.assert_on_operating_screen()
        self.advance(20)
        # Runtime sleep cleared SSBY on MAIN before power-off.
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_SBYCR), 0x48)

        # Graceful CAT PS0; shutdown runs stock power_off_sequence (0x001094).
        self.sim.cat_write("PS0;")
        self.wait_until(
            lambda: (
                self.sim.main_io_shadow(MAIN_IO_SBYCR) == 0xC8
                and self.sim.status().main_status == H8SX_SLEEP
            ),
            timeout_ms=1500,
            poll_ms=20,
            description="MAIN Software Standby after PS0;",
        )
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_SBYCR), 0xC8)
        for addr in range(MAIN_IO_MSTPCRA_HI, MAIN_IO_MSTPCRC_LO + 1):
            self.assertEqual(
                self.sim.main_io_shadow(addr),
                0xFF,
                f"MAIN MSTPCR byte at {addr:#06x} not 0xff in Standby",
            )
        # MAIN must remain halted across subsequent ticks.
        insns_halted = self.sim.status().main_insns
        self.advance(100)
        self.assertEqual(self.sim.status().main_insns, insns_halted)
        self.assertEqual(self.sim.status().main_status, H8SX_SLEEP)

    def test_power_button_hold_triggers_power_off_sequence(self) -> None:
        self.assert_on_operating_screen()
        self.advance(20)
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_SBYCR), 0x48)

        # Hold [PWR] for > 1 s (100 slow ticks): stock power_button_task flushes
        # FRAM (clearing the power-on marker) and enters power_button_release_wait
        # (0x0012f0..0x001343). RadioSim's latch_1ms_timers gates TGF0A on TIER_0,
        # so full Software Standby completion is verified via PS0; above.
        self.sim.key_down("power")
        self.wait_until(
            lambda: 0x0012F0 <= self.sim.status().main_pc < 0x001344,
            timeout_ms=2000,
            poll_ms=20,
            description="power_button_task reaching power_button_release_wait",
        )
        self.sim.key_up("power")
        self.assertEqual(self.sim.status().main_wdt_overflows, 0)

    def test_panel_irq0_power_loss_hook_installed_in_cave(self) -> None:
        # Confirm the compiled PANEL image patches vector_irq0's delay_40_iters
        # call (0x001074) with a JSR into the idle-sleep PANEL cave (0x010a00..).
        _, panel_img = self._session.build_stack(self.patches)
        hook = panel_img[PANEL_IRQ0_HOOK_ADDR : PANEL_IRQ0_HOOK_ADDR + 4]
        self.assertEqual(hook[0], 0x5E)  # JSR @aa:24
        target = int.from_bytes(hook[1:4], "big")
        self.assertGreaterEqual(target, PANEL_CAVE_START)
        self.assertLess(target, PANEL_CAVE_END)


class IdleSleepMainOnlyAcceptanceTests(RadioTestCase):
    """Mixed-flash safety: patched MAIN with stock PANEL."""

    patches = ("idle-sleep",)
    stock_panel = True

    def test_main_only_sleeps_and_operates_cleanly_with_stock_panel(self) -> None:
        self.assert_on_operating_screen()
        hits = 0
        for _ in range(50):
            self.advance(1)
            if self.sim.status().main_status == H8SX_SLEEP:
                hits += 1
                self.assertEqual(self.sim.main_io_shadow(MAIN_IO_SBYCR), 0x48)
        self.assertGreaterEqual(hits, 25)
        self.assertEqual(self.cat("ID;"), "ID0650;")
        self.ptt(True, settle_ms=250)
        self.assertTrue(self.sim.status().tx_led)
        self.ptt(False, settle_ms=250)
        self.assertFalse(self.sim.status().tx_led)
        self.assert_wdt_healthy()


class IdleSleepRecommendedStackAcceptanceTests(RecommendedLayeredStack, RadioTestCase):
    """Full Recommended Pack + idle-sleep coexistence (and contract assertions)."""

    extra_patches = ("idle-sleep",)

    def test_stacks_with_recommended_pack_and_sleeps_cleanly(self) -> None:
        self.assert_on_operating_screen()
        self.assert_cat("ID;", "ID0650;")

        main_hits = 0
        panel_hits = 0
        for _ in range(100):
            self.advance(1)
            st = self.sim.status()
            if st.main_status == H8SX_SLEEP:
                main_hits += 1
                self.assertEqual(self.sim.main_io_shadow(MAIN_IO_SBYCR), 0x48)
            if st.panel_status == H8SX_SLEEP:
                panel_hits += 1
        self.assertGreaterEqual(main_hits, 40)
        self.assertGreaterEqual(panel_hits, 40)

        # Exercise Recommended pack features (Shift preview, band up, dual TX
        # meter, and CAT) while idle-sleep is active.
        with self.hold("F", hold_ms=560):
            self.assert_softkey(3, "PG2", inverted=True, board="panel")
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")
        self.tap("BAND")
        self.assert_cat("FA;", "FA010100000;")
        self.set_meters(fwd_power=0xC0, rev_power=0x10)
        self.ptt(True, settle_ms=350)
        self.assert_dual_tx_meter("SWR", min_bar=40)
        self.ptt(False, settle_ms=350)
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)
        self.assert_wdt_healthy()
