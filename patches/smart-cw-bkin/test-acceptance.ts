/** Smart CW Break-In Delay (`smart-cw-bkin`, Stock Menu 07-09) dual-MCU RadioSim acceptance tests. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_PANEL_SCREEN_STAGE_BUF = 0xff254a;
const MAIN_MENU_CURSOR_ROW = 0xff8cd7;
const MENU_CW_QSK_DELAY = 0xff8d6b;
const CW_BKIN_DELAY_SETTING_MS = 0xff8dfc;
const FRAM_MENU_CW_QSK_DELAY = 0x01eb;
const FRAM_CW_BKIN_DELAY_MS = 0x027c;
const TX_SEQ = 0xff23fc;
const HANG_TIMER = 0xff23de;

function decodeAsciiReplace(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out;
}

class SmartCwBkinBase extends RadioTestCase {
  static override readonly patches: readonly string[] = ["smart-cw-bkin"];

  protected readU16Be(addr: number): number {
    const b = this.ram(addr, 2);
    return (b[0] << 8) | b[1];
  }

  /** Return [label_35, value_15, isDefault] for row 0..3 of the 0x40 menu frame. */
  protected menuRowAndDefault(row: number): readonly [string, string, boolean] {
    const base = 1 + 182 + 2 + row * 50;
    this.waitUntil(
      () => {
        const s = this.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385);
        return s[0] === 0x40 && s[base] !== 0;
      },
      { timeoutMs: 100, pollMs: 2, description: `populated 0x40 menu frame row ${row}` },
    );
    const stage = this.ram(MAIN_PANEL_SCREEN_STAGE_BUF, 385);
    assert.equal(stage[0], 0x40, `expected 0x40 menu frame, got 0x${stage[0].toString(16)}`);
    const defaultMask = stage[1 + 182 + 1];
    const label = decodeAsciiReplace(stage.subarray(base, base + 35));
    const value = decodeAsciiReplace(stage.subarray(base + 35, base + 50));
    return [label, value, Boolean(defaultMask & (1 << row))];
  }

  protected openMenu0709(): number {
    const target = this.menuIndex("07-09");
    this.longHold("F", { holdMs: 1300, settleMs: 300 });
    assert.equal(this.menuState().open, true, this.formatScreenDebug());
    for (let i = 0; i < 12; i++) {
      const delta = target - this.menuState().index;
      if (delta === 0) break;
      this.turnMulti(delta, { stepMs: 35, settleMs: 220 });
    }
    this.assertInMenu("07-09", { editing: false });
    this.advance(160);
    return this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
  }

  protected curMenu0709Value(): readonly [string, boolean] {
    const row = this.ram(MAIN_MENU_CURSOR_ROW, 1)[0];
    const [label, value, isDef] = this.menuRowAndDefault(row);
    assert.ok(label.includes("07-09"), `expected 07-09 in ${JSON.stringify(label)}`);
    return [value, isDef];
  }

  protected waitCleanRx(timeoutMs = 3000): void {
    this.waitUntil(
      () =>
        this.ram(TX_SEQ)[0] === 0 &&
        (this.ram(0xff2011)[0] & 0xc0) === 0 &&
        (this.sim.mainIoShadow(0xfffba4) & 0x06) === 0 &&
        this.ram(0xff8974)[0] === 0 &&
        this.ram(0xff895f)[0] === 0 &&
        this.ram(0xff8960)[0] === 0 &&
        (this.ram(0xff201f)[0] & 0xf0) === 0,
      { timeoutMs, pollMs: 10, description: "clean RX idle" },
    );
    this.advance(20);
  }

  protected setupSimplexCw(
    options: {
      wpm?: number;
      reverse?: boolean;
      bkin?: boolean;
      keyer?: boolean;
      fixedFallbackMs?: number;
      ex0709?: string;
      keyerType?: number;
      pcKeying?: number;
      fullQsk?: boolean;
    } = {},
  ): void {
    const {
      wpm = 20,
      reverse = false,
      bkin = true,
      keyer = true,
      fixedFallbackMs = 300,
      ex0709 = "0008",
      keyerType = 3, // ELEKEY-B
      pcKeying = 0, // OFF
      fullQsk = false,
    } = options;
    const mode = reverse ? 7 : 3;
    this.cat(`FA014060000;MD0${mode};ST0;`, { waitMs: 200 });
    this.cat(
      `BI${bkin ? 1 : 0};KR${keyer ? 1 : 0};KS${String(wpm).padStart(3, "0")};SD${String(fixedFallbackMs).padStart(4, "0")};`,
      { waitMs: 200 },
    );
    this.cat(`EX0401${keyerType};EX0708${fullQsk ? 1 : 0};EX0712${pcKeying};`, { waitMs: 200 });
    this.cat(`EX0709${ex0709};`, { waitMs: 150 });
    assert.equal(this.cat("EX0709;"), `EX0709${ex0709};`);
    this.waitCleanRx();
  }

  /**
   * Tap a physical paddle contact and sample the initial cw_tx_hang_timer value
   * the instant tx_rx_seq_state enters state 5 (CW semi-break-in hang).
   */
  protected tapPaddleAndMeasureHang(
    options: { dot?: boolean; dash?: boolean; holdMs?: number; timeoutMs?: number } = {},
  ): number {
    const { dot = true, dash = false, holdMs = 18, timeoutMs = 2000 } = options;
    this.cwKey({ dot, dash, settleMs: holdMs });
    this.cwKey({ settleMs: 0 });
    let loadedHang = -1;
    let enteredHang = false;
    for (let ms = 0; ms < timeoutMs; ms++) {
      this.advance(1);
      if (this.ram(TX_SEQ)[0] === 5) {
        loadedHang = this.readU16Be(HANG_TIMER);
        enteredHang = true;
        break;
      }
    }
    assert.equal(enteredHang, true, "expected tx_rx_seq_state to enter state 5 (hang)");
    return loadedHang;
  }
}

