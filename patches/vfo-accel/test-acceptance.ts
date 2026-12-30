/** Dual-MCU RadioSim acceptance tests for FT-891 Progressive Main VFO Dial Acceleration (vfo-accel). */

import assert from "node:assert/strict";
import { MAIN_PANEL_POPUP_FLAGS, RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

const MAIN_VFO_A_FREQ_HZ = 0xff2114;
const MAIN_VFO_B_FREQ_HZ = 0xff216e;
const MAIN_ACTIVE_VFO_FREQ_HZ = 0xff20ba;
const MAIN_DIAL_COUNTER = 0xff23c4;
const MAIN_TICK_PREV_ISR = 0xff23c5;
const MAIN_PANEL_ENC1_RAW = 0xff241f;
const MAIN_PANEL_SCREEN_STAGE_BUF = 0xff254a;
const MAIN_MENU_CURSOR_ROW = 0xff8cd7;
const MAIN_MODE_SELECT_CURSOR = 0xff8cf8;
const MAIN_BAND_SELECT_CURSOR = 0xff8cf9;
const MAIN_FP_ACTIVE = 0xff9050;
const MAIN_MODE_SELECT_PHASE = 0xff908f;
const MAIN_TUNER_ACTIVE_FLAGS = 0xff202b;
const MAIN_VFO_MEMORY_MODE_FLAGS = 0xff8cd0;
const MAIN_VA_STATE = 0xff9620;

const BAND_PICKER_FLAG = 0x40;
const MODE_PICKER_FLAG = 0x20;

const FRAM_VFO_ACCEL = 0x5ec0;

function readU32BE(bytes: Uint8Array): number {
  return ((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) >>> 0;
}

function decodeAsciiReplace(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out;
}

/**
 * Deliver one exact physical main-dial encoder report into panel_enc1_raw
 * (0xff241f) by poking the raw counter byte as PANEL 0xE1 frames do, then
 * advancing MAIN for `waitMs` milliseconds.
 */
function deliverEncoderReport(tc: RadioTestCase, delta: number, waitMs: number): void {
  const cur = tc.ram(MAIN_PANEL_ENC1_RAW, 1)[0];
  const next = (cur + delta) & 0xff;
  tc.pokeMainRam(MAIN_PANEL_ENC1_RAW, Uint8Array.from([next]));
  tc.advance(waitMs);
}

/** Return [tier, dir, hi2, hi4] from va_state + 7..10. */
function vaHistory(tc: RadioTestCase): number[] {
  return Array.from(tc.ram(MAIN_VA_STATE + 7, 4));
}

/** Spin fast into 4x tier (three +10 reports 20 ms apart = 500 counts/s >= 360). */
function spinToFastTier(tc: RadioTestCase): void {
  for (let i = 0; i < 3; i++) {
    deliverEncoderReport(tc, 10, 20);
  }
  assert.equal(tc.ram(MAIN_VA_STATE + 7, 1)[0], 2, "expected 4x tier (tier=2)");
}

export class VfoAccelAcceptance extends RadioTestCase {
  static override readonly patches = ["menu-bus", "vfo-accel"] as const;

  #vfoAHertz(): number {
    return readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4));
  }

  #vfoBHertz(): number {
    return readU32BE(this.ram(MAIN_VFO_B_FREQ_HZ, 4));
  }

  #activeHz(): number {
    return readU32BE(this.ram(MAIN_ACTIVE_VFO_FREQ_HZ, 4));
  }

  #menuRowAndDefault(row: number): readonly [string, string, boolean] {
    const stage = this.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385);
    assert.equal(stage[0], 0x40, `expected 0x40 menu frame, got 0x${stage[0].toString(16)}`);
    const defaultMask = stage[1 + 182 + 1];
    const base = 1 + 182 + 2 + row * 50;
    const label = decodeAsciiReplace(stage.subarray(base, base + 35));
    const value = decodeAsciiReplace(stage.subarray(base + 35, base + 50));
    return [label, value, Boolean(defaultMask & (1 << row))];
  }

  #openMenu1915(): void {
    this.longHold("F", { holdMs: 1300, settleMs: 300 });
    assert.equal(this.menuState().open, true, this.formatScreenDebug());
    const target = 159; // single registered menu-bus slot sits at live index 159
    for (let i = 0; i < 16; i++) {
      const delta = target - this.menuState().index;
      if (delta === 0) break;
      this.turnMulti(delta, { stepMs: 25, settleMs: 180 });
    }
    this.advance(160);
    const row = this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
    const [label] = this.#menuRowAndDefault(row);
    assert.ok(label.includes("19-15") && label.includes("VFO ACCEL"), `unexpected row: ${JSON.stringify(label)}`);
  }

  test_menu_19_15_cat_clar_reset_persistence_and_corrupt_fallback(): void {
    // Default OFF on fresh boot.
    this.assertCat("EX1915;", "EX19150;");

    // Open Menu 19-15, verify OFF with default dot, toggle to ON, CLAR resets to OFF, commit ON.
    this.#openMenu1915();
    const row = this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
    let [, val, isDef] = this.#menuRowAndDefault(row);
    assert.equal(val.trim(), "OFF");
    assert.equal(isDef, true);

    this.tap("MULTI", { settleMs: 160 }); // enter edit
    this.turnMulti(1, { stepMs: 40, settleMs: 160 }); // OFF -> ON
    [, val, isDef] = this.#menuRowAndDefault(row);
    assert.equal(val.trim(), "ON");
    assert.equal(isDef, false);

    this.tap("CLAR", { settleMs: 160 }); // reset to default OFF
    [, val, isDef] = this.#menuRowAndDefault(row);
    assert.equal(val.trim(), "OFF");
    assert.equal(isDef, true);

    this.turnMulti(1, { stepMs: 40, settleMs: 160 }); // ON
    this.tap("MULTI", { settleMs: 180 }); // commit ON
    this.longHold("F", { holdMs: 1300, settleMs: 300 });
    this.assertOnOperatingScreen();

    this.assertCat("EX1915;", "EX19151;");
    assert.deepEqual(Array.from(this.fram(FRAM_VFO_ACCEL, 4)), [0x56, 0x01, 0x01, 0xfe]);

    // Power-cycle persistence.
    this.powerCycle();
    this.assertCat("EX1915;", "EX19151;");

    // Corrupt FRAM record falls back cleanly to OFF.
    const fr = Uint8Array.from(this.sim.framBytes());
    fr[FRAM_VFO_ACCEL] = 0x56;
    fr[FRAM_VFO_ACCEL + 1] = 0x01;
    fr[FRAM_VFO_ACCEL + 2] = 0x01;
    fr[FRAM_VFO_ACCEL + 3] = 0x00; // bad complement
    this.sim.loadFram(fr);
    this.powerCycle();
    this.assertCat("EX1915;", "EX19150;");

    // Invalid CAT value rejected.
    assert.equal(this.cat("EX19152;", { waitMs: 100 }), "?;");
    this.assertCat("EX1915;", "EX19150;");
  }

  test_reference_vectors_directions_off_parity_idle_wrap_reversal_and_cat_interleave(): void {
    // Setup: 20 m USB, 10 Hz step (EX14022), simplex, FAST off, Clarifier off.
    this.cat("MD02;EX14022;FS0;ST0;TS0;CF000;LK0;FA014200000;", { waitMs: 140 });
    assert.equal(this.#vfoAHertz(), 14_200_000);

    // 1. Reference Vector A with OFF: four +5 reports 20 ms apart -> exact +200 Hz.
    this.cat("EX19150;", { waitMs: 100 });
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.equal(this.#vfoAHertz(), 14_200_200, "Vector A OFF must move exactly +200 Hz");

    // 2. Reference Vector A with ON: four +5 reports 20 ms apart -> 5,5,10,10 = +300 Hz.
    this.cat("FA014200000;EX19151;", { waitMs: 120 });
    this.advance(100);
    const seenA: number[] = [];
    for (let i = 0; i < 4; i++) {
      const before = this.#vfoAHertz();
      deliverEncoderReport(this, 5, 20);
      seenA.push((this.#vfoAHertz() - before) / 10);
    }
    assert.deepEqual(seenA, [5, 5, 10, 10], "Vector A ON must produce 5,5,10,10");
    assert.equal(this.#vfoAHertz(), 14_200_300);

    // 3. Reference Vector B downward in CW (MD03, 10 Hz EX14052): four -10 reports 20 ms apart -> 10,10,26,26 (-720 Hz).
    this.cat("MD03;EX14052;FA007030000;", { waitMs: 120 });
    this.advance(100);
    const seenB: number[] = [];
    for (let i = 0; i < 4; i++) {
      const before = this.#vfoAHertz();
      deliverEncoderReport(this, -10, 20);
      seenB.push((before - this.#vfoAHertz()) / 10);
    }
    assert.deepEqual(seenB, [10, 10, 26, 26], "Vector B ON down must produce 10,10,26,26");
    assert.equal(this.#vfoAHertz(), 7_030_000 - 720);

    // 4. Immediate reversal while in 4x drops immediately to 1x (+100 Hz for +10 report).
    const beforeRev = this.#vfoAHertz();
    deliverEncoderReport(this, 10, 20);
    assert.equal(this.#vfoAHertz() - beforeRev, 100, "Reversal must drop immediately to 1x");

    // 5. Slow physical turn (1 count every 30 ms = 33 cnt/s < 160) stays exact 1x.
    this.cat("MD02;EX14022;FA014200000;", { waitMs: 120 });
    this.advance(100);
    for (let i = 0; i < 6; i++) {
      deliverEncoderReport(this, 1, 30);
    }
    assert.equal(this.#vfoAHertz(), 14_200_060, "Slow turn must match stock 1x exactly");

    // 6. Real physical PANEL turnMainDial (fast spin) moves farther ON than OFF in both directions.
    this.cat("EX19150;FA014200000;", { waitMs: 120 });
    this.advance(100);
    this.sim.turnMainDial(32, { stepMs: 8 });
    this.advance(120);
    const offDelta = this.#vfoAHertz() - 14_200_000;
    assert.ok(offDelta > 0, `expected positive OFF delta, got ${offDelta}`);

    this.cat("EX19151;FA014200000;", { waitMs: 120 });
    this.advance(100);
    this.sim.turnMainDial(32, { stepMs: 8 });
    this.advance(120);
    const onDelta = this.#vfoAHertz() - 14_200_000;
    assert.ok(onDelta > offDelta, `expected fast spin ON (${onDelta}) > OFF (${offDelta})`);

    // 7. Long idle across 8-bit timer wrap (main_dial_counter 0xf0 -> 0x40+) resets history cleanly.
    this.cat("FA014200000;", { waitMs: 100 });
    this.advance(100);
    deliverEncoderReport(this, 5, 20);
    deliverEncoderReport(this, 5, 20);
    deliverEncoderReport(this, 5, 20); // now in 2x
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 1, "expected tier 1 (2x)");
    // Force main_dial_counter near wrap (0xf8) and advance 100 ms past wrap.
    this.pokeMainRam(MAIN_DIAL_COUNTER, Uint8Array.from([0xf8]));
    this.pokeMainRam(MAIN_TICK_PREV_ISR, Uint8Array.from([0xf8]));
    this.advance(100);
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0, "idle >=80 ms across timer wrap must reset tier");
    const afterIdleBefore = this.#vfoAHertz();
    deliverEncoderReport(this, 5, 20);
    assert.equal(this.#vfoAHertz() - afterIdleBefore, 50, "first report after idle must be 1x");

    // 8. CAT EU005;ED002; interleaved with fast physical motion stays exact +30 Hz and resets history.
    this.cat("FA014200000;", { waitMs: 100 });
    this.advance(100);
    deliverEncoderReport(this, 5, 20);
    deliverEncoderReport(this, 5, 20);
    deliverEncoderReport(this, 5, 20); // tier = 2x (+200 Hz so far)
    assert.equal(this.#vfoAHertz(), 14_200_200);
    assert.equal(this.cat("EU005;ED002;", { waitMs: 100 }), "");
    assert.equal(this.#vfoAHertz(), 14_200_230, "CAT EU005;ED002; must stay exact +30 Hz");
    // Next physical +5 report must be 1x (+50 Hz) because CAT retune reset history.
    deliverEncoderReport(this, 5, 20);
    assert.equal(this.#vfoAHertz(), 14_200_280, "physical report after CAT retune must restart at 1x");

    // 9. Works on VFO-B too when VFO-B is active RX VFO (simplex, swapped via SV;).
    this.cat("MD02;FB014250000;SV;", { waitMs: 140 });
    this.advance(100);
    const vfoBStart = this.#activeHz();
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.equal(this.#activeHz() - vfoBStart, 300, "VFO-B active simplex SSB must accelerate");
    this.cat("SV;", { waitMs: 120 }); // swap back to VFO-A

    // 10. Lower/upper frequency limits clamp cleanly without wrap or corruption.
    this.cat("MD02;EX14022;FA000030100;", { waitMs: 120 });
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, -10, 20);
    }
    assert.equal(this.#vfoAHertz(), 30_000, "lower band edge 30 kHz must clamp cleanly");
  }

  test_exclusions_and_context_changes_stay_stock(): void {
    this.cat("MD02;EX14022;EX19151;FS0;ST0;TS0;CF000;LK0;FA014200000;", { waitMs: 140 });

    const runFourFastPlus5 = (startHz: number): number => {
      this.cat(`FA${String(startHz).padStart(9, "0")};`, { waitMs: 100 });
      this.advance(100);
      for (let i = 0; i < 4; i++) {
        deliverEncoderReport(this, 5, 20);
      }
      return this.#vfoAHertz() - startHz;
    };

    // Sanity check: eligible SSB -> +300 Hz.
    assert.equal(runFourFastPlus5(14_200_000), 300);

    // [FAST] ON (100 Hz/step in stock 14-02=10Hz): 4*5 = 20 steps = +2000 Hz (never multiplied!).
    this.cat("FS1;", { waitMs: 100 });
    assert.equal(runFourFastPlus5(14_200_000), 2000, "FAST must never be multiplied");
    this.cat("FS0;", { waitMs: 100 });

    // VFO Lock ON: zero movement.
    this.cat("LK1;", { waitMs: 100 });
    assert.equal(runFourFastPlus5(14_200_000), 0, "LOCK must stay locked");
    this.cat("LK0;", { waitMs: 100 });

    // SPLIT ON: unboosted +200 Hz.
    this.cat("AB;ST1;", { waitMs: 120 });
    assert.equal(runFourFastPlus5(14_200_000), 200, "SPLIT must stay unboosted");
    this.cat("ST0;", { waitMs: 100 });

    // TXW ON: unboosted (or stock TXW VFO-B).
    this.cat("AB;ST1;TS1;", { waitMs: 120 });
    const vfoBPre = this.#vfoBHertz();
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.ok(this.#vfoBHertz() - vfoBPre <= 200, "TXW must never boost");
    this.cat("TS0;ST0;", { waitMs: 120 });

    // Clarifier ON (CF010;): unboosted +200 Hz.
    this.cat("CF010;", { waitMs: 100 });
    assert.equal(runFourFastPlus5(14_200_000), 200, "Clarifier active must stay unboosted");
    this.cat("CF000;", { waitMs: 100 });

    // Non-SSB/CW modes: AM (MD05), FM (MD04), RTTY-L (MD06), DATA-U (MD0C).
    this.cat("MD05;EX14030;", { waitMs: 120 }); // AM 10 Hz
    assert.equal(runFourFastPlus5(14_200_000), 200, "AM must stay unboosted");
    this.cat("MD06;EX14052;", { waitMs: 120 }); // RTTY-L 10 Hz
    assert.equal(runFourFastPlus5(14_200_000), 200, "RTTY must stay unboosted");
    this.cat("MD0C;EX14052;", { waitMs: 120 }); // DATA-U 10 Hz
    assert.equal(runFourFastPlus5(14_200_000), 200, "DATA-U must stay unboosted");
    this.cat("MD04;", { waitMs: 120 }); // FM (100 Hz default Menu 14-04 step) -> 20 * 100 = 2000 Hz
    this.cat("FA029000000;", { waitMs: 120 });
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.equal(this.#vfoAHertz() - 29_000_000, 2_000, "FM must stay unboosted");

    // Return to 20 m USB.
    this.cat("MD02;EX14022;FA014200000;", { waitMs: 120 });

    // Memory mode -> turning physical dial enters Memory Tune UNBOOSTED.
    this.cat("AM;", { waitMs: 160 }); // store VFO-A into active memory channel
    this.cat("VM;", { waitMs: 160 }); // enter Memory mode
    assert.notEqual(this.ram(MAIN_VFO_MEMORY_MODE_FLAGS, 1)[0] & 0x7e, 0, "expected Memory mode");
    this.advance(100);
    const memStart = this.#activeHz();
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.equal(this.#activeHz() - memStart, 200, "Memory -> Memory Tune must stay unboosted");
    this.cat("VM;", { waitMs: 160 }); // Memory Tune -> Memory
    this.cat("VM;", { waitMs: 160 }); // Memory -> plain VFO
    assert.equal(this.ram(MAIN_VFO_MEMORY_MODE_FLAGS, 1)[0] & 0x7e, 0, "expected plain VFO");

    // Numbered Menu open: stock can still tune VFO unboosted; acceleration must stay OFF.
    this.cat("FA014200000;", { waitMs: 120 });
    this.longHold("F", { holdMs: 1300, settleMs: 260 });
    assert.equal(this.menuState().open, true);
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.ok(this.#vfoAHertz() - 14_200_000 <= 200, "Menu open must never boost");
    this.longHold("F", { holdMs: 1300, settleMs: 260 });
    this.assertOnOperatingScreen();

    // Scope open: unboosted.
    this.cat("FA014200000;", { waitMs: 120 });
    this.tap("C", { settleMs: 250 }); // default C softkey opens Scope (or check flag)
    if ((this.ram(MAIN_TUNER_ACTIVE_FLAGS, 1)[0] & 0x02) !== 0) {
      this.advance(100);
      for (let i = 0; i < 4; i++) {
        deliverEncoderReport(this, 5, 20);
      }
      assert.equal(this.#vfoAHertz() - 14_200_000, 200, "Scope open must stay unboosted");
      this.tap("C", { settleMs: 250 });
    }

    // TX active: CAT EX1915 write must be rejected/ignored and history cleared.
    this.cat("MD02;FA014200000;", { waitMs: 120 });
    this.ptt(true, { settleMs: 200 });
    this.cat("EX19150;", { waitMs: 100 });
    this.ptt(false, { settleMs: 250 });
    this.assertCat("EX1915;", "EX19151;");

    // Mode change mid-spin resets history immediately.
    this.cat("MD02;EX14022;FA014200000;", { waitMs: 120 });
    this.advance(100);
    deliverEncoderReport(this, 5, 20);
    deliverEncoderReport(this, 5, 20);
    deliverEncoderReport(this, 5, 20); // tier = 2x
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 1);
    this.cat("MD01;", { waitMs: 100 }); // USB -> LSB
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0, "mode change must clear tier");

    this.assertWdtHealthy();
  }

  test_band_select_popup_exclusion_and_history_reset(): void {
    // Prepare 20 m USB (10 Hz) and 40 m LSB (10 Hz) so +2 band steps from 40 m lands on 20 m USB.
    this.cat("BS05;MD02;EX14022;FA014200000;", { waitMs: 120 });
    this.cat("BS03;MD01;EX14022;FS0;ST0;TS0;CF000;LK0;FA007050000;", { waitMs: 120 });
    deliverEncoderReport(this, 1, 20); // clear any prior main_dial_signed_delta on RX
    this.cat("FA007050000;", { waitMs: 100 });
    this.advance(100);
    // Snapshot clean 40 m state so OFF and ON start from the exact same saved band_select_cursor.
    const baseline = this.sim.snapshot();

    // 1. Baseline with VFO ACCEL OFF (EX19150;): 16 fast +10 bursts (160 counts -> +2 stock band steps).
    this.cat("EX19150;", { waitMs: 100 });
    this.tap("BAND");
    assert.notEqual(this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & BAND_PICKER_FLAG, 0, "expected BAND SELECT open (OFF)");
    const offStartCursor = this.ram(MAIN_BAND_SELECT_CURSOR, 1)[0];
    const offCursors: number[] = [];
    for (let i = 0; i < 16; i++) {
      deliverEncoderReport(this, 10, 20);
      offCursors.push(this.ram(MAIN_BAND_SELECT_CURSOR, 1)[0]);
    }
    this.waitUntil(() => this.onOperatingScreen(), {
      timeoutMs: 4000,
      description: "stock BAND SELECT commit (OFF)",
    });
    const offFinalFreq = this.cat("FA;", { waitMs: 100 });
    assert.ok(new Set([offStartCursor, ...offCursors]).size >= 3, "expected >=2 band cursor steps in stock baseline");

    // 2. Same sequence with VFO ACCEL ON (EX19151;) immediately after spinning into 4x tier.
    this.sim.restore(baseline);
    this.cat("EX19151;", { waitMs: 100 });
    this.advance(100);
    spinToFastTier(this);

    this.tap("BAND");
    assert.notEqual(this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & BAND_PICKER_FLAG, 0, "expected BAND SELECT open (ON)");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "opening BAND SELECT must clear tier/dir/hi2/hi4");
    assert.equal(this.ram(MAIN_BAND_SELECT_CURSOR, 1)[0], offStartCursor);

    const onCursors: number[] = [];
    for (let i = 0; i < 16; i++) {
      deliverEncoderReport(this, 10, 20);
      onCursors.push(this.ram(MAIN_BAND_SELECT_CURSOR, 1)[0]);
      assert.deepEqual(vaHistory(this), [0, 0, 0, 0], `BAND SELECT burst ${i} must keep history cleared`);
    }
    assert.deepEqual(onCursors, offCursors, "BAND SELECT cursor steps must match stock 1:1 with VFO ACCEL ON");

    this.waitUntil(() => this.onOperatingScreen(), {
      timeoutMs: 4000,
      description: "stock BAND SELECT commit (ON)",
    });
    assert.equal(this.cat("FA;", { waitMs: 100 }), offFinalFreq, "committed band must match stock 1:1");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "history must remain clear after BAND SELECT commit");

    // First physical VFO turn after committing a new band must start fresh at 1x (+100 Hz for +10 at 10 Hz).
    const postCommitBefore = this.#vfoAHertz();
    deliverEncoderReport(this, 10, 20);
    assert.equal(this.#vfoAHertz() - postCommitBefore, 100, "first VFO turn after BAND SELECT commit must be 1x");
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0, "tier must remain 0 on first post-commit turn");

    // 3. Cancel flow (F key): fast spin -> BAND -> fast bursts -> F cancel -> first VFO turn starts at 1x.
    this.cat("BS05;MD02;EX14022;FA014200000;", { waitMs: 120 });
    this.advance(100);
    spinToFastTier(this);
    const preCancelHz = this.#vfoAHertz();

    this.tap("BAND");
    assert.notEqual(this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & BAND_PICKER_FLAG, 0, "expected BAND SELECT open for cancel");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "opening BAND SELECT must clear history before cancel");
    for (let i = 0; i < 8; i++) {
      deliverEncoderReport(this, 10, 20);
      assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);
    }
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.#vfoAHertz(), preCancelHz, "cancelling BAND SELECT must preserve frequency");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "history must stay clear after BAND SELECT cancel");

    deliverEncoderReport(this, 10, 20);
    assert.equal(this.#vfoAHertz() - preCancelHz, 100, "first VFO turn after BAND SELECT cancel must be 1x");
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0, "tier must remain 0 on first post-cancel turn");

    this.assertWdtHealthy();
  }

  test_mode_select_popup_exclusion_and_history_reset(): void {
    // 1. Baseline with VFO ACCEL OFF (EX19150;): 10 fast +10 bursts (100 counts -> +1 stock mode step SSB -> CW).
    this.cat("BS05;MD02;EX14022;EX14052;EX19150;FS0;ST0;TS0;CF000;LK0;FA014200000;", { waitMs: 120 });
    deliverEncoderReport(this, 1, 20); // clear any prior main_dial_signed_delta on RX
    this.cat("FA014200000;", { waitMs: 100 });
    this.longHold("BAND", { holdMs: 1200, settleMs: 120 });
    assert.notEqual(this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & MODE_PICKER_FLAG, 0, "expected MODE SELECT open (OFF)");
    const offStartCursor = this.ram(MAIN_MODE_SELECT_CURSOR, 1)[0];
    const offCursors: number[] = [];
    for (let i = 0; i < 10; i++) {
      deliverEncoderReport(this, 10, 20);
      offCursors.push(this.ram(MAIN_MODE_SELECT_CURSOR, 1)[0]);
    }
    this.waitUntil(() => this.onOperatingScreen(), {
      timeoutMs: 4000,
      description: "stock MODE SELECT commit (OFF)",
    });
    const offFinalMode = this.cat("MD0;", { waitMs: 100 });
    assert.notEqual(offCursors[offCursors.length - 1], offStartCursor, "expected MODE SELECT cursor to advance");
    assert.equal(offFinalMode, "MD03;", "expected stock +1 mode step from SSB to commit CW");

    // 2. Same sequence with VFO ACCEL ON (EX19151;) immediately after spinning into 4x tier.
    this.cat("BS05;MD02;EX14022;EX14052;EX19151;FA014200000;", { waitMs: 120 });
    this.advance(100);
    spinToFastTier(this);

    this.longHold("BAND", { holdMs: 1200, settleMs: 120 });
    assert.notEqual(this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & MODE_PICKER_FLAG, 0, "expected MODE SELECT open (ON)");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "opening MODE SELECT must clear tier/dir/hi2/hi4");
    assert.equal(this.ram(MAIN_MODE_SELECT_CURSOR, 1)[0], offStartCursor);

    const onCursors: number[] = [];
    for (let i = 0; i < 10; i++) {
      deliverEncoderReport(this, 10, 20);
      onCursors.push(this.ram(MAIN_MODE_SELECT_CURSOR, 1)[0]);
      assert.deepEqual(vaHistory(this), [0, 0, 0, 0], `MODE SELECT burst ${i} must keep history cleared`);
    }
    assert.deepEqual(onCursors, offCursors, "MODE SELECT cursor steps must match stock 1:1 with VFO ACCEL ON");

    this.waitUntil(() => this.onOperatingScreen(), {
      timeoutMs: 4000,
      description: "stock MODE SELECT commit (ON)",
    });
    assert.equal(this.cat("MD0;", { waitMs: 100 }), offFinalMode, "committed mode must match stock 1:1");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "history must remain clear after MODE SELECT commit");

    // First physical VFO turn after committing CW (10 Hz step) must start fresh at 1x (+100 Hz).
    const postCommitBefore = this.#vfoAHertz();
    deliverEncoderReport(this, 10, 20);
    assert.equal(this.#vfoAHertz() - postCommitBefore, 100, "first VFO turn after MODE SELECT commit must be 1x");
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0, "tier must remain 0 on first post-commit turn");

    // 3. Cancel flow (F key): fast spin -> longHold BAND -> fast bursts -> F cancel -> first VFO turn is 1x.
    this.cat("BS05;MD02;EX14022;FA014200000;", { waitMs: 120 });
    this.advance(100);
    spinToFastTier(this);
    const preCancelHz = this.#vfoAHertz();

    this.longHold("BAND", { holdMs: 1200, settleMs: 120 });
    assert.notEqual(this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & MODE_PICKER_FLAG, 0, "expected MODE SELECT open for cancel");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "opening MODE SELECT must clear history before cancel");
    for (let i = 0; i < 8; i++) {
      deliverEncoderReport(this, 10, 20);
      assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);
    }
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.cat("MD0;", { waitMs: 100 }), "MD02;", "cancelling MODE SELECT must preserve USB");
    assert.equal(this.#vfoAHertz(), preCancelHz, "cancelling MODE SELECT must preserve frequency");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "history must stay clear after MODE SELECT cancel");

    deliverEncoderReport(this, 10, 20);
    assert.equal(this.#vfoAHertz() - preCancelHz, 100, "first VFO turn after MODE SELECT cancel must be 1x");
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0, "tier must remain 0 on first post-cancel turn");

    this.assertWdtHealthy();
  }
}

export class VfoAccelProfilesAndShortcutsAcceptance extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "menu-bus",
    "menu-favorites",
    "softkey-pages",
    "function-pages",
    "profiles",
    "vfo-accel",
  ] as const;

  test_profiles_leave_vfo_accel_alone_and_shortcut_toggles(): void {
    // 1. Optional menu shortcut (FK01 -> MENU:1915 on F+A) edits OFF -> ON on RX.
    this.assertCat("EX1915;", "EX19150;");
    this.assertCat("FK01Q,FAV,A,MENU:1915;", "FK01Q,FAV,A,MENU:1915,Y;");
    this.assertCat("FK01W,FAV,A,MENU:1915;", "FK01V,FAV,A,MENU:1915;");
    this.chord("F", "A");
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertCat("EX1915;", "EX19151;");

    // 2. Save Profile 1 with VFO ACCEL ON, switch to OFF, recall Profile 1 -> stays OFF.
    this.openProfiles();
    this.longHold("MULTI");
    this.assertOnOperatingScreen();

    this.cat("EX19150;", { waitMs: 120 });
    this.assertCat("EX1915;", "EX19150;");
    this.openProfiles();
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("EX1915;", "EX19150;");

    this.assertWdtHealthy();
  }
}

export class VfoAccelRecommendedStackAcceptance extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "menu-bus",
    "softkey-pages",
    "function-pages",
    "vfo-dial-steps",
    "smart-quick-dial",
    "mode-select",
    "clar-xit",
    "vfo-accel",
  ] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;

  test_recommended_stack_off_parity_and_on_acceleration(): void {
    // OFF parity with vfo-dial-steps 50 Hz (EX14023): 4*5 = 20 steps = +1000 Hz.
    this.cat("MD02;EX14023;", { waitMs: 120 });
    this.cat("EX19150;FS0;ST0;CF000;", { waitMs: 120 });
    this.cat("FA014200000;", { waitMs: 120 });
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.equal(readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)), 14_201_000, "OFF parity at 50 Hz step");

    // ON with vfo-dial-steps 50 Hz: 5,5,10,10 = 30 steps = +1500 Hz.
    this.cat("EX19151;", { waitMs: 120 });
    this.cat("FA014200000;", { waitMs: 120 });
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.equal(readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)), 14_201_500, "ON acceleration at 50 Hz step");

    // Smart Quick Dial & CAT EX1401 remain intact.
    assert.ok(this.cat("EX1401;", { waitMs: 80 }).startsWith("EX1401"));
    this.assertWdtHealthy();
  }

  #openMods(): void {
    this.tap("F");
    for (let i = 0; i < 10; i++) {
      if (this.ram(MAIN_FP_ACTIVE, 1)[0] === 1) return;
      this.tap("F");
    }
    assert.fail("MODS page did not appear when cycling F-LIST");
  }

  #openModeSelectViaMods(): void {
    this.#openMods();
    this.tap("MULTI");
    assert.notEqual(
      this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & MODE_PICKER_FLAG,
      0,
      "expected mode-select MODE SELECT popup open",
    );
  }

  test_recommended_stack_mode_select_and_sideband_popup_exclusion(): void {
    // 1. Baseline with VFO ACCEL OFF (EX19150;): measure exact 16-count mode-select stepping
    //    in both MODE SELECT and the SSB SIDEBAND sub-popup.
    this.cat("BS05;MD02;EX14022;EX14052;EX19150;FS0;ST0;TS0;CF000;LK0;FA014200000;", { waitMs: 120 });

    this.#openModeSelectViaMods();
    const offModeCursors: number[] = [];
    for (let i = 0; i < 6; i++) {
      deliverEncoderReport(this, 10, 20);
      offModeCursors.push(this.ram(MAIN_MODE_SELECT_CURSOR, 1)[0]);
    }
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.ok(new Set(offModeCursors).size >= 3, "expected multiple 16-count MODE SELECT steps in baseline");

    this.#openModeSelectViaMods();
    this.tap("MULTI"); // SSB -> SSB SIDEBAND sub-popup
    assert.notEqual(
      this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & MODE_PICKER_FLAG,
      0,
      "expected SSB SIDEBAND popup open (OFF)",
    );
    const offSidePhases: number[] = [];
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 10, 20);
      offSidePhases.push(this.ram(MAIN_MODE_SELECT_PHASE, 1)[0]);
    }
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.ok(new Set(offSidePhases).size >= 2, "expected SSB SIDEBAND cursor to step in baseline");

    // 2. VFO ACCEL ON (EX19151;): spin to 4x, open MODE SELECT via MODS -> MODE, verify history
    //    resets, fast bursts match OFF 1:1, and cancel returns cleanly at 1x.
    this.cat("BS05;MD02;EX14022;EX14052;EX19151;FA014200000;", { waitMs: 120 });
    this.advance(100);
    spinToFastTier(this);
    const preCancelHz = readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4));

    this.#openModeSelectViaMods();
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "opening mode-select must clear tier/dir/hi2/hi4");
    const onModeCursors: number[] = [];
    for (let i = 0; i < 6; i++) {
      deliverEncoderReport(this, 10, 20);
      onModeCursors.push(this.ram(MAIN_MODE_SELECT_CURSOR, 1)[0]);
      assert.deepEqual(vaHistory(this), [0, 0, 0, 0], `mode-select burst ${i} must keep history cleared`);
    }
    assert.deepEqual(onModeCursors, offModeCursors, "mode-select MODE SELECT stepping must match OFF 1:1");

    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)), preCancelHz);
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);
    deliverEncoderReport(this, 10, 20);
    assert.equal(
      readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)) - preCancelHz,
      100,
      "first VFO turn after mode-select cancel must be 1x",
    );
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0);

    // 3. SSB SIDEBAND sub-popup: spin to 4x, enter SSB SIDEBAND, verify 1:1 stepping and 1x post-commit.
    this.cat("BS05;MD02;EX14022;FA014200000;", { waitMs: 120 });
    this.advance(100);
    spinToFastTier(this);

    this.#openModeSelectViaMods();
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);
    this.tap("MULTI"); // enter SSB SIDEBAND
    assert.notEqual(
      this.ram(MAIN_PANEL_POPUP_FLAGS, 1)[0] & MODE_PICKER_FLAG,
      0,
      "expected SSB SIDEBAND popup open (ON)",
    );
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);

    const onSidePhases: number[] = [];
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 10, 20);
      onSidePhases.push(this.ram(MAIN_MODE_SELECT_PHASE, 1)[0]);
      assert.deepEqual(vaHistory(this), [0, 0, 0, 0], `SSB SIDEBAND burst ${i} must keep history cleared`);
    }
    assert.deepEqual(onSidePhases, offSidePhases, "SSB SIDEBAND stepping must match OFF 1:1");

    this.tap("MULTI"); // commit sideband
    this.assertOnOperatingScreen();
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);
    const postSideBefore = readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4));
    deliverEncoderReport(this, 10, 20);
    assert.equal(
      readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)) - postSideBefore,
      100,
      "first VFO turn after SSB SIDEBAND commit must be 1x",
    );
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0);

    // 4. Mode commit to CW via mode-select (stepping via main dial) starts fresh at 1x on CW (10 Hz step).
    this.advance(100);
    spinToFastTier(this);
    this.#openModeSelectViaMods();
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);
    deliverEncoderReport(this, 10, 20);
    deliverEncoderReport(this, 10, 20); // 20 counts >= 16 -> SSB (0) -> CW (1)
    assert.equal(this.ram(MAIN_MODE_SELECT_CURSOR, 1)[0], 1, "expected CW highlighted in MODE SELECT");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    assert.equal(this.cat("MD0;", { waitMs: 100 }), "MD03;");
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0]);
    const postCwBefore = readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4));
    deliverEncoderReport(this, 10, 20);
    assert.equal(
      readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)) - postCwBefore,
      100,
      "first VFO turn after mode-select CW commit must be 1x",
    );
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0);

    // 5. With upstream bandupdown v3.0 in the Recommended stack, tapping BAND steps band
    //    and clears acceleration history so the first turn on the new band is 1x.
    this.cat("BS04;MD03;EX14052;FA010120000;", { waitMs: 120 });
    this.cat("BS03;MD01;EX14022;FA007050000;", { waitMs: 120 });
    this.advance(100);
    spinToFastTier(this);
    this.tap("BAND");
    this.assertOnOperatingScreen();
    assert.deepEqual(vaHistory(this), [0, 0, 0, 0], "bandupdown band step must clear acceleration history");
    const postBandBefore = readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4));
    deliverEncoderReport(this, 10, 20);
    assert.equal(
      readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)) - postBandBefore,
      100,
      "first VFO turn after bandupdown step must be 1x",
    );
    assert.equal(this.ram(MAIN_VA_STATE + 7, 1)[0], 0);

    this.assertWdtHealthy();
  }
}

export class VfoAccelQuickDialFineStackAcceptance extends RadioTestCase {
  static override readonly patches = ["menu-bus", "vfo-dial-steps", "vfo-accel"] as const;
  static override readonly upstreamPatches = [...UPSTREAM_RECOMMENDED, "ft891_quickdial_fine"] as const;

  test_upstream_quickdial_fine_stack_off_parity_and_on_acceleration(): void {
    this.cat("MD02;EX14022;", { waitMs: 120 });
    this.cat("EX19150;FS0;ST0;CF000;", { waitMs: 120 });
    this.cat("FA014200000;", { waitMs: 120 });
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.equal(readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)), 14_200_200, "quickdial_fine stack OFF parity");

    this.cat("EX19151;", { waitMs: 120 });
    this.cat("FA014200000;", { waitMs: 120 });
    this.advance(100);
    for (let i = 0; i < 4; i++) {
      deliverEncoderReport(this, 5, 20);
    }
    assert.equal(readU32BE(this.ram(MAIN_VFO_A_FREQ_HZ, 4)), 14_200_300, "quickdial_fine stack ON acceleration");

    assert.ok(this.cat("EX1401;", { waitMs: 80 }).startsWith("EX1401"));
    this.assertWdtHealthy();
  }
}
