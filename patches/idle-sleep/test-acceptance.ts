/** Dual-MCU RadioSim acceptance tests for Runtime CPU Idle Sleep (idle-sleep). */

import assert from "node:assert/strict";
import {
  MAIN_TX_RX_SEQ_STATE,
  RadioTestCase,
  RecommendedLayeredTestCase,
  type RadioSimLike,
} from "../../tools/acceptance.ts";
import {
  OBS_BOARD_MAIN,
  OBS_BOARD_PANEL,
  OBS_WATCH_DEST,
  OBS_WATCH_WRITE,
  type ObsEvent,
  type ObsRule,
} from "../../tools/radiosim.ts";

const H8SX_SLEEP = 1;

// MAIN 01-10 I/O & RAM addresses
const MAIN_IO_SCKCR_HI = 0xfffdc4;
const MAIN_IO_SCKCR_LO = 0xfffdc5;
const MAIN_IO_SBYCR = 0xfffdc6;
const MAIN_IO_MSTPCRA_HI = 0xfffdc8;
const MAIN_IO_MSTPCRC_HI = 0xfffdcc;
const MAIN_IO_MSTPCRC_LO = 0xfffdcd;
const MAIN_IO_TIER_0 = 0xffffc4; // TPU0 interrupt enable (bit 0 = TGIEA 1 ms tick)
const MAIN_WAIT_TIMER_FLAGS = 0xff2029; // bit 0 = external FC-50 tuner present/active
const MAIN_PANEL_LINK_FLAGS = 0xff202f; // bit 4 = retry pending

// MAIN 01-10 hook & cave locations
const MAIN_TUNER_SCI6_HOOK_ADDR = 0x02e3f2;
const MAIN_CAVE_START = 0x050800;
const MAIN_CAVE_END = 0x050900;

// PANEL 01-01 hook & cave locations
const PANEL_IRQ0_HOOK_ADDR = 0x001074;
const PANEL_CAVE_START = 0x010a00;
const PANEL_CAVE_END = 0x010aa0;

// RadioSim executes up to 16 slices/ms * 691 insns/slice = 11,056 insns/ms when
// busy-spinning at stock SCKCR=0x0010 (44.24 MHz), and scales slice budgets by
// SCKCR.ICK (345 insns/slice = 5,520 insns/ms at SCKCR=0x0112, 22.12 MHz).
const MAX_BUSY_INSNS_PER_MS_STOCK = 16 * 691;

function buildSprFrame(addr: number): Uint8Array {
  const hi = (addr >> 8) & 0xff;
  const lo = addr & 0xff;
  const checksum = (0x53 + 0x50 + 0x52 + hi + lo) & 0xff; // "SPR"
  return new Uint8Array([0x53, 0x50, 0x52, hi, lo, checksum, 0x3b]);
}

