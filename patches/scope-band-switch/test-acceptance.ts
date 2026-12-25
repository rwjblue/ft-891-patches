/** Dual-MCU RadioSim acceptance tests for FT-891 Spectrum Scope Band Switch Fix. */

import assert from "node:assert/strict";
import {
  RadioTestCase,
  RecommendedLayeredTestCase,
  type RadioSimLike,
} from "../../tools/acceptance.ts";
import {
  OBS_BOARD_MAIN,
  OBS_WATCH_DEST,
  OBS_WATCH_WRITE,
  type ObsEvent,
} from "../../tools/radiosim.ts";

// Stock MAIN 01-10 RAM & I/O addresses.
const MAIN_TUNER_ACTIVE_FLAGS = 0xff202b; // bit 1 = band scope screen active
const MAIN_PLL_VCO_BAND_SEL = 0xff2388; // 1: <=13.9 MHz, 2: 13.9..33.0, 3: 33.0..56.0
const MAIN_SYNTH_RX_BAND_INDEX = 0xff23ac;
const MAIN_SYNTH_TX_LPF_BAND_INDEX = 0xff23ad;
const MAIN_RF_SHIFT_REG_LAST = 0xff23b4; // 3-byte cache (byte0, byte1, byte2)
const MAIN_SCOPE_SWEEP_STATE = 0xff8a57; // 0=idle, 1..3=sweeping, 4=restore
const MAIN_IO_PADR = 0xffff59; // Port A serial bus (bit 6 DATA, bit 5 CLK, bits 4..3 mux, bits 2..0 latch)

type RfFrame = readonly [number, number, number];

/**
 * Decode every 24-bit RF shift-register frame latched via Port A latch 6.
 *
 * Stock port_a_select_rf_shift_reg (0x029244) sets bits 4..3 = 0b11,
 * port_a_shift_byte_thunk (0x0292ee) shifts 24 bits MSB-first on rising
 * edges of bit 5 (CLK) from bit 6 (DATA), and port_a_latch_rf_shift_reg
 * (0x029284) pulses bits 2..0 = 6.
 */
function decodePortALatch6Frames(events: readonly ObsEvent[]): RfFrame[] {
  const frames: RfFrame[] = [];
  let bits: number[] = [];
  let prev = 0;
  for (const ev of events) {
    if (ev.kind !== "data_write" || ev.addr !== MAIN_IO_PADR) continue;
    const val = ev.value & 0xff;
    const busSel = (val >> 3) & 0x03;
    // Capture MSB-first bits clocked while RF shift-register bus (11) is selected.
    if (busSel === 0x03 && (prev & 0x20) === 0 && (val & 0x20) !== 0) {
      bits.push(val & 0x40 ? 1 : 0);
      if (bits.length > 24) {
        bits = bits.slice(-24);
      }
    }
    // Latch 6 strobe rising edge (bits 2..0 transition into 6).
    if ((prev & 0x07) !== 6 && (val & 0x07) === 6 && bits.length === 24) {
      let word = 0;
      for (const b of bits) {
        word = (word << 1) | b;
      }
      frames.push([(word >>> 16) & 0xff, (word >>> 8) & 0xff, word & 0xff]);
      bits = [];
    }
    prev = val;
  }
  return frames;
}

function bytes3Equal(a: Uint8Array, b: Uint8Array): boolean {
  return a.length === b.length && a[0] === b[0] && a[1] === b[1] && a[2] === b[2];
}

function hasFrame(frames: readonly RfFrame[], target: RfFrame): boolean {
  return frames.some(f => f[0] === target[0] && f[1] === target[1] && f[2] === target[2]);
}

function keyTapSim(sim: RadioSimLike, key: string): void {
  sim.keyDown(key);
  sim.stepMs(80);
  sim.keyUp(key);
  sim.stepMs(100);
}

function enterScope(t: RadioTestCase): void {
  if ((t.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02) === 0) {
    t.assertSoftkey(1, "SCP");
    t.tap("B", { settleMs: 300 });
  }
  t.waitUntil(() => Boolean(t.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02), {
    timeoutMs: 1000,
    pollMs: 20,
    description: "band scope screen active",
  });
}

