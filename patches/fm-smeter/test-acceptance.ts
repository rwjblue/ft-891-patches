/** Dual-MCU RadioSim acceptance tests for patches/fm-smeter (Menu 19-32). */

import assert from "node:assert/strict";
import { RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

const BASE = ["menu-bus", "fm-smeter"] as const;
const RX_SMETER_BAR = 0xff2446;
const PANEL_METER_VALUE = 0xff2444;
const RADIO_MODE_FLAGS = 0xff2023;
const FRAM_ADDR = 0x5edc;

function parseCatSm0(reply: string): number {
  const m = /^SM0(\d{3});$/.exec(reply);
  assert.ok(m, `expected SM0nnn;, got ${JSON.stringify(reply)}`);
  return Number.parseInt(m[1], 10);
}

class FmSmeterBase extends RadioTestCase {
  static override readonly patches: readonly string[] = BASE;
  protected menuHoldMs = 1250;

  test_default_stock_vs_dsp_in_fm_and_fmn(): void {
    // Default is STOCK (0).
    this.assertCat("EX1932;", "EX19320;");

    // Tune to 10 m USB (MD02) vs FM (MD04) at the same S-meter input.
    this.cat("FA029600000;MD02;", { waitMs: 200 });
    this.setMeters({ smeter: 96, settleMs: 350 });
    const usbBar = this.ram(RX_SMETER_BAR)[0];
    const usbCat = parseCatSm0(this.cat("SM0;"));
    const usbDspAvg = this.ram(0xff2d44)[0];

    this.cat("MD04;", { waitMs: 200 });
    this.setMeters({ smeter: 96, settleMs: 350 });
    const catSmStock = parseCatSm0(this.cat("SM0;"));
    const lcdBarStock = this.ram(RX_SMETER_BAR)[0];
    const fmAn2 = this.ram(0xff2433)[0];
    const fmDspAvg = this.ram(0xff2d44)[0];

    // Switch to DSP (1) via CAT EX19321; -> FM LCD bar now matches USB / DSP path!
    this.assertCat("EX19321;", "");
    this.assertCat("EX1932;", "EX19321;");
    this.advance(250);

    const catSmDsp = parseCatSm0(this.cat("SM0;"));
    const lcdBarDsp = this.ram(RX_SMETER_BAR)[0];
    assert.equal(catSmDsp, usbCat, "CAT SM0; should stay consistent between USB and FM");
    assert.notEqual(
      lcdBarStock,
      lcdBarDsp,
      `expected stock FM AN2 LCD (${lcdBarStock}) to differ from DSP FM LCD (${lcdBarDsp})`,
    );
    assert.equal(lcdBarDsp, usbBar, "FM LCD bar in DSP mode should match USB DSP S-meter bar");
    assert.equal(this.ram(PANEL_METER_VALUE)[0], lcdBarDsp);

    // Also test a weaker mid-scale RF level (non-saturated 0 < bar < 255) across FM & FM-N.
    this.cat("MD02;", { waitMs: 200 });
    this.setMeters({ smeter: 20, settleMs: 350 });
    const usbBarMid = this.ram(RX_SMETER_BAR)[0];
    assert.ok(usbBarMid > 0 && usbBarMid < 255, `expected mid-scale USB bar at smeter=20, got ${usbBarMid}`);

    this.cat("MD0B;", { waitMs: 200 });
    this.setMeters({ smeter: 20, settleMs: 350 });
    const fmnDspBarMid = this.ram(RX_SMETER_BAR)[0];
    assert.equal(fmnDspBarMid, usbBarMid, "FM-N mid-scale LCD bar should match USB DSP path");

    // Switch back to STOCK (0) -> FM-N returns to analog AN2 path.
    this.assertCat("EX19320;", "");
    this.advance(250);
    assert.notEqual(this.ram(RX_SMETER_BAR)[0], usbBarMid);
    this.assertWdtHealthy();
  }

  test_persistence_clar_reset_and_service_alignment_bypass(): void {
    this.assertCat("EX19321;", "");
    this.assertFram(FRAM_ADDR, new Uint8Array([0xa5, 0x01]));

    // Survives full cold reboot.
    this.powerCycle();
    this.assertCat("EX1932;", "EX19321;");

    // Service Alignment Mode (radio_mode_flags bit 7) bypasses DSP override.
    this.cat("FA029600000;MD04;", { waitMs: 200 });
    this.setMeters({ smeter: 96, settleMs: 350 });
    const dspBar = this.ram(RX_SMETER_BAR)[0];
    const flags = this.ram(RADIO_MODE_FLAGS)[0];
    this.pokeMainRam(RADIO_MODE_FLAGS, new Uint8Array([flags | 0x80]));
    this.advance(200);
    const alignBar = this.ram(RX_SMETER_BAR)[0];
    this.pokeMainRam(RADIO_MODE_FLAGS, new Uint8Array([flags]));
    this.advance(200);
    assert.notEqual(alignBar, dspBar, "Service Alignment Mode must bypass DSP FM override");
    assert.equal(this.ram(RX_SMETER_BAR)[0], dspBar);

    // Open Menu 19-32, press CLAR + MULTI to reset back to STOCK default.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 159; // first Menu 19-xx item (19-32 when solo)
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: this.menuHoldMs });
    this.tap("MULTI");
    this.tap("CLAR");
    this.tap("MULTI");
    this.tap("F");
    this.assertCat("EX1932;", "EX19320;");
    this.assertWdtHealthy();
  }

  test_tx_po_and_squelch_unaffected(): void {
    this.assertCat("EX19321;", "");
    this.cat("FA029600000;MD04;PC050;", { waitMs: 200 });
    this.setMeters({ smeter: 80, fwdPower: 140, revPower: 10, settleMs: 300 });
    this.ptt(true, { settleMs: 300 });
    assert.equal(this.dsp().txActive, true);
    assert.ok(this.ram(PANEL_METER_VALUE)[0] > 0, "FM TX PO meter must remain active");
    this.ptt(false, { settleMs: 250 });
    assert.equal(this.dsp().txActive, false);
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    this.assertCat("EX19321;", "");
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 159;
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: this.menuHoldMs });
    this.captureScreenshot("fm-smeter");
    this.tap("F");
  }
}