export class IdleSleepAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["idle-sleep"] as const;

  #mainSckcr(sim: RadioSimLike = this.sim): number {
    return (sim.mainIoShadow(MAIN_IO_SCKCR_HI) << 8) | sim.mainIoShadow(MAIN_IO_SCKCR_LO);
  }

  #assertMainPhase2ClocksAndMstpcr(
    options: { fc50Active?: boolean; sim?: RadioSimLike } = {},
  ): void {
    const fc50Active = options.fc50Active ?? false;
    const s = options.sim ?? this.sim;
    assert.equal(this.#mainSckcr(s), 0x0112);
    const mstpcraHi = s.mainIoShadow(MAIN_IO_MSTPCRA_HI);
    const mstpcrcHi = s.mainIoShadow(MAIN_IO_MSTPCRC_HI);
    const mstpcrcLo = s.mainIoShadow(MAIN_IO_MSTPCRC_LO);
    // TMR0..3 stopped (MSTPA9..8 = 0x03 -> stock 0x7c becomes 0x7f)
    assert.equal(mstpcraHi & 0x03, 0x03);
    assert.equal(mstpcraHi, 0x7f);
    // TMR4..7 stopped (MSTPC13..12 = 0x30) and low byte 0xe0 (40 KiB RAM) intact
    assert.equal(mstpcrcHi & 0x30, 0x30);
    assert.equal(mstpcrcLo, 0xe0);
    if (fc50Active) {
      // SCI6 (MSTPC14 = bit 6) active while external tuner is attached
      assert.equal(mstpcrcHi & 0x40, 0);
      assert.equal(mstpcrcHi, 0x3f);
    } else {
      // Idle SCI6 stopped (MSTPC14 = bit 6 -> stock 0x0f becomes 0x7f)
      assert.equal(mstpcrcHi & 0x40, 0x40);
      assert.equal(mstpcrcHi, 0x7f);
    }
  }

  test_boot_keeps_stock_sckcr_then_idle_switches_to_0x0112_on_both_mcus(): void {
    const [mainImg, panelImg] = this.session.buildStack(IdleSleepAcceptanceTests.patches);
    const sim = new this.session.radiosim.RadioSim(mainImg, panelImg);
    try {
      const rules: ObsRule[] = [
        {
          board: OBS_BOARD_MAIN,
          flags: OBS_WATCH_DEST | OBS_WATCH_WRITE,
          lo: MAIN_IO_SCKCR_HI,
          hi: MAIN_IO_SCKCR_LO + 1,
        },
        {
          board: OBS_BOARD_PANEL,
          flags: OBS_WATCH_DEST | OBS_WATCH_WRITE,
          lo: MAIN_IO_SCKCR_HI,
          hi: MAIN_IO_SCKCR_LO + 1,
        },
      ];
      sim.enableObserver!(rules, { maxEvents: 4096, observeFram: false });
      this.session.bootToSettledOperating(sim);
      const bootEvents = sim.drainObserverEvents!();

      const sckcrWrites = (
        board: string,
        events: readonly ObsEvent[],
      ): Array<readonly [number, number, number]> =>
        events
          .filter(ev => ev.board === board && ev.kind === "data_write")
          .map(ev => [ev.pc, ev.addr, ev.value] as const);

      const mainWrites = sckcrWrites("main", bootEvents);
      const panelWrites = sckcrWrites("panel", bootEvents);

      // Both MCUs write stock 0x0010 during boot (outside our caves), then
      // write 0x0112 exactly once on the first idle pass inside our caves.
      const mainBoot = mainWrites.filter(w => !(MAIN_CAVE_START <= w[0] && w[0] < MAIN_CAVE_END));
      const mainIdle = mainWrites.filter(w => MAIN_CAVE_START <= w[0] && w[0] < MAIN_CAVE_END);
      const panelBoot = panelWrites.filter(
        w => !(PANEL_CAVE_START <= w[0] && w[0] < PANEL_CAVE_END),
      );
      const panelIdle = panelWrites.filter(w => PANEL_CAVE_START <= w[0] && w[0] < PANEL_CAVE_END);

      assert.ok(mainBoot.length > 0, "expected MAIN stock boot SCKCR write");
      assert.ok(panelBoot.length > 0, "expected PANEL stock boot SCKCR write");
      assert.ok(
        mainBoot.every(([, , val]) => val === 0x0010),
        `unexpected MAIN boot SCKCR write: ${JSON.stringify(mainBoot)}`,
      );
      assert.ok(
        panelBoot.every(([, , val]) => val === 0x0010),
        `unexpected PANEL boot SCKCR write: ${JSON.stringify(panelBoot)}`,
      );
      assert.deepEqual(
        mainIdle.map(([, addr, val]) => [addr, val]),
        [[MAIN_IO_SCKCR_HI, 0x0112]],
      );
      assert.deepEqual(
        panelIdle.map(([, addr, val]) => [addr, val]),
        [[MAIN_IO_SCKCR_HI, 0x0112]],
      );

      // Subsequent idle passes must not rewrite SCKCR on either MCU.
      sim.stepMs(200);
      const afterEvents = sim.drainObserverEvents!();
      assert.deepEqual(sckcrWrites("main", afterEvents), []);
      assert.deepEqual(sckcrWrites("panel", afterEvents), []);
      this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: false, sim });
    } finally {
      sim.close();
    }
  }

  test_runtime_sleep_engages_on_both_mcus_with_ssby_clear(): void {
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
    this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: false });

    // Sample quiet RX 1 ms at a time: both CPUs must enter H8SX_SLEEP
    // repeatedly with SCKCR = 0x0112 and MAIN SBYCR.SSBY (bit 7) == 0.
    let mainSleepHits = 0;
    let panelSleepHits = 0;
    for (let i = 0; i < 100; i++) {
      this.advance(1);
      const st = this.sim.status();
      if (st.mainStatus === H8SX_SLEEP) {
        mainSleepHits += 1;
        const sbycr = this.sim.mainIoShadow(MAIN_IO_SBYCR);
        assert.equal(
          sbycr & 0x80,
          0,
          `MAIN entered runtime SLEEP with SSBY=1 (io_sbycr=0x${sbycr.toString(16).padStart(2, "0")})`,
        );
        assert.equal(sbycr, 0x48);
      }
      if (st.panelStatus === H8SX_SLEEP) {
        panelSleepHits += 1;
      }
    }

    assert.ok(mainSleepHits >= 50, `mainSleepHits=${mainSleepHits} < 50`);
    assert.ok(panelSleepHits >= 50, `panelSleepHits=${panelSleepHits} < 50`);

    // Measure instruction count over 500 ms of quiet RX: sleeping at 22.12 MHz
    // must stay well below stock 44.24 MHz busy-spin on both MCUs.
    const before = this.sim.status();
    this.advance(500);
    const after = this.sim.status();

    const budget = 500 * MAX_BUSY_INSNS_PER_MS_STOCK;
    const mainDelta = after.mainInsns - before.mainInsns;
    const panelDelta = after.panelInsns - before.panelInsns;
    assert.ok(
      mainDelta < Math.trunc((budget * 55) / 100),
      `MAIN executed too many insns during quiet RX (${mainDelta} vs ${budget})`,
    );
    assert.ok(
      panelDelta < Math.trunc((budget * 10) / 100),
      `PANEL executed too many insns during quiet RX (${panelDelta} vs ${budget})`,
    );
    this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: false });
    this.assertWdtHealthy();
  }

  test_fc50_external_tuner_boot_tune_and_detach_gates_sci6_cleanly(): void {
    const [mainImg, panelImg] = this.session.buildStack(IdleSleepAcceptanceTests.patches);
    const sim = new this.session.radiosim.RadioSim(mainImg, panelImg);
    try {
      // Attach virtual FC-50 on MAIN SCI6 before cold boot so
      // ext_tuner_boot_detect detects io_porti bit 2 low and initializes SCI6.
      sim.setFc50({ attached: true, waitMs: 100 });
      sim.setFc50Load({ antennaSwr10: 30, matchedSwr10: 11, tuneMs: 120 });
      this.session.bootToSettledOperating(sim);

      assert.notEqual(
        sim.readMainRam(MAIN_WAIT_TIMER_FLAGS) & 1,
        0,
        "expected FC-50 detected (wait_timer_flags bit 0 == 1)",
      );
      this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: true, sim });

      // Trigger an FC-50 tune cycle via CAT AC002; and confirm SCI6 traffic
      // succeeds and MSTPC14 stays clear while the tuner is attached.
      const cmdsBefore = sim.status().fc50CmdCount;
      sim.catRead(4096);
      sim.catWrite("EX16151;FA014200000;AC002;");
      sim.stepMs(1200);
      const st = sim.status();
      assert.ok(
        st.fc50CmdCount > cmdsBefore,
        "FC-50 received no SCI6 commands during tune cycle",
      );
      assert.equal(st.mainWdtOverflows, 0);
      assert.equal(st.panelWdtOverflows, 0);
      this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: true, sim });

      // Detach FC-50: ext_tuner_presence_poll_tick debounces unplug and
      // clears wait_timer_flags bit 0, so the idle hook stops SCI6 (MSTPC14 = 1).
      sim.setFc50({ attached: false, waitMs: 0 });
      for (let i = 0; i < 100; i++) {
        sim.stepMs(50);
        if ((sim.readMainRam(MAIN_WAIT_TIMER_FLAGS) & 1) === 0) break;
      }
      assert.equal(
        sim.readMainRam(MAIN_WAIT_TIMER_FLAGS) & 1,
        0,
        "expected FC-50 detach to clear wait_timer_flags bit 0",
      );
      sim.stepMs(50);
      this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: false, sim });
    } finally {
      sim.close();
    }
  }

  test_sustained_rx_tuning_cat_menus_tx_and_qsk_zero_regressions(): void {
    this.assertOnOperatingScreen();
    this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: false });
    const startMs = this.sim.status().simMs;
    const dspBefore = this.sim.dspSummary();

    // 1. Sustained quiet RX soak (15 simulated seconds) with zero WDT faults
    //    and zero PANEL ACK retries.
    for (let i = 0; i < 15; i++) {
      this.advance(1000);
      assert.equal(this.ram(MAIN_PANEL_LINK_FLAGS, 1)[0] & 0x10, 0);
    }
    this.assertWdtHealthy();

    // 2. Rapid VFO dial and MULTI tuning.
    this.cat("FA014200000;", { waitMs: 100 });
    assert.equal(this.cat("FA;"), "FA014200000;");
    this.turnVfo(40, { stepMs: 10, settleMs: 120 });
    const tunedFa = this.cat("FA;");
    assert.ok(tunedFa.startsWith("FA") && tunedFa.endsWith(";"));
    assert.ok(Number.parseInt(tunedFa.slice(2, 11), 10) > 14_200_000);

    // 3. CAT FA;/IF;/DA; bursts at 38,400 bps across phase offsets with zero dropped bytes.
    for (let phase = 0; phase < 10; phase++) {
      this.advance(phase % 7);
      const reply = this.cat("FA;IF;DA;", { waitMs: 120 });
      assert.ok(reply.includes("FA"));
      assert.ok(reply.includes("IF"));
      assert.ok(reply.includes("DA"));
      assert.ok(!reply.includes("?;"));
      assert.equal(
        reply.split(";").length - 1,
        3,
        `incomplete CAT burst: ${JSON.stringify(reply)}`,
      );
    }

    // 3b. Binary SPR bulk FRAM read frames over CAT (as used by 891flash backup).
    const fram = this.sim.framBytes();
    for (const addr of [0x0000, 0x0002, 0x020c, 0x556a]) {
      this.sim.catRead(4096);
      this.sim.catWrite(buildSprFrame(addr));
      const raw: number[] = [];
      for (let i = 0; i < 25; i++) {
        this.advance(10);
        for (const b of this.sim.catRead(64)) raw.push(b);
        if (raw.length >= 9) break;
      }
      assert.equal(
        raw.length,
        9,
        `incomplete SPR reply for 0x${addr.toString(16).padStart(4, "0")}: ${JSON.stringify(raw)}`,
      );
      assert.deepEqual(raw.slice(0, 3), [0x53, 0x50, 0x52]);
      assert.equal((raw[3] << 8) | raw[4], addr);
      assert.deepEqual(Uint8Array.from(raw.slice(5, 7)), fram.subarray(addr, addr + 2));
      const csum = raw.slice(0, 7).reduce((a, b) => a + b, 0) & 0xff;
      assert.equal(raw[7], csum);
      assert.equal(raw[8], 0x3b);
    }

    // 4. Softkey / F-LIST and Menu navigation.
    this.tap("F", { settleMs: 250 });
    assert.equal(this.onOperatingScreen(), false);
    this.turnMulti(2, { stepMs: 40 });
    this.tap("CLAR", { settleMs: 250 });
    this.assertOnOperatingScreen();

    this.longHold("F", { holdMs: 2100, settleMs: 250 });
    this.assertInMenu();
    this.turnMulti(3, { stepMs: 40 });
    this.longHold("F", { holdMs: 2100, settleMs: 250 });
    this.assertOnOperatingScreen();

    // 5. Band scope sweep stays responsive while active and returns cleanly.
    this.tap("B", { settleMs: 300 });
    this.advance(1500);
    this.tap("CLAR", { settleMs: 300 });
    this.assertOnOperatingScreen();

    // 6. SSB PTT TX/RX transitions (TX disables sleep; RX re-engages it).
    this.cat("MD02;FA014250000;", { waitMs: 120 });
    this.ptt(true, { settleMs: 350 });
    assert.equal(this.sim.status().txLed, true);
    assert.notEqual(this.ram(MAIN_TX_RX_SEQ_STATE, 1)[0], 0);
    this.ptt(false, { settleMs: 350 });
    assert.equal(this.sim.status().txLed, false);
    assert.equal(this.ram(MAIN_TX_RX_SEQ_STATE, 1)[0], 0);

    // 7. CW QSK keying transitions (CW-U + break-in ON + short hang + key pulses).
    this.cat("MD03;", { waitMs: 100 });
    this.cat("BI1;", { waitMs: 100 });
    this.cat("SD0030;", { waitMs: 100 });
    this.cat("KS020;", { waitMs: 100 });
    for (let i = 0; i < 4; i++) {
      this.sim.setCwKey({ dot: true });
      this.advance(120);
      assert.equal(this.sim.status().txLed, true);
      this.sim.setCwKey({ dot: false });
      this.advance(450);
    }
    assert.equal(this.sim.status().txLed, false);
    assert.equal(this.ram(MAIN_TX_RX_SEQ_STATE, 1)[0], 0);

    // 8. Finish out >= 30 simulated seconds of active + quiet workload and
    //    confirm DSP polling, WDT health, Phase 2 clocks/MSTPCR, and idle sleep.
    const remainingMs = Math.max(0, 30_000 - (this.sim.status().simMs - startMs));
    if (remainingMs > 0) this.advance(remainingMs);

    const st = this.sim.status();
    assert.ok(st.simMs - startMs >= 30_000);
    assert.equal(st.mainWdtOverflows, 0);
    assert.equal(st.panelWdtOverflows, 0);
    this.assertWdtHealthy();
    assert.ok(this.sim.dspSummary().pollCount > dspBefore.pollCount);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_SBYCR) & 0x80, 0);
    this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: false });
  }

  test_power_off_standby_restores_ssby_and_stops_modules(): void {
    this.assertOnOperatingScreen();
    this.advance(20);
    // Runtime sleep cleared SSBY and set SCKCR=0x0112 on MAIN before power-off.
    assert.equal(this.sim.mainIoShadow(MAIN_IO_SBYCR), 0x48);
    this.#assertMainPhase2ClocksAndMstpcr({ fc50Active: false });

    // Graceful CAT PS0; shutdown runs stock power_off_sequence (0x001094).
    this.sim.catWrite("PS0;");
    this.waitUntil(
      () =>
        this.sim.mainIoShadow(MAIN_IO_SBYCR) === 0xc8 &&
        this.sim.status().mainStatus === H8SX_SLEEP,
      { timeoutMs: 1500, pollMs: 20, description: "MAIN Software Standby after PS0;" },
    );
    assert.equal(this.sim.mainIoShadow(MAIN_IO_SBYCR), 0xc8);
    assert.equal(this.#mainSckcr(), 0x0010);
    for (let addr = MAIN_IO_MSTPCRA_HI; addr <= MAIN_IO_MSTPCRC_LO; addr++) {
      assert.equal(
        this.sim.mainIoShadow(addr),
        0xff,
        `MAIN MSTPCR byte at 0x${addr.toString(16).padStart(6, "0")} not 0xff in Standby`,
      );
    }
    // MAIN must remain halted across subsequent ticks.
    const insnsHalted = this.sim.status().mainInsns;
    this.advance(100);
    assert.equal(this.sim.status().mainInsns, insnsHalted);
    assert.equal(this.sim.status().mainStatus, H8SX_SLEEP);
  }

  test_power_button_hold_triggers_power_off_sequence(): void {
    this.assertOnOperatingScreen();
    this.advance(20);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_SBYCR), 0x48);
    assert.equal(this.#mainSckcr(), 0x0112);
    assert.notEqual(this.sim.mainIoShadow(MAIN_IO_TIER_0) & 0x01, 0);

    this.sim.keyDown("power");
    this.waitUntil(
      () => {
        const pc = this.sim.status().mainPc;
        const inReleaseWait = 0x0012f0 <= pc && pc < 0x001344;
        // At SCKCR=0x0112 (5,520 insns/ms), the tight power_button_release_wait
        // spin loop calls watchdog_service (0x02c888..0x02c898) at a period that
        // divides 5,520, so fixed 20 ms polls can sample inside watchdog_service
        // after power_button_release_wait has disabled TPU0's 1 ms IRQ (TIER0.0).
        const inWdtDuringReleaseWait =
          0x02c888 <= pc &&
          pc < 0x02c898 &&
          (this.sim.mainIoShadow(MAIN_IO_TIER_0) & 0x01) === 0;
        return inReleaseWait || inWdtDuringReleaseWait;
      },
      {
        timeoutMs: 2000,
        pollMs: 20,
        description: "power_button_task reaching power_button_release_wait",
      },
    );
    this.sim.keyUp("power");
    assert.equal(this.sim.status().mainWdtOverflows, 0);
  }

  test_hooks_installed_in_caves(): void {
    const [mainImg, panelImg] = this.session.buildStack(IdleSleepAcceptanceTests.patches);

    // Confirm MAIN patches tuner_sci6_init (0x02e3f2) with a JMP into MAIN cave.
    const mainHook = mainImg.subarray(MAIN_TUNER_SCI6_HOOK_ADDR, MAIN_TUNER_SCI6_HOOK_ADDR + 4);
    assert.equal(mainHook[0], 0x5a); // JMP @aa:24
    const mainTarget = (mainHook[1] << 16) | (mainHook[2] << 8) | mainHook[3];
    assert.ok(mainTarget >= MAIN_CAVE_START && mainTarget < MAIN_CAVE_END);

    // Confirm PANEL patches vector_irq0's delay_40_iters call (0x001074)
    // with a JSR into the idle-sleep PANEL cave (0x010a00..).
    const panelHook = panelImg.subarray(PANEL_IRQ0_HOOK_ADDR, PANEL_IRQ0_HOOK_ADDR + 4);
    assert.equal(panelHook[0], 0x5e); // JSR @aa:24
    const panelTarget = (panelHook[1] << 16) | (panelHook[2] << 8) | panelHook[3];
    assert.ok(panelTarget >= PANEL_CAVE_START && panelTarget < PANEL_CAVE_END);
  }
}

