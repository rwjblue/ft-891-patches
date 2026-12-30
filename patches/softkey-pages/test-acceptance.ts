/** Acceptance tests for patches/softkey-pages on the full dual-MCU simulator. */

import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import {
  MAIN_SOFT_KEY_ASSIGNMENTS,
  EmbeddedMainTestCase,
  RadioTestCase,
  ReportedMainTestCase,
  applyRegionChecked,
  lcdRegionDiffCount,
  type AcceptanceSession,
  type ContractOverlaySpec,
} from "../../tools/acceptance.ts";
import { ROOT, binutilsDir, linkTarget, readSpec } from "../../tools/patchbuild.ts";
import { parseToml } from "../../tools/toml.ts";

interface FkVectors {
  readonly bindings: ReadonlyArray<readonly [string, string, string, string, string, string]>;
  readonly blocked: { readonly request: string; readonly error: string };
}

interface StockActions {
  readonly menu_counts: readonly number[];
  readonly functions: Readonly<Record<string, number>>;
}

const FIXTURES = join(ROOT, "tests", "fixtures", "fk-v1");
const MENU_PROBE = join(ROOT, "tests", "acceptance", "menu-probe", "fixture.toml");
const VECTORS = JSON.parse(readFileSync(join(FIXTURES, "vectors.json"), "utf8")) as FkVectors;
const STOCK = (parseToml(readFileSync(join(FIXTURES, "actions.toml"), "utf8")) as {
  stock: StockActions;
}).stock;

const FRAM_SKP_BASE = 0x5ba0;
const LEGACY_V1_BASE = 0x5807;
const LEGACY_V1_OVERRIDES = 0x5b80;
const LEGACY_MK_BASE = 0x5600;

