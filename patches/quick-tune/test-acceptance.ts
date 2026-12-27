/** Real-firmware dual-MCU acceptance tests for patches/quick-tune. */

import assert from "node:assert/strict";
import { RadioTestCase, type FramSetupSpec } from "../../tools/acceptance.ts";

const MAIN_TX_POWER_BIAS_B_TARGET = 0xff2401;
const MAIN_TX_POWER_ALC_TARGET = 0xff2403;
const MAIN_RF_DAC_CH10_CACHE = 0xff245f;
const MAIN_PANEL_METER_MODE_BYTE = 0xff2c2e;
const MAIN_QT_ACTIVE = 0xff9034;
const MAIN_QT_TICKS = 0xff9032;
const QT_REPORT_TAG = 0x80;
const PANEL_OVERLAY_FLAGS = 0xff2962;
const PANEL_METER_MODE = 0xff2967;
const PANEL_TOP_CENTER = 0xff29f3;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function readU16BE(bytes: Uint8Array): number {
  return (bytes[0] << 8) | bytes[1];
}

function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function topCenter(testCase: RadioTestCase): string | null {
  if (testCase.panelRam(PANEL_OVERLAY_FLAGS, 1)[0] & 2) {
    return Buffer.from(testCase.panelRam(PANEL_TOP_CENTER, 10)).toString("ascii").trim();
  }
  return null;
}

export class QuickTuneAcceptanceTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "dual-tx-meter",
    "menu-bus",
    "tx-bus",
    "display-bus",
    "swr-meter",
    "quick-tune",
  ] as const;

  #mainU8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  #watchRx(ms: number): void {
    for (let i = 0; i < ms; i++) {
      this.advance(1);
      assert.equal(this.#mainU8(MAIN_QT_ACTIVE) & 3, 0);
      assert.equal(this.#mainU8(0xff2019) & 2, 0); // CW carrier source
      assert.equal(this.#mainU8(0xff2018) & 0x4f, 0); // MOX/REQ/VOX
      assert.equal(this.#mainU8(0xff201c) & 0x80, 0); // TXW
      assert.equal(this.#mainU8(0xff23fc), 0); // sequencer
    }
  }

  /** Measure actual CW bias & ALC targets via normal CW key-down. */
  #measureStockCwTargets(watts: number): readonly [number, number] {
    // A burst across the mode change can return ?; after a power cycle,
    // leaving the radio on the startup band without CW break-in.
    const pcCmd = `PC${String(watts).padStart(3, "0")};`;
    for (const command of ["FA014200000;", "MD03;", pcCmd, "BI1;"]) {
      assert.equal(this.cat(command, { waitMs: 200 }), "", command);
    }
    this.cwKey({ dot: true, settleMs: 300 });
    assert.equal(this.dsp().txActive, true);
    const bias = this.#mainU8(MAIN_TX_POWER_BIAS_B_TARGET);
    const alc = this.#mainU8(MAIN_TX_POWER_ALC_TARGET);
    this.cwKey({ dot: false, settleMs: 600 });
    assert.equal(this.dsp().txActive, false);
    return [bias, alc];
  }

  #seedCalibration(): void {
    // Seed distinct synthetic 5-point TX power calibration curves (100/50/20/10/5 W)
    // into FRAM (mapped 1:1 to 0xFF8B80+ on boot) so 5 W, 10 W, and 50 W produce
    // distinct hardware ALC & bias targets instead of erased 0xFF bytes.
    const fram = Uint8Array.from(this.sim.framBytes());
    // Each band's 15-byte entry (0xFF8BD4 + band*15 = FRAM 0x005A + band*15) stores
    // 5 triplets [bias, po_bar, alc] in descending order: 100W, 50W, 20W, 10W, 5W.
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

  test_old_chord_behaves_like_stack_without_quick_tune(): void {
    const gesture = (): readonly [Uint8Array, Uint8Array, string] => {
      this.press("F", { settleMs: 0 });
      this.#watchRx(400);
      this.press("AB", { settleMs: 0 });
      this.#watchRx(150);
      this.release("AB", { settleMs: 0 });
      this.#watchRx(80);
      this.release("F", { settleMs: 0 });
      this.#watchRx(260);
      return [Uint8Array.from(this.lcd()), Uint8Array.from(this.sim.framBytes()), this.cat("FA;FB;")];
    };

    const observed = gesture();
    const [baselineSnap] = this.session.bootSnapshot(
      QuickTuneAcceptanceTests.patches.slice(0, -1),
    );
    this.restoreBaseline(baselineSnap);
    assert.deepEqual(gesture(), observed);
  }

  test_single_press_starts_before_release_and_does_not_retrigger(): void {
    this.cat("FA014200000;MD02;");
    this.highlightMod("QTUNE");
    const before = Uint8Array.from(this.sim.framBytes());
    this.#watchRx(500); // highlighting alone is inert
    this.press("MULTI", { settleMs: 0 });
    for (let i = 0; i < 150; i++) {
      this.advance(1);
      if (this.#mainU8(MAIN_QT_ACTIVE)) break;
    }
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x03]));
    this.assertRam(0xff9050, new Uint8Array([0x00])); // MODS has relinquished input
    this.assertOnOperatingScreen();
    this.advance(1400);
    assert.equal(this.dsp().txActive, true);
    assert.ok(readU16BE(this.ram(MAIN_QT_TICKS, 2)) < 900);
    this.release("MULTI");
    assert.equal(this.dsp().txActive, true);
    this.tap("MULTI"); // a new press aborts instead of toggling back on
    assert.equal(topCenter(this), "CANCEL");
    this.#watchRx(300);
    assert.deepEqual(this.sim.framBytes(), before);
  }

  test_abort_during_opening_press_does_not_restart(): void {
    this.cat("FA014200000;MD02;");
    this.highlightMod("QTUNE");
    this.press("MULTI", { settleMs: 300 });
    assert.equal(this.dsp().txActive, true);
    const keyed = this.sim.snapshot();
    for (const action of ["dial", "F", "AB"] as const) {
      this.sim.restore(keyed);
      if (action === "dial") {
        this.turnVfo(1, { settleMs: 350 });
      } else {
        this.press(action, { settleMs: 350 });
        this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x00]));
        this.release(action);
      }
      this.#watchRx(1100);
      this.release("MULTI");
      this.#watchRx(250);
      this.assertOnOperatingScreen();
    }
  }

  test_settings_menu_cat_and_corrupt_record(): void {
    this.assertCat("EX1911;EX1912;", "EX191105;EX19126;");
    for (const invalid of ["EX19115;", "EX191104;", "EX191111;", "EX19127;"]) {
      this.assertCat(invalid, "?;");
    }
    this.assertCat("EX191110;EX19125;", "");
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x156] = 0x9e;
    fram[0x157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.assertCat("EX1911;EX1912;", "EX191110;EX19125;");
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu("18-03", { editing: false });
    const items: readonly (readonly [string, string, string])[] = [
      ["19-11", "QTUNE PWR (W)", "5"],
      ["19-12", "QTUNE TIME", "AUTO"],
    ];
    for (const [number, title, reset] of items) {
      this.turnMulti(1);
      const row = 0xff2a8c + 50 * this.ram(0xff8cd7, 1)[0];
      assert.deepEqual(
        this.panelRam(row, 30),
        asciiBytes(`${number}MODS      ${title.padEnd(15, " ")}`),
      );
      this.tap("MULTI");
      this.turnMulti(-1);
      this.tap("CLAR");
      assert.deepEqual(this.panelRam(row + 35, 10), asciiBytes(reset.padEnd(10, " ")));
      this.tap("MULTI");
    }
    this.tap("F");
    assert.equal(this.dsp().txActive, false);
    this.powerCycle();
    this.assertCat("EX1911;EX1912;", "EX191105;EX19126;");
    fram[0x5b7b] ^= 1;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.assertCat("EX1911;EX1912;", "EX191105;EX19126;");
    this.assertFram(0x5b78, fram.subarray(0x5b78, 0x5b7c));
  }

  test_fixed_setting_from_previous_version_survives_upgrade(): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    fram.set([0xa6, 8, 3, 0x7c], 0x5b78); // 2.4: 8 W, 10 s
    fram[0xe3] = 128;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.assertCat("EX1911;EX1912;", "EX191108;EX19123;");
    this.cat("FA014200000;MD02;");
    this.setMeters({ fwdPower: 100, revPower: 0 });
    this.startQuickTune();
    this.advance(1500);
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x03]));
    assert.ok(topCenter(this)?.startsWith("TUNE "));
    this.tap("MULTI");
  }

  test_configured_request_latches_both_limits(): void {
    this.#seedCalibration();
    const reference = this.#measureStockCwTargets(10);
    this.assertCat("PC050;EX191110;EX19125;", "");
    this.startQuickTune();
    assert.equal(topCenter(this), "TUNE 20s");
    this.assertCat("EX191105;EX19120;", "");
    assert.ok(readU16BE(this.ram(MAIN_QT_TICKS, 2)) > 1500);
    assert.deepEqual(
      [this.#mainU8(MAIN_TX_POWER_BIAS_B_TARGET), this.#mainU8(MAIN_TX_POWER_ALC_TARGET)],
      reference,
    );
    this.tap("MULTI", { settleMs: 400 });
    this.startQuickTune();
    assert.equal(topCenter(this), "TUNE 2s");
    this.advance(2000);
    assert.equal(topCenter(this), "TIMEOUT");
    assert.equal(this.dsp().txActive, false);
  }

  test_abort_keeps_five_watt_targets_until_rx(): void {
    this.#seedCalibration();
    const reference = this.#measureStockCwTargets(5);
    assert.notDeepEqual(reference, this.#measureStockCwTargets(50));
    this.startQuickTune();
    this.assertRam(0xff23fc, new Uint8Array([0x03]));
    const keyed = this.sim.snapshot();
    // readMainRam excludes MMIO. Locate MAIN in the in-memory RadioSim
    // snapshot, then skip its 48 KiB RAM and 4 KiB extended I/O arrays.
    const keyedBuf = Buffer.from(keyed.buffer, keyed.byteOffset, keyed.byteLength);
    const ramIdx = keyedBuf.indexOf(Buffer.from(this.ram(0xff2000, 64)));
    assert.ok(ramIdx >= 0x2000, "could not locate MAIN RAM in snapshot");
    const base = ramIdx - 0x2000;
    const phdr = base + 0xc000 + 0x1000 + (0xfffba4 - 0xfff000);
    assert.ok((keyed[phdr] & 4) !== 0);

    for (const action of ["CLAR", "old chord", "PTT", "CW", "TX-REQ"] as const) {
      this.sim.restore(keyed);
      if (action === "PTT") {
        this.sim.setPtt({ mic: true });
      } else if (action === "CW" || action === "TX-REQ") {
        this.sim.setCwKey({ dot: action === "CW", txReq: action === "TX-REQ" });
      } else {
        this.sim.keyDown(action === "old chord" ? "F" : "CLAR");
      }
      let returnedToUnlockedRx = false;
      for (let ms = 0; ms < 1000; ms++) {
        if (action === "old chord" && ms === 60) {
          this.sim.keyDown("AB");
        }
        if (ms === 150) {
          this.sim.setPtt({});
          this.sim.setCwKey({});
          if (action === "old chord") {
            this.sim.keyUp("AB");
            this.sim.keyUp("F");
          } else if (action === "CLAR") {
            this.sim.keyUp("CLAR");
          }
        }
        this.advance(1);
        const state = this.#mainU8(0xff23fc);
        const gate = this.sim.snapshot()[phdr] & 4;
        const tx = this.#mainU8(0xff2011) & 0x80;
        const flags = this.#mainU8(MAIN_QT_ACTIVE);
        if (state || gate || tx) {
          const targets: readonly [number, number] = [
            this.#mainU8(MAIN_TX_POWER_BIAS_B_TARGET),
            this.#mainU8(MAIN_TX_POWER_ALC_TARGET),
          ];
          assert.deepEqual(
            targets,
            reference,
            `[${action}] ms=${ms} state=${state} gate=${gate}`,
          );
          if ((flags & 1) === 0) {
            assert.ok((flags & 2) !== 0, `[${action}] ms=${ms} state=${state} gate=${gate}`);
          }
        }
        if (ms === 120) {
          assert.equal(flags & 1, 0, `[${action}]`);
          if (action === "PTT" || action === "CW") {
            assert.ok(gate !== 0, `[${action}]`);
          }
        }
        if (ms > 250 && !(state || gate || tx || flags)) {
          returnedToUnlockedRx = true;
          break;
        }
      }
      assert.ok(returnedToUnlockedRx, `[${action}] did not return to unlocked RX`);
    }
  }

  test_split_keeps_rx_record_and_returns_to_rx_frequency(): void {
    for (const command of ["FA014200000;", "MD02;", "FB014100000;", "ST1;"]) {
      assert.equal(this.cat(command, { waitMs: 150 }), "", command);
    }
    const rx = Uint8Array.from(this.ram(0xff20ca, 90));
    assert.notDeepEqual(rx, this.ram(0xff2124, 90));
    this.startQuickTune();
    assert.equal(this.dsp().txActive, true);
    this.assertRam(0xff20ca, rx);
    this.tap("CLAR");
    assert.equal(this.cat("FA;"), "FA014200000;");
    assert.equal(this.cat("FB;"), "FB014100000;");
    assert.equal(this.cat("ST;"), "ST1;");
    this.assertRam(0xff20ca, rx);
    // Stock tasks alternate both buffers in SPLIT. Sample when RX is selected.
    this.waitUntil(
      () => (this.#mainU8(0xff2012) & 8) === 0 && bytesEqual(this.ram(0xff2070, 90), rx),
      { pollMs: 1, timeoutMs: 100 },
    );
  }

  test_5w_cw_carrier_swr_meter_zero_atas_bias_and_zero_fram_writes(): void {
    this.assertOnOperatingScreen();
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.#mainU8(MAIN_QT_ACTIVE), 0);

    this.#seedCalibration();

    // Reference stock 5 W vs 10 W vs 50 W CW power targets on 20 m
    const [refBias5w, refAlc5w] = this.#measureStockCwTargets(5);
    const [refBias10w, refAlc10w] = this.#measureStockCwTargets(10);
    const [refBias50w, refAlc50w] = this.#measureStockCwTargets(50);
    assert.notDeepEqual([refBias5w, refAlc5w], [refBias10w, refAlc10w]);
    assert.notDeepEqual([refBias5w, refAlc5w], [refBias50w, refAlc50w]);

    // Configure USB at 50 W with PO meter (0), then snapshot full 32 KiB FRAM.
    // Send commands separately across the mode change: a multi-command CAT
    // burst can return ?; depending on stock CAT task phase alignment.
    for (const command of ["FA014200000;", "MD02;", "PC050;", "MS0;"]) {
      assert.equal(this.cat(command, { waitMs: 200 }), "", command);
    }
    assert.equal(this.cat("MD0;"), "MD02;");
    assert.equal(this.cat("PC;"), "PC050;");
    assert.equal(this.cat("MS;"), "MS0;");
    // Stock F-LIST navigation saves the last real page. Snapshot after it.
    const popup = this.panelRam(0xff2965, 1)[0];
    this.highlightMod("QTUNE");
    const framBefore = Uint8Array.from(this.fram(0, 0x8000));
    const writesBefore = this.sim.status().framWriteCount;

    // Feed synthetic forward/reflected power so SWR & PO bars are non-zero
    this.setMeters({ fwdPower: 0x80, revPower: 0x18 });

    this.tap("MULTI", { settleMs: 350 });

    assert.equal(this.#mainU8(MAIN_QT_ACTIVE), 3);
    assert.equal(this.dsp().txActive, true);
    assert.equal(this.dsp().txModeName, "CW-U");
    assert.equal(this.sim.status().txLed, true);

    // Effective power targets MUST match 5 W CW (NOT 10 W and NOT 50 W!)
    const qtBias = this.#mainU8(MAIN_TX_POWER_BIAS_B_TARGET);
    const qtAlc = this.#mainU8(MAIN_TX_POWER_ALC_TARGET);
    assert.equal(qtBias, refBias5w);
    assert.equal(qtAlc, refAlc5w);

    // ATAS motor voltage DAC MUST stay 0 (0 V DC on SO-239 coax!)
    assert.equal(this.#mainU8(MAIN_RF_DAC_CH10_CACHE), 0);

    // Primary meter badge forced to SWR (low nibble == 2) + dual-tx-meter auto-pairs PO!
    const meterMode = this.#mainU8(MAIN_PANEL_METER_MODE_BYTE);
    assert.equal(meterMode & 0x0f, 2);
    assert.equal(this.panelRam(0xff2967, 1)[0] & 15, 2);
    assert.equal(this.panelRam(0xff2965, 1)[0], popup);
    this.assertDualTxMeter("PO", { minBar: 1 });
    assert.equal(topCenter(this), "AUTO 10s");

    // Tap any front-panel key ([F]) -> instant abort with NO F-LIST popup!
    this.tap("F", { settleMs: 350 });
    assert.equal(this.#mainU8(MAIN_QT_ACTIVE), 0);
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.sim.status().txLed, false);
    this.assertOnOperatingScreen();

    // Mode, power, meter, and full 32 KiB FRAM must be completely untouched
    assert.equal(this.cat("MD0;"), "MD02;");
    assert.equal(this.cat("PC;"), "PC050;");
    assert.equal(this.cat("MS;"), "MS0;");
    assert.deepEqual(this.fram(0, 0x8000), framBefore);
    assert.equal(this.sim.status().framWriteCount, writesBefore);
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }

  test_aborts_on_vfo_dial_spin_ptt_and_ten_second_timeout(): void {
    this.cat("FA014200000;MD02;PC050;", { waitMs: 200 });

    // 1. VFO dial spin aborts immediately
    this.startQuickTune();
    assert.equal(this.dsp().txActive, true);
    this.turnVfo(1, { stepMs: 60, settleMs: 350 });
    assert.equal(this.#mainU8(MAIN_QT_ACTIVE), 0);
    assert.equal(this.dsp().txActive, false);
    assert.equal(topCenter(this), "CANCEL");

    // 2. Mic PTT aborts Quick Tune cleanly
    this.startQuickTune();
    assert.equal(this.dsp().txActive, true);
    this.ptt(true, { settleMs: 250 });
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x02]));
    assert.equal(this.sim.status().txLed, true);
    assert.equal(this.dsp().txActive, true);
    assert.equal(topCenter(this), "INTERRUPT");
    this.ptt(false, { settleMs: 350 });
    assert.equal(this.dsp().txActive, false);

    // 3. Hard 10-second auto-stop timer drops TX without any user input
    this.startQuickTune();
    assert.equal(this.dsp().txActive, true);
    this.advance(5000);
    assert.equal(this.#mainU8(MAIN_QT_ACTIVE), 3);
    assert.equal(this.dsp().txActive, true);
    assert.equal(topCenter(this), "AUTO 5s");
    this.advance(4000);
    assert.equal(topCenter(this), "AUTO 1s");
    assert.equal(this.dsp().txActive, true);
    this.advance(850);
    assert.equal(this.#mainU8(MAIN_QT_ACTIVE), 0);
    assert.equal(topCenter(this), "TIMEOUT");
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.sim.status().txLed, false);
    this.advance(1500);
    assert.equal(topCenter(this), null);
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }

  test_high_swr_abort_and_stock_warning_priority(): void {
    this.cat("FA014200000;MD02;");
    this.setMeters({ fwdPower: 100, revPower: 10 });
    this.startQuickTune();
    this.setMeters({ fwdPower: 100, revPower: 90, settleMs: 150 });
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x00]));
    this.waitUntil(() => topCenter(this) === "STOPPED", {
      timeoutMs: 200,
      pollMs: 10,
      description: "Quick Tune STOPPED notice after Hi-SWR abort",
    });
    assert.equal(topCenter(this), "STOPPED");
    assert.equal(this.dsp().txActive, false);

    // With no remaining RF, the genuine Hi-SWR flag can clear before the
    // 50 ms screen task can sample it. Hold just that stock latch in the
    // simulator while the stop notice is pending and let stock draw it.
    const flags = 0xff2013;
    for (let i = 0; i < 180; i++) {
      this.pokeMainRam(flags, new Uint8Array([this.#mainU8(flags) | 0x10]));
      this.advance(1);
      if (topCenter(this) === "Hi-SWR") break;
    }
    assert.equal(topCenter(this), "Hi-SWR");
    assert.ok((this.ram(MAIN_QT_TICKS, 1)[0] & QT_REPORT_TAG) !== 0);
    this.advance(1600);
    assert.equal(topCenter(this), null);
  }

  test_out_of_band_and_menu_screen_reject_tx(): void {
    // 1. Out-of-band (15.000 MHz WWV) must reject cleanly with zero TX
    let established = false;
    for (let i = 0; i < 5; i++) {
      this.cat("MD02;", { waitMs: 150 });
      this.cat("FA015000000;", { waitMs: 150 });
      if (this.cat("FA;MD0;") === "FA015000000;MD02;") {
        established = true;
        break;
      }
    }
    assert.ok(established, "Could not establish FA015000000;MD02;");
    this.highlightMod("QTUNE");
    this.press("MULTI", { settleMs: 0 });
    this.#watchRx(200);
    this.release("MULTI", { settleMs: 0 });
    this.#watchRx(300);
    this.assertOnOperatingScreen();
    assert.equal(this.#mainU8(MAIN_QT_ACTIVE), 0);
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.sim.status().txLed, false);

    // 2. Inside numbered Menu (in-band 14.200 MHz) must not start TX
    this.cat("FA014200000;MD02;", { waitMs: 200 });
    this.longHold("F", { holdMs: 2200, settleMs: 200 });
    this.assertInMenu();
    this.chord("F", "AB", { settleMs: 250 });
    assert.equal(this.#mainU8(MAIN_QT_ACTIVE), 0);
    assert.equal(this.dsp().txActive, false);
    if (!this.onOperatingScreen()) {
      this.tap("F", { settleMs: 200 });
    }
    this.assertOnOperatingScreen();
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }
}

export class QuickTuneStockPanelTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "tx-bus",
    "display-bus",
    "swr-meter",
    "quick-tune",
  ] as const;

  test_countdown_keeps_swr_visible_through_low_reading_then_restores_display(): void {
    this.cat("FA014200000;MD02;MS0;");
    this.assertCat("EX19123;", ""); // fixed 10 s
    const idleLcd = Uint8Array.from(this.lcd());
    this.setMeters({ fwdPower: 100, revPower: 18 });
    this.highlightMod("QTUNE");
    this.assertRam(MAIN_QT_TICKS, new Uint8Array([0x00, 0x00]));
    const writes = this.sim.status().framWriteCount;
    this.tap("MULTI", { settleMs: 350 });
    assert.equal(topCenter(this), "TUNE 10s");
    assert.equal(this.panelRam(PANEL_METER_MODE, 1)[0] & 0x1f, 0x12);
    this.setMeters({ fwdPower: 100, revPower: 0, settleMs: 200 });
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x03]));
    this.setMeters({ fwdPower: 100, revPower: 18, settleMs: 2850 });
    assert.equal(topCenter(this), "TUNE 7s");
    assert.equal(this.panelRam(PANEL_METER_MODE, 1)[0] & 0x1f, 0x12);
    this.tap("CLAR", { settleMs: 350 });
    assert.equal(topCenter(this), "CANCEL");
    this.advance(1600);
    assert.equal(topCenter(this), null);
    assert.deepEqual(this.lcd(), idleLcd);
    assert.equal(this.sim.status().framWriteCount, writes);
  }

  test_power_cycle_clears_recent_stop_without_restart(): void {
    this.cat("FA014200000;MD02;");
    this.startQuickTune();
    this.tap("CLAR", { settleMs: 350 });
    assert.equal(topCenter(this), "CANCEL");
    this.powerCycle();
    this.assertRam(MAIN_QT_TICKS, new Uint8Array([0x00, 0x00]));
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x00]));
    assert.equal(this.dsp().txActive, false);
    assert.equal(topCenter(this), null);
  }
}

