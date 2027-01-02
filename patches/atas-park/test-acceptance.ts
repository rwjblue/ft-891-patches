/**
 * Dual-MCU RadioSim acceptance tests for patches/atas-park.
 *
 * Covers:
 *  1. Non-ATAS refusal (Menu 16-15 != ATAS): zero motor/TX, SET ATAS toast
 *  2. Full RF-free DC-only retract from MODS -> PARK with virtual ATAS-120A:
 *     motor drives DOWN (-1), tx_rx_seq_state == 0 and wait_display_flags bit 7 == 0
 *     throughout, posUm retracts to 0, 100 ms brake-to-off, persists 60 MHz +
 *     bit6=1/bit7=0, and next normal TNR press extends directly (+1) without
 *     re-running a 60 s blind retract!
 *  3. Instant front-panel key abort, PTT abort, and overcurrent fault abort
 *     (clean 100 ms brake-to-off, bit 6 cleared to unknown)
 *  4. Hotkey binding on plain A/B/C (softkey-pages) + stacking with atas-tune
 *     and cat-atas-tune
 */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_WAIT_DISPLAY_FLAGS = 0xff2011;
const MAIN_ATAS_ACTIVE_FLAGS = 0xff2054;
const MAIN_TX_SEQ_STATE = 0xff23fc;
const MAIN_ATAS_SEQ_STATE = 0xff8b7f;
const MAIN_ATAS_PERSISTED_FLAGS = 0xff8cfd;
const MAIN_ATAS_LAST_FREQ = 0xff8cfe;
const MAIN_AP_RAM = 0xff9a58;
const AP_STATE = MAIN_AP_RAM + 0;
const AP_TIMER = MAIN_AP_RAM + 2;
const AP_TOAST = MAIN_AP_RAM + 4;
const MAIN_IO_PORT2 = 0xffff41;

