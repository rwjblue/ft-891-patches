"""Dual-MCU RadioSim acceptance tests for Runtime CPU Idle Sleep (idle-sleep)."""

from __future__ import annotations

from tools.acceptance import (
    MAIN_TX_RX_SEQ_STATE,
    RadioTestCase,
    RecommendedLayeredStack,
)

H8SX_SLEEP = 1

# MAIN 01-10 I/O & RAM addresses
MAIN_IO_SCKCR_HI = 0xFFFDC4
MAIN_IO_SCKCR_LO = 0xFFFDC5
MAIN_IO_SBYCR = 0xFFFDC6
MAIN_IO_MSTPCRA_HI = 0xFFFDC8
MAIN_IO_MSTPCRA_LO = 0xFFFDC9
MAIN_IO_MSTPCRC_HI = 0xFFFDCC
MAIN_IO_MSTPCRC_LO = 0xFFFDCD
MAIN_WAIT_TIMER_FLAGS = 0xFF2029  # bit 0 = external FC-50 tuner present/active
MAIN_PANEL_LINK_FLAGS = 0xFF202F  # bit 4 = retry pending

# MAIN 01-10 hook & cave locations
MAIN_TUNER_SCI6_HOOK_ADDR = 0x02E3F2
MAIN_CAVE_START = 0x050800
MAIN_CAVE_END = 0x050900

# PANEL 01-01 hook & cave locations
PANEL_IRQ0_HOOK_ADDR = 0x001074
PANEL_CAVE_START = 0x010A00
PANEL_CAVE_END = 0x010AA0

# RadioSim executes up to 16 slices/ms * 691 insns/slice = 11,056 insns/ms when
# busy-spinning at stock SCKCR=0x0010 (44.24 MHz), and scales slice budgets by
# SCKCR.ICK (345 insns/slice = 5,520 insns/ms at SCKCR=0x0112, 22.12 MHz).
MAX_BUSY_INSNS_PER_MS_STOCK = 16 * 691


def _build_spr_frame(addr: int) -> bytes:
    hi = (addr >> 8) & 0xFF
    lo = addr & 0xFF
    checksum = (ord("S") + ord("P") + ord("R") + hi + lo) & 0xFF
    return bytes((ord("S"), ord("P"), ord("R"), hi, lo, checksum, ord(";")))


