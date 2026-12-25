/** Dual-MCU RadioSim acceptance tests for patches/band-key (Menu 19-05). */

import assert from "node:assert/strict";
import { MAIN_PANEL_POPUP_FLAGS, RadioTestCase } from "../../tools/acceptance.ts";

const BAND_PICKER = 0x40;
const MODE_PICKER = 0x20;
const BAND_OR_MODE = 0x60;
const MAIN_ECO_STAGE = 0xff905c;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

export class BandKeyAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["key-bus", "menu-bus", "band-key"] as const;

  #popup(): number {
    return this.ram(MAIN_PANEL_POPUP_FLAGS)[0] & BAND_OR_MODE;
  }

  test_default_picker(): void {
    assert.equal(this.cat("EX1905;"), "EX19050;");
    assert.equal(this.cat("EX19052;"), "?;");
    this.tap("BAND");
    assert.equal(this.#popup(), BAND_PICKER);
    this.tap("F");
    this.assertOnOperatingScreen();
  }

  test_updn_step_chord_repeat_mode_select_and_tx_lockout(): void {
    assert.equal(this.cat("EX19051;"), "");
    assert.equal(this.cat("EX1905;"), "EX19051;");

    // Short tap BAND -> step UP; FAST alone -> toggle FAST on release
    this.tap("BAND", { holdMs: 100 });
    this.assertOnOperatingScreen();
    this.assertCat("FA;", "FA010100000;");

    this.tap("FAST");
    this.assertCat("FS;", "FS1;");
    this.tap("FAST");
    this.assertCat("FS;", "FS0;");

    // FAST held + repeated BAND taps -> two DOWN steps, FAST stays OFF
    this.press("FAST");
    this.tap("BAND");
    this.assertCat("FA;", "FA007000000;");
    this.tap("BAND");
    this.release("FAST");
    this.assertCat("FA;", "FA005354000;");
    this.assertCat("FS;", "FS0;");

    // Reverse press order (BAND pressed first, then FAST) -> steps DOWN cleanly too
    this.chord("BAND", "FAST", { preMs: 120, keyMs: 120, settleMs: 260 });
    this.assertOnOperatingScreen();
    this.assertCat("FA;", "FA003500000;");
    this.assertCat("FS;", "FS0;");

    // Long hold BAND -> stock MODE SELECT opens cleanly
    this.press("BAND", { settleMs: 1200 });
    assert.equal(this.#popup(), MODE_PICKER);
    this.release("BAND");
    this.tap("F");
    this.assertOnOperatingScreen();

    // Inside Menu, band-key passes through to stock: [BAND] must not step bands
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu();
    this.tap("BAND");
    this.assertCat("FA;", "FA003500000;");
    if (!this.onOperatingScreen()) {
      this.tap("F");
    }
    this.assertOnOperatingScreen();

    // TX blocks UP, DOWN, and MODE SELECT
    this.ptt(true, { settleMs: 300 });
    this.tap("BAND");
    this.assertCat("FA;", "FA003500000;");
    this.chord("FAST", "BAND");
    this.assertCat("FA;", "FA003500000;");
    this.ptt(false, { settleMs: 300 });
    this.assertWdtHealthy();
  }

  test_menu_1905_picker_mode_toggle_and_persistence(): void {
    // Check the edit-mode reset before saving UP-DN via Menu 19-05.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e; // 18-03
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(1); // 19-05
    const row = this.ram(0xff8cd7, 1)[0];
    const raw = this.panelRam(0xff2a8c + row * 50, 50);
    assert.deepEqual(raw.subarray(0, 5), asciiBytes("19-05"));
    assert.deepEqual(raw.subarray(5, 15), asciiBytes("MODS      "));
    assert.deepEqual(raw.subarray(15, 30), asciiBytes("BAND KEY       "));
    assert.deepEqual(raw.subarray(35, 45), asciiBytes("PICKER    "));
    this.tap("MULTI");
    this.turnMulti(1);
    const valueAddr = 0xff2a8c + row * 50 + 35;
    assert.deepEqual(this.panelRam(valueAddr, 10), asciiBytes("UP-DN     "));
    this.tap("CLAR");
    assert.deepEqual(this.panelRam(valueAddr, 10), asciiBytes("PICKER    "));
    this.turnMulti(1);
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();
    assert.equal(this.cat("EX1905;"), "EX19051;");
    this.tap("BAND");
    this.assertOnOperatingScreen();
    this.assertCat("FA;", "FA010100000;");

    // Switching back to PICKER via CAT must replace the saved UP-DN choice.
    assert.equal(this.cat("EX19050;"), "");
    this.powerCycle();
    assert.equal(this.cat("EX1905;"), "EX19050;");
    this.assertWdtHealthy();
  }
}

/** Verify band-key coexists cleanly with mode-select in both PICKER and UP-DN. */
export class BandKeyWithModeSelectTests extends RadioTestCase {
  static override readonly patches = ["key-bus", "menu-bus", "mode-select", "band-key"] as const;

  test_mode_select_works_in_both_updn_and_picker_modes(): void {
    // UP-DN: tap BAND steps up, long-hold BAND opens enhanced MODE SELECT
    assert.equal(this.cat("EX19051;"), "");
    this.tap("BAND");
    this.assertCat("FA;", "FA010100000;");
    this.press("BAND", { settleMs: 1200 });
    assert.equal(this.ram(MAIN_PANEL_POPUP_FLAGS)[0] & MODE_PICKER, MODE_PICKER);
    this.release("BAND");
    this.tap("F");
    this.assertOnOperatingScreen();

    // PICKER mode: tap BAND opens BAND SELECT cleanly with mode-select active
    assert.equal(this.cat("EX19050;"), "");
    this.tap("BAND");
    assert.equal(this.ram(MAIN_PANEL_POPUP_FLAGS)[0] & BAND_PICKER, BAND_PICKER);
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}

/** Verify key-bus band-key respects eco-dim Stage 2 dark first-press wake/swallow. */
export class BandKeyWithEcoDimTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "menu-bus",
    "eco-dim",
    "band-key",
  ] as const;

  test_fast_and_fast_band_wake_eco_dim_without_blind_action(): void {
    this.assertCat("FA;", "FA007000000;");
    this.assertCat("FS;", "FS0;");
    assert.equal(this.cat("EX19051;"), ""); // UP-DN enables FAST+BAND
    assert.equal(this.cat("EX19041;", { waitMs: 150 }), ""); // 15 s eco-dim
    this.sim.stepMs(31000);
    assert.equal(this.ram(MAIN_ECO_STAGE, 1)[0], 2);
    const dark = this.sim.snapshot();

    // 1. Tapping FAST in Stage 2 Dark wakes screen and swallows FAST toggle!
    this.tap("FAST");
    assert.equal(this.ram(MAIN_ECO_STAGE, 1)[0], 0);
    this.assertCat("FS;", "FS0;");

    // 2. Pressing FAST+BAND in Stage 2 Dark wakes screen without stepping band or toggling FAST!
    this.sim.restore(dark);
    this.chord("FAST", "BAND");
    assert.equal(this.ram(MAIN_ECO_STAGE, 1)[0], 0);
    this.assertCat("FA;", "FA007000000;");
    this.assertCat("FS;", "FS0;");

    // 3. Once awake, FAST+BAND steps down cleanly as normal!
    this.chord("FAST", "BAND");
    this.assertCat("FA;", "FA005354000;");
    this.assertCat("FS;", "FS0;");
    this.assertWdtHealthy();
  }
}
