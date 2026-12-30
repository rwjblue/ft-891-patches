/** Dual-MCU RadioSim acceptance tests for FT-891 Smart Quick Dial (smart-quick-dial). */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_PANEL_SCREEN_STAGE_BUF = 0xff254a;
const MAIN_MENU_CURSOR_ROW = 0xff8cd7;
const MAIN_SOFTKEY_AND_SCOPE_FLAGS = 0xff8ced;
const MAIN_VFO_MEMORY_MODE_FLAGS = 0xff8cd0;
const FRAM_MENU_QUICK_DIAL = 0x022a;

function decodeAsciiReplace(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out;
}

function parseHz(reply: string, prefix = "FA"): number {
  if (!reply.startsWith(prefix) || !reply.endsWith(";")) {
    assert.fail(`Expected ${prefix}<digits>;, got ${JSON.stringify(reply)}`);
  }
  return Number.parseInt(reply.slice(prefix.length, -1), 10);
}

export class SmartQuickDialAcceptance extends RadioTestCase {
  static override readonly patches = ["smart-quick-dial"] as const;

  /** Return [label_35, value_15, isDefault] for row 0..3 of the 0x40 menu frame. */
  #menuRowAndDefault(row: number): readonly [string, string, boolean] {
    const stage = this.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385);
    assert.equal(stage[0], 0x40, `expected 0x40 menu frame, got 0x${stage[0].toString(16)}`);
    const defaultMask = stage[1 + 182 + 1];
    const base = 1 + 182 + 2 + row * 50;
    const label = decodeAsciiReplace(stage.subarray(base, base + 35));
    const value = decodeAsciiReplace(stage.subarray(base + 35, base + 50));
    return [label, value, Boolean(defaultMask & (1 << row))];
  }

  #openMenu1401(): number {
    const target = this.menuIndex("14-01");
    this.longHold("F", { holdMs: 1300, settleMs: 300 });
    assert.equal(this.menuState().open, true, this.formatScreenDebug());
    // Menu list does not wrap below 01-01; step directly toward target.
    for (let i = 0; i < 12; i++) {
      const delta = target - this.menuState().index;
      if (delta === 0) break;
      this.turnMulti(delta, { stepMs: 35, settleMs: 220 });
    }
    this.assertInMenu("14-01", { editing: false });
    this.advance(160);
    return this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
  }

  #curMenuValue(): readonly [string, boolean] {
    const row = this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
    const [label, value, isDef] = this.#menuRowAndDefault(row);
    assert.ok(label.includes("14-01"), `expected 14-01 in ${JSON.stringify(label)}`);
    return [value, isDef];
  }

  #focusQuickDial(): void {
    for (let i = 0; i < 4; i++) {
      const flags = this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0;
      if (flags === 0x80) return;
      this.tap("MULTI");
    }
    assert.equal(
      this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0,
      0x80,
      "Failed to enter VFO-A Quick Dial",
    );
  }

  testDocScreenshot(): void {
    this.cat("EX14016;", { waitMs: 150 });
    this.#openMenu1401();
    const [val, isDef] = this.#curMenuValue();
    assert.equal(val, "AUTO           ");
    assert.equal(isDef, true);
    this.captureScreenshot("smart-quick-dial");
  }

  test_menu_14_01_labels_scroll_default_reset_cat_and_persistence(): void {
    // Stock factory byte is 2 -> 10kHz (not AUTO, so default indicator is clear)
    this.assertCat("EX1401;", "EX14012;");
    this.#openMenu1401();
    let [val, isDef] = this.#curMenuValue();
    assert.equal(val, "10kHz          ");
    assert.equal(isDef, false, "10kHz (2) must not show default indicator");

    // Enter edit mode and scroll down to AUTO, checking non-wrapping clamp
    this.tap("MULTI");
    this.assertInMenu("14-01", { editing: true });

    const scrollDown: readonly (readonly [string, boolean])[] = [
      ["5kHz           ", false],
      ["1kHz           ", false],
      ["AUTO           ", true],
    ];
    for (const [expected, expectDef] of scrollDown) {
      this.turnMulti(-1, { stepMs: 45, settleMs: 180 });
      [val, isDef] = this.#curMenuValue();
      assert.equal(val, expected);
      assert.equal(isDef, expectDef, `${expected.trim()} default indicator mismatch`);
    }

    // Non-wrapping clamp at bottom (AUTO)
    this.turnMulti(-2, { stepMs: 45, settleMs: 180 });
    assert.deepEqual(this.#curMenuValue(), ["AUTO           ", true]);

    // Scroll up through 1kHz..500kHz and verify top clamp
    for (const expected of [
      "1kHz           ",
      "5kHz           ",
      "10kHz          ",
      "50kHz          ",
      "100kHz         ",
      "500kHz         ",
    ]) {
      this.turnMulti(1, { stepMs: 45, settleMs: 180 });
      [val, isDef] = this.#curMenuValue();
      assert.equal(val, expected);
      assert.equal(isDef, false);
    }
    this.turnMulti(2, { stepMs: 45, settleMs: 180 });
    assert.deepEqual(this.#curMenuValue(), ["500kHz         ", false]);

    // [CLAR] reset from 500kHz (5, bit 2 set) resets cleanly to AUTO (6)
    this.tap("CLAR");
    assert.deepEqual(this.#curMenuValue(), ["AUTO           ", true]);

    // [CLAR] reset from 10kHz (2) also resets to AUTO (6)
    this.turnMulti(3, { stepMs: 45, settleMs: 200 });
    assert.deepEqual(this.#curMenuValue(), ["10kHz          ", false]);
    this.tap("CLAR");
    assert.deepEqual(this.#curMenuValue(), ["AUTO           ", true]);

    // Commit AUTO and exit Menu
    this.tap("MULTI"); // commit value
    this.longHold("F", { holdMs: 1300, settleMs: 300 });
    this.assertOnOperatingScreen();

    // CAT EX1401 round-trip 0..6 and rejection of 7..9
    this.assertCat("EX1401;", "EX14016;");
    for (let d = 0; d < 7; d++) {
      assert.equal(this.cat(`EX1401${d};`, { waitMs: 120 }), "");
      this.assertCat("EX1401;", `EX1401${d};`);
    }
    for (const bad of ["EX14017;", "EX14018;", "EX14019;"]) {
      assert.equal(this.cat(bad, { waitMs: 100 }), "?;", bad);
    }
    this.assertCat("EX1401;", "EX14016;");

    // FRAM persistence across power cycle
    this.powerCycle();
    this.assertCat("EX1401;", "EX14016;");

    // Invalid stored value 7 in FRAM clamps cleanly to AUTO (6)
    const fr = Uint8Array.from(this.sim.framBytes());
    fr[FRAM_MENU_QUICK_DIAL] = (fr[FRAM_MENU_QUICK_DIAL] & 0xf8) | 7;
    this.sim.loadFram(fr);
    this.powerCycle();
    this.assertCat("EX1401;", "EX14016;");
    this.cat("MD03;FA014045700;", { waitMs: 120 });
    this.#focusQuickDial();
    this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 14045500);
    this.assertWdtHealthy();
  }

  test_auto_mode_grid_snapping_fixed_steps_and_am_fm_fast(): void {
    assert.equal(this.cat("EX14016;", { waitMs: 120 }), "");

    // CW-U (MD03) and CW-L (MD07): 500 Hz grid snapping (14.045.700 example)
    for (const modeCmd of ["MD03;", "MD07;"]) {
      this.cat(`${modeCmd}FA014045700;`, { waitMs: 140 });
      this.#focusQuickDial();
      // Off-grid down -> 14.045.500, next down -> 14.045.000
      this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14045500, `${modeCmd} dn1`);
      this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14045000, `${modeCmd} dn2`);
      // Off-grid up -> 14.046.000, next up -> 14.046.500
      this.cat("FA014045700;", { waitMs: 120 });
      this.turnMulti(1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14046000, `${modeCmd} up1`);
      this.turnMulti(1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14046500, `${modeCmd} up2`);
    }

    // 14.000.000 MHz boundary in CW
    this.cat("MD03;FA014000000;", { waitMs: 120 });
    this.#focusQuickDial();
    this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 13999500);
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 14000000);

    // FAST must NOT scale CW Quick Dial step
    this.cat("FS1;", { waitMs: 100 });
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 14000500);
    this.cat("FS0;", { waitMs: 100 });

    // LSB (MD01) and USB (MD02): 1 kHz grid snapping
    for (const modeCmd of ["MD01;", "MD02;"]) {
      this.cat(`${modeCmd}FA014234700;`, { waitMs: 140 });
      this.#focusQuickDial();
      this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14234000, `${modeCmd} dn1`);
      this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14233000, `${modeCmd} dn2`);
      this.cat("FA014234700;", { waitMs: 120 });
      this.turnMulti(1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14235000, `${modeCmd} up1`);
      this.turnMulti(1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14236000, `${modeCmd} up2`);
    }

    // RTTY-L (MD06), RTTY-U (MD09), DATA-L (MD08), DATA-U (MD0C): 500 Hz grid
    for (const modeCmd of ["MD06;", "MD09;", "MD08;", "MD0C;"]) {
      this.cat(`${modeCmd}FA014074300;`, { waitMs: 140 });
      this.#focusQuickDial();
      this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14074000, `${modeCmd} dn`);
      this.turnMulti(1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14074500, `${modeCmd} up`);
    }

    // Fixed steps 0..5 (including 100kHz bit 1 and 500kHz bit 2, then back to AUTO bit 0)
    this.cat("MD03;", { waitMs: 100 });
    const fixedSteps: readonly (readonly [number, number])[] = [
      [0, 1000],
      [1, 5000],
      [2, 10000],
      [3, 50000],
      [4, 100000],
      [5, 500000],
    ];
    for (const [exVal, stepHz] of fixedSteps) {
      this.cat(`EX1401${exVal};FA014000000;`, { waitMs: 120 });
      this.#focusQuickDial();
      this.turnMulti(1, { stepMs: 50, settleMs: 180 });
      assert.equal(parseHz(this.cat("FA;")), 14000000 + stepHz, `EX1401${exVal} step`);
    }
    // Transitioning directly from 500kHz (bit 2) back to AUTO (bit 0) clears stale bit 2
    this.cat("EX14016;FA014045700;", { waitMs: 120 });
    this.#focusQuickDial();
    this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 14045500);

    // AM (14-06) and FM (14-07) remain untouched stock Quick Dial paths
    this.cat("MD05;EX14062;FA007200000;", { waitMs: 140 }); // AM 14-06=2 -> 9 kHz
    this.#focusQuickDial();
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 7209000, "AM must keep stock 14-06 (9 kHz)");

    this.cat("MD04;EX14072;FA029600000;", { waitMs: 140 }); // FM 14-07=2 -> 10 kHz
    this.#focusQuickDial();
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 29610000, "FM must keep stock 14-07");
    this.assertWdtHealthy();
  }

  test_sticky_quick_dial_vfo_b_toggle_clar_exit_and_memory_mt(): void {
    this.cat("EX14016;MD03;FA007030000;FB014060000;", { waitMs: 140 });
    this.#focusQuickDial();

    // Coarse step up with MULTI, then fine-tune with Main VFO dial
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 7030500);
    this.turnVfo(3, { stepMs: 40, settleMs: 180 });
    const afterFine = parseHz(this.cat("FA;"));
    assert.ok(afterFine > 7030500);
    assert.ok(afterFine < 7031000);

    // Sticky Quick Dial must still be armed after main VFO tuning
    assert.equal(
      this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0,
      0x80,
      "Main VFO turn cleared VFO-A Quick Dial in plain VFO",
    );
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 7031000);

    // 2nd MULTI short press switches to VFO-B (bit 7=1, bit 6=1); 3rd returns to VFO-A
    this.tap("MULTI");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0xc0);
    const fbBefore = parseHz(this.cat("FB;"), "FB");
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 7031000);
    assert.ok(parseHz(this.cat("FB;"), "FB") > fbBefore);

    this.tap("MULTI");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);
    this.turnMulti(-1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 7030500);

    // Adjustable control ([CLAR]) exits Quick Dial cleanly; one MULTI press returns
    this.tap("CLAR");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0x80, 0);
    this.tap("CLAR"); // turn CLAR off again
    this.tap("MULTI");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 7031000);

    // Memory -> MT preserves stock softkey_clear_focus_flags on main-dial turn
    this.cat("MC001;", { waitMs: 160 });
    assert.notEqual(
      this.ram(MAIN_VFO_MEMORY_MODE_FLAGS, 1)[0] & 0x7e,
      0,
      "Expected Memory mode after MC001;",
    );
    // Ensure VFO-A/Memory focus flag bit7=1, bit6=0 before turning main VFO into MT
    if ((this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0) !== 0x80) {
      this.tap("MULTI");
    }
    this.turnVfo(3, { stepMs: 40, settleMs: 200 });
    assert.equal(
      this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0,
      0x00,
      "Main VFO turn out of Memory into MT must clear focus like stock",
    );
    this.assertWdtHealthy();
  }
}

