/** Acceptance tests for patches/dual-tx-meter on the full dual-MCU simulator. */

import assert from "node:assert/strict";
import { RadioTestCase, countLitPixels } from "../../tools/acceptance.ts";

const OP_OFF_CW_DECODE_FLAGS = 172;

// Page 4 LCD strip where dual-tx-meter draws badge (x=21..39) + framed bar (x=41..138).
const PAGE4_METER_REGION: readonly [number, number, number, number] = [20, 32, 120, 8];

const FRAM_DTM_ADDR = 0x5b7e;
const DTM_FRAM_MAGIC = 0xab;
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

export class DualTxMeterAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["menu-bus", "dual-tx-meter"] as const;

  test_rx_keeps_wire_bytes_zero_and_page4_stock(): void {
    this.assertOnOperatingScreen();
    this.assertDualTxMeter("NONE", { minBar: 0, maxBar: 0 });
  }

  test_tx_pairs_swr_below_po_and_restores_cleanly_on_rx(): void {
    this.assertOnOperatingScreen();
    this.cat("FA014200000;");
    const rxLcd = Uint8Array.from(this.lcd());

    // Inject forward + reflected power so both PO and SWR meters read non-zero.
    this.setMeters({ fwdPower: 0xc0, revPower: 0x10, alc: 0x70, idCurrent: 0x60 });
    this.ptt(true, { settleMs: 350 });

    // Stock default TX meter is PO -> dual-tx-meter pairs SWR on Page 4 across MAIN -> PANEL.
    assert.equal(this.sim.status().txLed, true);
    this.assertDualTxMeter("SWR", { minBar: 50 });
    this.assertLcdChanged(rxLcd, { region: PAGE4_METER_REGION, minDiffPixels: 20 });

    // Returning to RX clears the wire bytes immediately and restores Page 4.
    this.ptt(false, { settleMs: 350 });
    this.assertDualTxMeter("NONE", { minBar: 0, maxBar: 0 });
  }

  test_secondary_swr_bar_tracks_reflected_power_adc(): void {
    this.cat("FA014200000;");
    this.setMeters({ fwdPower: 0xc0, revPower: 0x04 });
    this.ptt(true, { settleMs: 350 });
    const lowSwr = this.dualTxMeter();
    assert.equal(lowSwr.mainSecondaryName, "SWR");
    assert.equal(lowSwr.panelSecondaryName, "SWR");

    this.setMeters({ fwdPower: 0xc0, revPower: 0x10, settleMs: 350 });
    const midSwr = this.dualTxMeter();
    assert.equal(midSwr.mainSecondaryName, "SWR");
    assert.equal(midSwr.panelSecondaryName, "SWR");
    assert.ok(midSwr.panelSecondaryBar > lowSwr.panelSecondaryBar);

    this.setMeters({ fwdPower: 0xc0, revPower: 0x20, settleMs: 350 });
    const highSwr = this.dualTxMeter();
    assert.ok(highSwr.panelSecondaryBar > midSwr.panelSecondaryBar);

    this.ptt(false, { settleMs: 250 });
  }

  test_menu_19_14_ui_cat_erased_fram_and_persistence(): void {
    // Erased FRAM defaults to AUTO (0) without touching FRAM on read.
    this.assertFram(FRAM_DTM_ADDR, new Uint8Array([0xff, 0xff]));
    this.assertCat("EX1914;", "EX19140;");
    this.assertFram(FRAM_DTM_ADDR, new Uint8Array([0xff, 0xff]));

    // Out-of-range CAT write is rejected cleanly.
    this.assertCat("EX19146;", "?;");
    this.assertCat("EX1914;", "EX19140;");

    // Navigate Menu 18-03 -> 19-14 DUAL TX MTR, step to ALC (2), commit, verify FRAM.
    seedMenuCursor(this, 0x9e, 3); // 18-03
    this.longHold("F", { holdMs: 1250 });
    this.assertInMenu(0x9e, { editing: false });
    this.turnMulti(1); // 19-14 (only installed 19-xx item -> live index 159)
    this.assertInMenu(159, { editing: false });
    let [num, grp, title, val] = readPanelMenuRow(this, 3);
    assert.equal(num, "19-14");
    assert.equal(grp.trim(), "MODS");
    assert.equal(title.trim(), "DUAL TX MTR");
    assert.equal(val.trim(), "AUTO");

    this.tap("MULTI");
    this.assertInMenu(159, { editing: true });
    this.turnMulti(2); // AUTO -> PO -> ALC
    [, , , val] = readPanelMenuRow(this, 3);
    assert.equal(val.trim(), "ALC");
    this.tap("MULTI"); // commit
    this.assertInMenu(159, { editing: false });
    this.assertFram(FRAM_DTM_ADDR, new Uint8Array([DTM_FRAM_MAGIC, 2]));
    this.assertCat("EX1914;", "EX19142;");

    // Exit menu, power cycle, and confirm persistence across reboot.
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();
    this.assertCat("EX1914;", "EX19142;");

    // Verify [CLAR] inside Menu 19-14 edit mode resets to default AUTO (0).
    seedMenuCursor(this, 0x9e, 3);
    this.longHold("F", { holdMs: 1250 });
    this.turnMulti(1);
    this.tap("MULTI");
    this.tap("CLAR");
    [, , , val] = readPanelMenuRow(this, 3);
    assert.equal(val.trim(), "AUTO");
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertCat("EX1914;", "EX19140;");
    this.assertFram(FRAM_DTM_ADDR, new Uint8Array([DTM_FRAM_MAGIC, 0]));
    this.assertWdtHealthy();
  }

  test_all_secondary_meter_choices_on_live_tx_including_swr_plus_alc(): void {
    // USB mode with Speech Processor ON so COMP meter is live alongside PO/ALC/SWR/ID.
    for (const cmd of ["FA014200000;", "MD02;", "PR01;", "PL050;"]) {
      assert.equal(this.cat(cmd, { waitMs: 150 }), "", cmd);
    }
    // Set primary TX meter to SWR (MS3;) — the exact #293 station setup (SWR + ALC).
    this.assertCat("MS3;", "");
    this.setMeters({
      fwdPower: 0xc0,
      revPower: 0x18,
      alc: 0x78,
      txComp: 20,
      idCurrent: 0x68,
      settleMs: 250,
    });

    // Exercise every Menu 19-14 setting on live TX with SWR as primary:
    //   0=AUTO -> PO, 1=PO, 2=ALC (SWR+ALC!), 3=SWR (same-as-primary), 4=COMP, 5=ID
    const cases: readonly (readonly [number, string])[] = [
      [0, "PO"],
      [1, "PO"],
      [2, "ALC"],
      [3, "SWR"],
      [4, "COMP"],
      [5, "ID"],
    ];
    for (const [cfgVal, expectedSec] of cases) {
      this.assertCat(`EX1914${cfgVal};`, "");
      this.assertCat("EX1914;", `EX1914${cfgVal};`);
      const rxLcd = Uint8Array.from(this.lcd());
      this.ptt(true, { settleMs: 450 });
      try {
        assert.equal(this.sim.status().txLed, true, `[EX1914=${cfgVal} ${expectedSec}]`);
        this.waitUntil(
          () => {
            const dm = this.dualTxMeter();
            return (
              dm.mainSecondaryName === expectedSec &&
              dm.panelSecondaryName === expectedSec &&
              dm.panelSecondaryBar >= 1
            );
          },
          {
            timeoutMs: 1000,
            pollMs: 37,
            description: `EX1914=${cfgVal} PANEL secondary ${expectedSec}`,
          },
        );
        // Primary stays SWR (scale 2) throughout.
        assert.equal(this.dualTxMeter().primaryModeByte & 0x07, 2);
        this.assertLcdChanged(rxLcd, { region: PAGE4_METER_REGION, minDiffPixels: 20 });
      } finally {
        this.ptt(false, { settleMs: 450 });
      }
      this.assertDualTxMeter("NONE", { minBar: 0, maxBar: 0 });
      assert.deepEqual(
        this.lcd().subarray(4 * 160 + 20, 4 * 160 + 140),
        rxLcd.subarray(4 * 160 + 20, 4 * 160 + 140),
      );
    }

    // Verify SWR + ALC persists across power cycle and works immediately on TX.
    this.assertCat("EX19142;", "");
    this.powerCycle();
    this.assertCat("EX1914;", "EX19142;");
    this.assertCat("FA014200000;", "");
    this.assertCat("MS3;", "");
    this.setMeters({ fwdPower: 0xc0, revPower: 0x18, alc: 0x78, settleMs: 200 });
    this.ptt(true, { settleMs: 400 });
    this.assertDualTxMeter("ALC", { minBar: 1 });
    this.ptt(false, { settleMs: 350 });
    this.assertDualTxMeter("NONE", { minBar: 0, maxBar: 0 });
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    this.assertOnOperatingScreen();
    this.cat("FA014200000;MD02;");
    this.setMeters({ smeter: 110, fwdPower: 0xc0, revPower: 0x06, settleMs: 250 });
    const rxFb = Uint8Array.from(this.lcd());

    this.ptt(true, { settleMs: 400 });
    assert.equal(this.sim.status().txLed, true);
    this.assertDualTxMeter("SWR", { minBar: 10 });
    const txFb = Uint8Array.from(this.lcd());

    this.ptt(false, { settleMs: 250 });
    this.captureScreenshotStrip("dual-tx-meter", [
      { fb: rxFb, label: "RX (stock)" },
      { fb: txFb, label: "TX (PO + SWR)" },
    ]);
  }
}

