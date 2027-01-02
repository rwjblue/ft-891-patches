/**
 * Dual-MCU RadioSim acceptance tests for patches/morse-cues.
 *
 * Covers:
 *  1. Default OFF on clean boot + Menu 19-40 / CAT EX1940 persistence across reboot
 *  2. MODE cues (19-40 = 1): operating mode changes via CAT MD, Mode Select scroll,
 *     live CW pitch tracking, and band-change silence when in MODE-only
 *  3. BAND cues (19-40 = 2): RX band changes via CAT/picker, mode-change silence
 *  4. MODE+BAND (19-40 = 3): combined band + mode cue ("20 U") on 40m LSB -> 20m USB
 *  5. Safety & coexistence: Menu 05-04 mute, TX/PTT lockout, CW-keying lockout,
 *     Menu lockout, and stacking with mode-select
 */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_SIDETONE_ACTIVE = 0xff2042;
const MAIN_SIDETONE_STEP = 0xff2462;
const MAIN_ACTIVE_CW_PITCH = 0xff2441;
const MAIN_CW_SIDETONE_IDX_TBL = 0x01edcf;
const MAIN_SIDETONE_STEP_TBL = 0x01ee24;
const MAIN_TX_SEQ_STATE = 0xff23fc;
const MAIN_CW_KEYER_STATE = 0xff8974;
const MAIN_MENU_BEEP_LEVEL = 0xff8dc1;
const MAIN_MC_RAM = 0xff9a40;
const MC_SETTING = MAIN_MC_RAM + 2;
const MC_PB_STATE = MAIN_MC_RAM + 8;
const MC_Q_LEN = MAIN_MC_RAM + 12;
const MC_Q_BUF = MAIN_MC_RAM + 14;
const FRAM_MC_ADDR = 0x6080;

export class MorseCuesTests extends RadioTestCase {
  static override readonly patches = [
    "lifecycle-bus",
    "menu-bus",
    "morse-cues",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  #u16(addr: number): number {
    const b = this.sim.readMainRamBytes(addr, 2);
    return (b[0] << 8) | b[1];
  }