/** Stock firmware boots and operates safely if rolled back from 14-01 = AUTO (6). */
export class SmartQuickDialRollbackAcceptance extends RadioTestCase {
  static override readonly patches = [] as const;

  test_stock_rollback_from_auto_value_6(): void {
    const fr = Uint8Array.from(this.sim.framBytes());
    fr[FRAM_MENU_QUICK_DIAL] = (fr[FRAM_MENU_QUICK_DIAL] & 0xf8) | 6;
    this.sim.loadFram(fr);
    this.powerCycle();
    // Stock masks bits 1..0: 6 & 3 == 2 (stock 500 kHz)
    this.assertCat("EX1401;", "EX14012;");
    this.cat("MD03;FA014000000;", { waitMs: 120 });
    this.tap("MULTI");
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 14500000);
    this.assertWdtHealthy();
  }
}

/** Verify coexistence with shift-multi, menu-favorites, softkey-pages, mode-select, bandupdown, and profiles. */
export class StackedSmartQuickDialAcceptance extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-favorites",
    "shift-multi",
    "softkey-pages",
    "mode-select",
    "dynamic-power",
    "menu-bus",
    "band-filters",
    "data-wide-default",
    "profiles",
    "smart-quick-dial",
  ] as const;
  static override readonly upstreamPatches = [
    "ft891_voltmeter",
    "ft891_keyhook_chain",
    "ft891_bandupdown",
  ] as const;

  #focusQuickDial(): void {
    for (let i = 0; i < 4; i++) {
      if ((this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0) === 0x80) return;
      this.tap("MULTI");
    }
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);
  }

  test_stacking_coexistence(): void {
    for (const command of ["EX14016;", "MD03;", "FA007030000;", "PC050;"]) {
      assert.equal(this.cat(command, { waitMs: 160 }), "", command);
    }
    // Bind CW P1 [A]=WDH (DSP bar, FUNC:10), [B]=IPO (toggle, FUNC:05), [C]=SPD (adjustable, FUNC:30)
    this.assertCat("FK01W,MODEKEYS,CWA,FUNC:10;", "FK01V,MODEKEYS,CWA,FUNC:10;");
    this.assertCat("FK01W,MODEKEYS,CWB,FUNC:05;", "FK01V,MODEKEYS,CWB,FUNC:05;");
    this.assertCat("FK01W,MODEKEYS,CWC,FUNC:30;", "FK01V,MODEKEYS,CWC,FUNC:30;");
    // Bind Shift favorite [F]+[A] to 16-01 (HF SSB PWR live overlay)
    this.assertCat("FK01W,FAV,A,MENU:1601;", "FK01V,FAV,A,MENU:1601;");

    this.#focusQuickDial();

    // 1. Toggle soft key (IPO on [B]) preserves Sticky Quick Dial
    this.tap("B");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 7030500);

    // 2. Adjustable soft key exits Quick Dial:
    //    - WDH ([A]) opens DSP bar (1st MULTI closes bar, next MULTI re-arms Quick Dial)
    //    - SPD ([C]) opens SPD toast (1st MULTI dismisses toast, next MULTI re-arms Quick Dial)
    this.tap("A");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0x80, 0);
    this.tap("MULTI"); // close WDH DSP bar
    this.tap("MULTI"); // re-enter VFO-A Quick Dial
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);

    this.tap("C");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0x80, 0);
    this.tap("MULTI"); // dismiss SPD toast
    this.tap("MULTI"); // re-enter VFO-A Quick Dial
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);

    // 3. Shift MULTI ([F] + turn MULTI) adjusts TOOL:PWR without losing Quick Dial
    const freqBeforeShift = parseHz(this.cat("FA;"));
    this.hold("F", () => {
      this.turnMulti(-2, { stepMs: 50, settleMs: 180 });
    });
    assert.ok(parseHz(this.cat("PC;"), "PC") < 50);
    assert.equal(parseHz(this.cat("FA;")), freqBeforeShift);
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), freqBeforeShift + 500);

    // 4. Soft-key pages ([F]+[CLAR]) preserves Sticky Quick Dial across P1 <-> P2
    this.chord("F", "CLAR");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);
    this.chord("F", "CLAR");
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);

    // 5. Menu Favorites live overlay ([F]+[A] = 16-01) leaves Quick Dial intact on close
    this.chord("F", "A");
    this.turnMulti(-1, { stepMs: 50, settleMs: 150 });
    this.tap("F"); // close live overlay
    this.assertOnOperatingScreen();
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);

    // 6. bandupdown (BAND tap) preserves Sticky Quick Dial across band switch
    const bandBefore = parseHz(this.cat("FA;"));
    this.tap("BAND");
    assert.notEqual(parseHz(this.cat("FA;")), bandBefore);
    assert.equal(this.ram(MAIN_SOFTKEY_AND_SCOPE_FLAGS, 1)[0] & 0xc0, 0x80);

    // 7. Mode switch CW -> USB switches AUTO step immediately to 1 kHz
    this.cat("MD02;FA014200300;", { waitMs: 140 });
    this.#focusQuickDial();
    this.turnMulti(1, { stepMs: 50, settleMs: 180 });
    assert.equal(parseHz(this.cat("FA;")), 14201000);

    // 8. Profiles save/recall preserves Menu 14-01 (AUTO vs 50kHz)
    this.cat("EX14016;", { waitMs: 120 });
    this.openProfiles();
    this.longHold("MULTI"); // save P1 with AUTO
    this.assertOnOperatingScreen();
    this.cat("EX14013;", { waitMs: 120 }); // change to 50kHz
    this.assertCat("EX1401;", "EX14013;");
    this.openProfiles();
    this.tap("MULTI"); // recall P1 -> restores AUTO (6)
    this.assertOnOperatingScreen();
    this.assertCat("EX1401;", "EX14016;");
    this.assertWdtHealthy();
  }
}
