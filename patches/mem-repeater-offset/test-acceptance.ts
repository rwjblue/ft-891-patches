/** Dual-MCU RadioSim acceptance tests for FT-891 Per-Memory Repeater Offsets & Odd-Split TX. */

import assert from "node:assert/strict";
import { RadioTestCase, RecommendedLayeredTestCase } from "../../tools/acceptance.ts";

// Stock MAIN 01-10 RAM & FRAM addresses.
const MAIN_RX_BUSY_FLAGS = 0xff2017; // bit 5 = TX band_ok (1 = in-band allowed, 0 = inhibited)
const MAIN_REPEATER_REV_FLAGS = 0xff202a; // bit 3 = REV, bit 1 = shift active, bit 0 = '+'
const MAIN_SYNTH_TARGET_LO_HZ = 0xff238a; // 4 B BE active LO target (TX during PTT, RX in RX/REV)
const MAIN_SYNTH_RX_DISPLAY_HZ = 0xff23a2; // 4 B BE effective RX display Hz
const MAIN_SYNTH_TX_EFFECTIVE_HZ = 0xff23a6; // 4 B BE effective TX Hz
const MAIN_TX_RX_SEQ_STATE = 0xff23fc; // 0 = RX, 3 = active TX
const MAIN_VFO_MEM_MODE_FLAGS = 0xff8cd0; // (b & 0x7e) == 0x40 => plain memory, bit 5 => MT
const MAIN_PROC_EQ_SPLIT_FLAGS = 0xff8cd3; // bit 4 = SPL
const MAIN_ACTIVE_MEM_CH = 0xff8e37; // 0..98 = M-01..M-99
const MAIN_IO_PHDR = 0xfffba4; // bit 1 = PA relay (PH1), bit 2 = RF carrier gate (PH2)

const FRAM_MEM_RECORDS_BASE = 0x275c;
const FRAM_MEM_RECORD_SIZE = 0x5a;
const FRAM_MRO_BASE = 0x6c00;
const FRAM_MRO_SLOTS = 0x6c10;
const FRAM_MRO_SLOT_SIZE = 8;

function readU32Be(buf: Uint8Array, off = 0): number {
  return (
    ((buf[off] << 24) | (buf[off + 1] << 16) | (buf[off + 2] << 8) | buf[off + 3]) >>> 0
  );
}

function txEffectiveHz(t: RadioTestCase): number {
  return readU32Be(t.ram(MAIN_SYNTH_TX_EFFECTIVE_HZ, 4));
}

function rxDisplayHz(t: RadioTestCase): number {
  return readU32Be(t.ram(MAIN_SYNTH_RX_DISPLAY_HZ, 4));
}

function targetLoHz(t: RadioTestCase): number {
  return readU32Be(t.ram(MAIN_SYNTH_TARGET_LO_HZ, 4));
}

function seqState(t: RadioTestCase): number {
  return t.ram(MAIN_TX_RX_SEQ_STATE, 1)[0];
}

