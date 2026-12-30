/** Real-firmware dual-MCU acceptance tests for patches/dynamic-power (TOOL:PWR). */

import assert from "node:assert/strict";
import { OP_OFF_TOAST_CENTER, RadioTestCase } from "../../tools/acceptance.ts";

const FRAM_FAV_BASE = 0x5800;
const FRAM_SM_BASE = 0x5804;
const FRAM_SKP_OVERRIDES = 0x5bb4;
const POWER_REGS = 0xff8dcc; // 16-01..16-06 live watt bytes (6 B)

const BUCKETS: readonly (readonly [string, string, string, string, string, number])[] = [
  // [freqCat, modeCat, menuId, previewTitle, autoToastTitle, slotIdx]
  ["FA014200000;", "MD02;", "16-01", "HF SSB PWR", "AUTO:HF SSB", 0],
  ["FA007150000;", "MD05;", "16-02", "HF AM PWR", "AUTO:HF AM", 1],
  ["FA014060000;", "MD03;", "16-03", "HF PWR", "AUTO:HF OTHER", 2],
  ["FA014074000;", "MD0C;", "16-03", "HF PWR", "AUTO:HF OTHER", 2],
  ["FA050125000;", "MD02;", "16-04", "50M SSB PWR", "AUTO:50M SSB", 3],
  ["FA050400000;", "MD05;", "16-05", "50M AM PWR", "AUTO:50M AM", 4],
  ["FA050090000;", "MD03;", "16-06", "50M PWR", "AUTO:50M OTHER", 5],
  ["FA052525000;", "MD04;", "16-06", "50M PWR", "AUTO:50M OTHER", 5],
];

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

