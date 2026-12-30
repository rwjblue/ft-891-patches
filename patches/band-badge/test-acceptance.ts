/** Dual-MCU acceptance tests for Momentary Band Badge (band-badge). */

import assert from "node:assert/strict";
import {
  lcdRegionDiffCount,
  RadioTestCase,
  UPSTREAM_RECOMMENDED,
} from "../../tools/acceptance.ts";

const BASE = ["lifecycle-bus", "display-bus", "band-badge"] as const;
const STATE = 0xff9086;
const PANEL_OVERLAY_FLAGS = 0xff2962;
const PANEL_TOP_CENTER = 0xff29f3;

const BAND_CYCLE_UP: readonly (readonly [string, string])[] = [
  ["FA010100000;", "   30M    "],
  ["FA014000000;", "   20M    "],
  ["FA015000000;", "   GEN    "],
  ["FA018068000;", "   17M    "],
  ["FA021000000;", "   15M    "],
  ["FA024890000;", "   12M    "],
  ["FA028000000;", "   10M    "],
  ["FA050000000;", "    6M    "],
  ["FA001000000;", "    MW    "],
  ["FA001800000;", "   160M   "],
  ["FA003500000;", "   80M    "],
  ["FA005354000;", "   60M    "],
  ["FA007000000;", "   40M    "],
];

function topCenterRaw(testCase: RadioTestCase): string | null {
  if ((testCase.panelRam(PANEL_OVERLAY_FLAGS, 1)[0] & 2) !== 0) {
    return Buffer.from(testCase.panelRam(PANEL_TOP_CENTER, 10)).toString("ascii");
  }
  return null;
}

export class BandBadgeTests extends RadioTestCase {
  static override readonly patches = BASE;

  test_cold_boot_silent_and_cat_band_cycle_expires_cleanly(): void {
    // Cold boot must not flash a stale band toast.
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);

    // Step through all 13 bands via CAT BU0; and confirm every centered 10-char toast.
    for (const [expectedFa, expectedToast] of BAND_CYCLE_UP) {
      this.cat("BU0;", { waitMs: 150 });
      assert.equal(this.cat("FA;"), expectedFa, `expectedFa=${expectedFa}`);
      assert.equal(
        topCenterRaw(this),
        expectedToast,
        `toast mismatch for expectedFa=${expectedFa}`,
      );
    }

    // Side-badge slots must remain untouched (band-badge no longer uses badge-bus).
    const shownPayload = this.operatingPayload({ board: "panel" });
    const shownLcd = this.lcd();
    assert.equal(topCenterRaw(this), "   40M    ");
    assert.deepEqual(shownPayload.subarray(56, 76), new Uint8Array(20));