/** Mixed-flash safety: patched MAIN with stock PANEL. */
export class IdleSleepMainOnlyAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["idle-sleep"] as const;
  static override readonly stockPanel = true;

  test_main_only_sleeps_and_operates_cleanly_with_stock_panel(): void {
    this.assertOnOperatingScreen();
    assert.equal(
      (this.sim.mainIoShadow(MAIN_IO_SCKCR_HI) << 8) | this.sim.mainIoShadow(MAIN_IO_SCKCR_LO),
      0x0112,
    );
    assert.equal(this.sim.mainIoShadow(MAIN_IO_MSTPCRA_HI), 0x7f);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_MSTPCRC_HI), 0x7f);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_MSTPCRC_LO), 0xe0);
    let hits = 0;
    for (let i = 0; i < 50; i++) {
      this.advance(1);
      if (this.sim.status().mainStatus === H8SX_SLEEP) {
        hits += 1;
        assert.equal(this.sim.mainIoShadow(MAIN_IO_SBYCR), 0x48);
      }
    }
    assert.ok(hits >= 25, `hits=${hits} < 25`);
    assert.equal(this.cat("ID;"), "ID0650;");
    this.ptt(true, { settleMs: 250 });
    assert.equal(this.sim.status().txLed, true);
    this.ptt(false, { settleMs: 250 });
    assert.equal(this.sim.status().txLed, false);
    this.assertWdtHealthy();
  }
}