export class QuickTuneAutoTests extends RadioTestCase {
  static override readonly patches = QuickTuneStockPanelTests.patches;
  static readonly AUTO = 0xff9580;

  static override stackFramSetup(): FramSetupSpec {
    return {
      tag: "qtune-auto-unity",
      transform(fram: Uint8Array): void {
        fram[0xe3] = 128; // synthetic unity correction on 20 m
      },
    };
  }

  #startAuto(reverse = 20): void {
    this.cat("FA014200000;MD02;");
    this.setMeters({ fwdPower: 100, revPower: reverse });
    this.startQuickTune();
    assert.equal(topCenter(this), "AUTO 10s");
    this.assertRam(0xff243b, new Uint8Array([100, reverse]));
    this.assertRam(QuickTuneAutoTests.AUTO, new Uint8Array([0x01]));
  }

  test_startup_then_fifty_full_low_intervals_on_two_requests(): void {
    this.#startAuto();
    for (let attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        this.startQuickTune();
      }
      this.assertRam(QuickTuneAutoTests.AUTO + 7, new Uint8Array([0x00])); // still in startup
      const writes = this.sim.status().framWriteCount;
      this.waitUntil(() => this.ram(QuickTuneAutoTests.AUTO + 7, 1)[0] === 1, {
        pollMs: 1,
        timeoutMs: 700,
      });
      this.assertRam(QuickTuneAutoTests.AUTO + 8, new Uint8Array([15, 15]));
      this.advance(490);
      this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x03]));
      this.advance(160);
      assert.equal(this.dsp().txActive, false);
      assert.equal(topCenter(this), "STABLE");
      assert.equal(this.sim.status().framWriteCount, writes);
    }
  }

  test_fresh_pairs_and_gaps_not_meter_zeros(): void {
    this.#startAuto(50); // flat 3:1
    this.advance(1100);
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x03]));
    this.assertRam(QuickTuneAutoTests.AUTO + 8, new Uint8Array(2));
    const badPairs: readonly (readonly [number, number])[] = [
      [9, 0],
      [255, 0],
      [100, 21],
      [60, 0],
    ];
    for (const [forward, reverse] of badPairs) {
      // A good dip, followed by a weak, clipped, >1.5 or collapsed pair.
      this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 450 });
      this.assertRam(QuickTuneAutoTests.AUTO + 8, new Uint8Array([15, 15]));
      this.setMeters({ fwdPower: forward, revPower: reverse, settleMs: 60 });
      this.assertRam(0xff243b, new Uint8Array([forward, reverse]));
      this.assertRam(QuickTuneAutoTests.AUTO + 8, new Uint8Array(2));
      this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x03]));
    }
    // Zero reflected is legitimate with fresh, strong forward input.
    this.setMeters({ fwdPower: 100, revPower: 0, settleMs: 650 });
    assert.equal(topCenter(this), "STABLE");
  }

  test_drift_restarts_window_and_cat_edit_applies_next_time(): void {
    this.#startAuto(50);
    this.assertCat("EX19123;", "");
    this.advance(500);
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 350 });
    this.setMeters({ fwdPower: 100, revPower: 0, settleMs: 300 });
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x03]));
    this.assertRam(QuickTuneAutoTests.AUTO + 8, new Uint8Array([10, 10]));
    this.advance(350);
    assert.equal(topCenter(this), "STABLE");
    this.startQuickTune();
    this.advance(1200);
    assert.ok(topCenter(this)?.startsWith("TUNE "));
    this.tap("MULTI");
  }

  testDocScreenshot(): void {
    this.#startAuto(20);
    const tuneFb = Uint8Array.from(this.lcd());
    this.waitUntil(() => topCenter(this) === "STABLE", {
      timeoutMs: 2500,
      pollMs: 20,
      description: "Quick Tune STABLE centered toast",
    });
    assert.equal(this.dsp().txActive, false);
    const stableFb = Uint8Array.from(this.lcd());
    this.captureScreenshotStrip("quick-tune", [
      { fb: tuneFb, label: "Active 5W CW tune (AUTO 10s)" },
      { fb: stableFb, label: "Auto-stopped (STABLE)" },
    ]);
  }
}