/** Verify Menu 19-14 binds cleanly to A/B/C, F+A/B/C, and F+MULTI hotkeys (#290/#293). */
export class DualTxMeterHotkeyTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "menu-bus",
    "dual-tx-meter",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
  ] as const;

  test_bind_and_live_adjust_across_all_hotkey_surfaces(): void {
    this.assertOnOperatingScreen();
    this.assertCat("FA014200000;MD02;", "");
    this.assertCat("EX1914;", "EX19140;");

    // 1. Plain [A] via softkey-pages (MODEKEYS): query, bind, tap -> live edit -> step -> commit
    this.assertCat("FK01Q,MODEKEYS,SSBA,MENU:1914;", "FK01Q,MODEKEYS,SSBA,MENU:1914,Y;");
    this.assertCat("FK01W,MODEKEYS,SSBA,MENU:1914;", "FK01V,MODEKEYS,SSBA,MENU:1914;");
    this.tap("A");
    this.assertToast("DUAL TX MTR", { board: "panel" });
    this.turnMulti(1); // AUTO (0) -> PO (1)
    this.assertCat("EX1914;", "EX19141;");
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });

    // 2. Shift [F]+[B] via menu-favorites (FAV): bind, recall -> live edit -> step -> ALC (2)
    this.assertCat("FK01Q,FAV,B,MENU:1914;", "FK01Q,FAV,B,MENU:1914,Y;");
    this.assertCat("FK01W,FAV,B,MENU:1914;", "FK01V,FAV,B,MENU:1914;");
    this.chord("F", "B");
    this.assertToast("DUAL TX MTR", { board: "panel" });
    this.turnMulti(1); // PO (1) -> ALC (2)
    this.assertCat("EX1914;", "EX19142;");
    this.tap("MULTI");
    this.assertNoToast({ board: "panel" });

    // 3. Shift [F]+MULTI via shift-multi: bind, preview "MLT:DUAL TX MTR", F+turn live-steps -> SWR (3)
    this.assertCat("FK01Q,MULTI,SHIFT,MENU:1914;", "FK01Q,MULTI,SHIFT,MENU:1914,Y;");
    this.assertCat("FK01W,MULTI,SHIFT,MENU:1914;", "FK01V,MULTI,SHIFT,MENU:1914;");
    this.hold(
      "F",
      () => {
        this.assertSubLine("MLT:DUAL TX MTR", { board: "panel" });
        this.turnMulti(1); // ALC (2) -> SWR (3)
        this.assertToast("DUAL TX MTR", { board: "panel" });
      },
      { holdMs: 550 },
    );
    this.assertNoToast({ board: "panel" });
    this.assertCat("EX1914;", "EX19143;");

    // Verify persisted SWR (3) survives reboot and drives live TX secondary meter.
    this.powerCycle();
    this.assertCat("EX1914;", "EX19143;");
    this.assertCat("FA014200000;MS1;", ""); // Primary ALC, explicit secondary SWR
    this.setMeters({ fwdPower: 0xc0, revPower: 0x18, alc: 0x78, settleMs: 200 });
    this.ptt(true, { settleMs: 400 });
    this.assertDualTxMeter("SWR", { minBar: 1 });
    this.ptt(false, { settleMs: 350 });
    this.assertDualTxMeter("NONE", { minBar: 0, maxBar: 0 });
    this.assertWdtHealthy();
  }
}

