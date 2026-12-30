/** Rolling Average Meter (Ghost Meter, Menu 19-17) dual-MCU RadioSim acceptance tests. */

import assert from "node:assert/strict";
import {
  type AcceptanceSession,
  RadioTestCase,
  UPSTREAM_RECOMMENDED,
} from "../../tools/acceptance.ts";

const MA_STATE = 0xff9700;
const MA_FRAM = 0x5ec8;
const PANEL_BAR_BASE = 0xff26ff;
const PANEL_OP_METER_AVG = 0xff2a06;
const PANEL_OP_METER_MODE = 0xff2967;
const PANEL_PEAK_VAL = 0xff2d4c;
const PANEL_CUR_COLS = 0xff2d51;
const MAIN_TX_SEQ = 0xff23fc;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function panelBarCols(tc: RadioTestCase): Uint8Array {
  return tc.panelRam(PANEL_BAR_BASE, 98);
}

class MeterAvgBase extends RadioTestCase {
  static override readonly patches: readonly string[] = ["meter-avg", "menu-bus", "display-bus"];

  protected waitMeterAvgByte(
    predicate: (b: number) => boolean,
    description: string,
    timeoutMs = 2000,
  ): number {
    this.waitUntil(() => predicate(this.panelRam(PANEL_OP_METER_AVG)[0]), {
      timeoutMs,
      pollMs: 10,
      description,
    });
    return this.panelRam(PANEL_OP_METER_AVG)[0];
  }
}

export class MeterAvgCore extends MeterAvgBase {
  test_menu_cat_fram_persistence_and_off_stock_parity(): void {
    // Default is OFF (0); out-of-range rejected.
    this.assertCat("EX1917;", "EX19170;");
    this.assertCat("EX19173;", "?;");

    // With OFF and a live S-meter reading, op_meter_avg must stay 0 and bar pixels stock.
    this.cat("FA014074000;MD02;EX02050;", { waitMs: 200 });
    this.setMeters({ smeter: 128, settleMs: 1200 });
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 0);
    const barOff = panelBarCols(this);
    // All lit bar columns must be solid 0x7c (no 0x44 white notch anywhere).
    for (let i = 0; i < 98; i++) {
      assert.notEqual(barOff[i] & 0x7c, 0x44, `unexpected notch at col ${i} when OFF`);
    }

    // Corrupt FRAM (bad complement) + cursor on 18-03 -> power cycle defaults to OFF.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x156] = 0x9e;
    fram[0x157] = 3;
    fram[MA_FRAM] = 0x4d;
    fram[MA_FRAM + 1] = 0x01;
    fram[MA_FRAM + 2] = 0x02;
    fram[MA_FRAM + 3] = 0x00; // bad complement
    this.sim.loadFram(fram);
    this.powerCycle();
    this.assertCat("EX1917;", "EX19170;");