export class SmartCwBkinCore extends SmartCwBkinBase {
  testDocScreenshot(): void {
    this.cat("FA014060000;MD03;KS020;EX07090008;", { waitMs: 200 });
    this.openMenu0709();
    const [val, isDef] = this.curMenu0709Value();
    assert.equal(val, "A8d 480ms      ");
    assert.equal(isDef, true);
    this.captureScreenshot("smart-cw-bkin");
  }

  test_menu_0709_default_scroll_live_ms_clar_cat_sd_qsk_isolation_and_persistence(): void {
    // 1. Fresh boot defaults to AUTO 8d (0xff8d6b & 7 == 0) with stock 200 ms in 0xff8dfc.
    assert.equal(this.ram(MENU_CW_QSK_DELAY)[0] & 0x07, 0);
    assert.equal(this.readU16Be(CW_BKIN_DELAY_SETTING_MS), 200);
    this.assertCat("EX0709;", "EX07090008;");
    this.assertCat("SD;", "SD0200;");

    // Set 20 WPM and non-zero 07-13 QSK DELAY TIME (2 = 25 ms -> bits 7..6 = 0x80) to prove bit isolation!
    this.cat("KS020;EX07132;", { waitMs: 160 });
    this.assertCat("EX0713;", "EX07132;");
    assert.equal(this.ram(MENU_CW_QSK_DELAY)[0], 0x80);

    // 2. Open Menu 07-09 and verify default display + default indicator.
    this.openMenu0709();
    assert.deepEqual(this.curMenu0709Value(), ["A8d 480ms      ", true]);

    // Enter edit mode, step down to bottom clamp (AUTO 4d), verify non-wrapping clamp.
    this.tap("MULTI");
    this.assertInMenu("07-09", { editing: true });
    this.turnMulti(-1, { stepMs: 45, settleMs: 180 });
    assert.deepEqual(this.curMenu0709Value(), ["A7d 420ms      ", false]);
    this.turnMulti(-1, { stepMs: 45, settleMs: 180 });
    assert.deepEqual(this.curMenu0709Value(), ["A4d 240ms      ", false]);
    this.turnMulti(-2, { stepMs: 45, settleMs: 180 });
    assert.deepEqual(this.curMenu0709Value(), ["A4d 240ms      ", false]);

    // 3. Monotonic ascending scroll through all 6 AUTO presets into 30msec -> 40msec.
    const ascending: readonly (readonly [string, boolean])[] = [
      ["A7d 420ms      ", false],
      ["A8d 480ms      ", true],
      ["A10d 600ms     ", false],
      ["A14d 840ms     ", false],
      ["A21d1260ms     ", false],
      ["30msec         ", false],
      ["40msec         ", false],
    ];
    for (const [wantVal, wantDef] of ascending) {
      this.turnMulti(1, { stepMs: 45, settleMs: 180 });
      assert.deepEqual(this.curMenu0709Value(), [wantVal, wantDef]);
    }
    assert.equal(this.readU16Be(CW_BKIN_DELAY_SETTING_MS), 40);

    // Step back down: 40msec -> 30msec -> AUTO 21d (restores safe 200 ms fallback!).
    this.turnMulti(-1, { stepMs: 45, settleMs: 180 });
    assert.deepEqual(this.curMenu0709Value(), ["30msec         ", false]);
    this.turnMulti(-1, { stepMs: 45, settleMs: 180 });
    assert.deepEqual(this.curMenu0709Value(), ["A21d1260ms     ", false]);
    assert.equal(this.readU16Be(CW_BKIN_DELAY_SETTING_MS), 200);

    // 4. [CLAR] reset from FIXED restores AUTO 8d + 200 ms while preserving 07-13!
    this.turnMulti(2, { stepMs: 45, settleMs: 180 }); // 40msec
    assert.deepEqual(this.curMenu0709Value(), ["40msec         ", false]);
    this.tap("CLAR");
    assert.deepEqual(this.curMenu0709Value(), ["A8d 480ms      ", true]);
    assert.equal(this.readU16Be(CW_BKIN_DELAY_SETTING_MS), 200);

    // Commit AUTO 10d and exit Menu; verify live display at 10 WPM (4-digit cap) & 45 WPM (120ms floor).
    this.turnMulti(1, { stepMs: 45, settleMs: 180 });
    assert.deepEqual(this.curMenu0709Value(), ["A10d 600ms     ", false]);
    this.tap("MULTI");
    this.longHold("F", { holdMs: 1300, settleMs: 300 });
    this.assertOnOperatingScreen();

    // 07-13 QSK delay (2 = 25 ms) remained completely untouched!
    this.assertCat("EX0713;", "EX07132;");
    this.assertCat("EX0709;", "EX07090010;");
    assert.equal(this.sim.framBytes()[FRAM_MENU_CW_QSK_DELAY], 0x83);

    // Check live LCD ms formatting at 10 WPM (AUTO 14d -> A14d1500ms) and 45 WPM (AUTO 4d -> A4d 120ms).
    this.cat("KS010;EX07090014;", { waitMs: 160 });
    this.openMenu0709();
    assert.deepEqual(this.curMenu0709Value(), ["A14d1500ms     ", false]);
    this.longHold("F", { holdMs: 1300, settleMs: 300 });

    this.cat("KS045;EX07090004;", { waitMs: 160 });
    this.openMenu0709();
    assert.deepEqual(this.curMenu0709Value(), ["A4d 120ms      ", false]);
    this.longHold("F", { holdMs: 1300, settleMs: 300 });

    // 5. CAT EX0709 round-trip for all 6 AUTO codes + fixed ms + invalid rejection.
    this.cat("EX07090500;", { waitMs: 150 });
    this.assertCat("EX0709;", "EX07090500;");
    this.assertCat("SD;", "SD0500;");

    for (const code of ["0004", "0007", "0008", "0010", "0014", "0021"]) {
      assert.equal(this.cat(`EX0709${code};`, { waitMs: 140 }), "");
      this.assertCat("EX0709;", `EX0709${code};`);
      // SD; always returns valid stock ms (500 ms preserved) for rig-control compatibility!
      this.assertCat("SD;", "SD0500;");
    }
    for (const bad of ["EX07090000;", "EX07090005;", "EX07090025;", "EX07090035;", "EX07093010;"]) {
      assert.equal(this.cat(bad, { waitMs: 100 }), "?;", bad);
    }
    this.assertCat("EX0709;", "EX07090021;");

    // 6. Changing 07-13 QSK delay via CAT preserves 07-09 AUTO 21d bits 2..0!
    for (let q = 0; q < 4; q++) {
      assert.equal(this.cat(`EX0713${q};`, { waitMs: 140 }), "");
      this.assertCat("EX0713;", `EX0713${q};`);
      this.assertCat("EX0709;", "EX07090021;");
    }

    // 7. FRAM persistence across power cycle in AUTO mode.
    this.powerCycle();
    this.assertCat("EX0709;", "EX07090021;");
    this.assertCat("EX0713;", "EX07133;");
    this.assertCat("SD;", "SD0500;");

    // 8. CAT SD invalid writes reject (?; ) without mutating AUTO 21d; valid SD switches to FIXED & persists!
    assert.equal(this.cat("SD0020;", { waitMs: 100 }), "?;");
    assert.equal(this.cat("SD3010;", { waitMs: 100 }), "?;");
    this.assertCat("EX0709;", "EX07090021;");

    assert.equal(this.cat("SD0350;", { waitMs: 150 }), "");
    this.assertCat("SD;", "SD0350;");
    this.assertCat("EX0709;", "EX07090350;");
    this.assertCat("EX0713;", "EX07133;");

    this.powerCycle();
    this.assertCat("EX0709;", "EX07090350;");
    this.assertCat("SD;", "SD0350;");
    this.assertCat("EX0713;", "EX07133;");

    // 9. Reserved value 7 in FRAM normalizes cleanly to AUTO 8d (0008).
    const fr = Uint8Array.from(this.sim.framBytes());
    fr[FRAM_MENU_CW_QSK_DELAY] = (fr[FRAM_MENU_CW_QSK_DELAY] & 0xf8) | 7;
    this.sim.loadFram(fr);
    this.powerCycle();
    this.assertCat("EX0709;", "EX07090008;");
    this.assertWdtHealthy();
  }

