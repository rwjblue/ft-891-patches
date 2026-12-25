/** Dual-MCU RadioSim acceptance tests for FT-891 SWR Audio Tone (swr-tone). */

import assert from "node:assert/strict";
import {
  RadioTestCase,
  UPSTREAM_RECOMMENDED,
  type FramSetupSpec,
} from "../../tools/acceptance.ts";

const MAIN_SIDETONE_ACTIVE_FLAGS = 0xff2042;
const MAIN_TICK_PREV_ISR_COUNT = 0xff23c5;
const MAIN_TX_RX_SEQ_STATE = 0xff23fc;
const MAIN_AUDIO_DAC_CH8_CACHE = 0xff2455;
const MAIN_SCALE_MID = 0xff8c7b;
const MAIN_ST_RAM_MAGIC = 0xff900c;
const MAIN_ST_ENABLED = 0xff900e;
const MAIN_ST_STATE = 0xff9010;
const MAIN_TXB_ACTIVE = 0xff9034;
const MAIN_SWEEP_PHASE = 0xff9092;

const FRAM_ST_BASE = 0x5b64;
const ST_FRAM_MAGIC = 0x53;

const IO_PHDR = 0xfffba4;
const IO_TIER_3 = 0xfffff4;

const QT_SWEEP_STACK = [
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
] as const;

