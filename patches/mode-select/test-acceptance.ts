/** Per-VFO sideband through the front panel, CAT and stock band records. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const GRID = 0xff2a19; // PANEL's received popup, not MAIN's outgoing buffer
const BFO = 0xff8d6c;
const MODE = 0xff8cf8;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function concatBytes(...chunks: readonly Uint8Array[]): Uint8Array {
  const total = chunks.reduce((sum, c) => sum + c.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.length;
  }
  return out;
}

function sidebandGridExpected(cursor = 1): Uint8Array {
  // PANEL marks the selected cell's length byte for reverse video.
  const cells = concatBytes(
    new Uint8Array([0x03]),
    asciiBytes("LSB  "),
    new Uint8Array([0x04]),
    asciiBytes("AUTO "),
    new Uint8Array([0x03]),
    asciiBytes("USB  "),
  );
  cells[6 * cursor] |= 0x80;
  return concatBytes(new Uint8Array([cursor, 10, 0]), asciiBytes("SSB SIDEBAND    "), cells);
}

export class SelectTests extends RadioTestCase {
  static override readonly patches = ["key-bus", "mode-select"] as const;

  mode(cursor = 0): void {
    this.longHold("BAND");
    assert.deepEqual(
      this.panelRam(GRID, 14),
      concatBytes(new Uint8Array([cursor, 7, 0]), asciiBytes("MODE SELECT")),
    );
  }

  side(cursor = 1): void {
    assert.deepEqual(this.panelRam(GRID, 37), sidebandGridExpected(cursor));
  }

  expectSsb(effective: number, options: { setting?: number } = {}): void {
    const setting = options.setting ?? 2;
    this.assertOnOperatingScreen();
    this.assertRam(BFO, new Uint8Array([0x0c | setting])); // retain DATA and RTTY
    this.assertFram(0x1ec, new Uint8Array([0x0c | setting]));
    // Only a fixed global override can disagree with the stored mode.
    if (setting === 2) {
      this.assertCat("MD0;", `MD0${effective + 1};`);
      assert.equal(this.ram(0xff2070)[0] & 15, effective);
      assert.equal(this.ram(0xff2071)[0] >> 7, effective);
    }
    assert.equal(this.dsp().rxModeName, effective === 0 ? "LSB" : "USB");
    assert.equal(this.operatingPayload({ board: "panel" })[1], effective);
    this.assertWdtHealthy();
  }

  pick(step: number, options: { fromCw?: boolean } = {}): void {
    const fromCw = options.fromCw ?? false;
    this.mode(fromCw ? 1 : 0);
    if (fromCw) {
      this.turnMulti(-1);
    }
    this.tap("MULTI");
    this.side();
    if (step) {
      this.turnMulti(step);
      this.side(1 + step);
    }
    this.tap("MULTI");
  }

  test_picker_isolated_across_bands_vfos_and_restart(): void {
    this.pick(1);
    this.expectSsb(1);
    this.cat("BS01;");
    this.assertCat("FA;", "FA003500000;");
    this.expectSsb(0);
    this.cat("BS03;");
    this.assertCat("FA;", "FA007000000;");
    for (const restart of [false, true]) {
      if (restart) {
        this.powerCycle();
      }
      this.expectSsb(1);
      this.tap("AB");
      this.expectSsb(0);
      this.tap("AB");
      this.expectSsb(1);
    }
    this.pick(0);
    this.expectSsb(0);
  }

  testDocScreenshot(): void {
    this.mode();
    const modeFb = Uint8Array.from(this.lcd());
    this.tap("MULTI");
    this.side();
    const sbFb = Uint8Array.from(this.lcd());
    this.tap("F");
    // Show non-VFO Memory -> Memory Tune USB confirmation at exact 7.000 MHz.
    this.tap("VM");
    this.pick(1);
    const mtFb = Uint8Array.from(this.lcd());
    this.captureScreenshotStrip("mode-select", [
      { fb: modeFb, label: "Mode picker" },
      { fb: sbFb, label: "SSB Sideband (LSB / AUTO / USB)" },
      { fb: mtFb, label: "Memory Tune: USB at 7.000 MHz" },
    ]);
  }

  test_cat_sideband_drives_synth_and_survives_band_recall(): void {
    for (const [band, standard] of [
      [3, 0],
      [5, 1],
    ] as const) {
      this.cat(`BS0${band};`);
      this.expectSsb(standard);
      // Same frequency, different last-written first LO reference word.
      const frequency = this.cat("FA;");
      const lo = this.ram(0xff2340, 4);
      this.cat(`MD0${2 - standard};`);
      this.expectSsb(1 - standard);
      this.assertCat("FA;", frequency);
      assert.notDeepEqual(this.ram(0xff2340, 4), lo);
    }
    this.powerCycle();
    this.expectSsb(0);
    this.cat("BS03;");
    this.expectSsb(1);
    this.cat("BS05;");
    this.expectSsb(0);
    this.pick(0);
    this.expectSsb(1);
  }

  test_only_explicit_auto_reselects_at_frequency_boundaries(): void {
    for (const [hz, standard] of [
      [5_000_000, 1],
      [5_500_000, 0],
      [10_000_000, 1],
    ] as const) {
      this.cat(`FA${String(hz - 10).padStart(9, "0")};`);
      this.turnVfo(12);
      assert.ok(Number.parseInt(this.cat("FA;").slice(2, -1), 10) > hz);
      this.expectSsb(1 - standard);
      this.cat(`FA${String(hz).padStart(9, "0")};`);
      this.pick(0);
      this.expectSsb(standard);
    }
  }

  test_fixed_bfo_is_global_until_picker_commit(): void {
    for (const fixed of [0, 1]) {
      this.cat(`EX1107${fixed};`);
      for (const band of [5, 3]) {
        this.cat(`BS0${band};`);
        this.expectSsb(1 - fixed, { setting: fixed });
      }
      this.pick(fixed ? 1 : -1);
      this.expectSsb(fixed);
    }
    this.cat("EX11070;");
    this.pick(0);
    this.expectSsb(0);
  }

  test_pitch_and_direct_flips(): void {
    // 07-11 CW FREQ DISPLAY: DIRECT or OFFSET (factory 700 Hz pitch).
    for (const offset of [0, 1]) {
      this.cat(`EX0711${offset};`);
      this.assertCat("EX0711;", `EX0711${offset};`);
      for (const [band, hz, standard] of [
        [3, 7_100_000, 0],
        [5, 14_200_000, 1],
      ] as const) {
        this.cat(`BS0${band};`);
        this.cat(`FA${String(hz).padStart(9, "0")};`);
        for (const step of [-1, 1, -1]) {
          this.pick(step);
          this.expectSsb(step > 0 ? 1 : 0);
          this.assertCat("FA;", `FA${String(hz).padStart(9, "0")};`);
        }
        const cw = hz + offset * (standard ? 700 : -700);
        this.cat("MD03;");
        for (const [step, side] of [
          [1, 1],
          [-1, 0],
          [0, standard],
        ] as const) {
          this.assertCat("FA;", `FA${String(cw).padStart(9, "0")};`);
          this.pick(step, { fromCw: true });
          this.expectSsb(side);
          this.assertCat("FA;", `FA${String(hz).padStart(9, "0")};`);
          this.cat("MD03;");
          this.assertCat("FA;", `FA${String(cw).padStart(9, "0")};`);
        }
        this.cat("MD02;");
      }
    }
  }

  test_unwind_forced_bfo_before_restoring_auto(): void {
    this.cat("EX11070;MD03;");
    this.assertCat("FA;", "FA007000700;");
    this.pick(-1, { fromCw: true });
    this.expectSsb(0);
    this.assertCat("FA;", "FA007000000;");
  }

  test_qmb_recall_sideband_picker_and_cancel(): void {
    // Store 40 m LSB at 7.123 MHz into QMB slot 0, switch VFO-A to 20 m, then recall QMB.
    this.cat("FA007123000;MD01;");
    this.longHold("QMB");
    const qmbSlotBefore = Uint8Array.from(this.fram(0x24c5, 90));
    this.cat("BS05;");
    this.tap("QMB");
    assert.ok(Boolean(this.ram(0xff8ce4)[0] & 1));
    assert.equal(this.operatingPayload({ board: "panel" })[0], 6); // QMB
    this.assertCat("FA;", "FA007123000;");
    this.assertCat("MD0;", "MD01;");

    // Cancel on SSB SIDEBAND changes nothing and stays in QMB.
    this.mode();
    this.tap("MULTI");
    this.side();
    this.turnMulti(1);
    this.side(2);
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.ok(Boolean(this.ram(0xff8ce4)[0] & 1));
    assert.equal(this.operatingPayload({ board: "panel" })[0], 6);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 0);
    assert.equal(this.dsp().rxModeName, "LSB");
    this.assertCat("MD0;", "MD01;");
    this.assertCat("FA;", "FA007123000;");

    // Confirm USB in QMB: exact same frequency (no -1.4 kHz jump), stays in QMB,
    // stored QMB FRAM slot untouched.
    this.pick(1);
    this.assertOnOperatingScreen();
    assert.ok(Boolean(this.ram(0xff8ce4)[0] & 1));
    assert.equal(this.operatingPayload({ board: "panel" })[0], 6);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    assert.equal(this.dsp().rxModeName, "USB");
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", "FA007123000;");
    this.assertFram(0x24c5, qmbSlotBefore);

    // Fixed 11-07 (LSB) does not override QMB USB, and confirming in QMB keeps 11-07 intact.
    this.cat("EX11071;");
    this.assertRam(BFO, new Uint8Array([0x0d]));
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    assert.equal(this.dsp().rxModeName, "USB");
    this.pick(0); // AUTO on 40 m -> LSB
    this.assertOnOperatingScreen();
    assert.ok(Boolean(this.ram(0xff8ce4)[0] & 1));
    assert.equal(this.operatingPayload({ board: "panel" })[0], 6);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 0);
    assert.equal(this.dsp().rxModeName, "LSB");
    this.assertCat("MD0;", "MD01;");
    this.assertCat("FA;", "FA007123000;");
    this.assertRam(BFO, new Uint8Array([0x0d]));
    this.assertFram(0x1ec, new Uint8Array([0x0d]));
    this.assertFram(0x24c5, qmbSlotBefore);

    // Power cycle reloads the original untouched QMB slot (7.123 MHz LSB).
    this.pick(1);
    this.assertCat("MD0;", "MD02;");
    this.powerCycle();
    assert.ok(Boolean(this.ram(0xff8ce4)[0] & 1));
    assert.equal(this.operatingPayload({ board: "panel" })[0], 6);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 0);
    assert.equal(this.dsp().rxModeName, "LSB");
    this.assertCat("MD0;", "MD01;");
    this.assertCat("FA;", "FA007123000;");
    this.assertFram(0x24c5, qmbSlotBefore);
    this.assertWdtHealthy();
  }

  test_memory_and_memory_tune_sideband_picker(): void {
    const ch1Before = Uint8Array.from(this.fram(0x275c, 90));

    // Enter M-CH (factory CH 001, 40 m LSB) and pick USB -> promotes cleanly to MT at exact 7.000 MHz.
    this.tap("VM");
    assert.equal(this.ram(0xff8cd0)[0], 0x40);
    assert.equal(this.operatingPayload({ board: "panel" })[0], 2); // M-CH
    this.pick(1);
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff8cd0)[0], 0x60); // MT
    assert.equal(this.operatingPayload({ board: "panel" })[0], 3); // MT
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    assert.equal(this.dsp().rxModeName, "USB");
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", "FA007000000;");
    this.assertFram(0x275c, ch1Before); // stored CH 001 untouched
    assert.equal(this.fram(0x26e1, 1)[0] & 0x0f, 1); // MT FRAM updated to USB

    // Fixed 11-07 (LSB) neither overrides MT USB nor gets overwritten on confirm in MT.
    this.cat("EX11071;");
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    assert.equal(this.dsp().rxModeName, "USB");
    this.pick(1);
    this.assertRam(BFO, new Uint8Array([0x0d]));
    this.assertFram(0x1ec, new Uint8Array([0x0d]));

    // CW <-> SSB round-trips in MT return to exact 7.000 MHz for USB, LSB, and AUTO.
    this.cat("EX07111;MD03;");
    this.assertCat("FA;", "FA006999300;");
    for (const [step, expected] of [
      [1, 1],
      [-1, 0],
      [0, 0],
    ] as const) {
      this.pick(step, { fromCw: true });
      assert.equal(this.operatingPayload({ board: "panel" })[0], 3);
      assert.equal(this.operatingPayload({ board: "panel" })[1], expected);
      assert.equal(this.dsp().rxModeName, expected === 0 ? "LSB" : "USB");
      this.assertCat("MD0;", `MD0${expected + 1};`);
      this.assertCat("FA;", "FA007000000;");
      this.cat("MD03;");
      this.assertCat("FA;", "FA006999300;");
    }
    this.assertFram(0x275c, ch1Before);

    // Tapping V/M exits MT back to untouched CH 001 (7.000 MHz LSB).
    this.tap("VM");
    assert.equal(this.ram(0xff8cd0)[0], 0x40);
    assert.equal(this.operatingPayload({ board: "panel" })[0], 2);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 0);
    this.assertCat("MD0;", "MD01;");
    this.assertCat("FA;", "FA007000000;");
    this.assertFram(0x275c, ch1Before);

    // Program CH 002 (20 m USB) -> pick LSB -> promotes to MT at exact 14.200 MHz, AUTO -> USB.
    this.cat("MW002014200000+000000200000;");
    const ch2Before = Uint8Array.from(this.fram(0x275c + 90, 90));
    this.cat("MC002;");
    assert.equal(this.operatingPayload({ board: "panel" })[0], 2);
    this.pick(-1);
    assert.equal(this.operatingPayload({ board: "panel" })[0], 3);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 0);
    assert.equal(this.dsp().rxModeName, "LSB");
    this.assertCat("MD0;", "MD01;");
    this.assertCat("FA;", "FA014200000;");
    this.assertFram(0x275c + 90, ch2Before);
    this.pick(0);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    assert.equal(this.dsp().rxModeName, "USB");
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", "FA014200000;");
    this.assertFram(0x275c + 90, ch2Before);
    this.assertWdtHealthy();
  }

  test_pms_pms_mt_and_readonly_5mhz_channels(): void {
    this.cat("MWP1L007050000+000000100000;");
    this.cat("MWP1U007250000+000000100000;");
    const p1lAddr = 0x275c + 99 * 90;
    const p1lBefore = Uint8Array.from(this.fram(p1lAddr, 90));

    // P1L direct pick -> promotes to MT at exact 7.050 MHz with P1L FRAM untouched.
    this.cat("MCP1L;");
    assert.equal(this.operatingPayload({ board: "panel" })[0], 2);
    this.pick(1);
    assert.equal(this.operatingPayload({ board: "panel" })[0], 3);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    assert.equal(this.dsp().rxModeName, "USB");
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", "FA007050000;");
    this.assertFram(p1lAddr, p1lBefore);

    // Tune 50 Hz above P1L -> enters PMS-MT (kind 5, 0xff8cd0 == 0x48).
    // Picking USB must stay in PMS-MT at exact 7.050.050 Hz (no -1.4 kHz wrap to P1U!).
    this.cat("MCP1L;");
    this.turnVfo(5);
    assert.equal(this.ram(0xff8cd0)[0], 0x48);
    assert.equal(this.operatingPayload({ board: "panel" })[0], 5); // PMS
    this.assertCat("FA;", "FA007050050;");
    this.pick(1);
    assert.equal(this.ram(0xff8cd0)[0], 0x48);
    assert.equal(this.operatingPayload({ board: "panel" })[0], 5);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    assert.equal(this.dsp().rxModeName, "USB");
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", "FA007050050;");
    this.assertFram(p1lAddr, p1lBefore);

    // AUTO in PMS-MT restores 40 m LSB at exact 7.050.050 Hz.
    this.pick(0);
    assert.equal(this.operatingPayload({ board: "panel" })[0], 5);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 0);
    assert.equal(this.dsp().rxModeName, "LSB");
    this.assertCat("MD0;", "MD01;");
    this.assertCat("FA;", "FA007050050;");
    this.assertFram(p1lAddr, p1lBefore);

    // Read-only 5 MHz channel (501 = MC118;, kind 8): choosing SSB skips SSB SIDEBAND
    // and leaves the channel untouched on USB.
    this.cat("MC118;");
    assert.equal(this.operatingPayload({ board: "panel" })[0], 8);
    const freq5m = this.cat("FA;");
    this.mode();
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    assert.equal(this.operatingPayload({ board: "panel" })[0], 8);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    assert.equal(this.dsp().rxModeName, "USB");
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", freq5m);
    this.assertWdtHealthy();
  }

  test_click_twice_and_abandon_on_usb(): void {
    this.mode();
    this.tap("MULTI");
    this.side();
    const auto = this.lcd();
    this.turnMulti(1);
    this.side(2);
    assert.notDeepEqual(auto, this.lcd());
    this.assertRam(BFO, new Uint8Array([0x0e]));
    this.tap("MULTI");
    this.expectSsb(1);
    this.powerCycle();
    this.expectSsb(1);
    this.mode();
    this.tap("F");
    this.expectSsb(1);
    this.mode();
    this.tap("MULTI", { holdMs: 80, settleMs: 100 });
    this.side();
    this.assertRam(BFO, new Uint8Array([0x0e]));
    this.tap("MULTI", { holdMs: 80 });
    this.expectSsb(0);
  }

  test_vfo_only_cw_to_ssb_and_no_early_application(): void {
    this.mode();
    this.turnVfo(20, { stepMs: 10 });
    this.assertRam(MODE, new Uint8Array([0x01]));
    this.tap("MULTI");
    this.assertCat("MD0;", "MD03;");
    this.mode(1);
    this.turnVfo(-20, { stepMs: 10 });
    this.assertRam(MODE, new Uint8Array([0]));
    this.tap("MULTI");
    this.side();
    this.assertCat("MD0;", "MD03;");
    this.turnVfo(20, { stepMs: 10 });
    this.side(2);
    this.assertRam(BFO, new Uint8Array([0x0e]));
    this.tap("MULTI");
    this.expectSsb(1);
    this.assertCat("FA;", "FA007000000;");
  }

  test_mixed_knobs_held_click_and_untouched_sideband_cancel(): void {
    this.mode();
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertCat("MD0;", "MD03;");
    this.mode(1);
    this.turnMulti(-1);
    this.longHold("MULTI", { holdMs: 1100, settleMs: 80 });
    this.side();
    this.turnVfo(-20, { stepMs: 10 });
    this.side(0);
    this.turnMulti(-1);
    this.side(2);
    this.turnMulti(1);
    this.side(0);
    this.tap("MULTI");
    this.expectSsb(0);
    this.cat("EX11070;");
    this.mode();
    this.turnMulti(1);
    this.turnMulti(-1);
    this.tap("MULTI");
    this.side();
    this.assertRam(BFO, new Uint8Array([0x0c]));
    this.tap("F");
    this.expectSsb(1, { setting: 0 });
    this.assertCat("MD0;", "MD01;");
  }

  assertListOpen(bit: number): void {
    assert.ok(Boolean(this.ram(0xff2031)[0] & bit));
  }

  test_lists_wait_for_click(): void {
    const frequency = this.cat("FA;");
    this.tap("BAND");
    this.advance(10000);
    this.assertListOpen(0x40);
    this.turnMulti(1);
    this.advance(10000);
    this.assertListOpen(0x40);
    this.assertCat("FA;", frequency);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    assert.notEqual(this.cat("FA;"), frequency);
    this.cat("BS03;");
    this.mode();
    this.turnMulti(1);
    this.advance(10000);
    this.assertListOpen(0x20);
    this.assertCat("MD0;", "MD01;");
    this.turnMulti(-1);
    this.tap("MULTI");
    this.side();
    this.advance(10000);
    this.side();
    this.turnMulti(1);
    this.advance(10000);
    this.side(2);
    this.assertCat("MD0;", "MD01;");
    this.tap("MULTI");
    this.expectSsb(1);
  }

  test_cancel_changes_nothing(): void {
    const frequency = this.cat("FA;");
    const openers: readonly (readonly [string, (key: string) => void])[] = [
      ["tap", k => this.tap(k)],
      ["longHold", k => this.longHold(k)],
    ];
    for (const [, opener] of openers) {
      for (const closer of ["F", "PTT"] as const) {
        opener("BAND");
        this.turnMulti(1);
        if (closer === "PTT") {
          this.ptt();
          this.ptt(false);
        } else {
          this.tap(closer);
        }
        this.assertOnOperatingScreen();
        this.assertCat("FA;", frequency);
        this.assertCat("MD0;", "MD01;");
      }
    }
  }

  test_band_press_accepts_like_multi(): void {
    // The list reopens on its last pick. A long press must not open MODE SELECT.
    for (const [holdMs, frequency] of [
      [100, "FA010100000;"],
      [1500, "FA014000000;"],
    ] as const) {
      this.tap("BAND");
      const start = this.ram(MODE + 1);
      this.turnVfo(20, { stepMs: 10 });
      assert.notDeepEqual(this.ram(MODE + 1), start, `holdMs=${holdMs}`);
      this.tap("BAND", { holdMs });
      this.assertOnOperatingScreen();
      this.assertCat("FA;", frequency);
    }
    this.cat("BS03;");
    this.mode();
    this.turnVfo(20, { stepMs: 10 });
    this.tap("BAND");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD03;");
    this.mode(1);
    this.turnVfo(-20, { stepMs: 10 });
    this.tap("BAND");
    this.side();
    this.assertCat("MD0;", "MD03;");
    this.turnVfo(20, { stepMs: 10 });
    this.side(2);
    this.tap("BAND");
    this.expectSsb(1);
    this.assertCat("FA;", "FA007000000;");
  }

  test_dial_needs_sixteen_counts_both_ways(): void {
    const cases: readonly (readonly [string, (key: string) => void, number])[] = [
      ["tap", k => this.tap(k), MODE + 1],
      ["longHold", k => this.longHold(k), MODE],
    ];
    for (const [name, opener, cursor] of cases) {
      this.turnVfo(7, { stepMs: 10 }); // leftovers from normal tuning
      opener("BAND");
      const start = this.ram(cursor);
      this.turnMulti(1);
      const right = this.ram(cursor);
      assert.notDeepEqual(right, start, `opener=${name}`);
      this.turnMulti(-1);
      this.assertRam(cursor, start);
      this.turnVfo(15, { stepMs: 10 });
      this.assertRam(cursor, start);
      this.turnVfo(1);
      this.assertRam(cursor, right);
      this.turnVfo(-15, { stepMs: 10 });
      this.assertRam(cursor, right);
      this.turnVfo(-1);
      this.assertRam(cursor, start);
      this.turnVfo(1);
      this.assertRam(cursor, start);
      this.tap("F");
    }
  }

  test_fast_left_spin_has_no_rebound(): void {
    // One 17-count sample. Stock keeps a leftover of 15 the wrong way.
    const cases: readonly (readonly [string, (key: string) => void, number])[] = [
      ["tap", k => this.tap(k), MODE + 1],
      ["longHold", k => this.longHold(k), MODE],
    ];
    for (const [name, opener, cursor] of cases) {
      opener("BAND");
      const start = this.ram(cursor);
      this.turnMulti(-1);
      const left = this.ram(cursor);
      assert.notDeepEqual(left, start, `opener=${name}`);
      this.turnMulti(1);
      this.sim.turnMainDial(-17, { stepMs: 0 });
      this.advance(120);
      this.assertRam(cursor, left);
      this.turnVfo(1);
      this.assertRam(cursor, left);
      this.tap("F");
    }
  }

  test_interruptions_do_not_commit(): void {
    for (const key of ["F", "PTT"] as const) {
      this.mode();
      this.tap("MULTI");
      this.turnMulti(1);
      this.side(2);
      if (key === "PTT") {
        this.ptt();
        this.ptt(false);
      } else {
        this.tap(key);
      }
      this.advance(1800);
      this.expectSsb(0);
    }
  }

  test_band_picker_and_non_ssb_confirmation(): void {
    this.tap("BAND");
    assert.deepEqual(this.panelRam(GRID + 3, 11), asciiBytes("BAND SELECT"));
    this.turnMulti(1);
    this.assertRam(MODE + 1, new Uint8Array([0x04]));
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    assert.notEqual(this.cat("FA;"), "FA007000000;");
    this.tap("BAND");
    this.turnMulti(-1);
    this.tap("MULTI");
    this.assertCat("FA;", "FA007000000;");
    this.mode();
    this.turnMulti(-2);
    this.assertRam(MODE, new Uint8Array([0x04]));
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD0D;"); // AM-N on the factory fixture
    this.assertWdtHealthy();
  }

  test_menu_edit_leaves_band_and_mode_select_working_and_guarded(): void {
    this.editMenuSettingAndExit();

    // Stock BAND SELECT (without bandupdown) must stay open and commit cleanly.
    this.tap("BAND");
    assert.deepEqual(this.panelRam(GRID + 3, 11), asciiBytes("BAND SELECT"));
    this.advance(250);
    assert.deepEqual(this.panelRam(GRID + 3, 11), asciiBytes("BAND SELECT"));
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("FA;", "FA010100000;");

    // MODE SELECT + SSB SIDEBAND must stay open and commit cleanly.
    this.cat("BS03;");
    this.pick(1);
    this.expectSsb(1);

    // Active Menu (0x0a) and Menu edit (0x0e) must not open BAND/MODE popups.
    // Exiting Menu edit directly via BAND leaves stale bit 2 set (0x06), which
    // must also keep BAND SELECT and MODE SELECT working on RX.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.tap("BAND");
    assert.equal(this.ram(0xff2031)[0] & 0x60, 0);
    if (!this.menuState().open) {
      this.longHold("F", { holdMs: 2250 });
      this.assertInMenu(null, { editing: false });
    }
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    this.tap("BAND");
    assert.equal(this.ram(0xff2031)[0] & 0x60, 0);
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff2023)[0], 0x06);

    // Even with stale bit 2 + sticky bit 1 (0x06), MODE SELECT stays open and commits.
    this.pick(0);
    this.expectSsb(0);

    // Alignment (0x80) and factory reset (0x01) still abort an open popup.
    const clean = this.sim.snapshot();
    for (const guardFlag of [0x80, 0x01]) {
      this.mode();
      this.pokeMainRam(0xff2023, new Uint8Array([guardFlag | 0x02]));
      this.advance(80);
      assert.equal(
        this.ram(0xff2031)[0] & 0x60,
        0,
        `guardFlag=0x${guardFlag.toString(16)}`,
      );
      this.sim.restore(clean);
      this.assertOnOperatingScreen();
    }

    this.assertWdtHealthy();
  }
}

/** Verify mode-select via MODS -> MODE coexists cleanly with bandupdown v3.0 (silent-band). */
export class SelectWithBandUpDownTests extends RadioTestCase {
  static override readonly patches = ["key-bus", "lifecycle-bus", "function-pages", "mode-select"] as const;
  static override readonly upstreamPatches = ["ft891_keyhook_chain", "ft891_bandupdown"] as const;