  test_auto_presets_speed_scaling_floor_cap_and_fixed_mode(): void {
    const cases: readonly (readonly [string, number, number, boolean])[] = [
      // [EX0709, WPM, wantMs, reverseCw]
      ["0004", 20, 240, false],
      ["0007", 20, 420, false],
      ["0008", 20, 480, false],
      ["0008", 20, 480, true], // CW-R
      ["0010", 20, 600, false],
      ["0014", 20, 840, false],
      ["0021", 20, 1260, false],
      ["0008", 15, 640, false],
      ["0021", 15, 1500, false], // 21 * 80 = 1680 -> 1500 ms ceiling
      ["0008", 30, 320, false],
      ["0004", 45, 120, false], // 4 * 26 = 104 -> 120 ms floor
      ["0004", 60, 120, true], // 4 * 20 = 80 -> 120 ms floor in CW-R
      ["0008", 60, 160, false],
      ["0300", 20, 300, false], // FIXED mode
    ];

    for (const [ex0709, wpm, wantMs, reverse] of cases) {
      this.setupSimplexCw({ wpm, reverse, fixedFallbackMs: 300, ex0709 });
      const gotHang = this.tapPaddleAndMeasureHang();
      assert.ok(
        Math.abs(gotHang - wantMs) <= 2,
        `EX0709=${ex0709} wpm=${wpm} rev=${reverse}: got ${gotHang}, want ${wantMs}`,
      );
      this.waitCleanRx();
    }
    this.assertWdtHealthy();
  }

