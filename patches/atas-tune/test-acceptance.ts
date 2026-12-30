/** Real-firmware dual-MCU acceptance tests for patches/atas-tune. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_ATAS_ACTIVE_FLAGS = 0xff2054;
const MAIN_ATAS_SEQ_STATE = 0xff8b7f;
const MAIN_ATAS_PERSISTED_FLAGS = 0xff8cfd;
const MAIN_AT_TARGET_IDX = 0xff9038;
const MAIN_AT_FINE_PHASE = 0xff903a;
const MAIN_AT_STEP_COUNT = 0xff903d;
const MAIN_AT_REV_FLAGS = 0xff903e;
const FRAM_AT_CONFIG = 0x5b60;

const PRESET_1_3 = 0;
const PRESET_1_5 = 1;
const PRESET_1_8 = 2;
const PRESET_2_0 = 3;
const PRESET_MIN_DIP = 4;

function u32be(value: number): Uint8Array {
  return new Uint8Array([
    (value >>> 24) & 0xff,
    (value >>> 16) & 0xff,
    (value >>> 8) & 0xff,
    value & 0xff,
  ]);
}

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

export class AtasTuneAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["menu-bus", "atas-tune"] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  #runAtasTune(options: { maxMs?: number; ocAtMs?: number } = {}): readonly [boolean, number] {
    const maxMs = options.maxMs ?? 75000;
    const ocAtMs = options.ocAtMs ?? 0;
    // Trigger TNR bound on soft key [A] and step until ATAS completes or times out.
    this.tap("A", { settleMs: 50 });
    for (let ms = 0; ms < maxMs; ms += 50) {
      if (ocAtMs !== 0 && ms === ocAtMs) {
        this.sim.setAtas({
          attached: true,
          posUm: -1,
          minSwr10: 12,
          coastMs: 45,
          overcurrent: true,
        });
      }
      this.sim.stepMs(50);
      const seq = this.#u8(MAIN_ATAS_SEQ_STATE);
      const flags = this.#u8(MAIN_ATAS_ACTIVE_FLAGS);
      if (ms >= 400 && seq === 0 && (flags & 0x20) === 0) {
        return [true, ms + 50];
      }
    }
    return [false, maxMs];
  }

  test_only_current_settled_match_commits_and_preserves_bit6(): void {
    // Seed a prior valid 40 m tune so the virtual motor skips homing.
    this.tap("F");
    this.longHold("A");
    this.cat("EX16152;");
    const image = Uint8Array.from(this.sim.framBytes());
    const previous = u32be(7100000);
    image[0x17d] = 0x40;
    image.set(previous, 0x17e);
    image.set([0xa8, PRESET_MIN_DIP], FRAM_AT_CONFIG);
    this.sim.loadFram(image);
    this.powerCycle();
    this.sim.setAtas({ attached: true, posUm: 469000, minSwr10: 12, coastMs: 45 });
    this.cat("FA007150000;", { waitMs: 150 });
    const ready = this.sim.snapshot();

    // Controlled reverse ADC inputs after coarse capture:
    // - null drops forward power below the floor (hard RF fault -> clears bit 6).
    // - Non-matching valid-RF outcomes soft-fail: never save freq, preserve bit 6,
    //   and retry enters normal search (seq_state !== 1) instead of 60 s homing!
    const cases: readonly (readonly [
      string,
      number,
      readonly (number | null)[],
      boolean,
      boolean,
    ])[] = [
      ["missed reverse step", PRESET_MIN_DIP, [7, 23, 28], false, false],
      ["backlash recovered", PRESET_MIN_DIP, [7, 23, 23, 7], true, false],
      [
        "reverse exhausted",
        PRESET_MIN_DIP,
        [7, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23],
        false,
        false,
      ],
      ["nudge missed dip", PRESET_MIN_DIP, [7, 23, 20, 23, 18], false, false],
      ["nudge lost power", PRESET_MIN_DIP, [7, 23, 20, 23, null], false, true],
      ["nudge recovered", PRESET_MIN_DIP, [7, 23, 20, 23, 7], true, false],
      ["above selected target", PRESET_1_5, [16, 23, 16, 20, 16], false, false],
      ["target reached", PRESET_1_5, [7], true, false],
    ];
    for (const [name, preset, samples, success, hardFault] of cases) {
      this.sim.restore(ready);
      if (preset !== PRESET_MIN_DIP) {
        assert.equal(this.cat(`EX1901${preset};`), "", name);
      }
      assert.equal(this.#u8(MAIN_AT_TARGET_IDX), preset, name);
      this.tap("A", { settleMs: 0 });
      this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 6, { pollMs: 5 });
      this.sim.setAtas({ attached: false });
      for (let index = 0; index < samples.length; index++) {
        const rev = samples[index];
        this.sim.setMeters({
          fwdPower: rev === null ? 9 : 128,
          revPower: rev ?? 0,
        });
        this.waitUntil(
          () => {
            const st = this.#u8(MAIN_AT_FINE_PHASE);
            return st === 0 || st === 3;
          },
          { timeoutMs: 120, pollMs: 2 },
        );
        if (name.startsWith("nudge") && index === samples.length - 1) {
          assert.equal(this.#u8(MAIN_AT_FINE_PHASE), 3, `${name}: final settle`);
        }
        this.waitUntil(
          () => {
            const st = this.#u8(MAIN_AT_FINE_PHASE);
            return st === 1 || st === 2 || this.#u8(MAIN_ATAS_SEQ_STATE) === 8;
          },
          { timeoutMs: 150, pollMs: 2 },
        );
        if (index < samples.length - 1) {
          assert.equal(this.#u8(MAIN_ATAS_SEQ_STATE), 6, name);
          this.assertFram(0x17e, previous);
        }
      }
      assert.equal(this.#u8(MAIN_ATAS_SEQ_STATE), 8, name);
      assert.equal(this.#u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x30, 0, name);
      assert.equal(this.#u8(0xff245f), 0x60, `${name}: motor stop voltage`);
      this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 0);
      assert.equal(this.#u8(0xff245f), 0, name);
      assert.equal(this.dsp().txActive, false, name);

      // Bit 6 (tuned-valid) clears ONLY on hard RF faults (low power), NOT on soft-fail!
      // Soft-fail records an unmatchable odd-Hz marker (target ^ 1) so returning to
      // either the previous frequency or target frequency still runs a real tune.
      const expectBit6 = !hardFault;
      assert.equal(Boolean(this.#u8(MAIN_ATAS_PERSISTED_FLAGS) & 0x40), expectBit6, name);
      assert.equal(Boolean(this.fram(0x17d, 1)[0] & 0x40), expectBit6, name);
      const expected = success
        ? u32be(7150000)
        : hardFault
          ? previous
          : u32be(7150000 ^ 1);
      this.assertFram(0x17e, expected);
      this.assertRam(0xff8cfe, expected);
      if (!success) {
        this.tap("A", { settleMs: 100 });
        const retryState = this.#u8(MAIN_ATAS_SEQ_STATE);
        assert.notEqual(retryState, 0, name);
        if (hardFault) {
          assert.equal(retryState, 1, `${name}: hard fault triggers recalibration`);
        } else {
          assert.notEqual(retryState, 1, `${name}: soft-fail must NOT trigger 60 s recalibration`);
        }
      }
    }
  }

  test_jitter_stiction_and_upslope_recovery(): void {
    // Seed a valid 40 m tune so State 0 enters normal search immediately.
    this.tap("F");
    this.longHold("A");
    this.cat("EX16152;");
    const image = Uint8Array.from(this.sim.framBytes());
    image[0x17d] = 0x40;
    image.set(u32be(7100000), 0x17e);
    image.set([0xa8, PRESET_1_5], FRAM_AT_CONFIG);
    this.sim.loadFram(image);
    this.powerCycle();
    this.sim.setAtas({ attached: true, posUm: 469000, minSwr10: 12, coastMs: 45 });
    this.cat("FA007150000;", { waitMs: 150 });

    this.tap("A", { settleMs: 0 });
    this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 6, { pollMs: 5 });
    this.sim.setAtas({ attached: false });

    // Walk down from ~2.7:1 -> ~2.2:1 -> ~1.6:1 with stiction (repeated flat readings)
    // and ±1 LSB 5 W ADC jitter spikes at every level (note MAIN scales raw revPower
    // into tx_rev_power_cal by ~1.85x at 5-10 W). Must never falsely reverse or abort!
    const steps: readonly (readonly [number, number])[] = [
      // ~2.7:1 with 2 stiction repeats + single +1 LSB jitter spike + return
      [60, 15],
      [60, 15],
      [60, 16], // +0.2 jitter spike on > 2.0:1 skirt -> no false reversal
      [60, 15],
      // ~2.2:1 with stiction + single +1 LSB jitter spike + return
      [60, 12],
      [60, 13], // +0.2 jitter spike on > 2.0:1 skirt -> no false reversal
      [60, 12],
      // ~1.6:1 with stiction + single +1 LSB jitter spike + return
      [60, 7],
      [59, 7], // +0.1 jitter spike near dip -> no false reversal
      [60, 7],
      // Land on <= 1.5:1 match
      [60, 4],
    ];
    for (let i = 0; i < steps.length; i++) {
      const [fwd, rev] = steps[i];
      this.sim.setMeters({ fwdPower: fwd, revPower: rev });
      this.waitUntil(() => this.#u8(MAIN_AT_FINE_PHASE) === 0, { timeoutMs: 120, pollMs: 2 });
      this.waitUntil(
        () => this.#u8(MAIN_AT_FINE_PHASE) === 1 || this.#u8(MAIN_ATAS_SEQ_STATE) === 8,
        { timeoutMs: 150, pollMs: 2 },
      );
      if (i < steps.length - 1) {
        assert.equal(this.#u8(MAIN_ATAS_SEQ_STATE), 6, `step ${i} prematurely exited`);
        assert.equal(this.#u8(MAIN_AT_REV_FLAGS) & 1, 0, `step ${i} falsely reversed`);
      }
    }
    assert.equal(this.#u8(MAIN_ATAS_SEQ_STATE), 8);
    this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 0);
    this.assertFram(0x17e, u32be(7150000));
    assert.notEqual(this.fram(0x17d, 1)[0] & 0x40, 0);
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }

  test_40m_20m_dips_recal_avoidance_and_overcurrent(): void {
    this.assertOnOperatingScreen();
    // Bind F-LIST slot 0 (TNR) to soft key [A] so every tune runs from the operating screen
    this.tap("F");
    this.assertInFlist();
    this.longHold("A");
    this.assertOnOperatingScreen();

    this.sim.setAtas({ attached: true, posUm: 250000, minSwr10: 12, coastMs: 45 });
    this.cat("EX16152;FA007100000;", { waitMs: 150 });

    // 1. Select preset 4 (MIN DIP) via CAT EX19014; and cold-start tune 40 m (7.100 MHz).
    assert.equal(this.cat("EX19014;"), "");
    assert.equal(this.#u8(MAIN_AT_TARGET_IDX), PRESET_MIN_DIP);

    const [doneMin] = this.#runAtasTune({ maxMs: 75000 });
    assert.equal(doneMin, true, "40 m MIN DIP cold-start tune timed out");
    const stMin = this.sim.status();
    assert.ok(stMin.atasSwr10 <= 13, `atasSwr10=${stMin.atasSwr10} > 13`);
    this.assertFram(0x17e, u32be(7100000));
    assert.notEqual(this.fram(0x17d, 1)[0] & 0x40, 0);
    assert.ok(
      Math.abs(stMin.atasPosUm - stMin.atasTargetUm) <= 250,
      `|${stMin.atasPosUm} - ${stMin.atasTargetUm}| > 250`,
    );
    this.assertOnOperatingScreen();

    // Snapshot with FRAM validly synced to 7.100 MHz so subsequent QSYs skip 60 s homing!
    const snap40m = this.sim.snapshot();

    // 2. Numeric presets (<=1.3, <=1.5, <=1.8, <=2.0) on 40 m QSY (7.150 MHz)
    for (const [preset, maxSwr] of [
      [PRESET_1_3, 14],
      [PRESET_1_5, 16],
      [PRESET_1_8, 19],
      [PRESET_2_0, 21],
    ] as const) {
      this.sim.restore(snap40m);
      assert.equal(this.cat(`EX1901${preset};`), "");
      assert.equal(this.#u8(MAIN_AT_TARGET_IDX), preset);
      this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 12, coastMs: 45 });
      this.cat("FA007150000;", { waitMs: 150 });
      const [doneQsy, elapsedQsy] = this.#runAtasTune({ maxMs: 10000 });
      assert.equal(doneQsy, true, `40 m preset ${preset} timed out`);
      assert.ok(elapsedQsy < 7000, `preset ${preset} elapsed=${elapsedQsy} >= 7000`);
      assert.ok(
        this.sim.status().atasSwr10 <= maxSwr,
        `preset ${preset} swr=${this.sim.status().atasSwr10} > ${maxSwr}`,
      );
      this.assertFram(0x17e, u32be(7150000));
      assert.notEqual(this.fram(0x17d, 1)[0] & 0x40, 0);
    }

    // 3. Marginal ground plane (min_swr=2.2:1) on 40 m in MIN DIP -> locks cleanly <= 2.3:1
    this.sim.restore(snap40m);
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 22, coastMs: 45 });
    this.cat("FA007150000;", { waitMs: 150 });
    const [doneMarg, elapsedMarg] = this.#runAtasTune({ maxMs: 10000 });
    assert.equal(doneMarg, true, "40 m 2.2:1 marginal-ground tune ran away");
    assert.ok(elapsedMarg < 7000, `elapsed=${elapsedMarg} >= 7000`);
    const stMarg = this.sim.status();
    assert.ok(stMarg.atasSwr10 <= 23, `atasSwr10=${stMarg.atasSwr10} > 23`);
    assert.ok(stMarg.atasPosUm < 495000, `atasPosUm=${stMarg.atasPosUm} >= 495000`);
    this.assertFram(0x17e, u32be(7150000));
    assert.notEqual(this.fram(0x17d, 1)[0] & 0x40, 0);

    // 4. Back-to-back band changes (40 m -> 20 m -> unachievable 40 m <=1.3 on 1.7:1 -> 20 m):
    //    Unachievable tight target must preserve bit 6 (0x40) so subsequent 20 m tune
    //    completes quickly without a forced 60-second retract recalibration!
    this.sim.restore(snap40m);
    assert.equal(this.cat(`EX1901${PRESET_1_5};`), "");
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 12, coastMs: 45 });
    this.cat("FA014200000;", { waitMs: 150 }); // 40 m -> 20 m
    const [done20m, elapsed20m] = this.#runAtasTune({ maxMs: 25000 });
    assert.equal(done20m, true, "20 m <= 1.5:1 band-change tune timed out");
    assert.ok(elapsed20m < 20000, `20 m tune took ${elapsed20m} ms (unexpected recal?)`);
    assert.ok(this.sim.status().atasSwr10 <= 16);
    this.assertFram(0x17e, u32be(14200000));
    assert.notEqual(this.fram(0x17d, 1)[0] & 0x40, 0);

    // Unachievable <=1.3 on 40 m with a 1.7:1 minimum antenna
    assert.equal(this.cat(`EX1901${PRESET_1_3};`), "");
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 17, coastMs: 45 });
    this.cat("FA007150000;", { waitMs: 150 });
    const [doneTight, elapsedTight] = this.#runAtasTune({ maxMs: 25000 });
    assert.equal(doneTight, true, "40 m unachievable <=1.3 did not exit cleanly");
    assert.ok(elapsedTight < 22000, `tight fail elapsed=${elapsedTight}`);
    // Position marker updated to odd-Hz 7,150,001 so returning to EXACT 14.200 MHz
    // does NOT short-circuit as already tuned, while bit 6 stays valid (0x40)!
    this.assertFram(0x17e, u32be(7150000 ^ 1));
    assert.notEqual(this.#u8(MAIN_ATAS_PERSISTED_FLAGS) & 0x40, 0, "bit 6 wiped on soft-fail");
    assert.notEqual(this.fram(0x17d, 1)[0] & 0x40, 0, "FRAM bit 6 wiped on soft-fail");

    // Subsequent QSY back to EXACT previously tuned 20 m frequency (14.200 MHz!) with <=1.5
    // must ACTUALLY move the whip back to 20 m (not short-circuit!) AND must NOT recalibrate!
    assert.equal(this.cat(`EX1901${PRESET_1_5};`), "");
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 12, coastMs: 45 });
    const posBeforeReturn = this.sim.status().atasPosUm;
    assert.ok(posBeforeReturn > 400000, `whip should be at 40 m, got ${posBeforeReturn}`);
    this.cat("FA014200000;", { waitMs: 150 });
    const [doneBack20, elapsedBack20] = this.#runAtasTune({ maxMs: 25000 });
    assert.equal(doneBack20, true, "exact 20 m return after soft-fail timed out");
    assert.ok(elapsedBack20 < 20000, `20 m tune took ${elapsedBack20} ms (60 s recal triggered!)`);
    const stBack20 = this.sim.status();
    assert.ok(stBack20.atasPosUm < 320000, `whip stayed at 40 m (${stBack20.atasPosUm} um)!`);
    assert.ok(stBack20.atasSwr10 <= 16, `atasSwr10=${stBack20.atasSwr10} > 16`);
    this.assertFram(0x17e, u32be(14200000));

    // 5. Step-budget exhaustion (60 steps, valid RF) soft-fails preserving bit 6;
    //    PA dropout (fwd=9) hard-aborts clearing bit 6.
    this.sim.restore(snap40m);
    assert.equal(this.cat(`EX1901${PRESET_1_5};`), "");
    this.cat("FA007150000;", { waitMs: 150 });
    this.tap("A", { settleMs: 0 });
    this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 6, { pollMs: 5 });
    this.sim.setAtas({ attached: false });
    const captured = this.sim.snapshot();
    const previous = Uint8Array.from(this.fram(0x017e, 4));
    for (const [fwd, rev, expectBit6] of [
      [128, 64, true],
      [9, 0, false],
    ] as const) {
      this.sim.restore(captured);
      this.sim.setMeters({ fwdPower: fwd, revPower: rev });
      if (rev !== 0) {
        this.waitUntil(() => this.#u8(MAIN_AT_STEP_COUNT) === 60, { timeoutMs: 12000, pollMs: 5 });
      }
      this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 8);
      this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 0);
      const expectedFreq = expectBit6 ? u32be(7150000 ^ 1) : previous;
      assert.deepEqual(this.fram(0x017e, 4), expectedFreq, `fwd=${fwd}`);
      assert.deepEqual(this.ram(0xff8cfe, 4), expectedFreq, `fwd=${fwd}`);
      assert.equal(Boolean(this.#u8(MAIN_ATAS_PERSISTED_FLAGS) & 0x40), expectBit6, `fwd=${fwd}`);
      assert.equal(this.dsp().txActive, false, `fwd=${fwd}`);
      this.tap("A");
      this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) !== 0);
      if (expectBit6) {
        assert.notEqual(this.#u8(MAIN_ATAS_SEQ_STATE), 1, `fwd=${fwd} triggered recal`);
      } else {
        assert.equal(this.#u8(MAIN_ATAS_SEQ_STATE), 1, `fwd=${fwd} skipped recal`);
      }
    }

    // 6. Stock overcurrent safety (IO_PORTA bit 7) aborts cleanly mid-tune!
    this.sim.restore(snap40m);
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 12, coastMs: 45 });
    this.cat("FA007200000;", { waitMs: 150 });
    const [doneOc, elapsedOc] = this.#runAtasTune({ maxMs: 5000, ocAtMs: 200 });
    assert.equal(doneOc, true, "ATAS overcurrent abort did not finish");
    assert.ok(elapsedOc < 2500, `elapsedOc=${elapsedOc} >= 2500`);
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.#u8(MAIN_ATAS_PERSISTED_FLAGS) & 0x40, 0);
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }

  test_menu_1901_and_cat_ex1901_persist_and_migrate(): void {
    // Cold boot default: 1 (<=1.5)
    assert.equal(this.cat("EX1901;"), "EX19011;");
    assert.equal(this.cat("EX19015;"), "?;");

    // Legacy 0xA7 FRAM migration across reboot:
    // old 3 (MIN DIP) -> 4, old 4 (<=1.3) -> 0, old 0 (<=1.5) -> 1
    for (const [oldIdx, expectedIdx] of [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
      [4, 0],
    ] as const) {
      const legacyFram = Uint8Array.from(this.sim.framBytes());
      legacyFram.set([0xa7, oldIdx], FRAM_AT_CONFIG);
      this.sim.loadFram(legacyFram);
      this.powerCycle();
      assert.equal(this.cat("EX1901;"), `EX1901${expectedIdx};`, `legacy ${oldIdx}`);
      assert.equal(this.#u8(MAIN_AT_TARGET_IDX), expectedIdx, `legacy ${oldIdx}`);
    }

    // Write 0 (<=1.3) over CAT -> persists immediately with 0xA8 magic
    assert.equal(this.cat("EX19010;"), "");
    assert.equal(this.cat("EX1901;"), "EX19010;");
    assert.equal(this.#u8(MAIN_AT_TARGET_IDX), 0);
    assert.deepEqual(this.fram(FRAM_AT_CONFIG, 2), new Uint8Array([0xa8, 0]));
    this.powerCycle();
    assert.equal(this.cat("EX1901;"), "EX19010;");

    // Open Menu 19-01, verify rendered row (<=1.3), reset to default 1 (<=1.5) via CLAR, commit
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e; // 18-03
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: 1250 });
    this.turnMulti(1); // 19-01
    const row = this.ram(0xff8cd7, 1)[0];
    const raw = this.panelRam(0xff2a8c + row * 50, 50);
    assert.deepEqual(raw.subarray(0, 5), asciiBytes("19-01"));
    assert.deepEqual(raw.subarray(5, 15), asciiBytes("MODS      "));
    assert.deepEqual(raw.subarray(15, 30), asciiBytes("ATAS TARGET    "));
    assert.deepEqual(raw.subarray(35, 45), asciiBytes("<=1.3     "));
    this.tap("MULTI");
    this.tap("CLAR"); // reset to default 1 (<=1.5)
    assert.deepEqual(this.panelRam(0xff2a8c + row * 50 + 35, 10), asciiBytes("<=1.5     "));
    this.tap("MULTI"); // commit
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();
    assert.equal(this.cat("EX1901;"), "EX19011;");
    assert.deepEqual(this.fram(FRAM_AT_CONFIG, 2), new Uint8Array([0xa8, 1]));
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }
}