  openMods(): void {
    this.tap("F");
    for (let i = 0; i < 10; i++) {
      if (this.ram(0xff9050)[0] === 1) return;
      this.tap("F");
    }
    assert.fail("MODS page did not appear when cycling F-LIST");
  }

  test_mode_select_via_mods_with_bandupdown(): void {
    this.tap("BAND");
    this.assertOnOperatingScreen();
    this.assertCat("FA;", "FA010100000;"); // Band Up/Down v3.0 is active

    this.cat("BS03;");
    this.cat("MD01;");
    const frequency = this.cat("FA;");

    // bandupdown v3.0 suppresses stock key processing while BAND is held, so open MODE SELECT via MODS -> MODE.
    this.openMods();
    this.tap("MULTI");
    this.assertRam(MODE, new Uint8Array([0]));
    this.tap("MULTI"); // SSB opens SSB SIDEBAND
    assert.deepEqual(this.panelRam(GRID + 3, 12), asciiBytes("SSB SIDEBAND"));
    this.assertCat("FA;", frequency);
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", frequency);

    this.openMods();
    this.tap("MULTI");
    this.turnMulti(-2);
    this.assertRam(MODE, new Uint8Array([0x04]));
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD0D;");
    this.assertCat("FA;", "FA006999300;"); // pitch offset, not a band step

    const before = this.cat("FA;");
    this.tap("BAND"); // the next tap steps the band cleanly
    this.assertOnOperatingScreen();
    assert.notEqual(this.cat("FA;"), before);
    this.assertWdtHealthy();
  }