/** Full Recommended Pack + eco-dim + idle-sleep coexistence (and contract assertions). */
export class IdleSleepRecommendedStackAcceptanceTests extends RecommendedLayeredTestCase {
  static override readonly extraPatches = ["menu-bus", "eco-dim", "idle-sleep"] as const;

  test_stacks_with_recommended_pack_and_eco_dim_cleanly(): void {
    this.assertOnOperatingScreen();
    this.assertCat("ID;", "ID0650;");
    assert.equal(
      (this.sim.mainIoShadow(MAIN_IO_SCKCR_HI) << 8) | this.sim.mainIoShadow(MAIN_IO_SCKCR_LO),
      0x0112,
    );
    assert.equal(this.sim.mainIoShadow(MAIN_IO_MSTPCRA_HI), 0x7f);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_MSTPCRC_HI), 0x7f);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_MSTPCRC_LO), 0xe0);

    const before = this.sim.status();
    const sampleMs = 250;
    let mainHits = 0;
    let panelHits = 0;
    for (let i = 0; i < sampleMs; i++) {
      this.advance(1);
      const st = this.sim.status();
      assert.equal(this.ram(MAIN_PANEL_LINK_FLAGS, 1)[0] & 0x10, 0);
      if (st.mainStatus === H8SX_SLEEP) {
        mainHits += 1;
        assert.equal(this.sim.mainIoShadow(MAIN_IO_SBYCR), 0x48);
      }
      if (st.panelStatus === H8SX_SLEEP) {
        panelHits += 1;
      }
    }
    const after = this.sim.status();
    assert.ok(mainHits >= 1, `mainHits=${mainHits} < 1`);
    assert.ok(panelHits >= 100, `panelHits=${panelHits} < 100`);
    assert.ok(
      after.mainInsns - before.mainInsns <
        Math.trunc((sampleMs * MAX_BUSY_INSNS_PER_MS_STOCK * 55) / 100),
    );

    // Exercise Recommended pack features (Shift preview, band up, dual TX
    // meter, eco-dim Menu 19-04 / CAT EX1904, and CAT) while idle-sleep is
    // active at 22.12 MHz.
    this.hold(
      "F",
      () => {
        this.assertSoftkey(3, "PG2", { inverted: true, board: "panel" });
        this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
      },
      { holdMs: 560 },
    );
    this.assertCat("EX19051;", ""); // UP-DN
    this.tap("BAND");
    this.assertCat("FA;", "FA010100000;");
    this.assertCat("EX1904;", "EX19040;");
    this.cat("EX19041;", { waitMs: 150 });
    this.assertCat("EX1904;", "EX19041;");
    this.cat("EX19040;", { waitMs: 150 });
    this.assertCat("EX1904;", "EX19040;");
    this.setMeters({ fwdPower: 0xc0, revPower: 0x10 });
    this.ptt(true, { settleMs: 350 });
    this.assertDualTxMeter("SWR", { minBar: 40 });
    this.ptt(false, { settleMs: 350 });
    this.assertDualTxMeter("NONE", { minBar: 0, maxBar: 0 });
    this.assertWdtHealthy();
  }
}