const FULL_LOCAL_STACK = [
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
] as const;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function readU32Be(bytes: Uint8Array): number {
  return (
    ((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) >>> 0
  );
}

class SwrToneBase extends RadioTestCase {
  static override stackFramSetup(): FramSetupSpec {
    return {
      tag: "swr-tone-scale-128",
      transform(fram: Uint8Array): void {
        // Distinct synthetic 5/10/20/50/100 W curves & unity Q7 scale (128).
        const row = new Uint8Array([
          0xc0, 0xc0, 0xc0, 0x90, 0x90, 0x90, 0x60, 0x60, 0x60, 0x40, 0x40, 0x40, 0x20, 0x20, 0x20,
        ]);
        for (let band = 0; band < 12; band++) {
          fram.set(row, 0x5a + 15 * band);
        }
        fram[0xe3] = 128;
      },
    };
  }

  protected u8(addr: number): number {
    return this.ram(addr, 1)[0];
  }

  protected setMainRam(addr: number, data: Uint8Array): void {
    this.pokeMainRam(addr, data);
    this.assertRam(addr, data);
  }

  protected setupUsb20m(): void {
    for (const cmd of ["FA014200000;", "MD02;", "ML0000;", "EX0504050;"] as const) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
  }

  protected setSwrTone(enabled: number): void {
    assert.equal(this.cat(`EX1902${enabled};`, { waitMs: 150 }), "");
    assert.equal(this.cat("EX1902;"), `EX1902${enabled};`);
    this.assertRam(MAIN_ST_ENABLED, new Uint8Array([enabled]));
    this.assertFram(FRAM_ST_BASE, new Uint8Array([ST_FRAM_MAGIC, enabled]));
  }

  protected startQuickTuneMod(): void {
    this.highlightMod("QTUNE");
    this.press("MULTI", { settleMs: 0 });
    this.waitUntil(
      () => this.u8(MAIN_TXB_ACTIVE) === 3 && this.u8(MAIN_TX_RX_SEQ_STATE) === 3,
      { timeoutMs: 600, pollMs: 5, description: "Quick Tune active TX" },
    );
    this.release("MULTI", { settleMs: 120 });
  }

  protected assertCleanStopped(options: { expectedRxDac?: number | null } = {}): void {
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.waitUntil(
      () =>
        this.u8(MAIN_ST_STATE) === 0 &&
        (this.sim.mainIoShadow(IO_TIER_3) & 1) === 0 &&
        (this.u8(MAIN_SIDETONE_ACTIVE_FLAGS) & 0x20) === 0,
      {
        timeoutMs: 250,
        pollMs: 5,
        description: "SWR tone STOPPING failsafe restored TPU3 cleanly",
      },
    );
    if (options.expectedRxDac !== undefined && options.expectedRxDac !== null) {
      this.waitUntil(() => this.u8(MAIN_TX_RX_SEQ_STATE) === 0, {
        timeoutMs: 600,
        pollMs: 10,
        description: "TX sequencer returned to RX idle",
      });
      this.advance(20);
      assert.equal(this.u8(MAIN_AUDIO_DAC_CH8_CACHE), options.expectedRxDac);
    }
  }
}

export class SwrToneAcceptanceTests extends SwrToneBase {
  static override readonly patches = QT_SWEEP_STACK;

  test_default_off_menu_1902_and_fram_persistence(): void {
    this.setupUsb20m();
    this.assertRam(MAIN_ST_RAM_MAGIC, asciiBytes("ST"));
    this.assertRam(MAIN_ST_ENABLED, new Uint8Array([0x00]));
    assert.equal(this.cat("EX1902;"), "EX19020;");
    assert.equal(this.cat("EX19022;"), "?;");

    // Default OFF: Quick Tune transmits completely silently.
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.startQuickTuneMod();
    for (let i = 0; i < 120; i++) {
      this.advance(5);
      assert.equal(this.sim.status().sidetoneHz, 0);
    }
    this.tap("MULTI", { settleMs: 100 });

    // Enable via CAT EX19021; -> persists across power cycle.
    this.setSwrTone(1);
    this.powerCycle();
    assert.equal(this.cat("EX1902;"), "EX19021;");
    this.assertRam(MAIN_ST_ENABLED, new Uint8Array([0x01]));
    this.assertFram(FRAM_ST_BASE, new Uint8Array([ST_FRAM_MAGIC, 1]));

    // Disable via CAT EX19020; -> persists OFF across power cycle.
    this.setSwrTone(0);
    this.powerCycle();
    assert.equal(this.cat("EX1902;"), "EX19020;");
    this.assertRam(MAIN_ST_ENABLED, new Uint8Array([0x00]));

    // Open Menu 19-02, toggle ON via Menu UI, commit, and verify persistence.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e; // 18-03
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(1); // 19-02
    const row = this.ram(0xff8cd7, 1)[0];
    const raw = this.panelRam(0xff2a8c + row * 50, 50);
    assert.deepEqual(raw.subarray(0, 5), asciiBytes("19-02"));
    assert.deepEqual(raw.subarray(5, 15), asciiBytes("MODS      "));
    assert.deepEqual(raw.subarray(15, 30), asciiBytes("SWR TONE       "));
    assert.deepEqual(raw.subarray(35, 45), asciiBytes("OFF       "));
    this.tap("MULTI");
    this.turnMulti(1);
    assert.deepEqual(this.panelRam(0xff2a8c + row * 50 + 35, 10), asciiBytes("ON        "));
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();
    assert.equal(this.cat("EX1902;"), "EX19021;");
    this.assertRam(MAIN_ST_ENABLED, new Uint8Array([0x01]));
    this.assertWdtHealthy();
  }

  test_quick_tune_falling_pitch_usb_moni_off_and_beep_volume(): void {
    this.setupUsb20m();
    // Capture stock RX audio DAC ch 8 value before any key beep (ML1 default 50 -> 30).
    const stockRxDac = this.u8(MAIN_AUDIO_DAC_CH8_CACHE);
    assert.ok(stockRxDac > 0, `expected stockRxDac > 0, got ${stockRxDac}`);

    // Set Menu 05-04 GENERAL BEEP LEVEL = 100 (distinct from stock RX monitor level 50).
    assert.equal(this.cat("EX0504100;", { waitMs: 150 }), "");
    this.setSwrTone(1);
    this.advance(200);

    // Start at 3.0:1 (fwd=100, rev=50 -> 804 Hz) in USB with MONI=OFF.
    this.setMeters({ fwdPower: 100, revPower: 50, settleMs: 0 });
    this.startQuickTuneMod();

    // Verify exact falling pitch curve and Menu 05-04 volume tracking.
    const phdrBefore = this.sim.mainIoShadow(IO_PHDR);
    this.waitUntil(() => this.sim.status().sidetoneHz === 804, {
      timeoutMs: 300,
      pollMs: 5,
      description: "Quick Tune fresh start at 3.0:1 -> 804 Hz",
    });
    const dacAt100 = this.u8(MAIN_AUDIO_DAC_CH8_CACHE);
    assert.ok(dacAt100 > stockRxDac, `expected dacAt100 (${dacAt100}) > stockRxDac (${stockRxDac})`);
    // Never modifies stock speaker mute GPIO (io_phdr bit 4).
    assert.equal(this.sim.mainIoShadow(IO_PHDR) & 0x10, phdrBefore & 0x10);

    // Step through 2.0:1 -> 1.5:1 -> 1.0:1 (reflected == 0 IS audible at 480 Hz).
    const steps: readonly (readonly [number, number, number])[] = [
      [120, 40, 621],
      [100, 20, 546],
      [100, 0, 480],
    ];
    for (const [fwd, rev, expectedHz] of steps) {
      this.setMeters({ fwdPower: fwd, revPower: rev, settleMs: 0 });
      this.waitUntil(() => this.sim.status().sidetoneHz === expectedHz, {
        timeoutMs: 350,
        pollMs: 5,
        description: `Quick Tune slew to ${expectedHz} Hz (fwd=${fwd}, rev=${rev})`,
      });
    }

    // Pressing [F] during active Quick Tune aborts TX without toggling SWR Tone.
    this.press("F", { settleMs: 100 });
    assert.equal(this.u8(MAIN_TXB_ACTIVE) & 3, 0);
    this.release("F", { settleMs: 50 });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });
    this.assertRam(MAIN_ST_ENABLED, new Uint8Array([0x01]));
    this.assertFram(FRAM_ST_BASE, new Uint8Array([ST_FRAM_MAGIC, 1]));

    // Menu 05-04 = 0 silences DAC ch 8 cleanly while tone runs, then restores RX DAC.
    assert.equal(this.cat("EX0504000;", { waitMs: 150 }), "");
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.startQuickTuneMod();
    this.waitUntil(() => this.sim.status().sidetoneHz === 546, {
      timeoutMs: 300,
      pollMs: 5,
      description: "Quick Tune active with 05-04 = 0",
    });
    assert.equal(this.u8(MAIN_AUDIO_DAC_CH8_CACHE), 0);
    this.press("MULTI", { settleMs: 0 });
    this.waitUntil(() => (this.u8(MAIN_TXB_ACTIVE) & 3) === 0, {
      timeoutMs: 250,
      pollMs: 1,
      description: "Quick Tune cancel with 05-04 = 0",
    });
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.release("MULTI", { settleMs: 120 });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });
    this.assertWdtHealthy();
  }

  test_quick_tune_fault_invalid_cancel_timeout_and_ptt_silence(): void {
    this.setupUsb20m();
    const stockRxDac = this.u8(MAIN_AUDIO_DAC_CH8_CACHE);
    assert.equal(this.cat("EX0504100;", { waitMs: 150 }), "");
    this.setSwrTone(1);
    this.advance(200);

    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.startQuickTuneMod();
    this.waitUntil(() => this.sim.status().sidetoneHz === 546, {
      timeoutMs: 300,
      pollMs: 5,
      description: "Quick Tune playing 546 Hz",
    });
    const playing = this.sim.snapshot();

    // 1. Weak forward (fwd < 10) -> immediate silence
    this.setMeters({ fwdPower: 9, revPower: 0, settleMs: 25 });
    assert.equal(this.sim.status().sidetoneHz, 0);

    // 2. Clipped ADC (fwd == 255 and rev == 255) -> immediate silence
    const clipped: readonly (readonly [number, number])[] = [
      [255, 20],
      [100, 255],
    ];
    for (const [fwd, rev] of clipped) {
      this.sim.restore(playing);
      this.setMeters({ fwdPower: fwd, revPower: rev, settleMs: 25 });
      assert.equal(this.sim.status().sidetoneHz, 0, `fwd=${fwd} rev=${rev}`);
    }

    // 3. Erased/invalid band scale (0 and 255) -> immediate silence
    for (const badScale of [0, 255] as const) {
      this.sim.restore(playing);
      this.setMainRam(MAIN_SCALE_MID, new Uint8Array([badScale]));
      this.advance(5);
      assert.equal(this.sim.status().sidetoneHz, 0, `badScale=${badScale}`);
    }

    // 4. Stale tick (tick_elapsed_delta >= 150) -> immediate silence
    // Rewind tick_prev_isr_count too so scheduler_update_ticks() still
    // derives >= 150 regardless of where the snapshot paused in main_task_loop.
    this.sim.restore(playing);
    const prevIsr = (this.u8(MAIN_TICK_PREV_ISR_COUNT) - 150) & 0xff;
    this.setMainRam(MAIN_TICK_PREV_ISR_COUNT, new Uint8Array([prevIsr, 150]));
    this.advance(2);
    assert.equal(this.sim.status().sidetoneHz, 0);

    // 5. HI-SWR (>= 5.0:1 -> stock swr_display_flags bit 3) -> immediate silence
    this.sim.restore(playing);
    this.setMeters({ fwdPower: 100, revPower: 70, settleMs: 30 });
    assert.equal(this.sim.status().sidetoneHz, 0);

    // 6. Competing MIC PTT -> immediate silence & clean restore
    this.sim.restore(playing);
    this.ptt(true, { settleMs: 50 });
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.ptt(false, { settleMs: 200 });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });

    // 7. Cancel via MULTI -> immediate 0 ms same-pass silence & clean restore
    this.sim.restore(playing);
    this.press("MULTI", { settleMs: 0 });
    this.waitUntil(() => (this.u8(MAIN_TXB_ACTIVE) & 3) === 0, {
      timeoutMs: 250,
      pollMs: 1,
      description: "Quick Tune cancel via MULTI",
    });
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.release("MULTI", { settleMs: 120 });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });

    // 8. Hold above the AUTO threshold through the 10 s timeout.
    this.sim.restore(playing);
    this.setMeters({ fwdPower: 100, revPower: 30, settleMs: 0 });
    this.waitUntil(() => (this.u8(MAIN_TXB_ACTIVE) & 3) === 0, {
      timeoutMs: 11_000,
      pollMs: 50,
      description: "Quick Tune 10 s timeout",
    });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });
    this.assertWdtHealthy();
  }

  test_swr_sweep_live_dip_chirps_gaps_abort_and_frozen_review_silence(): void {
    this.setupUsb20m();
    const stockRxDac = this.u8(MAIN_AUDIO_DAC_CH8_CACHE);
    assert.equal(this.cat("EX0504100;", { waitMs: 150 }), "");
    this.setSwrTone(1);
    this.advance(200);

    this.highlightMod("SWEEP");
    this.press("MULTI", { settleMs: 110 });
    this.release("MULTI", { settleMs: 1 });

    // Feed a synthetic V-shaped SWR dip across the 41-point sweep, including
    // a reflected == 0 gap near the middle.
    const chirpByFreq = new Map<number, number>();
    let sawGapSilent = false;
    let sawInterPointSilent = false;
    const gapHz = 14_200_000;

    const revForFreq = (hz: number): number => {
      if (hz === gapHz) return 0; // gap must stay silent in SWR Sweep!
      const dist = Math.abs(hz - 14_200_000);
      if (dist <= 15_000) return 14; // ~1.3:1 (low pitch)
      if (dist <= 45_000) return 25; // ~1.7:1 (mid pitch)
      return 42; // ~2.5:1 (higher pitch, < 3.0:1)
    };

    for (let i = 0; i < 1800; i++) {
      const phase = this.u8(MAIN_SWEEP_PHASE);
      if (phase === 8) break; // RESULT (frozen review)
      const txHz = readU32Be(this.ram(0xff23a6, 4));
      this.setMeters({ fwdPower: 100, revPower: revForFreq(txHz), settleMs: 0 });
      this.advance(5);
      const hz = this.sim.status().sidetoneHz;
      if ((phase === 5 || phase === 6 || phase === 2) && hz === 0) {
        sawInterPointSilent = true;
      }
      if (phase === 4 && txHz === gapHz) {
        assert.equal(hz, 0);
        sawGapSilent = true;
      } else if (hz > 0) {
        chirpByFreq.set(txHz, hz);
      }
    }

    assert.equal(this.u8(MAIN_SWEEP_PHASE), 8);
    assert.equal(sawInterPointSilent, true);
    assert.equal(sawGapSilent, true);
    assert.equal(chirpByFreq.has(gapHz), false);

    // Verify pitch actually dipped near 14.200 MHz vs edges!
    const dipPitches: number[] = [];
    const edgePitches: number[] = [];
    for (const [f, hz] of chirpByFreq.entries()) {
      if (Math.abs(f - 14_200_000) <= 15_000) dipPitches.push(hz);
      if (Math.abs(f - 14_200_000) > 45_000) edgePitches.push(hz);
    }
    assert.ok(dipPitches.length > 0 && edgePitches.length > 0);
    assert.ok(Math.max(...dipPitches) < Math.min(...edgePitches));

    // Frozen review: scrolling MULTI cursor stays completely silent!
    this.assertCleanStopped({ expectedRxDac: stockRxDac });
    for (const steps of [3, -5, 4] as const) {
      this.turnMulti(steps, { settleMs: 100 });
      assert.equal(this.sim.status().sidetoneHz, 0);
    }

    // Start a second sweep directly from frozen review (MULTI push) and verify
    // pause & clipped rev==255 abort silence.
    this.press("MULTI", { settleMs: 110 });
    this.release("MULTI", { settleMs: 1 });
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.waitUntil(() => this.sim.status().sidetoneHz === 546, {
      timeoutMs: 1000,
      pollMs: 5,
      description: "SWR Sweep chirp active",
    });
    const sweepActive = this.sim.snapshot();

    // Pause with MULTI -> immediate 0 ms same-pass silence & clean restore
    this.press("MULTI", { settleMs: 0 });
    this.waitUntil(() => (this.u8(MAIN_TXB_ACTIVE) & 3) === 0, {
      timeoutMs: 250,
      pollMs: 1,
      description: "SWR Sweep pause via MULTI",
    });
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.release("MULTI", { settleMs: 120 });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });

    // Clipped reflected == 255 -> immediate silence & clean restore
    this.sim.restore(sweepActive);
    this.setMeters({ fwdPower: 100, revPower: 255, settleMs: 15 });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });
    this.assertWdtHealthy();
  }

  test_stock_rx_key_beeps_and_cw_sidetone_non_interference(): void {
    this.setupUsb20m();
    this.setSwrTone(1);
    this.advance(200);

    // Stock CW TX sidetone plays normal CW pitch (700 Hz default) cleanly when swr-tone is ON.
    for (const cmd of ["FA014050000;", "MD03;", "BI1;"] as const) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    this.cwKey({ dot: true, settleMs: 120 });
    const cwHz = this.sim.status().sidetoneHz;
    assert.ok(cwHz > 0, `expected cwHz > 0, got ${cwHz}`);
    assert.notEqual(cwHz, 480);
    // Our state machine stayed completely IDLE during normal CW TX!
    this.assertRam(MAIN_ST_STATE, new Uint8Array([0x00]));
    this.cwKey({ dot: false, settleMs: 500 });
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.assertWdtHealthy();
  }
}

