/**
 * Real-firmware dual-MCU acceptance tests for patches/voice-memory-repeat.
 *
 * Verifies real-firmware F-LIST stock pass-through, Elecraft-style soft-key
 * [A]/[B]/[C] short=one-shot vs long=repeat, Menu 19-18 VMR DELAY / CAT EX1918
 * (16 presets 1s..5m, default 5s) and Menu 19-19 VMR REPEATS / CAT EX1919
 * (INF default, or 1..10) with FRAM persistence, DSP 0x47 wire commands, async
 * 0xC7 normal EOF and empty-slot replies through stock MAIN 0x0203DE/0x02046C,
 * full RX teardown before the listen countdown, Display Bus slot 5 top-right
 * PLAY status banner (RPT TX / RPT 1s..RPT59s / R 1:00..R 5:00) with voltmeter
 * coexistence, indefinite repeat (> 10 cycles) and finite repeat auto-disarm,
 * safety cancellation, and full-stack safety with softkey-pages P1/P2 and
 * menu-favorites.
 */

import assert from "node:assert/strict";
import {
  RadioTestCase,
  UPSTREAM_RECOMMENDED,
  type AcceptanceSession,
  type RadioSimLike,
} from "../../tools/acceptance.ts";
import type { DspCmd } from "../../tools/radiosim.ts";

const VMR_RAM = 0xff9070;
const VMR_STATE = VMR_RAM + 2;
const VMR_CH = VMR_RAM + 3;
const VMR_PENDING_PRESS = VMR_RAM + 4;
const VMR_REPEATS_REM = VMR_RAM + 12;
const VMR_ARM_HOLD_ACTIVE = VMR_RAM + 20;
const VMR_FRAM_ADDR = 0x5ecc;

const VMR_REPEATS_INF = 0xff;
const VMR_DELAY_1S = 0;
const VMR_DELAY_5S = 4;
const VMR_DELAY_6S = 5;
const VMR_DELAY_7S = 6;
const VMR_DELAY_8S = 7;
const VMR_DELAY_9S = 8;
const VMR_DELAY_10S = 9;
const VMR_DELAY_15S = 10;
const VMR_DELAY_5M = 18;
const VMR_NOTICE_TICKS = VMR_RAM + 21;

const VMR_STATE_IDLE = 0;
const VMR_STATE_PLAYING = 2;
const VMR_STATE_LISTEN = 4;

const MOX_FLAGS = 0xff2018;
const QUICK_DIAL_ROUNDING_FLAGS = 0xff201c;
const DVS_STATUS_FLAGS = 0xff2040;
const DEBOUNCED_KEY_MATRIX_B2 = 0xff2412;
const DVS_CH_STATE = 0xff2e9c;
const TX_RX_SEQ = 0xff23fc;
const PANEL_GRID = 0xff2a19;

/**
 * Clean-room midpoint 8-bit ADC codes for the 12-button FH-2 remote keypad
 * resistor ladder on MAIN AN5 (REM jack; 0 = idle / released).
 */
const FH2_ADC = {
  "1": 44,
  "2": 57,
  "3": 72,
  "4": 87,
  "5": 106,
  MEM: 120,
  LEFT: 134,
  UP: 151,
  RIGHT: 168,
  DN: 183,
  ENT: 196,
  DEC: 212,
} as const;

type Fh2Button = keyof typeof FH2_ADC;
type Fh2MemButton = "1" | "2" | "3" | "4" | "5";

const BADGE_RP1 = Uint8Array.from([0xc0, 0x52, 0x50, 0x31]); // "\xc0RP1"
const BADGE_RP2 = Uint8Array.from([0xc0, 0x52, 0x50, 0x32]); // "\xc0RP2"

type RadioSimWithDspLog = RadioSimLike & {
  dspLog(maxEntries?: number): DspCmd[];
};

function decodeAscii(bytes: Uint8Array): string {
  return Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("ascii");
}

function stripSpaceNul(text: string): string {
  return text.replace(/^[\x00 ]+|[\x00 ]+$/g, "");
}