export class DynamicPowerFullStackTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "function-pages",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
    "dynamic-power",
  ] as const;

  #setBandMode(freqCmd: string, modeCmd: string): void {
    assert.equal(this.cat(freqCmd, { waitMs: 150 }), "", freqCmd);
    assert.equal(this.cat(modeCmd, { waitMs: 150 }), "", modeCmd);
  }

  #assertLivePower(title: string, watts: number): void {
    this.assertOnOperatingScreen();
    this.assertToast(title, { board: "panel" });
    const pos = OP_OFF_TOAST_CENTER;
    const payload = this.operatingPayload({ board: "panel" });
    const expected = asciiBytes(`${title.padEnd(14, " ")}${`${watts}W`.padEnd(14, " ")}`);
    assert.deepEqual(payload.subarray(pos, pos + 28), expected);
  }

  #assertShiftMultiPower(title: string, watts: number): void {
    this.#assertLivePower(title, watts);
  }

  #setSplitRxTx(rxFreq: string, rxMode: string, txFreq: string, txMode: string): void {
    this.#setBandMode(rxFreq, rxMode);
    assert.equal(this.cat(txFreq, { waitMs: 150 }), "", txFreq);
    assert.equal(this.cat("ST1;", { waitMs: 150 }), "");
    assert.equal(this.cat("SV;", { waitMs: 150 }), "");
    assert.equal(this.cat(txMode, { waitMs: 150 }), "", txMode);
    assert.equal(this.cat("SV;", { waitMs: 150 }), "");
    assert.equal(this.cat("ST;"), "ST1;");
    assert.equal(this.cat("MD0;"), rxMode);
  }

  #stepAndAssertLivePower(
    title: string,
    slot: number,
    expected: Uint8Array,
    options: { steps?: readonly number[]; cursor?: Uint8Array | null } = {},
  ): void {
    const steps = options.steps ?? [-1, -1, 1];
    const cursor = options.cursor ?? null;
    this.#assertLivePower(title, expected[slot]);
    for (const step of steps) {
      this.turnMulti(step);
      expected[slot] = (expected[slot] + step) & 0xff;
      this.#assertLivePower(title, expected[slot]);
      this.assertRam(POWER_REGS, expected);
      if (cursor !== null) {
        this.assertRam(0xff8cd6, cursor);
      }
    }
  }

  #stepAndAssertShiftMultiPower(
    previewTitle: string,
    autoTitle: string,
    slot: number,
    expected: Uint8Array,
    options: { steps?: readonly number[] } = {},
  ): void {
    const steps = options.steps ?? [-1, -1, 1];
    this.hold("F", () => {
      this.assertSubLine(`MLT:${previewTitle}`, { board: "panel" });
      for (const step of steps) {
        this.turnMulti(step);
        expected[slot] = (expected[slot] + step) & 0xff;
        this.#assertShiftMultiPower(autoTitle, expected[slot]);
        this.assertRam(POWER_REGS, expected);
      }
    });
    this.assertOnOperatingScreen();
    this.assertNoToast({ board: "panel" });
  }

  holdKeyInMods(letter: string): void {
    this.sim.keyDown(letter);
    this.advance(1400);
    this.sim.keyUp(letter);
    this.advance(260);
  }

  test_mods_pwr_plain_key_and_fav_resolve_all_six_buckets_and_split(): void {
    // 1. Open MODS -> PWR and bind to plain SSB A (hold A), FAV B (F+B), and Shift MULTI (F+MULTI).
    this.highlightMod("PWR  ");
    this.holdKeyInMods("A");
    this.assertFram(FRAM_SKP_OVERRIDES, new Uint8Array([0x4d, 0, 0xa5, 0xa5 ^ 0xff]));

    this.chord("F", "B", { preMs: 150 });
    this.assertOnOperatingScreen();
    this.assertFram(FRAM_FAV_BASE, new Uint8Array([0x46, 0xcf, 0xa5, 0xca]));

    this.highlightMod("PWR  ");
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertOnOperatingScreen();
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, 0xa5]));

    // Verify plain A shows "PWR" and Shift B shows inverted "PWR".
    this.assertSoftkey(0, "PWR", { board: "panel" });
    this.hold("F", () => {
      this.assertSoftkeys(["DNR", "PWR", "WDH", "PG2"], {
        inverted: [true, true, true, true],
        board: "panel",
      });
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
    });

    // 2. Walk every band/mode bucket and verify plain key, FAV, and Shift MULTI resolve & edit it.
    const expected = Uint8Array.from(this.ram(POWER_REGS, 6));
    for (const [freqCmd, modeCmd, , previewTitle, autoTitle, slot] of BUCKETS) {
      this.#setBandMode(freqCmd, modeCmd);
      // Shift preview shows exact resolved bucket untruncated
      this.hold("F", () => {
        this.assertSubLine(`MLT:${previewTitle}`, { board: "panel" });
      });
      // FAV F+B opens live overlay with AUTO:... title + W suffix
      this.chord("F", "B");
      this.#assertLivePower(autoTitle, expected[slot]);
      this.turnMulti(-1);
      expected[slot] = (expected[slot] - 1) & 0xff;
      this.#assertLivePower(autoTitle, expected[slot]);
      this.assertRam(POWER_REGS, expected);
      this.tap("MULTI");
    }

    // 3. Verify MODS -> PWR direct select & plain P1 A shortcut on 50 MHz CW (16-06).
    this.#setBandMode("FA050090000;", "MD03;");
    this.highlightMod("PWR  ");
    this.tap("MULTI");
    this.#assertLivePower("AUTO:50M OTHER", expected[5]);
    this.turnMulti(-1);
    expected[5] = (expected[5] - 1) & 0xff;
    this.#assertLivePower("AUTO:50M OTHER", expected[5]);
    this.tap("F");

    // 4. Cross-band / cross-mode Split: VFO-A RX 40m CW, VFO-B TX 6m SSB -> edits 16-04 (AUTO:50M SSB)!
    this.#setBandMode("FA007030000;", "MD03;");
    assert.equal(this.cat("FB050125000;", { waitMs: 150 }), "");
    assert.equal(this.cat("ST1;", { waitMs: 150 }), "");
    // Ensure VFO-B is USB by swapping, setting MD02, swapping back.
    assert.equal(this.cat("SV;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 150 }), "");
    assert.equal(this.cat("SV;", { waitMs: 150 }), "");
    // Confirm Split is active with RX=40m CW and TX=6m USB
    assert.equal(this.cat("ST;"), "ST1;");
    assert.equal(this.cat("MD0;"), "MD03;");
    // Invoke FAV F+B: MUST target TX VFO bucket (AUTO:50M SSB, slot 3), leaving HF CW (slot 2) untouched!
    this.hold("F", () => {
      this.assertSubLine("MLT:50M SSB PWR", { board: "panel" });
    });
    this.chord("F", "B");
    this.#assertLivePower("AUTO:50M SSB", expected[3]);
    this.turnMulti(-1);
    expected[3] = (expected[3] - 1) & 0xff;
    this.#assertLivePower("AUTO:50M SSB", expected[3]);
    this.assertRam(POWER_REGS, expected);
    this.tap("MULTI");
    assert.equal(this.cat("ST0;", { waitMs: 150 }), "");

    // 5. CAT FK v1 round-trip across FAV, MULTI,SHIFT, MODEKEYS, and PAGES.
    for (const dest of ["FAV,A", "MULTI,SHIFT", "MODEKEYS,SSBA", "PAGES,P2A"]) {
      this.assertCat(`FK01Q,${dest},TOOL:PWR;`, `FK01Q,${dest},TOOL:PWR,Y;`);
      this.assertCat(`FK01W,${dest},TOOL:PWR;`, `FK01V,${dest},TOOL:PWR;`);
      this.assertCat(`FK01R,${dest};`, `FK01V,${dest},TOOL:PWR;`);
    }
    this.assertCat("FK01A,FAV,A,000;", "FK01A,FAV,A,000,PAGE:MODS,Y,001;");
    this.assertCat("FK01A,FAV,A,001;", "FK01A,FAV,A,001,TOOL:PWR,Y,002;");
    this.assertCat("FK01A,FAV,A,002;", "FK01A,FAV,A,002,END;");
    this.assertCat("FK01A,FAV,A,003;", "FK01E,CURSOR;");
    this.assertCat("FK01A,MULTI,SHIFT,000;", "FK01A,MULTI,SHIFT,000,PAGE:MODS,Y,001;");
    this.assertCat("FK01A,MULTI,SHIFT,001;", "FK01A,MULTI,SHIFT,001,TOOL:PWR,Y,002;");
    this.assertCat("FK01A,MULTI,SHIFT,002;", "FK01A,MULTI,SHIFT,002,END;");
    this.assertCat("FK01A,MULTI,SHIFT,003;", "FK01E,CURSOR;");

    // 6. BIND MODS prompt cancels cleanly on MULTI and binds PAGE:MODS on F+A.
    this.highlightMod("PWR  ");
    this.tap("CLAR");
    assert.deepEqual(this.panelRam(0xff2a1c, 16), asciiBytes("BIND MODS: A B C"));
    const favBefore = Uint8Array.from(this.fram(FRAM_FAV_BASE, 4));
    this.tap("MULTI");
    this.assertFram(FRAM_FAV_BASE, favBefore);
    this.tap("CLAR");
    this.chord("F", "A", { preMs: 150 });
    this.assertOnOperatingScreen();
    this.assertFram(FRAM_FAV_BASE, new Uint8Array([0x46, 0xa0, favBefore[2], favBefore[3]]));
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    this.#setBandMode("FA014230000;", "MD02;");
    this.setMeters({ smeter: 12, settleMs: 180 });
    this.highlightMod("PWR  ");
    this.tap("MULTI");
    this.#assertLivePower("AUTO:HF SSB", 50);
    this.captureScreenshot("dynamic-power");
  }

  test_plain_key_tool_pwr_multi_detent_across_buckets_and_split(): void {
    // Bind TOOL:PWR to plain P1 [A] in SSB via MODS long-hold, and to CW/DATA/FM P1 [A]
    // via CAT FK so tapping plain [A] is exercised across every band/mode bucket and Split.
    this.highlightMod("PWR  ");
    this.holdKeyInMods("A");
    this.longHold("F");
    this.assertOnOperatingScreen();
    this.assertSoftkey(0, "PWR", { board: "panel" });
    for (const slot of ["CWA", "DATAA", "FMA"]) {
      this.assertCat(`FK01W,MODEKEYS,${slot},TOOL:PWR;`, `FK01V,MODEKEYS,${slot},TOOL:PWR;`);
    }

    // Confirm unrelated plain key [C] (NB) and Menu cursor stay untouched throughout.
    this.#setBandMode("FA014200000;", "MD02;");
    assert.equal(this.cat("NL0003;", { waitMs: 150 }), "");
    const nbBefore = this.cat("NL0;");
    const cursor = Uint8Array.from(this.ram(0xff8cd6, 2));
    const expected = Uint8Array.from(this.ram(POWER_REGS, 6));

    for (const [freqCmd, modeCmd, , , autoTitle, slot] of BUCKETS) {
      this.#setBandMode(freqCmd, modeCmd);
      this.assertSoftkey(0, "PWR", { board: "panel" });
      this.tap("A");
      this.#stepAndAssertLivePower(autoTitle, slot, expected, {
        steps: [-1, -1, 1],
        cursor,
      });
      this.tap("MULTI");
      this.assertOnOperatingScreen();
      assert.equal(this.toast({ board: "panel" }), null);
      // Turning MULTI after dismissal must not modify any power register.
      this.turnMulti(1);
      this.assertRam(POWER_REGS, expected);
      if (this.toast({ board: "panel" }) !== null) {
        this.tap("MULTI");
        assert.equal(this.toast({ board: "panel" }), null);
      }
    }

    // Cross-band / cross-mode Split: 40m CW RX / 6m USB TX -> plain [A] edits AUTO:50M SSB (16-04).
    this.#setSplitRxTx("FA007030000;", "MD03;", "FB050125000;", "MD02;");
    this.assertSoftkey(0, "PWR", { board: "panel" });
    this.tap("A");
    this.#stepAndAssertLivePower("AUTO:50M SSB", 3, expected, {
      steps: [-1, -1, 1],
      cursor,
    });
    this.tap("MULTI");
    assert.equal(this.toast({ board: "panel" }), null);
    this.turnMulti(1);
    this.assertRam(POWER_REGS, expected);
    assert.equal(this.cat("ST0;", { waitMs: 150 }), "");

    this.#setBandMode("FA014200000;", "MD02;");
    assert.equal(this.cat("NL0;"), nbBefore);
    this.assertRam(0xff8cd6, cursor);
    this.assertWdtHealthy();
  }

  test_shift_multi_tool_pwr_across_buckets_vfo_swap_and_split(): void {
    // Bind MODS -> PWR explicitly to Shift MULTI via [F]+MULTI.
    this.highlightMod("PWR  ");
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertOnOperatingScreen();
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, 0xa5]));

    const expected = Uint8Array.from(this.ram(POWER_REGS, 6));
    const sixBuckets: readonly (readonly [string, string, string, string, string, number])[] = [
      ["FA014200000;", "MD02;", "16-01", "HF SSB PWR", "AUTO:HF SSB", 0],
      ["FA007150000;", "MD05;", "16-02", "HF AM PWR", "AUTO:HF AM", 1],
      ["FA014060000;", "MD03;", "16-03", "HF PWR", "AUTO:HF OTHER", 2],
      ["FA050125000;", "MD02;", "16-04", "50M SSB PWR", "AUTO:50M SSB", 3],
      ["FA050400000;", "MD05;", "16-05", "50M AM PWR", "AUTO:50M AM", 4],
      ["FA050090000;", "MD03;", "16-06", "50M PWR", "AUTO:50M OTHER", 5],
    ];
    for (const [freqCmd, modeCmd, , previewTitle, autoTitle, slot] of sixBuckets) {
      this.#setBandMode(freqCmd, modeCmd);
      this.#stepAndAssertShiftMultiPower(previewTitle, autoTitle, slot, expected, {
        steps: [-1, -1, 1],
      });
    }

    // Simplex VFO swap (SV;): VFO-A 20m USB <-> VFO-B 6m CW.
    this.#setBandMode("FA014200000;", "MD02;");
    assert.equal(this.cat("ST0;", { waitMs: 150 }), "");
    assert.equal(this.cat("FB050090000;", { waitMs: 150 }), "");
    assert.equal(this.cat("SV;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD03;", { waitMs: 150 }), "");
    assert.equal(this.cat("SV;", { waitMs: 150 }), "");

    this.#stepAndAssertShiftMultiPower("HF SSB PWR", "AUTO:HF SSB", 0, expected, {
      steps: [-1, -1, 1],
    });
    assert.equal(this.cat("SV;", { waitMs: 150 }), "");
    this.#stepAndAssertShiftMultiPower("50M PWR", "AUTO:50M OTHER", 5, expected, {
      steps: [-1, -1, 1],
    });
    assert.equal(this.cat("SV;", { waitMs: 150 }), "");
    this.#stepAndAssertShiftMultiPower("HF SSB PWR", "AUTO:HF SSB", 0, expected, {
      steps: [1],
    });

    // Cross-band / cross-mode Split: 40m CW RX / 6m USB TX -> edits 16-04 (AUTO:50M SSB).
    this.#setSplitRxTx("FA007030000;", "MD03;", "FB050125000;", "MD02;");
    this.#stepAndAssertShiftMultiPower("50M SSB PWR", "AUTO:50M SSB", 3, expected, {
      steps: [-1, -1, 1],
    });
    assert.equal(this.cat("ST0;", { waitMs: 150 }), "");
    this.assertWdtHealthy();
  }

  test_universal_p2_tool_pwr_across_mode_switches(): void {
    // Flip to universal Page 2, bind MODS -> PWR to P2 [A] on-panel, and verify
    // plain [A] stays PWR and resolves the active mode bucket across SSB -> CW -> DATA-U.
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "MODS"], { board: "panel" });
    this.highlightMod("PWR  ");
    this.holdKeyInMods("A");
    this.longHold("F");
    this.assertOnOperatingScreen();
    this.assertSoftkeys(["PWR", "SCP", "MODS"], { board: "panel" });
    this.assertCat("FK01R,PAGES,P2A;", "FK01V,PAGES,P2A,TOOL:PWR;");

    const expected = Uint8Array.from(this.ram(POWER_REGS, 6));
    const modeChecks: readonly (readonly [string, string, string, number])[] = [
      ["FA014200000;", "MD02;", "AUTO:HF SSB", 0],
      ["FA014060000;", "MD03;", "AUTO:HF OTHER", 2],
      ["FA014074000;", "MD0C;", "AUTO:HF OTHER", 2],
    ];
    for (const [freqCmd, modeCmd, title, slot] of modeChecks) {
      this.#setBandMode(freqCmd, modeCmd);
      this.assertSoftkeys(["PWR", "SCP", "MODS"], { board: "panel" });
      this.tap("A");
      this.#stepAndAssertLivePower(title, slot, expected, { steps: [-1, -1, 1] });
      this.tap("MULTI");
      assert.equal(this.toast({ board: "panel" }), null);
    }
    this.assertWdtHealthy();
  }

  test_ptt_aborts_live_pwr_and_blocks_plain_and_shift_multi_during_tx(): void {
    this.#setBandMode("FA014200000;", "MD02;");
    this.highlightMod("PWR  ");
    this.holdKeyInMods("A");
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertOnOperatingScreen();

    const expected = Uint8Array.from(this.ram(POWER_REGS, 6));
    this.tap("A");
    this.#assertLivePower("AUTO:HF SSB", expected[0]);

    // Key PTT mid-overlay: aborts live PWR immediately and blocks turns/re-entry while TXing.
    this.ptt(true);
    assert.notEqual(this.ram(0xff2011)[0] & 0x80, 0);
    this.assertRam(0xff9060, new Uint8Array(4));
    this.turnMulti(-1);
    this.assertRam(POWER_REGS, expected);

    // Plain [A] bound to TOOL:PWR is blocked during TX.
    this.tap("A");
    this.assertRam(0xff9060, new Uint8Array(4));
    this.turnMulti(-1);
    this.assertRam(POWER_REGS, expected);

    // [F]+turn MULTI bound to TOOL:PWR is blocked during TX.
    this.hold("F", () => {
      this.turnMulti(-1);
    });
    this.assertRam(POWER_REGS, expected);

    // Releasing PTT returns to RX without rearming live PWR.
    this.ptt(false);
    this.assertRam(0xff9060, new Uint8Array(4));
    assert.equal(this.toast({ board: "panel" }), null);
    this.turnMulti(-1);
    this.assertRam(POWER_REGS, expected);
    this.assertWdtHealthy();
  }

  test_power_cycle_persists_mods_pwr_bindings_and_edited_watts(): void {
    // Bind TOOL:PWR to P1 SSB [A], FAV [B], Shift MULTI, and P2 [A].
    this.highlightMod("PWR  ");
    this.holdKeyInMods("A");
    this.chord("F", "B", { preMs: 150 });
    this.highlightMod("PWR  ");
    this.chord("F", "MULTI", { preMs: 150 });
    this.chord("F", "CLAR");
    this.highlightMod("PWR  ");
    this.holdKeyInMods("A");
    this.longHold("F");
    this.chord("F", "CLAR"); // back to P1

    const expected = Uint8Array.from(this.ram(POWER_REGS, 6));
    // Edit HF SSB via plain P1 [A]
    this.#setBandMode("FA014200000;", "MD02;");
    this.tap("A");
    this.#stepAndAssertLivePower("AUTO:HF SSB", 0, expected, { steps: [-2] });
    this.tap("MULTI");

    // Edit HF CW via universal P2 [A]
    this.chord("F", "CLAR");
    this.#setBandMode("FA014060000;", "MD03;");
    this.tap("A");
    this.#stepAndAssertLivePower("AUTO:HF OTHER", 2, expected, { steps: [-3] });
    this.tap("MULTI");
    this.chord("F", "CLAR");

    // Edit 6m SSB via FAV [F]+[B]
    this.#setBandMode("FA050125000;", "MD02;");
    this.chord("F", "B");
    this.#stepAndAssertLivePower("AUTO:50M SSB", 3, expected, { steps: [-4] });
    this.tap("MULTI");

    // Edit 6m CW via [F]+turn MULTI
    this.#setBandMode("FA050090000;", "MD03;");
    this.#stepAndAssertShiftMultiPower("50M PWR", "AUTO:50M OTHER", 5, expected, { steps: [-5] });

    this.powerCycle();

    this.assertRam(POWER_REGS, expected);
    this.assertFram(FRAM_FAV_BASE, new Uint8Array([0x46, 0xcf, 0xa5, 0xca]));
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, 0xa5]));
    for (const dest of ["MODEKEYS,SSBA", "PAGES,P2A", "FAV,B", "MULTI,SHIFT"]) {
      this.assertCat(`FK01R,${dest};`, `FK01V,${dest},TOOL:PWR;`);
    }

    // Verify persisted FAV [B] and Shift MULTI preview on 6m CW.
    this.hold("F", () => {
      this.assertSoftkey(1, "PWR", { inverted: true, board: "panel" });
      this.assertSubLine("MLT:50M PWR", { board: "panel" });
    });
    this.chord("F", "B");
    this.#assertLivePower("AUTO:50M OTHER", expected[5]);
    this.tap("MULTI");

    // Switch back to 20m USB and verify persisted plain P1 [A] opens at saved watts.
    this.#setBandMode("FA014200000;", "MD02;");
    this.assertSoftkey(0, "PWR", { board: "panel" });
    this.tap("A");
    this.#assertLivePower("AUTO:HF SSB", expected[0]);
    this.tap("MULTI");
    this.assertWdtHealthy();
  }

  test_menu_edit_leaves_dynamic_power_working(): void {
    this.editMenuSettingAndExit();
    this.#setBandMode("FA014200000;", "MD02;");
    const expected = Uint8Array.from(this.ram(POWER_REGS, 6));
    this.highlightMod("PWR  ");
    this.tap("MULTI");
    this.#stepAndAssertLivePower("AUTO:HF SSB", 0, expected, { steps: [-1, 1] });
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}