/** Verify dual-tx-meter 1.2+ Page-4 horizontal split when stacked with cw-decode 1.1+ (#346). */
export class DualTxMeterCwSplitTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "cw-decode",
    "dual-tx-meter",
  ] as const;

  test_cw_tx_splits_page4_and_clips_to_last_10_chars(): void {
    for (const cmd of ["FA014060000;", "MD03;", "BI1;", "KR1;", "KS040;", "SD0600;", "EX19101;"]) {
      assert.equal(this.cat(cmd, { waitMs: 180 }), "", cmd);
    }
    this.setMeters({ fwdPower: 0xc0, revPower: 0x10, settleMs: 150 });
    const rxPage5 = Uint8Array.from(this.lcd().subarray(5 * 160, 6 * 160));

    // Send >10 characters so the 15-char buffer scrolls past 10 chars ("CQ N1RWJ CQ N1R").
    const dit = 30;
    const seq = "-.-. --.-/-. .---- .-. .-- .---/-.-. --.-/-. .---- .-.";
    for (const sym of seq) {
      if (sym === " ") {
        this.sim.stepMs(2 * dit);
      } else if (sym === "/") {
        this.sim.stepMs(6 * dit);
      } else {
        const mark = sym === "." ? dit : 3 * dit;
        const hold = Math.min(20, dit);
        this.cwKey({ dot: sym === ".", dash: sym === "-", settleMs: hold });
        this.cwKey({ settleMs: mark + dit - hold });
      }
    }
    this.sim.stepMs(2 * dit + 120);

    // Confirm 15-char buffer filled and TX split active on PANEL.
    assert.equal(this.subLine({ board: "panel" }), "CQ N1RWJ CQ N1R");
    assert.equal(this.sim.status().txLed, true);
    this.assertDualTxMeter("SWR", { minBar: 0 });
    assert.equal(this.operatingPayload({ board: "panel" })[OP_OFF_CW_DECODE_FLAGS] & 1, 1);

    const page4 = Uint8Array.from(this.lcd().subarray(4 * 160, 5 * 160));
    assert.equal(page4[41], 0x7f, "compact bar left border x=41");
    assert.equal(page4[74], 0x7f, "compact bar right border x=74");
    assert.equal(page4[75], 0x00, "2-px blank gap x=75");
    assert.equal(page4[76], 0x00, "2-px blank gap x=76");
    assert.equal(page4[138], 0x00, "no full-width border x=138");
    let lit = 0;
    for (let x = 77; x <= 136; x++) {
      assert.equal(page4[x] & 0xc1, 0, `x=${x} stays within y=33..37`);
      lit += countLitPixels(this.lcd(), [x, 32, 1, 8]);
    }
    assert.ok(lit >= 30, `expected 10-char small_6px tail pixels, got ${lit}`);
    assert.deepEqual(this.lcd().subarray(5 * 160, 6 * 160), rxPage5);

    // Wait for break-in RX return and confirm full 15-char CW ticker restores.
    this.advance(900);
    this.assertDualTxMeter("NONE", { minBar: 0, maxBar: 0 });
    assert.equal(this.subLine({ board: "panel" }), "CQ N1RWJ CQ N1R");
    const rxPage4 = Uint8Array.from(this.lcd().subarray(4 * 160, 5 * 160));
    assert.notEqual(rxPage4[41], 0x7f);
    assert.notEqual(rxPage4[74], 0x7f);
    assert.deepEqual(this.lcd().subarray(5 * 160, 6 * 160), rxPage5);
    this.assertWdtHealthy();
  }
}