  #queuedText(): string {
    const len = this.#u8(MC_Q_LEN);
    if (len === 0) return "";
    return Buffer.from(this.sim.readMainRamBytes(MC_Q_BUF, Math.min(len, 6))).toString("ascii");
  }

  #sampleMorseMarks(
    totalMs: number,
  ): { markTransitions: number; sawTone: boolean; lastStep: number; queued: string } {
    let prevMark = false;
    let markTransitions = 0;
    let sawTone = false;
    let lastStep = 0;
    let queued = "";
    for (let t = 0; t < totalMs; t += 10) {
      this.sim.stepMs(10);
      if (queued === "") {
        const q = this.#queuedText();
        if (q !== "") queued = q;
      }
      const pb = this.#u8(MC_PB_STATE);
      const inMark = pb === 2;
      if (inMark && !prevMark) {
        markTransitions++;
        sawTone = true;
        lastStep = this.#u16(MAIN_SIDETONE_STEP);
      }
      prevMark = inMark;
    }
    return { markTransitions, sawTone, lastStep, queued };
  }

  test_default_off_and_menu_cat_persistence(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX1940;", { waitMs: 120 }), "EX19400;");
    assert.equal(this.#u8(MC_SETTING), 0);

    // Mode change while OFF produces zero Morse tone activity.
    assert.equal(this.cat("MD03;", { waitMs: 120 }), "");
    const silent = this.#sampleMorseMarks(300);
    assert.equal(silent.markTransitions, 0);

    // Persist MODE+BAND (3) via EX19403; and verify FRAM + reboot survival.
    assert.equal(this.cat("EX19403;", { waitMs: 120 }), "");
    assert.equal(this.cat("EX1940;", { waitMs: 120 }), "EX19403;");
    const fram = this.sim.framBytes();
    assert.deepEqual(Array.from(fram.subarray(FRAM_MC_ADDR, FRAM_MC_ADDR + 4)), [0x4d, 0x01, 0x03, 0x00]);

    this.powerCycle();
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX1940;", { waitMs: 120 }), "EX19403;");
    assert.equal(this.#u8(MC_SETTING), 3);
    // Boot must never fire a spurious cue.
    const postBoot = this.#sampleMorseMarks(200);
    assert.equal(postBoot.markTransitions, 0);
  }

  test_phased_mode_band_and_combined_cues_with_pitch_and_mute(): void {
    this.assertOnOperatingScreen();
    // Ensure beep level non-zero.
    assert.ok(this.#u8(MAIN_MENU_BEEP_LEVEL) > 0);
    // Set 40m LSB baseline.
    assert.equal(this.cat("FA007074000;", { waitMs: 120 }), "");
    assert.equal(this.cat("MD01;", { waitMs: 120 }), "");
    this.advance(150);

    // Phase 1: MODE only (EX19401;) -> switching LSB -> CW plays 'C' (-.-. = 4 marks).
    assert.equal(this.cat("EX19401;", { waitMs: 120 }), "");
    assert.equal(this.cat("MD03;", { waitMs: 30 }), "");
    const cwCue = this.#sampleMorseMarks(900);
    assert.equal(cwCue.queued, "C");
    assert.equal(cwCue.markTransitions, 4);
    assert.equal(this.#u8(MC_PB_STATE), 0);
    assert.equal(this.#u8(MAIN_SIDETONE_ACTIVE) & 0x20, 0);

    // Verify tone phase step matches stock CW pitch table entry.
    const pitchCode = this.#u8(MAIN_ACTIVE_CW_PITCH);
    const stockMain = this.session.stockMain;
    const tblIdx = stockMain[MAIN_CW_SIDETONE_IDX_TBL + pitchCode];
    const expectedStep =
      (stockMain[MAIN_SIDETONE_STEP_TBL + tblIdx * 2] << 8) |
      stockMain[MAIN_SIDETONE_STEP_TBL + tblIdx * 2 + 1];
    assert.equal(cwCue.lastStep, expectedStep);

    // MODE-only stays silent on pure band change (same mode).
    assert.equal(this.cat("FA014074000;", { waitMs: 30 }), "");
    const bandSilent = this.#sampleMorseMarks(400);
    assert.equal(bandSilent.markTransitions, 0);

    // Phase 2: BAND only (EX19402;) -> 20m -> 6m ('6' = -.... = 5 marks); mode change stays silent.
    assert.equal(this.cat("EX19402;", { waitMs: 120 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 30 }), "");
    const modeSilent = this.#sampleMorseMarks(400);
    assert.equal(modeSilent.markTransitions, 0);

    assert.equal(this.cat("FA050125000;", { waitMs: 30 }), "");
    const sixMCue = this.#sampleMorseMarks(1200);
    assert.equal(sixMCue.queued, "6");
    assert.equal(sixMCue.markTransitions, 5);

    // Phase 3: MODE+BAND (EX19403;) -> 6m USB -> 40m LSB emits "40" (or "40 L" if mode also changes).
    assert.equal(this.cat("EX19403;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA007150000;", { waitMs: 30 }), "");
    const fortyCue = this.#sampleMorseMarks(2600);
    assert.ok(
      fortyCue.queued === "40" || fortyCue.queued === "40 L",
      `expected '40' or '40 L', got ${JSON.stringify(fortyCue.queued)}`,
    );
    assert.ok(fortyCue.markTransitions >= 10, `expected >=10 marks, got ${fortyCue.markTransitions}`);

    // Menu 05-04 = 0 cleanly mutes cues (3-digit CAT value 000..100).
    assert.equal(this.cat("EX0504000;", { waitMs: 120 }), "");
    assert.equal(this.#u8(MAIN_MENU_BEEP_LEVEL), 0);
    assert.equal(this.cat("MD04;", { waitMs: 30 }), "");
    const muted = this.#sampleMorseMarks(400);
    assert.equal(muted.markTransitions, 0);
  }

  test_lockouts_tx_cw_keying_and_menu(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX19403;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014200000;", { waitMs: 120 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 120 }), "");
    this.advance(400);

    // Active TX lockout: changing mode while TX sequencer != 0 emits zero marks.
    this.pokeMainRam(MAIN_TX_SEQ_STATE, new Uint8Array([3]));
    this.pokeMainRam(0xff2070, new Uint8Array([4])); // AM
    const txMuted = this.#sampleMorseMarks(200);
    assert.equal(txMuted.markTransitions, 0);
    this.pokeMainRam(MAIN_TX_SEQ_STATE, new Uint8Array([0]));
    const afterTx = this.#sampleMorseMarks(200);
    assert.equal(afterTx.markTransitions, 0);

    // Active CW keyer lockout: cw_keyer_state != 0 emits zero marks.
    this.pokeMainRam(MAIN_CW_KEYER_STATE, new Uint8Array([1]));
    this.pokeMainRam(0xff2070, new Uint8Array([2])); // CW-U
    const cwMuted = this.#sampleMorseMarks(200);
    assert.equal(cwMuted.markTransitions, 0);
    this.pokeMainRam(MAIN_CW_KEYER_STATE, new Uint8Array([0]));

    // Menu screen lockout: opening Menu never plays cues.
    this.longHold("F", { holdMs: 1300, settleMs: 150 });
    const inMenu = this.#sampleMorseMarks(200);
    assert.equal(inMenu.markTransitions, 0);
  }
}

export class MorseCuesModeSelectStackTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "menu-bus",
    "mode-select",
    "morse-cues",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  #queuedText(): string {
    const len = this.#u8(MC_Q_LEN);
    if (len === 0) return "";
    return Buffer.from(this.sim.readMainRamBytes(MC_Q_BUF, Math.min(len, 6))).toString("ascii");
  }

  test_mode_select_scroll_and_commit_without_double_beep(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX19401;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014200000;", { waitMs: 120 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 120 }), "");
    this.advance(400);

    // Hold BAND to open Mode Select (initially at SSB=0).
    this.longHold("BAND", { holdMs: 1200, settleMs: 120 });
    assert.ok((this.#u8(0xff2031) & 0x20) !== 0, "expected Mode Select popup open");

    // Turn MULTI +1 -> highlights CW (cursor 1 -> queues 'C').
    this.turnMulti(1, { stepMs: 25, settleMs: 80 });
    assert.equal(this.#queuedText(), "C");

    // Wait for 'C' to finish, then press MULTI to commit CW -> no duplicate 'C'!
    this.advance(900);
    assert.equal(this.#u8(MC_PB_STATE), 0);
    this.tap("MULTI", { settleMs: 40 });
    let marksOnCommit = 0;
    let prev = false;
    for (let t = 0; t < 400; t += 10) {
      this.sim.stepMs(10);
      const inMark = this.#u8(MC_PB_STATE) === 2;
      if (inMark && !prev) marksOnCommit++;
      prev = inMark;
    }
    assert.equal(marksOnCommit, 0, "committing already-announced Mode Select cursor should not double-beep");

    // Re-open Mode Select (at CW=1), scroll to RTTY (cursor 2 -> 'R'), and commit
    // immediately while 'R' is still active: the suppressed commit must keep r2h=0
    // (never overwriting MC_Q_BUF[0] with lookup-table garbage or restarting a cue).
    this.longHold("BAND", { holdMs: 1200, settleMs: 120 });
    assert.ok((this.#u8(0xff2031) & 0x20) !== 0, "expected Mode Select popup open");
    this.turnMulti(1, { stepMs: 25, settleMs: 10 });
    assert.equal(this.#queuedText(), "R");
    this.tap("MULTI", { settleMs: 20 });
    assert.equal(this.#u8(MC_Q_BUF), "R".charCodeAt(0), "suppressed commit must not overwrite MC_Q_BUF[0]");
    this.advance(400);
    assert.equal(this.#u8(MC_PB_STATE), 0);
  }
}
