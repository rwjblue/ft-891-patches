/** Dual-MCU RadioSim acceptance tests for FT-891 Eco Backlight Dimming (eco-dim). */

import assert from "node:assert/strict";
import {
  RadioTestCase,
  type AcceptanceSession,
  type FramSetupSpec,
} from "../../tools/acceptance.ts";

// MAIN RAM addresses
const MAIN_CONTRAST_LCD = 0xff8d8c;
const MAIN_LED_KEY = 0xff8d8b;
const MAIN_RX_BUSY_FLAGS = 0xff2017;
const MAIN_APO_BANNER_FLAGS = 0xff2025;
const MAIN_TX_RX_SEQ_STATE = 0xff23fc;
const MAIN_PAYLOAD_BYTE4 = 0xff2498;
const MAIN_PAYLOAD_BYTE5 = 0xff2499;
const MAIN_PAYLOAD_BYTE170 = 0xff253e;

const MAIN_ECO_MAGIC = 0xff905a;
const MAIN_ECO_PRESET = 0xff905b;
const MAIN_ECO_STAGE = 0xff905c;

const FRAM_ECO_BASE = 0x5b66;

// PANEL RAM addresses
const PANEL_OP_BYTE170 = 0xff2a05;
const PANEL_PWM_CH3_CACHE = 0xff2d22;
const PANEL_PWM_TMR1_CACHE = 0xff2d23;
const PANEL_PWM_TMR0_CACHE = 0xff2d24;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

class EcoDimHelpers extends RadioTestCase {
  static override stackFramSetup(): FramSetupSpec {
    return {
      tag: "eco-dim-swr-cal",
      transform(fram: Uint8Array): void {
        // Synthetic SWR calibration table so stock meter_update_swr triggers HI-SWR.
        const row = new Uint8Array([
          0xc0, 0xc0, 0xc0, 0x90, 0x90, 0x90, 0x60, 0x60, 0x60, 0x40, 0x40, 0x40, 0x20, 0x20, 0x20,
        ]);
        for (let band = 0; band < 12; band++) {
          fram.set(row, 0x5a + 15 * band);
        }
        fram[0xe3] = 128;
      },
    };
  }

  protected u8(addr: number): number {
    return this.ram(addr, 1)[0];
  }

  protected p8(addr: number): number {
    return this.panelRam(addr, 1)[0];
  }

  protected setActiveLevels(contrast = 8, key = 6, lcd = 10, led = 7): void {
    const pairs: readonly (readonly [string, number])[] = [
      ["0201", contrast],
      ["0202", key],
      ["0203", lcd],
      ["0204", led],
    ];
    for (const [item, val] of pairs) {
      assert.equal(this.cat(`EX${item}${String(val).padStart(2, "0")};`, { waitMs: 150 }), "");
    }
    assert.equal(this.u8(MAIN_CONTRAST_LCD), (contrast << 4) | lcd);
    assert.equal(this.u8(MAIN_LED_KEY), (led << 4) | key);
  }

  protected enterStage2Dark(): void {
    // Configure 15 s timeout via CAT EX19041; and advance past 30 s to Stage 2 Dark.
    assert.equal(this.cat("EX19041;", { waitMs: 150 }), "");
    this.sim.stepMs(31000);
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 0);
  }
}

