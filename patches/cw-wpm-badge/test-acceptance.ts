/** Dual-MCU RadioSim acceptance tests for patches/cw-wpm-badge (Menu 19-33). */

import assert from "node:assert/strict";
import { RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

const BASE = ["display-bus", "badge-bus", "menu-bus", "cw-wpm-badge"] as const;
const FRAM_ADDR = 0x5ede;

function badgeBytes(attr: number, label: string): Uint8Array {
  return Uint8Array.from([attr, ...Buffer.from(label, "ascii")]);
}

function concatBytes(...parts: readonly Uint8Array[]): Uint8Array {
  const total = parts.reduce((sum, p) => sum + p.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

function containsBytes(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

class CwWpmBadgeBase extends RadioTestCase {
  static override readonly patches: readonly string[] = BASE;
  protected menuHoldMs = 1250;

  protected badges(): Uint8Array {
    return this.operatingPayload({ board: "panel" }).subarray(56, 100);
  }

  test_mode_gating_and_live_ks_updates(): void {
    this.assertCat("EX1933;", "EX19331;");

    // Hidden on USB (MD02), LSB (MD01), AM (MD05), FM (MD04), DATA-U (MD0C).
    for (const md of ["MD02;", "MD01;", "MD05;", "MD04;", "MD0C;"]) {
      this.cat(`FA014030000;${md}`, { waitMs: 200 });
      assert.equal(
        containsBytes(this.badges(), badgeBytes(0x80, "WPM")),
        false,
        `badge must be hidden in ${md}`,
      );
    }

    // Shown in CW (MD03) at default R2/R3 (payload 88..96) and updates live on KS;.
    this.cat("FA014030000;MD03;KS020;", { waitMs: 250 });
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 96),
      concatBytes(badgeBytes(0x80, "WPM"), badgeBytes(0xa0, "20 ")),
    );

    // Single-digit WPM (8) and upper bound (60) in CW-R (MD07).
    this.cat("MD07;KS008;", { waitMs: 250 });
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 96),
      concatBytes(badgeBytes(0x80, "WPM"), badgeBytes(0x80, " 8 ")),
    );

    this.cat("KS060;", { waitMs: 250 });
    assert.deepEqual(
      this.operatingPayload({ board: "panel" }).subarray(88, 96),
      concatBytes(badgeBytes(0x80, "WPM"), badgeBytes(0xa0, "60 ")),
    );

    // Yields cleanly when F-LIST opens and returns when closed.
    this.tap("F");
    this.assertInFlist();
    this.longHold("F", { holdMs: 1250 });
    this.assertOnOperatingScreen();
    assert.ok(containsBytes(this.badges(), badgeBytes(0x80, "WPM")));
    this.assertWdtHealthy();
  }

  test_menu_toggle_persistence_and_clar_reset(): void {
    this.cat("FA014030000;MD03;KS024;", { waitMs: 250 });
    assert.ok(containsBytes(this.badges(), badgeBytes(0x80, "WPM")));

    // Toggle OFF via CAT EX19330; and confirm persistence across reboot.
    this.assertCat("EX19330;", "");
    this.advance(250);
    assert.equal(containsBytes(this.badges(), badgeBytes(0x80, "WPM")), false);
    this.assertFram(FRAM_ADDR, new Uint8Array([0xa6, 0x00]));

    this.powerCycle();
    this.cat("MD03;", { waitMs: 200 });
    this.assertCat("EX1933;", "EX19330;");
    assert.equal(containsBytes(this.badges(), badgeBytes(0x80, "WPM")), false);

    // Open Menu 19-33, press CLAR + MULTI to reset to ON default.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 159;
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.longHold("F", { holdMs: this.menuHoldMs });
    this.tap("MULTI");
    this.tap("CLAR");
    this.tap("MULTI");
    this.tap("F");
    this.assertCat("EX1933;", "EX19331;");
    this.cat("MD03;", { waitMs: 200 });
    assert.ok(containsBytes(this.badges(), badgeBytes(0x80, "WPM")));
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    this.cat("FA014030000;MD03;KS020;FS1;", { waitMs: 300 });
    const shown = this.operatingPayload({ board: "panel" });
    assert.deepEqual(
      shown.subarray(88, 100),
      concatBytes(badgeBytes(0x80, "WPM"), badgeBytes(0xa0, "20 "), badgeBytes(0xc0, "FST")),
    );
    this.captureScreenshot("cw-wpm-badge");
  }
}

export class CwWpmBadgeSolo extends CwWpmBadgeBase {}

export class CwWpmBadgeComposed extends RadioTestCase {
  static override readonly patches: readonly string[] = [
    "display-bus",
    "badge-bus",
    "menu-bus",
    "swr-meter",
    "swr-hold",
    "s-meter-hold",
    "cw-wpm-badge",
  ];

  test_stacks_with_nar_fst_and_swr_hold(): void {
    // Unity reverse scale so fwd=128, rev=27 reads 1.5:1 on swr-hold.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0xdf] = 128;
    fram[0xe3] = 128;
    this.sim.loadFram(fram);
    this.powerCycle();

    // 1. CW with NAR (R2) + FST (R4): WPM/20 never collides with NAR or FST.
    this.cat("FA014030000;MD03;KS022;NA01;FS1;", { waitMs: 300 });
    const withNar = this.operatingPayload({ board: "panel" });
    assert.deepEqual(withNar.subarray(88, 92), badgeBytes(0xc0, "NAR"));
    assert.deepEqual(withNar.subarray(96, 100), badgeBytes(0xc0, "FST"));
    const narBadges = withNar.subarray(56, 100);
    assert.ok(
      containsBytes(narBadges, concatBytes(badgeBytes(0x80, "WPM"), badgeBytes(0xa0, "22 "))),
      "two-row WPM/22 should place cleanly alongside NAR and FST",
    );

    // 2. Clear NAR, key TX so swr-hold claims R2/R3: both SWR/1.5 and WPM/22 coexist.
    this.cat("NA00;PC050;", { waitMs: 200 });
    this.setMeters({ smeter: 12, fwdPower: 128, revPower: 27, settleMs: 300 });
    this.ptt(true, { settleMs: 300 });
    this.ptt(false, { settleMs: 350 });
    const afterTx = this.operatingPayload({ board: "panel" });
    assert.deepEqual(
      afterTx.subarray(88, 100),
      concatBytes(badgeBytes(0x80, "SWR"), badgeBytes(0x80, "1.5"), badgeBytes(0xc0, "FST")),
    );
    assert.ok(
      containsBytes(
        afterTx.subarray(56, 100),
        concatBytes(badgeBytes(0x80, "WPM"), badgeBytes(0xa0, "22 ")),
      ),
      "WPM/22 should coexist cleanly alongside swr-hold and FST",
    );
    this.assertWdtHealthy();
  }
}

export class CwWpmBadgeStacked extends CwWpmBadgeComposed {
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;
}