// Hybrid 2.0 override records: 15 slots x 4 B at 0x5BB4..0x5BEF
// (0..2 SSB, 3..5 CW, 6..8 DATA, 9..11 FM, 12..14 P2).
const OVERRIDES = 0x5bb4;
const BANK_TAG: Readonly<Record<string | number, string>> = {
  1: "SSB",
  2: "P2 ",
  SSB: "SSB",
  CW: "CW ",
  DATA: "DAT",
  FM: "FM ",
  P2: "P2 ",
};
const BANK_BASE: Readonly<Record<string | number, number>> = {
  1: 0,
  2: 12,
  SSB: 0,
  CW: 3,
  DATA: 6,
  FM: 9,
  P2: 12,
};

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function concatBytes(...parts: readonly Uint8Array[]): Uint8Array {
  const total = parts.reduce((sum, p) => sum + p.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

function filledBytes(length: number, value: number): Uint8Array {
  return new Uint8Array(length).fill(value);
}

function containsBytes(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

function countBytes(haystack: Uint8Array, needle: Uint8Array): number {
  if (needle.length === 0) return 0;
  const buf = Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength);
  const target = Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength);
  let count = 0;
  let idx = 0;
  while (true) {
    const found = buf.indexOf(target, idx);
    if (found < 0) break;
    count += 1;
    idx = found + needle.length;
  }
  return count;
}

function record(slot: number, index: number): Uint8Array {
  return new Uint8Array([0x4b, slot, index, index ^ 0xff]);
}

function hybridHeader(
  activePage: number,
  ssb: readonly number[] | Uint8Array,
  options: {
    cw?: readonly number[] | Uint8Array;
    data?: readonly number[] | Uint8Array;
    fm?: readonly number[] | Uint8Array;
    p2?: readonly number[] | Uint8Array;
  } = {},
): Uint8Array {
  const cw = options.cw ?? ssb;
  const data = options.data ?? ssb;
  const fm = options.fm ?? ssb;
  const p2 = options.p2 ?? [4, 13, 7];
  return new Uint8Array([
    0x48,
    activePage,
    ...ssb,
    ...cw,
    ...data,
    ...fm,
    ...p2,
    0xff,
    0xff,
    0xff,
  ]);
}

// Shared NumberedKeys mixin helpers
function assertHeader(tc: RadioTestCase, group: string): void {
  const row = tc.ram(0xff8cd7)[0];
  assert.ok(row < 4);
  assert.deepEqual(tc.panelRam(0xff2a91 + row * 50, 10), asciiBytes(group));
}

function bindNumberedKey(tc: RadioTestCase, bank: number | string, letter: string): void {
  const tag = BANK_TAG[bank];
  const slot = BANK_BASE[bank] + "ABC".indexOf(letter);
  const before = Uint8Array.from(tc.fram(OVERRIDES, 60));
  const index = tc.menuState().index;
  const original = Uint8Array.from(tc.lcd());
  tc.tap(letter);
  assertHeader(tc, `${tag} ${letter}?${letter}=OK`);
  tc.assertLcdChanged(original, { region: [98, 0, 62, 9] });
  tc.assertFram(OVERRIDES, before);
  tc.tap(letter);
  assertHeader(tc, `${tag} ${letter} DONE`);
  tc.assertInMenu(index, { editing: false });
  const expected = Uint8Array.from(before);
  expected.set(record(slot, index), 4 * slot);
  tc.assertFram(OVERRIDES, expected);
}

function runAllSixPlainSlotsAndStockReplacement(tc: RadioTestCase): void {
  const patches = (tc.constructor as typeof RadioTestCase).patches;
  const image = Uint8Array.from(tc.sim.framBytes());
  image[0x156] = 0x84; // saved numbered Menu cursor
  tc.sim.loadFram(image);
  tc.powerCycle();
  const original = Uint8Array.from(tc.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
  tc.longHold("F", { holdMs: 2250 });
  tc.assertInMenu("16-01", { editing: false });
  for (const page of [1, 2]) {
    for (const letter of ["A", "B", "C"]) {
      bindNumberedKey(tc, page, letter);
      if (page === 1 || letter !== "C") {
        tc.turnMulti(1);
      }
    }
    tc.tap("F");
    if (page === 1) {
      tc.assertSoftkeys(["HSP", "AMP", "HFP"], { board: "panel" });
      tc.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, original);
      tc.chord("F", "CLAR");
      tc.longHold("F", { holdMs: 2250 });
      tc.assertInMenu("16-04", { editing: false });
    }
  }
  tc.assertSoftkeys(["6SP", "6AP", "6PW"], { board: "panel" });
  tc.assertRam(0xff8dcc, new Uint8Array([50, 25, 50, 50, 25, 50]));
  tc.powerCycle();
  tc.assertSoftkeys(["6SP", "6AP", "6PW"], { board: "panel" });
  tc.tap("C");
  if (patches.includes("menu-favorites")) {
    tc.assertToast("50M PWR", { board: "panel" });
    tc.assertToast("50W", { board: "panel" });
  } else {
    tc.assertInMenu("16-06", { editing: false });
  }
  tc.tap("F");
  for (let i = 0; i < 3; i++) {
    const letter = "ABC"[i];
    // Watch the actual record, not just a change of label.
    tc.tap("F");
    tc.assertInFlist();
    tc.longHold(letter);
    tc.assertOnOperatingScreen();
    tc.assertFram(OVERRIDES + 4 * (12 + i), filledBytes(4, 0xff));
    tc.assertSoftkey(i, "TNR", { board: "panel" });
  }
  tc.powerCycle();
  tc.assertSoftkeys(["TNR", "TNR", "TNR"], { board: "panel" });
  tc.chord("F", "CLAR");
  tc.assertSoftkeys(["HSP", "AMP", "HFP"], { board: "panel" });
  tc.tap("B");
  if (patches.includes("menu-favorites")) {
    tc.assertToast("HF AM PWR", { board: "panel" });
    tc.assertToast("25W", { board: "panel" });
  } else {
    tc.assertInMenu("16-02", { editing: false });
  }
  tc.assertWdtHealthy();
}

function runPromptCancelsAndDoesNotCaptureAnEdit(tc: RadioTestCase): void {
  tc.longHold("F", { holdMs: 2250 });
  const before = Uint8Array.from(tc.fram(OVERRIDES, 60));
  tc.advance(1000);
  assertHeader(tc, "SSB: A B C");
  tc.tap("C", { holdMs: 70, settleMs: 60 });
  tc.tap("C", { holdMs: 70, settleMs: 260 });
  tc.assertFram(OVERRIDES, before);
  assertHeader(tc, "SSB C?C=OK");
  tc.advance(2700);
  tc.tap("C");
  assertHeader(tc, "SSB C?C=OK");
  tc.turnMulti(1);
  tc.turnMulti(-1);
  tc.tap("C");
  assertHeader(tc, "SSB C?C=OK");
  tc.tap("B");
  assertHeader(tc, "SSB B?B=OK");
  tc.tap("MULTI");
  tc.assertInMenu("01-01", { editing: true });
  tc.tap("B");
  tc.assertFram(OVERRIDES, before);
  tc.assertWdtHealthy();
}

// Shared CurrentPage mixin helper
function runSameAssignmentsStillShowCurrentPageAfterRestart(tc: RadioTestCase): void {
  // Seed a 2.0 hybrid bank with identical P1/P2 assignments and check P1/P2 badge.
  const keys = Uint8Array.from(tc.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
  const fram = Uint8Array.from(tc.sim.framBytes());
  fram.set(hybridHeader(0, keys, { p2: keys }), FRAM_SKP_BASE);
  tc.sim.loadFram(fram);
  tc.powerCycle();
  const labels = tc
    .softkeys({ board: "panel" })
    .slice(0, 3)
    .map(k => k.label);

  const checkPage = (page: number): Uint8Array => {
    tc.assertOnOperatingScreen();
    tc.assertSoftkeys([...labels, "CLA"], { board: "panel" });
    tc.assertFram(FRAM_SKP_BASE, hybridHeader(page - 1, keys, { p2: keys }));
    const badge = concatBytes(new Uint8Array([0xa0]), asciiBytes(page === 1 ? "P1 " : "P2 "));
    assert.deepEqual(tc.operatingPayload({ board: "panel" }).subarray(72, 76), badge);
    const screen = Uint8Array.from(tc.lcd());
    tc.hold("F", () => {
      assert.deepEqual(tc.operatingPayload({ board: "panel" }).subarray(72, 76), badge);
      tc.assertSoftkey(3, `PG${3 - page}`, { inverted: true, board: "panel" });
    });
    tc.assertLcdUnchanged(screen);
    return screen;
  };

  const first = checkPage(1);
  tc.chord("F", "CLAR");
  const second = checkPage(2);
  // Only the digit changes on the real 160x48 PANEL framebuffer.
  const digit = lcdRegionDiffCount(first, second, { region: [10, 33, 5, 5] });
  assert.ok(digit > 0);
  assert.equal(lcdRegionDiffCount(first, second), digit);
  tc.powerCycle();
  assert.deepEqual(checkPage(2), second);
  tc.chord("F", "CLAR");
  assert.deepEqual(checkPage(1), first);
}

export class EmbeddedKeys extends EmbeddedMainTestCase {
  test_all_six_plain_slots_and_stock_replacement(): void {
    runAllSixPlainSlotsAndStockReplacement(this);
  }

  test_prompt_cancels_and_does_not_capture_an_edit(): void {
    runPromptCancelsAndDoesNotCaptureAnEdit(this);
  }

  test_plain_hfp_width_and_shared_key_across_pages_and_restart(): void {
    this.assertCat("VS;", EmbeddedMainTestCase.vsReply, { waitMs: 500 });
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(0x86);
    this.assertInMenu("16-03", { editing: false });
    const shared = Uint8Array.from(this.fram(0x5800, 4));
    bindNumberedKey(this, 1, "A");
    this.tap("F");
    this.assertSoftkeys(["HFP", "SFT", "DNF", "CLA"], { board: "panel" });
    this.assertRam(0xff8dcc, new Uint8Array([50, 25, 50]));
    const focus = Uint8Array.from(this.ram(0xff8ced, 4));
    this.tap("A");
    this.assertOnOperatingScreen();
    this.assertToast("HF PWR", { board: "panel" });
    this.assertToast("50W", { board: "panel" });
    this.assertCat("EX1603;", "EX1603050;");
    this.turnMulti(-1);
    this.assertToast("49W", { board: "panel" });
    this.assertCat("EX1603;", "EX1603049;");
    this.assertCat("PC;", "PC050;");
    this.tap("MULTI");
    this.assertRam(0xff8ced, focus);
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "NAR", "CLA"], { board: "panel" });
    this.powerCycle();
    this.assertSoftkeys(["SPL", "SCP", "NAR", "CLA"], { board: "panel" });
    this.chord("F", "C");
    assert.notEqual(this.ram(0xff2031)[0] & 8, 0);
    this.tap("F");
    this.hold("F", () => {
      this.assertSoftkeys(["DNR", "IPO", "WDH", "PG1"], {
        inverted: [true, true, true, true],
        board: "panel",
      });
    });
    this.chord("F", "A");
    assert.equal(this.cat("NR0;"), "NR01;");
    this.tap("F");
    this.chord("F", "CLAR");
    this.powerCycle();
    this.assertSoftkey(0, "HFP", { board: "panel" });
    this.tap("A");
    this.assertToast("49W", { board: "panel" });
    this.tap("F");
    this.chord("F", "A");
    assert.equal(this.cat("NR0;"), "NR00;");
    this.assertFram(0x5800, shared);
    this.assertWdtHealthy();
  }

  test_long_hold_preserves_shift_gesture_even_after_a_preview(): void {
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(0x62);
    this.tap("A");
    assertHeader(this, "SSB A?A=OK");
    this.longHold("A", { holdMs: 1250 });
    this.assertFram(0x5800, new Uint8Array([0x46, 0x62, 0xc5, 0xca]));
    this.assertFram(OVERRIDES, filledBytes(60, 0xff));
    this.tap("F");
    this.chord("F", "A");
    this.assertToast("SSB BFO", { board: "panel" });
    this.assertToast("AUTO", { board: "panel" });
    this.assertWdtHealthy();
  }

  test_restoring_the_same_underlying_function_and_focus(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    const keys = [9, 13, 8];
    image.set(hybridHeader(0, keys), FRAM_SKP_BASE);
    image.set(record(0, 0x86), OVERRIDES);
    this.sim.loadFram(image);
    this.powerCycle();
    this.tap("C"); // NB, then close the box; retain normal C focus
    this.tap("F");
    const focus = Uint8Array.from(this.ram(0xff8ced, 4));
    assert.equal(focus[0] & 3, 2);
    this.tap("A");
    this.assertToast("HF PWR", { board: "panel" });
    this.tap("MULTI");
    this.assertRam(0xff8ced, focus);
    this.tap("F");
    this.assertInFlist();
    this.turnMulti(9); // SFT was already underneath the menu key
    this.longHold("A");
    this.assertSoftkey(0, "SFT", { board: "panel" });
    this.assertFram(OVERRIDES, filledBytes(4, 0xff));
    this.powerCycle();
    this.assertSoftkey(0, "SFT", { board: "panel" });
    this.assertWdtHealthy();
  }

  test_tx_never_recalls_or_dispatches_the_hidden_key(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    const keys = Uint8Array.from(this.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
    image.set(hybridHeader(0, keys), FRAM_SKP_BASE);
    image.set(concatBytes(record(0, 0x84), record(1, 0x0c)), OVERRIDES);
    this.sim.loadFram(image);
    this.powerCycle();
    this.cat("FA014200000;");
    this.ptt(true);
    assert.notEqual(this.ram(0xff2011)[0] & 0x80, 0);
    this.tap("A");
    this.tap("B");
    this.turnMulti(-1);
    this.assertRam(0xff9060, new Uint8Array(4));
    assert.equal(this.menuState().open, false);
    assert.equal(this.ram(0xff202b)[0] & 2, 0); // no underlying scope
    this.ptt(false);
    this.assertCat("PC;", "PC050;");
    this.tap("A");
    this.assertToast("HF SSB PWR", { board: "panel" });
    this.ptt(true);
    this.assertRam(0xff9060, new Uint8Array(4));
    this.ptt(false);
    this.assertWdtHealthy();
  }

  test_direct_menu_edit_exit_keeps_plain_menu_pin_and_mods_working(): void {
    // Bind 16-01 (0x84) to SSB P1 [A] so plain [A] opens live HF SSB PWR.
    const image = Uint8Array.from(this.sim.framBytes());
    const keys = Uint8Array.from(this.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
    image.set(hybridHeader(0, keys), FRAM_SKP_BASE);
    image.set(record(0, 0x84), OVERRIDES);
    this.sim.loadFram(image);
    this.powerCycle();

    // 1. Enter Menu edit and exit directly via B without editing -> leaves 0x04 on RX.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    this.tap("B");
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff2023)[0], 0x04);

    // Plain pinned Menu key [A] must still recall the live power overlay.
    this.tap("A");
    this.assertToast("HF SSB PWR", { board: "panel" });
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });

    // 2. Enter Menu edit, turn MULTI (+1 -> sticky bit 1), then exit directly via F
    //    without pressing MULTI -> leaves 0x06 on RX.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    this.turnMulti(1);
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff2023)[0], 0x06);

    // Both plain pinned Menu key [A] and Page 2 MODS [C] (when function-pages is loaded) work.
    this.tap("A");
    this.assertToast("HF SSB PWR", { board: "panel" });
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });

    if ((this.constructor as typeof RadioTestCase).patches.includes("function-pages")) {
      this.chord("F", "CLAR");
      this.assertSoftkeys(["SPL", "SCP", "MODS"], { board: "panel" });
      this.tap("C");
      assert.deepEqual(this.panelRam(0xff2a1c, 4), asciiBytes("MODS"));
      this.longHold("F");
      this.assertOnOperatingScreen();
    }
    this.assertWdtHealthy();
  }
}

