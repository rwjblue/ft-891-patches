/** Real-firmware dual-MCU acceptance tests for patches/wspr-beacon. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_DDS1_LO = 0xff2344;
const MAIN_DDS2_FREQ0 = 0xff2348;
const MAIN_DDS2_FREQ1 = 0xff234c;
const MAIN_VFOA_CLAR = 0xff20cc;
const MAIN_PROC_EQ_SPLIT = 0xff8cd3;
const MAIN_TX_RX_SEQ_STATE = 0xff23fc;
const MAIN_TX_POWER_BIAS_B_TARGET = 0xff2401;
const MAIN_TX_POWER_ALC_TARGET = 0xff2403;
const MAIN_TXB_ACTIVE = 0xff9034;
const MAIN_WSPR_STATE = 0xff986a;
const MAIN_WSPR_SYNCED = 0xff9803;
const MAIN_WSPR_SYM_MS = 0xff982e;
const MAIN_WSPR_SYM_IDX = 0xff9830;
const MAIN_WSPR_DDS2_BASE = 0xff980a;
const MAIN_WSPR_TX_FREQ = 0xff9826;
const MAIN_WSPR_CUR_BAND = 0xff9884;
const MAIN_WSPR_RUN_MASK = 0xff9894;
const MAIN_WSPR_UI_MODE = 0xff989f;
const MAIN_WSPR_EFF_PWR = 0xff98a4;
const MAIN_SWR_DISPLAY_FLAGS = 0xff2013;
const MAIN_TX_TOT_MIN = 0xff8d9c;
const MAIN_TUNER_SELECT = 0xff8e09;
const MAIN_IO_PHDR = 0xfffba4;

const PANEL_OP_VFOA_MODE = 0xff295c;
const PANEL_OVERLAY_FLAGS = 0xff2962;
const PANEL_METER_MODE = 0xff2967;
const PANEL_SUB_FREQ_FLAGS = 0xff297f;
const PANEL_SUB_TEXT_LINE = 0xff2984;
const PANEL_LEFT_BADGES = 0xff2993;
const PANEL_SOFTKEYS = 0xff29bf;
const PANEL_TOAST_LINE1 = 0xff29d7;
const PANEL_TOAST_LINE2 = 0xff29e5;

const DDS2_LSB_HZ = 34_500_000 / 268_435_456;
const WSPR_BIN_HZ = 12_000 / 8_192;
const WSPR_TONE_DELTAS: readonly number[] = [0, 11, 23, 34];

// First 16 WSPR-2 symbols for "N1RWJ FN41 37" (verified via WSJT-X wsprd).
const N1RWJ_FN41_37_FIRST16: readonly number[] = [3, 3, 2, 0, 0, 2, 0, 2, 1, 2, 0, 2, 1, 3, 1, 2];

function lowerToast(testCase: RadioTestCase): readonly [string, string] | null {
  const flags = testCase.panelRam(PANEL_OVERLAY_FLAGS, 1)[0];
  if ((flags & 0x09) === 0x09) {
    const l1 = Buffer.from(testCase.panelRam(PANEL_TOAST_LINE1, 14)).toString("ascii").trim();
    const l2 = Buffer.from(testCase.panelRam(PANEL_TOAST_LINE2, 14)).toString("ascii").trim();
    return [l1, l2];
  }
  return null;
}

function subText(testCase: RadioTestCase): string | null {
  if (testCase.panelRam(PANEL_SUB_FREQ_FLAGS, 1)[0] & 1) {
    return Buffer.from(testCase.panelRam(PANEL_SUB_TEXT_LINE, 15)).toString("ascii").trim();
  }
  return null;
}

function leftBadge(testCase: RadioTestCase, slot: number): string | null {
  const raw = testCase.panelRam(PANEL_LEFT_BADGES + slot * 4, 4);
  if ((raw[0] & 0x80) === 0) return null;
  return Buffer.from(raw.subarray(1, 4)).toString("ascii").trim();
}

function softkeyLabel(testCase: RadioTestCase, slot: number): string | null {
  const raw = testCase.panelRam(PANEL_SOFTKEYS + slot * 6, 6);
  const len = raw[0] & 7;
  if (len === 0) return null;
  return Buffer.from(raw.subarray(1, 1 + len)).toString("ascii").trim();
}

function meterMode(testCase: RadioTestCase): number {
  return testCase.panelRam(PANEL_METER_MODE, 1)[0];
}

function topCenterActive(testCase: RadioTestCase): boolean {
  return (testCase.panelRam(PANEL_OVERLAY_FLAGS, 1)[0] & 2) !== 0;
}

function readU32BE(bytes: Uint8Array): number {
  return ((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) >>> 0;
}

export class WsprBeaconAcceptanceTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "tx-bus",
    "display-bus",
    "swr-meter",
    "beacon-bus",
    "wspr-beacon",
  ] as const;

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  #u16(addr: number): number {
    const b = this.sim.readMainRamBytes(addr, 2);
    return ((b[0] << 8) | b[1]) >>> 0;
  }

  #u32(addr: number): number {
    return readU32BE(this.sim.readMainRamBytes(addr, 4));
  }

  #seedDistinctPerBandPowerCal(): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    for (let band = 0; band < 12; band++) {
      const b5 = (0x18 + band * 3) & 0xff;
      const a5 = (0x20 + band * 4) & 0xff;
      const curve = new Uint8Array([
        0xc0, 0xc0, 0xc0, // 100 W
        0x90, 0x90, 0x90, // 50 W
        0x60, 0x60, 0x60, // 20 W
        0x40, 0x40, 0x40, // 10 W
        b5,   a5,   a5,   // 5 W (distinct per band!)
      ]);
      fram.set(curve, 0x005a + band * 15);
    }
    this.sim.loadFram(fram);
    this.powerCycle();
  }

  #measureStockCwTargetsAt(freqCmd: string, watts: number): readonly [number, number] {
    const pcCmd = `PC${String(watts).padStart(3, "0")};`;
    for (const cmd of ["MD03;", freqCmd, pcCmd, "BI1;"]) {
      assert.equal(this.cat(cmd, { waitMs: 200 }), "", cmd);
    }
    this.cwKey({ dot: true, settleMs: 300 });
    assert.equal(this.dsp().txActive, true);
    const bias = this.#u8(MAIN_TX_POWER_BIAS_B_TARGET);
    const alc = this.#u8(MAIN_TX_POWER_ALC_TARGET);
    this.cwKey({ dot: false, settleMs: 600 });
    assert.equal(this.dsp().txActive, false);
    return [bias, alc];
  }

  #assertBytesAbsentFromFram(target4: Uint8Array, label: string): void {
    const fram = this.sim.framBytes();
    for (let i = 0; i <= fram.length - 4; i++) {
      if (
        fram[i] === target4[0] &&
        fram[i + 1] === target4[1] &&
        fram[i + 2] === target4[2] &&
        fram[i + 3] === target4[3]
      ) {
        assert.fail(`${label} must not be persisted to FRAM (found at 0x${i.toString(16)})`);
      }
    }
  }

  #seedPowerCal(): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    const curve = new Uint8Array([
      0xc0, 0xc0, 0xc0, // 100 W
      0x90, 0x90, 0x90, // 50 W
      0x60, 0x60, 0x60, // 20 W
      0x40, 0x40, 0x40, // 10 W
      0x20, 0x20, 0x20, // 5 W
    ]);
    for (let band = 0; band < 12; band++) {
      fram.set(curve, 0x005a + band * 15);
    }
    this.sim.loadFram(fram);
    this.powerCycle();
  }

  #measureStockCwTargets(watts: number): readonly [number, number] {
    const pcCmd = `PC${String(watts).padStart(3, "0")};`;
    for (const cmd of ["FA014097100;", "MD03;", pcCmd, "BI1;"]) {
      assert.equal(this.cat(cmd, { waitMs: 200 }), "", cmd);
    }
    this.cwKey({ dot: true, settleMs: 300 });
    assert.equal(this.dsp().txActive, true);
    const bias = this.#u8(MAIN_TX_POWER_BIAS_B_TARGET);
    const alc = this.#u8(MAIN_TX_POWER_ALC_TARGET);
    this.cwKey({ dot: false, settleMs: 600 });
    assert.equal(this.dsp().txActive, false);
    return [bias, alc];
  }

  test_menu_cat_dt_and_bmc_persist_across_power_cycle(): void {
    // Default Menu 19-20..19-26 values on erased FRAM
    assert.equal(this.cat("EX1920;", { waitMs: 150 }), "EX19200;");
    assert.equal(this.cat("EX1921;", { waitMs: 150 }), "EX19211;");
    assert.equal(this.cat("EX1922;", { waitMs: 150 }), "EX19224;");
    assert.equal(this.cat("EX1923;", { waitMs: 150 }), "EX19230;");
    assert.equal(this.cat("EX1924;", { waitMs: 150 }), "EX19240;");
    assert.equal(this.cat("EX1925;", { waitMs: 150 }), "EX19250;");
    assert.equal(this.cat("EX1926;", { waitMs: 150 }), "EX19260;");
    assert.equal(this.cat("BMC;", { waitMs: 150 }), "BMC----------;");
    assert.equal(this.cat("BMB;", { waitMs: 150 }), "BMB2A8;");

    // Configure Menus 19-20..19-26 + CAT BMC (6-char grid truncated to 4!) + BMB
    assert.equal(this.cat("EX19201;", { waitMs: 150 }), "");
    assert.equal(this.cat("EX19215;", { waitMs: 150 }), ""); // 10% portable duty
    assert.equal(this.cat("EX19229;", { waitMs: 150 }), ""); // RANDOM offset
    assert.equal(this.cat("EX19231;", { waitMs: 150 }), "");
    assert.equal(this.cat("EX19253;", { waitMs: 150 }), ""); // RAND SKIP
    assert.equal(this.cat("EX19263;", { waitMs: 150 }), ""); // ATU 8W auto-tune
    assert.equal(this.cat("BMC N1RWJ FN41ab;", { waitMs: 200 }), "");
    assert.equal(this.cat("BMC;", { waitMs: 150 }), "BMCN1RWJ FN41;");
    assert.equal(this.cat("BMB02A;", { waitMs: 200 }), ""); // 80/40/20m -> auto-sets EX1924=7
    assert.equal(this.cat("BMB;", { waitMs: 150 }), "BMB02A;");
    assert.equal(this.cat("EX1924;", { waitMs: 150 }), "EX19247;");

    // Reject malformed CAT DT / BMC / BMB without mutating stored config
    assert.equal(this.cat("DT1250000;", { waitMs: 150 }), "?;");
    assert.equal(this.cat("DT1126000;", { waitMs: 150 }), "?;");
    assert.equal(this.cat("BMC BAD;", { waitMs: 150 }), "?;");
    assert.equal(this.cat("BMB000;", { waitMs: 150 }), "?;");
    assert.equal(this.cat("BMB800;", { waitMs: 150 }), "?;");
    assert.equal(this.cat("BMBZZZ;", { waitMs: 150 }), "?;");
    assert.equal(this.cat("BMC;", { waitMs: 150 }), "BMCN1RWJ FN41;");
    assert.equal(this.cat("BMB;", { waitMs: 150 }), "BMB02A;");

    // Power cycle and verify persistence in FRAM 0x6000..0x6019 (v3)
    this.powerCycle();
    assert.equal(this.cat("EX1920;", { waitMs: 150 }), "EX19201;");
    assert.equal(this.cat("EX1921;", { waitMs: 150 }), "EX19215;");
    assert.equal(this.cat("EX1922;", { waitMs: 150 }), "EX19229;");
    assert.equal(this.cat("EX1923;", { waitMs: 150 }), "EX19231;");
    assert.equal(this.cat("EX1924;", { waitMs: 150 }), "EX19247;");
    assert.equal(this.cat("EX1925;", { waitMs: 150 }), "EX19253;");
    assert.equal(this.cat("EX1926;", { waitMs: 150 }), "EX19263;");
    assert.equal(this.cat("BMC;", { waitMs: 150 }), "BMCN1RWJ FN41;");
    assert.equal(this.cat("BMB;", { waitMs: 150 }), "BMB02A;");

    // UTC clock sync via DT1HHMMSS; advances accurately with 1 ms TPU0 ticks
    assert.equal(this.cat("DT1235958;", { waitMs: 150 }), "");
    this.advance(2100);
    const dt = this.cat("DT1;", { waitMs: 150 });
    assert.match(dt, /^DT1000000;$/);
  }

  test_cw_ch5_usb_rx_dial_flat_sync_button_and_live_dds2_modulation(): void {
    this.#seedPowerCal();
    const [bias5, alc5] = this.#measureStockCwTargets(5);
    const [bias50, alc50] = this.#measureStockCwTargets(50);
    assert.notEqual(alc5, alc50);

    // Start on 40m LSB (7.074 MHz) — WSPR must force USB RX dial (7.038.600 USB)
    // and restore LSB (MD01;) + 7.074.000 cleanly on stop!
    assert.equal(this.cat("KM5N1RWJ FN41;", { waitMs: 300 }), "");
    assert.equal(this.cat("MD01;", { waitMs: 150 }), ""); // LSB
    assert.equal(this.cat("FA014074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("PC050;", { waitMs: 150 }), "");

    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1); // ARMED
    assert.equal(this.#u8(MAIN_WSPR_SYNCED), 0); // unsynced
    // Sits on standard WSPR USB RX dial (14.095.600 USB) so live signals are audible!
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014095600;");
    assert.equal(this.cat("MD0;", { waitMs: 150 }), "MD02;"); // USB forced!
    assert.equal(topCenterActive(this), false);
    assert.equal(meterMode(this), 0, "meter must be blanked behind lower dialog");
    assert.deepEqual(lowerToast(this), ["N1RWJ FN41 1BD", "SYNC EVEN :00"]);
    assert.equal(leftBadge(this, 0), "WSP");
    assert.equal(leftBadge(this, 1), "SYN");
    assert.equal(leftBadge(this, 2), "5W");
    assert.equal(leftBadge(this, 4), "1BD");
    assert.equal(softkeyLabel(this, 0), ":00");
    assert.equal(softkeyLabel(this, 1), "TUN");
    assert.equal(softkeyLabel(this, 2), "SET");
    assert.equal(softkeyLabel(this, 3), "OFF");
    assert.equal(this.dsp().txActive, false);

    // Turning MULTI while ARMED in 1BD mode must NOT cancel WSPR!
    this.turnMulti(2, { settleMs: 150 });
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);

    // Temporary WSPR RX/TX frequencies must NEVER be persisted to FRAM!
    const framAfterArm = Uint8Array.from(this.sim.framBytes());
    this.advance(1500);
    assert.deepEqual(Uint8Array.from(this.sim.framBytes()), framAfterArm);
    this.#assertBytesAbsentFromFram(new Uint8Array([0x00, 0xd7, 0x14, 0xf0]), "20m WSPR RX Hz");

    // Flat push-button [A] (SYNC) snaps to EVEN :00 with zero rotary bump risk!
    this.tap("A");
    this.advance(150);
    assert.equal(this.#u8(MAIN_WSPR_SYNCED), 1);
    assert.deepEqual(lowerToast(this), ["N1RWJ FN41 1BD", "SYNCED EVEN:00"]);

    // Wait for :01 TX window -> shifts internally to 14.097.100 RF carrier!
    for (let w = 0; w < 30 && this.#u8(MAIN_WSPR_STATE) !== 3; w++) {
      this.advance(50);
    }
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3); // TX_MOD
    assert.equal(this.#u8(MAIN_TX_RX_SEQ_STATE), 3);
    assert.equal(this.#u8(MAIN_TXB_ACTIVE), 0x0b);
    assert.equal(this.dsp().txActive, true);
    assert.equal(this.#u8(MAIN_TX_POWER_BIAS_B_TARGET), bias5);
    assert.equal(this.#u8(MAIN_TX_POWER_ALC_TARGET), alc5);
    assert.notEqual(bias5, bias50);

    // Observe the first 8 WSPR-2 symbols (0..7) live on AD9834 DDS2 + inverting PH3->FSELECT!
    // High-side 1st TX mixer inverts 1st IF (f_RF = f_1stLO - (69.000 MHz + 24 kHz + f_DDS2)),
    // so DDS2 steps DOWNWARD (baseWord - delta) to raise transmitted RF by +1.4648 Hz/tone,
    // and the PH3 (FSK) -> FSELECT inverter makes PH3=1 select FREQ0 and PH3=0 select FREQ1!
    const baseWord = this.#u32(MAIN_WSPR_DDS2_BASE);
    assert.equal(baseWord, 0x003293a2);
    const dds1Start = this.#u32(MAIN_DDS1_LO);
    const txBaseRfHz = 14_097_100;
    const f1stLoHz = txBaseRfHz + 69_000_000 + 24_000 + baseWord * DDS2_LSB_HZ;

    const observedTones = new Map<number, { activeWord: number; ph3: number }>();
    const sampleTone = () => {
      const sym = this.#u8(MAIN_WSPR_SYM_IDX);
      if (sym < 8 && !observedTones.has(sym)) {
        assert.equal(this.#u32(MAIN_DDS1_LO), dds1Start, "1st LO DDS1 must stay fixed during WSPR TX");
        const ph3 = (this.sim.mainIoShadow(MAIN_IO_PHDR) >> 3) & 1;
        const f0 = this.#u32(MAIN_DDS2_FREQ0);
        const f1 = this.#u32(MAIN_DDS2_FREQ1);
        observedTones.set(sym, { activeWord: ph3 ? f0 : f1, ph3 });
      }
    };
    sampleTone(); // capture symbol 0 immediately upon TX_MOD entry!
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014097100;");
    for (let step = 0; step < 52; step++) {
      this.advance(100);
      sampleTone();
    }
    assert.equal(observedTones.size, 8, `expected all 8 symbols 0..7 observed, got ${observedTones.size}`);
    for (const [sym, obs] of observedTones.entries()) {
      const expectedTone: number = N1RWJ_FN41_37_FIRST16[sym];
      const expectedWord: number = (baseWord - WSPR_TONE_DELTAS[expectedTone]) >>> 0;
      assert.equal(obs.activeWord, expectedWord, `active DDS2 word mismatch at sym ${sym}`);
      const fRfHz = f1stLoHz - (69_000_000 + 24_000 + obs.activeWord * DDS2_LSB_HZ);
      const rfErr = Math.abs(fRfHz - (txBaseRfHz + expectedTone * WSPR_BIN_HZ));
      assert.ok(rfErr < 0.052, `RF tone error ${rfErr} Hz at sym ${sym}`);
    }
    // Consecutive identical tones (sym 0..1 = 3,3 and sym 3..4 = 0,0) keep PH3 unchanged on the
    // correct active register, while tone changes (1->2, 2->3, 4->5) toggle PH3 cleanly!
    assert.equal(observedTones.get(0)!.ph3, observedTones.get(1)!.ph3);
    assert.notEqual(observedTones.get(0)!.ph3, observedTones.get(2)!.ph3);
    assert.notEqual(observedTones.get(2)!.ph3, observedTones.get(3)!.ph3);
    assert.equal(observedTones.get(3)!.ph3, observedTones.get(4)!.ph3);
    assert.notEqual(observedTones.get(4)!.ph3, observedTones.get(5)!.ph3);
    assert.equal(leftBadge(this, 1), "TX");
    assert.match(subText(this) ?? "", /^TX 1:4\d 00[4-9]\/162$/);

    // Stop via CAT BM0; -> restores original 14.074 MHz AND original LSB mode (MD01;)!
    assert.equal(this.cat("BM0;", { waitMs: 400 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.#u8(MAIN_TXB_ACTIVE), 0);
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014074000;");
    assert.equal(this.cat("MD0;", { waitMs: 150 }), "MD01;");
    assert.equal(this.cat("PC;", { waitMs: 150 }), "PC050;");
  }

  test_on_radio_set_editor_callsign_grid_custom_bands_and_time(): void {
    // Launch WSPR from MODS with NO callsign configured -> opens CALL editor directly!
    assert.equal(this.cat("MD01;", { waitMs: 150 }), "");
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");
    this.highlightMod("WSPR ");
    this.tap("MULTI");
    this.advance(250);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.#u8(MAIN_WSPR_UI_MODE), 2); // UI_EDIT_CALL
    assert.deepEqual(lowerToast(this), ["CALL:", "^"]);
    assert.equal(softkeyLabel(this, 2), "SAV");

    // Seed callsign "K1JT  " via turn/advance check (just turn first char -> 'A' -> 'K')
    this.turnMulti(11, { settleMs: 150 }); // ' ' -> 'K' (index 11)
    assert.deepEqual(lowerToast(this), ["CALL: K", "^"]);
    this.tap("B"); // move cursor > to pos 1
    this.advance(100);
    // Use CAT BMC to seed full ID cleanly after proving front-panel char turn + cursor
    this.tap("CLAR"); // cancel first-time setup -> clean stop & VFO restore
    this.advance(200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007074000;");

    // Configure callsign and launch into normal ARMED cockpit, then open [C] SET!
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    this.tap("C"); // [C] SET
    this.advance(150);
    assert.equal(this.#u8(MAIN_WSPR_UI_MODE), 1); // UI_SET_MENU
    assert.deepEqual(lowerToast(this), ["SET 1/9: MODE", "THIS BAND"]);

    // Cycle MODE to 40-10 EFHW via [C] EDIT
    this.tap("C");
    this.advance(200);
    assert.deepEqual(lowerToast(this), ["SET 1/9: MODE", "40-10 EFHW"]);
    assert.equal(leftBadge(this, 4), "4B");

    // Step to row 2 (BANDS) and enter UI_EDIT_BANDS
    this.tap("B"); // NEXT -> row 1 (BANDS)
    this.advance(100);
    assert.equal(lowerToast(this)?.[0], "SET 2/9: BANDS");
    this.tap("C"); // EDIT -> UI_EDIT_BANDS
    this.advance(150);
    assert.equal(this.#u8(MAIN_WSPR_UI_MODE), 4);
    assert.equal(lowerToast(this)?.[0], "BAND 40M: ON");
    // Step CCW from 40m (idx 3) to 60m (idx 2): stock US unit shows "BAND 60M: OOB"!
    this.turnMulti(-1, { settleMs: 150 });
    assert.equal(lowerToast(this)?.[0], "BAND 60M: OOB");
    // Step back to 40m -> toggle OFF -> SAVE -> returns to UI_LIVE with 3B custom mask!
    this.turnMulti(1, { settleMs: 150 });
    assert.equal(lowerToast(this)?.[0], "BAND 40M: ON");
    this.tap("B"); // TOGL 40m OFF
    this.advance(100);
    assert.equal(lowerToast(this)?.[0], "BAND 40M: OFF");
    this.tap("C"); // SAVE
    this.advance(200);
    assert.equal(this.#u8(MAIN_WSPR_UI_MODE), 0); // back to UI_LIVE
    assert.equal(this.cat("BMB;", { waitMs: 150 }), "BMB2A0;"); // 20/15/10m!
    assert.equal(leftBadge(this, 4), "3B");

    // Open [C] SET -> GRID editor (row 3) -> verify constrained Maidenhead spin & SAVE!
    this.tap("C");
    this.advance(100);
    this.tap("B"); // 1
    this.tap("B"); // 2
    this.tap("B"); // 3 (GRID)
    this.advance(150);
    assert.equal(lowerToast(this)?.[0], "SET 4/9: GRID");
    this.tap("C"); // EDIT GRID
    this.advance(150);
    assert.equal(this.#u8(MAIN_WSPR_UI_MODE), 3);
    assert.equal(lowerToast(this)?.[0], "GRID: FN41");
    this.turnMulti(1, { settleMs: 150 }); // 'F' -> 'G'
    assert.equal(lowerToast(this)?.[0], "GRID: GN41");
    this.tap("C"); // SAVE
    this.advance(150);
    assert.equal(this.cat("BMC;", { waitMs: 150 }), "BMCN1RWJ GN41;");

    // Step to TIME editor (row 4) -> test +1S nudge and [C] EV00 snap!
    this.tap("B"); // 4 (TIME)
    this.advance(100);
    this.tap("C"); // EDIT TIME
    this.advance(150);
    assert.equal(this.#u8(MAIN_WSPR_UI_MODE), 5);
    assert.equal(softkeyLabel(this, 0), "-1S");
    assert.equal(softkeyLabel(this, 1), "+1S");
    assert.equal(softkeyLabel(this, 2), ":00");
    this.tap("C"); // :00 snap
    this.advance(150);
    assert.equal(this.#u8(MAIN_WSPR_SYNCED), 1);
    this.tap("CLAR"); // ESC -> UI_LIVE
    this.advance(150);
    assert.equal(this.#u8(MAIN_WSPR_UI_MODE), 0);

    // Stop via [CLAR] ([OFF]) and verify ZERO Clarifier bleed-through (vfo_a_record+2 bit 7 == 0)!
    this.tap("CLAR");
    this.advance(250);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0); // Clarifier NOT toggled!
  }

  test_safety_guards_tot_atas_honest_power_swr3_and_sticky_fault(): void {
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");

    // 1. Stock 05-10 TX TOT == 1 MIN refuses arming with sticky notice!
    this.pokeMainRam(MAIN_TX_TOT_MIN, new Uint8Array([1]));
    this.highlightMod("WSPR ");
    this.tap("MULTI");
    this.advance(250);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.deepEqual(lowerToast(this), ["TX TOT = 1 MIN", "SET 05-10 >=2M"]);
    // Sticky notice persists past 2.5 s until dismissed by a key press!
    this.advance(2500);
    assert.deepEqual(lowerToast(this), ["TX TOT = 1 MIN", "SET 05-10 >=2M"]);
    this.tap("CLAR");
    this.advance(150);
    assert.equal(lowerToast(this), null);
    this.pokeMainRam(MAIN_TX_TOT_MIN, new Uint8Array([0]));

    // 2. ATAS-120A (16-15 == 2) refuses multi-band hopping, allows single-band!
    assert.equal(this.cat("EX19241;", { waitMs: 150 }), ""); // 40-10 EFHW
    this.pokeMainRam(MAIN_TUNER_SELECT, new Uint8Array([2])); // ATAS
    assert.equal(this.cat("BM1;", { waitMs: 200 }), "?;");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("EX19240;", { waitMs: 150 }), ""); // CURRENT (1-band)
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.cat("BM0;", { waitMs: 250 }), "");
    this.pokeMainRam(MAIN_TUNER_SELECT, new Uint8Array([0]));

    // 3. Honest power clamp: 19-20=10W + 19-21=100% duty MUST clamp EFF_PWR to 5 W!
    assert.equal(this.cat("EX19201;", { waitMs: 150 }), ""); // 10 W requested
    assert.equal(this.cat("EX19214;", { waitMs: 150 }), ""); // 100% bench duty
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.#u8(MAIN_WSPR_EFF_PWR), 5);
    assert.equal(leftBadge(this, 2), "5W");
    assert.equal(leftBadge(this, 3), "ALL"); // NEVER bare "100"!
    assert.equal(this.cat("BM0;", { waitMs: 250 }), "");

    // 4. Sustained >= 3.0:1 SWR (calibrated 1.0x scale, fwd=100, rev=55 -> 3.4:1: bit 3 set, bit 4 clear!)
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    this.setMeters({ fwdPower: 100, revPower: 55 });
    assert.equal(this.cat("DT1120000;", { waitMs: 100 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 150 }), "");
    this.advance(950); // ~12:00:01.200 (~150 ms into TX: still active, bit 4 NOT tripped!)
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3); // TX_MOD
    // Wait past 500 ms startup settle + 500 ms bit-3 debounce + RX drain -> aborts!
    this.advance(1600);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.dsp().txActive, false);
    assert.deepEqual(lowerToast(this), ["WSPR HI-SWR!", "TX ABORTED"]);
    this.setMeters({ fwdPower: 100, revPower: 10 });
  }

  test_manual_tune_and_quiet_gap_atu_and_fc50_auto_tune(): void {
    // Seed calibrated 1.0x SWR detector scale (0xff8c77..0xff8c82 = 0x80)
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("EX19263;", { waitMs: 150 }), ""); // ATU 8W auto-tune
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);

    // 1. Manual [B] TUN tolerates transient Hi-SWR during ATU hunt, then early-stops
    //    at <=1.5:1 SWR and shows calibrated "40M SWR x.x OK / READY FOR WSPR"!
    this.setMeters({ fwdPower: 100, revPower: 90 }); // transient Hi-SWR while ATU hunts!
    this.tap("B"); // [B] TUN
    this.advance(400);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 5); // WSPR_ST_TUNING (tolerates Hi-SWR!)
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007040100;");
    // Still tuning despite transient Hi-SWR bit 4!
    this.advance(500);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 5);
    // ATU locks match (1.2:1..1.3:1) -> TUN badge + live SWR readout -> early-stops in ~500 ms!
    this.setMeters({ fwdPower: 100, revPower: 12 });
    this.advance(200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 5);
    assert.equal(leftBadge(this, 1), "TUN");
    assert.match(subText(this) ?? "", /^TUNING 40M 1\.\d$/);
    this.advance(1000);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1); // back to ARMED early (< 3 s total!)
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007038600;"); // back to USB RX dial!
    assert.match(lowerToast(this)?.[0] ?? "", /^40M SWR 1\.\d OK$/);
    assert.equal(lowerToast(this)?.[1], "READY FOR WSPR");

    // 2. Quiet-gap (:52..:58 of odd minute) ATU auto-tune fires automatically on new band!
    assert.equal(this.cat("BM0;", { waitMs: 250 }), "");
    assert.equal(this.cat("DT1120151;", { waitMs: 150 }), ""); // 12:01:51 (odd min)
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    this.advance(1500); // crosses 12:01:52 -> auto-tune starts!
    assert.equal(this.#u8(MAIN_WSPR_STATE), 5); // WSPR_ST_TUNING
    this.advance(6500); // finishes tuning in quiet gap -> returns ARMED!
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.cat("BM0;", { waitMs: 250 }), "");

    // 3. FC-50 attached & IN: verify band hop + FC-50 quiet-gap auto-tune cleanly!
    this.setFc50({ attached: true });
    this.powerCycle();
    assert.equal(this.cat("EX16151;", { waitMs: 150 }), ""); // 16-15 EXTERNAL
    assert.equal(this.cat("AC001;", { waitMs: 200 }), ""); // FC-50 IN
    assert.equal(this.cat("EX19261;", { waitMs: 150 }), ""); // 19-26 FC-50 AUTO
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("DT1120151;", { waitMs: 150 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    this.advance(1500); // crosses :52 -> FC-50 tune cycle starts (state 5 on 7.040.100!)
    assert.equal(this.#u8(MAIN_WSPR_STATE), 5);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007040100;");
    this.advance(3000); // FC-50 completes -> returns ARMED on 40m USB dial!
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007038600;");
    assert.equal(this.cat("BM0;", { waitMs: 250 }), "");
  }

  test_multiband_sequential_hopping_and_per_band_power_cal(): void {
    this.#seedDistinctPerBandPowerCal();
    const [bias40, alc40] = this.#measureStockCwTargetsAt("FA007040100;", 5);
    const [bias20, alc20] = this.#measureStockCwTargetsAt("FA014097100;", 5);
    assert.notEqual(alc40, alc20);

    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("EX19241;", { waitMs: 150 }), ""); // 40-10 EFHW
    assert.equal(this.cat("EX19214;", { waitMs: 150 }), ""); // 100% duty
    assert.equal(this.cat("EX19250;", { waitMs: 150 }), ""); // SEQ STOP
    assert.equal(this.cat("MD02;", { waitMs: 150 }), "");
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("DT1120000;", { waitMs: 150 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");

    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.#u8(MAIN_WSPR_CUR_BAND), 3); // 40m
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007038600;"); // 40m USB dial
    assert.equal(leftBadge(this, 1), "RX");
    assert.equal(leftBadge(this, 4), "4B");
    assert.match(subText(this) ?? "", /^FN41 TX IN 0:0[01]$/);

    // 40m TX fires at :01 on 7.040.100 RF carrier with 40m PA cal!
    this.advance(1100);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007040100;");
    assert.equal(this.#u8(MAIN_TX_POWER_BIAS_B_TARGET), bias40);
    assert.equal(this.#u8(MAIN_TX_POWER_ALC_TARGET), alc40);
    assert.match(subText(this) ?? "", /^TX 1:[45]\d 00[0-5]\/162$/);

    // Fast-forward final symbol of 40m frame -> hops to 20m USB dial (14.095.600)!
    this.pokeMainRam(MAIN_WSPR_SYM_IDX, new Uint8Array([161]));
    this.pokeMainRam(MAIN_WSPR_SYM_MS, new Uint8Array([0x00, 0x14]));
    this.advance(600);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.#u8(MAIN_WSPR_CUR_BAND), 5); // 20m
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014095600;");

    // Next even minute :01 -> 20m TX on 14.097.100 with 20m PA cal!
    assert.equal(this.cat("DT1120200;", { waitMs: 100 }), "");
    this.advance(1100);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014097100;");
    assert.equal(this.#u8(MAIN_TX_POWER_BIAS_B_TARGET), bias20);
    assert.equal(this.#u8(MAIN_TX_POWER_ALC_TARGET), alc20);

    // Stop restores original 40m 7.074 MHz VFO cleanly
    assert.equal(this.cat("BM0;", { waitMs: 350 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007074000;");
  }

  test_multiband_hiswr_skip_and_random_offset(): void {
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("BMB028;", { waitMs: 200 }), ""); // 40m + 20m
    assert.equal(this.cat("EX19252;", { waitMs: 150 }), ""); // SEQ SKIP
    assert.equal(this.cat("EX19229;", { waitMs: 150 }), ""); // RANDOM ±80 Hz offset
    assert.equal(this.cat("EX19214;", { waitMs: 150 }), ""); // 100% duty
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("DT1120000;", { waitMs: 150 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");

    // Armed on 40m USB dial (7.038.600) with TX_FREQ randomized in [7,040,020..7,040,180]
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007038600;");
    const tx40 = this.#u32(MAIN_WSPR_TX_FREQ);
    assert.ok(tx40 >= 7_040_020 && tx40 <= 7_040_180 && (tx40 - 7_040_020) % 20 === 0);

    // Enter 40m TX -> trip HI-SWR -> drops 40m, hops to 20m, L4 shows "1/2" skipped alert!
    this.advance(1100);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    this.pokeMainRam(MAIN_SWR_DISPLAY_FLAGS, new Uint8Array([this.#u8(MAIN_SWR_DISPLAY_FLAGS) | 0x10]));
    this.advance(450);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.#u16(MAIN_WSPR_RUN_MASK), 0x0020);
    assert.equal(this.#u8(MAIN_WSPR_CUR_BAND), 5); // 20m
    assert.equal(leftBadge(this, 4), "1/2");
    assert.deepEqual(lowerToast(this), ["40M HI-SWR!", "SKIP TO NEXT"]);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014095600;");

    // Trip HI-SWR on LAST remaining band -> full abort & restore!
    assert.equal(this.cat("DT1120200;", { waitMs: 100 }), "");
    this.advance(1100);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    this.pokeMainRam(MAIN_SWR_DISPLAY_FLAGS, new Uint8Array([this.#u8(MAIN_SWR_DISPLAY_FLAGS) | 0x10]));
    this.advance(450);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.deepEqual(lowerToast(this), ["WSPR HI-SWR!", "TX ABORTED"]);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007074000;");
  }

  test_cat_retune_cancels_armed_and_dual_vfo_flush_preserves_both(): void {
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("MD01;", { waitMs: 150 }), ""); // LSB
    assert.equal(this.cat("FA014074000;", { waitMs: 100 }), "");
    assert.equal(this.cat("FB007074000;", { waitMs: 100 }), "");
    this.pokeMainRam(0xff200d, new Uint8Array([this.#u8(0xff200d) | 0xa0]));

    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014095600;");

    // External CAT retune disarms cleanly without overwriting new 7.074 MHz
    assert.equal(this.cat("DT1120000;", { waitMs: 100 }), "");
    assert.equal(this.cat("FA007074000;", { waitMs: 200 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007074000;");
    assert.deepEqual(lowerToast(this), ["WSPR STOPPED", "INTERRUPTED"]);

    // Verify dual-VFO flush saved VFO-B (7.074 MHz) cleanly across power cycle!
    this.powerCycle();
    assert.equal(this.cat("FB;", { waitMs: 150 }), "FB007074000;");

    // Re-arm on VFO-A (14.074 -> 14.095.600), then SV; swap -> restores 14.074 into VFO-B!
    assert.equal(this.cat("FA014074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.cat("SV;", { waitMs: 200 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007074000;");
    assert.equal(this.cat("FB;", { waitMs: 150 }), "FB014074000;");

    // VFO selector flip (proc_eq_and_split_flags bit 7) restores borrowed VFO-A cleanly!
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    this.pokeMainRam(0xff8cd3, new Uint8Array([this.#u8(0xff8cd3) | 0x80]));
    this.advance(200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007074000;");
  }

  test_cw_bfo_override_and_restore_auto_and_lsb(): void {
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("EX19214;", { waitMs: 150 }), ""); // 100% duty

    // Part A: 40m (< 10 MHz) with EX07072; (AUTO) + EX07102; (6 ms wave shape)
    assert.equal(this.cat("EX07072;", { waitMs: 150 }), "");
    assert.equal(this.cat("EX07102;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD01;", { waitMs: 150 }), ""); // 40m LSB
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("DT1120000;", { waitMs: 150 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007038600;");

    // Wait for :01 TX on 40m (7.040.100 MHz)
    this.advance(1200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3, "Expected 40m TX_MOD");
    // Must show CWU (2 / MD03), NEVER CWL (3 / MD07), and preserve EX0710 upper bits!
    assert.equal(this.panelRam(PANEL_OP_VFOA_MODE, 1)[0], 2, "LCD must show CWU on 40m with 07-07=AUTO");
    assert.equal(this.cat("MD0;", { waitMs: 150 }), "MD03;");
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007040100;");
    assert.equal(this.cat("EX0710;", { waitMs: 150 }), "EX07102;");

    // Verify downward DDS2 stepping and inverting PH3->FSELECT active register on 40m TX
    const base40 = this.#u32(MAIN_WSPR_DDS2_BASE);
    const sym40 = this.#u8(MAIN_WSPR_SYM_IDX);
    assert.ok(sym40 < N1RWJ_FN41_37_FIRST16.length);
    const ph340 = (this.sim.mainIoShadow(MAIN_IO_PHDR) >> 3) & 1;
    const word40 = ph340 ? this.#u32(MAIN_DDS2_FREQ0) : this.#u32(MAIN_DDS2_FREQ1);
    assert.equal(word40, (base40 - WSPR_TONE_DELTAS[N1RWJ_FN41_37_FIRST16[sym40]]) >>> 0);

    // Complete 40m frame normally -> returns ARMED on 40m USB dial, then clean stop restores EX07072; & EX07102;!
    this.pokeMainRam(MAIN_WSPR_SYM_IDX, new Uint8Array([161]));
    this.pokeMainRam(MAIN_WSPR_SYM_MS, new Uint8Array([0x00, 0x14]));
    this.advance(600);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.cat("BM0;", { waitMs: 350 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("EX0707;", { waitMs: 150 }), "EX07072;");
    assert.equal(this.cat("EX0710;", { waitMs: 150 }), "EX07102;");
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007074000;");
    assert.equal(this.cat("MD0;", { waitMs: 150 }), "MD01;");

    // Part B: 20m (>= 10 MHz) with EX07071; (LSB) + EX07101; -> abort mid-TX via [CLAR]
    assert.equal(this.cat("EX07071;", { waitMs: 150 }), "");
    assert.equal(this.cat("EX07101;", { waitMs: 150 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 150 }), "");
    assert.equal(this.cat("FA014074000;", { waitMs: 150 }), "");
    assert.equal(this.cat("DT1120200;", { waitMs: 150 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 250 }), "");
    this.advance(1200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3, "Expected 20m TX_MOD");
    assert.equal(this.panelRam(PANEL_OP_VFOA_MODE, 1)[0], 2, "LCD must show CWU on 20m with 07-07=LSB");
    assert.equal(this.cat("MD0;", { waitMs: 150 }), "MD03;");
    assert.equal(this.cat("EX0710;", { waitMs: 150 }), "EX07101;");

    // Abort mid-TX via [CLAR] -> restores EX07071; and EX07101; cleanly!
    this.tap("CLAR");
    this.advance(450);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("EX0707;", { waitMs: 150 }), "EX07071;");
    assert.equal(this.cat("EX0710;", { waitMs: 150 }), "EX07101;");
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014074000;");
    assert.equal(this.cat("MD0;", { waitMs: 150 }), "MD02;");
  }

  test_clarifier_suppressed_and_restored_vfo_a_and_vfo_b(): void {
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("EX19214;", { waitMs: 150 }), ""); // 100% duty
    assert.equal(this.cat("MD02;", { waitMs: 150 }), "");
    assert.equal(this.cat("FA014074000;", { waitMs: 150 }), "");

    // 1. Capture exact unshifted TX baseline (Clarifier OFF) on 14.097.100 Hz
    assert.equal(this.cat("CF000;", { waitMs: 120 }), "");
    assert.equal(this.cat("DT1120000;", { waitMs: 120 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 200 }), "");
    this.advance(1200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    const baselineDds1 = this.#u32(MAIN_DDS1_LO);
    const baselineDds2 = this.#u32(MAIN_WSPR_DDS2_BASE);
    assert.equal(this.cat("BM0;", { waitMs: 350 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);

    // 2. Enable Clarifier TRX (+1500 Hz) via EX05182; + CF010; + RU1500;
    const idleRxLoOff = this.#u32(MAIN_DDS1_LO);
    assert.equal(this.cat("EX05182;", { waitMs: 140 }), ""); // TRX (shifts RX and TX!)
    assert.equal(this.cat("RC;", { waitMs: 120 }), "");
    assert.equal(this.cat("RU1500;", { waitMs: 120 }), "");
    assert.equal(this.cat("CF010;", { waitMs: 150 }), "");
    this.advance(120);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "Clarifier bit 7 must be ON before arm");
    assert.notEqual(this.#u32(MAIN_DDS1_LO), idleRxLoOff, "Stock Clarifier must actually shift LO when ON");

    // 3. VFO-A: TX suppresses Clarifier bit 7 (exact < 1 Hz carrier), frame completion + BM0; restores bit 7!
    assert.equal(this.cat("DT1120200;", { waitMs: 120 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 200 }), "");
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0, "Clarifier bit 7 must be cleared while armed");
    this.advance(1200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0, "Clarifier bit 7 must stay cleared during TX");
    assert.equal(this.#u32(MAIN_DDS1_LO), baselineDds1, "VFO-A TX 1st LO must match exact unshifted carrier");
    assert.equal(this.#u32(MAIN_WSPR_DDS2_BASE), baselineDds2, "VFO-A TX DDS2 base must match unshifted carrier");
    // Complete frame -> ARMED -> stop via BM0; -> Clarifier bit 7 restored!
    this.pokeMainRam(MAIN_WSPR_SYM_IDX, new Uint8Array([161]));
    this.pokeMainRam(MAIN_WSPR_SYM_MS, new Uint8Array([0x00, 0x14]));
    this.advance(600);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0, "Clarifier bit 7 must stay cleared while re-armed");
    assert.equal(this.cat("BM0;", { waitMs: 350 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "Clarifier bit 7 must be restored on stop");

    // 4. VFO-A: mid-TX [CLAR] abort also restores Clarifier bit 7!
    assert.equal(this.cat("DT1120400;", { waitMs: 120 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 200 }), "");
    this.advance(1200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    assert.equal(this.#u32(MAIN_DDS1_LO), baselineDds1);
    this.tap("CLAR");
    this.advance(450);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "Clarifier bit 7 must be restored on [CLAR] abort");

    // 5. VFO-B active with VFO-A Clarifier bit 7 ON: suppresses vfo_a_record+2 bit 7 during TX & restores on stop + external cancel!
    assert.equal(this.cat("FB014074000;", { waitMs: 140 }), "");
    this.pokeMainRam(MAIN_PROC_EQ_SPLIT, new Uint8Array([this.#u8(MAIN_PROC_EQ_SPLIT) | 0x80]));
    this.advance(150);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80);
    assert.equal(this.cat("DT1120600;", { waitMs: 120 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 200 }), "");
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0, "VFO-B arm must clear vfo_a_record+2 bit 7");
    this.advance(1200);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0);
    assert.equal(this.#u32(MAIN_DDS1_LO), baselineDds1, "VFO-B TX 1st LO must match exact unshifted carrier");
    assert.equal(this.#u32(MAIN_WSPR_DDS2_BASE), baselineDds2, "VFO-B TX DDS2 base must match unshifted carrier");
    assert.equal(this.cat("BM0;", { waitMs: 350 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "VFO-B stop must restore vfo_a_record+2 bit 7");

    // 6. VFO-B external CAT FB retune cancel must also restore vfo_a_record+2 bit 7!
    assert.equal(this.cat("DT1120800;", { waitMs: 120 }), "");
    assert.equal(this.cat("BM1;", { waitMs: 200 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0);
    assert.equal(this.cat("FB007074000;", { waitMs: 200 }), "");
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.#u8(MAIN_VFOA_CLAR) & 0x80, 0x80, "External cancel must restore vfo_a_record+2 bit 7");
  }

  testDocScreenshotWsprBeacon(): void {
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("EX19241;", { waitMs: 150 }), ""); // 40-10 EFHW
    assert.equal(this.cat("EX19211;", { waitMs: 150 }), ""); // 25% duty (default)
    assert.equal(this.cat("MD01;", { waitMs: 150 }), ""); // Start on 40m LSB (proves USB switch!)
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");

    // 1. Armed on 40m USB dial (7.038.600 USB) with clean dialog & active softkeys!
    this.highlightMod("WSPR ");
    this.tap("MULTI");
    this.advance(250);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.deepEqual(lowerToast(this), ["N1RWJ FN41 4B", "SYNC EVEN :00"]);
    const frameArmed = Uint8Array.from(this.lcd());

    // 2. [C] SET menu (Mode / Bands / Call / Grid / Time / Tune / Power / Duty / Hop)
    this.tap("C");
    this.advance(150);
    const frameSetMenu = Uint8Array.from(this.lcd());

    // 3. On-radio Custom 11-Band Checkbox Editor (BAND 40M: ON, live WSPR dial above!)
    this.tap("B"); // row 2: BANDS
    this.advance(100);
    this.tap("C"); // open UI_EDIT_BANDS
    this.advance(150);
    const frameBands = Uint8Array.from(this.lcd());
    this.tap("CLAR"); // BACK to SET menu
    this.advance(100);

    // 4. On-radio Maidenhead Grid Editor (GRID: FN41 ^)
    this.tap("B"); // row 3: CALL
    this.tap("B"); // row 4: GRID
    this.advance(100);
    this.tap("C"); // open UI_EDIT_GRID
    this.advance(150);
    const frameGrid = Uint8Array.from(this.lcd());
    this.tap("CLAR"); // BACK to SET menu
    this.advance(100);

    // 5. On-radio Time Sync & Nudge screen (UTC 14:29:15, ODD MIN WAIT, [-1S][+1S][EV00][BACK])
    assert.equal(this.cat("DT1142915;", { waitMs: 150 }), "");
    this.tap("B"); // row 5: TIME
    this.advance(100);
    this.tap("C"); // open UI_EDIT_TIME
    this.advance(150);
    const frameTime = Uint8Array.from(this.lcd());
    this.tap("CLAR"); // BACK to UI_LIVE!
    this.advance(150);

    // 6. Live 40m RX Wait (7.038.600 USB, live S-meter, FN41 TX IN 0:45, [SYNC][TUNE][SET][STOP])
    assert.match(subText(this) ?? "", /^FN41 TX IN 0:4[345]$/);
    const frameRxWait = Uint8Array.from(this.lcd());

    // 7. Active 4-FSK TX on 40m (7.040.100 RF carrier, live PO meter, TX 1:47 004/162, [STOP])
    assert.equal(this.cat("DT1143000;", { waitMs: 100 }), "");
    this.advance(3800);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3);
    assert.match(subText(this) ?? "", /^TX 1:4[6-9] 00[2-6]\/162$/);
    const frameTx = Uint8Array.from(this.lcd());

    // 8. Auto-hopped to 20m USB dial (14.095.600 USB, live S-meter, FN41 TX IN ...)
    this.pokeMainRam(MAIN_WSPR_SYM_IDX, new Uint8Array([161]));
    this.pokeMainRam(MAIN_WSPR_SYM_MS, new Uint8Array([0x00, 0x14]));
    this.advance(600);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014095600;");
    assert.equal(this.cat("DT1143115;", { waitMs: 150 }), "");
    this.advance(150);
    const frameHopped = Uint8Array.from(this.lcd());

    // Clean stop & restore 40m LSB 7.074 MHz
    this.tap("CLAR");
    this.advance(250);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA007074000;");
    assert.equal(this.cat("MD0;", { waitMs: 150 }), "MD01;");

    this.captureScreenshotStrip("wspr-beacon", [
      { fb: frameArmed, label: "1. Armed (40m USB dial + EVEN :00)" },
      { fb: frameSetMenu, label: "2. [SET] Menu (Mode/Bands/ID/Time/Tune)" },
      { fb: frameBands, label: "3. On-radio 11-Band Editor (40M: ON)" },
      { fb: frameGrid, label: "4. On-radio Grid Editor (A-R / 0-9)" },
      { fb: frameTime, label: "5. On-radio Clock Sync & +/-1s Nudge" },
      { fb: frameRxWait, label: "6. 40m RX Wait (listen USB + countdown)" },
      { fb: frameTx, label: "7. 4-FSK TX (5W PO + time remaining)" },
      { fb: frameHopped, label: "8. Auto-hopped to 20m USB dial" },
    ]);
  }
}

/** Verify all 8 MODS tools paginate cleanly across MODS 1/2 and MODS 2/2. */
export class WsprEightToolsModsPage2Tests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "tx-bus",
    "display-bus",
    "scratch-bus",
    "swr-meter",
    "swr-replay",
    "cw-decode",
    "quick-tune",
    "swr-plot",
    "profiles",
    "swr-sweep",
    "dynamic-power",
    "mode-select",
    "beacon-bus",
    "wspr-beacon",
  ] as const;

  test_all_eight_mods_tools_paginate_and_launch_wspr_on_page_2(): void {
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("MD02;", { waitMs: 150 }), "");
    assert.equal(this.cat("FA014074000;", { waitMs: 150 }), "");

    this.highlightMod("WSPR ");
    assert.equal(this.flistSelectedLabel(), "MODS 2/2");
    assert.equal(this.modsSelectedLabel(), "WSPR");

    this.tap("MULTI");
    this.advance(250);
    assert.equal(this.sim.readMainRamBytes(MAIN_WSPR_STATE, 1)[0], 1);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014095600;");
    assert.deepEqual(lowerToast(this), ["N1RWJ FN41 1BD", "SYNC EVEN :00"]);

    this.tap("CLAR");
    this.advance(250);
    assert.equal(this.sim.readMainRamBytes(MAIN_WSPR_STATE, 1)[0], 0);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA014074000;");
  }
}

