/** Acceptance tests for patches/band-filters on the full dual-MCU simulator. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

// Stock MAIN 01-10 per-band SSB IF width byte inside the 90-byte VFO record (0xff2070..0xff20c9).
const MAIN_SSB_WIDTH_NORM = 0xff2081;

export class BandFiltersAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["menu-bus", "band-filters"] as const;

  test_filters_and_dsp_preserved_independently_across_band_changes(): void {
    this.assertOnOperatingScreen();

    // Select 40 m (band 02) in USB and dial in custom IF width, IF shift, DNR, and Contour.
    this.cat("BS02;");
    this.cat("MD02;"); // USB
    this.cat("SH0010;"); // IF width index 10 (0x09 in 0xff2081)
    this.cat("IS01+0200;"); // IF shift ON, +200 Hz
    this.cat("NR01;"); // DNR ON
    this.cat("RL008;"); // DNR level 8
    this.cat("CO000001;"); // Contour ON

    this.assertRam(MAIN_SSB_WIDTH_NORM, new Uint8Array([0x09]));
    assert.equal(this.cat("IS0;"), "IS01+0200;");
    assert.equal(this.cat("NR0;"), "NR01;");
    assert.equal(this.cat("RL0;"), "RL008;");
    assert.equal(this.cat("CO00;"), "CO000001;");
    assert.equal(this.dsp().dnrLevel, 8);

    // Switch to 20 m (band 05) — 20 m starts with its own clean defaults.
    this.cat("BS05;");
    assert.equal(this.cat("IS0;"), "IS00+0000;");
    assert.equal(this.cat("NR0;"), "NR00;");
    assert.equal(this.cat("CO00;"), "CO000000;");

    // Return to 40 m (band 02) — all filter & DSP settings must still be intact!
    this.cat("BS02;");
    this.assertRam(MAIN_SSB_WIDTH_NORM, new Uint8Array([0x09]));
    assert.equal(this.cat("IS0;"), "IS01+0200;");
    assert.equal(this.cat("NR0;"), "NR01;");
    assert.equal(this.cat("RL0;"), "RL008;");
    assert.equal(this.cat("CO00;"), "CO000001;");
    assert.equal(this.dsp().dnrLevel, 8);
  }

  test_filters_preserved_across_ab_swap_and_power_cycle(): void {
    this.cat("BS02;");
    this.cat("MD02;");
    this.cat("IS01-0160;");
    this.cat("NR01;");
    this.cat("RL006;");

    // Swap VFO A <-> VFO B via front-panel [A/B] button and swap back.
    this.tap("AB");
    this.tap("AB");
    assert.equal(this.cat("IS0;"), "IS01-0160;");
    assert.equal(this.cat("NR0;"), "NR01;");
    assert.equal(this.cat("RL0;"), "RL006;");

    // Power cycle and verify the FRAM band record restores intact.
    this.powerCycle();
    assert.equal(this.cat("IS0;"), "IS01-0160;");
    assert.equal(this.cat("NR0;"), "NR01;");
    assert.equal(this.cat("RL0;"), "RL006;");
  }

  test_clarifier_stays_isolated_per_band(): void {
    this.cat("BS02;");
    this.cat("CF010;"); // Enable RX Clarifier on 40 m
    assert.equal(this.cat("CF0;"), "CF010;");

    // Switch to 20 m: Clarifier should NOT bleed onto 20 m.
    this.cat("BS05;");
    assert.equal(this.cat("CF0;"), "CF000;");

    // Switch back to 40 m: Clarifier is restored ON.
    this.cat("BS02;");
    assert.equal(this.cat("CF0;"), "CF010;");
  }

  test_menu_1906_sft_wdh_and_off_modes_with_persistence(): void {
    // Default 2 (ALL)
    assert.equal(this.cat("EX1906;"), "EX19062;");
    assert.equal(this.cat("EX19063;"), "?;");

    // Mode 1 (SFT+WDH): keeps IF WIDTH + IF SHIFT on 40 m, resets DNR/Contour/Clarifier
    assert.equal(this.cat("EX19061;"), "");
    this.powerCycle();
    assert.equal(this.cat("EX1906;"), "EX19061;");
    this.cat("BS02;MD02;SH0010;IS01+0200;NR01;RL008;CO000001;CF010;", { waitMs: 150 });
    this.cat("BS05;", { waitMs: 150 });
    this.cat("BS02;", { waitMs: 150 });
    this.assertRam(MAIN_SSB_WIDTH_NORM, new Uint8Array([0x09]));
    assert.equal(this.cat("IS0;"), "IS01+0200;");
    assert.equal(this.cat("NR0;"), "NR00;");
    assert.equal(this.cat("CO00;"), "CO000000;");
    assert.equal(this.cat("CF0;"), "CF000;");

    // Mode 0 (OFF): stock filter_reset clears IF SHIFT + IF WIDTH too
    assert.equal(this.cat("EX19060;"), "");
    this.cat("BS02;MD02;SH0010;IS01+0200;", { waitMs: 150 });
    this.cat("BS05;", { waitMs: 150 });
    this.cat("BS02;", { waitMs: 150 });
    assert.equal(this.cat("IS0;"), "IS00+0000;");
    this.assertRam(MAIN_SSB_WIDTH_NORM, new Uint8Array([0x0d])); // stock SSB 2400 Hz
    this.assertWdtHealthy();
  }
}