function containsBytes(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

/** Shared F-LIST navigation and DSP 0x47 inspection helpers. */
class VoiceRepeatHelpers extends RadioTestCase {
  protected u8(addr: number): number {
    return this.ram(addr, 1)[0];
  }

  protected writeFram(addr: number, bytes: Uint8Array): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    fram.set(bytes, addr);
    this.sim.loadFram(fram);
  }

  protected dvsCmdsSince(startCount: number): number[] {
    const count = this.sim.dspSummary().cmdCount - startCount;
    const log = (this.sim as RadioSimWithDspLog).dspLog();
    assert.ok(count >= 0, `expected cmdCount delta >= 0, got ${count}`);
    assert.ok(count <= log.length, "DSP command log overflowed");
    return log
      .slice(log.length - count)
      .filter(c => c.op === 0x47)
      .map(c => c.arg);
  }

  /** Open F-LIST, find the page containing label (e.g. "CH1"), highlight it. */
  protected highlightFlistLabel(label: string): void {
    this.assertOnOperatingScreen();
    let foundSlot: number | null = null;
    const seenPages: Array<readonly [string, string[]]> = [];
    for (let page = 0; page < 8; page++) {
      this.tap("F", { settleMs: 180 });
      this.assertInFlist();
      const grid = this.panelRam(PANEL_GRID, 80);
      const cells: string[] = [];
      let itemIdx = 0;
      for (let s = 0; s < 10; s++) {
        const cellLen = grid[19 + 6 * s] & 0x07;
        const cell = stripSpaceNul(decodeAscii(grid.subarray(20 + 6 * s, 20 + 6 * s + cellLen)));
        cells.push(cell);
        if (cellLen === 0 || cell.length === 0) continue;
        if (cell === label) {
          foundSlot = itemIdx;
          break;
        }
        itemIdx += 1;
      }
      seenPages.push([decodeAscii(grid.subarray(3, 11)).trim(), cells]);
      if (foundSlot !== null) break;
    }
    assert.notEqual(
      foundSlot,
      null,
      `F-LIST item ${JSON.stringify(label)} not found in pages ${JSON.stringify(seenPages)}`,
    );
    for (let i = 0; i < 12; i++) {
      const cur = this.panelRam(PANEL_GRID, 1)[0];
      if (cur === foundSlot) return;
      this.turnMulti(1, { stepMs: 60, settleMs: 220 });
    }
    assert.fail(`could not move F-LIST cursor to slot ${foundSlot} (${JSON.stringify(label)})`);
  }

  /** Toggle F-LIST PB on if not already enabled (0xFF207A bit 1). */
  protected enablePb(): void {
    if ((this.u8(0xff207a) & 0x02) === 0) {
      this.highlightFlistLabel("PB");
      this.tap("MULTI", { holdMs: 100, settleMs: 200 });
      if (this.inFlist()) {
        this.tap("CLAR", { settleMs: 200 });
      }
      this.assertOnOperatingScreen();
    }
    assert.ok((this.u8(0xff207a) & 0x02) !== 0, "F-LIST PB did not enable");
  }

  protected setupUsbSimplex(
    intervalS = 5,
    options: { pbOn?: boolean; delayPreset?: number | null } = {},
  ): void {
    const pbOn = options.pbOn ?? true;
    this.cat("FA014200000;", { waitMs: 100 });
    this.cat("MD02;", { waitMs: 100 });
    this.cat("ST0;", { waitMs: 100 });
    this.cat("EX05111;", { waitMs: 150 });
    const preset =
      options.delayPreset !== undefined
        ? options.delayPreset
        : intervalS === 1
          ? VMR_DELAY_1S
          : intervalS === 5
            ? VMR_DELAY_5S
            : intervalS === 6
              ? VMR_DELAY_6S
              : intervalS === 7
                ? VMR_DELAY_7S
                : intervalS === 8
                  ? VMR_DELAY_8S
                  : intervalS === 9
                    ? VMR_DELAY_9S
                    : intervalS === 10
                      ? VMR_DELAY_10S
                      : intervalS === 15
                        ? VMR_DELAY_15S
                        : VMR_DELAY_5S;
    if (preset !== null) {
      const presetStr = String(preset).padStart(2, "0");
      this.cat(`EX1918${presetStr};`, { waitMs: 150 });
      this.assertCat("EX1918;", `EX1918${presetStr};`);
    }
    if (pbOn) this.enablePb();
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
  }

  /** Assign CH1..CH5 to soft key A/B/C via standard F-LIST long-hold. */
  protected assignChToSoftkey(chLabel = "CH1", key: "A" | "B" | "C" = "A"): void {
    this.highlightFlistLabel(chLabel);
    this.longHold(key, { holdMs: 1150, settleMs: 250 });
    this.assertOnOperatingScreen();
    const slot = { A: 0, B: 1, C: 2 }[key];
    this.assertSoftkey(slot, chLabel);
  }

  protected topRightBanner(): { active: boolean; fiveChar: boolean; text: string } {
    const op = this.operatingPayload({ board: "panel" });
    return {
      active: (op[7] & 0x04) !== 0,
      fiveChar: (op[7] & 0x10) !== 0,
      text: decodeAscii(op.subarray(162, 168)),
    };
  }

  protected assertTopRightBanner(expectedText: string, message?: string): void {
    const op = this.operatingPayload({ board: "panel" });
    assert.equal(op[7] & 0x14, 0x04, message ?? `expected 6-char top-right banner (${expectedText})`);
    assert.equal(
      decodeAscii(op.subarray(162, 168)),
      expectedText,
      message ?? `expected top-right banner ${JSON.stringify(expectedText)}`,
    );
    assert.equal(
      containsBytes(op.subarray(56, 100), BADGE_RP1) || containsBytes(op.subarray(56, 100), BADGE_RP2),
      false,
      message ?? "voice-memory-repeat must not draw RP1/RP2 on side badges",
    );
  }

  protected assertNoTopRightBanner(message?: string): void {
    const op = this.operatingPayload({ board: "panel" });
    assert.equal(op[7] & 0x04, 0, message ?? "expected top-right banner cleared");
    assert.equal(
      decodeAscii(op.subarray(162, 168)),
      "      ",
      message ?? "expected blank top-right banner text",
    );
  }

  /** Long-hold soft key A/B/C (already assigned to CH1..CH5) until PLAYING. */
  protected armSoftkeyRepeat(key: "A" | "B" | "C" = "A", expectedCh = 0): number[] {
    const before = this.sim.dspSummary().cmdCount;
    this.longHold(key, { holdMs: 1150, settleMs: 300 });
    this.assertOnOperatingScreen();
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_PLAYING, {
      timeoutMs: 600,
      pollMs: 20,
      description: `voice-memory-repeat on ${key} entered PLAYING`,
    });
    this.waitUntil(() => this.u8(TX_RX_SEQ) === 3 && (this.u8(MOX_FLAGS) & 0x10) !== 0, {
      timeoutMs: 600,
      pollMs: 20,
      description: "DVS TX keyed",
    });
    assert.equal(this.u8(VMR_CH), expectedCh);
    return this.dvsCmdsSince(before);
  }

  protected fh2Down(button: Fh2Button): void {
    assert.equal(
      typeof this.sim.setRemAdc,
      "function",
      "RadioSim.setRemAdc (ft891-sim >= 0.5.0) is required for FH-2 tests",
    );
    this.sim.setRemAdc!(FH2_ADC[button]);
  }

  protected fh2Up(): void {
    this.sim.setRemAdc!(0);
  }

  protected tapFh2(
    button: Fh2Button,
    options: { holdMs?: number; settleMs?: number } = {},
  ): void {
    const holdMs = options.holdMs ?? 150;
    const settleMs = options.settleMs ?? 260;
    this.fh2Down(button);
    try {
      this.sim.stepMs(holdMs);
    } finally {
      this.fh2Up();
    }
    if (settleMs > 0) this.sim.stepMs(settleMs);
  }

  protected holdFh2<T>(
    button: Fh2Button,
    fn: () => T,
    options: { holdMs?: number; releaseSettleMs?: number } = {},
  ): T {
    const holdMs = options.holdMs ?? 1300;
    const releaseSettleMs = options.releaseSettleMs ?? 260;
    this.fh2Down(button);
    try {
      if (holdMs > 0) this.sim.stepMs(holdMs);
      return fn();
    } finally {
      this.fh2Up();
      if (releaseSettleMs > 0) this.sim.stepMs(releaseSettleMs);
    }
  }

  protected longHoldFh2(
    button: Fh2Button,
    options: { holdMs?: number; settleMs?: number } = {},
  ): void {
    this.holdFh2(button, () => {}, {
      holdMs: options.holdMs ?? 1300,
      releaseSettleMs: options.settleMs ?? 260,
    });
  }

  /** Long-hold FH-2 keypad button 1..5 until PLAYING (no A/B/C binding needed). */
  protected armFh2Repeat(button: Fh2MemButton, expectedCh: number): number[] {
    const before = this.sim.dspSummary().cmdCount;
    this.longHoldFh2(button, { holdMs: 1300, settleMs: 300 });
    this.assertOnOperatingScreen();
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_PLAYING, {
      timeoutMs: 600,
      pollMs: 20,
      description: `voice-memory-repeat on FH-2 ${button} entered PLAYING`,
    });
    this.waitUntil(() => this.u8(TX_RX_SEQ) === 3 && (this.u8(MOX_FLAGS) & 0x10) !== 0, {
      timeoutMs: 600,
      pollMs: 20,
      description: "DVS TX keyed from FH-2",
    });
    assert.equal(this.u8(VMR_CH), expectedCh);
    return this.dvsCmdsSince(before);
  }
}