/**
 * In multi-tool MODS, [F]+[A] and [F]+MULTI bind every assignable tool cleanly
 * without leaking to stock F-LIST.
 */
export class DynamicPowerMultiToolCoexistenceTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "function-pages",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
    "dual-tx-meter",
    "tx-bus",
    "profiles",
    "menu-bus",
    "swr-meter",
    "quick-tune",
    "dynamic-power",
  ] as const;

  test_all_mods_tools_bind_to_fav_and_shift_multi_without_leaking_flist(): void {
    // Position the hidden stock F-LIST cursor on MON (fid 3, eligible for both FAV
    // and Shift MULTI) so any chord leak into stock F-LIST would write 0xc3 instead of 0xaX.
    this.tap("F");
    this.assertInFlist();
    this.turnMulti(3);
    this.assertRam(0xff8cf2, new Uint8Array([3]));
    this.longHold("F");
    this.assertOnOperatingScreen();

    const tools: readonly (readonly [string, number])[] = [
      ["PROFL", 0xa3],
      ["QTUNE", 0xa1],
      ["PWR  ", 0xa5],
    ];
    for (const [label, code] of tools) {
      this.highlightMod(label);
      this.chord("F", "A", { preMs: 150 });
      this.assertOnOperatingScreen();
      this.assertFram(FRAM_FAV_BASE, new Uint8Array([0x46, code, 0xc5, 0xca]));
      assert.equal(this.dsp().txActive, false, label);

      this.highlightMod(label);
      this.chord("F", "MULTI", { preMs: 150 });
      this.assertOnOperatingScreen();
      this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, code]));
      assert.equal(this.dsp().txActive, false, label);
    }

    this.assertWdtHealthy();
  }
}