  test_menu_edit_leaves_mode_select_working_with_bandupdown(): void {
    this.editMenuSettingAndExit();
    this.cat("BS03;");
    this.cat("MD01;");
    const frequency = this.cat("FA;");

    this.openMods();
    this.tap("MULTI");
    assert.deepEqual(this.panelRam(GRID + 3, 11), asciiBytes("MODE SELECT"));
    this.advance(250);
    assert.deepEqual(this.panelRam(GRID + 3, 11), asciiBytes("MODE SELECT"));
    this.tap("MULTI");
    assert.deepEqual(this.panelRam(GRID + 3, 12), asciiBytes("SSB SIDEBAND"));
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", frequency);
    this.assertWdtHealthy();
  }
}

/** Bind & launch MODE SELECT via MODS, plain A/B/C, F+A/B/C, and F+MULTI. */
export class SelectHotkeyTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "menu-bus",
    "function-pages",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
    "band-key",
    "mode-select",
  ] as const;

  openMods(): void {
    this.tap("F");
    for (let i = 0; i < 10; i++) {
      if (this.ram(0xff9050)[0] === 1) return;
      this.tap("F");
    }
    assert.fail("MODS page did not appear when cycling F-LIST");
  }

  assertModeOpen(cursor: number): void {
    assert.deepEqual(
      this.panelRam(GRID, 14),
      concatBytes(new Uint8Array([cursor, 7, 0]), asciiBytes("MODE SELECT")),
    );
    assert.equal(this.ram(0xff9050)[0], 0); // function-pages not stuck active
  }

  assertSideOpen(cursor = 1): void {
    assert.deepEqual(this.panelRam(GRID, 37), sidebandGridExpected(cursor));
  }

  /** Press F + secondKey, then release F BEFORE secondKey. */
  chordReleaseFFirst(secondKey: string): void {
    this.sim.keyDown("F");
    this.advance(80);
    this.sim.keyDown(secondKey);
    this.advance(80);
    this.sim.keyUp("F");
    this.advance(80);
    this.sim.keyUp(secondKey);
    this.advance(160);
  }

  test_mods_grid_launch_and_sideband_pick(): void {
    // Launch MODE from MODS grid on 40 m LSB -> pick SSB -> USB.
    this.openMods();
    assert.deepEqual(
      this.panelRam(GRID + 19, 6),
      concatBytes(new Uint8Array([0x04]), asciiBytes("MODE ")),
    );
    this.tap("MULTI");
    this.assertModeOpen(0);
    this.advance(250); // stays open after MULTI release
    this.assertModeOpen(0);
    this.tap("MULTI");
    this.assertSideOpen(1);
    this.turnMulti(1);
    this.assertSideOpen(2);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD02;");
    this.assertRam(BFO, new Uint8Array([0x0e]));

    // Launch MODE from MODS while in CW -> opens on cursor 1 (CW), F cancels.
    this.cat("MD03;");
    this.openMods();
    this.tap("MULTI");
    this.assertModeOpen(1);
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD03;");
    this.assertWdtHealthy();
  }

  test_bind_and_invoke_plain_fav_and_shift_multi_with_band_key(): void {
    // CAT FK v1 discovery & eligibility across all hotkey surfaces.
    for (const dest of ["MODEKEYS,SSBA", "PAGES,P2A", "FAV,B", "MULTI,SHIFT"]) {
      this.assertCat(`FK01Q,${dest},TOOL:MODE;`, `FK01Q,${dest},TOOL:MODE,Y;`);
    }

    // 1. Plain A (softkey-pages): bind on-panel from MODS -> MODE, then invoke.
    this.openMods();
    this.longHold("A", { holdMs: 1400 });
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("MODS SSB A SAVED"));
    this.longHold("F", { holdMs: 1200 });
    this.assertOnOperatingScreen();
    this.assertSoftkeys(["MODE", "SFT", "DNF"]);

    // Invoke plain A (including a long hold of A) -> opens MODE SELECT and stays open.
    this.longHold("A", { holdMs: 1200 });
    this.assertModeOpen(0);
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD03;"); // switched to CW

    // Re-open from P2 [A] bound via CAT and cancel cleanly with F.
    this.assertCat("FK01W,PAGES,P2A,TOOL:MODE;", "FK01V,PAGES,P2A,TOOL:MODE;");
    this.chord("F", "CLAR"); // switch to Page 2
    this.assertSoftkeys(["MODE", "SCP", "MODS"]);
    this.tap("A");
    this.assertModeOpen(1); // cursor matches CW
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD03;");
    this.chord("F", "CLAR"); // back to Page 1
    this.cat("MD01;"); // back to LSB

    // 2. Shift favorite F+B (menu-favorites): bind on-panel from MODS -> MODE.
    this.openMods();
    this.chord("F", "B");
    this.assertOnOperatingScreen();
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,TOOL:MODE;");

    // Normal chord release (B up then F up): opens MODE SELECT and stays open.
    this.chord("F", "B");
    this.assertModeOpen(0);
    this.advance(250);
    this.assertModeOpen(0);
    this.tap("F");
    this.assertOnOperatingScreen();

    // Reversed chord release (F up FIRST, then B up): F release MUST NOT cancel!
    this.chordReleaseFFirst("B");
    this.assertModeOpen(0);
    this.tap("MULTI");
    this.assertSideOpen(1);
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD02;");

    // 3. Shift MULTI F+MULTI (shift-multi): bind on-panel from MODS -> MODE.
    this.openMods();
    this.chord("F", "MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:MODE;");

    // F+turn MULTI must stay a safe no-op (no TX, no mode/freq change, no popup).
    const freqBefore = this.cat("FA;");
    this.sim.keyDown("F");
    this.advance(120);
    this.turnMulti(2);
    this.sim.keyUp("F");
    this.advance(160);
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff2031)[0] & 0x60, 0);
    assert.equal(this.dsp().txActive, false);
    this.assertCat("FA;", freqBefore);
    this.assertCat("MD0;", "MD02;");

    // F+push MULTI (normal release AND F-first release) opens MODE SELECT cleanly;
    // BAND confirms cleanly even with band-key in UP-DN mode, and hold BAND still works!
    this.cat("EX19051;"); // band-key UP-DN mode
    this.assertCat("EX1905;", "EX19051;");
    this.chordReleaseFFirst("MULTI");
    this.assertModeOpen(0);
    this.turnMulti(1); // highlight CW
    this.tap("BAND"); // BAND accepts CW without stepping band
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD03;");
    this.assertCat("FA;", "FA006999300;"); // CW pitch offset only, no band step

    // Existing hold-[BAND] entry still works identically alongside hotkeys + band-key.
    this.longHold("BAND");
    this.assertModeOpen(1);
    this.tap("F");
    this.assertOnOperatingScreen();

    // TOOL:MODE hotkey (F+B) also opens SSB SIDEBAND in QMB and Memory/MT cleanly.
    this.cat("MD01;");
    this.longHold("QMB");
    this.cat("BS05;");
    this.tap("QMB");
    assert.equal(this.operatingPayload({ board: "panel" })[0], 6); // QMB
    this.chord("F", "B");
    this.assertModeOpen(0);
    this.tap("MULTI");
    this.assertSideOpen(1);
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    assert.equal(this.operatingPayload({ board: "panel" })[0], 6);
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    this.assertCat("MD0;", "MD02;");

    this.tap("VM");
    assert.equal(this.operatingPayload({ board: "panel" })[0], 2); // M-CH
    this.chord("F", "B");
    this.assertModeOpen(0);
    this.tap("MULTI");
    this.assertSideOpen(1);
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    assert.equal(this.operatingPayload({ board: "panel" })[0], 3); // MT
    assert.equal(this.operatingPayload({ board: "panel" })[1], 1);
    this.assertCat("MD0;", "MD02;");
    this.assertCat("FA;", "FA007000000;");
    this.assertWdtHealthy();
  }

  test_hotkey_guards_tx_menu_and_already_open(): void {
    this.assertCat("FK01W,MODEKEYS,SSBA,TOOL:MODE;", "FK01V,MODEKEYS,SSBA,TOOL:MODE;");
    this.assertCat("FK01W,FAV,B,TOOL:MODE;", "FK01V,FAV,B,TOOL:MODE;");
    this.assertCat("FK01W,MULTI,SHIFT,TOOL:MODE;", "FK01V,MULTI,SHIFT,TOOL:MODE;");

    // Blocked during TX (PTT active): never opens MODE SELECT.
    this.ptt(true);
    this.tap("A");
    assert.equal(this.ram(0xff2031)[0] & 0x60, 0);
    this.chord("F", "B");
    assert.equal(this.ram(0xff2031)[0] & 0x60, 0);
    this.chord("F", "MULTI");
    assert.equal(this.ram(0xff2031)[0] & 0x60, 0);
    this.ptt(false);
    this.assertOnOperatingScreen();

    // Blocked inside numbered Menu: never opens MODE SELECT.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.tap("A");
    assert.equal(this.ram(0xff2031)[0] & 0x60, 0);
    this.tap("F");
    this.assertOnOperatingScreen();

    // Still works cleanly after TX and Menu exit!
    this.tap("A");
    this.assertModeOpen(0);
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}