function triggerAndFinishSweep(t: RadioTestCase): Uint8Array[] {
  // Trigger a single-shot scope sweep and sample rf_shift_reg_last_bytes until idle.
  const seen: Uint8Array[] = [];
  // Press [A] (SWP) to start a manual sweep on the scope screen.
  t.tap("A", { settleMs: 40 });
  let started = false;
  for (let i = 0; i < 250; i++) {
    t.advance(10);
    const st = t.ram(MAIN_SCOPE_SWEEP_STATE, 1)[0];
    const cur = Uint8Array.from(t.ram(MAIN_RF_SHIFT_REG_LAST, 3));
    if (seen.length === 0 || !bytes3Equal(seen[seen.length - 1], cur)) {
      seen.push(cur);
    }
    if (st !== 0) {
      started = true;
    } else if (started) {
      // Allow one extra settle window for vfo_frequency_synth_task restore.
      t.advance(60);
      const restored = Uint8Array.from(t.ram(MAIN_RF_SHIFT_REG_LAST, 3));
      if (!bytes3Equal(seen[seen.length - 1], restored)) {
        seen.push(restored);
      }
      break;
    }
  }
  assert.equal(started, true, "scope sweep never entered active state");
  assert.equal(
    t.ram(MAIN_SCOPE_SWEEP_STATE, 1)[0],
    0,
    "scope sweep did not return to idle",
  );
  return seen;
}

export class ScopeBandSwitchAcceptance extends RadioTestCase {
  static override readonly patches = ["scope-band-switch"] as const;

  test_sweep_across_13_9_mhz_vco_and_9_9_mhz_bpf_updates_and_restores(): void {
    // 1. Operating VFO at 13.880 MHz (VCO 1, 9.9-20.9 MHz BPF -> byte1 = 0x41).
    //    Default 100 kHz span sweeps ~13.830..13.930 MHz: crosses 13.9 MHz
    //    into VCO 2 (byte1 = 0x42), ends in VCO 2, then state 4 restores 0x41.
    assert.equal(this.cat("FA013880000;MD02;", { waitMs: 200 }), "");
    const pre13880 = Uint8Array.from(this.ram(MAIN_RF_SHIFT_REG_LAST, 3));
    assert.equal(pre13880[1], 0x41);
    const txLpfBefore = this.ram(MAIN_SYNTH_TX_LPF_BAND_INDEX, 1)[0];

    enterScope(this);
    const seenVco = triggerAndFinishSweep(this);
    const seenB1 = seenVco.map(b => b[1]);
    assert.ok(seenB1.includes(0x41), `expected VCO1 (0x41) in ${JSON.stringify(seenB1)}`);
    assert.ok(seenB1.includes(0x42), `expected VCO2 (0x42) in ${JSON.stringify(seenB1)}`);
    // Operating VFO shift register and TX LPF index restored cleanly in state 4.
    assert.deepEqual(this.ram(MAIN_RF_SHIFT_REG_LAST, 3), pre13880);
    assert.equal(this.ram(MAIN_SYNTH_TX_LPF_BAND_INDEX, 1)[0], txLpfBefore);
    assert.equal(this.ram(MAIN_PLL_VCO_BAND_SEL, 1)[0], 1);

    // 2. Operating VFO at 9.880 MHz (VCO 1, 1.7-9.9 MHz BPF -> byte1 = 0x21).
    //    Sweeping across 9.9 MHz switches RX BPF into 9.9-20.9 MHz (0x41),
    //    then state 4 restores 0x21.
    assert.equal(this.cat("FA009880000;", { waitMs: 200 }), "");
    const pre9880 = Uint8Array.from(this.ram(MAIN_RF_SHIFT_REG_LAST, 3));
    assert.equal(pre9880[1], 0x21);

    const seenBpf = triggerAndFinishSweep(this);
    const seenBpfB1 = seenBpf.map(b => b[1]);
    assert.ok(
      seenBpfB1.includes(0x21),
      `expected 1.7-9.9 BPF (0x21) in ${JSON.stringify(seenBpfB1)}`,
    );
    assert.ok(
      seenBpfB1.includes(0x41),
      `expected 9.9-20.9 BPF (0x41) in ${JSON.stringify(seenBpfB1)}`,
    );
    assert.deepEqual(this.ram(MAIN_RF_SHIFT_REG_LAST, 3), pre9880);

    // 3. Operating VFO at 32.980 MHz (VCO 2, 20.9-33.0 MHz BPF -> byte0&1=0, byte1=0x82).
    //    Sweeping across 33.0 MHz switches BOTH RX BPF (>33 MHz: byte0 bit 0=1,
    //    byte1 upper nibble=0) AND VCO 3 (byte1 low nibble=4 -> byte1=0x04),
    //    then state 4 restores (0, 0x82).
    assert.equal(this.cat("FA032980000;", { waitMs: 200 }), "");
    const pre32980 = Uint8Array.from(this.ram(MAIN_RF_SHIFT_REG_LAST, 3));
    assert.equal(pre32980[0] & 0x01, 0);
    assert.equal(pre32980[1], 0x82);

    const seen33 = triggerAndFinishSweep(this);
    assert.ok(
      seen33.some(b => (b[0] & 0x01) === 1 && b[1] === 0x04),
      `expected >33 MHz BPF+VCO3 (byte0&1=1, byte1=0x04) in ${JSON.stringify(seen33.map(b => [...b]))}`,
    );
    assert.deepEqual(this.ram(MAIN_RF_SHIFT_REG_LAST, 3), pre32980);
    this.assertWdtHealthy();
  }