    // Let toast expire on a stationary screen and confirm clean restore.
    this.advance(2300);
    const clearedLcd = this.lcd();
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);
    const totalDiff = lcdRegionDiffCount(shownLcd, clearedLcd);
    const stripDiff =
      lcdRegionDiffCount(shownLcd, clearedLcd, { region: [0, 0, 19, 40] }) +
      lcdRegionDiffCount(shownLcd, clearedLcd, { region: [141, 0, 19, 40] });
    assert.ok(totalDiff > 0, `expected totalDiff > 0, got ${totalDiff}`);
    assert.equal(stripDiff, 0, "centered toast expiry must not touch side-badge strips");
    this.assertWdtHealthy();
  }

  test_stock_band_select_shows_centered_toast_on_commit_and_quiet_on_cancel(): void {
    // Open stock BAND SELECT popup, turn to next band, and let it commit.
    this.tap("BAND");
    this.advance(150);
    this.turnVfo(80);
    this.waitUntil(() => this.onOperatingScreen(), {
      timeoutMs: 4000,
      description: "stock BAND SELECT to commit and return to operating screen",
    });
    this.advance(100);
    assert.equal(this.cat("FA;"), "FA010100000;");
    assert.ok(this.ram(STATE)[0] > 0);
    assert.equal(topCenterRaw(this), "   30M    ");

    // Let 30M toast expire cleanly.
    this.advance(2300);
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);

    // Open BAND SELECT and cancel on the same band: must stay quiet.
    this.tap("BAND");
    this.advance(150);
    this.tap("CLAR");
    this.assertOnOperatingScreen();
    this.advance(100);
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);
    this.assertWdtHealthy();
  }

  test_tx_and_flist_clear_immediately(): void {
    // Band change shows toast; PTT clears immediately and does not restore on RX.
    this.cat("BU0;", { waitMs: 150 });
    assert.equal(topCenterRaw(this), "   30M    ");
    this.ptt(true, { settleMs: 250 });
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);
    this.ptt(false, { settleMs: 250 });
    assert.equal(topCenterRaw(this), null);

    // Opening F-LIST clears the active toast immediately so it does not linger on return.
    this.cat("BU0;", { waitMs: 150 });
    assert.equal(topCenterRaw(this), "   20M    ");
    this.tap("F");
    assert.equal(this.onOperatingScreen(), false);
    this.advance(100);
    assert.equal(this.ram(STATE)[0], 0);
    this.tap("CLAR");
    this.assertOnOperatingScreen();
    this.advance(100);
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);
    this.assertWdtHealthy();
  }

  test_vfo_dial_boundary_crossing_shows_gen_and_10m(): void {
    this.cat("FA029999000;FS1;", { waitMs: 200 });
    assert.equal(topCenterRaw(this), "   10M    ");
    this.advance(2300);
    assert.equal(topCenterRaw(this), null);

    // Tune manually across 30.000 MHz into GEN HF.
    this.turnVfo(30, { stepMs: 5, settleMs: 100 });
    assert.ok(Number.parseInt(this.cat("FA;").slice(2, 11), 10) >= 30_000_000);
    assert.equal(topCenterRaw(this), "   GEN    ");

    // Wait for GEN to expire, then tune back below 30.000 MHz into 10M.
    this.advance(2300);
    assert.equal(topCenterRaw(this), null);
    this.turnVfo(-30, { stepMs: 5, settleMs: 100 });
    assert.ok(Number.parseInt(this.cat("FA;").slice(2, 11), 10) < 30_000_000);
    assert.equal(topCenterRaw(this), "   10M    ");
    this.assertWdtHealthy();
  }

  test_menu_edit_leaves_band_badge_working_and_menu_quiet(): void {
    this.editMenuSettingAndExit();

    // Band change with sticky radio_mode_flags == 0x02 must still display toast.
    this.cat("BU0;", { waitMs: 150 });
    assert.equal(this.cat("FA;"), "FA010100000;");
    assert.equal(topCenterRaw(this), "   30M    ");

    // Active Menu (0x0a) and Menu edit (0x0e) must clear and suppress the toast.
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
    assert.equal(topCenterRaw(this), "   20M    ");
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    // Pre-seed the 20 m band register to 14.230.000 USB, step back to 30 m,
    // then step up into 20 m so the toast overlays a realistic 20 m voice frequency.
    this.cat("BU0;", { waitMs: 150 }); // 40M -> 30M
    this.cat("BU0;", { waitMs: 150 }); // 30M -> 20M
    this.cat("FA014230000;MD02;", { waitMs: 150 });
    this.cat("BD0;", { waitMs: 150 }); // 20M -> 30M
    this.setMeters({ smeter: 12, settleMs: 180 });
    this.cat("BU0;", { waitMs: 150 }); // 30M -> 20M
    assert.equal(this.cat("FA;"), "FA014230000;");
    assert.equal(topCenterRaw(this), "   20M    ");
    this.captureScreenshot("band-badge");
  }
}

export class BandKeyAndBadgeStackTests extends RadioTestCase {
  static override readonly patches = [
    ...BASE,
    "key-bus",
    "softkey-pages",
    "menu-favorites",
    "dual-tx-meter",
    "swr-meter",
    "menu-bus",
    "badge-bus",
    "swr-hold",
    "s-meter-hold",
    "band-key",
  ] as const;