function framSidecarSlot(t: RadioTestCase, chIdx0: number): {
  tag: number;
  flags: number;
  xor: number;
  offsetHz: number;
} {
  const b = t.fram(FRAM_MRO_SLOTS + chIdx0 * FRAM_MRO_SLOT_SIZE, FRAM_MRO_SLOT_SIZE);
  return {
    tag: b[0],
    flags: b[1],
    xor: b[2],
    offsetHz: readU32Be(b, 4),
  };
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

/** Run one or more semicolon-terminated CAT commands sequentially without overrunning stock RX queue. */
function sendCat(t: RadioTestCase, ...cmds: string[]): void {
  for (const cmd of cmds) {
    assert.equal(t.cat(cmd, { waitMs: 180 }), "", `CAT command failed: ${cmd}`);
  }
}

/** Save the current VFO into memory channel ch1 (1..99) using the real front-panel A->M workflow. */
function saveVfoToMemoryFrontPanel(t: RadioTestCase, ch1: number): void {
  const targetIdx = ch1 - 1;
  t.tap("A->M", { settleMs: 200 });
  const curIdx = t.ram(MAIN_ACTIVE_MEM_CH, 1)[0];
  const delta = targetIdx - curIdx;
  if (delta !== 0) {
    t.turnMulti(delta, { stepMs: 60, settleMs: 160 });
  }
  assert.equal(
    t.ram(MAIN_ACTIVE_MEM_CH, 1)[0],
    targetIdx,
    `Failed to select M-${String(ch1).padStart(3, "0")} in A->M list`,
  );
  t.longHold("A->M", { settleMs: 260 });
}

/** Clear/mask memory channel ch1 (1..99) via front-panel A->M list + C (CLR) key. */
function clearMemoryChannelFrontPanel(t: RadioTestCase, ch1: number): void {
  const targetIdx = ch1 - 1;
  t.tap("A->M", { settleMs: 200 });
  const curIdx = t.ram(MAIN_ACTIVE_MEM_CH, 1)[0];
  const delta = targetIdx - curIdx;
  if (delta !== 0) {
    t.turnMulti(delta, { stepMs: 60, settleMs: 160 });
  }
  assert.equal(t.ram(MAIN_ACTIVE_MEM_CH, 1)[0], targetIdx);
  // Press C (CLR) in M-LIST to toggle/clear occupied bit (memory_toggle_channel_skip).
  t.tap("C", { settleMs: 220 });
  // Close M-LIST back to operating screen.
  if (!t.onOperatingScreen()) {
    t.tap("V/M", { settleMs: 200 });
  }
  if (!t.onOperatingScreen()) {
    t.tap("CLAR", { settleMs: 200 });
  }
  t.assertOnOperatingScreen();
}

/** Trigger F-LIST FM SETTING -> REV toggle from operating screen. */
function toggleFmRev(t: RadioTestCase): void {
  // FM SETTING packs 5 items across the 2x5 F-LIST grid: [0:T/DCS, 1:TONE, 2:DCS, 5:RPT, 6:REV].
  const fmGridSlots = [0, 1, 2, 5, 6];
  sendCat(t, "EX05101;");
  t.tap("F", { settleMs: 180 });
  t.assertInFlist();
  for (let i = 0; i < 10; i++) {
    if (t.flistSelectedLabel() === "FM SETTING") break;
    t.tap("F", { settleMs: 180 });
  }
  assert.equal(t.flistSelectedLabel(), "FM SETTING", "Could not reach FM SETTING F-LIST page");
  for (let i = 0; i < 10; i++) {
    const cursor = t.panelRam(0xff2a19, 1)[0];
    const slot = fmGridSlots[cursor] ?? -1;
    if (slot >= 0 && flistCellLabel(t, slot) === "REV") break;
    t.turnMulti(1, { stepMs: 40, settleMs: 120 });
  }
  const cursor = t.panelRam(0xff2a19, 1)[0];
  const slot = fmGridSlots[cursor] ?? -1;
  assert.equal(
    slot >= 0 ? flistCellLabel(t, slot) : "",
    "REV",
    `Could not highlight REV in FM SETTING (cursor=${cursor})`,
  );
  t.tap("MULTI", { settleMs: 220 });
  if (!t.onOperatingScreen()) {
    t.tap("CLAR", { settleMs: 180 });
  }
  t.assertOnOperatingScreen();
}

/** Select an occupied memory channel 1..99 and assert plain Memory mode. */
function recallMemory(t: RadioTestCase, ch1: number): void {
  const chStr = String(ch1).padStart(3, "0");
  sendCat(t, `MC${chStr};`);
  const flags = t.ram(MAIN_VFO_MEM_MODE_FLAGS, 1)[0];
  assert.equal(flags & 0x7e, 0x40, `Expected plain memory mode for M-${chStr}`);
  assert.equal(t.ram(MAIN_ACTIVE_MEM_CH, 1)[0], ch1 - 1);
}

/** Switch to plain VFO mode if currently in Memory/MT mode (dismissing any active write banner). */
function ensureVfoMode(t: RadioTestCase): void {
  for (let i = 0; i < 3; i++) {
    if ((t.ram(MAIN_VFO_MEM_MODE_FLAGS, 1)[0] & 0x7e) === 0) break;
    sendCat(t, "VM;");
  }
  assert.equal(t.ram(MAIN_VFO_MEM_MODE_FLAGS, 1)[0] & 0x7e, 0, "Expected plain VFO mode");
}

/** Key PTT briefly, assert active in-band TX (band_ok + PH1/PH2) and exact synth LO frequency. */
function assertPttTxFreq(t: RadioTestCase, expectedTxHz: number, label: string): void {
  t.ptt(true, { settleMs: 220 });
  assert.equal(seqState(t), 3, `${label}: expected active TX (seq state 3)`);
  assert.notEqual(
    t.ram(MAIN_RX_BUSY_FLAGS, 1)[0] & 0x20,
    0,
    `${label}: expected TX band_ok (rx_busy_flags bit 5) set`,
  );
  assert.equal(
    t.sim.mainIoShadow(MAIN_IO_PHDR) & 0x06,
    0x06,
    `${label}: expected PA relay (PH1) and RF gate (PH2) asserted`,
  );
  assert.equal(txEffectiveHz(t), expectedTxHz, `${label}: synth_tx_effective_hz mismatch`);
  assert.equal(targetLoHz(t), expectedTxHz, `${label}: synth_target_lo_hz during TX mismatch`);
  t.ptt(false, { settleMs: 220 });
  assert.equal(seqState(t), 0, `${label}: expected return to RX idle`);
  assert.equal(t.sim.mainIoShadow(MAIN_IO_PHDR) & 0x06, 0, `${label}: PH1/PH2 must release`);
}

export class MemRepeaterOffsetAcceptance extends RadioTestCase {
  static override readonly patches = ["mem-repeater-offset"] as const;

  test_6m_and_10m_distinct_offsets_odd_split_rev_mtune_and_reboot_persistence(): void {
    ensureVfoMode(this);

    // M-01: 6m 53.010 MHz FM '-' snapshot with Menu 09-05 = 1000 kHz -> TX 52.010 MHz
    sendCat(this, "ST0;", "EX09051000;", "MD04;", "FA053010000;", "OS02;");
    saveVfoToMemoryFrontPanel(this, 1);

    // M-02: 6m 52.890 MHz FM '-' snapshot with Menu 09-05 = 500 kHz -> TX 52.390 MHz
    sendCat(this, "ST0;", "EX09050500;", "MD04;", "FA052890000;", "OS02;");
    saveVfoToMemoryFrontPanel(this, 2);

    // M-03: 6m odd-split (-1.700 MHz, Colorado Springs) via Kenwood-style SPL + A->M
    sendCat(
      this,
      "MD04;",
      "FA053130000;",
      "OS00;",
      "SV;",
      "MD04;",
      "FA051430000;",
      "OS00;",
      "SV;",
      "ST1;",
    );
    saveVfoToMemoryFrontPanel(this, 3);

    // M-04: 6m '+' odd-split (+1.750 MHz) via SPL + A->M
    sendCat(
      this,
      "MD04;",
      "FA051200000;",
      "OS00;",
      "SV;",
      "MD04;",
      "FA052950000;",
      "OS00;",
      "SV;",
      "ST1;",
    );
    saveVfoToMemoryFrontPanel(this, 4);

    // M-10: 10m 29.620 MHz FM '-' snapshot with Menu 09-04 = 100 kHz -> TX 29.520 MHz
    sendCat(this, "ST0;", "EX09040100;", "MD04;", "FA029620000;", "OS02;");
    saveVfoToMemoryFrontPanel(this, 10);

    // M-11: 10m odd-split (-180 kHz) via SPL + A->M
    sendCat(
      this,
      "MD04;",
      "FA029680000;",
      "OS00;",
      "SV;",
      "MD04;",
      "FA029500000;",
      "OS00;",
      "SV;",
      "ST1;",
    );
    saveVfoToMemoryFrontPanel(this, 11);

    // Turn SPL OFF and change global Menu 09-05 to 2000 kHz and 09-04 to 500 kHz.
    sendCat(this, "ST0;", "EX09052000;", "EX09040500;");

    // Verify FRAM sidecar header "MRO1" and slot contents before reboot.
    assert.equal(
      Buffer.from(this.fram(FRAM_MRO_BASE, 4)).toString("ascii"),
      "MRO1",
      "Expected MRO1 sidecar header in FRAM 0x6C00",
    );
    assert.equal(framSidecarSlot(this, 0).offsetHz, 1000000);
    assert.equal(framSidecarSlot(this, 1).offsetHz, 500000);
    assert.equal(framSidecarSlot(this, 2).offsetHz, 1700000);
    assert.equal(framSidecarSlot(this, 2).flags, 1);
    assert.equal(framSidecarSlot(this, 3).offsetHz, 1750000);
    assert.equal(framSidecarSlot(this, 9).offsetHz, 100000);
    assert.equal(framSidecarSlot(this, 10).offsetHz, 180000);

    // Power-cycle the radio to prove cold-boot FRAM persistence!
    this.powerCycle();

    // Verify every single memory keeps its own independent TX frequency after reboot
    // despite global Menu 09-05 = 2000 kHz and 09-04 = 500 kHz.
    recallMemory(this, 1);
    assert.equal(rxDisplayHz(this), 53010000);
    assertPttTxFreq(this, 52010000, "M-01 6m -1000 kHz");

    recallMemory(this, 2);
    assert.equal(rxDisplayHz(this), 52890000);
    assertPttTxFreq(this, 52390000, "M-02 6m -500 kHz");

    recallMemory(this, 3);
    assert.equal(rxDisplayHz(this), 53130000);
    this.assertCat("OS0;", "OS02;"); // native '-' shift stored on SPL+A->M
    assertPttTxFreq(this, 51430000, "M-03 6m odd-split -1700 kHz");

    // Verify REV input listening on odd-split M-03 tunes RX to 51.430 MHz!
    toggleFmRev(this);
    assert.ok(
      Boolean(this.ram(MAIN_REPEATER_REV_FLAGS, 1)[0] & 0x08),
      "Expected REV flag bit 3 active on M-03",
    );
    assert.equal(rxDisplayHz(this), 51430000, "REV RX display must show 51.430 MHz input");
    assert.equal(targetLoHz(this), 51430000, "REV RX LO must tune to 51.430 MHz input");
    toggleFmRev(this);
    assert.equal(this.ram(MAIN_REPEATER_REV_FLAGS, 1)[0] & 0x08, 0, "REV must clear cleanly");
    assert.equal(rxDisplayHz(this), 53130000, "RX must restore to 53.130 MHz after REV off");

    // Verify Memory Tune (M-TUNE) reverts to global Menu 09-05 (2000 kHz) while tuned away,
    // and returning to M-03 restores the -1.700 MHz sidecar split.
    this.turnVfo(2, { stepMs: 40, settleMs: 180 });
    assert.ok(
      Boolean(this.ram(MAIN_VFO_MEM_MODE_FLAGS, 1)[0] & 0x20),
      "Turning VFO dial in Memory mode must enter M-TUNE (bit 5)",
    );
    const mtRx = rxDisplayHz(this);
    assertPttTxFreq(this, mtRx - 2000000, "M-TUNE uses global Menu 09-05 (2000 kHz)");
    sendCat(this, "VM;"); // exit MT back to M-03
    assert.equal(this.ram(MAIN_VFO_MEM_MODE_FLAGS, 1)[0] & 0x7e, 0x40);
    assertPttTxFreq(this, 51430000, "Returning from M-TUNE restores M-03 -1700 kHz");

    recallMemory(this, 4);
    assert.equal(rxDisplayHz(this), 51200000);
    this.assertCat("OS0;", "OS01;"); // native '+' shift stored on SPL+A->M
    assertPttTxFreq(this, 52950000, "M-04 6m odd-split +1750 kHz");

    recallMemory(this, 10);
    assert.equal(rxDisplayHz(this), 29620000);
    assertPttTxFreq(this, 29520000, "M-10 10m -100 kHz");

    recallMemory(this, 11);
    assert.equal(rxDisplayHz(this), 29680000);
    assertPttTxFreq(this, 29500000, "M-11 10m odd-split -180 kHz");

    // Verify VFO mode still uses global Menu 09-05 (2000 kHz), untouched by memory sidecars.
    ensureVfoMode(this);
    sendCat(this, "ST0;", "MD04;", "FA053000000;", "OS02;");
    assertPttTxFreq(this, 51000000, "VFO 6m global Menu 09-05 = 2000 kHz");

    this.assertWdtHealthy();
  }

  test_m_to_a_roundtrip_rollback_safety_non_fm_clear_and_band_edge(): void {
    ensureVfoMode(this);

    // Save M-05 via SPL+A->M: 53.130 RX / 51.430 TX (-1.700 MHz), Menu 09-05 = 1000 kHz.
    sendCat(
      this,
      "EX09051000;",
      "MD04;",
      "FA053130000;",
      "OS00;",
      "SV;",
      "MD04;",
      "FA051430000;",
      "OS00;",
      "SV;",
      "ST1;",
    );
    saveVfoToMemoryFrontPanel(this, 5);

    // Save M-06 via standard Menu 09-05 = 1000 kHz snapshot (53.010 MHz '-').
    sendCat(this, "ST0;", "EX09051000;", "MD04;", "FA053010000;", "OS02;");
    saveVfoToMemoryFrontPanel(this, 6);

    // Verify stock rollback safety on M-05's 90-byte FRAM record (0x275C + 4 * 0x5A):
    //   +0x00 mode = 5 (FM)
    //   +0x03 rx_opt bits 3..2 = 0x00 ('-')
    //   +0x4A..+0x4D freq = 53,130,000 Hz
    const m05Raw = this.fram(FRAM_MEM_RECORDS_BASE + 4 * FRAM_MEM_RECORD_SIZE, FRAM_MEM_RECORD_SIZE);
    assert.equal(m05Raw[0] & 0x0f, 5, "Stock M-05 record must keep standard FM mode ID 5");
    assert.equal(m05Raw[3] & 0x0c, 0x00, "Stock M-05 record must use standard '-' shift bits");
    assert.equal(readU32Be(m05Raw, 0x4a), 53130000, "Stock M-05 record must keep exact RX freq");

    // 1. M->A on M-05 (odd-split -1.700 MHz != Menu 09-05 1000 kHz) must restore VFO-A + VFO-B + SPL!
    sendCat(this, "ST0;", "FA014200000;", "FB007074000;");
    recallMemory(this, 5);
    sendCat(this, "MA;");
    assert.equal(this.ram(MAIN_VFO_MEM_MODE_FLAGS, 1)[0] & 0x7e, 0, "MA must enter VFO mode");
    assert.ok(
      Boolean(this.ram(MAIN_PROC_EQ_SPLIT_FLAGS, 1)[0] & 0x10),
      "MA on odd-split memory must enable SPL",
    );
    this.assertCat("FA;", "FA053130000;");
    this.assertCat("FB;", "FB051430000;");
    this.assertCat("OS0;", "OS00;"); // SIMP so Menu 09-05 isn't double-applied
    assertPttTxFreq(this, 51430000, "VFO after MA on odd-split M-05");

    // 2. M->A on M-06 (1000 kHz == Menu 09-05 1000 kHz) keeps standard '-' shift without forcing SPL.
    sendCat(this, "ST0;");
    recallMemory(this, 6);
    sendCat(this, "MA;");
    assert.equal(
      this.ram(MAIN_PROC_EQ_SPLIT_FLAGS, 1)[0] & 0x10,
      0,
      "MA on standard memory matching Menu 09-05 must not force SPL",
    );
    this.assertCat("FA;", "FA053010000;");
    this.assertCat("OS0;", "OS02;");
    assertPttTxFreq(this, 52010000, "VFO after MA on matching M-06");

    // 3. Clearing/masking M-05 via front-panel M-LIST C (CLR) key clears its sidecar!
    clearMemoryChannelFrontPanel(this, 5);
    assert.equal(
      framSidecarSlot(this, 4).tag,
      0,
      "Clearing M-05 via M-LIST CLR must clear its sidecar entry",
    );

    // 4. Overwriting M-06 via CAT AM with a non-FM mode (USB 14.200 MHz) clears its sidecar.
    sendCat(this, "ST0;", "MD02;", "FA014200000;");
    recallMemory(this, 6);
    sendCat(this, "AM;");
    assert.equal(framSidecarSlot(this, 5).tag, 0, "Overwriting M-06 with USB via AM must clear sidecar");
    recallMemory(this, 6);
    assertPttTxFreq(this, 14200000, "M-06 USB simplex TX untouched");

    // 5. CAT MW writing a 6m FM repeater channel captures current Menu 09-05 (700 kHz);
    //    subsequent CAT MW simplex clears it.
    ensureVfoMode(this);
    sendCat(this, "EX09050700;", "MW006053050000+000000400002;");
    assert.equal(framSidecarSlot(this, 5).offsetHz, 700000, "CAT MW '-' must snapshot Menu 09-05");
    sendCat(this, "EX09051500;");
    recallMemory(this, 6);
    assertPttTxFreq(this, 52350000, "M-06 CAT MW -700 kHz survives Menu 09-05 change");
    sendCat(this, "MW006052525000+000000400000;");
    assert.equal(framSidecarSlot(this, 5).tag, 0, "CAT MW simplex must clear M-06 sidecar");
    recallMemory(this, 6);
    assertPttTxFreq(this, 52525000, "M-06 FM simplex TX");

    // 6. Non-FM mode (6m CW) is completely untouched even with global shift menus set.
    ensureVfoMode(this);
    sendCat(this, "MD03;", "FA050090000;");
    saveVfoToMemoryFrontPanel(this, 7);
    assert.equal(framSidecarSlot(this, 6).tag, 0, "CW memory must not create sidecar entry");
    recallMemory(this, 7);
    assert.equal(txEffectiveHz(this), 50090000, "6m CW memory TX must remain unshifted");

    // 7. TX band-edge protection: out-of-band odd-split TX is inhibited cleanly.
    // Save M-08 via Menu 09-05 = 1000 kHz at 53.900 MHz '+' -> TX 54.900 MHz (outside 50-54 MHz!).
    ensureVfoMode(this);
    sendCat(this, "EX09051000;", "MD04;", "FA053900000;", "OS01;");
    saveVfoToMemoryFrontPanel(this, 8);
    assert.equal(framSidecarSlot(this, 7).offsetHz, 1000000);
    // Change Menu 09-05 to 100 kHz (would be 54.000 in-band if stock were used!)
    // Sidecar still computes 54.900 MHz -> stock TX band-edge check MUST inhibit PA relay & RF gate!
    sendCat(this, "EX09050100;");
    recallMemory(this, 8);
    this.ptt(true, { settleMs: 220 });
    assert.equal(
      this.ram(MAIN_RX_BUSY_FLAGS, 1)[0] & 0x20,
      0,
      "Out-of-band 54.900 MHz sidecar TX must clear band_ok (rx_busy_flags bit 5)",
    );
    assert.equal(
      this.sim.mainIoShadow(MAIN_IO_PHDR) & 0x06,
      0,
      "Out-of-band 54.900 MHz sidecar TX must keep PA relay (PH1) and RF gate (PH2) inhibited",
    );
    assert.equal(txEffectiveHz(this), 54900000, "M-08 effective TX freq must compute 54.900 MHz");
    this.ptt(false, { settleMs: 220 });

    this.assertWdtHealthy();
  }
}

/** Coexistence of mem-repeater-offset with the full Recommended stack. */
export class MemRepeaterOffsetRecommendedStackAcceptance extends RecommendedLayeredTestCase {
  static override readonly extraPatches = ["mem-repeater-offset"] as const;

  test_stacks_cleanly_with_recommended_pack(): void {
    this.assertOnOperatingScreen();
    ensureVfoMode(this);

    sendCat(
      this,
      "MD04;",
      "FA053130000;",
      "OS00;",
      "SV;",
      "MD04;",
      "FA051430000;",
      "OS00;",
      "SV;",
      "ST1;",
    );
    saveVfoToMemoryFrontPanel(this, 1);
    sendCat(this, "ST0;", "EX09050500;");

    this.powerCycle();
    recallMemory(this, 1);
    assert.equal(rxDisplayHz(this), 53130000);
    assertPttTxFreq(this, 51430000, "Recommended stack M-01 odd-split -1.700 MHz");
    this.assertWdtHealthy();
  }
}
