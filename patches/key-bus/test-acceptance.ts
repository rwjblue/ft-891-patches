/** Acceptance tests for patches/key-bus on the full dual-MCU simulator. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

export class PluginReleaseTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "shift-multi",
    "profiles",
  ] as const;

  test_consumed_release_suppresses_stock_final_dispatch(): void {
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.tap("F"); // Shift MULTI consumes the per-key short_release to exit Menu.
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff200f)[0] & 1, 1);
  }

  test_shift_multi_leaves_stock_menu_press_alone(): void {
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
  }

  test_modal_release_suppresses_stock_final_dispatch(): void {
    this.openProfiles();
    this.tap("MULTI"); // Function Pages modal release
    this.assertSubLine("EMPTY", { contains: true, board: "panel" });
    assert.equal(this.ram(0xff200f)[0] & 1, 1);
  }

  testDocScreenshot(): void {
    this.cat("FA014200000;MD02;");
    this.assertOnOperatingScreen();
    const rxFb = Uint8Array.from(this.lcd());
    let shiftFb!: Uint8Array;
    this.hold("F", () => {
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
      shiftFb = Uint8Array.from(this.lcd());
    });
    this.captureScreenshotStrip("key-bus", [
      { fb: rxFb, label: "Normal RX" },
      { fb: shiftFb, label: "Hold [F] (Shift preview)" },
    ]);
  }
}

export class KeyBusAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["key-bus"] as const;

  test_quick_tap_f_opens_flist_like_stock(): void {
    this.assertOnOperatingScreen();
    this.tap("F");
    this.assertInFlist();
  }

  test_hold_f_peek_and_cancel_returns_without_opening_flist_or_menu(): void {
    this.assertOnOperatingScreen();
    const before = this.softkeys();

    // Hold [F] inside the 250 ms .. 2.0 s Shift-preview window, then release.
    this.hold("F", () => {
      this.assertOnOperatingScreen();
      // With no plugins installed, soft keys stay non-inverted stock labels.
      assert.deepEqual(
        this.softkeys().map(k => k.label),
        before.map(k => k.label),
      );
      assert.ok(
        this.softkeys()
          .slice(0, 3)
          .every(k => !k.inverted),
      );
    });

    this.assertOnOperatingScreen();
    assert.equal(this.inFlist(), false);
    assert.equal(this.menuState().open, false);
  }

  test_long_hold_f_two_seconds_opens_numbered_menu(): void {
    this.assertOnOperatingScreen();
    // 1.2 s (stock hold threshold) should NOT yet open Menu because key-bus extends it to 2.0 s.
    this.hold(
      "F",
      () => {
        assert.equal(this.menuState().open, false);
      },
      { holdMs: 1200 },
    );

    // Holding past 2.0 s opens the numbered Menu cleanly.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });

    // Quick-tapping [F] exits Menu back to the operating screen.
    this.tap("F");
    this.assertOnOperatingScreen();
  }
}
