/** Dual-MCU acceptance tests for Momentary Band Badge (band-badge). */

import assert from "node:assert/strict";
import {
  lcdRegionDiffCount,
  RadioTestCase,
  UPSTREAM_RECOMMENDED,
} from "../../tools/acceptance.ts";

const BASE = ["lifecycle-bus", "display-bus", "badge-bus", "band-badge"] as const;
const STATE = 0xff9086;

function badgeBytes(prefix: number, text: string): Uint8Array {
  return Uint8Array.from([prefix, ...Buffer.from(text, "ascii")]);
}

function containsBytes(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

const BADGE_40M = badgeBytes(0xc0, "40M");
const BADGE_30M = badgeBytes(0xc0, "30M");
const BADGE_20M = badgeBytes(0xc0, "20M");
const BADGE_GEN = badgeBytes(0xc0, "GEN");
const BADGE_10M = badgeBytes(0xc0, "10M");
const BADGE_6M = badgeBytes(0xe0, "6M ");
const BADGE_P1 = badgeBytes(0xa0, "P1 ");

const BAND_CYCLE_UP: readonly (readonly [string, Uint8Array])[] = [
  ["FA010100000;", BADGE_30M],
  ["FA014000000;", BADGE_20M],
  ["FA015000000;", BADGE_GEN],
  ["FA018068000;", badgeBytes(0xc0, "17M")],
  ["FA021000000;", badgeBytes(0xc0, "15M")],
  ["FA024890000;", badgeBytes(0xc0, "12M")],
  ["FA028000000;", BADGE_10M],
  ["FA050000000;", BADGE_6M],
  ["FA001000000;", badgeBytes(0xe0, "MW ")],
  ["FA001800000;", badgeBytes(0xc0, "160")],
  ["FA003500000;", badgeBytes(0xc0, "80M")],
  ["FA005354000;", badgeBytes(0xc0, "60M")],
  ["FA007000000;", BADGE_40M],
];

export class BandBadgeTests extends RadioTestCase {
  static override readonly patches = BASE;

  badges(): Uint8Array {
    return this.operatingPayload({ board: "panel" }).subarray(56, 100);
  }

  test_cold_boot_silent_and_cat_band_cycle_expires_cleanly(): void {
    // Cold boot must not flash a stale band badge.
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(containsBytes(this.badges(), BADGE_40M), false);

    // Step through all 13 bands via CAT BU0; and confirm every badge label.
    for (const [expectedFa, expectedBadge] of BAND_CYCLE_UP) {
      this.cat("BU0;", { waitMs: 150 });
      assert.equal(this.cat("FA;"), expectedFa, `expectedFa=${expectedFa}`);
      assert.ok(
        containsBytes(this.badges(), expectedBadge),
        `missing badge for expectedFa=${expectedFa}`,
      );
    }

    // Capture LCD with 40M badge visible, then let it expire on a stationary screen.
    const shownPayload = this.operatingPayload({ board: "panel" });
    const shownLcd = this.lcd();
    assert.ok(containsBytes(shownPayload.subarray(56, 100), BADGE_40M));
    this.advance(2300);
    const clearedPayload = this.operatingPayload({ board: "panel" });
    const clearedLcd = this.lcd();
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(containsBytes(clearedPayload.subarray(56, 100), BADGE_40M), false);
    // Only the side-badge strips should have changed on expiry.
    const totalDiff = lcdRegionDiffCount(shownLcd, clearedLcd);
    const stripDiff =
      lcdRegionDiffCount(shownLcd, clearedLcd, { region: [0, 0, 19, 40] }) +
      lcdRegionDiffCount(shownLcd, clearedLcd, { region: [141, 0, 19, 40] });
    assert.ok(totalDiff > 0, `expected totalDiff > 0, got ${totalDiff}`);
    assert.equal(totalDiff, stripDiff);
    this.assertWdtHealthy();
  }

  test_stock_band_select_suppresses_redundant_badge(): void {
    // Open stock BAND SELECT popup, turn to next band, and let it commit.
    this.tap("BAND");
    this.advance(150);
    this.turnVfo(80);
    this.advance(3200);
    this.assertOnOperatingScreen();
    assert.equal(this.cat("FA;"), "FA010100000;");
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(containsBytes(this.badges(), BADGE_30M), false);

    // Subsequent non-popup band change shows normally.
    this.cat("BU0;", { waitMs: 150 });
    assert.equal(this.cat("FA;"), "FA014000000;");
    assert.ok(containsBytes(this.badges(), BADGE_20M));
    this.assertWdtHealthy();
  }

  test_tx_clears_and_hidden_flist_expiry(): void {
    // Band change shows badge; PTT clears immediately and does not restore on RX.
    this.cat("BU0;", { waitMs: 150 });
    assert.ok(containsBytes(this.badges(), BADGE_30M));
    this.ptt(true, { settleMs: 250 });
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(containsBytes(this.badges(), BADGE_30M), false);
    this.ptt(false, { settleMs: 250 });
    assert.equal(containsBytes(this.badges(), BADGE_30M), false);

    // Hidden expiry while in F-LIST: badge must age out while off operating screen.
    this.cat("BU0;", { waitMs: 150 });
    assert.ok(containsBytes(this.badges(), BADGE_20M));
    this.tap("F");
    assert.equal(this.onOperatingScreen(), false);
    this.advance(2300);
    this.tap("CLAR");
    this.assertOnOperatingScreen();
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(containsBytes(this.badges(), BADGE_20M), false);
    this.assertWdtHealthy();
  }

  test_vfo_dial_boundary_crossing_shows_gen_and_10m(): void {
    this.cat("FA029999000;FS1;", { waitMs: 200 });
    assert.ok(containsBytes(this.badges(), BADGE_10M));
    this.advance(2300);
    assert.equal(containsBytes(this.badges(), BADGE_10M), false);

    // Tune manually across 30.000 MHz into GEN HF.
    this.turnVfo(30, { stepMs: 5, settleMs: 100 });
    assert.ok(Number.parseInt(this.cat("FA;").slice(2, 11), 10) >= 30_000_000);
    assert.ok(containsBytes(this.badges(), BADGE_GEN));

    // Wait for GEN to expire, then tune back below 30.000 MHz into 10M.
    this.advance(2300);
    assert.equal(containsBytes(this.badges(), BADGE_GEN), false);
    this.turnVfo(-30, { stepMs: 5, settleMs: 100 });
    assert.ok(Number.parseInt(this.cat("FA;").slice(2, 11), 10) < 30_000_000);
    assert.ok(containsBytes(this.badges(), BADGE_10M));
    this.assertWdtHealthy();
  }

  test_menu_edit_leaves_band_badge_working_and_menu_quiet(): void {
    this.editMenuSettingAndExit();

    // Band change with sticky radio_mode_flags == 0x02 must still display badge.
    this.cat("BU0;", { waitMs: 150 });
    assert.equal(this.cat("FA;"), "FA010100000;");
    assert.ok(containsBytes(this.badges(), BADGE_30M));

    // Active Menu (0x0a) and Menu edit (0x0e) must clear and suppress the badge.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    assert.equal(this.ram(STATE)[0], 0);
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    assert.equal(this.ram(STATE)[0], 0);
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff2023)[0], 0x02);

    // Next band change back on RX shows normally.
    this.cat("BU0;", { waitMs: 150 });
    assert.equal(this.cat("FA;"), "FA014000000;");
    assert.ok(containsBytes(this.badges(), BADGE_20M));
    this.assertWdtHealthy();
  }
}