/** F+A/B/C and F+MULTI bind and invoke TOOL:MODE even without softkey-pages. */
export class SelectHotkeyWithoutSoftkeyPagesTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "display-bus",
    "function-pages",
    "menu-favorites",
    "shift-multi",
    "mode-select",
  ] as const;

  test_fav_and_shift_multi_without_softkey_pages(): void {
    // Open MODS -> bind MODE to F+A and F+MULTI without softkey-pages installed.
    this.tap("F");
    for (let i = 0; i < 10; i++) {
      if (this.ram(0xff9050)[0] === 1) break;
      this.tap("F");
    }
    assert.equal(this.ram(0xff9050)[0], 1);
    this.chord("F", "A");
    this.assertOnOperatingScreen();
    this.assertCat("FK01R,FAV,A;", "FK01V,FAV,A,TOOL:MODE;");

    this.tap("F");
    for (let i = 0; i < 10; i++) {
      if (this.ram(0xff9050)[0] === 1) break;
      this.tap("F");
    }
    this.chord("F", "MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:MODE;");

    // Invoke F+A -> opens MODE SELECT, cancel with F.
    this.chord("F", "A");
    assert.deepEqual(
      this.panelRam(GRID, 14),
      concatBytes(new Uint8Array([0x00, 0x07, 0x00]), asciiBytes("MODE SELECT")),
    );
    this.tap("F");
    this.assertOnOperatingScreen();

    // Invoke F+MULTI -> opens MODE SELECT, pick CW.
    this.chord("F", "MULTI");
    assert.deepEqual(
      this.panelRam(GRID, 14),
      concatBytes(new Uint8Array([0x00, 0x07, 0x00]), asciiBytes("MODE SELECT")),
    );
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertCat("MD0;", "MD03;");
    this.assertWdtHealthy();
  }
}