    // Browse Menu 18-03 -> 19-17 METER AVG, step OFF -> RX -> RX+PO, CLAR -> OFF, commit RX+PO.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu("18-03", { editing: false });
    this.turnMulti(1);
    this.assertInMenu(159, { editing: false });
    const row = 0xff2a8c + 50 * this.ram(0xff8cd7)[0];
    assert.deepEqual(this.panelRam(row, 30), asciiBytes("19-17MODS      METER AVG      "));
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("OFF       "));

    this.tap("MULTI");
    this.turnMulti(1);
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("RX        "));
    this.turnMulti(1);
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("RX+PO     "));
    this.tap("CLAR");
    assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes("OFF       "));
    this.turnMulti(1);
    this.turnMulti(1);
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();

    this.assertFram(MA_FRAM, new Uint8Array([0x4d, 0x01, 0x02, 0xfd]));
    this.powerCycle();
    this.assertCat("EX1917;", "EX19172;");
    this.assertWdtHealthy();
  }

  test_rx_averaging_zero_notch_tick_decay_and_steady_frame_silence(): void {
    // Use FM (MD04) so RadioSim's smeter input drives stock's linear ADC S-meter path (0..255).
    this.cat("FA014074000;MD04;EX02050;EX19171;", { waitMs: 250 });

    // Genuine zero counts: after a full 1 s window at 0, op_meter_avg == 1 (cols [0,1] tick 0x38).
    this.setMeters({ smeter: 0, settleMs: 1150 });
    assert.equal(this.ram(0xff2444)[0], 0, "FM smeter=0 should produce genuine 0 display byte");
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 1);
    const barZero = panelBarCols(this);
    assert.equal(barZero[0] & 0x7c, 0x38, "genuine zero tick col 0");
    assert.equal(barZero[1] & 0x7c, 0x38, "genuine zero tick col 1");

    // Fill 100% of window at steady high reading, verify white notch inside bar.
    this.setMeters({ smeter: 192, settleMs: 1200 });
    const highMeter = this.ram(0xff2444)[0];
    const wantHighByte = Math.min(98, Math.round((highMeter * 98) / 256)) + 1;
    const steadyAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    assert.ok(
      Math.abs(steadyAvg - wantHighByte) <= 1,
      `steady high avg byte=${steadyAvg}, want ${wantHighByte} (meter=${highMeter})`,
    );
    const steadyCol0 = Math.min(96, Math.max(0, steadyAvg - 3));
    const barFull = panelBarCols(this);
    assert.equal(barFull[steadyCol0] & 0x7c, 0x44, "white notch inside black bar (col0)");
    assert.equal(barFull[steadyCol0 + 1] & 0x7c, 0x44, "white notch inside black bar (col1)");

    // Drop live signal to 0: local bar decay (0x007f7c) steps bar down below the average;
    // the average marker must transition smoothly to a black tick (0x38) beyond the bar!
    this.setMeters({ smeter: 0, settleMs: 320 });
    const midAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    const curCols = this.panelRam(PANEL_CUR_COLS)[0];
    assert.ok(midAvg > 30, `rolling average should still be >30 after 320 ms drop (got ${midAvg})`);
    assert.ok(curCols < midAvg - 5, `live bar (${curCols}) should have decayed below avg (${midAvg})`);
    const tickCol0 = Math.min(96, Math.max(0, midAvg - 3));
    const barDecayed = panelBarCols(this);
    assert.equal(barDecayed[tickCol0] & 0x7c, 0x38, "black tick beyond decayed bar (col0)");
    assert.equal(barDecayed[tickCol0 + 1] & 0x7c, 0x38, "black tick beyond decayed bar (col1)");

    // Step 500 ms at low level + 500 ms at high level -> converges to midpoint mean.
    this.cat("FA014080000;", { waitMs: 120 });
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 0, "retune must clear marker");
    this.setMeters({ smeter: 64, settleMs: 600 }); // 100 ms settle + 500 ms @ low
    const lowMeter = this.ram(0xff2444)[0];
    this.setMeters({ smeter: 192, settleMs: 500 }); // 500 ms @ high
    const hiMeter = this.ram(0xff2444)[0];
    const wantSplitByte = Math.min(98, Math.round((((lowMeter + hiMeter) / 2) * 98) / 256)) + 1;
    const mainSplitAvg = this.ram(MA_STATE + 21)[0];
    const splitAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    assert.ok(
      Math.abs(mainSplitAvg - wantSplitByte) <= 2,
      `MAIN 500ms@${lowMeter} + 500ms@${hiMeter} should be ~${wantSplitByte}, got ${mainSplitAvg}`,
    );
    // PANEL lags MAIN by up to one 50 ms operating-frame period + ~18 ms UART transfer
    // (~3.5 columns during a 59->195 step), so allow 0..4 columns of delivery lag behind MAIN.
    assert.ok(
      splitAvg <= mainSplitAvg && mainSplitAvg - splitAvg <= 4,
      `PANEL avg ${splitAvg} should track MAIN avg ${mainSplitAvg} within 1 frame (want ~${wantSplitByte})`,
    );

    // Steady reading must not emit extra MAIN->PANEL operating frames once converged.
    this.setMeters({ smeter: 192, settleMs: 1200 });
    const stBefore = this.sim.status();
    this.advance(400);
    const stAfter = this.sim.status();
    assert.equal(
      stAfter.lcdWriteCount,
      stBefore.lcdWriteCount,
      "steady average must not trigger operating redraws",
    );
    assert.ok(
      stAfter.sci5TxTotal - stBefore.sci5TxTotal < 184,
      `steady average must not send periodic 0x20 operating frames (sent ${stAfter.sci5TxTotal - stBefore.sci5TxTotal} B)`,
    );
    this.assertWdtHealthy();
  }

  test_peak_hold_collision_and_peak_expiry_redraw(): void {
    // Enable stock 02-05 PEAK HOLD = 0.5 s (EX02051;) and METER AVG = RX on FM linear path.
    this.cat("FA014074000;MD04;EX02051;EX19171;", { waitMs: 250 });
    // Steady S-meter at 128 -> both stock peak and rolling average converge on the same columns.
    this.setMeters({ smeter: 128, settleMs: 1200 });
    const avgByte = this.panelRam(PANEL_OP_METER_AVG)[0];
    assert.ok(avgByte >= 20 && avgByte <= 90, `expected mid-scale avg, got ${avgByte}`);
    assert.notEqual(this.panelRam(PANEL_OP_METER_MODE)[0] & 0xc0, 0);
    assert.notEqual(this.panelRam(PANEL_PEAK_VAL)[0], 0);

    // While peak overlaps average, stock peak pixels must stay 0x7c (average hidden).
    const c0 = Math.min(96, Math.max(0, avgByte - 3));
    const barOverlap = panelBarCols(this);
    assert.equal(barOverlap[c0] & 0x7c, 0x7c, "peak col0 must not be notched by average");
    assert.equal(barOverlap[c0 + 1] & 0x7c, 0x7c, "peak col1 must not be notched by average");

    // Drop signal to 0 so peak expires in ~0.5 s while average is still non-zero and decaying.
    // After peak expires (0x0080e8 redraw), peak clears and average tick (0x38) must be visible!
    this.setMeters({ smeter: 0, settleMs: 0 });
    this.waitUntil(
      () =>
        this.panelRam(PANEL_PEAK_VAL)[0] === 0 &&
        this.panelRam(PANEL_CUR_COLS)[0] + 4 < this.panelRam(PANEL_OP_METER_AVG)[0],
      {
        timeoutMs: 1500,
        pollMs: 10,
        description: "stock 0.5s peak hold expiry and bar decay below average",
      },
    );
    const postExpAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    assert.ok(postExpAvg >= 10, `average should still be visible on peak expiry (got ${postExpAvg})`);
    const expCol0 = Math.min(96, Math.max(0, postExpAvg - 3));
    const barPostExp = panelBarCols(this);
    assert.equal(barPostExp[expCol0] & 0x7c, 0x38, "average tick restored on peak expiry (col0)");
    assert.equal(barPostExp[expCol0 + 1] & 0x7c, 0x38, "average tick restored on peak expiry (col1)");
    this.assertWdtHealthy();
  }

  test_tx_po_overrides_cw_gate_gap_and_screen_transitions(): void {
    // MS2; = PO (internal tx_meter_select 0), MS3; = SWR (2), MS1; = ALC (1).
    this.cat("FA014200000;MD02;MS2;EX02050;EX19171;", { waitMs: 250 });

    // 1. In RX-only mode (1), TX PO must clear and stay hidden.
    this.setMeters({ smeter: 128, fwdPower: 0xc0, revPower: 0x04, settleMs: 350 });
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] > 0);
    this.ptt(true, { settleMs: 500 });
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 0, "RX-only mode must hide on TX");
    this.ptt(false, { settleMs: 350 });
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] > 0, "RX resumes after TX");

    // 2. In RX+PO mode (2), primary TX PO shows average; switching to SWR (MS3) hides it.
    this.cat("EX19172;", { waitMs: 120 });
    this.ptt(true, { settleMs: 500 });
    const poAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    assert.ok(poAvg > 1, `RX+PO primary PO should show average (got ${poAvg})`);

    // Synthetic ATAS bit 5 override while PO selected -> MUST hide even if PANEL shows PO!
    const origAtas = this.ram(0xff2054)[0];
    this.pokeMainRam(0xff2054, new Uint8Array([origAtas | 0x20]));
    this.advance(120);
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 0, "ATAS bit 5 override must hide average");
    this.pokeMainRam(0xff2054, new Uint8Array([origAtas]));
    this.advance(400);
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] > 1, "PO resumes after ATAS override clears");

    // Synthetic external-tuner bit 7 override while PO selected -> MUST hide!
    const origTuner = this.ram(0xff2027)[0];
    this.pokeMainRam(0xff2027, new Uint8Array([origTuner | 0x80]));
    this.advance(120);
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 0, "ext-tuner bit 7 override must hide average");
    this.pokeMainRam(0xff2027, new Uint8Array([origTuner]));
    this.advance(400);
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] > 1, "PO resumes after ext-tuner clears");

    // Switch primary TX meter to SWR (MS3) -> hides; back to PO (MS2) -> resumes.
    this.cat("MS3;", { waitMs: 150 });
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 0, "TX SWR must hide average");
    this.cat("MS2;", { waitMs: 400 });
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] > 1, "TX PO resumes on MS2");
    this.ptt(false, { settleMs: 350 });

    // 3. F-LIST entry/exit leaves no stale marker byte.
    this.tap("F");
    this.advance(150);
    assert.equal(this.ram(MA_STATE + 21)[0], 0, "F-LIST/non-op clears pub byte");
    this.longHold("F");
    this.assertOnOperatingScreen();
    this.advance(400);
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] > 0);

    // 4. CW gate gap clears average during semi-break-in hang.
    this.cat("FA014060000;MD03;BI1;KR0;SD0500;", { waitMs: 250 });
    this.cwKey({ dot: true, settleMs: 400 });
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] > 1, "CW key-down PO average active");
    this.cwKey({ settleMs: 0 });
    this.waitUntil(() => this.ram(MAIN_TX_SEQ)[0] === 5, {
      timeoutMs: 500,
      pollMs: 5,
      description: "CW hang state 5 (gate gap)",
    });
    this.advance(80);
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 0, "CW gate gap must clear average");
    this.waitUntil(() => this.ram(MAIN_TX_SEQ)[0] === 0, {
      timeoutMs: 1500,
      pollMs: 10,
      description: "return to RX after CW hang",
    });
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    // Realistic 20m USB scene with stock 02-05 PEAK HOLD (1.0 s) enabled so
    // operators see how live level, 1-second rolling average, and peak hold complement each other.
    this.cat("FA014230000;MD02;EX02052;EX19171;", { waitMs: 250 });

    // 1. Voice surge: settle at a moderate baseline (~S5, ~35 cols), then jump to a stronger
    //    syllable peak (~S9+30, ~82 cols) so the live bar extends well past the 1-second rolling
    //    average (~44 cols), placing the 2x3 white notch cleanly inside the solid bar.
    this.setMeters({ smeter: 10, settleMs: 850 });
    this.setMeters({ smeter: 22, settleMs: 200 });
    const surgeAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    const surgeCur = this.panelRam(PANEL_CUR_COLS)[0];
    assert.ok(
      surgeAvg > 25 && surgeCur > surgeAvg + 20,
      `expected notch clearly inside surge bar (avg=${surgeAvg}, cur=${surgeCur})`,
    );
    const insideBarFb = Uint8Array.from(this.lcd());

    // 2. Voice dip: drop to a lower non-zero level (~S3, ~20 cols) while 02-05 peak hold is
    //    still active at ~82 cols, showing all three at once: live bar < 2x3 avg tick < 2x5 peak.
    this.setMeters({ smeter: 6, settleMs: 360 });
    const dipAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    const dipCur = this.panelRam(PANEL_CUR_COLS)[0];
    const dipPeak = this.panelRam(PANEL_PEAK_VAL)[0];
    assert.ok(
      dipCur >= 12 && dipAvg > dipCur + 10 && dipPeak > 0,
      `expected live < avg tick < peak hold (cur=${dipCur}, avg=${dipAvg}, peak=${dipPeak})`,
    );
    const beyondBarFb = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("meter-avg", [
      { fb: insideBarFb, label: "SSB surge: 2x3 avg notch inside live bar" },
      { fb: beyondBarFb, label: "SSB dip: live bar, 2x3 avg tick, 2x5 peak" },
    ]);
  }
}