export class VoiceMemoryRepeatAcceptance extends VoiceRepeatHelpers {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "menu-bus",
    "voice-memory-repeat",
  ] as const;

  test_boot_and_restart_stay_idle_zero_rf(): void {
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.equal(this.dsp().txActive, false);
    this.powerCycle();
    this.advance(400);
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.equal(this.dsp().txActive, false);
    this.assertWdtHealthy();
  }

  test_flist_multi_stays_stock_short_and_long(): void {
    this.setupUsbSimplex(5);
    this.highlightFlistLabel("CH1");
    const before = this.sim.dspSummary().cmdCount;
    this.tap("MULTI", { holdMs: 120, settleMs: 300 });
    // Patch must remain IDLE and stock one-shot playback must run (0x47 0x2064).
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(VMR_PENDING_PRESS), 0);
    const cmds = this.dvsCmdsSince(before);
    assert.ok(cmds.includes(0x2064), `expected stock DVS CH1 play 0x2064, got ${JSON.stringify(cmds)}`);
    // Stop stock one-shot, then confirm long-hold MULTI in F-LIST stays stock (never arms repeat).
    this.tap("MULTI", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(TX_RX_SEQ), 0);
    if (!this.inFlist()) {
      this.highlightFlistLabel("CH1");
    }
    const beforeLh = this.sim.dspSummary().cmdCount;
    this.longHold("MULTI", { holdMs: 1150, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.ok(this.dvsCmdsSince(beforeLh).includes(0x2064));
    this.assertWdtHealthy();
  }

  test_long_hold_refused_when_pb_off_or_wrong_mode_or_split(): void {
    // 1. F-LIST PB OFF (local speaker monitor only, no TX):
    //    zero TX, brief ~1.5 s "PB OFF" top-right banner that clears automatically,
    //    clears immediately on MULTI turn / key press, and allows normal repeat once PB is ON.
    this.setupUsbSimplex(5, { pbOn: false });
    assert.equal(this.u8(0xff207a) & 0x02, 0);
    this.assignChToSoftkey("CH1", "A");
    let before = this.sim.dspSummary().cmdCount;
    this.longHold("A", { holdMs: 1150, settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.equal(this.dsp().txActive, false);
    assert.deepEqual(this.dvsCmdsSince(before), []);
    assert.ok(this.u8(VMR_NOTICE_TICKS) > 0, "expected PB OFF notice countdown active");
    this.assertTopRightBanner("PB OFF");
    // Auto-clears cleanly after ~1.5 s
    this.advance(1600);
    assert.equal(this.u8(VMR_NOTICE_TICKS), 0);
    this.assertNoTopRightBanner();
    // Re-trigger PB OFF and confirm MULTI turn clears it immediately
    this.longHold("A", { holdMs: 1150, settleMs: 250 });
    this.assertTopRightBanner("PB OFF");
    this.turnMulti(1, { stepMs: 60, settleMs: 200 });
    assert.equal(this.u8(VMR_NOTICE_TICKS), 0);
    this.assertNoTopRightBanner();
    // Enabling PB immediately allows normal repeat
    this.enablePb();
    const cmdsAfterPbOn = this.armSoftkeyRepeat("A", 0);
    assert.ok(cmdsAfterPbOn.includes(0x2064));
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);

    // 2. CW mode (not USB/LSB -> passes straight through to stock CW memory, no PB OFF banner)
    this.setupUsbSimplex(5);
    this.cat("FA014060000;", { waitMs: 100 });
    this.cat("MD03;", { waitMs: 100 });
    this.cat("ST0;", { waitMs: 100 });
    this.assertCat("MD0;", "MD03;");
    before = this.sim.dspSummary().cmdCount;
    this.longHold("A", { holdMs: 1150, settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(VMR_NOTICE_TICKS), 0);
    assert.deepEqual(this.dvsCmdsSince(before), []);

    // 3. Split active on USB (no PB OFF banner)
    this.cat("FA014200000;", { waitMs: 100 });
    this.cat("FB014205000;", { waitMs: 100 });
    this.cat("MD02;", { waitMs: 100 });
    this.cat("ST1;", { waitMs: 100 });
    this.assertCat("MD0;", "MD02;");
    this.assertCat("ST;", "ST1;");
    before = this.sim.dspSummary().cmdCount;
    this.longHold("A", { holdMs: 1150, settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(VMR_NOTICE_TICKS), 0);
    this.assertNoTopRightBanner();
    assert.deepEqual(this.dvsCmdsSince(before), []);
    this.assertWdtHealthy();
  }

  test_long_hold_arms_tx_shows_badge_and_multi_cancels(): void {
    this.setupUsbSimplex(5);
    this.assignChToSoftkey("CH1", "A");
    const cmds = this.armSoftkeyRepeat("A", 0);
    assert.ok(cmds.includes(0x2064), `expected DVS CH1 start 0x2064, got ${JSON.stringify(cmds)}`);
    assert.equal(this.u8(DVS_CH_STATE), 6);

    // Display Bus slot 5 should publish "RPT TX" in the top-right PLAY status banner (no side badge).
    this.advance(250);
    this.assertTopRightBanner("RPT TX");

    // Any front-panel key (MULTI tap) cancels immediately and sends DVS stop 0x0000.
    const beforeStop = this.sim.dspSummary().cmdCount;
    this.tap("MULTI", { settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(MOX_FLAGS) & 0x10, 0);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    const stopCmds = this.dvsCmdsSince(beforeStop);
    assert.ok(stopCmds.includes(0x0000), `expected DVS stop 0x0000, got ${JSON.stringify(stopCmds)}`);
    // Top-right banner clears once idle
    this.advance(250);
    this.assertNoTopRightBanner();
    this.assertWdtHealthy();
  }

  test_softkey_a_short_oneshot_long_repeat_and_tap_cancel(): void {
    this.setupUsbSimplex(5);
    this.assignChToSoftkey("CH1", "A");

    // 1. Short tap A -> stock one-shot (0x47 0x2064, repeat stays IDLE, stock " PLAY " banner)
    const before = this.sim.dspSummary().cmdCount;
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.ok(this.dvsCmdsSince(before).includes(0x2064));
    this.advance(200);
    this.assertTopRightBanner(" PLAY ");

    // 2. Second tap A while stock one-shot is playing passes through to stop it immediately
    const beforeStop = this.sim.dspSummary().cmdCount;
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.ok(this.dvsCmdsSince(beforeStop).includes(0x0000));
    assert.equal(this.u8(TX_RX_SEQ), 0);
    this.advance(200);
    this.assertNoTopRightBanner();

    // 3. Long hold A (~1 s) on operating screen -> arms repeat on CH1
    const cmds = this.armSoftkeyRepeat("A", 0);
    assert.ok(cmds.includes(0x2064));
    this.advance(250);
    this.assertTopRightBanner("RPT TX");

    // 4. Tap A again while repeating -> cancels cleanly without re-triggering one-shot
    const beforeCancel = this.sim.dspSummary().cmdCount;
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    const cancelCmds = this.dvsCmdsSince(beforeCancel);
    assert.ok(cancelCmds.includes(0x0000));
    assert.equal(cancelCmds.includes(0x2064), false);
    this.advance(200);
    this.assertNoTopRightBanner();
    this.assertWdtHealthy();
  }

  test_cancel_on_multi_turn_vfo_turn_cat_and_mic_ptt(): void {
    // 1. MULTI turn cancels
    this.setupUsbSimplex(5);
    this.assignChToSoftkey("CH1", "A");
    this.armSoftkeyRepeat("A", 0);
    this.turnMulti(1, { stepMs: 60, settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);

    // 2. VFO dial turn cancels immediately during TX
    this.armSoftkeyRepeat("A", 0);
    this.turnVfo(1, { stepMs: 60, settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);

    // 3. CAT MOX (MX1;) takes over cleanly during PLAYING; MX0; returns to RX.
    this.armSoftkeyRepeat("A", 0);
    this.advance(250);
    this.assertTopRightBanner("RPT TX");
    assert.equal(this.cat("MX1;", { waitMs: 250 }), "");
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(MOX_FLAGS) & 0x10, 0);
    assert.equal(this.u8(TX_RX_SEQ), 3);
    this.advance(250);
    this.assertNoTopRightBanner();
    assert.equal(this.cat("MX0;", { waitMs: 250 }), "");
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.equal(this.dsp().txActive, false);

    // 4. Mic PTT takes over cleanly (patch disarms & clears DVS bit 4 while Mic PTT keeps TX)
    this.armSoftkeyRepeat("A", 0);
    this.ptt(true, { settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(MOX_FLAGS) & 0x10, 0);
    assert.equal(this.u8(TX_RX_SEQ), 3);
    this.ptt(false, { settleMs: 250 });
    assert.equal(this.u8(TX_RX_SEQ), 0);
    this.assertWdtHealthy();
  }

  test_menu_19_18_and_19_19_cat_fram_persistence_and_long_delay_banner(): void {
    // 1. Cold-boot defaults: 19-18 = 5s (EX191804;), 19-19 = INF (EX191900;),
    //    working out of the box even when stock 04-04 is OFF.
    this.assertCat("EX1918;", "EX191804;");
    this.assertCat("EX1919;", "EX191900;");
    this.cat("EX0404000;", { waitMs: 150 });
    this.assertCat("EX0404;", "EX0404000;");
    this.setupUsbSimplex(5, { delayPreset: null });
    this.assignChToSoftkey("CH1", "A");
    this.sim.setDvsPlayback(600);
    this.armSoftkeyRepeat("A", 0);
    assert.equal(this.u8(VMR_REPEATS_REM), VMR_REPEATS_INF);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "default 5s/INF preset entered LISTEN even with 04-04 OFF",
    });
    this.advance(250);
    const defBanner = this.topRightBanner();
    assert.equal(defBanner.active, true);
    assert.equal(defBanner.fiveChar, false);
    assert.ok(
      defBanner.text === "RPT 5s" || defBanner.text === "RPT 4s",
      `expected default 5s countdown banner, got ${JSON.stringify(defBanner.text)}`,
    );
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);

    // 2. Out-of-range CAT writes rejected with ?;.
    this.assertCat("EX191819;", "?;");
    this.assertCat("EX1918;", "EX191804;");
    this.assertCat("EX191911;", "?;");
    this.assertCat("EX1919;", "EX191900;");

    // 2b. New 6s (EX191805;) and 7s (EX191806;) presets: exact RX listening-gap countdown & persistence.
    for (const [presetCode, expectedSecs, expectedStart] of [
      ["05", 6, "RPT 6s"],
      ["06", 7, "RPT 7s"],
    ] as const) {
      assert.equal(this.cat(`EX1918${presetCode};`, { waitMs: 150 }), "");
      this.assertCat("EX1918;", `EX1918${presetCode};`);
      this.powerCycle();
      this.advance(400);
      this.assertCat("EX1918;", `EX1918${presetCode};`);
      this.setupUsbSimplex(expectedSecs, { delayPreset: null });
      this.sim.setDvsPlayback(600);
      this.armSoftkeyRepeat("A", 0);
      this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
        timeoutMs: 1500,
        pollMs: 20,
        description: `${expectedSecs}s preset entered LISTEN`,
      });
      this.advance(150);
      this.assertTopRightBanner(expectedStart);
      // Advance to the final second and verify "RPT 1s" before re-triggering
      this.advance((expectedSecs - 1) * 1000);
      this.assertTopRightBanner("RPT 1s");
      this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_PLAYING, {
        timeoutMs: 1500,
        pollMs: 20,
        description: `${expectedSecs}s preset re-triggered after full countdown`,
      });
      this.tap("A", { holdMs: 120, settleMs: 300 });
      assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    }

    // 3. Set 5m (EX191818;) + 5 repeats (EX191905;), verify v2 FRAM record &
    //    persistence across powerCycle(), and live per-second "R 5:00" -> "R 4:59" countdown!
    assert.equal(this.cat("EX191818;", { waitMs: 150 }), "");
    assert.equal(this.cat("EX191905;", { waitMs: 150 }), "");
    this.assertCat("EX1918;", "EX191818;");
    this.assertCat("EX1919;", "EX191905;");
    const csum = (~(0x57 ^ VMR_DELAY_5M ^ 5)) & 0xff;
    this.assertFram(VMR_FRAM_ADDR, Uint8Array.from([0x57, VMR_DELAY_5M, 5, csum]));
    this.powerCycle();
    this.advance(400);
    this.assertCat("EX1918;", "EX191818;");
    this.assertCat("EX1919;", "EX191905;");
    this.setupUsbSimplex(5, { delayPreset: null });
    this.sim.setDvsPlayback(600);
    this.armSoftkeyRepeat("A", 0);
    assert.equal(this.u8(VMR_REPEATS_REM), 5);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "5m preset entered LISTEN",
    });
    this.advance(250);
    this.assertTopRightBanner("R 5:00");
    const lcdAt500 = Uint8Array.from(this.lcd().subarray(108, 157));
    // Advance 1 second -> banner actively ticks down to "R 4:59" and updates PANEL pixels.
    this.advance(1050);
    this.assertTopRightBanner("R 4:59");
    const lcdAt459 = Uint8Array.from(this.lcd().subarray(108, 157));
    assert.notDeepEqual(lcdAt459, lcdAt500, "expected PANEL top-right LCD pixels to update from R 5:00 to R 4:59");
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    this.advance(250);
    this.assertNoTopRightBanner();

    // 4. Legacy v1 FRAM cold-boot migration (5s=idx 4, 8s=idx 5->7, 10s=idx 6->9, 5m=idx 15->18)
    //    plus corrupt FRAM fallback to defaults (5s, INF).
    for (const [v1Delay, rep, expectedEx1918, expectedEx1919] of [
      [4, 2, "EX191804;", "EX191902;"],
      [5, 3, "EX191807;", "EX191903;"],
      [6, 4, "EX191809;", "EX191904;"],
      [15, 5, "EX191818;", "EX191905;"],
    ] as const) {
      const packed = (rep << 4) | v1Delay;
      this.writeFram(VMR_FRAM_ADDR, Uint8Array.from([0x56, 0x01, packed, (~packed) & 0xff]));
      this.powerCycle();
      this.advance(400);
      this.assertCat("EX1918;", expectedEx1918);
      this.assertCat("EX1919;", expectedEx1919);
    }
    this.writeFram(VMR_FRAM_ADDR, Uint8Array.from([0x57, 0x12, 0x05, 0x00]));
    this.powerCycle();
    this.advance(400);
    this.assertCat("EX1918;", "EX191804;");
    this.assertCat("EX1919;", "EX191900;");
    this.assertWdtHealthy();
  }

  test_cancel_on_cat_commands_during_playing_and_listen(): void {
    this.setupUsbSimplex(5);
    this.assignChToSoftkey("CH1", "A");
    this.sim.setDvsPlayback(2000);
    const armedReady = this.sim.snapshot();

    // 1. During PLAYING: CAT commands accepted by stock firmware during DVS TX
    //    (PB00; stops DVS, MX1; takes over MOX TX).
    //    Stock CAT rejects/ignores FA/MD/ST/TX1 while DVS TX is already active.
    const playingCases: readonly (readonly [string, string, string | null, boolean])[] = [
      ["PB00", "PB00;", null, true],
      ["MX1", "MX1;", "MX0;", true],
    ];
    for (const [label, cmd, releaseCmd, expectStop0000] of playingCases) {
      this.sim.restore(armedReady);
      this.armSoftkeyRepeat("A", 0);
      this.advance(250);
      this.assertTopRightBanner("RPT TX", `[PLAYING ${label}] expected RPT TX banner`);
      const before = this.sim.dspSummary().cmdCount;
      const reply = this.cat(cmd, { waitMs: 250 });
      assert.equal(reply, "", `${cmd} failed during PLAYING: ${JSON.stringify(reply)}`);
      assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE, `[PLAYING ${label}]`);
      assert.equal(this.u8(MOX_FLAGS) & 0x10, 0, `[PLAYING ${label}]`);
      if (expectStop0000) {
        assert.ok(this.dvsCmdsSince(before).includes(0x0000), `[PLAYING ${label}] expected 0x0000`);
      }
      this.advance(250);
      this.assertNoTopRightBanner(`[PLAYING ${label}] banner not cleared`);
      if (releaseCmd !== null) {
        assert.equal(this.u8(TX_RX_SEQ), 3, `[PLAYING ${label}]`);
        assert.equal(this.cat(releaseCmd, { waitMs: 250 }), "", `[PLAYING ${label}]`);
      }
      assert.equal(this.u8(TX_RX_SEQ), 0, `[PLAYING ${label}]`);
      assert.equal(this.dsp().txActive, false, `[PLAYING ${label}]`);
    }

    // 2. During LISTEN (RX gap): every CAT TX / freq / mode / split / interval command
    //    cancels immediately, clears the banner, leaves zero stuck TX, and never re-triggers.
    this.sim.restore(armedReady);
    this.sim.setDvsPlayback(600);
    this.armSoftkeyRepeat("A", 0);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "entered LISTEN for CAT cancel matrix",
    });
    this.advance(250);
    const listenBanner = this.topRightBanner();
    assert.equal(listenBanner.active, true);
    assert.equal(listenBanner.fiveChar, false);
    assert.ok(
      listenBanner.text === "RPT 5s" || listenBanner.text === "RPT 4s",
      `expected RPT 5s/4s banner, got ${JSON.stringify(listenBanner.text)}`,
    );
    const listeningSnap = this.sim.snapshot();

    const listenCases: readonly (readonly [string, string, string | null])[] = [
      ["TX1", "TX1;", "TX0;"],
      ["MX1", "MX1;", "MX0;"],
      ["FA", "FA014210000;", null],
      ["MD", "MD03;", null],
      ["ST", "ST1;", null],
    ];
    for (const [label, cmd, releaseCmd] of listenCases) {
      this.sim.restore(listeningSnap);
      const before = this.sim.dspSummary().cmdCount;
      assert.equal(this.cat(cmd, { waitMs: 250 }), "", `[LISTEN ${label}]`);
      assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE, `[LISTEN ${label}]`);
      assert.equal(this.u8(MOX_FLAGS) & 0x10, 0, `[LISTEN ${label}]`);
      this.advance(250);
      this.assertNoTopRightBanner(`[LISTEN ${label}] banner not cleared`);
      if (releaseCmd !== null) {
        assert.equal(this.u8(TX_RX_SEQ), 3, `[LISTEN ${label}]`);
        assert.equal(this.cat(releaseCmd, { waitMs: 250 }), "", `[LISTEN ${label}]`);
      }
      assert.equal(this.u8(TX_RX_SEQ), 0, `[LISTEN ${label}]`);
      assert.equal(this.dsp().txActive, false, `[LISTEN ${label}]`);
      this.advance(5500);
      assert.deepEqual(this.dvsCmdsSince(before), [], `[LISTEN ${label}]`);
      assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE, `[LISTEN ${label}]`);
      assert.equal(this.u8(TX_RX_SEQ), 0, `[LISTEN ${label}]`);
    }
    this.assertWdtHealthy();
  }

  test_e2e_multicycle_inf_and_finite_repeat_counts(): void {
    // Part 1: Menu 19-18 = 1s (EX191800;) and Menu 19-19 = INF (EX191900; default).
    // Verify > 10 consecutive repeats (12 plays total) continue cleanly until cancelled.
    this.setupUsbSimplex(1, { delayPreset: VMR_DELAY_1S });
    this.assertCat("EX1919;", "EX191900;");
    this.assignChToSoftkey("CH1", "A");
    this.sim.setDvsPlayback(600);

    let cursor = this.sim.dspSummary().cmdCount;
    this.armSoftkeyRepeat("A", 0);
    assert.equal(this.u8(VMR_REPEATS_REM), VMR_REPEATS_INF);
    let playCount = this.dvsCmdsSince(cursor).filter(c => c === 0x2064).length;
    cursor = this.sim.dspSummary().cmdCount;

    for (let repeatIdx = 1; repeatIdx <= 11; repeatIdx++) {
      this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
        timeoutMs: 1500,
        pollMs: 20,
        description: `entered LISTEN after play #${repeatIdx}`,
      });
      assert.equal(this.u8(TX_RX_SEQ), 0);
      assert.equal(this.u8(MOX_FLAGS) & 0x10, 0);
      if (repeatIdx === 1) {
        this.advance(150);
        this.assertTopRightBanner("RPT 1s");
      }
      this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_PLAYING, {
        timeoutMs: 2200,
        pollMs: 20,
        description: `re-triggered INF repeat #${repeatIdx}`,
      });
      assert.equal(this.u8(TX_RX_SEQ), 3);
      assert.equal(this.u8(VMR_REPEATS_REM), VMR_REPEATS_INF);
      playCount += this.dvsCmdsSince(cursor).filter(c => c === 0x2064).length;
      cursor = this.sim.dspSummary().cmdCount;
    }

    assert.equal(playCount, 12, `expected 12 consecutive plays in INF mode, got ${playCount}`);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "continued into LISTEN after 12th play in INF mode",
    });
    const beforeCancel = this.sim.dspSummary().cmdCount;
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.equal(this.u8(MOX_FLAGS) & 0x10, 0);
    this.advance(250);
    this.assertNoTopRightBanner();
    this.advance(1500);
    assert.deepEqual(this.dvsCmdsSince(beforeCancel), []);

    // Part 2: Finite count Menu 19-19 = 2 repeats (EX191902;) -> exactly 3 plays total, auto-disarms.
    assert.equal(this.cat("EX191902;", { waitMs: 150 }), "");
    this.assertCat("EX1919;", "EX191902;");
    cursor = this.sim.dspSummary().cmdCount;
    this.armSoftkeyRepeat("A", 0);
    assert.equal(this.u8(VMR_REPEATS_REM), 2);
    let finitePlays = this.dvsCmdsSince(cursor).filter(c => c === 0x2064).length;
    cursor = this.sim.dspSummary().cmdCount;

    for (const expectedRem of [2, 1]) {
      assert.equal(this.u8(VMR_REPEATS_REM), expectedRem);
      this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
        timeoutMs: 1500,
        pollMs: 20,
        description: `finite entered LISTEN (rem=${expectedRem})`,
      });
      this.waitUntil(
        () => this.u8(VMR_STATE) === VMR_STATE_PLAYING && this.u8(VMR_REPEATS_REM) === expectedRem - 1,
        {
          timeoutMs: 2200,
          pollMs: 20,
          description: `finite re-triggered (rem=${expectedRem - 1})`,
        },
      );
      finitePlays += this.dvsCmdsSince(cursor).filter(c => c === 0x2064).length;
      cursor = this.sim.dspSummary().cmdCount;
    }

    assert.equal(this.u8(VMR_REPEATS_REM), 0);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_IDLE, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "auto-disarmed to IDLE after 2nd finite repeat",
    });
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.equal(this.u8(MOX_FLAGS) & 0x10, 0);
    this.advance(250);
    this.assertNoTopRightBanner();
    const beforeQuiet = this.sim.dspSummary().cmdCount;
    this.advance(2000);
    assert.deepEqual(this.dvsCmdsSince(beforeQuiet), []);
    assert.equal(finitePlays, 3, `expected 3 plays (1 initial + 2 repeats), got ${finitePlays}`);
    this.assertWdtHealthy();
  }

  test_e2e_cancel_during_listen_and_empty_slot_abort(): void {
    this.setupUsbSimplex(5);
    this.assignChToSoftkey("CH1", "A");
    this.assignChToSoftkey("CH2", "B");
    // CH1 recorded (600 ms); CH2 empty (bit 1 -> DSP sends [0xC7, 0x41]).
    this.sim.setDvsPlayback(600, 0x02);

    // 1. Cancel cleanly during the 5 s LISTEN countdown by tapping A.
    this.armSoftkeyRepeat("A", 0);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "CH1 entered LISTEN",
    });
    this.advance(250);
    const b = this.topRightBanner();
    assert.equal(b.active, true);
    assert.equal(b.fiveChar, false);
    assert.ok(b.text === "RPT 5s" || b.text === "RPT 4s");
    const beforeCancel = this.sim.dspSummary().cmdCount;
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.deepEqual(this.dvsCmdsSince(beforeCancel), []);
    this.assertNoTopRightBanner();
    this.advance(5500);
    assert.deepEqual(this.dvsCmdsSince(beforeCancel), []);

    // 2. Empty slot CH2 on B -> DSP [0xC7, 0x41] aborts immediately with zero retry.
    const beforeEmpty = this.sim.dspSummary().cmdCount;
    this.longHold("B", { holdMs: 1150, settleMs: 400 });
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_IDLE && this.u8(TX_RX_SEQ) === 0, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "empty slot CH2 aborted to IDLE",
    });
    this.advance(5500);
    const emptyCmds = this.dvsCmdsSince(beforeEmpty).filter(c => c === 0x2164);
    assert.equal(
      emptyCmds.length,
      1,
      `empty slot must not retry, got ${JSON.stringify(emptyCmds)}`,
    );
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    this.setupUsbSimplex(5, { pbOn: false });
    this.setMeters({ smeter: 12, settleMs: 180 });
    this.assignChToSoftkey("CH1", "A");
    this.longHold("A", { holdMs: 1150, settleMs: 250 });
    this.assertTopRightBanner("PB OFF");
    const pbOffFb = Uint8Array.from(this.lcd());

    this.enablePb();
    this.sim.setDvsPlayback(1200);

    this.armSoftkeyRepeat("A", 0);
    this.advance(200);
    this.assertTopRightBanner("RPT TX");
    const txFb = Uint8Array.from(this.lcd());

    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 2000,
      pollMs: 20,
      description: "entered LISTEN for screenshot",
    });
    this.advance(100);
    const listenBanner = this.topRightBanner();
    assert.equal(listenBanner.active, true);
    assert.ok(
      listenBanner.text === "RPT 5s" || listenBanner.text === "RPT 4s",
      `expected RPT 5s/4s banner, got ${JSON.stringify(listenBanner.text)}`,
    );
    const listenFb = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("voice-memory-repeat", [
      { fb: pbOffFb, label: "PB off (PB OFF)" },
      { fb: txFb, label: "TX (RPT TX)" },
      { fb: listenFb, label: `Listen (${listenBanner.text})` },
    ]);
  }

  test_fh2_short_tap_oneshot_and_stop_without_softkey_assignment(): void {
    this.setupUsbSimplex(5);
    this.sim.setDvsPlayback(2000);
    // Leave A/B/C at factory defaults (no CH1..CH5 assigned to soft keys).
    assert.notEqual(this.u8(0xff8cee), 25);

    // Short tap FH-2 button 1 -> plays CH1 once on release via stock DVS.
    const before1 = this.sim.dspSummary().cmdCount;
    this.tapFh2("1", { holdMs: 150, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.ok(this.dvsCmdsSince(before1).includes(0x2064), "expected CH1 DVS play cmd");
    this.waitUntil(() => this.u8(TX_RX_SEQ) === 3, {
      timeoutMs: 600,
      pollMs: 20,
      description: "FH-2 1 short-tap TX active",
    });

    // Second tap of FH-2 button 1 while playing passes straight through to stop immediately.
    const beforeStop = this.sim.dspSummary().cmdCount;
    this.tapFh2("1", { holdMs: 150, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.ok(this.dvsCmdsSince(beforeStop).includes(0x0000), "expected immediate DVS stop");
    assert.equal(this.u8(TX_RX_SEQ), 0);

    // Short tap FH-2 button 5 -> plays CH5 once.
    const before5 = this.sim.dspSummary().cmdCount;
    this.tapFh2("5", { holdMs: 150, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.ok(this.dvsCmdsSince(before5).includes(0x2464), "expected CH5 DVS play cmd");
    this.tapFh2("5", { holdMs: 150, settleMs: 300 });
    assert.equal(this.u8(TX_RX_SEQ), 0);
    this.assertWdtHealthy();
  }

  test_fh2_long_hold_repeat_byte2_hold_mask_and_cross_surface_cancel(): void {
    this.setupUsbSimplex(1);
    this.sim.setDvsPlayback(900);
    assert.equal(this.sim.remAdc!(), 0);

    // 1. Hold FH-2 button 3 (CH3, byte-2 bit 2 = 0x04) past 1 s and KEEP IT HELD across
    //    25+ lifecycle ticks to prove the 32-key hold mask does not falsely cancel!
    const beforeArm = this.sim.dspSummary().cmdCount;
    this.holdFh2(
      "3",
      () => {
        this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_PLAYING, {
          timeoutMs: 600,
          pollMs: 20,
          description: "FH-2 3 entered PLAYING while still held",
        });
        assert.notEqual(
          this.u8(DEBOUNCED_KEY_MATRIX_B2) & 0x04,
          0,
          "expected FH-2 3 bit still down in debounced_key_matrix[2]",
        );
        assert.equal(this.u8(VMR_ARM_HOLD_ACTIVE), 1);
        assert.equal(this.u8(VMR_CH), 2);
        // Stay held across 250 ms (25 lifecycle ticks): must stay armed & show RPT TX!
        this.advance(250);
        assert.equal(this.u8(VMR_STATE), VMR_STATE_PLAYING);
        assert.equal(this.u8(VMR_ARM_HOLD_ACTIVE), 1);
        this.assertTopRightBanner("RPT TX");
      },
      { holdMs: 1300, releaseSettleMs: 120 },
    );
    assert.ok(this.dvsCmdsSince(beforeArm).includes(0x2264), "expected CH3 initial play");
    // Release cleared arm_hold_active while staying armed.
    assert.equal(this.u8(VMR_ARM_HOLD_ACTIVE), 0);

    // Wait for cycle 1 EOF -> LISTEN -> automatic cycle 2 repeat on CH3.
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "FH-2 repeat entered LISTEN",
    });
    const beforeCycle2 = this.sim.dspSummary().cmdCount;
    this.waitUntil(
      () => this.u8(VMR_STATE) === VMR_STATE_PLAYING && this.dvsCmdsSince(beforeCycle2).includes(0x2264),
      {
        timeoutMs: 2200,
        pollMs: 20,
        description: "FH-2 repeat triggered 2nd CH3 play automatically",
      },
    );

    // Tapping FH-2 3 again cancels cleanly without re-triggering one-shot.
    const beforeTapCancel = this.sim.dspSummary().cmdCount;
    this.tapFh2("3", { holdMs: 150, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    const cancelCmds = this.dvsCmdsSince(beforeTapCancel);
    assert.ok(cancelCmds.includes(0x0200), "expected CH3 DVS stop (0x0200) on FH-2 3 cancel");
    assert.equal(cancelCmds.includes(0x2264), false, "cancel tap must not re-trigger CH3 one-shot");

    // 2. Cross-surface cancel: assign CH1 to [A], arm on FH-2 1, tap [A] during LISTEN ->
    //    cancels cleanly with zero one-shot re-trigger.
    this.setupUsbSimplex(5);
    this.assignChToSoftkey("CH1", "A");
    this.sim.setDvsPlayback(600);
    this.armFh2Repeat("1", 0);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "FH-2 1 entered LISTEN before cross-surface [A] cancel",
    });
    const beforeCrossA = this.sim.dspSummary().cmdCount;
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.deepEqual(
      this.dvsCmdsSince(beforeCrossA),
      [],
      "tapping [A]=CH1 while armed on FH-2 1 must stop cleanly without re-triggering one-shot",
    );

    // 3. Reverse cross-surface cancel: arm on front-panel [A]=CH1, tap FH-2 1 during LISTEN ->
    //    cancels cleanly with zero one-shot re-trigger.
    this.armSoftkeyRepeat("A", 0);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "[A] entered LISTEN before cross-surface FH-2 1 cancel",
    });
    const beforeCrossFh2 = this.sim.dspSummary().cmdCount;
    this.tapFh2("1", { holdMs: 150, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.deepEqual(
      this.dvsCmdsSince(beforeCrossFh2),
      [],
      "tapping FH-2 1 while armed on [A]=CH1 must stop cleanly without re-triggering one-shot",
    );

    // 4. Another FH-2 button (DEC) also cancels armed repeat immediately.
    this.armFh2Repeat("2", 1);
    this.tapFh2("DEC", { holdMs: 150, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    this.assertWdtHealthy();
  }

  test_fh2_pb_off_hold_keeps_banner_alive_and_zero_rf(): void {
    this.setupUsbSimplex(5, { pbOn: false });
    assert.equal(this.u8(0xff207a) & 0x02, 0);

    const before = this.sim.dspSummary().cmdCount;
    this.holdFh2(
      "2",
      () => {
        // Still holding FH-2 2 (byte-2 bit 1 = 0x02) across 25+ lifecycle ticks:
        // PB OFF notice must stay visible and zero RF must occur.
        assert.notEqual(this.u8(DEBOUNCED_KEY_MATRIX_B2) & 0x02, 0);
        assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
        assert.equal(this.u8(VMR_ARM_HOLD_ACTIVE), 1);
        assert.ok(this.u8(VMR_NOTICE_TICKS) > 100);
        this.advance(250);
        assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
        assert.ok(this.u8(VMR_NOTICE_TICKS) > 50, "PB OFF notice must stay alive while holding FH-2 2");
        this.assertTopRightBanner("PB OFF");
      },
      { holdMs: 1300, releaseSettleMs: 120 },
    );
    assert.equal(this.u8(VMR_ARM_HOLD_ACTIVE), 0);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.deepEqual(this.dvsCmdsSince(before), []);

    // Wait for natural ~1.5 s expiry.
    this.advance(1600);
    assert.equal(this.u8(VMR_NOTICE_TICKS), 0);
    this.assertNoTopRightBanner();
    this.assertWdtHealthy();
  }

  test_fh2_stock_passthroughs_mem_record_direct_freq_and_cw(): void {
    this.setupUsbSimplex(5);

    // 1. FH-2 MEM + 1 recording passes through to stock (dvs_status_flags & 0xC0).
    const beforeRec = this.sim.dspSummary().cmdCount;
    this.tapFh2("MEM", { holdMs: 150, settleMs: 250 });
    assert.notEqual(this.u8(DVS_STATUS_FLAGS) & 0x40, 0, "expected FH-2 MEM to arm DVS record");
    this.tapFh2("1", { holdMs: 150, settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(VMR_PENDING_PRESS), 0);
    assert.ok(
      this.dvsCmdsSince(beforeRec).includes(0x3000),
      "expected FH-2 MEM + 1 to send stock DVS record command (0x3000)",
    );
    // Cancel/exit record mode cleanly via MEM.
    this.tapFh2("MEM", { holdMs: 150, settleMs: 250 });
    if ((this.u8(DVS_STATUS_FLAGS) & 0xc0) !== 0) {
      this.tapFh2("MEM", { holdMs: 150, settleMs: 250 });
    }
    assert.equal(this.u8(DVS_STATUS_FLAGS) & 0xc0, 0);

    // 2. Direct frequency entry via FH-2 ENT + digits 1..5 + ENT passes through to stock.
    this.cat("FA014200000;", { waitMs: 120 });
    const beforeDf = this.sim.dspSummary().cmdCount;
    this.tapFh2("ENT", { holdMs: 150, settleMs: 250 });
    assert.notEqual(
      this.u8(QUICK_DIAL_ROUNDING_FLAGS) & 0x40,
      0,
      "expected FH-2 ENT to enter direct frequency entry (0xFF201C bit 6)",
    );
    // Enter 14.235 MHz using FH-2 digits 1, 4, 2, 3, 5, DN (0), DN (0), ENT!
    for (const btn of ["1", "4", "2", "3", "5", "DN", "DN", "ENT"] as const) {
      this.tapFh2(btn, { holdMs: 150, settleMs: 180 });
    }
    assert.equal(this.u8(QUICK_DIAL_ROUNDING_FLAGS) & 0x40, 0, "expected direct freq entry committed");
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.deepEqual(this.dvsCmdsSince(beforeDf), [], "direct freq entry must emit zero DVS cmds");
    this.assertCat("FA;", "FA014235000;");

    // 3. CW mode: FH-2 1 passes straight through to stock CW memory keyer (zero VMR intercept).
    this.cat("MD03;", { waitMs: 120 });
    const beforeCw = this.sim.dspSummary().cmdCount;
    this.tapFh2("1", { holdMs: 150, settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(VMR_PENDING_PRESS), 0);
    assert.deepEqual(this.dvsCmdsSince(beforeCw), [], "CW mode FH-2 1 must not trigger SSB DVS");
    this.assertWdtHealthy();
  }
}

/** Exercise voice-memory-repeat's TX-Bus guard alongside tx-bus + quick-tune. */
export class VoiceMemoryRepeatTxBusAcceptance extends VoiceRepeatHelpers {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "badge-bus",
    "function-pages",
    "menu-favorites",
    "softkey-pages",
    "tx-bus",
    "menu-bus",
    "swr-meter",
    "quick-tune",
    "voice-memory-repeat",
  ] as const;

  test_tx_bus_idle_works_active_quick_tune_blocks_and_cancels_listen(): void {
    this.setupUsbSimplex(5);
    this.assignChToSoftkey("CH1", "A");
    this.assertCat("FK01W,MODEKEYS,SSBB,TOOL:QTUNE;", "FK01V,MODEKEYS,SSBB,TOOL:QTUNE;");
    this.advance(200);
    this.assertSoftkey(1, "QTUNE");

    // 1. With tx-bus + quick-tune installed and idle, voice-memory-repeat arms & cancels cleanly.
    const cmds = this.armSoftkeyRepeat("A", 0);
    assert.ok(cmds.includes(0x2064));
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);

    // 2. While quick-tune owns TX Bus, long-holding [A] is refused (zero DVS commands).
    this.tap("B", { settleMs: 300 });
    assert.equal(this.dsp().txActive, true);
    assert.equal(this.u8(TX_RX_SEQ), 3);
    const beforeBlocked = this.sim.dspSummary().cmdCount;
    this.longHold("A", { holdMs: 1150, settleMs: 250 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.deepEqual(this.dvsCmdsSince(beforeBlocked), []);
    // Quick Tune aborted on key press or can be stopped cleanly to return to idle RX.
    if (this.dsp().txActive) {
      this.tap("CLAR", { settleMs: 300 });
    }
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.u8(TX_RX_SEQ), 0);

    // 3. During LISTEN, starting quick-tune cancels voice-memory-repeat immediately.
    this.sim.setDvsPlayback(600);
    this.armSoftkeyRepeat("A", 0);
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 1500,
      pollMs: 20,
      description: "entered LISTEN before quick-tune",
    });
    this.advance(250);
    const bQt = this.topRightBanner();
    assert.equal(bQt.active, true);
    assert.equal(bQt.fiveChar, false);
    assert.ok(bQt.text === "RPT 5s" || bQt.text === "RPT 4s");
    const beforeQt = this.sim.dspSummary().cmdCount;
    this.tap("B", { settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    this.advance(250);
    this.assertNoTopRightBanner();
    if (this.dsp().txActive) {
      this.tap("CLAR", { settleMs: 300 });
    }
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.equal(this.dsp().txActive, false);
    // Advancing past the 5 s listen interval emits zero DVS starts.
    this.advance(5500);
    assert.deepEqual(this.dvsCmdsSince(beforeQt), []);
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    this.assertWdtHealthy();
  }
}

/**
 * Isolate voice-memory-repeat's TX-Bus guard (tx_call 0x0100 & 0x0200).
 *
 * Builds the real tx-bus + voice-memory-repeat stack (without quick-tune's
 * modal key handler) and restores the stock jsr at 0x02e670 so real tx_abi
 * (0x42500) and tx_call (0x42504) run unmodified while txb_active can be
 * held busy with zero stock TX/spot flags and zero front-panel key events.
 */
export class VoiceMemoryRepeatTxBusGuardTests extends VoiceRepeatHelpers {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "menu-bus",
    "tx-bus",
    "voice-memory-repeat",
  ] as const;

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(VoiceMemoryRepeatTxBusGuardTests.patches);
    assert.deepEqual(main.subarray(0x42500, 0x42504), new Uint8Array([0x54, 0x01, 0x53, 0x01]));
    assert.equal(main[0x02e670], 0x5e);
    const image = Uint8Array.from(main);
    image.set([0x5e, 0x02, 0xf0, 0xa6], 0x02e670);
    return [image, panel];
  }

  #setTxBusActive(activeByte: number): void {
    const data = new Uint8Array([0x51, 0x54, 0x00, 0x00, activeByte, 0x00]); // "QT\0\0" + activeByte + 0
    this.pokeMainRam(0xff9030, data);
    this.assertRam(0xff9030, data);
  }

  test_tx_bus_guard_blocks_arming_and_cancels_listen_for_both_owners(): void {
    this.setupUsbSimplex(5);
    this.assignChToSoftkey("CH1", "A");
    this.sim.setDvsPlayback(600);
    const ready = this.sim.snapshot();

    // Owner 1 (Quick Tune: txb_active = 0x02 -> tx_call(0x0100) == 2)
    // Owner 2 (SWR Sweep:  txb_active = 0x06 -> tx_call(0x0200) == 2)
    const owners: readonly (readonly [string, number])[] = [
      ["quick-tune", 0x02],
      ["swr-sweep", 0x06],
    ];
    for (const [owner, activeByte] of owners) {
      // Phase: arm-refused
      this.sim.restore(ready);
      this.#setTxBusActive(activeByte);
      assert.equal(this.u8(TX_RX_SEQ), 0, `[arm-refused ${owner}]`);
      assert.equal(this.u8(0xff2019) & 0x06, 0, `[arm-refused ${owner}]`);
      let before = this.sim.dspSummary().cmdCount;
      this.longHold("A", { holdMs: 1150, settleMs: 250 });
      assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE, `[arm-refused ${owner}]`);
      assert.deepEqual(this.dvsCmdsSince(before), [], `[arm-refused ${owner}]`);
      assert.equal(this.u8(TX_RX_SEQ), 0, `[arm-refused ${owner}]`);

      // Phase: listen-cancelled
      this.sim.restore(ready);
      this.#setTxBusActive(0x00);
      this.armSoftkeyRepeat("A", 0);
      this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
        timeoutMs: 1500,
        pollMs: 20,
        description: `entered LISTEN before ${owner} TX-Bus claim`,
      });
      this.advance(250);
      const bGuard = this.topRightBanner();
      assert.equal(bGuard.active, true, `[listen-cancelled ${owner}]`);
      assert.equal(bGuard.fiveChar, false, `[listen-cancelled ${owner}]`);
      assert.ok(
        bGuard.text === "RPT 5s" || bGuard.text === "RPT 4s",
        `[listen-cancelled ${owner}] expected RPT 5s/4s, got ${JSON.stringify(bGuard.text)}`,
      );
      before = this.sim.dspSummary().cmdCount;

      // Assert TX-Bus ownership with zero front-panel keys and zero TX/spot flags.
      this.#setTxBusActive(activeByte);
      assert.equal(this.u8(TX_RX_SEQ), 0, `[listen-cancelled ${owner}]`);
      assert.equal(this.u8(0xff2019) & 0x06, 0, `[listen-cancelled ${owner}]`);
      this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_IDLE, {
        timeoutMs: 200,
        pollMs: 10,
        description: `LISTEN cancelled by ${owner} TX-Bus guard`,
      });
      this.advance(250);
      this.assertNoTopRightBanner(`[listen-cancelled ${owner}]`);
      this.advance(5500);
      assert.deepEqual(this.dvsCmdsSince(before), [], `[listen-cancelled ${owner}]`);
      assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE, `[listen-cancelled ${owner}]`);
      assert.equal(this.u8(TX_RX_SEQ), 0, `[listen-cancelled ${owner}]`);
    }
    this.assertWdtHealthy();
  }
}