export class ReportedPageTests extends ReportedMainTestCase {
  test_same_assignments_still_show_current_page_after_restart(): void {
    runSameAssignmentsStillShowCurrentPageAfterRestart(this);
  }
}

export class SoftkeyPagesAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["key-bus", "softkey-pages"] as const;

  test_same_assignments_still_show_current_page_after_restart(): void {
    runSameAssignmentsStillShowCurrentPageAfterRestart(this);
  }

  test_all_six_plain_slots_and_stock_replacement(): void {
    runAllSixPlainSlotsAndStockReplacement(this);
  }

  test_prompt_cancels_and_does_not_capture_an_edit(): void {
    runPromptCancelsAndDoesNotCaptureAnEdit(this);
  }

  test_fk_pages_without_handler(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    this.assertCat("FK01C,00;", "?;");
    this.assertCat("FK01W,PAGES,P1A,MENU:1603;", "?;");
    assert.deepEqual(this.sim.framBytes(), image);
  }

  test_without_live_handler_and_with_invalid_neighbors(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    const keys = Uint8Array.from(this.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
    image.set(hybridHeader(0, keys), FRAM_SKP_BASE);
    image.set(
      concatBytes(record(0, 0x86), record(0, 0x84), new Uint8Array([0x4b, 0x02, 0x86, 0x00])),
      OVERRIDES,
    );
    this.sim.loadFram(image);
    this.powerCycle();
    this.assertSoftkeys(["HFP", "SFT", "DNF"], { board: "panel" });
    this.tap("A");
    this.assertInMenu("16-03", { editing: false });
    this.turnMulti(-1);
    this.assertInMenu("16-02", { editing: false });
    this.assertRam(0xff8dcc, new Uint8Array([50, 25, 50]));
    this.assertFram(OVERRIDES, image.subarray(OVERRIDES, OVERRIDES + 12));
    this.assertWdtHealthy();
  }

  test_shift_preview_and_page_toggle_between_page1_and_page2(): void {
    this.assertOnOperatingScreen();
    const page1Labels = this.softkeys()
      .slice(0, 3)
      .map(k => k.label);
    assert.deepEqual(page1Labels, ["WDH", "SFT", "DNF"]);

    // On Page 1, holding [F] previews inverted "PG2" above [CLAR].
    this.hold(
      "F",
      () => {
        this.assertSoftkey(3, "PG2", { inverted: true });
        this.assertSoftkey(3, "PG2", { inverted: true, board: "panel" });
      },
      { holdMs: 560 },
    );

    // [F] + [CLAR] flips to Page 2 default soft keys: SPL, SCP, NAR (no FPA1).
    this.chord("F", "CLAR");
    this.assertOnOperatingScreen();
    this.assertSoftkeys(["SPL", "SCP", "NAR"]);
    this.assertSoftkeys(["SPL", "SCP", "NAR"], { board: "panel" });

    // On Page 2, holding [F] previews inverted "PG1" above [CLAR].
    this.hold("F", () => {
      this.assertSoftkey(3, "PG1", { inverted: true });
    });

    // Flipping back restores the original Page 1 soft keys.
    this.chord("F", "CLAR");
    this.assertOnOperatingScreen();
    this.assertSoftkeys(page1Labels);
  }

  testDocScreenshot(): void {
    this.cat("FA014230000;MD02;");
    this.setMeters({ smeter: 12, settleMs: 800 });
    this.assertOnOperatingScreen();
    this.assertSoftkeys(["WDH", "SFT", "DNF"], { board: "panel" });
    const p1Fb = Uint8Array.from(this.lcd());

    let shiftFb!: Uint8Array;
    this.hold(
      "F",
      () => {
        this.assertSoftkey(3, "PG2", { inverted: true, board: "panel" });
        shiftFb = Uint8Array.from(this.lcd());
      },
      { holdMs: 560 },
    );

    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "NAR"], { board: "panel" });
    const p2Fb = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("softkey-pages", [
      { fb: p1Fb, label: "Page 1 (P1)" },
      { fb: shiftFb, label: "Hold [F] (PG2 preview)" },
      { fb: p2Fb, label: "Page 2 (P2)" },
    ]);
  }

  test_status_and_scope_do_not_accumulate_page_badges(): void {
    this.chord("F", "CLAR");
    this.assertSoftkey(1, "SCP");
    this.tap("B");
    this.advance(500);
    assert.notEqual(this.ram(0xff202b)[0] & 2, 0);
    // Scope can reuse the previous RX payload across multiple frames.
    assert.ok(
      countBytes(
        this.operatingPayload({ board: "panel" }).subarray(56, 76),
        new Uint8Array([0xa0, 0x50]),
      ) <= 1,
    );
  }

  test_monitor_badge_and_f_list(): void {
    this.chord("F", "CLAR");
    this.tap("F");
    this.turnMulti(3); // MON
    this.longHold("C");
    this.tap("C");
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(68, 76),
      concatBytes(
        new Uint8Array([0xc0]),
        asciiBytes("MON"),
        new Uint8Array([0xa0]),
        asciiBytes("P2 "),
      ),
    );
    this.tap("F"); // close MON
    this.tap("F"); // open F-LIST
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(68, 76),
      concatBytes(new Uint8Array([0xc0]), asciiBytes("MON"), new Uint8Array(4)),
    );
  }

  test_active_page_persists_across_power_cycle(): void {
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "NAR"]);
    // FRAM header: magic 'H' (0x48), active_page = 1.
    this.assertFram(FRAM_SKP_BASE, new Uint8Array([0x48, 0x01]));

    this.powerCycle();
    this.assertSoftkeys(["SPL", "SCP", "NAR"]);
    this.hold("F", () => {
      this.assertSoftkey(3, "PG1", { inverted: true });
    });
  }

  test_tx_started_while_f_held_blocks_page_flip(): void {
    this.cat("FA014200000;MD02;");
    const beforeSkp = Uint8Array.from(this.fram(FRAM_SKP_BASE, 80));
    const beforeStock = Uint8Array.from(this.fram(0x16e, 3));
    this.hold("F", () => {
      this.ptt();
      assert.notEqual(this.ram(0xff2011)[0] & 0x80, 0);
      assert.ok(
        !containsBytes(
          this.operatingPayload({ board: "panel" }).subarray(56, 76),
          new Uint8Array([0xa0, 0x50]),
        ),
      );
      this.tap("CLAR");
    });
    this.ptt(false);
    assert.deepEqual(
      [this.fram(FRAM_SKP_BASE, 80), this.fram(0x16e, 3)],
      [beforeSkp, beforeStock],
    );
  }

  test_version_info_blocks_key_bus_preview_and_chord(): void {
    // Isolate Version Info from the normal menu guard (which also blocks Shift).
    const before = Uint8Array.from(this.fram(FRAM_SKP_BASE, 80));
    this.pokeMainRam(0xff2045, new Uint8Array([this.ram(0xff2045)[0] | 2]));
    this.hold("F", () => {
      assert.notEqual(this.ram(0xff2045)[0] & 2, 0);
      assert.notEqual(this.softkeys()[3].label, "PG2");
      this.tap("CLAR");
    });
    assert.deepEqual(this.fram(FRAM_SKP_BASE, 80), before);
  }

  test_page_flip_closes_width_bar(): void {
    this.assertSoftkey(0, "WDH");
    this.tap("A");
    assert.notEqual(this.ram(0xff2031)[0] & 8, 0);
    assert.notDeepEqual(this.ram(0xff247e, 2), new Uint8Array(2));
    const timer = Uint8Array.from(this.ram(0xff247e, 2));
    this.tap("F"); // stock dismisses the bar on the first press
    this.hold("F", () => {
      this.assertSoftkey(3, "PG2", { inverted: true });
      // Re-arm the auxiliary bar between the two keys of the chord.
      this.pokeMainRam(0xff247e, timer);
      this.pokeMainRam(0xff2031, new Uint8Array([this.ram(0xff2031)[0] | 8]));
      this.tap("CLAR");
    });
    this.assertFram(FRAM_SKP_BASE, new Uint8Array([0x48, 1]));
    assert.equal(this.ram(0xff2031)[0] & 8, 0);
    this.assertRam(0xff247e, new Uint8Array(2));
  }

  test_plain_clar_remains_stock_and_does_not_flip_pages(): void {
    const page1Labels = this.softkeys()
      .slice(0, 3)
      .map(k => k.label);
    this.tap("CLAR");
    this.assertOnOperatingScreen();
    this.assertSoftkeys([...page1Labels, "CLA"], { board: "panel" });
    const payload = this.operatingPayload({ board: "panel" });
    assert.notEqual(payload[6] & 0x80, 0);
    assert.deepEqual(
      payload.subarray(72, 76),
      concatBytes(new Uint8Array([0xa0]), asciiBytes("P1 ")),
    );
  }

  test_per_mode_page1_switching_and_universal_page2_immunity(): void {
    // Seed distinct banks for SSB, CW, DATA, FM and universal P2.
    // 9=SFT, 13=SCP, 8=NB; 0=TNR, 20=KEY/BK-IN(24=BKI), 18=MOX;
    // 10=WDH, 15=DNR, 3=MON; 1=VOX, 4=SPL, 2=DMR
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(
      hybridHeader(0, [9, 13, 8], {
        cw: [20, 22, 23],
        data: [10, 11, 12],
        fm: [0, 1, 4],
        p2: [10, 15, 3],
      }),
      FRAM_SKP_BASE,
    );
    // Put a CW-only Menu override on CW A (slot 3 -> 16-03 HFP).
    image.set(record(3, 0x86), OVERRIDES + 12);
    this.sim.loadFram(image);
    this.powerCycle();

    // Boot in SSB: SSB P1 active.
    this.cat("MD02;");
    this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([9, 13, 8]));
    this.assertSoftkeys(["SFT", "SCP", "NB"], { board: "panel" });

    // Switch to CW -> immediate CW P1 bank + CW A Menu label HFP!
    this.cat("MD03;");
    this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([20, 22, 23]));
    this.assertSoftkey(0, "HFP", { board: "panel" });
    // Menu browse hint in CW says "CW:  A B C".
    this.longHold("F", { holdMs: 2250 });
    this.advance(1000);
    assertHeader(this, "CW:  A B C");
    this.tap("F");

    // Switch to DATA-U -> DATA P1 bank (no CW override leaks!).
    this.cat("MD0C;");
    this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([10, 11, 12]));
    this.assertSoftkeys(["WDH", "NCH", "MTR"], { board: "panel" });

    // Switch to FM -> FM P1 bank.
    this.cat("MD04;");
    this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([0, 1, 4]));
    this.assertSoftkeys(["TNR", "VOX", "SPL"], { board: "panel" });

    // Flip to universal Page 2, then cycle modes: Page 2 MUST stay active!
    this.chord("F", "CLAR");
    this.assertSoftkeys(["WDH", "DNR", "MON"], { board: "panel" });
    for (const cmd of ["MD02;", "MD03;", "MD0C;", "MD01;"]) {
      this.cat(cmd);
      this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([10, 15, 3]));
      this.assertSoftkeys(["WDH", "DNR", "MON"], { board: "panel" });
    }

    // Flip back to Page 1 while in LSB (class 0): loads SSB P1, NOT FM!
    this.chord("F", "CLAR");
    this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([9, 13, 8]));
    this.assertSoftkeys(["SFT", "SCP", "NB"], { board: "panel" });
    this.assertWdtHealthy();
  }

  test_nondestructive_migration_from_v1_and_modekeys(): void {
    // 1) Migrate from softkey-pages 1.x (0x5807 + 0x5B80) without writing 0x5BA0,
    //    preserving an unflipped F-LIST edit (stock FRAM 0x16E..0x170) on active P1.
    const v1Bank = new Uint8Array([0x50, 0, 0, 1, 4, 10, 15, 3]); // stale P1=TNR/VOX/SPL, P2=WDH/DNR/MON
    const v1Recs = filledBytes(24, 0xff);
    v1Recs.set(record(0, 0x86), 0); // old P1 A -> HFP
    v1Recs.set(record(4, 0x84), 16); // old P2 B -> PWR
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(filledBytes(80, 0xff), FRAM_SKP_BASE);
    image.set(v1Bank, LEGACY_V1_BASE);
    image.set(v1Recs, LEGACY_V1_OVERRIDES);
    // Simulate user having edited P1 B from VOX (1) to NB (8) in F-LIST without flipping.
    image[0x16e] = 0;
    image[0x16f] = 8;
    image[0x170] = 4;
    this.sim.loadFram(image);
    this.powerCycle();

    // Boot + mode switch stay purely in RAM (non-destructive) and preserve live NB on B!
    this.assertFram(FRAM_SKP_BASE, filledBytes(80, 0xff));
    this.assertSoftkeys(["HFP", "NB", "SPL"], { board: "panel" });
    this.cat("MD03;"); // CW also received replicated P1 A override + live NB / SPL
    this.assertSoftkeys(["HFP", "NB", "SPL"], { board: "panel" });
    this.assertFram(FRAM_SKP_BASE, filledBytes(80, 0xff));
    // First real mutation (flip to P2) flushes 0x5BA0..0x5BEF and preserves legacy FRAM.
    this.chord("F", "CLAR");
    this.assertSoftkeys(["WDH", "HSP", "MON"], { board: "panel" });
    this.assertFram(FRAM_SKP_BASE, new Uint8Array([0x48, 1]));
    this.assertFram(OVERRIDES + 13 * 4, record(13, 0x84));
    this.assertFram(LEGACY_V1_BASE, v1Bank);
    this.assertFram(LEGACY_V1_OVERRIDES, v1Recs);

    // 2) Migrate from upstream modekeys 1.0 (0x5600) when 0x5BA0 and 0x5807 are empty.
    const mkBank = new Uint8Array([0x4d, 0, 9, 13, 8, 20, 22, 23, 10, 11, 12, 0, 1, 4]);
    const image2 = Uint8Array.from(this.sim.framBytes());
    image2.set(filledBytes(80, 0xff), FRAM_SKP_BASE);
    image2.set(filledBytes(8, 0xff), LEGACY_V1_BASE);
    image2.set(filledBytes(24, 0xff), LEGACY_V1_OVERRIDES);
    image2.set(mkBank, LEGACY_MK_BASE);
    this.sim.loadFram(image2);
    this.powerCycle();

    this.cat("MD02;");
    this.assertSoftkeys(["SFT", "SCP", "NB"], { board: "panel" });
    this.cat("MD04;");
    this.assertSoftkeys(["TNR", "VOX", "SPL"], { board: "panel" });
    this.assertFram(FRAM_SKP_BASE, filledBytes(80, 0xff));
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "NAR"], { board: "panel" });
    this.assertFram(FRAM_SKP_BASE, new Uint8Array([0x48, 1]));
    this.assertFram(LEGACY_MK_BASE, mkBank);
    this.assertWdtHealthy();
  }
}

