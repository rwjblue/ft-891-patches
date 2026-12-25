/** Dual-MCU RadioSim acceptance tests for FT-891 CTCSS/DCS RX LPF Select (PD2) Sync Fix. */

import assert from "node:assert/strict";
import { RadioTestCase, RecommendedLayeredTestCase } from "../../tools/acceptance.ts";

// Stock MAIN 01-10 RAM & I/O addresses.
const MAIN_CTCSS_ISR_FLAGS = 0xff2052; // bit 4: RX CTCSS/DCS LPF select (1 = low cutoff / DCS)
const MAIN_CTCSS_TONE_INDEX = 0xff20b6; // 0..49 (0x13 = 127.3 Hz, 0x14 = 131.8 Hz)
const MAIN_DCS_CODE_INDEX = 0xff20b7; // 0..103
const MAIN_FUNC_SELECTED_ROW_ID = 0xff8cec; // bit 4 = TONE active, bit 3 = DCS active
const MAIN_IO_PDDDR = 0xfffb8c; // Port D direction (bit 2 = PD2 output)
const MAIN_IO_PDDR = 0xffff5c; // Port D data (bit 2 = PD2 CTCSS/DCS RX LPF, bit 5 = FM)

const TONE_ARMED_MASK = 0x10;
const DCS_ARMED_MASK = 0x08;
const PD2_MASK = 0x04;
const FM_MASK = 0x20;
const CTCSS_FLAG_LPF_LOW = 0x10;

function pd2(t: RadioTestCase): number {
  return t.sim.mainIoShadow(MAIN_IO_PDDR) & PD2_MASK ? 1 : 0;
}

function ctcssFlagBit4(t: RadioTestCase): number {
  return t.ram(MAIN_CTCSS_ISR_FLAGS, 1)[0] & CTCSS_FLAG_LPF_LOW ? 1 : 0;
}

function assertPd2MatchesFlag(t: RadioTestCase, expected: number): void {
  assert.equal(
    t.sim.mainIoShadow(MAIN_IO_PDDDR) & PD2_MASK,
    PD2_MASK,
    "PD2 direction must be output",
  );
  assert.equal(ctcssFlagBit4(t), expected);
  assert.equal(
    pd2(t),
    expected,
    `io_pddr bit 2 (PD2) must match ctcss_isr_flags bit 4 (${expected})`,
  );
}

function flistCellLabel(t: RadioTestCase, slot: number): string {
  const raw = t.panelRam(0xff2a19 + 20 + 6 * slot, 5);
  let out = "";
  for (let i = 0; i < raw.length; i++) {
    const b = raw[i];
    out += b < 0x80 ? String.fromCharCode(b) : "\ufffd";
  }
  return out.replace(/^[\x00 ]+|[\x00 ]+$/g, "");
}

/** Open FM SETTING in F-LIST, highlight TONE or DCS, and tap MULTI to arm it. */
function armFmFlistItem(t: RadioTestCase, targetLabel: string, armedMask: number): void {
  // Menu 05-10 FM SETTING must be ENABLE (1) for the FM SETTING page to appear.
  if (t.onOperatingScreen()) {
    assert.equal(t.cat("EX05101;", { waitMs: 160 }), "");
    t.tap("F", { settleMs: 180 });
  }
  t.assertInFlist();
  for (let i = 0; i < 10; i++) {
    if (t.flistSelectedLabel() === "FM SETTING") break;
    t.tap("F", { settleMs: 180 });
  }
  assert.equal(t.flistSelectedLabel(), "FM SETTING", "Could not reach FM SETTING F-LIST page");
  for (let i = 0; i < 10; i++) {
    const cursor = t.panelRam(0xff2a19, 1)[0];
    if (cursor < 10 && flistCellLabel(t, cursor) === targetLabel) break;
    t.turnMulti(1, { stepMs: 40, settleMs: 120 });
  }
  const cursor = t.panelRam(0xff2a19, 1)[0];
  assert.equal(
    flistCellLabel(t, cursor),
    targetLabel,
    `Could not highlight F-LIST item ${JSON.stringify(targetLabel)} (cursor=${cursor})`,
  );
  // Tap MULTI to arm live MULTI-knob adjustment (case 0x25 TONE or 0x26 DCS).
  t.tap("MULTI", { settleMs: 200 });
  assert.ok(
    Boolean(t.ram(MAIN_FUNC_SELECTED_ROW_ID, 1)[0] & armedMask),
    `Expected func_selected_row_id mask 0x${armedMask.toString(16)} armed after tapping MULTI`,
  );
}

export class CtcssLpfSyncAcceptance extends RadioTestCase {
  static override readonly patches = ["ctcss-lpf-sync"] as const;