/** All 7 MODS tools installed: 2-page wide-box MODS grid + Page 2 MODE launch. */
export class SelectSevenToolsPaginationTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "scratch-bus",
    "display-bus",
    "menu-bus",
    "tx-bus",
    "swr-meter",
    "swr-replay",
    "function-pages",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
    "cw-decode",
    "quick-tune",
    "swr-plot",
    "profiles",
    "swr-sweep",
    "dynamic-power",
    "mode-select",
  ] as const;

  test_two_page_mods_grid_and_page2_mode_launch(): void {
    // All 7 tools counted across base (0..5) and extended (6) slot tables.
    assert.equal(this.ram(0xff9052)[0], 7);

    // Cycle F-LIST to MODS Page 1 (6 wide cells, heading "MODS1 CLAR:BIND ").
    this.tap("F");
    for (let i = 0; i < 10; i++) {
      if (this.ram(0xff9050)[0] === 1) break;
      this.tap("F");
    }
    assert.equal(this.ram(0xff9050)[0], 1);
    assert.deepEqual(
      this.panelRam(GRID, 19),
      concatBytes(new Uint8Array([0x00, 0x02, 0x00]), asciiBytes("MODS1 CLAR:BIND ")),
    );

    // Tap F advances to MODS Page 2 (cursor 6, layout 5, "MODS2 CLAR:BIND ", "MODE ").
    this.tap("F");
    assert.equal(this.ram(0xff9050)[0], 1);
    assert.equal(this.ram(0xff9051)[0], 6);
    assert.deepEqual(
      this.panelRam(GRID, 19),
      concatBytes(new Uint8Array([0x00, 0x05, 0x00]), asciiBytes("MODS2 CLAR:BIND ")),
    );
    assert.deepEqual(
      this.panelRam(GRID + 19, 6),
      concatBytes(new Uint8Array([0x04]), asciiBytes("MODE ")),
    );

    // Tap F from Page 2 advances cleanly to FUNCTION-1 and resets MODS cursor to 0.
    this.tap("F");
    assert.equal(this.ram(0xff9050)[0], 0);
    assert.equal(this.ram(0xff9051)[0], 0);
    assert.equal(this.ram(0xff8cf1)[0], 0);

    // Re-enter MODS and step past tool 5 with MULTI -> seamlessly flips to Page 2!
    for (let i = 0; i < 10; i++) {
      if (this.ram(0xff9050)[0] === 1) break;
      this.tap("F");
    }
    this.turnMulti(-1); // wrap backward from 0 -> 6 (Page 2 MODE!)
    assert.equal(this.ram(0xff9051)[0], 6);
    assert.deepEqual(
      this.panelRam(GRID, 19),
      concatBytes(new Uint8Array([0x00, 0x05, 0x00]), asciiBytes("MODS2 CLAR:BIND ")),
    );
    assert.deepEqual(
      this.panelRam(GRID + 19, 6),
      concatBytes(new Uint8Array([0x04]), asciiBytes("MODE ")),
    );

    // Launch MODE from Page 2 -> opens MODE SELECT cleanly!
    this.tap("MULTI");
    assert.equal(this.ram(0xff9050)[0], 0);
    assert.deepEqual(
      this.panelRam(GRID, 14),
      concatBytes(new Uint8Array([0x00, 0x07, 0x00]), asciiBytes("MODE SELECT")),
    );
    this.tap("F");
    this.assertOnOperatingScreen();

    // CAT FK01A enumerates all 8 actions (PAGE:MODS + 7 tools) cleanly on FAV!
    this.assertCat("FK01A,FAV,A,007;", "FK01A,FAV,A,007,TOOL:MODE,Y,008;");
    this.assertCat("FK01A,FAV,A,008;", "FK01A,FAV,A,008,END;");
    this.assertWdtHealthy();
  }
}