/**
 * If dynamic-power is removed after saving 0xa5 on a plain key, it shows N/A
 * and stays inert.
 */
export class DynamicPowerRemovedTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "function-pages",
    "menu-favorites",
    "softkey-pages",
  ] as const;

  test_removed_dynamic_power_shows_na_on_plain_key_and_reads_tool_pwr(): void {
    // First initialize hybrid SKP FRAM header (0x5BA0), then plant a saved
    // 0xa5 (TOOL:PWR) override as if dynamic-power had been installed earlier.
    this.chord("F", "CLAR");
    this.chord("F", "CLAR");
    const image = Uint8Array.from(this.sim.framBytes());
    image.set([0x4d, 0, 0xa5, 0xa5 ^ 0xff], FRAM_SKP_OVERRIDES);
    this.sim.loadFram(image);
    this.powerCycle();
    this.assertSoftkey(0, "N/A", { board: "panel" });
    this.tap("A");
    this.assertOnOperatingScreen();
    this.assertNoToast();
    this.assertCat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,TOOL:PWR;");
    this.assertCat("FK01Q,MODEKEYS,SSBA,TOOL:PWR;", "FK01Q,MODEKEYS,SSBA,TOOL:PWR,N;");
    this.assertCat("FK01Q,FAV,A,TOOL:PWR;", "FK01Q,FAV,A,TOOL:PWR,Y;");
    this.assertWdtHealthy();
  }
}

/** Without menu-favorites (FPW1 absent), TOOL:PWR falls back to stock Menu browse. */
export class DynamicPowerFallbackTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "softkey-pages",
    "dynamic-power",
  ] as const;

  test_mods_and_plain_key_fallback_to_menu_browse_without_favorites(): void {
    assert.equal(this.cat("FA050090000;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD03;", { waitMs: 150 }), "");
    // Bind PWR to plain CW A (slot 3) from MODS
    this.highlightMod("PWR  ");
    this.sim.keyDown("A");
    this.advance(1400);
    this.sim.keyUp("A");
    this.advance(260);
    this.longHold("F");
    this.assertSoftkey(0, "PWR", { board: "panel" });

    // Tapping plain A opens stock Menu browse on 16-06 (50M PWR)
    this.tap("A");
    this.assertInMenu("16-06", { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();

    // Selecting MODS -> PWR on HF AM opens stock Menu browse on 16-02
    assert.equal(this.cat("FA007150000;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD05;", { waitMs: 150 }), "");
    this.highlightMod("PWR  ");
    this.tap("MULTI");
    this.assertInMenu("16-02", { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}
