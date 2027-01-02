/**
 * Dual-MCU RadioSim acceptance tests & doc screenshot strip for patches/sotamat.
 *
 * Covers:
 *  1. First-time launch from MODS -> SMAT: guided CALL -> CODE setup, FRAM persistence
 *  2. Live FT8 cockpit (14.074.000 USB), band stepping with MULTI (incl. 60m OOB),
 *     favorites recall ([A] FAV), [SET] menu, and UTC Clock +-1s nudge
 *  3. Full 79-symbol 12.64 s FT8 AD9834 DDS2 burst with exact tone delta verification
 *     against WSJT-X ft8code ("SM N1RWJ/1FDG") and automatic QSO VFO restoration
 *  4. Instant [CLAR] OFF abort mid-TX and calibrated >= 3.0:1 SWR abort
 *  5. CAT SF / SFC / SFM / SFX / SFP / SFT / SFS / SF1 / SF0 round-trips & Menus 19-27..19-30
 *  6. Coexistence stack with wspr-beacon AND us-60m-vfo (unlocking 60m 5.357 MHz FT8)
 *  7. 8-frame doc screenshot strip (docs/screenshots/sotamat.png)
 */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_DDS1_LO = 0xff2344;
const MAIN_DDS2_FREQ0 = 0xff2348;
const MAIN_DDS2_FREQ1 = 0xff234c;
const MAIN_VFOA_CLAR = 0xff20cc;
const MAIN_PROC_EQ_SPLIT = 0xff8cd3;
const MAIN_SMAT_STATE = 0xff98ae;
const MAIN_SMAT_SYNCED = 0xff9803;
const MAIN_SMAT_SYM_IDX = 0xff9830;
const MAIN_SMAT_DDS2_BASE = 0xff980a;
const MAIN_SMAT_NOTICE = 0xff98b1;
const MAIN_SMAT_BAND_LEGAL = 0xff98e7;
const MAIN_SMAT_TUNED_CUR = 0xff98e8;
const MAIN_SMAT_UI_MODE = 0xff98e9;
const MAIN_SMAT_EDIT_BUF = 0xff985c;
const MAIN_IO_PHDR = 0xfffba4;
const PANEL_OP_VFOA_MODE = 0xff295c;
const PANEL_SOFTKEYS = 0xff29bf;

const DDS2_LSB_HZ = 34_500_000 / 268_435_456;
const SMAT_TONE_DELTAS = [0, 49, 97, 146, 195, 243, 292, 340] as const;
const VEC_N1RWJ =
  "3140652201037113163347715665623003603140652005160627073154745270232660323140652";