export class MeterAvgStacked extends MeterAvgBase {
  static override readonly patches: readonly string[] = [
    "meter-avg",
    "menu-bus",
    "display-bus",
    "badge-bus",
    "lifecycle-bus",
    "key-bus",
    "s-meter-hold",
    "swr-meter",
    "swr-hold",
    "dual-tx-meter",
    "eco-dim",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
  ];
  static override readonly upstreamPatches: readonly string[] = UPSTREAM_RECOMMENDED;

  test_coexistence_with_holds_dual_tx_eco_dim_and_voltmeter(): void {
    this.cat("FA014200000;MD02;MS2;EX02050;EX19172;EX19140;", { waitMs: 250 });

    // Bind Menu 19-17 to Shift favorite F+A and verify CAT FK query/write works.
    this.assertCat("FK01Q,FAV,A,MENU:1917;", "FK01Q,FAV,A,MENU:1917,Y;");
    this.assertCat("FK01W,FAV,A,MENU:1917;", "FK01V,FAV,A,MENU:1917;");

    // RX average works alongside s-meter-hold, eco-dim, and voltmeter.
    this.setMeters({ smeter: 140, fwdPower: 130, revPower: 25, vddAdc: 185, settleMs: 450 });
    const rxAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    assert.ok(rxAvg >= 50, `stacked RX avg=${rxAvg}`);

    // TX: primary PO shows Ghost Meter average, Dual TX page-4 secondary bar is drawn cleanly
    // without any Ghost Meter notch on page 4, and S-Meter Hold badge still appears!
    this.ptt(true, { settleMs: 500 });
    const txAvg = this.panelRam(PANEL_OP_METER_AVG)[0];
    assert.ok(txAvg > 1, `stacked TX PO avg=${txAvg}`);
    assert.notEqual(this.panelRam(0xff2a03)[0] & 0x80, 0, "Dual TX active on page 4");
    // Page 4 secondary bar interior uses 0x5d (fill) or 0x41/0x63 (empty/tick), never 0x38/0x44.
    const page4Bar = this.panelRam(0xff2776 + 42, 96);
    for (let i = 0; i < 96; i++) {
      const b = page4Bar[i];
      assert.ok(
        b === 0x5d || b === 0x41 || b === 0x63,
        `Dual TX page-4 col ${i} corrupted: 0x${b.toString(16)}`,
      );
    }

    this.ptt(false, { settleMs: 400 });
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] >= 50, "RX avg restored after TX");
    this.assertWdtHealthy();
  }
}