export class SwrToneLocalFullStackAcceptanceTests extends SwrToneBase {
  static override readonly patches = FULL_LOCAL_STACK;

  test_full_local_stack_with_favorites_scope_quick_tune_and_sweep(): void {
    this.setupUsb20m();
    const stockRxDac = this.u8(MAIN_AUDIO_DAC_CH8_CACHE);
    this.setSwrTone(1);

    // Quick Tune in full local stack plays live falling pitch cleanly.
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.startQuickTuneMod();
    this.waitUntil(() => this.sim.status().sidetoneHz === 546, {
      timeoutMs: 300,
      pollMs: 5,
      description: "Full local stack Quick Tune SWR tone at 546 Hz",
    });
    this.press("MULTI", { settleMs: 0 });
    this.waitUntil(() => (this.u8(MAIN_TXB_ACTIVE) & 3) === 0, {
      timeoutMs: 250,
      pollMs: 1,
      description: "Full local stack Quick Tune cancel",
    });
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.release("MULTI", { settleMs: 120 });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });
    this.assertWdtHealthy();
  }
}

export class SwrToneRecommendedPackAcceptanceTests extends SwrToneBase {
  static override readonly patches = FULL_LOCAL_STACK;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;

  test_full_stack_with_upstream_recommended_pack(): void {
    this.setupUsb20m();
    const stockRxDac = this.u8(MAIN_AUDIO_DAC_CH8_CACHE);
    this.setSwrTone(1);

    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.startQuickTuneMod();
    this.waitUntil(() => this.sim.status().sidetoneHz === 546, {
      timeoutMs: 300,
      pollMs: 5,
      description: "Recommended Pack + full stack Quick Tune SWR tone at 546 Hz",
    });
    this.press("MULTI", { settleMs: 0 });
    this.waitUntil(() => (this.u8(MAIN_TXB_ACTIVE) & 3) === 0, {
      timeoutMs: 250,
      pollMs: 1,
      description: "Recommended Pack Quick Tune cancel",
    });
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.release("MULTI", { settleMs: 120 });
    this.assertCleanStopped({ expectedRxDac: stockRxDac });
    this.assertWdtHealthy();
  }
}