  test_rekey_mid_hang_speed_change_exclusions_and_overlaps(): void {
    this.setupSimplexCw({ wpm: 15, fixedFallbackMs: 300, ex0709: "0008" });

    // Enter AUTO 8d hang at 15 WPM (640 ms).
    const firstHang = this.tapPaddleAndMeasureHang();
    assert.ok(Math.abs(firstHang - 640) <= 2, `15 WPM 8d hang=${firstHang}`);

    // Changing speed mid-hang must NOT resize the already-armed countdown.
    this.cat("KS030;", { waitMs: 60 });
    assert.equal(this.ram(TX_SEQ)[0], 5, "should still be in state 5 hang");
    const remaining = this.readU16Be(HANG_TIMER);
    assert.ok(remaining > 380, `running hang should not shrink to 320 ms (remaining=${remaining})`);

    // Rekey before hang expires -> next hang uses new 30 WPM (320 ms).
    const rekeyHang = this.tapPaddleAndMeasureHang({ holdMs: 18 });
    assert.ok(Math.abs(rekeyHang - 320) <= 2, `rekey at 30 WPM hang=${rekeyHang}`);
    this.waitCleanRx();

    // Non-paddle exclusions fall back to valid fixed ms (300 ms), NEVER 0 or 30 ms!
    // 1. Straight key (KR0)
    this.setupSimplexCw({ wpm: 15, keyer: false, fixedFallbackMs: 300, ex0709: "0008" });
    const skHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 80 });
    assert.ok(Math.abs(skHang - 300) <= 2, `straight key hang=${skHang}`);
    this.waitCleanRx();

    // 2. BUG keyer (04-01 = 1)
    this.setupSimplexCw({ wpm: 15, keyerType: 1, fixedFallbackMs: 300, ex0709: "0008" });
    const bugHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(bugHang - 300) <= 2, `BUG hang=${bugHang}`);
    this.waitCleanRx();

    // 3. PC KEYING ON (07-12 = DAKY)
    this.setupSimplexCw({ wpm: 15, pcKeying: 1, fixedFallbackMs: 300, ex0709: "0008" });
    const pcHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(pcHang - 300) <= 2, `PC KEYING hang=${pcHang}`);
    this.waitCleanRx();

    // 4. SPLIT ON
    this.setupSimplexCw({ wpm: 15, fixedFallbackMs: 300, ex0709: "0008" });
    this.cat("AB;ST1;", { waitMs: 200 });
    const splitHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(splitHang - 300) <= 2, `SPLIT hang=${splitHang}`);
    this.waitCleanRx();
    this.cat("ST0;", { waitMs: 150 });

    // 5. CW text memory playback (CAT KY) -> fallback 300 ms
    this.assertCat("EX04070;", "");
    this.assertCat("KM1E};", "");
    assert.equal(this.cat("KY6;", { waitMs: 20 }), "");
    let memHang = -1;
    for (let ms = 0; ms < 2000; ms++) {
      this.advance(1);
      if (this.ram(TX_SEQ)[0] === 5) {
        memHang = this.readU16Be(HANG_TIMER);
        break;
      }
    }
    assert.ok(Math.abs(memHang - 300) <= 2, `CW memory hang=${memHang}`);
    this.waitCleanRx();

    // 6. Full QSK (07-08 FULL) -> never enters state 5 hang
    this.setupSimplexCw({ wpm: 15, fullQsk: true, fixedFallbackMs: 300, ex0709: "0008" });
    this.cwKey({ dot: true, settleMs: 18 });
    this.cwKey({ settleMs: 0 });
    let sawHang = false;
    for (let ms = 0; ms < 400; ms++) {
      this.advance(1);
      if (this.ram(TX_SEQ)[0] === 5) sawHang = true;
    }
    assert.equal(sawHang, false, "FULL QSK must not enter state 5 semi-break-in hang");
    this.waitCleanRx();

    // 7. Competing overlap (MIC PTT) vetoes episode to fallback 300 ms, then clean RX recovers.
    this.setupSimplexCw({ wpm: 15, fixedFallbackMs: 300, ex0709: "0008" });
    this.cwKey({ dot: true, settleMs: 60 });
    this.ptt(true, { settleMs: 15 });
    this.ptt(false, { settleMs: 5 });
    this.cwKey({ settleMs: 0 });
    let overlapHang = -1;
    for (let ms = 0; ms < 1500; ms++) {
      this.advance(1);
      if (this.ram(TX_SEQ)[0] === 5) {
        overlapHang = this.readU16Be(HANG_TIMER);
        break;
      }
    }
    assert.ok(Math.abs(overlapHang - 300) <= 2, `MIC PTT overlap hang=${overlapHang}`);
    this.waitCleanRx();

    const recoveredHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(recoveredHang - 640) <= 2, `clean-RX recovery hang=${recoveredHang}`);
    this.waitCleanRx();
    this.assertWdtHealthy();
  }
}

