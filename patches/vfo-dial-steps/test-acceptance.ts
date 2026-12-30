/** Dual-MCU RadioSim acceptance tests for FT-891 VFO Dial Steps (vfo-dial-steps). */

import assert from "node:assert/strict";
import { RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

// MAIN 01-10 RAM & FRAM addresses
const MAIN_ACTIVE_VFO_FREQ_HZ = 0xff20ba;
const MAIN_PANEL_SCREEN_STAGE_BUF = 0xff254a;
const MAIN_MENU_CURSOR_ROW = 0xff8cd7;
const MAIN_MENU_DIAL_STEP_FLAGS = 0xff8dab;
const MAIN_MENU_AM_FM_CH_STEP_FLAGS = 0xff8dac;

const FRAM_MENU_AM_FM_CH_STEP_FLAGS = 0x022c;

const MENU_INDEX_1402 = 0x6c;
const MENU_INDEX_1403 = 0x6d;
const MENU_INDEX_1405 = 0x6f;

function decodeAsciiReplace(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out;
}

function readU32BE(bytes: Uint8Array): number {
  return ((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) >>> 0;
}

export class VfoDialStepsAcceptance extends RadioTestCase {
  static override readonly patches = ["vfo-dial-steps"] as const;

  #freqHz(): number {
    return readU32BE(this.ram(MAIN_ACTIVE_VFO_FREQ_HZ, 4));
  }

  #setFast(on: boolean): void {
    const bit = on ? "1" : "0";
    assert.equal(this.cat(`FS${bit};`, { waitMs: 100 }), "");
    assert.equal(this.cat("FS;", { waitMs: 80 }), `FS${bit};`);
  }

  #menuRow(row: number): readonly [string, string, boolean] {
    const stage = this.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385);
    assert.equal(stage[0], 0x40, `expected 0x40 menu frame, got 0x${stage[0].toString(16)}`);
    const isDefault = Boolean(stage[1 + 182 + 1] & (1 << row));
    const base = 1 + 182 + 2 + row * 50;
    const label = decodeAsciiReplace(stage.subarray(base, base + 35));
    const value = decodeAsciiReplace(stage.subarray(base + 35, base + 50));
    return [label, value, isDefault];
  }

  #openMenuItem(targetIndex: number): void {
    if (!this.menuState().open) {
      this.longHold("F", { holdMs: 1300, settleMs: 300 });
      assert.equal(this.menuState().open, true, this.formatScreenDebug());
    }
    for (let i = 0; i < 12; i++) {
      const delta = targetIndex - this.menuState().index;
      if (delta === 0) break;
      this.turnMulti(delta, { stepMs: 30, settleMs: 150 });
    }
    assert.equal(this.menuState().index, targetIndex, this.formatScreenDebug());
    this.advance(150);
  }

  #activeMenuValue(): readonly [string, boolean] {
    const row = this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
    assert.ok(row >= 0 && row < 4, `unexpected menu cursor row ${row}`);
    this.waitUntil(() => this.#menuRow(row)[1][0] !== "\x00", {
      timeoutMs: 500,
      pollMs: 10,
      description: "completed 0x40 menu frame row value",
    });
    const [, value, isDefault] = this.#menuRow(row);
    return [value, isDefault];
  }

  testDocScreenshot(): void {
    this.cat("EX14025;EX14032;EX14055;", { waitMs: 150 });
    // Scroll down to 14-05 then back up to 14-02 so all three extended TUNING rows
    // (14-02 SSB, 14-03 AM, 14-05 CW/RTTY/DATA) appear together on one menu screen.
    this.#openMenuItem(MENU_INDEX_1405);
    this.#openMenuItem(MENU_INDEX_1402);
    const [val, isDef] = this.#activeMenuValue();
    assert.equal(val, "10Hz/1kHz      ");
    assert.equal(isDef, false);
    this.captureScreenshot("vfo-dial-steps");
  }

  test_cat_ex_read_write_rejection_and_rollback_invariants(): void {
    // Stock defaults on fresh boot: 14-02=2 (10Hz), 14-03=0 (10Hz), 14-05=1 (5Hz)
    assert.equal(this.cat("EX1402;"), "EX14022;");
    assert.equal(this.cat("EX1403;"), "EX14030;");
    assert.equal(this.cat("EX1405;"), "EX14051;");

    // 14-02: all 6 digits 0..5 round-trip, keep stock bits 7..6 in {0,1,2}, reject 6..9
    for (let digit = 0; digit < 6; digit++) {
      assert.equal(this.cat(`EX1402${digit};`), "");
      assert.equal(this.cat("EX1402;"), `EX1402${digit};`);
      const flags = this.ram(MAIN_MENU_DIAL_STEP_FLAGS, 1)[0];
      assert.ok([0, 1, 2].includes((flags >> 6) & 3), `14-02=${digit} invalid stock b76`);
    }
    // 10Hz/1kHz (5) specifically maps stock b76=2 (10Hz default) for clean rollback
    assert.equal((this.ram(MAIN_MENU_DIAL_STEP_FLAGS, 1)[0] >> 6) & 3, 2);
    for (const bad of ["6", "7", "9"]) {
      assert.equal(this.cat(`EX1402${bad};`), "?;");
    }
    assert.equal(this.cat("EX1402;"), "EX14025;");

    // 14-03: stock-compatible CAT 0=10Hz, 1=100Hz, 2=50Hz, 3=10Hz/1kHz; reject 4..9
    for (let digit = 0; digit < 4; digit++) {
      assert.equal(this.cat(`EX1403${digit};`), "");
      assert.equal(this.cat("EX1403;"), `EX1403${digit};`);
    }
    for (const bad of ["4", "5", "9"]) {
      assert.equal(this.cat(`EX1403${bad};`), "?;");
    }
    assert.equal(this.cat("EX1403;"), "EX14033;");

    // 14-05: all 6 digits 0..5 round-trip, keep stock bits 5..4 in {0,1,2}, and
    // never disturb stock 14-06 (AM CH STEP) or 14-07 (FM CH STEP) in 0xFF8DAC.
    assert.equal(this.cat("EX14064;"), "");
    assert.equal(this.cat("EX14075;"), "");
    for (let digit = 0; digit < 6; digit++) {
      assert.equal(this.cat(`EX1405${digit};`), "");
      assert.equal(this.cat("EX1405;"), `EX1405${digit};`);
      assert.equal(this.cat("EX1406;"), "EX14064;");
      assert.equal(this.cat("EX1407;"), "EX14075;");
      const flags = this.ram(MAIN_MENU_DIAL_STEP_FLAGS, 1)[0];
      assert.ok([0, 1, 2].includes((flags >> 4) & 3), `14-05=${digit} invalid stock b54`);
      const dac = this.ram(MAIN_MENU_AM_FM_CH_STEP_FLAGS, 1)[0];
      assert.equal(dac >> 7, digit >= 3 ? 1 : 0);
    }
    // 10Hz/1kHz (5) maps stock b54=2 (10Hz) + FRAM 0x022C bit 7 set
    assert.equal((this.ram(MAIN_MENU_DIAL_STEP_FLAGS, 1)[0] >> 4) & 3, 2);
    assert.equal(this.fram(FRAM_MENU_AM_FM_CH_STEP_FLAGS, 1)[0] >> 7, 1);
    // Mutating 14-06 / 14-07 via CAT must preserve 14-05 extended bit 7
    assert.equal(this.cat("EX14062;"), "");
    assert.equal(this.cat("EX14073;"), "");
    assert.equal(this.cat("EX1405;"), "EX14055;");
    for (const bad of ["6", "8", "9"]) {
      assert.equal(this.cat(`EX1405${bad};`), "?;");
    }
    assert.equal(this.cat("EX1405;"), "EX14055;");
  }

  test_menu_ui_scroll_labels_and_clar_reset(): void {
    // 14-02 (SSB): scroll down to 2Hz, walk up through all 6 labels, clamp, CLAR reset -> 10Hz
    this.#openMenuItem(MENU_INDEX_1402);
    assert.deepEqual(this.#activeMenuValue(), ["10Hz           ", true]);
    this.tap("MULTI", { settleMs: 180 });
    assert.equal(this.menuState().editing, true);
    this.turnMulti(-4, { stepMs: 40, settleMs: 150 }); // clamp at 2Hz
    const expected6 = [
      "2Hz            ",
      "5Hz            ",
      "10Hz           ",
      "50Hz           ",
      "100Hz          ",
      "10Hz/1kHz      ",
    ];
    for (let i = 0; i < expected6.length; i++) {
      assert.deepEqual(this.#activeMenuValue(), [expected6[i], i === 2], `14-02 idx ${i}`);
      if (i < expected6.length - 1) {
        this.turnMulti(1, { stepMs: 40, settleMs: 150 });
      }
    }
    this.turnMulti(2, { stepMs: 40, settleMs: 150 }); // clamped at 10Hz/1kHz
    assert.deepEqual(this.#activeMenuValue(), ["10Hz/1kHz      ", false]);
    this.tap("CLAR", { settleMs: 180 }); // reset to 10Hz default
    assert.deepEqual(this.#activeMenuValue(), ["10Hz           ", true]);
    this.tap("MULTI", { settleMs: 180 });
    assert.equal(this.menuState().editing, false);

    // 14-03 (AM): ascending scroll 10Hz -> 50Hz -> 100Hz -> 10Hz/1kHz + CLAR reset -> 10Hz
    this.#openMenuItem(MENU_INDEX_1403);
    this.tap("MULTI", { settleMs: 180 });
    const expectedAm = [
      "10Hz           ",
      "50Hz           ",
      "100Hz          ",
      "10Hz/1kHz      ",
    ];
    for (let i = 0; i < expectedAm.length; i++) {
      assert.deepEqual(this.#activeMenuValue(), [expectedAm[i], i === 0], `14-03 ui ${i}`);
      if (i < expectedAm.length - 1) {
        this.turnMulti(1, { stepMs: 40, settleMs: 150 });
      }
    }
    this.turnMulti(2, { stepMs: 40, settleMs: 150 }); // clamped at 10Hz/1kHz
    assert.deepEqual(this.#activeMenuValue(), ["10Hz/1kHz      ", false]);
    this.tap("CLAR", { settleMs: 180 });
    assert.deepEqual(this.#activeMenuValue(), ["10Hz           ", true]);
    this.tap("MULTI", { settleMs: 180 });

    // 14-05 (CW/RTTY/DATA): scroll all 6, commit 10Hz/1kHz, verify FRAM, then CLAR reset -> 5Hz
    this.#openMenuItem(MENU_INDEX_1405);
    assert.deepEqual(this.#activeMenuValue(), ["5Hz            ", true]);
    this.tap("MULTI", { settleMs: 180 });
    this.turnMulti(-3, { stepMs: 40, settleMs: 150 });
    for (let i = 0; i < expected6.length; i++) {
      assert.deepEqual(this.#activeMenuValue(), [expected6[i], i === 1], `14-05 idx ${i}`);
      if (i < expected6.length - 1) {
        this.turnMulti(1, { stepMs: 40, settleMs: 150 });
      }
    }
    this.tap("MULTI", { settleMs: 220 });
    assert.equal(this.fram(FRAM_MENU_AM_FM_CH_STEP_FLAGS, 1)[0] >> 7, 1);
    this.tap("MULTI", { settleMs: 180 });
    this.tap("CLAR", { settleMs: 180 });
    assert.deepEqual(this.#activeMenuValue(), ["5Hz            ", true]);
    this.tap("MULTI", { settleMs: 220 });
    assert.equal(this.fram(FRAM_MENU_AM_FM_CH_STEP_FLAGS, 1)[0] >> 7, 0);
  }

  test_vfo_tuning_steps_and_off_grid_snapping_all_modes(): void {
    // --- SSB (USB MD02 and LSB MD01) via Menu 14-02 ---
    for (const modeCmd of ["MD02;", "MD01;"]) {
      this.cat(modeCmd, { waitMs: 100 });
      this.cat("EX14023;", { waitMs: 100 }); // 50Hz: 50 normal / 500 FAST
      this.#setFast(false);
      this.cat("FA007200000;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_200_050, `${modeCmd} 50Hz normal up`);
      this.turnVfo(-1);
      assert.equal(this.#freqHz(), 7_200_000, `${modeCmd} 50Hz normal down`);

      this.#setFast(true);
      this.cat("FA007200340;", { waitMs: 100 }); // off-grid
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_200_500, `${modeCmd} 500Hz snap up`);
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_201_000, `${modeCmd} 500Hz step up`);
      this.cat("FA007200340;", { waitMs: 100 });
      this.turnVfo(-1);
      assert.equal(this.#freqHz(), 7_200_000, `${modeCmd} 500Hz snap down`);

      this.cat("EX14025;", { waitMs: 100 }); // 10Hz/1kHz: 10 normal / 1kHz FAST
      this.#setFast(false);
      this.cat("FA007200000;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_200_010, `${modeCmd} 10Hz/1kHz normal`);
      this.#setFast(true);
      this.cat("FA007200340;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_201_000, `${modeCmd} 1kHz snap up`);
      this.cat("FA007200340;", { waitMs: 100 });
      this.turnVfo(-1);
      assert.equal(this.#freqHz(), 7_200_000, `${modeCmd} 1kHz snap down`);
    }

    // --- AM (MD05) via Menu 14-03 (stock-compat CAT: 0=10Hz, 1=100Hz, 2=50Hz, 3=10Hz/1kHz) ---
    this.cat("MD05;", { waitMs: 100 });
    const amCases: readonly (readonly [number, number, number])[] = [
      [0, 10, 100],
      [2, 50, 500],
      [1, 100, 1000],
      [3, 10, 1000],
    ];
    for (const [catDigit, normHz, fastHz] of amCases) {
      this.cat(`EX1403${catDigit};`, { waitMs: 100 });
      this.#setFast(false);
      this.cat("FA007200000;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_200_000 + normHz, `AM EX1403=${catDigit} normal`);
      this.#setFast(true);
      this.cat("FA007200000;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_200_000 + fastHz, `AM EX1403=${catDigit} FAST`);
    }

    // --- CW-U (MD03), RTTY-L (MD06), DATA-U (MD0C) via Menu 14-05 ---
    for (const modeCmd of ["MD03;", "MD06;", "MD0C;"]) {
      this.cat(modeCmd, { waitMs: 100 });
      this.cat("EX14054;", { waitMs: 100 }); // 100Hz -> 100 normal / 1000 FAST
      this.#setFast(false);
      this.cat("FA007030000;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_030_100, `${modeCmd} 100Hz normal`);
      this.#setFast(true);
      this.cat("FA007030340;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_031_000, `${modeCmd} 1kHz snap up`);
      this.cat("FA007030340;", { waitMs: 100 });
      this.turnVfo(-1);
      assert.equal(this.#freqHz(), 7_030_000, `${modeCmd} 1kHz snap down`);

      this.cat("EX14055;", { waitMs: 100 }); // 10Hz/1kHz
      this.#setFast(false);
      this.cat("FA007030000;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_030_010, `${modeCmd} 10Hz/1kHz normal`);
      this.#setFast(true);
      this.cat("FA007030000;", { waitMs: 100 });
      this.turnVfo(1);
      assert.equal(this.#freqHz(), 7_031_000, `${modeCmd} 10Hz/1kHz FAST`);
    }

    // --- FM (MD04) via Menu 14-04 stays stock (100Hz default normal / 1kHz FAST) ---
    this.cat("MD04;FA029600000;", { waitMs: 100 });
    this.#setFast(false);
    this.turnVfo(1);
    assert.equal(this.#freqHz(), 29_600_100, "FM stock 100Hz normal");
    this.#setFast(true);
    this.cat("FA029600000;", { waitMs: 100 });
    this.turnVfo(1);
    assert.equal(this.#freqHz(), 29_601_000, "FM stock 1kHz FAST");
  }

  test_clarifier_capped_at_10hz_in_ssb_and_cw(): void {
    this.#setFast(false);
    const modes: readonly (readonly [string, string])[] = [
      ["MD02;", "EX1402"],
      ["MD03;", "EX1405"],
    ];
    const clarCases: readonly (readonly [number, number])[] = [
      [0, 2],
      [1, 5],
      [2, 10],
      [3, 10],
      [4, 10],
      [5, 10],
    ];
    for (const [modeCmd, exPrefix] of modes) {
      this.cat(`${modeCmd}FA007050000;RT0;RC;`, { waitMs: 100 });
      this.tap("CLAR", { settleMs: 200 });
      for (const [digit, expectedClar] of clarCases) {
        this.cat(`${exPrefix}${digit};RC;`, { waitMs: 120 });
        const ifBefore = this.cat("IF;");
        assert.equal(ifBefore.slice(14, 19), "+0000", `unexpected IF before: ${JSON.stringify(ifBefore)}`);
        this.turnMulti(1, { stepMs: 40, settleMs: 150 });
        const ifAfter = this.cat("IF;");
        assert.equal(
          ifAfter.slice(14, 19),
          `+${String(expectedClar).padStart(4, "0")}`,
          `${modeCmd} ${exPrefix}=${digit} clarifier step (${JSON.stringify(ifAfter)})`,
        );
      }
      this.tap("CLAR", { settleMs: 150 });
      this.cat("RT0;RC;", { waitMs: 100 });
    }
  }

  test_power_cycle_persistence_and_factory_reset_cleanup(): void {
    this.cat("EX14025;EX14032;EX14055;", { waitMs: 150 });
    assert.equal(this.fram(FRAM_MENU_AM_FM_CH_STEP_FLAGS, 1)[0] >> 7, 1);

    this.powerCycle();
    assert.equal(this.cat("EX1402;"), "EX14025;");
    assert.equal(this.cat("EX1403;"), "EX14032;");
    assert.equal(this.cat("EX1405;"), "EX14055;");

    this.cat("MD03;FA007030000;FS1;", { waitMs: 100 });
    this.turnVfo(1);
    assert.equal(this.#freqHz(), 7_031_000, "14-05 10Hz/1kHz survived power cycle");

    this.coldBootErasedFram();
    assert.equal(this.cat("EX1402;"), "EX14022;");
    assert.equal(this.cat("EX1403;"), "EX14030;");
    assert.equal(this.cat("EX1405;"), "EX14051;");
    assert.equal(this.fram(FRAM_MENU_AM_FM_CH_STEP_FLAGS, 1)[0] >> 7, 0);
  }
}

export class VfoDialStepsProfilesAcceptance extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "profiles",
    "vfo-dial-steps",
  ] as const;

  test_profiles_save_and_recall_complete_1402_1403_1405(): void {
    // Save Profile 1 with 14-02=10Hz (2), 14-03=10Hz (0), 14-05=5Hz (1)
    this.cat("EX14022;EX14030;EX14051;", { waitMs: 120 });
    this.openProfiles();
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P1:SSB", { board: "panel" });
    this.advance(2500);
    this.assertOnOperatingScreen();

    // Switch all three menus to extended values (including 14-05=10Hz/1kHz)
    this.cat("EX14025;EX14033;EX14055;", { waitMs: 120 });
    assert.equal(this.cat("EX1405;"), "EX14055;");

    // Recall Profile 1 -> 14-05 must return cleanly to 5Hz (NOT corrupted 100Hz)
    this.openProfiles();
    this.tap("MULTI");
    this.assertSubLine("LOADED P1:SSB", { board: "panel" });
    this.advance(2500);
    assert.equal(this.cat("EX1402;"), "EX14022;");
    assert.equal(this.cat("EX1403;"), "EX14030;");
    assert.equal(this.cat("EX1405;"), "EX14051;");

    // Now save Profile 1 with 14-05=10Hz/1kHz, switch back to 5Hz, and recall
    this.cat("EX14023;EX14032;EX14055;", { waitMs: 120 });
    this.openProfiles();
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P1:SSB", { board: "panel" });
    this.advance(2500);

    this.cat("EX14022;EX14030;EX14051;", { waitMs: 120 });
    this.openProfiles();
    this.tap("MULTI");
    this.assertSubLine("LOADED P1:SSB", { board: "panel" });
    this.advance(2500);
    assert.equal(this.cat("EX1402;"), "EX14023;");
    assert.equal(this.cat("EX1403;"), "EX14032;");
    assert.equal(this.cat("EX1405;"), "EX14055;");
  }
}

export class VfoDialStepsStackingAcceptance extends RadioTestCase {
  static override readonly patches = ["vfo-dial-steps"] as const;
  static override readonly upstreamPatches = [...UPSTREAM_RECOMMENDED, "ft891_quickdial_fine"] as const;

  test_stacks_cleanly_with_quickdial_fine_and_recommended(): void {
    this.cat("MD02;FA007200000;EX14025;FS1;", { waitMs: 120 });
    assert.equal(this.cat("EX1402;"), "EX14025;");
    this.turnVfo(1);
    const freq = readU32BE(this.ram(MAIN_ACTIVE_VFO_FREQ_HZ, 4));
    assert.equal(freq, 7_201_000, "vfo-dial-steps works under UPSTREAM_RECOMMENDED");

    const ex1401 = this.cat("EX1401;");
    assert.ok(ex1401.startsWith("EX1401"), `unexpected EX1401 reply: ${JSON.stringify(ex1401)}`);
    this.assertWdtHealthy();
  }
}
