/** Acceptance tests for patches/build-version on the full dual-MCU simulator. */

import assert from "node:assert/strict";
import { RadioTestCase, type AcceptanceSession } from "../../tools/acceptance.ts";

// MAIN RAM addresses (MAIN 01-10)
const MAIN_PANEL_SCREEN_STAGE_BUF = 0xff254a;
const MAIN_VER_INFO_LINE1 = 0xff255f;
const MAIN_VER_INFO_LINE2 = 0xff2573;
const MAIN_VER_INFO_LINE3 = 0xff2587;
const MAIN_MENU_CURSOR_ROW = 0xff8cd7;

const MENU_INDEX_MAIN_VER = 0x9c; // Menu 18-01 MAIN
const MENU_INDEX_DSP_VER = 0x9d; // Menu 18-02 DSP

function decodeAsciiReplace(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out;
}

export class BuildVersionAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["build-version"] as const;

  #menuRow(row: number): readonly [string, string] {
    // Decode (label_35, value_15) for row 0..3 of the active 0x40 menu frame.
    const stage = this.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385);
    assert.equal(
      stage[0],
      0x40,
      `expected 0x40 menu frame, got 0x${stage[0].toString(16)}`,
    );
    const base = 1 + 182 + 2 + row * 50;
    const label = decodeAsciiReplace(stage.subarray(base, base + 35));
    const value = decodeAsciiReplace(stage.subarray(base + 35, base + 50));
    return [label, value];
  }

  test_cat_vs_returns_default_identity_and_rejects_writes(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("VS;"), "VS000-000000,0000,stock;");
    // Strictly read-only: any parameter must return ?;
    assert.equal(this.cat("VS1;"), "?;");
    assert.equal(this.cat("VS0;"), "?;");
    // Stock CAT commands continue functioning normally alongside VS;
    assert.equal(this.cat("ID;"), "ID0650;");
  }

  test_menu_18_01_shows_build_code_while_dsp_stays_stock(): void {
    this.assertOnOperatingScreen();
    // Long-press [F] to open the Menu list (stock behavior, no key-bus needed)
    this.longHold("F", { holdMs: 1300, settleMs: 300 });
    assert.ok(this.menuState().open, this.formatScreenDebug());

    // Step MULTI forward from 01-01 (0x00) to 18-01 MAIN (0x9c).
    this.turnMulti(MENU_INDEX_MAIN_VER, { stepMs: 35, settleMs: 250 });
    for (let i = 0; i < 10; i++) {
      const delta = MENU_INDEX_MAIN_VER - this.menuState().index;
      if (delta === 0) break;
      this.turnMulti(delta, { stepMs: 35, settleMs: 150 });
    }
    assert.equal(this.menuState().index, MENU_INDEX_MAIN_VER, this.formatScreenDebug());
    this.advance(200);

    const row = this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
    assert.ok(row >= 0 && row < 4, `unexpected menu cursor row ${row}`);
    const [label, value] = this.#menuRow(row);
    assert.ok(label.includes("18-01"), `expected 18-01 in ${JSON.stringify(label)}`);
    assert.equal(value, "000-000000     ");

    // Next item (18-02 DSP) must continue rendering its stock Vxx-xx version.
    this.turnMulti(1, { settleMs: 180 });
    assert.equal(this.menuState().index, MENU_INDEX_DSP_VER, this.formatScreenDebug());
    const dspRow = this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
    const [dspLabel, dspValue] = this.#menuRow(dspRow);
    assert.ok(dspLabel.includes("18-02"), `expected 18-02 in ${JSON.stringify(dspLabel)}`);
    assert.ok(
      dspValue.startsWith("V"),
      `expected stock DSP version on 18-02, got ${JSON.stringify(dspValue)}`,
    );
  }

  test_version_info_0x71_screen_shows_extended_code(): void {
    this.assertOnOperatingScreen();
    // Trigger stock boot_key_mode_id=5 (0x71 Version Info screen) via stock ZZPE089105;
    this.sim.catWrite("ZZPE089105;");
    this.waitUntil(() => this.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 1)[0] === 0x71, {
      timeoutMs: 3000,
      pollMs: 50,
      description: "0x71 Version Info frame after ZZPE089105;",
    });

    const line1 = decodeAsciiReplace(this.ram(MAIN_VER_INFO_LINE1, 20));
    const line2 = decodeAsciiReplace(this.ram(MAIN_VER_INFO_LINE2, 20));
    const line3 = decodeAsciiReplace(this.ram(MAIN_VER_INFO_LINE3, 20));

    assert.equal(line1, "MAIN:000-000000+0000");
    assert.ok(line2.includes("DSP"), `expected DSP in ${JSON.stringify(line2)}`);
    assert.ok(line3.includes("LCD"), `expected LCD in ${JSON.stringify(line3)}`);
    assert.ok(line3.includes("V01-01"), `expected V01-01 in ${JSON.stringify(line3)}`);
  }
}

export class BuildVersionDocScreenshot extends RadioTestCase {
  static override readonly patches = ["build-version"] as const;

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(BuildVersionDocScreenshot.patches);
    const stamped = Uint8Array.from(main);
    // Stamp realistic example build code (matching README.md) into _bv_menu_slot (0x43000, 10 B).
    stamped.set(Buffer.from("0CB-000003", "ascii"), 0x43000);
    return [stamped, panel];
  }

  #menuRow(row: number): readonly [string, string] {
    const stage = this.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385);
    assert.equal(stage[0], 0x40, `expected 0x40 menu frame, got 0x${stage[0].toString(16)}`);
    const base = 1 + 182 + 2 + row * 50;
    const label = decodeAsciiReplace(stage.subarray(base, base + 35));
    const value = decodeAsciiReplace(stage.subarray(base + 35, base + 50));
    return [label, value];
  }

  testDocScreenshot(): void {
    // Seed saved menu cursor to 18-01 MAIN so opening Menu lands directly on 18-01.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = MENU_INDEX_MAIN_VER;
    fram[0x0157] = 1;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: 1300, settleMs: 300 });
    assert.equal(this.menuState().index, MENU_INDEX_MAIN_VER, this.formatScreenDebug());
    const row = this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
    const [label, value] = this.#menuRow(row);
    assert.ok(label.includes("18-01"));
    assert.equal(value, "0CB-000003     ");
    this.captureScreenshot("build-version");
  }
}