/** Full MAIN + PANEL eco-dim stack with softkey-pages, menu-favorites, and quick-tune. */
export class EcoDimAcceptanceTests extends EcoDimHelpers {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "softkey-pages",
    "menu-favorites",
    "tx-bus",
    "display-bus",
    "swr-meter",
    "quick-tune",
    "menu-bus",
    "eco-dim",
  ] as const;

  test_auto_dim_progression_fram_persistence_and_power_cycle(): void {
    this.assertOnOperatingScreen();
    this.setActiveLevels(8, 6, 10, 7);

    // Fresh boot defaults to OFF (preset 0), Active (stage 0), no FRAM write yet.
    assert.equal(this.u8(MAIN_ECO_MAGIC), 0x45);
    assert.equal(this.u8(MAIN_ECO_PRESET), 0);
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);

    // Configure 15s via CAT EX19041;.
    assert.equal(this.cat("EX19041;", { waitMs: 150 }), "");
    this.assertOnOperatingScreen();
    assert.equal(this.u8(MAIN_ECO_PRESET), 1);
    this.assertFram(FRAM_ECO_BASE, new Uint8Array([0x45, 0x01, 0x00, 0xfe]));

    // Advance past 15s -> Stage 1 (Dim: min(user, 1), byte 170 == 0, PANEL caches == 1).
    this.sim.stepMs(16000);
    assert.equal(this.u8(MAIN_ECO_STAGE), 1);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE4), 0x81);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE5), 0x71);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE170), 0x00);
    assert.equal(this.p8(PANEL_OP_BYTE170), 0x00);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 1);
    assert.equal(this.p8(PANEL_PWM_TMR1_CACHE), 1);
    assert.equal(this.p8(PANEL_PWM_TMR0_CACHE), 7);

    // Advance another 15s (total > 30s) -> Stage 2 (Off: nibbles 1, byte 170 == 0x03).
    this.sim.stepMs(16000);
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE4), 0x81);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE5), 0x11);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE170), 0x03);
    assert.equal(this.p8(PANEL_OP_BYTE170), 0x03);
    // Patched PANEL stopped ch3 and TMR1 cleanly to 0%, keeping TX/BUSY LED at 1.
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 0);
    assert.equal(this.p8(PANEL_PWM_TMR1_CACHE), 0);
    assert.equal(this.p8(PANEL_PWM_TMR0_CACHE), 1);

    // Stock saved RAM settings must remain untouched!
    assert.equal(this.u8(MAIN_CONTRAST_LCD), 0x8a);
    assert.equal(this.u8(MAIN_LED_KEY), 0x76);

    // Power cycle always boots awake with saved 15s preset restored from FRAM!
    this.powerCycle();
    assert.equal(this.u8(MAIN_ECO_PRESET), 1);
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    assert.equal(this.u8(MAIN_CONTRAST_LCD), 0x8a);
    assert.equal(this.u8(MAIN_LED_KEY), 0x76);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 10);
    assert.equal(this.p8(PANEL_PWM_TMR1_CACHE), 6);
  }

  testDocScreenshot(): void {
    this.assertOnOperatingScreen();
    this.cat("FA014230000;MD02;");
    this.setMeters({ smeter: 12, settleMs: 180 });
    this.setActiveLevels(8, 6, 10, 7);
    assert.equal(this.cat("EX19041;", { waitMs: 150 }), "");
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    const activeFb = Uint8Array.from(this.lcd());

    this.sim.stepMs(16000);
    assert.equal(this.u8(MAIN_ECO_STAGE), 1);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 1);
    const dimFb = Uint8Array.from(this.lcd());

    this.sim.stepMs(16000);
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 0);
    const offFb = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("eco-dim", [
      { fb: activeFb, label: "Active (full backlight)", theme: "monochrome" },
      { fb: dimFb, label: "Stage 1: Dim (after 15s)", theme: "monochrome-dim" },
      { fb: offFb, label: "Stage 2: Backlight off (after 30s)", theme: "monochrome-off" },
    ]);
  }

  test_cat_poll_and_smeter_immunity(): void {
    this.setActiveLevels(8, 6, 10, 7);
    assert.equal(this.cat("EX19041;", { waitMs: 150 }), ""); // 15s

    // Poll CAT FA;/IF;/SM0; and vary S-meter + AF pot continuously over 33 seconds.
    for (let i = 0; i < 11; i++) {
      this.setMeters({ smeter: 20 + (i % 5) * 30 });
      this.sim.setAfPot(40 + (i % 4) * 10);
      assert.ok(this.cat("FA;", { waitMs: 60 }).startsWith("FA"));
      assert.ok(this.cat("IF;", { waitMs: 60 }).startsWith("IF"));
      assert.ok(this.cat("SM0;", { waitMs: 60 }).startsWith("SM0"));
      this.sim.stepMs(2820);
    }

    // Must still have progressed cleanly to Stage 2 Dark!
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 0);
    assert.equal(this.p8(PANEL_PWM_TMR1_CACHE), 0);

    // Explicit CAT DA write wakes immediately back to Active.
    assert.equal(this.cat("DA08061007;", { waitMs: 200 }), "");
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 10);
  }

  test_first_press_swallow_vs_stage1_passthrough_and_hardware_inputs(): void {
    this.setActiveLevels(8, 6, 10, 7);
    this.cat("FA014200000;", { waitMs: 150 });
    this.cat("MD02;", { waitMs: 150 }); // USB

    // Bind P1 [A] to TOOL:QTUNE over CAT FK01W so a blind misfire would transmit!
    this.assertCat("FK01W,MODEKEYS,SSBA,TOOL:QTUNE;", "FK01V,MODEKEYS,SSBA,TOOL:QTUNE;");

    // Configure 15 s timeout and snapshot Stage 2 Dark for fast wake-matrix checks.
    this.enterStage2Dark();
    const darkUsb = this.sim.snapshot();

    // Press [A] (bound to QTUNE) in Stage 2 Dark: wakes screen, ZERO TX!
    this.tap("A", { holdMs: 100, settleMs: 260 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    assert.equal(this.u8(MAIN_TX_RX_SEQ_STATE), 0);
    assert.equal(this.sim.status().txLed, false);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 10);

    // Stage 1 Dim pass-through: wait 16 s -> Stage 1, tap [A] wakes AND runs QTUNE!
    this.sim.stepMs(16000);
    assert.equal(this.u8(MAIN_ECO_STAGE), 1);
    this.sim.keyDown("A");
    this.waitUntil(
      () => this.u8(MAIN_ECO_STAGE) === 0 && this.u8(MAIN_TX_RX_SEQ_STATE) !== 0,
      { timeoutMs: 600 },
    );
    this.sim.keyUp("A");
    this.sim.stepMs(300);
    if (this.u8(MAIN_TX_RX_SEQ_STATE) !== 0) {
      this.tap("A", { holdMs: 100, settleMs: 400 });
    }
    assert.equal(this.u8(MAIN_TX_RX_SEQ_STATE), 0);

    // Stage 2 Dark pass-through checks: VFO dial, enc3, [PWR/LOCK], Mic PTT, DATA PTT, CW key.
    // 1. VFO dial wakes AND tunes frequency immediately!
    this.sim.restore(darkUsb);
    const freqBefore = this.cat("FA;", { waitMs: 80 });
    this.turnVfo(4, { settleMs: 200 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    assert.notEqual(this.cat("FA;", { waitMs: 80 }), freqBefore);

    // 2. RF/SQL ring (enc3) wakes!
    this.sim.restore(darkUsb);
    this.sim.turnEnc3(2);
    this.sim.stepMs(200);
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);

    // 3. [PWR/LOCK] wakes!
    this.sim.restore(darkUsb);
    this.tap("POWER", { holdMs: 80, settleMs: 200 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);

    // 4. Non-DATA Mic PTT wakes (USB and AM)!
    this.sim.restore(darkUsb);
    this.ptt(true, { data: false, settleMs: 250 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    this.ptt(false, { settleMs: 250 });

    this.sim.restore(darkUsb);
    this.cat("MD05;", { waitMs: 150 }); // AM (stock operating_mode == 4); CAT does not wake
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    this.ptt(true, { data: false, settleMs: 250 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    this.ptt(false, { settleMs: 250 });

    // 5. RTTY-L Mic PTT and DATA-U PTT keep screen dark while TX LED shines at level 7!
    this.sim.restore(darkUsb);
    this.cat("MD06;", { waitMs: 150 }); // RTTY-L (stock operating_mode == 6)
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    this.ptt(true, { data: false, settleMs: 250 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    this.ptt(false, { settleMs: 250 });

    this.cat("MD0C;", { waitMs: 150 }); // DATA-U (stock operating_mode == 9)
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    this.ptt(true, { data: true, settleMs: 300 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 0);
    assert.equal(this.p8(PANEL_PWM_TMR1_CACHE), 0);
    assert.equal(this.p8(PANEL_PWM_TMR0_CACHE), 7);
    assert.equal(this.sim.status().txLed, true);
    this.ptt(false, { data: true, settleMs: 250 });

    // 6. CW paddle keeps screen dark while TX LED shines at full user level!
    this.cat("MD03;", { waitMs: 150 }); // CW-U
    this.cat("BK1;", { waitMs: 150 }); // Break-in ON
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    this.cwKey({ dot: true, settleMs: 250 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 0);
    this.cwKey({ dot: false, settleMs: 400 });
  }

  test_safety_alarms_wake_stage2(): void {
    this.setActiveLevels(8, 6, 10, 7);

    // 1. Real HI-SWR alarm during DATA TX wakes Stage 2 Dark immediately.
    this.cat("FA014200000;", { waitMs: 150 });
    this.cat("MD0C;", { waitMs: 150 }); // DATA-U
    this.setMeters({ fwdPower: 0xc0, revPower: 0x04 });
    this.enterStage2Dark();
    const darkData = this.sim.snapshot();
    this.ptt(true, { data: true, settleMs: 250 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 2); // Good SWR stays dark
    this.setMeters({ fwdPower: 0xc0, revPower: 0xb0, settleMs: 300 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 0, "HI-SWR must wake Stage 2");
    this.setMeters({ fwdPower: 0xc0, revPower: 0x04 });
    this.ptt(false, { data: true, settleMs: 250 });

    // 2. TOT warning and APO 1-min warning flags wake Stage 2 Dark immediately.
    const alarms: readonly (readonly [string, number, number])[] = [
      ["TOT", MAIN_RX_BUSY_FLAGS, 0x04],
      ["APO", MAIN_APO_BANNER_FLAGS, 0x40],
    ];
    for (const [name, addr, mask] of alarms) {
      this.sim.restore(darkData);
      assert.equal(this.u8(MAIN_ECO_STAGE), 2, name);
      const cur = this.u8(addr);
      this.pokeMainRam(addr, new Uint8Array([cur | mask]));
      this.sim.stepMs(120);
      assert.equal(this.u8(MAIN_ECO_STAGE), 0, `${name} must wake Stage 2`);
    }
  }

  test_manual_zero_cat_da_and_ex_with_contrast_guard(): void {
    this.assertOnOperatingScreen();

    // CAT DA accepts 00 for 02-02 (Key), 02-03 (LCD), 02-04 (LED) while keeping 02-01 >= 01.
    assert.equal(this.cat("DA08000000;", { waitMs: 200 }), "");
    this.assertCat("DA;", "DA08000000;");
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE4), 0x81);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE5), 0x11);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE170), 0x07);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 0);
    assert.equal(this.p8(PANEL_PWM_TMR1_CACHE), 0);
    assert.equal(this.p8(PANEL_PWM_TMR0_CACHE), 0);

    // 02-01 Contrast = 00 MUST be rejected on both DA and EX!
    assert.equal(this.cat("DA00050505;", { waitMs: 150 }), "?;");
    assert.equal(this.cat("EX020100;", { waitMs: 150 }), "?;");

    // Manual 02-03=00 in Active mode MUST NOT swallow front-panel keys!
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    assert.equal(this.cat("FA014200000;", { waitMs: 150 }), "");
    this.tap("BAND", { holdMs: 100, settleMs: 260 });
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    this.tap("F", { holdMs: 100, settleMs: 260 });

    // CAT EX0202..0204 accept 00..15 and read back cleanly.
    assert.equal(this.cat("EX020200;", { waitMs: 150 }), "");
    assert.equal(this.cat("EX020300;", { waitMs: 150 }), "");
    assert.equal(this.cat("EX020400;", { waitMs: 150 }), "");
    this.assertCat("EX0202;", "EX020200;");
    this.assertCat("EX0203;", "EX020300;");
    this.assertCat("EX0204;", "EX020400;");
    assert.equal(this.cat("EX020407;", { waitMs: 150 }), "");
    this.assertCat("EX0204;", "EX020407;");
  }

  test_menu_1904_and_cat_ex1904_sync_wake_and_persist(): void {
    this.setActiveLevels(8, 6, 10, 7);
    assert.equal(this.cat("EX1904;"), "EX19040;");
    assert.equal(this.cat("EX19045;"), "?;");

    // Set 30 SEC (2) via CAT EX19042; -> persists immediately in FRAM
    assert.equal(this.cat("EX19042;"), "");
    assert.equal(this.cat("EX1904;"), "EX19042;");
    assert.equal(this.u8(MAIN_ECO_PRESET), 2);
    this.assertFram(FRAM_ECO_BASE, new Uint8Array([0x45, 0x02, 0x00, 0xfd]));

    // Open Menu 19-04, verify 30 SEC, edit CCW to 15 SEC, commit, and verify persistence
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e; // 18-03
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(0x9e, { editing: false });
    this.turnMulti(1); // 19-04
    const row = this.ram(0xff8cd7, 1)[0];
    const raw = this.panelRam(0xff2a8c + row * 50, 50);
    assert.deepEqual(raw.subarray(0, 5), asciiBytes("19-04"));
    assert.deepEqual(raw.subarray(15, 30), asciiBytes("ECO DIM        "));
    assert.deepEqual(raw.subarray(35, 45), asciiBytes("30 SEC    "));
    this.tap("MULTI");
    this.turnMulti(-1); // 15 SEC
    assert.deepEqual(this.panelRam(0xff2a8c + row * 50 + 35, 10), asciiBytes("15 SEC    "));
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();
    assert.equal(this.cat("EX1904;"), "EX19041;");
    assert.equal(this.u8(MAIN_ECO_PRESET), 1);

    // Dim to Stage 1 after 16 s, then write EX19040; (OFF) -> immediately wakes display!
    this.sim.stepMs(16000);
    assert.equal(this.u8(MAIN_ECO_STAGE), 1);
    assert.equal(this.cat("EX19040;", { waitMs: 200 }), "");
    assert.equal(this.u8(MAIN_ECO_PRESET), 0);
    assert.equal(this.u8(MAIN_ECO_STAGE), 0);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 10);
    this.assertWdtHealthy();
  }
}

/** Patched MAIN + Stock PANEL: zero ROM underflow, safe level 1 minimum dim. */
export class EcoDimMainOnlyMixedFlashTests extends EcoDimHelpers {
  static override readonly patches = ["key-bus", "lifecycle-bus", "menu-bus", "eco-dim"] as const;
  static override readonly stockPanel = true;

  test_patched_main_with_stock_panel_renders_level_1_without_underflow(): void {
    this.setActiveLevels(8, 6, 10, 7);
    assert.equal(this.cat("EX19041;", { waitMs: 150 }), "");
    this.sim.stepMs(31000);
    assert.equal(this.u8(MAIN_ECO_STAGE), 2);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE4), 0x81);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE5), 0x11);
    assert.equal(this.u8(MAIN_PAYLOAD_BYTE170), 0x03);

    // Stock PANEL ignores byte 170 and safely caches level 1 (never 0 / underflow!).
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 1);
    assert.equal(this.p8(PANEL_PWM_TMR1_CACHE), 1);
    assert.equal(this.p8(PANEL_PWM_TMR0_CACHE), 1);
  }
}

/** Stock MAIN + Patched PANEL: 100% stock behavior (byte 170 stays 0). */
export class EcoDimPanelOnlyMixedFlashTests extends EcoDimHelpers {
  static override readonly patches = [] as const;

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    const [, panel] = session.buildStack(["key-bus", "lifecycle-bus", "menu-bus", "eco-dim"], []);
    return [session.stockMain, panel];
  }

  test_stock_main_with_patched_panel_stays_stock(): void {
    this.assertOnOperatingScreen();
    this.setActiveLevels(8, 6, 10, 7);
    assert.equal(this.p8(PANEL_OP_BYTE170), 0x00);
    assert.equal(this.p8(PANEL_PWM_CH3_CACHE), 10);
    assert.equal(this.p8(PANEL_PWM_TMR1_CACHE), 6);
    assert.equal(this.p8(PANEL_PWM_TMR0_CACHE), 7);
  }
}