/** Stock firmware rollback safety: FRAM written by smart-cw-bkin boots cleanly on stock firmware. */
export class SmartCwBkinRollback extends RadioTestCase {
  static override readonly patches: readonly string[] = [];

  test_stock_rollback_from_auto_preserves_valid_delay_and_qsk(): void {
    const fr = Uint8Array.from(this.sim.framBytes());
    // Simulate smart-cw-bkin FRAM: 07-13 = 25 ms (0x80) + 07-09 = AUTO 21d (0x05), fallback = 200 ms.
    fr[FRAM_MENU_CW_QSK_DELAY] = 0x85;
    fr[FRAM_CW_BKIN_DELAY_MS] = 0x00;
    fr[FRAM_CW_BKIN_DELAY_MS + 1] = 200;
    this.sim.loadFram(fr);
    this.powerCycle();

    // Stock reads 07-09 = 200 ms, SD = 0200, and 07-13 = 2 (25 ms) ignoring bits 2..0!
    this.assertCat("EX0709;", "EX07090200;");
    this.assertCat("SD;", "SD0200;");
    this.assertCat("EX0713;", "EX07132;");
    this.assertWdtHealthy();
  }
}

/** Stacked coexistence: Operating Profiles persistence, Menu Favorites 07-09, cw-decode, and tx-bus. */
export class SmartCwBkinStacked extends SmartCwBkinBase {
  static override readonly patches: readonly string[] = [
    "smart-cw-bkin",
    "cw-decode",
    "menu-bus",
    "display-bus",
    "function-pages",
    "lifecycle-bus",
    "key-bus",
    "softkey-pages",
    "menu-favorites",
    "shift-multi",
    "profiles",
    "tx-bus",
    "quick-tune",
    "swr-meter",
    "swr-sweep",
    "swr-replay",
  ];