export class PagesCATTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "menu-favorites",
    "softkey-pages",
  ] as const;

  #checkBinding(dest: string, value: string, options: { writeBytes?: number } = {}): void {
    const writeBytes = options.writeBytes ?? 0;
    const writes = this.sim.status().framWriteCount;
    const reply = `FK01V,${dest},${value};`;
    this.assertCat(`FK01Q,${dest},${value};`, `FK01Q,${dest},${value},Y;`);
    for (let i = 0; i < 2; i++) {
      this.assertCat(`FK01W,${dest},${value};`, reply);
      this.assertCat(`FK01R,${dest};`, reply);
    }
    assert.equal(this.sim.status().framWriteCount, writes + writeBytes);
  }

  test_fk_pages_active_and_inactive_then_restart(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    // Default no-op reads/writes write zero FRAM bytes.
    this.#checkBinding("PAGES,P2A", "FUNC:04");
    this.#checkBinding("PAGES,P2B", "FUNC:13");
    this.#checkBinding("PAGES,P2C", "FUNC:07");
    this.#checkBinding("MODEKEYS,SSBA", "FUNC:10");
    this.#checkBinding("MODEKEYS,CWA", "FUNC:30");
    this.#checkBinding("MODEKEYS,DATAA", "FUNC:06");
    this.#checkBinding("MODEKEYS,FMA", "FUNC:39");
    assert.deepEqual(this.sim.framBytes(), image);
    // First active write: initial 80-byte hybrid flush + 3 B stock sync + stock word (2 B) + bank byte (1 B)!
    this.#checkBinding("MODEKEYS,SSBA", "FUNC:08", { writeBytes: 86 });
    image.set([8, 9, 16], 0x16e);
    image.set(
      hybridHeader(0, [8, 9, 16], {
        cw: [30, 31, 32],
        data: [6, 12, 9],
        fm: [39, 36, 37],
      }),
      FRAM_SKP_BASE,
    );
    assert.deepEqual(this.sim.framBytes(), image);
    // Subsequent inactive bank writes touch only 1 byte each!
    this.#checkBinding("PAGES,P2B", "FUNC:00", { writeBytes: 1 });
    image[FRAM_SKP_BASE + 2 + 13] = 0;
    this.#checkBinding("PAGES,P2C", "FUNC:18", { writeBytes: 1 });
    image[FRAM_SKP_BASE + 2 + 14] = 18;
    this.#checkBinding("MODEKEYS,CWC", "FUNC:04", { writeBytes: 1 });
    image[FRAM_SKP_BASE + 2 + 5] = 4;
    this.#checkBinding("MODEKEYS,SSBB", "MENU:1603", { writeBytes: 4 });
    image.set(record(1, 0x86), OVERRIDES + 4);
    this.#checkBinding("MODEKEYS,CWA", "MENU:1601", { writeBytes: 4 });
    image.set(record(3, 0x84), OVERRIDES + 12);
    assert.deepEqual(this.sim.framBytes(), image);
    this.assertSoftkeys(["NB", "HFP", "DNF"], { board: "panel" });
    this.powerCycle();
    this.assertSoftkeys(["NB", "HFP", "DNF"], { board: "panel" });
    // Switch to CW to confirm CW P1 got its cross-mode Menu + FUNC writes!
    this.cat("MD03;");
    this.assertSoftkeys(["HSP", "ZIN", "SPL"], { board: "panel" });
    this.cat("MD02;");
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "TNR", "MOX"], { board: "panel" });
    this.#checkBinding("MODEKEYS,SSBB", "FUNC:09", { writeBytes: 4 });
    this.#checkBinding("PAGES,P2C", "MENU:1601", { writeBytes: 4 });
    // Clearing P2C override + writing FUNC:03: stock word (2 B) + bank byte (1 B) + 4 B clear = 7 B.
    this.#checkBinding("PAGES,P2C", "FUNC:03", { writeBytes: 7 });
    this.#checkBinding("MODEKEYS,SSBA", "FUNC:10", { writeBytes: 1 });
    this.assertSoftkeys(["SPL", "TNR", "MON"], { board: "panel" });
    this.powerCycle();
    this.assertSoftkeys(["SPL", "TNR", "MON"], { board: "panel" });
    this.chord("F", "CLAR");
    this.assertSoftkeys(["WDH", "SFT", "DNF"], { board: "panel" });
    this.assertWdtHealthy();
  }

  test_fk_pages_bounded_discovery_and_busy_precedence(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    const writes = this.sim.status().framWriteCount;
    this.assertCat("FK01C,01;", "FK01C,01,MODEKEYS,FFF,02;");
    this.assertCat("FK01C,02;", "FK01C,02,PAGES,038,03;");
    this.assertCat("FK01C,03;", "FK01C,03,END;");
    this.assertCat("FK01C,04;", "FK01E,CURSOR;");
    for (const dest of [
      "MODEKEYS,SSBA",
      "MODEKEYS,CWB",
      "MODEKEYS,DATAC",
      "MODEKEYS,FMA",
      "PAGES,P2A",
      "PAGES,P2B",
      "PAGES,P2C",
    ]) {
      this.assertCat(`FK01A,${dest},000;`, `FK01A,${dest},000,END;`);
      this.assertCat(`FK01A,${dest},999;`, "FK01E,CURSOR;");
    }
    const blocked = VECTORS.blocked;
    this.assertCat(blocked.request, "FK01E,SLOT;");
    this.assertCat("FK01W,MODEKEYS,SSBB,TOOL:PROFL;", blocked.error);
    for (const action of [
      "MENU:0001",
      "MENU:1624",
      "FUNC:43",
      "FUNC:99",
      "TOOL:NEW",
      "PAGE:MODS",
    ]) {
      this.assertCat(`FK01Q,MODEKEYS,SSBB,${action};`, `FK01Q,MODEKEYS,SSBB,${action},N;`);
      this.assertCat(`FK01W,MODEKEYS,SSBB,${action};`, "FK01E,VALUE;");
    }
    for (const slot of ["A", "P1", "P1A", "P1B", "P1C", "P1D", "P0A", "P2CC", "P3C"]) {
      this.assertCat(`FK01W,PAGES,${slot},FUNC:00;`, "FK01E,SLOT;");
    }
    for (const slot of ["FOO", "SSBD", "P2A", "CWAA"]) {
      this.assertCat(`FK01W,MODEKEYS,${slot},FUNC:00;`, "FK01E,SLOT;");
    }
    this.hold("F", () => {
      for (const body of [
        "C,00",
        "A,PAGES,P2C,000",
        "R,MODEKEYS,SSBA",
        "Q,MODEKEYS,SSBB,MENU:0101",
        "W,MODEKEYS,SSBC,FUNC:18",
        "W,PAGES,P2A,MENU:1603",
        "R,PAGES,P1A",
      ]) {
        this.assertCat(`FK01${body};`, "FK01E,BUSY;");
      }
      this.assertCat("FK01W,PAGES,P3A,MENU:123;", "FK01E,FORMAT;");
    });
    assert.deepEqual(this.sim.framBytes(), image);
    assert.equal(this.sim.status().framWriteCount, writes);
  }

  test_fk_pages_panel_rebind_is_live_before_snapshot(): void {
    this.chord("F", "CLAR");
    const saved = Uint8Array.from(this.fram(FRAM_SKP_BASE, 20));
    this.#checkBinding("PAGES,P2B", "MENU:1603", { writeBytes: 4 });
    this.tap("F");
    this.assertInFlist();
    this.assertCat("FK01W,MODEKEYS,SSBA,FUNC:18;", "FK01E,BUSY;");
    this.longHold("B");
    this.assertCat("FK01R,PAGES,P2B;", "FK01V,PAGES,P2B,FUNC:00;");
    const expectedSaved = Uint8Array.from(saved);
    expectedSaved[2 + 13] = 0;
    this.assertFram(FRAM_SKP_BASE, expectedSaved);
    this.#checkBinding("MODEKEYS,SSBB", "FUNC:10", { writeBytes: 1 });
    this.powerCycle();
    this.assertCat("FK01R,PAGES,P2B;", "FK01V,PAGES,P2B,FUNC:00;");
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu("01-01", { editing: false });
    this.tap("B");
    this.assertCat("FK01W,PAGES,P2B,FUNC:10;", "FK01E,BUSY;");
    this.tap("B");
    this.tap("F");
    this.assertCat("FK01R,PAGES,P2B;", "FK01V,PAGES,P2B,MENU:0101;");
    this.chord("F", "CLAR");
    this.assertCat("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:10;");
    this.#checkBinding("PAGES,P2B", "FUNC:03", { writeBytes: 5 });
    this.assertFram(OVERRIDES + 13 * 4, filledBytes(4, 0xff));
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "MON", "NAR"], { board: "panel" });
    this.assertWdtHealthy();
  }

  test_fk_pages_unavailable_unknown_and_damaged_records_on_upgrade(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    // Corrupt hybrid bank + damaged SSB records + valid unavailable MODS P2 records.
    image.set(
      new Uint8Array([
        0x48, 0x01, 0x01, 0x02, 0xff, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04,
        0x04, 0x04, 0xff, 0xff, 0xff,
      ]),
      FRAM_SKP_BASE,
    );
    image.set(
      new Uint8Array([0x4b, 0x00, 0x86, 0x00, 0x4d, 0x01, 0xa1, 0x00, 0x4d, 0x02, 0xfe, 0x01]),
      OVERRIDES,
    );
    const p2Codes = [0xa0, 0xa1, 0xa2];
    for (let i = 0; i < p2Codes.length; i++) {
      const slot = 12 + i;
      const code = p2Codes[i];
      image.set([0x4d, slot, code, code ^ 0xff], OVERRIDES + 4 * slot);
    }
    // Note: invalid bank byte 0xff at 0x5ba4 triggers fresh seed; instead test
    // valid header with damaged records directly.
    image.set(
      hybridHeader(0, [9, 13, 8], {
        cw: [9, 13, 8],
        data: [9, 13, 8],
        fm: [9, 13, 8],
      }),
      FRAM_SKP_BASE,
    );
    this.sim.loadFram(image);
    this.powerCycle();
    this.assertSoftkeys(["SFT", "N/A", "N/A"], { board: "panel" });
    const before = Uint8Array.from(this.sim.framBytes());
    const writes = this.sim.status().framWriteCount;
    this.assertCat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,FUNC:09;");
    this.assertCat("FK01R,MODEKEYS,SSBB;", "FK01E,SAVE;");
    this.assertCat("FK01R,MODEKEYS,SSBC;", "FK01E,SAVE;");
    for (const [bank, slot, , , request, reply] of VECTORS.bindings) {
      if (bank === "pages") {
        this.assertCat(`FK01R,PAGES,${slot};`, reply);
        this.assertCat(request, "FK01E,VALUE;");
      }
    }
    assert.deepEqual(this.sim.framBytes(), before);
    assert.equal(this.sim.status().framWriteCount, writes);
    this.#checkBinding("MODEKEYS,SSBB", "MENU:1603", { writeBytes: 4 });
    this.#checkBinding("MODEKEYS,SSBC", "FUNC:08", { writeBytes: 4 });
    before.set(concatBytes(record(1, 0x86), filledBytes(4, 0xff)), OVERRIDES + 4);
    assert.deepEqual(this.sim.framBytes(), before);
    // Clearing P2C MODS + setting FUNC:00: 1 B bank byte + 4 B clear = 5 B.
    this.#checkBinding("PAGES,P2C", "FUNC:00", { writeBytes: 5 });
    this.powerCycle();
    this.assertSoftkeys(["SFT", "HFP", "NB"], { board: "panel" });
    this.chord("F", "CLAR");
    this.assertSoftkeys(["N/A", "N/A", "TNR"], { board: "panel" });
    this.assertWdtHealthy();
  }

  test_fk_pages_every_stock_action_and_all_fifteen_overrides(): void {
    const menus: string[] = [];
    for (let sIdx = 0; sIdx < STOCK.menu_counts.length; sIdx++) {
      const section = sIdx + 1;
      const count = STOCK.menu_counts[sIdx];
      for (let row = 1; row <= count; row++) {
        menus.push(`MENU:${String(section).padStart(2, "0")}${String(row).padStart(2, "0")}`);
      }
    }
    const slots: string[] = [];
    for (const m of ["SSB", "CW", "DATA", "FM"]) {
      for (const k of ["A", "B", "C"]) {
        slots.push(`MODEKEYS,${m}${k}`);
      }
    }
    for (const k of ["A", "B", "C"]) {
      slots.push(`PAGES,P2${k}`);
    }
    const image = Uint8Array.from(this.sim.framBytes());
    const live = Uint8Array.from(this.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
    const active = Uint8Array.from(this.ram(0xff241c));
    for (let index = 0; index < menus.length; index++) {
      const action = menus[index];
      const n = index % 15;
      const dest = slots[n];
      this.assertCat(`FK01Q,${dest},${action};`, `FK01Q,${dest},${action},Y;`, { waitMs: 80 });
      this.assertCat(`FK01W,${dest},${action};`, `FK01V,${dest},${action};`, { waitMs: 80 });
      if (image[FRAM_SKP_BASE] !== 0x48) {
        image.set(
          hybridHeader(0, [10, 9, 16], {
            cw: [30, 31, 32],
            data: [6, 12, 9],
            fm: [39, 36, 37],
          }),
          FRAM_SKP_BASE,
        );
        image.set(live, 0x16e);
      }
      image.set(record(n, index), OVERRIDES + n * 4);
      assert.deepEqual(this.sim.framBytes(), image);
    }
    for (const code of Object.values(STOCK.functions)) {
      const value = `FUNC:${String(code).padStart(2, "0")}`;
      this.assertCat(`FK01Q,MODEKEYS,SSBC,${value};`, `FK01Q,MODEKEYS,SSBC,${value},Y;`, {
        waitMs: 80,
      });
      this.assertCat(`FK01W,MODEKEYS,SSBC,${value};`, `FK01V,MODEKEYS,SSBC,${value};`, {
        waitMs: 80,
      });
      image.set(filledBytes(4, 0xff), OVERRIDES + 8);
      image[0x170] = code;
      image[FRAM_SKP_BASE + 2 + 2] = code;
      assert.deepEqual(this.sim.framBytes(), image);
      this.assertRam(0xff241c, active);
      assert.equal(this.dsp().txActive, false);
    }
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}

/** End-to-end Menu 19-xx bindings on softkey-pages with menu-bus + menu-favorites. */
export class SoftkeyPagesMenuBusTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "menu-bus",
    "swr-tone", // 19-02 (slot 1 -> live 159)
    "swr-hold", // 19-08 (slot 7 -> live 160)
    "menu-favorites",
    "softkey-pages",
  ] as const;

  static override readonly contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "softkey-pages:menu-probe",
      codeRanges: [[0x52000, 0x521b8]],
      ramRanges: [[0xff8ffc, 0xff9000]],
      framRanges: [[0x5f80, 0x5f84]],
    },
  ];

  static override stackImages(
    this: typeof SoftkeyPagesMenuBusTests,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(main);
    const written = new Uint8Array(main.length);
    const spec = readSpec(MENU_PROBE);
    const tmp = mkdtempSync(join(tmpdir(), "ft891-skp-menu-probe-"));
    try {
      for (const region of linkTarget(
        spec.targets.main,
        spec.root,
        binutilsDir(),
        null,
        join(tmp, "probe"),
      )) {
        applyRegionChecked(image, written, region, { board: "main", owner: basename(spec.root) });
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    return [image, panel];
  }

  test_double_tap_bind_plain_label_live_recall_ro_browse_and_cat_fkb1(): void {
    // 1. Open Menu at 18-03 -> scroll to 19-08 (editable, slot_k=7, live=160).
    const image = Uint8Array.from(this.sim.framBytes());
    image[0x156] = 0x9e; // 18-03
    image[0x157] = 3;
    this.sim.loadFram(image);
    this.powerCycle();

    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu("18-03", { editing: false });
    this.turnMulti(1); // 159 = 19-02 (swr-tone)
    this.turnMulti(1); // 160 = 19-08 (swr-hold)
    this.assertInMenu(160, { editing: false });

    // Tap A -> prompt "SSB A?A=OK"; tap A again -> "SSB A DONE", writes ['B', 0, 7, ~7].
    this.tap("A");
    const row = this.ram(0xff8cd7)[0];
    assert.deepEqual(this.panelRam(0xff2a91 + row * 50, 10), asciiBytes("SSB A?A=OK"));
    this.tap("A");
    assert.deepEqual(this.panelRam(0xff2a91 + row * 50, 10), asciiBytes("SSB A DONE"));
    this.assertFram(OVERRIDES, new Uint8Array([0x42, 0, 7, 7 ^ 0xff]));

    // Scroll to 19-96 READ_ONLY probe (19-91=161, 19-93=162, 19-95=163, 19-96=164).
    for (let i = 0; i < 4; i++) {
      this.turnMulti(1);
    }
    this.assertInMenu(164, { editing: false });

    // Long-hold B on 19-96 passes through softkey-pages to menu-favorites!
    this.longHold("B", { holdMs: 1100 });
    this.assertFram(0x5800, new Uint8Array([0x46, 0xcf, 0x9f, 0xca]));
    this.assertFram(0x5bf0, new Uint8Array([0x42, 0xff, 95, 0xff]));

    // Double-tap C on 19-96 (RO) -> binds ['B', 2, 95, ~95] on SSB [C].
    this.tap("C");
    this.tap("C");
    this.assertFram(OVERRIDES + 8, new Uint8Array([0x42, 2, 95, 95 ^ 0xff]));

    // 2. Exit Menu: plain soft-key labels show "19-08" on A and "19-96" on C.
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertSoftkeys(["19-08", "SFT", "19-96", "CLA"], { board: "panel" });

    // 3. Tap A on RX -> FMB1 opens live overlay for editable 19-08, turn MULTI edits & commits!
    const beforeVal = this.cat("EX1908;");
    this.tap("A");
    this.assertToast("SWR HOLD", { board: "panel" });
    this.turnMulti(1);
    const afterVal = this.cat("EX1908;");
    assert.notEqual(afterVal, beforeVal);
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });

    // 4. Tap C on RX -> FMB1 falls back to Menu browse on READ_ONLY 19-96 (live 164).
    this.tap("C");
    this.assertInMenu(164, { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();

    // 5. CAT FK v1 (FKB1) reads and writes MENU:19XX on MODEKEYS and PAGES.
    this.assertCat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,MENU:1908;");
    this.assertCat("FK01R,MODEKEYS,SSBC;", "FK01V,MODEKEYS,SSBC,MENU:1996;");
    this.assertCat("FK01Q,PAGES,P2A,MENU:1902;", "FK01Q,PAGES,P2A,MENU:1902,Y;");
    this.assertCat("FK01W,PAGES,P2A,MENU:1902;", "FK01V,PAGES,P2A,MENU:1902;");
    this.assertFram(OVERRIDES + 12 * 4, new Uint8Array([0x42, 12, 1, 1 ^ 0xff]));
    this.assertCat("FK01R,PAGES,P2A;", "FK01V,PAGES,P2A,MENU:1902;");

    // Uninstalled slot 19-01 rejected on Q/W; clearing via F-LIST restores stock key.
    this.assertCat("FK01Q,PAGES,P2A,MENU:1901;", "FK01Q,PAGES,P2A,MENU:1901,N;");
    this.assertCat("FK01W,PAGES,P2A,MENU:1901;", "FK01E,VALUE;");
    this.assertCat("FK01W,MODEKEYS,SSBA,FUNC:10;", "FK01V,MODEKEYS,SSBA,FUNC:10;");
    this.assertFram(OVERRIDES, filledBytes(4, 0xff));
    this.assertSoftkey(0, "WDH", { board: "panel" });
    this.assertWdtHealthy();
  }
}

/** Menu 19-xx on softkey-pages WITHOUT menu-favorites falls back to Menu browse. */
export class SoftkeyPagesMenuBusNoFavTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "menu-bus",
    "swr-tone", // 19-02 (slot 1 -> live 159)
    "swr-hold", // 19-08 (slot 7 -> live 160)
    "softkey-pages",
  ] as const;

  test_recall_without_menu_favorites_opens_menu_browse(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(hybridHeader(0, [10, 9, 16]), FRAM_SKP_BASE);
    image.set([0x42, 0, 7, 7 ^ 0xff, 0x42, 1, 5, 5 ^ 0xff], OVERRIDES);
    this.sim.loadFram(image);
    this.powerCycle();

    // Slot A = installed 19-08 -> "19-08"; slot B = uninstalled 19-06 -> "N/A".
    this.assertSoftkeys(["19-08", "N/A", "DNF", "CLA"], { board: "panel" });

    // Tapping uninstalled slot B stays inert on operating screen (never runs SFT).
    this.tap("B");
    this.assertOnOperatingScreen();

    // Tapping installed slot A opens Menu browse directly on 19-08 (live=160).
    this.tap("A");
    this.assertInMenu(160, { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}