class IdleSleepAcceptanceTests(RadioTestCase):
    patches = ("idle-sleep",)

    def _main_sckcr(self, sim=None) -> int:
        s = self.sim if sim is None else sim
        return (s.main_io_shadow(MAIN_IO_SCKCR_HI) << 8) | s.main_io_shadow(
            MAIN_IO_SCKCR_LO
        )

    def _assert_main_phase2_clocks_and_mstpcr(
        self, *, fc50_active: bool = False, sim=None
    ) -> None:
        s = self.sim if sim is None else sim
        self.assertEqual(self._main_sckcr(s), 0x0112)
        mstpcra_hi = s.main_io_shadow(MAIN_IO_MSTPCRA_HI)
        mstpcrc_hi = s.main_io_shadow(MAIN_IO_MSTPCRC_HI)
        mstpcrc_lo = s.main_io_shadow(MAIN_IO_MSTPCRC_LO)
        # TMR0..3 stopped (MSTPA9..8 = 0x03 -> stock 0x7c becomes 0x7f)
        self.assertEqual(mstpcra_hi & 0x03, 0x03)
        self.assertEqual(mstpcra_hi, 0x7F)
        # TMR4..7 stopped (MSTPC13..12 = 0x30) and low byte 0xe0 (40 KiB RAM) intact
        self.assertEqual(mstpcrc_hi & 0x30, 0x30)
        self.assertEqual(mstpcrc_lo, 0xE0)
        if fc50_active:
            # SCI6 (MSTPC14 = bit 6) active while external tuner is attached
            self.assertEqual(mstpcrc_hi & 0x40, 0)
            self.assertEqual(mstpcrc_hi, 0x3F)
        else:
            # Idle SCI6 stopped (MSTPC14 = bit 6 -> stock 0x0f becomes 0x7f)
            self.assertEqual(mstpcrc_hi & 0x40, 0x40)
            self.assertEqual(mstpcrc_hi, 0x7F)

    def test_boot_keeps_stock_sckcr_then_idle_switches_to_0x0112_on_both_mcus(
        self,
    ) -> None:
        rsim_mod = self._session.radiosim
        main_img, panel_img = self._session.build_stack(self.patches)
        sim = rsim_mod.RadioSim(main_img, panel_img)
        try:
            rules = [
                rsim_mod.ObsRule(
                    board=rsim_mod.OBS_BOARD_MAIN,
                    flags=rsim_mod.OBS_WATCH_DEST | rsim_mod.OBS_WATCH_WRITE,
                    lo=MAIN_IO_SCKCR_HI,
                    hi=MAIN_IO_SCKCR_LO + 1,
                ),
                rsim_mod.ObsRule(
                    board=rsim_mod.OBS_BOARD_PANEL,
                    flags=rsim_mod.OBS_WATCH_DEST | rsim_mod.OBS_WATCH_WRITE,
                    lo=MAIN_IO_SCKCR_HI,
                    hi=MAIN_IO_SCKCR_LO + 1,
                ),
            ]
            sim.enable_observer(rules, max_events=4096, observe_fram=False)
            self._session._boot_to_settled_operating(sim)
            boot_events = sim.drain_observer_events()

            def _sckcr_writes(board: str, events: list) -> list[tuple[int, int, int]]:
                return [
                    (ev.pc, ev.addr, ev.value)
                    for ev in events
                    if ev.board == board and ev.kind == "data_write"
                ]

            main_writes = _sckcr_writes("main", boot_events)
            panel_writes = _sckcr_writes("panel", boot_events)

            # Both MCUs write stock 0x0010 during boot (outside our caves), then
            # write 0x0112 exactly once on the first idle pass inside our caves.
            main_boot = [
                w for w in main_writes if not (MAIN_CAVE_START <= w[0] < MAIN_CAVE_END)
            ]
            main_idle = [
                w for w in main_writes if MAIN_CAVE_START <= w[0] < MAIN_CAVE_END
            ]
            panel_boot = [
                w
                for w in panel_writes
                if not (PANEL_CAVE_START <= w[0] < PANEL_CAVE_END)
            ]
            panel_idle = [
                w for w in panel_writes if PANEL_CAVE_START <= w[0] < PANEL_CAVE_END
            ]

            self.assertTrue(main_boot, "expected MAIN stock boot SCKCR write")
            self.assertTrue(panel_boot, "expected PANEL stock boot SCKCR write")
            self.assertTrue(
                all(val == 0x0010 for _, _, val in main_boot),
                f"unexpected MAIN boot SCKCR write: {main_boot!r}",
            )
            self.assertTrue(
                all(val == 0x0010 for _, _, val in panel_boot),
                f"unexpected PANEL boot SCKCR write: {panel_boot!r}",
            )
            self.assertEqual(
                [(addr, val) for _, addr, val in main_idle],
                [(MAIN_IO_SCKCR_HI, 0x0112)],
            )
            self.assertEqual(
                [(addr, val) for _, addr, val in panel_idle],
                [(MAIN_IO_SCKCR_HI, 0x0112)],
            )

            # Subsequent idle passes must not rewrite SCKCR on either MCU.
            sim.step_ms(200)
            after_events = sim.drain_observer_events()
            self.assertEqual(_sckcr_writes("main", after_events), [])
            self.assertEqual(_sckcr_writes("panel", after_events), [])
            self._assert_main_phase2_clocks_and_mstpcr(fc50_active=False, sim=sim)
        finally:
            sim.close()

    def test_runtime_sleep_engages_on_both_mcus_with_ssby_clear(self) -> None:
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()
        self._assert_main_phase2_clocks_and_mstpcr(fc50_active=False)

        # Sample quiet RX 1 ms at a time: both CPUs must enter H8SX_SLEEP
        # repeatedly with SCKCR = 0x0112 and MAIN SBYCR.SSBY (bit 7) == 0.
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

        # Measure instruction count over 500 ms of quiet RX: sleeping at 22.12 MHz
        # must stay well below stock 44.24 MHz busy-spin on both MCUs.
        before = self.sim.status()
        self.advance(500)
        after = self.sim.status()

        budget = 500 * MAX_BUSY_INSNS_PER_MS_STOCK
        main_delta = after.main_insns - before.main_insns
        panel_delta = after.panel_insns - before.panel_insns
        self.assertLess(
            main_delta,
            (budget * 55) // 100,
            f"MAIN executed too many insns during quiet RX ({main_delta} vs {budget})",
        )
        self.assertLess(
            panel_delta,
            (budget * 10) // 100,
            f"PANEL executed too many insns during quiet RX ({panel_delta} vs {budget})",
        )
        self._assert_main_phase2_clocks_and_mstpcr(fc50_active=False)
        self.assert_wdt_healthy()

    def test_fc50_external_tuner_boot_tune_and_detach_gates_sci6_cleanly(self) -> None:
        rsim_mod = self._session.radiosim
        main_img, panel_img = self._session.build_stack(self.patches)
        sim = rsim_mod.RadioSim(main_img, panel_img)
        try:
            # Attach virtual FC-50 on MAIN SCI6 before cold boot so
            # ext_tuner_boot_detect detects io_porti bit 2 low and initializes SCI6.
            sim.set_fc50(attached=True, wait_ms=100)
            sim.set_fc50_load(antenna_swr10=30, matched_swr10=11, tune_ms=120)
            self._session._boot_to_settled_operating(sim)

            self.assertNotEqual(
                sim.read_main_ram(MAIN_WAIT_TIMER_FLAGS) & 1,
                0,
                "expected FC-50 detected (wait_timer_flags bit 0 == 1)",
            )
            self._assert_main_phase2_clocks_and_mstpcr(fc50_active=True, sim=sim)

            # Trigger an FC-50 tune cycle via CAT AC002; and confirm SCI6 traffic
            # succeeds and MSTPC14 stays clear while the tuner is attached.
            cmds_before = sim.status().fc50_cmd_count
            sim.cat_read(4096)
            sim.cat_write(b"EX16151;FA014200000;AC002;")
            sim.step_ms(1200)
            st = sim.status()
            self.assertGreater(
                st.fc50_cmd_count,
                cmds_before,
                "FC-50 received no SCI6 commands during tune cycle",
            )
            self.assertEqual(st.main_wdt_overflows, 0)
            self.assertEqual(st.panel_wdt_overflows, 0)
            self._assert_main_phase2_clocks_and_mstpcr(fc50_active=True, sim=sim)

            # Detach FC-50: ext_tuner_presence_poll_tick debounces unplug and
            # clears wait_timer_flags bit 0, so the idle hook stops SCI6 (MSTPC14 = 1).
            sim.set_fc50(attached=False, wait_ms=0)
            for _ in range(100):
                sim.step_ms(50)
                if (sim.read_main_ram(MAIN_WAIT_TIMER_FLAGS) & 1) == 0:
                    break
            self.assertEqual(
                sim.read_main_ram(MAIN_WAIT_TIMER_FLAGS) & 1,
                0,
                "expected FC-50 detach to clear wait_timer_flags bit 0",
            )
            sim.step_ms(50)
            self._assert_main_phase2_clocks_and_mstpcr(fc50_active=False, sim=sim)
        finally:
            sim.close()

    def test_sustained_rx_tuning_cat_menus_tx_and_qsk_zero_regressions(self) -> None:
        self.assert_on_operating_screen()
        self._assert_main_phase2_clocks_and_mstpcr(fc50_active=False)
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

        # 3. CAT FA;/IF;/DA; bursts at 38,400 bps across phase offsets with zero dropped bytes.
        for phase in range(10):
            self.advance(phase % 7)
            reply = self.cat("FA;IF;DA;", wait_ms=120)
            self.assertIn("FA", reply)
            self.assertIn("IF", reply)
            self.assertIn("DA", reply)
            self.assertNotIn("?;", reply)
            self.assertEqual(reply.count(";"), 3, f"incomplete CAT burst: {reply!r}")

        # 3b. Binary SPR bulk FRAM read frames over CAT (as used by 891flash backup).
        fram = self.sim.fram_bytes()
        for addr in (0x0000, 0x0002, 0x020C, 0x556A):
            self.sim.cat_read(4096)
            self.sim.cat_write(_build_spr_frame(addr))
            raw = bytearray()
            for _ in range(25):
                self.advance(10)
                raw.extend(self.sim.cat_read(64))
                if len(raw) >= 9:
                    break
            self.assertEqual(
                len(raw), 9, f"incomplete SPR reply for {addr:#06x}: {raw!r}"
            )
            self.assertEqual(bytes(raw[:3]), b"SPR")
            self.assertEqual((raw[3] << 8) | raw[4], addr)
            self.assertEqual(bytes(raw[5:7]), fram[addr : addr + 2])
            self.assertEqual(raw[7], sum(raw[:7]) & 0xFF)
            self.assertEqual(raw[8], ord(";"))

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
        #    confirm DSP polling, WDT health, Phase 2 clocks/MSTPCR, and idle sleep.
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
        self._assert_main_phase2_clocks_and_mstpcr(fc50_active=False)

    def test_power_off_standby_restores_ssby_and_stops_modules(self) -> None:
        self.assert_on_operating_screen()
        self.advance(20)
        # Runtime sleep cleared SSBY and set SCKCR=0x0112 on MAIN before power-off.
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_SBYCR), 0x48)
        self._assert_main_phase2_clocks_and_mstpcr(fc50_active=False)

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
        self.assertEqual(self._main_sckcr(), 0x0010)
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
        self.assertEqual(self._main_sckcr(), 0x0112)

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

    def test_hooks_installed_in_caves(self) -> None:
        main_img, panel_img = self._session.build_stack(self.patches)

        # Confirm MAIN patches tuner_sci6_init (0x02e3f2) with a JMP into MAIN cave.
        main_hook = main_img[MAIN_TUNER_SCI6_HOOK_ADDR : MAIN_TUNER_SCI6_HOOK_ADDR + 4]
        self.assertEqual(main_hook[0], 0x5A)  # JMP @aa:24
        main_target = int.from_bytes(main_hook[1:4], "big")
        self.assertGreaterEqual(main_target, MAIN_CAVE_START)
        self.assertLess(main_target, MAIN_CAVE_END)

        # Confirm PANEL patches vector_irq0's delay_40_iters call (0x001074)
        # with a JSR into the idle-sleep PANEL cave (0x010a00..).
        panel_hook = panel_img[PANEL_IRQ0_HOOK_ADDR : PANEL_IRQ0_HOOK_ADDR + 4]
        self.assertEqual(panel_hook[0], 0x5E)  # JSR @aa:24
        panel_target = int.from_bytes(panel_hook[1:4], "big")
        self.assertGreaterEqual(panel_target, PANEL_CAVE_START)
        self.assertLess(panel_target, PANEL_CAVE_END)