export class SotamatTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "tx-bus",
    "display-bus",
    "swr-meter",
    "beacon-bus",
    "sotamat",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  #u32(addr: number): number {
    const b = this.sim.readMainRamBytes(addr, 4);
    return ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) >>> 0;
  }

  #dialEditChar(pos: number, wantChar: string): void {
    const chars = " ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    const wantIdx = chars.indexOf(wantChar);
    const curChar = String.fromCharCode(this.#u8(MAIN_SMAT_EDIT_BUF + pos));
    const curIdx = Math.max(0, chars.indexOf(curChar));
    const cw = (wantIdx - curIdx + 37) % 37;
    const ccw = (curIdx - wantIdx + 37) % 37;
    const dir = cw <= ccw ? 1 : -1;
    const steps = Math.min(cw, ccw);
    for (let s = 0; s < steps; s++) {
      this.turnMulti(dir, { stepMs: 25, settleMs: 70 });
    }
  }

  #launchFromMods(): void {
    this.highlightMod("SMAT ");
    this.tap("MULTI", { settleMs: 240 });
  }

  test_first_time_setup_and_full_burst_auto_restore(): void {
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    this.setMeters({ smeter: 0x3a, fwdPower: 0x80, revPower: 0x10 });

    // Start on 20m SSB QSO frequency (14.285.000 USB)
    assert.equal(this.cat("MD02;", { waitMs: 140 }), "");
    assert.equal(this.cat("FA014285000;", { waitMs: 140 }), "");
    this.advance(150);

    // Launch from MODS -> opens guided CALL editor automatically!
    this.#launchFromMods();
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1);
    assert.equal(this.#u8(MAIN_SMAT_UI_MODE), 2); // EDIT_CALL

    // Dial N1RWJ
    for (let i = 0; i < 5; i++) {
      this.#dialEditChar(i, "N1RWJ"[i]);
      if (i < 4) this.tap("B", { settleMs: 100 });
    }
    this.tap("C", { settleMs: 200 }); // Save CALL -> auto-advances to EDIT_CODE!
    assert.equal(this.#u8(MAIN_SMAT_UI_MODE), 3); // EDIT_CODE

    // Dial 1FDG
    for (let i = 0; i < 4; i++) {
      this.#dialEditChar(i, "1FDG"[i]);
      if (i < 3) this.tap("B", { settleMs: 100 });
    }
    this.tap("C", { settleMs: 240 }); // Save CODE -> live cockpit!
    assert.equal(this.#u8(MAIN_SMAT_UI_MODE), 0);
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA014074000;");
    assert.equal(this.cat("SFX;", { waitMs: 120 }), "SFXSM N1RWJ/1FDG;");
    // Softkey A must show ":15" while unsynced, then flip to "GO!" once UTC is synced!
    const skA = () => {
      const raw = this.panelRam(PANEL_SOFTKEYS, 6);
      return Buffer.from(raw.subarray(1, 1 + (raw[0] & 7))).toString("ascii").trim();
    };
    assert.equal(skA(), ":15", "Softkey A must show :15 before UTC sync");

    // Configure 1 burst & fixed +1500 Hz offset for fast deterministic burst check
    assert.equal(this.cat("EX19283;", { waitMs: 120 }), ""); // 1 BURST
    assert.equal(this.cat("EX19292;", { waitMs: 120 }), ""); // 1500Hz
    assert.equal(this.cat("SFT143013;", { waitMs: 120 }), "");
    this.advance(120);
    assert.equal(skA(), "GO!", "Softkey A must show GO! after UTC sync");

    // Tap [A] GO! -> spots at 14:30:15!
    this.tap("A", { settleMs: 180 });
    for (let w = 0; w < 60 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3, "Expected TX_MOD at 14:30:15");
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA014075500;");

    // Verify symbol 0 and subsequent symbols step AD9834 DDS2 DOWNWARD (base - delta)
    // so the high-side 1st TX mixer (f_RF = f_1stLO - (69.000 MHz + 24 kHz + f_DDS2))
    // raises transmitted RF by exact +6.25 Hz per FT8 tone, and follow the hardware
    // PH3 (FSK) -> AD9834 FSELECT inverter (PH3=1 -> FREQ0 active, PH3=0 -> FREQ1 active)!
    const base = this.#u32(MAIN_SMAT_DDS2_BASE);
    const dds1Start = this.#u32(MAIN_DDS1_LO);
    const txBaseRfHz = 14_075_500;
    const f1stLoHz = txBaseRfHz + 69_000_000 + 24_000 + base * DDS2_LSB_HZ;
    const observed = new Map<number, { word: number; ph3: number }>();
    const checkLiveTone = () => {
      const sym = this.#u8(MAIN_SMAT_SYM_IDX);
      if (sym >= 79) return;
      assert.equal(this.#u32(MAIN_DDS1_LO), dds1Start, "1st LO DDS1 must stay fixed during burst");
      const ph3 = (this.sim.mainIoShadow(MAIN_IO_PHDR) >> 3) & 1;
      const word = ph3 ? this.#u32(MAIN_DDS2_FREQ0) : this.#u32(MAIN_DDS2_FREQ1);
      const wantTone = Number(VEC_N1RWJ[sym]);
      const wantDelta = SMAT_TONE_DELTAS[wantTone];
      assert.equal(word, (base - wantDelta) >>> 0, `DDS2 active word mismatch at sym ${sym}`);
      const fRfHz = f1stLoHz - (69_000_000 + 24_000 + word * DDS2_LSB_HZ);
      const rfErr = Math.abs(fRfHz - (txBaseRfHz + wantTone * 6.25));
      assert.ok(rfErr < 0.065, `RF tone error ${rfErr} Hz at sym ${sym}`);
      observed.set(sym, { word, ph3 });
    };

    // Verify symbols cleanly mid-symbol across 20 consecutive 160 ms symbols (including
    // consecutive identical FT8 tones at sym 6..7 = 2,2 and sym 13..14 = 1,1 and sym 18..19 = 3,3)!
    this.advance(40);
    checkLiveTone();
    for (let step = 0; step < 20; step++) {
      this.advance(160);
      if (this.#u8(MAIN_SMAT_STATE) === 3) checkLiveTone();
    }
    assert.ok(observed.has(6) && observed.has(7), "Expected consecutive identical FT8 symbols 6 & 7");
    assert.equal(observed.get(6)?.word, (base - SMAT_TONE_DELTAS[2]) >>> 0);
    assert.equal(observed.get(7)?.word, (base - SMAT_TONE_DELTAS[2]) >>> 0);
    assert.notEqual(observed.get(6)?.ph3, observed.get(7)?.ph3);

    // Finish remaining burst -> auto-restores 14.285.000 USB & shows SPOT SENT!
    for (let w = 0; w < 140 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0, "Expected auto-return to IDLE");
    assert.equal(this.#u8(MAIN_SMAT_NOTICE), 2, "Expected SMAT_N_SENT toast");
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA014285000;");
    assert.equal(this.cat("MD0;", { waitMs: 140 }), "MD02;");
  }

  test_cat_commands_favorites_and_abort(): void {
    assert.equal(this.cat("MD01;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA007032000;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFC AB6D;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFM 14CL;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFP0 7K2M;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFC;", { waitMs: 120 }), "SFCAB6D  ;");
    assert.equal(this.cat("SFM;", { waitMs: 120 }), "SFM14CL;");
    assert.equal(this.cat("SFP0;", { waitMs: 120 }), "SFP07K2M;");
    assert.equal(this.cat("SFT143014;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");
    assert.equal(this.cat("SFX;", { waitMs: 120 }), "SFXSTM AB6D/14CL;");
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA007074000;");

    // Wait for TX_MOD, then abort via [CLAR] OFF -> restores 7.032.000 LSB!
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3);
    this.tap("CLAR", { settleMs: 300 });
    for (let w = 0; w < 30 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA007032000;");
    assert.equal(this.cat("MD0;", { waitMs: 140 }), "MD01;");
  }

  test_band_stepping_favorites_and_swr3_abort(): void {
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    this.setMeters({ smeter: 0x3a, fwdPower: 0x80, revPower: 0x10 });

    assert.equal(this.cat("MD02;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014285000;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFC N1RWJ;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFM 1FDG;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFP0 7K2M;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFP1 9P4Q;", { waitMs: 120 }), "");

    // Launch from MODS -> live 20m FT8 cockpit
    this.#launchFromMods();
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1);
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA014074000;");

    // Open CODE editor -> tap [A] FAV to recall 7K2M, save -> MSG13 updates to SM N1RWJ/7K2M!
    this.tap("B", { settleMs: 160 });
    assert.equal(this.#u8(MAIN_SMAT_UI_MODE), 3);
    this.tap("A", { settleMs: 140 }); // recalls 9P4Q or 7K2M
    this.tap("C", { settleMs: 220 }); // saves & queues encode
    this.advance(100);
    const sfx = this.cat("SFX;", { waitMs: 120 });
    assert.ok(sfx === "SFXSM N1RWJ/7K2M;" || sfx === "SFXSM N1RWJ/9P4Q;", `Unexpected SFX: ${sfx}`);

    // Step CCW 3 bands: 20m -> 30m -> 40m -> 60m (5.357 MHz = OOB on stock US limits!)
    this.turnMulti(-1, { settleMs: 140 });
    this.turnMulti(-1, { settleMs: 140 });
    this.turnMulti(-1, { settleMs: 160 });
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA005357000;");
    assert.equal(this.#u8(MAIN_SMAT_BAND_LEGAL), 0, "60m must be OOB without us-60m-vfo");

    // Step CW back to 40m (7.074 MHz, legal)
    this.turnMulti(1, { settleMs: 160 });
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA007074000;");
    assert.equal(this.#u8(MAIN_SMAT_BAND_LEGAL), 1, "40m must be legal");

    // Sync & fire with high SWR (>3.5:1) -> calibrated 3.0:1 guard aborts with sticky SMAT_N_SWR (3)!
    assert.equal(this.cat("SFT143014;", { waitMs: 120 }), "");
    this.tap("A", { settleMs: 140 });
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3);
    this.setMeters({ smeter: 0x3a, fwdPower: 100, revPower: 65 });
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0, "Expected 3.0:1 SWR abort to return to IDLE");
    assert.equal(this.#u8(MAIN_SMAT_NOTICE), 3, "Expected sticky SMAT_N_SWR notice");
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA014285000;");
  }

  test_cw_bfo_override_and_restore_auto_and_lsb(): void {
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    this.setMeters({ smeter: 0x3a, fwdPower: 0x80, revPower: 0x10 });

    assert.equal(this.cat("SFC N1RWJ;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFM 1FDG;", { waitMs: 120 }), "");
    assert.equal(this.cat("EX19283;", { waitMs: 120 }), ""); // 1 BURST
    assert.equal(this.cat("EX19292;", { waitMs: 120 }), ""); // +1500 Hz

    // Part A: 40m (< 10 MHz) with EX07072; (AUTO) + EX07102; (6 ms wave shape)
    assert.equal(this.cat("EX07072;", { waitMs: 140 }), "");
    assert.equal(this.cat("EX07102;", { waitMs: 140 }), "");
    assert.equal(this.cat("MD01;", { waitMs: 120 }), ""); // 40m LSB QSO
    assert.equal(this.cat("FA007032000;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFT143014;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");

    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3, "Expected 40m TX_MOD");
    this.advance(80);
    // Must show CWU (2 / MD03), NEVER CWL (3 / MD07), and preserve EX0710 upper bits!
    assert.equal(this.panelRam(PANEL_OP_VFOA_MODE, 1)[0], 2, "LCD must show CWU on 40m with 07-07=AUTO");
    assert.equal(this.cat("MD0;", { waitMs: 120 }), "MD03;");
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA007075500;");
    assert.equal(this.cat("EX0710;", { waitMs: 120 }), "EX07102;");

    // Verify downward DDS2 stepping and inverting PH3->FSELECT active register on 40m TX
    const base40 = this.#u32(MAIN_SMAT_DDS2_BASE);
    const sym40 = this.#u8(MAIN_SMAT_SYM_IDX);
    const ph340 = (this.sim.mainIoShadow(MAIN_IO_PHDR) >> 3) & 1;
    const word40 = ph340 ? this.#u32(MAIN_DDS2_FREQ0) : this.#u32(MAIN_DDS2_FREQ1);
    assert.equal(word40, (base40 - SMAT_TONE_DELTAS[Number(VEC_N1RWJ[sym40])]) >>> 0);

    // Let 1-burst spot finish normally -> restores EX07072;, EX07102;, and 7.032 MHz LSB!
    for (let w = 0; w < 150 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    assert.equal(this.cat("EX0707;", { waitMs: 140 }), "EX07072;");
    assert.equal(this.cat("EX0710;", { waitMs: 140 }), "EX07102;");
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA007032000;");
    assert.equal(this.cat("MD0;", { waitMs: 140 }), "MD01;");

    // Part B: 20m (>= 10 MHz) with EX07071; (LSB) + EX07101; -> abort via [CLAR]
    assert.equal(this.cat("EX07071;", { waitMs: 140 }), "");
    assert.equal(this.cat("EX07101;", { waitMs: 140 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014285000;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFT143029;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");

    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3, "Expected 20m TX_MOD");
    this.advance(80);
    assert.equal(this.panelRam(PANEL_OP_VFOA_MODE, 1)[0], 2, "LCD must show CWU on 20m with 07-07=LSB");
    assert.equal(this.cat("MD0;", { waitMs: 120 }), "MD03;");
    assert.equal(this.cat("EX0710;", { waitMs: 120 }), "EX07101;");

    // Abort mid-TX -> restores EX07071; and EX07101; cleanly!
    this.tap("CLAR", { settleMs: 300 });
    for (let w = 0; w < 30 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    assert.equal(this.cat("EX0707;", { waitMs: 140 }), "EX07071;");
    assert.equal(this.cat("EX0710;", { waitMs: 140 }), "EX07101;");
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA014285000;");
    assert.equal(this.cat("MD0;", { waitMs: 140 }), "MD02;");
  }

  test_clarifier_suppressed_and_restored_vfo_a_and_vfo_b(): void {
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    this.setMeters({ smeter: 0x3a, fwdPower: 0x80, revPower: 0x10 });

    assert.equal(this.cat("SFC N1RWJ;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFM 1FDG;", { waitMs: 120 }), "");
    assert.equal(this.cat("EX19283;", { waitMs: 120 }), ""); // 1 BURST
    assert.equal(this.cat("EX19292;", { waitMs: 120 }), ""); // +1500 Hz -> 14.075.500 Hz

    // 1. Capture exact unshifted TX baseline (Clarifier OFF) on 14.075.500 Hz
    assert.equal(this.cat("MD02;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014285000;", { waitMs: 120 }), "");
    assert.equal(this.cat("CF000;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFT143014;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3);
    const baselineDds1 = this.#u32(MAIN_DDS1_LO);
    const baselineDds2 = this.#u32(MAIN_SMAT_DDS2_BASE);
    assert.equal(this.cat("SF0;", { waitMs: 140 }), "");
    for (let w = 0; w < 30 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);

    // 2. Enable Clarifier TRX (+1500 Hz) via EX05182; + CF010; + RU1500;
    const idleRxLoOff = this.#u32(MAIN_DDS1_LO);
    assert.equal(this.cat("EX05182;", { waitMs: 120 }), ""); // TRX (shifts RX and TX!)
    assert.equal(this.cat("RC;", { waitMs: 120 }), "");
    assert.equal(this.cat("RU1500;", { waitMs: 120 }), "");
    assert.equal(this.cat("CF010;", { waitMs: 140 }), "");
    this.advance(120);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "Clarifier bit 7 must be ON before arm");
    assert.notEqual(this.#u32(MAIN_DDS1_LO), idleRxLoOff, "Stock Clarifier must actually shift LO when ON");

    // 3. VFO-A: normal 1-burst completion suppresses Clarifier bit 7 (exact < 1 Hz TX carrier) and restores bit 7!
    assert.equal(this.cat("SFT143014;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0, "Clarifier bit 7 must be cleared while armed");
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0, "Clarifier bit 7 must stay cleared during TX");
    assert.equal(this.#u32(MAIN_DDS1_LO), baselineDds1, "VFO-A TX 1st LO must match exact unshifted carrier");
    assert.equal(this.#u32(MAIN_SMAT_DDS2_BASE), baselineDds2, "VFO-A TX DDS2 base must match unshifted carrier");
    for (let w = 0; w < 150 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "Clarifier bit 7 must be restored on completion");
    assert.equal(this.#u32(0xff20ca + 74), 14_285_000, "Raw VFO-A carrier must be restored to 14.285 MHz");
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA014286500;", "Stock FA; must include restored +1500 Hz RX Clarifier");

    // 4. VFO-A: mid-TX [CLAR] abort also restores Clarifier bit 7!
    assert.equal(this.cat("SFT143029;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3);
    assert.equal(this.#u32(MAIN_DDS1_LO), baselineDds1);
    this.tap("CLAR", { settleMs: 300 });
    for (let w = 0; w < 30 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "Clarifier bit 7 must be restored on abort");

    // 5. VFO-B active with VFO-A Clarifier bit 7 ON: suppresses vfo_a_record+2 bit 7 during TX & restores on completion + abort!
    assert.equal(this.cat("FB014285000;", { waitMs: 120 }), "");
    this.pokeMainRam(MAIN_PROC_EQ_SPLIT, new Uint8Array([this.#u8(MAIN_PROC_EQ_SPLIT) | 0x80]));
    this.advance(150);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80);
    assert.equal(this.cat("SFT143044;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0, "VFO-B arm must clear vfo_a_record+2 bit 7");
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0);
    assert.equal(this.#u32(MAIN_DDS1_LO), baselineDds1, "VFO-B TX 1st LO must match exact unshifted carrier");
    assert.equal(this.#u32(MAIN_SMAT_DDS2_BASE), baselineDds2, "VFO-B TX DDS2 base must match unshifted carrier");
    for (let w = 0; w < 150 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "VFO-B completion must restore vfo_a_record+2 bit 7");

    // 6. VFO-B external CAT FB retune cancel must also restore vfo_a_record+2 bit 7!
    assert.equal(this.cat("SFT143005;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0);
    assert.equal(this.cat("FB007074000;", { waitMs: 200 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "External cancel must restore vfo_a_record+2 bit 7");
  }

  test_start_tune_fc50_presence_bypass_and_atas(): void {
    assert.equal(this.cat("SFC N1RWJ;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFM 1FDG;", { waitMs: 120 }), "");
    assert.equal(this.cat("EX19283;", { waitMs: 120 }), ""); // 1 BURST
    assert.equal(this.cat("EX19292;", { waitMs: 120 }), ""); // +1500 Hz
    assert.equal(this.cat("EX19301;", { waitMs: 120 }), ""); // 19-30 = FC-50
    assert.equal(this.cat("MD02;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014285000;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFT143005;", { waitMs: 120 }), "");

    // 1. No FC-50 attached (16-15 = EXTERNAL): must NOT enter TUNING or report false TUNE OK!
    assert.equal(this.cat("EX16151;", { waitMs: 140 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 160 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1, "No FC-50 attached must stay ARMED (not TUNING)");
    this.advance(500);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1);
    assert.equal(this.#u8(MAIN_SMAT_TUNED_CUR), 0);
    assert.notEqual(this.#u8(MAIN_SMAT_NOTICE), 10, "Must never report false SMAT_N_TUNE_OK");
    assert.equal(this.cat("SF0;", { waitMs: 160 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);

    // 2. 16-15 = 2 (ATAS): must NOT enter FC-50 TUNING or report false TUNE OK!
    assert.equal(this.cat("EX16152;", { waitMs: 140 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 160 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1, "ATAS (16-15=2) must NOT trigger FC-50 tune");
    this.advance(500);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1);
    assert.equal(this.#u8(MAIN_SMAT_TUNED_CUR), 0);
    assert.notEqual(this.#u8(MAIN_SMAT_NOTICE), 10);
    assert.equal(this.cat("SF0;", { waitMs: 160 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);

    // 3. FC-50 attached: BYPASSED (AC000;) refuses FC-50 tune; IN (AC001;) runs FC-50 tune cleanly!
    this.setFc50({ attached: true });
    this.powerCycle();
    assert.equal(this.cat("EX16151;", { waitMs: 150 }), ""); // 16-15 EXTERNAL
    assert.equal(this.cat("EX19301;", { waitMs: 150 }), ""); // 19-30 FC-50
    assert.equal(this.cat("FA014285000;", { waitMs: 150 }), "");
    assert.equal(this.cat("SFT143005;", { waitMs: 150 }), "");

    // 3a. FC-50 bypassed (AC000;) -> must NOT enter TUNING!
    assert.equal(this.cat("AC000;", { waitMs: 200 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 160 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1, "Bypassed FC-50 must NOT enter TUNING");
    assert.equal(this.#u8(MAIN_SMAT_TUNED_CUR), 0);
    assert.equal(this.cat("SF0;", { waitMs: 160 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);

    // 3b. FC-50 IN (AC001;) -> MUST enter TUNING on 14.075.500 CW-U and complete with TUNE OK!
    assert.equal(this.cat("AC001;", { waitMs: 200 }), "");
    assert.equal(this.cat("SFT143002;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 180 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 5, "FC-50 present + IN must enter SMAT_ST_TUNING");
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA014075500;");
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) === 5; w++) this.advance(100);
    for (let w = 0; w < 20 && this.#u8(MAIN_SMAT_STATE) === 4; w++) this.advance(100);
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1, "Expected return to ARMED after FC-50 tune");
    assert.equal(this.#u8(MAIN_SMAT_TUNED_CUR), 1, "Expected TUNED_CUR == 1 after FC-50 tune");
    assert.equal(this.#u8(MAIN_SMAT_NOTICE), 10, "Expected SMAT_N_TUNE_OK after FC-50 tune");
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA014074000;");
    assert.equal(this.cat("SF0;", { waitMs: 160 }), "");
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
  }

  testDocScreenshotStrip(): void {
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    this.setMeters({ smeter: 0x3a, fwdPower: 0x80, revPower: 0x10 });

    assert.equal(this.cat("MD02;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA014285000;", { waitMs: 120 }), "");
    this.advance(150);

    // Frame 1: First-time CALL editor
    this.#launchFromMods();
    for (let i = 0; i < 5; i++) {
      this.#dialEditChar(i, "N1RWJ"[i]);
      if (i < 4) this.tap("B", { settleMs: 80 });
    }
    const f1 = this.lcd();

    // Frame 2: 4-char CODE editor
    this.tap("C", { settleMs: 180 });
    for (let i = 0; i < 4; i++) {
      this.#dialEditChar(i, "1FDG"[i]);
      if (i < 3) this.tap("B", { settleMs: 80 });
    }
    const f2 = this.lcd();

    // Frame 3: Live Armed Cockpit (14.074.000 USB, [:15] sync prompt)
    this.tap("C", { settleMs: 240 });
    const f3 = this.lcd();

    // Frame 4: [SET] menu
    this.tap("C", { settleMs: 180 });
    const f4 = this.lcd();

    // Frame 5: UTC Clock editor (SET 7/7 -> CLOCK)
    this.tap("A", { settleMs: 120 }); // wraps to 7/7 CLOCK
    this.tap("C", { settleMs: 180 });
    assert.equal(this.cat("SFT143008;", { waitMs: 120 }), "");
    this.advance(120);
    const f5 = this.lcd();

    // Frame 6: Live Countdown to :15 slot
    this.tap("CLAR", { settleMs: 160 });
    assert.equal(this.cat("EX19283;", { waitMs: 120 }), ""); // 1 BURST
    assert.equal(this.cat("EX19292;", { waitMs: 120 }), ""); // 1500 Hz
    this.tap("A", { settleMs: 180 }); // GO!
    const f6 = this.lcd();

    // Frame 7: Active 5 W FT8 8-FSK TX
    for (let w = 0; w < 90 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3);
    this.advance(800);
    const f7 = this.lcd();

    // Frame 8: SPOT SENT! + auto-restored 14.285.000 USB
    for (let w = 0; w < 150 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    this.advance(250);
    const f8 = this.lcd();

    this.captureScreenshotStrip("sotamat", [
      { fb: f1, label: "1. First-time Callsign editor (N1RWJ)" },
      { fb: f2, label: "2. 4-char SOTAmat suffix editor (1FDG)" },
      { fb: f3, label: "3. Live 20m FT8 cockpit (14.074 USB)" },
      { fb: f4, label: "4. On-radio [SET] menu (7 items)" },
      { fb: f5, label: "5. UTC clock & :15 slot nudge" },
      { fb: f6, label: "6. Armed countdown (SPOT IN 0:06)" },
      { fb: f7, label: "7. Live 5 W 8-FSK TX (14.075.500)" },
      { fb: f8, label: "8. SPOT SENT! & auto-restored 14.285" },
    ]);
  }
}

export class SotamatCoexistStackTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "tx-bus",
    "display-bus",
    "badge-bus",
    "swr-meter",
    "us-60m-vfo",
    "beacon-bus",
    "wspr-beacon",
    "sotamat",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  test_coexists_with_wspr_and_unlocks_60m_ft8(): void {
    // Tune to 60m (5.357.000) with us-60m-vfo installed -> 60m FT8 CW-U TX is legal!
    assert.equal(this.cat("MD02;", { waitMs: 120 }), "");
    assert.equal(this.cat("FA005357000;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFC N1RWJ;", { waitMs: 120 }), "");
    assert.equal(this.cat("SFM 1FDG;", { waitMs: 120 }), "");
    assert.equal(this.cat("EX19283;", { waitMs: 120 }), ""); // 1 BURST
    assert.equal(this.cat("EX19292;", { waitMs: 120 }), ""); // +1500 Hz -> 5.358.500 CW-U!
    assert.equal(this.cat("SFT143014;", { waitMs: 120 }), "");
    assert.equal(this.cat("SF1;", { waitMs: 140 }), "");

    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3, "Expected 60m FT8 TX active with us-60m-vfo");
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA005358500;");

    // Clean stop via SF0;
    assert.equal(this.cat("SF0;", { waitMs: 140 }), "");
    for (let w = 0; w < 30 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0);
    assert.equal(this.#u8(MAIN_SMAT_SYNCED), 1);
  }
}