  test_band_key_picker_and_updn_both_show_centered_toast(): void {
    // Default PICKER mode: stock BAND SELECT commit shows centered toast.
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);
    this.tap("BAND");
    this.advance(150);
    this.turnVfo(80);
    this.waitUntil(() => this.onOperatingScreen(), {
      timeoutMs: 4000,
      description: "PICKER BAND SELECT commit",
    });
    this.advance(100);
    assert.equal(this.cat("FA;"), "FA010100000;");
    assert.equal(topCenterRaw(this), "   30M    ");
    this.advance(2300);
    assert.equal(topCenterRaw(this), null);

    // Switch Menu 19-05 BAND KEY to UP-DN via CAT EX19051; and step up/down.
    assert.equal(this.cat("EX19051;", { waitMs: 150 }), "");
    this.tap("BAND");
    this.advance(150);
    assert.equal(this.cat("FA;"), "FA014000000;");
    assert.equal(topCenterRaw(this), "   20M    ");

    this.chord("FAST", "BAND");
    this.advance(150);
    assert.equal(this.cat("FA;"), "FA010100000;");
    assert.equal(topCenterRaw(this), "   30M    ");

    this.advance(2300);
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);
    this.assertWdtHealthy();
  }

  test_yields_to_menu_favorites_center_toast(): void {
    // Assign Menu 16-01 HF PWR to F+A, trigger a band change, then open the live
    // Menu Favorites center toast (Display Bus slot 0). Band toast (slot 5) must
    // yield (op_overlay_flags bit 0 set, bit 1 clear) so it never paints over it.
    this.assertCat("FK01W,FAV,A,MENU:1601;", "FK01V,FAV,A,MENU:1601;");
    this.cat("BU0;", { waitMs: 150 });
    assert.equal(topCenterRaw(this), "   30M    ");
    this.chord("F", "A");
    this.advance(150);
    const flags = this.panelRam(PANEL_OVERLAY_FLAGS, 1)[0];
    assert.equal(flags & 1, 1, "expected Menu Favorites 2-line center toast active");
    assert.equal(flags & 2, 0, "band toast must yield while Menu Favorites toast is active");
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
    "badge-bus",
    "swr-hold",
    "s-meter-hold",
  ] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;

  test_bandupdown_taps_and_chords_leave_side_badges_free(): void {
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);
    const p1 = Buffer.from([0xa0, ...Buffer.from("P1 ", "ascii")]);
    assert.ok(
      Buffer.from(this.operatingPayload({ board: "panel" }).subarray(56, 100)).includes(p1),
    );

    // Tap [BAND] up: 40M -> 30M -> 20M -> GEN -> ... -> 6M -> MW.
    for (const [expectedFa, expectedToast] of BAND_CYCLE_UP.slice(0, 9)) {
      this.tap("BAND");
      this.advance(150);
      assert.equal(this.cat("FA;"), expectedFa, `expectedFa=${expectedFa}`);
      assert.equal(
        topCenterRaw(this),
        expectedToast,
        `missing toast for expectedFa=${expectedFa}`,
      );
      assert.ok(
        Buffer.from(this.operatingPayload({ board: "panel" }).subarray(56, 100)).includes(p1),
        `missing P1 for expectedFa=${expectedFa}`,
      );
    }

    // [FAST]+[BAND] down from MW -> 6M -> 10M.
    this.chord("FAST", "BAND");
    this.advance(150);
    assert.equal(this.cat("FA;"), "FA050000000;");
    assert.equal(topCenterRaw(this), "    6M    ");

    this.chord("FAST", "BAND");
    this.advance(150);
    assert.equal(this.cat("FA;"), "FA028000000;");
    assert.equal(topCenterRaw(this), "   10M    ");

    // Let toast expire cleanly without touching P1.
    this.advance(2300);
    assert.equal(this.ram(STATE)[0], 0);
    assert.equal(topCenterRaw(this), null);
    assert.ok(
      Buffer.from(this.operatingPayload({ board: "panel" }).subarray(56, 100)).includes(p1),
    );
    this.assertWdtHealthy();
  }
}