  test_profiles_menu_favorites_cw_decode_and_tx_bus_coexistence(): void {
    this.setupSimplexCw({ wpm: 20, fixedFallbackMs: 300, ex0709: "0004" });

    // 1. Operating Profiles automatically save & recall 07-09 AUTO preset (inside 200-byte menu block!).
    this.openProfiles();
    this.longHold("MULTI"); // save P1 with AUTO 4d + 300 ms fallback
    this.assertOnOperatingScreen();

    this.cat("EX07090500;", { waitMs: 140 }); // switch to FIXED 500 ms
    this.assertCat("EX0709;", "EX07090500;");

    this.openProfiles();
    this.tap("MULTI"); // load P1 -> restores AUTO 4d!
    this.assertOnOperatingScreen();
    this.assertCat("EX0709;", "EX07090004;");
    const p1Hang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(p1Hang - 240) <= 2, `recalled P1 AUTO 4d hang=${p1Hang}`);
    this.waitCleanRx();

    // 2. Bind stock Menu 07-09 to F+A (Menu Favorites), jump to 07-09, and step AUTO 4d -> AUTO 7d!
    this.assertCat("FK01W,FAV,A,MENU:0709;", "FK01V,FAV,A,MENU:0709;");
    this.chord("F", "A");
    this.assertInMenu("07-09", { editing: false });
    this.tap("MULTI"); // enter edit mode
    this.turnMulti(1, { stepMs: 45, settleMs: 180 });
    this.tap("MULTI"); // commit
    this.tap("F"); // exit menu
    this.assertOnOperatingScreen();
    this.assertCat("EX0709;", "EX07090007;");

    // 3. Coexistence with cw-decode: live paddle decodes AND uses AUTO 7d (420 ms at 20 WPM).
    this.cat("EX19101;KS020;", { waitMs: 150 });
    const decHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(decHang - 420) <= 2, `stacked cw-decode AUTO 7d hang=${decHang}`);
    this.waitCleanRx();
    assert.equal(this.subLine({ board: "panel" }), "              E");
    this.cat("EX19100;", { waitMs: 120 });

    // 4. Quick Tune (tx-bus) uses stock path and recovers cleanly to AUTO 7d afterward.
    this.setMeters({ fwdPower: 100, revPower: 0 });
    this.startQuickTune();
    this.advance(200);
    this.tap("MULTI");
    this.waitCleanRx(4000);
    const postQtHang = this.tapPaddleAndMeasureHang({ dot: true, holdMs: 18 });
    assert.ok(Math.abs(postQtHang - 420) <= 2, `post-Quick-Tune AUTO 7d hang=${postQtHang}`);
    this.waitCleanRx();
    this.assertWdtHealthy();
  }
}