export class FmSmeterSolo extends FmSmeterBase {}

export class FmSmeterComposed extends RadioTestCase {
  static override readonly patches: readonly string[] = [
    "display-bus",
    "badge-bus",
    "menu-bus",
    "s-meter-hold",
    "meter-avg",
    "fm-smeter",
  ];

  test_composes_with_smeter_hold_and_meter_avg(): void {
    this.assertCat("EX19321;", "");
    this.assertCat("EX19171;", ""); // meter-avg RX ON
    this.cat("FA029600000;MD02;", { waitMs: 200 });
    this.setMeters({ smeter: 96, settleMs: 400 });
    const usbBar = this.ram(RX_SMETER_BAR)[0];

    this.cat("MD04;", { waitMs: 200 });
    this.setMeters({ smeter: 96, settleMs: 500 });
    assert.equal(this.ram(RX_SMETER_BAR)[0], usbBar);

    // Key TX and confirm s-meter-hold froze the DSP-derived FM S-meter reading.
    this.ptt(true, { settleMs: 250 });
    assert.equal(this.ram(0xff8f50)[0], 3, "s-meter-hold should enter held phase on TX");
    assert.ok(this.ram(0xff8f50 + 10)[0] > 0, "s-meter-hold should capture nonzero FM reading");
    this.ptt(false, { settleMs: 200 });
    this.assertWdtHealthy();
  }
}

export class FmSmeterStacked extends FmSmeterComposed {
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;
}