/** Verify 60m WRC-15 WSPR (5.364.7 MHz USB / 5.366.2 MHz CW-U) composes cleanly with us-60m-vfo. */
export class WsprUs60mVfoStackTests extends RadioTestCase {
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
  ] as const;

  test_60m_wrc15_wspr_arms_toggles_and_transmits_with_us_60m_vfo(): void {
    assert.equal(this.cat("BMC N1RWJ FN41;", { waitMs: 200 }), "");
    assert.equal(this.cat("EX19228;", { waitMs: 150 }), ""); // +80 Hz -> folds to -80 Hz (5.366.120)
    assert.equal(this.cat("MD02;", { waitMs: 150 }), ""); // USB
    assert.equal(this.cat("FA005357000;", { waitMs: 150 }), ""); // 60m WRC-15 sub-band

    // Arm on 60m: succeeds with us-60m-vfo, parks on 5.364.700 USB!
    this.highlightMod("WSPR ");
    this.tap("MULTI");
    this.advance(250);
    assert.equal(this.sim.readMainRamBytes(MAIN_WSPR_STATE, 1)[0], 1);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA005364700;");
    assert.equal(this.cat("MD0;", { waitMs: 150 }), "MD02;");
    assert.deepEqual(lowerToast(this), ["N1RWJ FN41 1BD", "SYNC EVEN :00"]);

    // Open [SET] -> BANDS: 60M shows "BAND 60M: OFF" (NOT OOB!) and allows toggling ON!
    this.tap("C");
    this.advance(100);
    this.tap("B");
    this.advance(100);
    this.tap("C");
    this.advance(150);
    assert.equal(lowerToast(this)?.[0], "BAND 60M: OFF");
    this.tap("B"); // Toggle 60M ON!
    this.advance(150);
    assert.equal(lowerToast(this)?.[0], "BAND 60M: ON");
    this.tap("CLAR"); // ESC -> SET
    this.advance(100);
    this.tap("CLAR"); // ESC -> UI_LIVE
    this.advance(150);

    // Sync to :00 and let :01 trigger CW-U 5 W 4-FSK TX on 5.366.120 MHz (inside us-60m-vfo!)
    assert.equal(this.cat("DT1143000;", { waitMs: 120 }), "");
    this.advance(2500);
    assert.equal(this.sim.readMainRamBytes(MAIN_WSPR_STATE, 1)[0], 3); // TX_MOD active!
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA005366120;");
    assert.equal(this.dsp().txActive, true);

    // Instant cancel via [CLAR] -> restores 5.357.000 MHz USB!
    this.tap("CLAR");
    this.advance(600);
    assert.equal(this.sim.readMainRamBytes(MAIN_WSPR_STATE, 1)[0], 0);
    assert.equal(this.cat("FA;", { waitMs: 150 }), "FA005357000;");
  }
}