export class MeterAvgMixedMainOnly extends RadioTestCase {
  static override readonly patches: readonly string[] = ["meter-avg", "menu-bus", "display-bus"];
  static override readonly stockPanel = true;

  test_patched_main_with_stock_panel_is_safe(): void {
    this.cat("FA014074000;MD02;EX02050;EX19172;", { waitMs: 250 });
    this.setMeters({ smeter: 128, settleMs: 450 });
    // Stock PANEL receives byte 171 safely in RAM and draws stock solid bar without notch.
    assert.ok(this.panelRam(PANEL_OP_METER_AVG)[0] > 0);
    const bar = panelBarCols(this);
    for (let i = 0; i < 98; i++) {
      assert.notEqual(bar[i] & 0x7c, 0x44);
    }
    this.assertWdtHealthy();
  }
}

export class MeterAvgMixedPanelOnly extends RadioTestCase {
  static override readonly patches: readonly string[] = [];

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    const [, panel] = session.buildStack(["meter-avg", "menu-bus", "display-bus"], []);
    return [session.stockMain, panel];
  }

  test_stock_main_with_patched_panel_stays_stock(): void {
    this.cat("FA014074000;MD02;EX02050;", { waitMs: 250 });
    this.setMeters({ smeter: 128, settleMs: 450 });
    assert.equal(this.panelRam(PANEL_OP_METER_AVG)[0], 0);
    const bar = panelBarCols(this);
    for (let i = 0; i < 98; i++) {
      assert.notEqual(bar[i] & 0x7c, 0x44);
    }
    this.assertWdtHealthy();
  }
}
