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

  test_shift_consumer_enables_peek_cancel_and_two_second_menu_hold(): void {
    this.assertOnOperatingScreen();

    // Holding [F] inside the 250 ms .. 2.0 s window shows Shift preview and
    // quietly cancels on release without opening F-LIST or Menu.
    this.hold(
      "F",
      () => {
        this.assertOnOperatingScreen();
        this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
      },
      { holdMs: 550 },
    );
    this.assertOnOperatingScreen();
    assert.equal(this.inFlist(), false);
    assert.equal(this.menuState().open, false);

    // 1.2 s (stock threshold) must NOT open Menu yet; kb_f_hold_flags arms phase 2.
    this.hold(
      "F",
      () => {
        assert.equal(this.menuState().open, false);
        assert.equal(this.ram(0xff9016)[0], 1);
      },
      { holdMs: 1200 },
    );
    this.assertOnOperatingScreen();
    assert.equal(this.ram(0xff9016)[0], 0);

    // Holding past 2.0 s opens the numbered Menu cleanly.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    assert.equal(this.ram(0xff9016)[0], 0);
    this.tap("F");
    this.assertOnOperatingScreen();
  }
}

export class KeyBusDocScreenshot extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
  ] as const;

  testDocScreenshot(): void {
    this.cat("FA014230000;MD02;");
    this.setMeters({ smeter: 12, settleMs: 800 });
    this.assertOnOperatingScreen();
    const rxFb = Uint8Array.from(this.lcd());
    let shiftFb!: Uint8Array;
    this.hold(
      "F",
      () => {
        assert.ok(
          this.softkeys({ board: "panel" })
            .slice(0, 3)
            .every(k => k.inverted),
        );
        this.assertSoftkey(3, "PG2", { inverted: true, board: "panel" });
        this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
        shiftFb = Uint8Array.from(this.lcd());
      },
      { holdMs: 560 },
    );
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

  test_mid_hold_f_opens_flist_without_peek_cancel(): void {
    this.assertOnOperatingScreen();
    const before = this.softkeys();

    // Without any [F]-Shift consumers installed, holding [F] for 550 ms keeps
    // stock labels and releasing still opens stock F-LIST (no peek-and-cancel).
    this.hold(
      "F",
      () => {
        this.assertOnOperatingScreen();
        assert.deepEqual(
          this.softkeys().map(k => k.label),
          before.map(k => k.label),
        );
        assert.ok(
          this.softkeys()
            .slice(0, 3)
            .every(k => !k.inverted),
        );
        assert.equal(this.ram(0xff9016)[0], 0);
      },
      { holdMs: 550 },
    );

    this.assertInFlist();
    assert.equal(this.ram(0xff9016)[0], 0);
  }

  test_long_hold_f_preserves_stock_one_second_menu_hold(): void {
    this.assertOnOperatingScreen();

    // Without any [F]-Shift consumers installed, holding [F] past the stock
    // 1.0 s threshold opens the numbered Menu immediately (no 2.0 s reload).
    this.longHold("F", { holdMs: 1200 });
    this.assertInMenu(null, { editing: false });
    assert.equal(this.ram(0xff9016)[0], 0);

    // Quick-tapping [F] exits Menu back to the operating screen.
    this.tap("F");
    this.assertOnOperatingScreen();
  }
}
