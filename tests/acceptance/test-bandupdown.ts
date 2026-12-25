/** Drive the published Band Up/Down JSON through the real PANEL key scanner. */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { join } from "node:path";
import {
  MAIN_PANEL_POPUP_FLAGS,
  RadioTestCase,
  ReportedMainTestCase,
  readUpstreamPatch,
} from "../../tools/acceptance.ts";
import { bytesEqual } from "../../tools/c674x/index.ts";

const BAND_MODE = 0x60; // BAND SELECT / MODE SELECT
const MODE = 0x20;
const MODE_CURSOR = 0xff8cf8;
const HOLD_TIMER = 0xff240b;

export class BandUpDownTests extends RadioTestCase {
  static override upstreamPatches: readonly string[] = ["ft891_keyhook_chain", "ft891_bandupdown"];

  popup(): number {
    return this.ram(MAIN_PANEL_POPUP_FLAGS)[0] & BAND_MODE;
  }

  test_mode_while_held_then_main_dial_commit(): void {
    this.assertCat("FA007100000;", "");
    this.assertCat("MD0;", "MD01;");
    // SSB -> CW -> SSB on VFO A. Stock accounts for the CW pitch offset.
    const transitions: readonly (readonly [number, number, string, string, string])[] = [
      [80, 1, "MD03;", "FA007100000;", "FA007099300;"],
      [-80, 0, "MD01;", "FA007099300;", "FA007100000;"],
    ];
    for (const [steps, cursor, mode, before, after] of transitions) {
      this.press("BAND", { settleMs: 1000 });
      assert.equal(this.popup(), 0);
      const timer = this.ram(HOLD_TIMER)[0];
      assert.ok(timer >= 1 && timer < 16, `expected HOLD_TIMER in 1..15, got ${timer}`);
      this.advance(80);
      assert.equal(this.popup(), MODE);
      this.assertRam(HOLD_TIMER, new Uint8Array([0x00]));
      this.advance(920); // Physical report: two seconds, still held.
      assert.equal(this.popup(), MODE);
      this.release("BAND");
      assert.equal(this.popup(), MODE);
      this.assertCat("FA;", before);
      this.turnVfo(steps);
      assert.equal(this.ram(MODE_CURSOR)[0], cursor);
      this.advance(900);
      this.assertOnOperatingScreen();
      this.assertCat("MD0;", mode);
      this.assertCat("FA;", after);
      this.assertCat("FB;", "FB007000000;");
    }
    this.assertWdtHealthy();
  }

  test_taps_and_release_just_before_threshold(): void {
    const cases: readonly (readonly [number, string])[] = [
      [100, "FA010100000;"],
      [950, "FA014000000;"],
    ];
    for (const [holdMs, expected] of cases) {
      this.tap("BAND", { holdMs });
      this.assertOnOperatingScreen();
      this.assertCat("FA;", expected);
    }
    this.tap("FAST");
    this.assertCat("FS;", "FS1;");
    this.longHold("FAST");
    this.assertCat("FS;", "FS0;");
    this.assertCat("FA;", "FA014000000;");
  }

  test_chord_press_and_release_orders(): void {
    const cls = this.constructor as typeof BandUpDownTests;
    assert.ok(cls._bootSnapshot !== null, "expected _bootSnapshot");
    const pairs: readonly (readonly [string, string])[] = [
      ["FAST", "BAND"],
      ["BAND", "FAST"],
    ];
    for (const [first, second] of pairs) {
      const releases: readonly (readonly [string, string])[] = [
        [first, second],
        [second, first],
      ];
      for (const [up, last] of releases) {
        this.sim.restore(cls._bootSnapshot);
        this.press(first, { settleMs: 950 });
        this.press(second, { settleMs: 200 });
        assert.equal(this.popup(), 0, `first=${first} released_first=${up}`);
        this.assertCat("FA;", "FA007000000;");
        this.release(up);
        if (up === "FAST") {
          this.advance(1100); // Don't restart the hold timer.
          this.assertCat("FA;", "FA007000000;");
        } else {
          this.assertCat("FA;", "FA005354000;");
        }
        this.release(last);
        this.assertOnOperatingScreen();
        this.assertCat("FA;", "FA005354000;");
        this.assertCat("FS;", "FS0;");
      }
    }
  }

  test_simultaneous_then_repeat_with_fast_held(): void {
    this.press("FAST", { settleMs: 0 });
    this.tap("BAND");
    this.assertCat("FA;", "FA005354000;");
    this.tap("BAND", { settleMs: 0 });
    this.release("FAST");
    this.assertCat("FA;", "FA003500000;");
    this.assertCat("FS;", "FS0;");
    this.tap("BAND");
    this.assertCat("FA;", "FA005354000;");
  }

  test_late_fast_cannot_reclaim_a_long_hold(): void {
    this.press("BAND", { settleMs: 1200 });
    assert.equal(this.popup(), MODE);
    this.press("FAST");
    this.release("BAND");
    this.release("FAST");
    assert.equal(this.popup(), MODE);
    this.advance(3500);
    this.assertOnOperatingScreen();
    this.assertCat("FA;", "FA007000000;");
    this.assertCat("FS;", "FS0;");
  }

  test_tx_blocks_both_directions_and_mode_popup(): void {
    this.ptt(true, { settleMs: 350 });
    assert.equal(this.sim.status().txLed, true);
    this.tap("BAND");
    this.assertCat("FA;", "FA007000000;");
    this.chord("FAST", "BAND");
    this.assertCat("FA;", "FA007000000;");
    this.hold(
      "BAND",
      () => {
        assert.equal(this.popup(), 0);
      },
      { holdMs: 1500 },
    );
    assert.equal(this.sim.status().txLed, true);
    this.ptt(false, { settleMs: 350 });
    this.assertCat("FA;", "FA007000000;");
    this.assertCat("FS;", "FS0;");
  }
}

export class ReportedStackTests extends BandUpDownTests {
  static override patches: readonly string[] = ReportedMainTestCase.patches;
  static override upstreamPatches: readonly string[] = ReportedMainTestCase.upstreamPatches;
  static override stockPanel = ReportedMainTestCase.stockPanel;

  test_shift_still_owns_its_gestures(): void {
    this.tap("BAND");
    this.hold("F", () => {
      this.assertSoftkey(3, "PG2", { inverted: true });
      this.tap("BAND");
    });
    this.assertCat("FA;", "FA010100000;");
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "NAR"]);
    this.chord("FAST", "BAND");
    this.assertCat("FA;", "FA007000000;");
  }
}

export class BandArtifactTests extends RadioTestCase {
  static override upstreamPatches: readonly string[] = ["ft891_bandupdown"];

  test_single_image_matches_published_result(): void {
    const session = this.session;
    assert.ok(session.flashPatchesDir !== null, "flashPatchesDir required");
    const path = join(session.flashPatchesDir, "ft891_bandupdown.patch.json");
    const doc = JSON.parse(Buffer.from(readUpstreamPatch(path)).toString("utf8")) as {
      targets: { main: { result_sha256: string } };
    };
    const [image, panel] = session.buildStack([], BandArtifactTests.upstreamPatches);
    const digest = createHash("sha256").update(image).digest("hex");
    assert.equal(digest, doc.targets.main.result_sha256);
    assert.ok(bytesEqual(panel, session.stockPanel), "PANEL image must match stockPanel");
  }
}