export class AtasParkTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "display-bus",
    "atas-park",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  #u32(addr: number): number {
    const b = this.sim.readMainRamBytes(addr, 4);
    return ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) >>> 0;
  }

  #launchParkFromMods(): void {
    this.highlightMod("PARK ");
    this.tap("MULTI", { settleMs: 120 });
  }

  test_refuses_when_tuner_select_not_atas(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX16150;", { waitMs: 120 }), ""); // OFF
    this.#launchParkFromMods();
    assert.equal(this.#u8(AP_STATE), 3); // TOAST
    assert.equal(this.#u8(AP_TOAST), 4); // SET ATAS
    assert.equal(this.#u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x31, 0);
    assert.equal(this.#u8(MAIN_TX_SEQ_STATE), 0);
  }

  test_full_rf_free_retract_and_clean_post_park_tnr_extend(): void {
    this.assertOnOperatingScreen();
    // Bind TNR to [A] and enable Menu 16-15 = ATAS (2).
    this.tap("F");
    this.longHold("A");
    assert.equal(this.cat("EX16152;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014200000;", { waitMs: 120 }), "");
    this.sim.setAtas({ attached: true, posUm: 350000, minSwr10: 12, coastMs: 45 });
    this.advance(100);

    // Launch MODS -> PARK!
    this.#launchParkFromMods();
    assert.equal(this.#u8(AP_STATE), 1, "expected AP_ST_PARKING");
    assert.equal(this.#u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x31, 0x21, "ATAS busy+motor, ZERO TX bit 4");
    assert.equal(this.sim.status().atasMotorDir, 2, "ATAS motor must retract DOWN (2)");

    // Step across retract: verify ZERO RF TX and whip retracts all the way to 0!
    for (let s = 0; s < 15; s++) {
      this.sim.stepMs(200);
      assert.equal(this.#u8(MAIN_TX_SEQ_STATE), 0, "park must never key TX");
      assert.equal(this.#u8(MAIN_WAIT_DISPLAY_FLAGS) & 0x80, 0, "TX flag must stay 0");
      assert.equal(this.#u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x10, 0, "ATAS TX bit 4 must stay 0");
    }
    assert.ok(this.sim.status().atasPosUm < 350000, "virtual ATAS whip should retract");

    // Step remaining time to let physical whip reach 0 um and 60 s timer complete
    // (3.0 s already elapsed + 11 * 5.0 s = 58.0 s, then 2.5 s -> 60.5 s, inside PARKED toast).
    for (let s = 0; s < 11; s++) {
      this.sim.stepMs(5000);
      assert.equal(this.#u8(MAIN_TX_SEQ_STATE), 0, "park must never key TX");
      assert.equal(this.#u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x10, 0, "ATAS TX bit 4 must stay 0");
    }
    this.sim.stepMs(2500);
    assert.equal(this.#u8(MAIN_TX_SEQ_STATE), 0, "park must never key TX");
    assert.equal(this.#u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x10, 0, "ATAS TX bit 4 must stay 0");
    assert.equal(this.sim.status().atasPosUm, 0, "ATAS should be fully retracted at bottom");
    assert.equal(this.sim.status().atasMotorDir, 0, "motor must be stopped after 100 ms brake");
    assert.equal(this.#u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x31, 0, "ATAS busy & motor bits cleared");
    assert.equal(this.#u8(AP_STATE), 3, "expected PARKED toast");
    assert.equal(this.#u8(AP_TOAST), 1, "expected AP_TOAST_PARKED");
    assert.equal(this.#u32(MAIN_ATAS_LAST_FREQ), 60_000_000, "persisted 60 MHz bottom anchor");
    assert.equal(this.#u8(MAIN_ATAS_PERSISTED_FLAGS) & 0xc0, 0x40, "bit6=1 known, bit7=0 UP");

    // Now press TNR ([A]) on 20 m: stock sequencer must SKIP 60 s blind retract
    // (never entering state 1) and extend directly UP (+1) in state 4!
    this.advance(2500); // let PARKED toast clear
    this.tap("A", { settleMs: 60 });
    let sawExtend = false;
    let sawState1Homing = false;
    for (let t = 0; t < 4000; t += 50) {
      this.sim.stepMs(50);
      const seq = this.#u8(MAIN_ATAS_SEQ_STATE);
      if (seq === 1) sawState1Homing = true;
      if (seq === 4 && this.sim.status().atasMotorDir === 1) {
        sawExtend = true;
        break;
      }
    }
    assert.equal(sawState1Homing, false, "post-park TNR must skip 60 s State 1 homing");
    assert.equal(sawExtend, true, "post-park TNR must extend directly UP (+1)");
  }

  test_instant_abort_on_key_ptt_and_overcurrent(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX16152;", { waitMs: 120 }), "");
    this.sim.setAtas({ attached: true, posUm: 350000, minSwr10: 12, coastMs: 45 });
    this.advance(100);

    // 1. Front-panel key abort (CLAR) stops immediately and clears bit 6.
    this.#launchParkFromMods();
    assert.equal(this.#u8(AP_STATE), 1);
    this.advance(100);
    this.tap("CLAR", { settleMs: 40 });
    assert.ok(this.#u8(AP_STATE) === 2 || this.#u8(AP_STATE) === 3, "CLAR must abort park");
    this.advance(200);
    assert.equal(this.#u8(AP_STATE), 3);
    assert.equal(this.#u8(AP_TOAST), 2); // PARK ABORT
    assert.equal(this.sim.status().atasMotorDir, 0);
    assert.equal(this.#u8(MAIN_ATAS_PERSISTED_FLAGS) & 0x40, 0);

    // 2. Overcurrent fault aborts cleanly into PARK FAULT.
    this.advance(2200);
    this.#launchParkFromMods();
    assert.equal(this.#u8(AP_STATE), 1);
    this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 12, coastMs: 45, overcurrent: true });
    this.advance(250);
    assert.equal(this.#u8(AP_STATE), 3);
    assert.equal(this.#u8(AP_TOAST), 3); // PARK FAULT
    assert.equal(this.sim.status().atasMotorDir, 0);
    assert.equal(this.#u8(MAIN_ATAS_ACTIVE_FLAGS) & 0x31, 0);
    assert.equal(this.#u8(MAIN_ATAS_PERSISTED_FLAGS) & 0x40, 0);

    // 3. Hardware MIC PTT press (io_port2 bit 4 low) aborts immediately.
    this.sim.setAtas({ attached: true, posUm: 350000, minSwr10: 12, coastMs: 45, overcurrent: false });
    this.advance(2200);
    this.#launchParkFromMods();
    assert.equal(this.#u8(AP_STATE), 1);
    this.ptt(true, { settleMs: 40 });
    this.ptt(false, { settleMs: 200 });
    assert.equal(this.#u8(AP_STATE), 3);
    assert.equal(this.#u8(AP_TOAST), 2); // PARK ABORT
    assert.equal(this.sim.status().atasMotorDir, 0);
  }

  testDocScreenshotAtasPark(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX16152;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014200000;", { waitMs: 120 }), "");
    this.sim.setAtas({ attached: true, posUm: 350000, minSwr10: 12, coastMs: 45 });
    this.setMeters({ smeter: 13 });
    this.advance(120);

    // Frame 1: MODS grid with PARK highlighted.
    this.highlightMod("PARK ");
    const frameMods = Uint8Array.from(this.lcd());

    // Frame 2: Live RF-free DC retract countdown ("PARK  60s ").
    this.tap("MULTI", { settleMs: 160 });
    assert.equal(this.#u8(AP_STATE), 1);
    const frameParking = Uint8Array.from(this.lcd());

    // Frame 3: Clean completion ("  PARKED  ").
    this.pokeMainRam(AP_TIMER, new Uint8Array([0x00, 0x02]));
    this.advance(250);
    assert.equal(this.#u8(AP_STATE), 3);
    assert.equal(this.#u8(AP_TOAST), 1);
    const frameParked = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("atas-park", [
      { fb: frameMods, label: "1. MODS -> PARK" },
      { fb: frameParking, label: "2. RF-free DC retract" },
      { fb: frameParked, label: "3. Parked (60 MHz anchor)" },
    ]);
  }
}

export class AtasParkCoexistenceTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "display-bus",
    "menu-bus",
    "softkey-pages",
    "atas-tune",
    "cat-atas-tune",
    "atas-park",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  test_softkey_binding_and_coexistence_with_atas_tune_and_cat_ac(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX16152;", { waitMs: 120 }), "");
    this.sim.setAtas({ attached: true, posUm: 300000, minSwr10: 12, coastMs: 45 });

    // Bind MODS -> PARK to plain soft key [C] by holding [C] while highlighted on MODS!
    this.highlightMod("PARK ");
    this.longHold("C", { holdMs: 1100, settleMs: 150 });
    this.longHold("F", { holdMs: 1100, settleMs: 150 });
    this.assertOnOperatingScreen();

    // Tap [C] -> starts RF-free park directly; CAT AC; sees busy (AC002;), AC000; aborts cleanly!
    this.tap("C", { settleMs: 80 });
    assert.equal(this.#u8(AP_STATE), 1, "bound [C] shortcut must start park");
    assert.equal(this.sim.status().atasMotorDir, 2);
    assert.equal(this.cat("AC;", { waitMs: 120 }), "AC002;");
    assert.equal(this.cat("AC000;", { waitMs: 120 }), "");
    this.advance(250);
    assert.equal(this.#u8(AP_STATE), 3, "CAT AC000; must cleanly abort park");
    assert.equal(this.sim.status().atasMotorDir, 0);
  }
}

export class AtasParkEcoDimTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "display-bus",
    "menu-bus",
    "eco-dim",
    "atas-park",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  test_first_key_aborts_even_when_eco_dim_stage2_dark(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX16152;", { waitMs: 120 }), ""); // ATAS
    assert.equal(this.cat("EX19041;", { waitMs: 120 }), ""); // ECO DIM = 15 SEC
    this.sim.setAtas({ attached: true, posUm: 350000, minSwr10: 12, coastMs: 45 });

    // Start park via MODS -> PARK.
    this.highlightMod("PARK ");
    this.tap("MULTI", { settleMs: 120 });
    assert.equal(this.#u8(AP_STATE), 1);
    assert.equal(this.sim.status().atasMotorDir, 2);

    // Advance 32 s with no input so eco-dim enters Stage 2 Dark (eco_stage @ 0xff905c == 2)
    // while park is still retracting.
    for (let i = 0; i < 8; i++) {
      this.sim.stepMs(4000);
    }
    assert.equal(this.#u8(0xff905c), 2, "expected eco-dim Stage 2 Dark after >30 s idle");
    assert.equal(this.#u8(AP_STATE), 1, "park should still be retracting at 32 s");

    // A SINGLE front-panel key press must abort park immediately even though eco-dim
    // Stage 2 consumes the key press before key-bus modal_key_ext runs!
    this.tap("CLAR", { settleMs: 50 });
    assert.ok(this.#u8(AP_STATE) === 2 || this.#u8(AP_STATE) === 3, "first key press in eco-dim Stage 2 must abort park");
    this.advance(200);
    assert.equal(this.#u8(AP_STATE), 3);
    assert.equal(this.#u8(AP_TOAST), 2); // PARK ABORT
    assert.equal(this.sim.status().atasMotorDir, 0);
    assert.equal(this.#u8(0xff905c), 0, "eco-dim should also have woken to Active");
  }
}
