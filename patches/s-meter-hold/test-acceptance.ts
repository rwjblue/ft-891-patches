/** Run the normal FM ADC and SSB DSP meter paths through MAIN and PANEL. */

import assert from "node:assert/strict";
import { RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

const BASE = ["display-bus", "badge-bus", "menu-bus", "s-meter-hold"] as const;
const STATE = 0xff8f50;
const PANEL_MENU_ROWS_BASE = 0xff2a8c;
const PANEL_MENU_ROW_STRIDE = 50;

function decodeAscii(bytes: Uint8Array): string {
  return Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("ascii");
}

function readPanelMenuRow(
  testCase: RadioTestCase,
  row: number,
): readonly [string, string, string, string] {
  const raw = testCase.panelRam(
    PANEL_MENU_ROWS_BASE + row * PANEL_MENU_ROW_STRIDE,
    PANEL_MENU_ROW_STRIDE,
  );
  return [
    decodeAscii(raw.subarray(0, 5)),
    decodeAscii(raw.subarray(5, 15)),
    decodeAscii(raw.subarray(15, 30)),
    decodeAscii(raw.subarray(35, 45)),
  ];
}

function seedMenuCursor(testCase: RadioTestCase, index: number, row = 3): void {
  const fram = Uint8Array.from(testCase.sim.framBytes());
  fram[0x0156] = index;
  fram[0x0157] = row;
  testCase.sim.loadFram(fram);
  testCase.powerCycle();
}

function latin1Bytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "latin1"));
}

function bytesContains(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

function countBadgeLitPixels(lcd: Uint8Array, row: number, side: "left" | "right"): number {
  const x0 = side === "left" ? 0 : 141;
  const base = row * 160 + x0;
  let lit = 0;
  for (let dx = 0; dx < 19; dx++) {
    let b = lcd[base + dx] & 0x7f;
    while (b !== 0) {
      lit += b & 1;
      b >>>= 1;
    }
  }
  return lit;
}

class ReceivePeakBase extends RadioTestCase {
  static override readonly patches: readonly string[] = BASE;
  protected menuHoldMs = 1250;
  protected selectedGroupHeaders: readonly string[] = ["MODS      "];

  protected badges(): Uint8Array {
    return this.operatingPayload({ board: "panel" }).subarray(56, 100);
  }

  test_fm_rolling_window_and_frozen_deadline(): void {
    this.cat("FA014200000;MD04;");
    this.setMeters({ smeter: 100, settleMs: 350 });
    this.setMeters({ smeter: 148, settleMs: 250 });
    this.setMeters({ smeter: 100, settleMs: 4800 });
    assert.equal(bytesContains(this.badges(), latin1Bytes("PK ")), false);
    this.ptt(true);
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 92),
      latin1Bytes("\x80+10"),
    );
    assert.equal(bytesContains(this.badges(), latin1Bytes("PK ")), false);
    assert.equal(bytesContains(this.badges(), latin1Bytes("S9 ")), false);
    this.setMeters({ smeter: 0, settleMs: 4600 });
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 92),
      latin1Bytes("\x80+10"),
    );
    this.advance(400);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+10")), false);
    this.ptt(false);
    this.setMeters({ smeter: 148, settleMs: 250 });
    this.setMeters({ smeter: 100, settleMs: 5200 });
    this.ptt(true);
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 92),
      latin1Bytes("\xa0S7 "),
    );
    assert.equal(bytesContains(this.badges(), latin1Bytes("PK ")), false);
    this.ptt(false);
    assert.equal(bytesContains(this.badges(), latin1Bytes("S7 ")), false);
    this.assertWdtHealthy();
  }

  test_ssb_split_and_recovery(): void {
    this.cat("FA014200000;MD02;FB014210000;ST1;");
    this.setMeters({ smeter: 32, settleMs: 300 });
    this.assertRam(0xff2446, new Uint8Array([0xff]));
    this.ptt(true);
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 92),
      latin1Bytes("\x80+60"),
    );
    assert.equal(bytesContains(this.badges(), latin1Bytes("SPL")), true);
    this.ptt(false, { settleMs: 60 });
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+60")), false);
    this.assertRam(STATE + 10, new Uint8Array([0]));
    this.ptt(false);
    this.assertWdtHealthy();
  }

  test_nar_and_fst_leave_r3_for_plain_single_row_badge(): void {
    this.cat("FA014200000;MD02;NA01;FS1;", { waitMs: 200 });
    this.setMeters({ smeter: 32, settleMs: 300 });
    this.ptt(true);
    // NAR occupies R2 (88..92) and FST occupies R4 (96..100); single-row s-meter-hold
    // cleanly lands between them at R3 (92..96) as plain non-inverted text.
    const payload = this.operatingPayload({ board: "panel" });
    assert.deepEqual(payload.subarray(88, 92), latin1Bytes("\xc0NAR"));
    assert.deepEqual(payload.subarray(92, 96), latin1Bytes("\x80+60"));
    assert.deepEqual(payload.subarray(96, 100), latin1Bytes("\xc0FST"));
    const lcd = this.lcd();
    const narLit = countBadgeLitPixels(lcd, 2, "right");
    const holdLit = countBadgeLitPixels(lcd, 3, "right");
    const fstLit = countBadgeLitPixels(lcd, 4, "right");
    assert.ok(narLit > 75, `expected inverted NAR box pixels, got ${narLit}`);
    assert.ok(holdLit >= 15 && holdLit < 65, `expected plain non-inverted +60 pixels, got ${holdLit}`);
    assert.ok(fstLit > 75, `expected inverted FST box pixels, got ${fstLit}`);
    this.ptt(false);
    this.cat("NA00;FS0;", { waitMs: 150 });
    this.assertWdtHealthy();
  }

  test_retune_and_mode_change_discard_old_peak(): void {
    this.cat("FA014200000;MD02;");
    this.setMeters({ smeter: 32, settleMs: 500 });
    this.cat("MD04;");
    this.setMeters({ smeter: 0, settleMs: 300 });
    this.turnVfo(5, { settleMs: 350 });
    this.ptt(true);
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 92),
      latin1Bytes("\xa0S0 "),
    );
    assert.equal(bytesContains(this.badges(), latin1Bytes("PK ")), false);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+60")), false);
    this.assertWdtHealthy();
  }

  test_menu_1909_off_3s_and_fram_persistence(): void {
    // Default 2 (5s)
    assert.equal(this.cat("EX1909;"), "EX19092;");
    assert.equal(this.cat("EX19094;"), "?;");

    // Set 1 (3s) -> persists across power cycle and expires after ~3 s during TX
    assert.equal(this.cat("EX19091;"), "");
    this.powerCycle();
    assert.equal(this.cat("EX1909;"), "EX19091;");
    this.cat("FA014200000;MD02;", { waitMs: 150 });
    this.setMeters({ smeter: 32, settleMs: 300 });
    this.ptt(true);
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 92),
      latin1Bytes("\x80+60"),
    );
    this.advance(2500);
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 92),
      latin1Bytes("\x80+60"),
    );
    this.advance(600);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+60")), false);
    this.ptt(false);

    // Set 0 (OFF) -> no TX badge
    assert.equal(this.cat("EX19090;"), "");
    this.setMeters({ smeter: 32, settleMs: 300 });
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+60")), false);
    assert.equal(bytesContains(this.badges(), latin1Bytes("PK ")), false);
    this.ptt(false);
    this.assertWdtHealthy();
  }

  test_menu_1909_lcd_renders_tx_smeter_hold_title(): void {
    // Navigate 18-03 -> 19-09 and confirm the PANEL Menu LCD row renders "TX SMETER HOLD "
    seedMenuCursor(this, 0x9e, 3); // 18-03 LCD VERSION
    this.longHold("F", { holdMs: this.menuHoldMs });
    this.assertInMenu(0x9e, { editing: false });

    const beforeLcd = Uint8Array.from(this.lcd());
    this.turnMulti(1); // 19-09 (first installed 19-xx item -> live index 159)
    this.assertInMenu(159, { editing: false });
    this.assertLcdChanged(beforeLcd);

    let [num, grp, title, val] = readPanelMenuRow(this, 3);
    assert.equal(num, "19-09");
    assert.ok(
      this.selectedGroupHeaders.includes(grp),
      `unexpected group header ${JSON.stringify(grp)}`,
    );
    assert.equal(title, "TX SMETER HOLD ");
    assert.equal(val, "5s        ");

    // Step to 10s (3), commit, and verify via CAT; then reset to default 5s (2) via [CLAR]
    this.tap("MULTI");
    this.assertInMenu(159, { editing: true });
    this.turnMulti(1);
    [, , , val] = readPanelMenuRow(this, 3);
    assert.equal(val, "10s       ");
    this.tap("MULTI");
    this.assertInMenu(159, { editing: false });
    assert.equal(this.cat("EX1909;"), "EX19093;");

    this.tap("MULTI");
    this.tap("CLAR");
    [, , , val] = readPanelMenuRow(this, 3);
    assert.equal(val, "5s        ");
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX1909;"), "EX19092;");
    this.assertWdtHealthy();
  }
}

