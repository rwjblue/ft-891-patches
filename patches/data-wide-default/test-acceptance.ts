/** Acceptance tests for patches/data-wide-default on the full dual-MCU simulator. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

// Stock MAIN 01-10 DATA mode filter RAM addresses inside the 90-byte VFO record.
// 0xFF2099: data_filter_flags (bit 1 = WDH enabled)
const MAIN_DATA_WIDTH_NAR = 0xff209e;
const MAIN_DATA_WIDTH_NORM = 0xff209f;

export class DataWideDefaultAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["menu-bus", "data-wide-default"] as const;

  test_data_u_and_data_l_default_to_3000hz_with_wdh_off(): void {
    this.assertOnOperatingScreen();

    // Switch to 20 m DATA-U: WDH is OFF, NAR is OFF -> must select 3000 Hz (index 16).
    this.cat("FA014074000;MD0C;", { waitMs: 150 });
    assert.equal(this.cat("SH0;"), "SH0017;");
    assert.equal(this.dsp().widthCode[4], 16);
    this.assertRam(MAIN_DATA_WIDTH_NORM, new Uint8Array([0x10]));

    // Toggle NAR ON -> drops to stock 300 Hz (index 5); NAR OFF restores 3000 Hz (16).
    this.cat("NA01;", { waitMs: 150 });
    assert.equal(this.cat("SH0;"), "SH0006;");
    assert.equal(this.dsp().widthCode[4], 5);
    this.assertRam(MAIN_DATA_WIDTH_NAR, new Uint8Array([0x05]));

    this.cat("NA00;", { waitMs: 150 });
    assert.equal(this.cat("SH0;"), "SH0017;");
    assert.equal(this.dsp().widthCode[4], 16);

    // DATA-L also defaults to 3000 Hz.
    this.cat("MD08;", { waitMs: 150 });
    assert.equal(this.cat("SH0;"), "SH0017;");
    assert.equal(this.dsp().widthCode[4], 16);
  }

  test_cat_reset_restores_saved_normal_width_but_not_narrow(): void {
    for (const mode of ["C", "8"] as const) {
      this.cat(`FA014074000;MD0${mode};NA00;SH0010;`, { waitMs: 150 });
      this.assertRam(MAIN_DATA_WIDTH_NORM, new Uint8Array([9]));
      this.cat("SH0000;", { waitMs: 150 });
      // WDH-off alone would mask a stale 500 Hz manual setting.
      this.assertRam(MAIN_DATA_WIDTH_NORM, new Uint8Array([16]));
      assert.equal(this.cat("SH0;"), "SH0017;", `mode=${mode}`);
      assert.equal(this.dsp().widthCode[4], 16, `mode=${mode}`);
      this.cat("NA01;SH0000;", { waitMs: 150 });
      this.assertRam(MAIN_DATA_WIDTH_NAR, new Uint8Array([5]));
      assert.equal(this.dsp().widthCode[4], 5, `mode=${mode}`);
      this.cat("NA00;");
    }
  }

  test_band_change_resets_data_normal_width_to_3000hz_and_other_modes_unchanged(): void {
    // On 40 m DATA-U, modify data_normal_width via CAT SH0010; (500 Hz), then change bands.
    this.cat("BS02;MD0C;SH0010;", { waitMs: 150 });
    this.assertRam(MAIN_DATA_WIDTH_NORM, new Uint8Array([0x09]));

    // Switching away and back (without band-filters) triggers filter_reset -> resets to 0x10 (3000 Hz).
    this.cat("BS05;", { waitMs: 150 });
    this.cat("BS02;", { waitMs: 150 });
    this.assertRam(MAIN_DATA_WIDTH_NORM, new Uint8Array([0x10]));
    assert.equal(this.cat("SH0;"), "SH0017;");
    assert.equal(this.dsp().widthCode[4], 16);

    // Verify SSB (2400 Hz = index 13), CW (2400 Hz = index 15), and RTTY (500 Hz = index 9) are untouched.
    this.cat("FA014200000;MD02;", { waitMs: 150 });
    assert.equal(this.dsp().widthCode[1], 13);
    this.cat("FA014060000;MD03;", { waitMs: 150 });
    assert.equal(this.dsp().widthCode[2], 15);
    this.cat("FA014085000;MD06;", { waitMs: 150 });
    assert.equal(this.dsp().widthCode[3], 9);

    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }

  test_menu_1907_live_vfo_refresh_cat_reset_and_persistence(): void {
    // Default 7 (3000Hz)
    assert.equal(this.cat("EX1907;"), "EX19077;");
    assert.equal(this.cat("EX19078;"), "?;");

    this.cat("FA014074000;MD0C;NA00;", { waitMs: 150 });
    assert.equal(this.dsp().widthCode[4], 16); // 3000 Hz

    // Switch to 3 (1400Hz -> code 12) via CAT EX19073; -> live VFO refresh updates DSP immediately!
    assert.equal(this.cat("EX19073;", { waitMs: 200 }), "");
    assert.equal(this.cat("EX1907;"), "EX19073;");
    assert.equal(this.dsp().widthCode[4], 12);
    assert.equal(this.cat("SH0;"), "SH0013;");

    // Manual WDH=ON override (SH0110; = 500 Hz) + SH0000; reset restores 1400 Hz (12), NAR still 300 Hz (5)
    this.cat("SH0110;", { waitMs: 150 });
    assert.equal(this.dsp().widthCode[4], 9);
    this.assertRam(MAIN_DATA_WIDTH_NORM, new Uint8Array([9]));
    this.cat("SH0000;", { waitMs: 150 });
    assert.equal(this.dsp().widthCode[4], 12);
    this.assertRam(MAIN_DATA_WIDTH_NORM, new Uint8Array([12]));
    this.cat("NA01;", { waitMs: 150 });
    assert.equal(this.dsp().widthCode[4], 5);
    this.cat("NA00;", { waitMs: 150 });
    assert.equal(this.dsp().widthCode[4], 12);

    // Survives power cycle
    this.powerCycle();
    assert.equal(this.cat("EX1907;"), "EX19073;");
    assert.equal(this.dsp().widthCode[4], 12);
    this.assertWdtHealthy({ maxMainGapMs: 150, maxPanelGapMs: 25 });
  }
}