export class QuickTuneSweepStackTests extends RadioTestCase {
  static override readonly patches = [
    ...QuickTuneStockPanelTests.patches,
    "menu-favorites",
    "profiles",
    "dual-tx-meter",
    "scratch-bus",
    "swr-replay",
    "swr-sweep",
  ] as const;

  test_tune_feedback_coexists_with_profiles_and_does_not_leak_into_sweep(): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0xe3] = 128; // synthetic SWR scale, not a calibration recommendation
    fram.set([0x46, 0xcf, 0x84, 0xca], 0x5800); // FAV B = 16-01 HF SSB PWR
    this.sim.loadFram(fram);
    this.powerCycle();
    this.openProfiles();
    this.longHold("MULTI");
    this.assertSubLine("SAVED  P1:SSB", { board: "panel" });
    // Order and verify the setup after saving the profile.
    this.cat("FA014200000;", { waitMs: 200 });
    this.cat("MD02;MS0;");
    assert.equal(this.cat("FA;"), "FA014200000;");
    this.setMeters({ fwdPower: 100, revPower: 18 });
    this.startQuickTune();
    assert.equal(topCenter(this), "AUTO 10s");
    this.assertDualTxMeter("PO", { minBar: 1 });
    this.tap("CLAR", { settleMs: 180 });
    assert.equal(topCenter(this), "CANCEL");
    this.chord("F", "B", { settleMs: 150 });
    this.assertToast("HF SSB PWR", { board: "panel" });
    assert.ok((this.ram(MAIN_QT_TICKS, 1)[0] & QT_REPORT_TAG) !== 0);
    assert.equal(topCenter(this), null); // Favorites takes priority over a pending notice
    this.tap("F"); // dismiss Favorites without editing a setting
    assert.equal(this.cat("FA;"), "FA014200000;");
    this.highlightMod("SWEEP");
    this.press("MULTI", { settleMs: 110 });
    this.release("MULTI", { settleMs: 1 });
    this.waitUntil(() => this.ram(MAIN_QT_ACTIVE, 1)[0] === 0x07, { pollMs: 2 });
    assert.equal(this.ram(MAIN_QT_TICKS, 1)[0] & QT_REPORT_TAG, 0);
    this.waitUntil(() => this.ram(0xff9092, 1)[0] === 0x08, { timeoutMs: 12000 });
    this.advance(250);
    assert.deepEqual(this.panelRam(0xff2a1b, 5), asciiBytes("SPLT1")); // Sweep review
    this.assertRam(MAIN_QT_ACTIVE, new Uint8Array([0x00]));
    this.assertRam(MAIN_QT_TICKS, new Uint8Array([0x00, 0x00]));
    assert.equal(this.dsp().txActive, false);
    this.tap("F"); // review -> MODS
    assert.deepEqual(this.panelRam(0xff2a1c, 4), asciiBytes("MODS"));
    this.longHold("F");
    this.assertOnOperatingScreen();
    assert.equal(topCenter(this), null);
  }
}