export class BandUpDownBandBadgeTests extends RadioTestCase {
  static override readonly patches = [
    ...BASE,
    "key-bus",
    "softkey-pages",
    "dual-tx-meter",
    "swr-meter",
    "menu-bus",
    "swr-hold",
    "s-meter-hold",
  ] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;

  badges(): Uint8Array {
    return this.operatingPayload({ board: "panel" }).subarray(56, 100);
  }

  test_bandupdown_taps_and_chords_with_full_badge_stack(): void {
    // Cold boot silent even with full stack + voltmeter + P1/P2.
    assert.equal(this.ram(STATE)[0], 0);
    assert.ok(containsBytes(this.badges(), BADGE_P1));

    // Tap [BAND] up: 40M -> 30M -> 20M -> GEN (15M) -> ... -> 6M -> MW.
    for (const [expectedFa, expectedBadge] of BAND_CYCLE_UP.slice(0, 9)) {
      this.tap("BAND");
      this.advance(150);
      assert.equal(this.cat("FA;"), expectedFa, `expectedFa=${expectedFa}`);
      assert.ok(
        containsBytes(this.badges(), expectedBadge),
        `missing badge for expectedFa=${expectedFa}`,
      );
      assert.ok(containsBytes(this.badges(), BADGE_P1), `missing P1 for expectedFa=${expectedFa}`);
    }

    // [FAST]+[BAND] down from MW -> 6M -> 10M.
    this.chord("FAST", "BAND");
    this.advance(150);
    assert.equal(this.cat("FA;"), "FA050000000;");
    assert.ok(containsBytes(this.badges(), BADGE_6M));

    this.chord("FAST", "BAND");
    this.advance(150);
    assert.equal(this.cat("FA;"), "FA028000000;");
    assert.ok(containsBytes(this.badges(), BADGE_10M));

    // Let badge expire cleanly without touching P1.
    this.advance(2300);
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(containsBytes(this.badges(), BADGE_10M), false);
    assert.ok(containsBytes(this.badges(), BADGE_P1));
    this.assertWdtHealthy();
  }
}