  test_cold_boot_in_fm_tsql_low_high_and_dcs_sets_pd2_immediately(): void {
    // 1. FM TSQL (CT01; = CTCSS ENC/DEC) at 127.3 Hz (index 19 = 0x13 <= 0x13):
    //    Send CN00019; after CT01; so stock vfo_flush_to_fram commits both to FRAM.
    //    Cold boot must set PD2 = 1 without any subsequent tune, mode change, or PTT.
    assert.equal(this.cat("FA029600000;MD04;CT01;CN00019;", { waitMs: 250 }), "");
    this.assertCat("CT0;", "CT01;");
    this.assertCat("CN00;", "CN00019;");
    assertPd2MatchesFlag(this, 1);

    this.powerCycle();
    this.assertCat("MD0;", "MD04;");
    this.assertCat("CT0;", "CT01;");
    this.assertCat("CN00;", "CN00019;");
    assertPd2MatchesFlag(this, 1);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_PDDR) & FM_MASK, FM_MASK);

    // 2. FM TSQL at 131.8 Hz (index 20 = 0x14 >= 0x14): cold boot must keep PD2 = 0.
    assert.equal(this.cat("CT01;CN00020;", { waitMs: 250 }), "");
    assertPd2MatchesFlag(this, 0);

    this.powerCycle();
    this.assertCat("CT0;", "CT01;");
    this.assertCat("CN00;", "CN00020;");
    assertPd2MatchesFlag(this, 0);

    // 3. FM DCS (CT03;): cold boot must set PD2 = 1 immediately.
    assert.equal(this.cat("CT03;", { waitMs: 160 }), "");
    assert.equal(this.cat("CN01005;", { waitMs: 200 }), "");
    assertPd2MatchesFlag(this, 1);

    this.powerCycle();
    this.assertCat("CT0;", "CT03;");
    this.assertCat("CN01;", "CN01005;");
    assertPd2MatchesFlag(this, 1);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_PDDR) & FM_MASK, FM_MASK);
    this.assertWdtHealthy();
  }

  test_multi_knob_scroll_across_127_3_and_131_8_hz_and_dcs_updates_pd2(): void {
    // Configure FM TSQL (CT01;) at 127.3 Hz (index 19 = 0x13 -> PD2 = 1).
    assert.equal(this.cat("FA029600000;MD04;CT01;CN00019;", { waitMs: 250 }), "");
    assertPd2MatchesFlag(this, 1);
    const otherPdBefore = this.sim.mainIoShadow(MAIN_IO_PDDR) & (~PD2_MASK & 0xff);

    // Activate F-LIST TNE (case 0x25) on MULTI without tuning or touching VFO.
    armFmFlistItem(this, "TONE", TONE_ARMED_MASK);
    assertPd2MatchesFlag(this, 1);

    // Turn MULTI +1: 127.3 Hz (0x13) -> 131.8 Hz (0x14) must clear PD2 immediately.
    this.turnMulti(1, { stepMs: 40, settleMs: 120 });
    assert.equal(this.ram(MAIN_CTCSS_TONE_INDEX, 1)[0], 0x14);
    assertPd2MatchesFlag(this, 0);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_PDDR) & (~PD2_MASK & 0xff), otherPdBefore);

    // Turn MULTI -1: 131.8 Hz (0x14) -> 127.3 Hz (0x13) must set PD2 immediately.
    this.turnMulti(-1, { stepMs: 40, settleMs: 120 });
    assert.equal(this.ram(MAIN_CTCSS_TONE_INDEX, 1)[0], 0x13);
    assertPd2MatchesFlag(this, 1);
    assert.equal(this.sim.mainIoShadow(MAIN_IO_PDDR) & (~PD2_MASK & 0xff), otherPdBefore);

    // Dismiss TNE focus, switch to FM DCS (CT03;) and exercise MULTI case 0x26.
    this.tap("MULTI", { settleMs: 150 });
    assert.equal(this.cat("CT03;", { waitMs: 160 }), "");
    assert.equal(this.cat("CN01005;", { waitMs: 200 }), "");
    assertPd2MatchesFlag(this, 1);

    armFmFlistItem(this, "DCS", DCS_ARMED_MASK);
    this.turnMulti(1, { stepMs: 40, settleMs: 120 });
    assert.equal(this.ram(MAIN_DCS_CODE_INDEX, 1)[0], 6);
    assertPd2MatchesFlag(this, 1);
    this.assertWdtHealthy();
  }
}

/** Coexistence of ctcss-lpf-sync with the full Recommended stack. */
export class CtcssLpfSyncRecommendedStackAcceptance extends RecommendedLayeredTestCase {
  static override readonly extraPatches = ["ctcss-lpf-sync"] as const;

  test_stacks_cleanly_with_recommended_pack(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("FA029600000;MD04;CT01;CN00019;", { waitMs: 250 }), "");
    assertPd2MatchesFlag(this, 1);

    this.powerCycle();
    assertPd2MatchesFlag(this, 1);

    armFmFlistItem(this, "TONE", TONE_ARMED_MASK);
    this.turnMulti(1, { stepMs: 40, settleMs: 120 });
    assert.equal(this.ram(MAIN_CTCSS_TONE_INDEX, 1)[0], 0x14);
    assertPd2MatchesFlag(this, 0);
    this.turnMulti(-1, { stepMs: 40, settleMs: 120 });
    assert.equal(this.ram(MAIN_CTCSS_TONE_INDEX, 1)[0], 0x13);
    assertPd2MatchesFlag(this, 1);
    this.assertWdtHealthy();
  }
}
