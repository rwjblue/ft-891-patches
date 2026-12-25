/** Real-firmware dual-MCU acceptance tests for patches/atas-tune. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_ATAS_ACTIVE_FLAGS = 0xff2054;
const MAIN_ATAS_SEQ_STATE = 0xff8b7f;
const MAIN_AT_TARGET_IDX = 0xff9038;
const FRAM_AT_CONFIG = 0x5b60;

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

  test_only_current_settled_match_commits(): void {
    // Seed a prior valid 40 m tune so the virtual motor skips homing.
    this.tap("F");
    this.longHold("A");
    this.cat("EX16152;");
    const image = Uint8Array.from(this.sim.framBytes());
    const previous = u32be(7100000);
    image[0x17d] = 0x40;
    image.set(previous, 0x17e);
    image.set([0xa7, 3], FRAM_AT_CONFIG);
    this.sim.loadFram(image);
    this.powerCycle();
    this.sim.setAtas({ attached: true, posUm: 469000, minSwr10: 12, coastMs: 45 });
    this.cat("FA007150000;", { waitMs: 150 });
    const ready = this.sim.snapshot();

    // Model missed steps and backlash with controlled reverse ADC inputs
    // after coarse capture. null drops forward power below the floor.
    const cases: readonly (readonly [string, number, readonly (number | null)[], boolean])[] = [
      ["missed reverse step", 3, [7, 23, 28], false],
      ["backlash recovered", 3, [7, 23, 23, 7], true],
      ["reverse exhausted", 3, [7, 23, 23, 23, 23, 23, 23, 23, 23], false],
      ["nudge missed dip", 3, [7, 23, 20, 23, 16], false],
      ["nudge lost power", 3, [7, 23, 20, 23, null], false],
      ["nudge recovered", 3, [7, 23, 20, 23, 7], true],
      ["MIN above ceiling", 3, [28, 30, 28], false],
      ["above selected target", 0, [16, 23, 16], false],
      ["target reached", 0, [7], true],
    ];
    for (const [name, preset, samples, success] of cases) {
      this.sim.restore(ready);
      if (preset === 0) {
        assert.equal(this.cat("EX19010;"), "", name);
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
            const st = this.#u8(0xff903a);
            return st === 0 || st === 3;
          },
          { timeoutMs: 50, pollMs: 2 },
        );
        if (name.startsWith("nudge") && index === samples.length - 1) {
          assert.equal(this.#u8(0xff903a), 3, `${name}: final settle`);
        }
        this.waitUntil(
          () => {
            const st = this.#u8(0xff903a);
            return st === 1 || st === 2 || this.#u8(MAIN_ATAS_SEQ_STATE) === 8;
          },
          { timeoutMs: 100, pollMs: 2 },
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
      assert.equal(Boolean(this.#u8(0xff8cfd) & 0x40), success, name);
      assert.equal(Boolean(this.fram(0x17d, 1)[0] & 0x40), success, name);
      const expected = success ? u32be(7150000) : previous;
      this.assertFram(0x17e, expected);
      this.assertRam(0xff8cfe, expected);
      if (!success) {
        this.tap("A", { settleMs: 100 });
        assert.notEqual(this.#u8(MAIN_ATAS_SEQ_STATE), 0, name);
      }
    }
  }

  test_40m_soft_landing_marginal_ground_and_overcurrent(): void {
    this.assertOnOperatingScreen();
    // Bind F-LIST slot 0 (TNR) to soft key [A] so every tune runs from the operating screen
    this.tap("F");
    this.assertInFlist();
    this.longHold("A");
    this.assertOnOperatingScreen();

    this.sim.setAtas({ attached: true, posUm: 250000, minSwr10: 12, coastMs: 45 });
    this.cat("EX16152;FA007100000;", { waitMs: 150 });

    // 1. Select preset 3 (MIN DIP) via CAT EX19013; and cold-start tune 40 m (7.100 MHz).
    //    Stock MAIN overshoots to 3.1:1; patched must lock near dead-center (<= 1.3:1)!
    assert.equal(this.cat("EX19013;"), "");
    assert.equal(this.#u8(MAIN_AT_TARGET_IDX), 3);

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

    // Snapshot with FRAM validly synced to 7.100 MHz so subsequent 40 m QSYs skip 60 s homing!
    const snap40m = this.sim.snapshot();

    // 2. Default <= 1.5:1 preset on 40 m QSY (7.150 MHz, 45 ms coast) -> stops <= 1.6:1
    this.sim.restore(snap40m);
    assert.equal(this.cat("EX19010;"), "");
    assert.equal(this.#u8(MAIN_AT_TARGET_IDX), 0);
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 12, coastMs: 45 });
    this.cat("FA007150000;", { waitMs: 150 });
    const [doneQsy, elapsedQsy] = this.#runAtasTune({ maxMs: 10000 });
    assert.equal(doneQsy, true, "40 m <= 1.5:1 tune timed out");
    assert.ok(elapsedQsy < 6000, `elapsed=${elapsedQsy} >= 6000`);
    assert.ok(this.sim.status().atasSwr10 <= 16);
    this.assertFram(0x17e, u32be(7150000));
    assert.notEqual(this.fram(0x17d, 1)[0] & 0x40, 0);

    // 3. Marginal ground plane (min_swr=2.2:1, above stock < 2.1:1 capture!).
    //    Stock blows into the 500 mm end-stop; patched must capture & lock cleanly at <= 2.3:1!
    this.sim.restore(snap40m);
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 22, coastMs: 45 });
    this.cat("FA007150000;", { waitMs: 150 });
    const [doneMarg, elapsedMarg] = this.#runAtasTune({ maxMs: 10000 });
    assert.equal(doneMarg, true, "40 m 2.2:1 marginal-ground tune ran away");
    assert.ok(elapsedMarg < 6000, `elapsed=${elapsedMarg} >= 6000`);
    const stMarg = this.sim.status();
    assert.ok(stMarg.atasSwr10 <= 23, `atasSwr10=${stMarg.atasSwr10} > 23`);
    assert.ok(stMarg.atasPosUm < 495000, `atasPosUm=${stMarg.atasPosUm} >= 495000`);
    this.assertFram(0x17e, u32be(7150000));
    assert.notEqual(this.fram(0x17d, 1)[0] & 0x40, 0);

    // Freeze meter inputs after coarse capture to force a flat mismatch or PA dropout.
    this.sim.restore(snap40m);
    assert.equal(this.cat("EX19010;"), "");
    this.cat("FA007150000;", { waitMs: 150 });
    this.tap("A", { settleMs: 0 });
    this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 6, { pollMs: 5 });
    this.sim.setAtas({ attached: false });
    const captured = this.sim.snapshot();
    const previous = Uint8Array.from(this.fram(0x017e, 4));
    const faultInputs: readonly (readonly [number, number])[] = [
      [128, 64],
      [9, 0],
    ];
    for (const [fwd, rev] of faultInputs) {
      this.sim.restore(captured);
      this.sim.setMeters({ fwdPower: fwd, revPower: rev });
      if (rev !== 0) {
        this.waitUntil(() => this.#u8(0xff903d) === 40, { pollMs: 5 });
      }
      this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 8);
      this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) === 0);
      assert.deepEqual(this.fram(0x017e, 4), previous, `fwd=${fwd}`);
      assert.deepEqual(this.ram(0xff8cfe, 4), previous, `fwd=${fwd}`);
      assert.equal(this.dsp().txActive, false, `fwd=${fwd}`);
      this.tap("A");
      this.waitUntil(() => this.#u8(MAIN_ATAS_SEQ_STATE) !== 0);
    }

    // 4. Stock overcurrent safety (IO_PORTA bit 7) aborts cleanly mid-tune!
    this.sim.restore(snap40m);
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 12, coastMs: 45 });
    this.cat("FA007200000;", { waitMs: 150 });
    const [doneOc, elapsedOc] = this.#runAtasTune({ maxMs: 5000, ocAtMs: 200 });
    assert.equal(doneOc, true, "ATAS overcurrent abort did not finish");
    assert.ok(elapsedOc < 2500, `elapsedOc=${elapsedOc} >= 2500`);
    assert.equal(this.dsp().txActive, false);
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }

  test_menu_1901_and_cat_ex1901_persist(): void {
    // Cold boot default: 0 (<=1.5)
    assert.equal(this.cat("EX1901;"), "EX19010;");
    assert.equal(this.cat("EX19015;"), "?;");

    // Write 4 (<=1.3) over CAT -> persists immediately & updates live RAM
    assert.equal(this.cat("EX19014;"), "");
    assert.equal(this.cat("EX1901;"), "EX19014;");
    assert.equal(this.#u8(MAIN_AT_TARGET_IDX), 4);
    assert.deepEqual(this.fram(FRAM_AT_CONFIG, 2), new Uint8Array([0xa7, 4]));
    this.powerCycle();
    assert.equal(this.cat("EX1901;"), "EX19014;");

    // Open Menu 19-01, verify rendered row, reset to default 0 via CLAR, commit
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
    this.tap("CLAR"); // reset to default 0 (<=1.5)
    assert.deepEqual(this.panelRam(0xff2a8c + row * 50 + 35, 10), asciiBytes("<=1.5     "));
    this.tap("MULTI"); // commit
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();
    assert.equal(this.cat("EX1901;"), "EX19010;");
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }
}