export class StackedVoiceMemoryRepeatAcceptance extends VoiceRepeatHelpers {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "badge-bus",
    "function-pages",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
    "tx-bus",
    "quick-tune",
    "swr-meter",
    "menu-bus",
    "swr-hold",
    "s-meter-hold",
    "cat-atas-tune",
    "voice-memory-repeat",
  ] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;

  test_stacked_p1_p2_and_shift_favorite_behaviors(): void {
    this.setupUsbSimplex(5);

    // 1. Page 1 (P1): assign CH1 to A via stock F-LIST long-hold, and bind B to
    //    a Menu override (16-03 HF PWR) via softkey-pages CAT FK so we test mixed
    //    stock-CH + Menu-override cancellation during TX (softkey-pages modal_key[3]
    //    consumes B during TX before voice-memory-repeat modal_key[6]).
    this.assignChToSoftkey("CH1", "A");
    this.assertCat("FK01W,MODEKEYS,SSBB,MENU:1603;", "FK01V,MODEKEYS,SSBB,MENU:1603;");
    this.advance(200);
    this.assertSoftkey(1, "HFP");

    const cmdsP1 = this.armSoftkeyRepeat("A", 0);
    assert.ok(cmdsP1.includes(0x2064));
    this.advance(250);
    this.assertTopRightBanner("RPT TX");
    const beforeBCancel = this.sim.dspSummary().cmdCount;
    this.tap("B", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.ok(this.dvsCmdsSince(beforeBCancel).includes(0x0000));

    // Re-arm A and verify tapping A cancels cleanly too.
    this.armSoftkeyRepeat("A", 0);
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);

    // 2. Flip to Page 2 (P2) via [F] + [CLAR], assign CH2 to B, verify short=once, long=repeat.
    this.chord("F", "CLAR", { settleMs: 300 });
    this.assertOnOperatingScreen();
    this.assignChToSoftkey("CH2", "B");

    const beforeP2Short = this.sim.dspSummary().cmdCount;
    this.tap("B", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.ok(this.dvsCmdsSince(beforeP2Short).includes(0x2164));
    this.tap("B", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(TX_RX_SEQ), 0);

    const cmdsP2 = this.armSoftkeyRepeat("B", 1);
    assert.ok(cmdsP2.includes(0x2164));
    this.advance(250);
    this.assertTopRightBanner("RPT TX");
    this.tap("B", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.equal(this.u8(TX_RX_SEQ), 0);

    // 3. Shift favorite ([F] + [A] via menu-favorites) bound to CH1 plays one-shot only.
    this.highlightFlistLabel("CH1");
    this.chord("F", "A", { settleMs: 300 });
    this.assertOnOperatingScreen();
    const beforeShift = this.sim.dspSummary().cmdCount;
    this.chord("F", "A", { settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    assert.ok(this.dvsCmdsSince(beforeShift).includes(0x2064));
    this.assertWdtHealthy();
  }

  test_voltmeter_hides_during_rpt_tx_and_listen_and_restores_on_idle(): void {
    this.setupUsbSimplex(15);
    this.assignChToSoftkey("CH1", "A");
    this.sim.setDvsPlayback(1500);
    this.advance(250);

    // Idle RX: voltmeter 1.1 draws NN.NV at page 0 cols 140..159.
    this.assertNoTopRightBanner();
    const idleVoltCols = Uint8Array.from(this.lcd().subarray(140, 160));
    assert.ok(
      idleVoltCols.some(b => b !== 0),
      "expected upstream voltmeter pixels in page 0 cols 140..159 on idle RX",
    );

    // Arm repeat -> PLAYING: top-right banner shows "RPT TX" (bit 2 set) and voltmeter hides cleanly.
    this.armSoftkeyRepeat("A", 0);
    this.advance(200);
    this.assertTopRightBanner("RPT TX");
    const txTopRight = Uint8Array.from(this.lcd().subarray(140, 160));
    // Voltmeter writes cols 157..159 (outside the 49-px top-right box cols 108..156);
    // when voltmeter yields cleanly, cols 157..159 in page 0 are blank (zero).
    assert.deepEqual(
      txTopRight.subarray(17, 20),
      new Uint8Array([0, 0, 0]),
      "voltmeter must hide during RPT TX top-right banner",
    );

    // Transition to LISTEN (15 s -> "RPT15s" or "RPT14s"): voltmeter stays cleanly hidden.
    this.waitUntil(() => this.u8(VMR_STATE) === VMR_STATE_LISTEN, {
      timeoutMs: 2500,
      pollMs: 20,
      description: "entered LISTEN with voltmeter stacked",
    });
    this.advance(250);
    const listenB = this.topRightBanner();
    assert.equal(listenB.active, true);
    assert.equal(listenB.fiveChar, false);
    assert.ok(
      listenB.text === "RPT15s" || listenB.text === "RPT14s",
      `expected 2-digit countdown RPT15s/RPT14s, got ${JSON.stringify(listenB.text)}`,
    );
    const listenTopRight = Uint8Array.from(this.lcd().subarray(140, 160));
    assert.deepEqual(
      listenTopRight.subarray(17, 20),
      new Uint8Array([0, 0, 0]),
      "voltmeter must stay hidden during RPT listen countdown",
    );

    // Cancel repeat -> idle RX: top-right banner clears and voltmeter restores identically.
    this.tap("A", { holdMs: 120, settleMs: 300 });
    assert.equal(this.u8(VMR_STATE), VMR_STATE_IDLE);
    this.advance(250);
    this.assertNoTopRightBanner();
    assert.deepEqual(
      this.lcd().subarray(140, 160),
      idleVoltCols,
      "voltmeter must restore identically after repeat ends",
    );
    this.assertWdtHealthy();
  }
}