  test_port_a_latch6_hardware_bus_shifts_updated_bits_during_sweep(): void {
    // Run a fresh observed RadioSim from cold boot watching Port A (0xffff59)
    // to prove real 24-bit frames are shifted and latched on Port A latch 6
    // across both 13.9 MHz (VCO) and 9.9 MHz (RX BPF) boundaries.
    const [mainImg, panelImg] = ScopeBandSwitchAcceptance.stackImages(this.session);
    const sim = new this.session.radiosim.RadioSim(mainImg, panelImg);
    try {
      sim.enableObserver!(
        [
          {
            board: OBS_BOARD_MAIN,
            flags: OBS_WATCH_WRITE | OBS_WATCH_DEST,
            lo: MAIN_IO_PADR,
            hi: MAIN_IO_PADR + 1,
          },
        ],
        { maxEvents: 262144 },
      );
      sim.bootToOperating();
      sim.stepMs(200);

      // Tune to 13.880 MHz USB, record pre-sweep RF shift-register bytes,
      // then open Band Scope and drain the initial entry sweep until idle.
      assert.equal(sim.cat("FA013880000;MD02;", { waitMs: 200 }), "");
      const preVcoRaw = sim.readMainRamBytes(MAIN_RF_SHIFT_REG_LAST, 3);
      const preVco: RfFrame = [preVcoRaw[0], preVcoRaw[1], preVcoRaw[2]];
      assert.equal(preVco[1], 0x41);
      keyTapSim(sim, "B");
      for (let i = 0; i < 250; i++) {
        sim.stepMs(10);
        sim.drainObserverEvents!();
        if (
          (sim.readMainRam(MAIN_TUNER_ACTIVE_FLAGS) & 0x02) !== 0 &&
          sim.readMainRam(MAIN_SCOPE_SWEEP_STATE) === 0
        ) {
          sim.stepMs(60);
          sim.drainObserverEvents!();
          break;
        }
      }
      assert.notEqual(sim.readMainRam(MAIN_TUNER_ACTIVE_FLAGS) & 0x02, 0);
      assert.deepEqual([...sim.readMainRamBytes(MAIN_RF_SHIFT_REG_LAST, 3)], [...preVco]);

      // Trigger sweep across 13.9 MHz and collect every Port A latch-6 frame.
      keyTapSim(sim, "A");
      const vcoEvents: ObsEvent[] = [];
      let started = false;
      for (let i = 0; i < 250; i++) {
        sim.stepMs(10);
        vcoEvents.push(...sim.drainObserverEvents!());
        const st = sim.readMainRam(MAIN_SCOPE_SWEEP_STATE);
        if (st !== 0) {
          started = true;
        } else if (started) {
          sim.stepMs(60);
          vcoEvents.push(...sim.drainObserverEvents!());
          break;
        }
      }
      assert.equal(started, true);
      assert.equal(sim.observerStatus!().overflow, false);
      const vcoFrames = decodePortALatch6Frames(vcoEvents);
      assert.ok(
        hasFrame(vcoFrames, [preVco[0], 0x42, preVco[2]]),
        `expected Port A latch-6 VCO2 frame during sweep, got ${JSON.stringify(vcoFrames)}`,
      );
      assert.deepEqual(
        vcoFrames[vcoFrames.length - 1],
        preVco,
        `expected final Port A latch-6 frame to restore VFO ${JSON.stringify(preVco)}, got ${JSON.stringify(vcoFrames)}`,
      );

      // Now tune to 9.880 MHz and verify Port A latch-6 RX BPF switch across 9.9 MHz.
      assert.equal(sim.cat("FA009880000;", { waitMs: 200 }), "");
      const preBpfRaw = sim.readMainRamBytes(MAIN_RF_SHIFT_REG_LAST, 3);
      const preBpf: RfFrame = [preBpfRaw[0], preBpfRaw[1], preBpfRaw[2]];
      assert.equal(preBpf[1], 0x21);
      sim.drainObserverEvents!();

      keyTapSim(sim, "A");
      const bpfEvents: ObsEvent[] = [];
      started = false;
      for (let i = 0; i < 250; i++) {
        sim.stepMs(10);
        bpfEvents.push(...sim.drainObserverEvents!());
        const st = sim.readMainRam(MAIN_SCOPE_SWEEP_STATE);
        if (st !== 0) {
          started = true;
        } else if (started) {
          sim.stepMs(60);
          bpfEvents.push(...sim.drainObserverEvents!());
          break;
        }
      }
      assert.equal(started, true);
      assert.equal(sim.observerStatus!().overflow, false);
      const bpfFrames = decodePortALatch6Frames(bpfEvents);
      assert.ok(
        hasFrame(bpfFrames, [preBpf[0], 0x41, preBpf[2]]),
        `expected Port A latch-6 9.9-20.9 MHz BPF frame during sweep, got ${JSON.stringify(bpfFrames)}`,
      );
      assert.deepEqual(
        bpfFrames[bpfFrames.length - 1],
        preBpf,
        `expected final Port A latch-6 frame to restore VFO ${JSON.stringify(preBpf)}, got ${JSON.stringify(bpfFrames)}`,
      );
    } finally {
      sim.close();
    }
  }
}

/** Coexistence of scope-band-switch with the full Recommended stack (including scope-auto-level). */
export class ScopeBandSwitchRecommendedStackAcceptance extends RecommendedLayeredTestCase {
  static override readonly extraPatches = ["scope-band-switch"] as const;

  test_stacks_cleanly_with_recommended_pack(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("FA013880000;MD02;", { waitMs: 200 }), "");
    const pre = Uint8Array.from(this.ram(MAIN_RF_SHIFT_REG_LAST, 3));
    assert.equal(pre[1], 0x41);

    // In RecommendedLayeredTestCase, softkey-pages puts SCP on Page 2 [B].
    this.chord("F", "CLAR");
    enterScope(this);
    const seen = triggerAndFinishSweep(this);
    assert.ok(seen.map(b => b[1]).includes(0x42));
    assert.deepEqual(this.ram(MAIN_RF_SHIFT_REG_LAST, 3), pre);
    this.assertWdtHealthy();
  }
}

// Keep unused stock symbol documented alongside neighbors.
void MAIN_SYNTH_RX_BAND_INDEX;
