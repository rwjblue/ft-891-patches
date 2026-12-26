/** Dual-MCU RadioSim acceptance tests for FT-891 Progressive Main VFO Dial Acceleration (vfo-accel). */

import assert from "node:assert/strict";
import { RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

const MAIN_VFO_A_FREQ_HZ = 0xff2114;
const MAIN_VFO_B_FREQ_HZ = 0xff216e;
const MAIN_ACTIVE_VFO_FREQ_HZ = 0xff20ba;
const MAIN_DIAL_COUNTER = 0xff23c4;
const MAIN_TICK_PREV_ISR = 0xff23c5;
const MAIN_PANEL_ENC1_RAW = 0xff241f;
const MAIN_PANEL_SCREEN_STAGE_BUF = 0xff254a;
const MAIN_MENU_CURSOR_ROW = 0xff8cd7;
const MAIN_TUNER_ACTIVE_FLAGS = 0xff202b;
const MAIN_VFO_MEMORY_MODE_FLAGS = 0xff8cd0;
const MAIN_VA_STATE = 0xff9620;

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