class IdleSleepMainOnlyAcceptanceTests(RadioTestCase):
    """Mixed-flash safety: patched MAIN with stock PANEL."""

    patches = ("idle-sleep",)
    stock_panel = True

    def test_main_only_sleeps_and_operates_cleanly_with_stock_panel(self) -> None:
        self.assert_on_operating_screen()
        self.assertEqual(
            (self.sim.main_io_shadow(MAIN_IO_SCKCR_HI) << 8)
            | self.sim.main_io_shadow(MAIN_IO_SCKCR_LO),
            0x0112,
        )
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_MSTPCRA_HI), 0x7F)
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_MSTPCRC_HI), 0x7F)
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_MSTPCRC_LO), 0xE0)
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
    """Full Recommended Pack + eco-dim + idle-sleep coexistence (and contract assertions)."""

    extra_patches = ("menu-bus", "eco-dim", "idle-sleep")

    def test_stacks_with_recommended_pack_and_eco_dim_cleanly(self) -> None:
        self.assert_on_operating_screen()
        self.assert_cat("ID;", "ID0650;")
        self.assertEqual(
            (self.sim.main_io_shadow(MAIN_IO_SCKCR_HI) << 8)
            | self.sim.main_io_shadow(MAIN_IO_SCKCR_LO),
            0x0112,
        )
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_MSTPCRA_HI), 0x7F)
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_MSTPCRC_HI), 0x7F)
        self.assertEqual(self.sim.main_io_shadow(MAIN_IO_MSTPCRC_LO), 0xE0)

        before = self.sim.status()
        sample_ms = 250
        main_hits = 0
        panel_hits = 0
        for _ in range(sample_ms):
            self.advance(1)
            st = self.sim.status()
            self.assertEqual(self.ram(MAIN_PANEL_LINK_FLAGS)[0] & 0x10, 0)
            if st.main_status == H8SX_SLEEP:
                main_hits += 1
                self.assertEqual(self.sim.main_io_shadow(MAIN_IO_SBYCR), 0x48)
            if st.panel_status == H8SX_SLEEP:
                panel_hits += 1
        after = self.sim.status()
        # With 28 stacked patches at SCKCR=0x0112 (RadioSim 5,520 insns/ms
        # budget vs 11,056 stock), MAIN finishes near the 1 ms tick boundary
        # (~5,516 insns/ms) so it hits SLEEP on quieter ticks across a 250 ms
        # window while PANEL sleeps nearly every ms and total MAIN insns stay
        # at ~50% of stock.
        self.assertGreaterEqual(main_hits, 1)
        self.assertGreaterEqual(panel_hits, 100)
        self.assertLess(
            after.main_insns - before.main_insns,
            (sample_ms * MAX_BUSY_INSNS_PER_MS_STOCK * 55) // 100,
        )

        # Exercise Recommended pack features (Shift preview, band up, dual TX
        # meter, eco-dim Menu 19-04 / CAT EX1904, and CAT) while idle-sleep is
        # active at 22.12 MHz.
        with self.hold("F", hold_ms=560):
            self.assert_softkey(3, "PG2", inverted=True, board="panel")
            self.assert_sub_line("MLT:HF SSB PWR", board="panel")
        self.assert_cat("EX19051;", "")  # UP-DN
        self.tap("BAND")
        self.assert_cat("FA;", "FA010100000;")
        self.assert_cat("EX1904;", "EX19040;")
        self.cat("EX19041;", wait_ms=150)
        self.assert_cat("EX1904;", "EX19041;")
        self.cat("EX19040;", wait_ms=150)
        self.assert_cat("EX1904;", "EX19040;")
        self.set_meters(fwd_power=0xC0, rev_power=0x10)
        self.ptt(True, settle_ms=350)
        self.assert_dual_tx_meter("SWR", min_bar=40)
        self.ptt(False, settle_ms=350)
        self.assert_dual_tx_meter("NONE", min_bar=0, max_bar=0)
        self.assert_wdt_healthy()