export class ReceivePeak extends ReceivePeakBase {
  testDocScreenshot(): void {
    // Lower smeter before changing mode/freq so retuning clears boot's default 0x20 (+60) peak.
    this.setMeters({ smeter: 14, fwdPower: 0xc0, revPower: 0x06, settleMs: 800 });
    this.cat("FA014230000;MD02;NA01;FS1;", { waitMs: 200 });
    this.advance(350);
    this.ptt(true);
    const payload = this.operatingPayload({ board: "panel" });
    assert.deepEqual(payload.subarray(88, 92), latin1Bytes("\xc0NAR"));
    assert.deepEqual(payload.subarray(92, 96), latin1Bytes("\x80+10"));
    assert.deepEqual(payload.subarray(96, 100), latin1Bytes("\xc0FST"));
    const txFb = Uint8Array.from(this.lcd());
    this.ptt(false);

    // Also capture Menu 19-09 showing the renamed "TX SMETER HOLD" label.
    seedMenuCursor(this, 0x9e, 3);
    this.longHold("F", { holdMs: this.menuHoldMs });
    this.assertInMenu(0x9e, { editing: false });
    this.turnMulti(1);
    this.assertInMenu(159, { editing: false });
    const [num, , title, val] = readPanelMenuRow(this, 3);
    assert.equal(num, "19-09");
    assert.equal(title, "TX SMETER HOLD ");
    assert.equal(val, "5s        ");
    const menuFb = Uint8Array.from(this.lcd());
    this.tap("F");

    this.captureScreenshotStrip("s-meter-hold", [
      { fb: txFb, label: "TX (+10 badge)" },
      { fb: menuFb, label: "Menu 19-09" },
    ]);
  }
}

export class StackedReceivePeak extends ReceivePeakBase {
  static override readonly patches: readonly string[] = [
    ...BASE,
    "key-bus",
    "softkey-pages",
    "dual-tx-meter",
  ];
  static override readonly upstreamPatches: readonly string[] = UPSTREAM_RECOMMENDED;
  protected override menuHoldMs = 2250; // key-bus extends [F] Menu hold to 2.0 s with softkey-pages
  protected override selectedGroupHeaders = ["MODS      ", "SSB: A B C"];
}
