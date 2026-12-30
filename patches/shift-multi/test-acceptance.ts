/** Acceptance tests for patches/shift-multi on the full dual-MCU simulator. */

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join, resolve } from "node:path";
import {
  applyRegionChecked,
  OP_OFF_TOAST_CENTER,
  RadioTestCase,
  ReportedMainTestCase,
  type AcceptanceSession,
  type ContractOverlaySpec,
} from "../../tools/acceptance.ts";
import { binutilsDir, linkTarget, readSpec } from "../../tools/patchbuild.ts";

const FRAM_SM_BASE = 0x5804;
const HF_SSB_PWR = 0xff8dcc; // Menu 16-01, even when PC reports another mode's power
const MENU_PROBE = resolve(
  import.meta.dirname,
  "..",
  "..",
  "tests",
  "acceptance",
  "menu-probe",
  "fixture.toml",
);

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function decodeAsciiTrimmed(bytes: Uint8Array): string {
  return Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("ascii").trim();
}

function bootSnapshotOf(t: RadioTestCase): Uint8Array {
  const snap = (t.constructor as typeof RadioTestCase)._bootSnapshot;
  assert.ok(snap !== null, "bootSnapshot not initialized");
  return snap;
}

/** Shared dial-feedback acceptance assertions exercised on both MAIN selections. */
function runPowerValueReplacesPreview(t: RadioTestCase): void {
  t.assertCat("PC;", "PC050;");
  let previous = t.lcd();
  t.hold(
    "F",
    () => {
      t.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
      // Lazy seed: preview and turning the default leave FRAM untouched.
      t.assertFram(FRAM_SM_BASE, new Uint8Array([0xff, 0xff, 0xff]));
      for (const [step, watts] of [
        [-1, 49],
        [-1, 48],
        [1, 49],
      ] as const) {
        t.turnMulti(step);
        assert.equal(t.subLine({ board: "panel" }), null);
        t.assertToast("AUTO:HF SSB", { board: "panel" });
        const offset = OP_OFF_TOAST_CENTER;
        const lines = t.operatingPayload({ board: "panel" }).subarray(offset, offset + 28);
        assert.equal(decodeAsciiTrimmed(lines.subarray(0, 14)), "AUTO:HF SSB");
        assert.equal(decodeAsciiTrimmed(lines.subarray(14)), `${watts}W`);
        t.assertRam(HF_SSB_PWR, new Uint8Array([watts]));
        t.assertLcdChanged(previous, { region: [36, 16, 88, 22] });
        previous = t.lcd();
      }
    },
    { holdMs: 550 },
  );
  t.assertOnOperatingScreen();
  t.assertCat("PC;", "PC049;");
  t.powerCycle();
  t.assertCat("PC;", "PC049;");
  t.assertFram(FRAM_SM_BASE, new Uint8Array([0xff, 0xff, 0xff]));
}

function runTurnBeforePreviewOrLateInShiftWindow(t: RadioTestCase): void {
  for (const delay of [150, 1650]) {
    t.sim.restore(bootSnapshotOf(t));
    t.hold(
      "F",
      () => {
        if (delay < 250) {
          assert.equal(t.subLine({ board: "panel" }), null, `delay=${delay}`);
        } else {
          t.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
        }
        t.turnMulti(-1);
        t.assertRam(HF_SSB_PWR, new Uint8Array([49]));
        t.advance(2100);
        t.turnMulti(-1);
      },
      { holdMs: delay },
    );
    t.assertOnOperatingScreen();
    t.assertCat("PC;", "PC048;");
  }
}

function runEnabledCwSpeedOnShiftLeavesPowerAlone(t: RadioTestCase): void {
  t.cat("MD03;");
  const patches = (t.constructor as typeof RadioTestCase).patches;
  if (patches.includes("softkey-pages")) {
    t.chord("F", "CLAR");
    t.assertSoftkeys(["SPL", "SCP", "NAR"]);
  }
  for (let i = 0; i < 3; i++) {
    // CW SETTING, first slot SPEED
    t.tap("F");
  }
  t.tap("MULTI"); // Activate SPEED; binding alone does not enable it.
  t.assertToast("20wpm", { board: "panel" });
  t.tap("F"); // dismiss the value, stay in the grid
  t.assertInFlist();
  t.chord("F", "MULTI", { preMs: 150 });
  t.assertOnOperatingScreen();
  t.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, 0xde]));
  t.hold("F", () => {
    t.assertSubLine("MLT:SPD", { board: "panel" });
    for (const speed of [21, 22]) {
      const before = t.lcd();
      t.turnMulti(1);
      t.assertCat("KS;", `KS${String(speed).padStart(3, "0")};`);
      t.assertToast(`${speed}wpm`, { board: "panel" });
      t.assertLcdChanged(before, { region: [36, 16, 92, 22] });
    }
  });
  t.assertOnOperatingScreen();
  t.assertNoToast({ board: "panel" });
  t.assertRam(HF_SSB_PWR, new Uint8Array([50]));
  t.powerCycle();
  t.assertCat("KS;", "KS022;");
  t.assertRam(HF_SSB_PWR, new Uint8Array([50]));
  t.hold("F", () => {
    t.assertSubLine("MLT:SPD", { board: "panel" });
  });
}

function runPlainTurnDoesNotAdjustEnabledWidthOnAToggle(t: RadioTestCase): void {
  t.cat("MD03;");
  t.tap("F");
  t.longHold("A");
  t.assertSoftkey(0, "TNR");
  t.cat("SH0110;");
  t.turnMulti(1);
  t.assertCat("SH0;", "SH0110;");
}

export class ReportedDialTests extends ReportedMainTestCase {
  test_power_value_replaces_preview_and_updates_on_each_detent(): void {
    runPowerValueReplacesPreview(this);
  }

  test_turn_before_preview_or_late_in_shift_window(): void {
    runTurnBeforePreviewOrLateInShiftWindow(this);
  }

  test_enabled_cw_speed_on_shift_leaves_power_alone(): void {
    runEnabledCwSpeedOnShiftLeavesPowerAlone(this);
  }

  test_plain_turn_does_not_adjust_enabled_width_on_a_toggle(): void {
    runPlainTurnDoesNotAdjustEnabledWidthOnAToggle(this);
  }

  test_speed_shortcut_hands_the_next_plain_turn_back_to_dnr(): void {
    this.cat("MD03;");
    this.assertCat("FK01W,PAGES,P2B,FUNC:15;", "FK01V,PAGES,P2B,FUNC:15;");
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "DNR", "NAR"]);
    for (let i = 0; i < 3; i++) {
      this.tap("F");
    }
    this.tap("MULTI"); // Enable SPEED.
    this.tap("F");
    this.chord("F", "MULTI", { preMs: 150 });
    this.tap("B");
    this.turnMulti(1);
    this.tap("F"); // Dismiss the value box, not the DNR assignment.
    this.assertCat("RL0;", "RL002;");
    this.hold("F", () => {
      this.assertSubLine("MLT:SPD", { board: "panel" });
      this.turnMulti(1);
      this.assertCat("KS;", "KS021;");
      this.assertCat("RL0;", "RL002;");
    });
    this.turnMulti(1);
    this.assertCat("RL0;", "RL003;");
    this.assertCat("KS;", "KS021;");
  }

  test_page_two_keeps_stock_adjustments(): void {
    this.cat("MD03;");
    this.assertCat("FK01W,PAGES,P2A,FUNC:10;", "FK01V,PAGES,P2A,FUNC:10;");
    this.assertCat("FK01W,PAGES,P2B,FUNC:15;", "FK01V,PAGES,P2B,FUNC:15;");
    this.assertCat("FK01W,PAGES,P2C,FUNC:03;", "FK01V,PAGES,P2C,FUNC:03;");
    this.chord("F", "CLAR");
    this.assertSoftkeys(["WDH", "DNR", "MON"], { board: "panel" });
    this.turnMulti(1); // focused WDH, off
    this.assertCat("SH0;", "SH0016;");
    this.tap("A");
    this.turnMulti(-1);
    this.assertCat("SH0;", "SH0115;");
    this.tap("B");
    this.turnMulti(1);
    this.assertCat("RL0;", "RL002;");
    this.tap("C");
    this.turnMulti(-1);
    this.assertToast("MONITOR", { board: "panel" });
    this.assertCat("ML1;", "ML1029;");
    this.assertCat("SH0;", "SH0115;");
    this.assertRam(0xff900b, new Uint8Array([0xff])); // no shifted dispatch
  }
}

export class ShiftMultiAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["key-bus", "shift-multi"] as const;

  protected get bootSnapshot(): Uint8Array {
    return bootSnapshotOf(this);
  }

  test_power_value_replaces_preview_and_updates_on_each_detent(): void {
    runPowerValueReplacesPreview(this);
  }

  test_turn_before_preview_or_late_in_shift_window(): void {
    runTurnBeforePreviewOrLateInShiftWindow(this);
  }

  test_enabled_cw_speed_on_shift_leaves_power_alone(): void {
    runEnabledCwSpeedOnShiftLeavesPowerAlone(this);
  }

  test_plain_turn_does_not_adjust_enabled_width_on_a_toggle(): void {
    runPlainTurnDoesNotAdjustEnabledWidthOnAToggle(this);
  }

  test_fk_multi_without_favorites_has_no_cat_handler(): void {
    this.assertCat("FK01C,00;", "?;");
    this.assertCat("FK01W,MULTI,SHIFT,FUNC:03;", "?;");
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0xff, 0xff, 0xff]));
  }

  test_shift_preview_renders_binding_on_page4(): void {
    this.assertOnOperatingScreen();
    this.hold("F", () => {
      this.assertSubLine("MLT:HF SSB PWR");
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
    });

    // Releasing [F] without turning MULTI cancels cleanly to operating screen.
    this.assertOnOperatingScreen();
  }

  testDocScreenshot(): void {
    this.cat("FA014230000;MD02;");
    this.setMeters({ smeter: 12, settleMs: 800 });
    this.assertOnOperatingScreen();
    let previewFb!: Uint8Array;
    let liveFb!: Uint8Array;
    this.hold(
      "F",
      () => {
        this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
        previewFb = Uint8Array.from(this.lcd());
        this.turnMulti(-15, { stepMs: 25, settleMs: 120 });
        this.assertToast("AUTO:HF SSB", { board: "panel" });
        this.assertToast("35W", { board: "panel" });
        liveFb = Uint8Array.from(this.lcd());
      },
      { holdMs: 550 },
    );
    this.captureScreenshotStrip("shift-multi", [
      { fb: previewFb, label: "Hold [F] (MLT preview)" },
      { fb: liveFb, label: "[F]+turn MULTI (live overlay)" },
    ]);
  }

  test_menu_exit_and_shift_binding_use_real_key_timing(): void {
    this.longHold("F", { holdMs: 2250 });
    const target = this.menuIndex("02-01");
    this.turnMulti(target);
    const menu = this.sim.snapshot();
    for (const ms of [120, 600, 1300]) {
      this.sim.restore(menu);
      this.tap("F", { holdMs: ms });
      this.assertOnOperatingScreen();
      this.assertFram(FRAM_SM_BASE, new Uint8Array([0xff, 0xff, 0xff]));
    }
    this.sim.restore(menu);
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertInMenu("02-01", { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, target]));
    this.powerCycle();
    this.hold("F", () => {
      this.assertSubLine("MLT:LCD CONTRAS", { board: "panel" });
    });
  }

  test_plain_multi_holds_leave_binding_alone(): void {
    this.idleScreen(0xca, 0xde);
    this.tap("F");
    this.turnMulti(3); // MON
    this.longHold("MULTI");
    this.assertInFlist();
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x4d, 0xca, 0xde]));
    this.powerCycle();
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(this.menuIndex("02-01"));
    this.longHold("MULTI");
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x4d, 0xca, 0xde]));
  }

  test_upgrade_keeps_speed_even_with_an_invalid_retired_byte(): void {
    this.idleScreen(0xff, 0xde);
    this.cat("MD03;");
    this.hold("F", () => {
      this.assertSubLine("MLT:SPD", { board: "panel" });
    });
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x4d, 0xff, 0xde]));
    this.tap("F");
    this.turnMulti(3);
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xff, 0xc3]));
  }

  test_dynamic_default_and_legacy_migration(): void {
    // Erased FRAM defaults to TOOL:PWR and tracks band/mode with zero FRAM writes.
    const bandCases: readonly (readonly [string, string, string, string, number, string | null])[] =
      [
        ["FA014200000;", "MD02;", "MLT:HF SSB PWR", "AUTO:HF SSB", 0xff8dcc, "PC;"],
        ["FA014060000;", "MD03;", "MLT:HF PWR", "AUTO:HF OTHER", 0xff8dce, "PC;"],
        ["FA050125000;", "MD03;", "MLT:50M PWR", "AUTO:50M OTHER", 0xff8dd1, "PC;"],
        ["FA050400000;", "MD05;", "MLT:50M AM PWR", "AUTO:50M AM", 0xff8dd0, null],
      ];
    for (const [freq, mode, sub, title, addr, catCheck] of bandCases) {
      this.cat(freq);
      this.cat(mode);
      const before = this.ram(addr)[0];
      this.hold("F", () => {
        this.assertSubLine(sub, { board: "panel" });
        this.turnMulti(-1);
        this.assertToast(title, { board: "panel" });
        const offset = OP_OFF_TOAST_CENTER;
        const lines = this.operatingPayload({ board: "panel" }).subarray(offset, offset + 28);
        assert.equal(decodeAsciiTrimmed(lines.subarray(0, 14)), title);
        assert.equal(decodeAsciiTrimmed(lines.subarray(14)), `${before - 1}W`);
        this.assertRam(addr, new Uint8Array([before - 1]));
      });
      this.assertOnOperatingScreen();
      this.assertNoToast({ board: "panel" });
      this.assertFram(FRAM_SM_BASE, new Uint8Array([0xff, 0xff, 0xff]));
      if (catCheck !== null) {
        this.assertCat(catCheck, `PC${String(before - 1).padStart(3, "0")};`);
      }
    }

    // Legacy v0.4 ('M', 0xca, 0x84) migrates seamlessly to dynamic TOOL:PWR without writing FRAM.
    this.idleScreen(0xca, 0x84);
    this.cat("FA050125000;");
    this.cat("MD03;");
    this.hold("F", () => {
      this.assertSubLine("MLT:50M PWR", { board: "panel" });
      this.turnMulti(-1);
      this.assertToast("AUTO:50M OTHER", { board: "panel" });
    });
    this.assertOnOperatingScreen();
    this.assertNoToast({ board: "panel" });
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x4d, 0xca, 0x84]));

    // Explicit v0.5 ('S', 0xca, 0x84) stays fixed to 16-01 even on 6m CW across reboot.
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(new Uint8Array([0x53, 0xca, 0x84]), FRAM_SM_BASE);
    this.sim.loadFram(image);
    this.powerCycle();
    this.cat("FA050125000;");
    this.cat("MD03;");
    const hfSsbBefore = this.ram(HF_SSB_PWR)[0];
    const sixmCwBefore = this.ram(0xff8dd1)[0];
    this.hold("F", () => {
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
      this.turnMulti(-1);
      this.assertToast("HF SSB PWR", { board: "panel" });
      const offset = OP_OFF_TOAST_CENTER;
      const lines = this.operatingPayload({ board: "panel" }).subarray(offset, offset + 28);
      assert.equal(decodeAsciiTrimmed(lines.subarray(0, 14)), "HF SSB PWR");
      assert.equal(decodeAsciiTrimmed(lines.subarray(14)), `${hfSsbBefore - 1}W`);
    });
    this.assertOnOperatingScreen();
    this.assertNoToast({ board: "panel" });
    this.assertRam(HF_SSB_PWR, new Uint8Array([hfSsbBefore - 1]));
    this.assertRam(0xff8dd1, new Uint8Array([sixmCwBefore]));
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, 0x84]));
  }

  test_rebind_shift_in_flist_persists_across_power_cycle(): void {
    // Open F-LIST, scroll to MON (func ID 3, adjustable), and bind Shift MULTI via [F]+MULTI.
    this.tap("F");
    this.assertInFlist();
    this.turnMulti(3);
    this.chord("F", "MULTI", { preMs: 150, keyMs: 150 });

    // Binding from F-LIST closes F-LIST automatically and stores 0xC0 + 3 (MON) in Shift MULTI.
    this.assertOnOperatingScreen();
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, 0xc3]));

    // Power cycle and confirm Shift preview updates to "MLT:MON".
    this.powerCycle();
    this.hold("F", () => {
      this.assertSubLine("MLT:MON");
    });
  }

  test_non_rotary_flist_and_browse_menu_bind_and_invoke_on_f_push(): void {
    // 1. Bind non-adjustable F-LIST SPL (func ID 4) via [F]+MULTI.
    this.tap("F");
    this.assertInFlist();
    this.turnMulti(4); // SPL
    this.chord("F", "MULTI", { preMs: 150, keyMs: 150 });
    this.assertOnOperatingScreen();
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, 0xc4]));
    assert.equal(this.cat("ST;"), "ST0;");
    // [F]+turn MULTI is a safe no-op; [F]+push MULTI toggles Split!
    this.hold("F", () => {
      this.assertSubLine("MLT:SPL", { board: "panel" });
      this.turnMulti(1);
    });
    assert.equal(this.cat("ST;"), "ST0;");
    this.chord("F", "MULTI");
    assert.equal(this.cat("ST;"), "ST1;");
    this.chord("F", "MULTI");
    assert.equal(this.cat("ST;"), "ST0;");

    // 2. Bind stock browse-only Menu 17-01 (index 0x9b) via [F]+MULTI.
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(this.menuIndex("17-01"));
    this.assertInMenu("17-01", { editing: false });
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x53, 0xca, 0x9b]));
    this.tap("F");
    this.assertOnOperatingScreen();
    // [F]+turn MULTI is a safe no-op; [F]+push MULTI opens Menu browse on 17-01!
    this.hold("F", () => {
      this.turnMulti(1);
    });
    this.assertOnOperatingScreen();
    this.chord("F", "MULTI");
    this.assertInMenu("17-01", { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }

  idleScreen(reserved: number | null = 0xca, binding = 0x84): void {
    // Put non-adjustable TNR on focused A. With the factory SFT assignment
    // stock handles an adjustable function instead of a no-op.
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(new Uint8Array([0, 0]), 0x16d);
    image[0x156] = 3; // nonzero saved menu cursor
    if (reserved !== null) {
      image.set(new Uint8Array([0x4d, reserved, binding]), 0x5804);
    }
    this.sim.loadFram(image);
    this.powerCycle();
    assert.equal(this.softkeys()[0].label, "TNR");
  }

  test_first_turn_with_width_off_does_not_capture_stock_focus(): void {
    this.idleScreen(null);
    const idle = this.sim.snapshot();
    for (const mode of ["MD01;", "MD04;"]) {
      this.sim.restore(idle);
      this.cat(mode);
      this.turnMulti(1);
      this.assertFram(0x5804, new Uint8Array([0xff, 0xff, 0xff]));
      assert.equal(this.ram(0xff2024)[0] & 2, 0, `mode=${mode}`);
      assert.notDeepEqual(this.ram(0xff9006, 2), new Uint8Array([0x1d, 0x1e]), `mode=${mode}`);
      for (const vfo of ["FA;", "FB;"]) {
        this.tap("MULTI");
        const before = this.cat(vfo);
        this.turnMulti(1);
        assert.notEqual(this.cat(vfo), before, `mode=${mode} vfo=${vfo}`);
      }
      // NB is unavailable in FM; check focused C back in LSB.
      this.cat("MD01;");
      this.tap("C");
      const level = this.ram(0xff8dc5);
      this.turnMulti(1);
      assert.notDeepEqual(this.ram(0xff8dc5), level, `mode=${mode}`);
    }
  }

  test_held_shift_keeps_quick_dial_out_between_turns(): void {
    this.idleScreen(0xca, 0xca); // WIDTH off: no toast to track the hold
    this.tap("MULTI"); // Quick Dial
    const before = this.cat("FA;");
    this.hold("F", () => {
      this.turnMulti(-1);
      assert.equal(this.toastTimer(), 0);
      this.advance(2250);
      this.turnMulti(-1);
      assert.equal(this.cat("FA;"), before);
    });
    this.turnMulti(-1);
    assert.notEqual(this.cat("FA;"), before);
  }

  test_only_shift_turn_adjusts_the_binding(): void {
    const cases: readonly (readonly [number, string, string])[] = [
      [10, "SH0114;", "SH0;"],
      [3, "ML0001;", "ML1;"],
      [14, "GT02;", "GT0;"],
    ];
    for (const [fid, setup, query] of cases) {
      this.sim.restore(this.bootSnapshot);
      const tag = 0xc0 + fid;
      this.idleScreen(tag, tag);
      this.cat(setup);
      const idle = this.sim.snapshot();
      for (const shifted of [false, true]) {
        this.sim.restore(idle);
        const before = this.cat(query);
        if (shifted) {
          this.hold("F", () => {
            this.turnMulti(1);
            this.assertRam(0xff900b, new Uint8Array([tag]));
            if (fid === 10 || fid === 14) {
              // stock popup, not a temporary toast
              assert.equal(this.ram(0xff2024)[0] & 2, 0, `fid=${fid}`);
              assert.ok(
                Boolean(this.ram(0xff2031)[0] & (fid === 10 ? 0x08 : 0x10)),
                `fid=${fid}`,
              );
            }
          });
        } else {
          this.turnMulti(1);
        }
        if (!shifted) {
          assert.equal(this.cat(query), before, `fid=${fid} shifted=false`);
          continue;
        }
        assert.notEqual(this.cat(query), before, `fid=${fid} shifted=true`);
        // Releasing [F] immediately dismisses Shift MULTI's popup/toast.
        this.assertOnOperatingScreen();
        this.assertNoToast({ board: "panel" });
        assert.equal(this.ram(0xff2031)[0] & 0x18, 0, `fid=${fid}`);
        assert.deepEqual(this.ram(0xff247e, 2), new Uint8Array([0x00, 0x00]), `fid=${fid}`);
        if (fid === 10 || fid === 14) {
          this.assertRam(0xff900b, new Uint8Array([0xff]));
        }
      }
    }
  }

  test_shifted_menu_edits_preserve_cursor(): void {
    for (const target of [0x84, 0x0c]) {
      // 16-01, 04-01
      this.sim.restore(this.bootSnapshot);
      this.idleScreen(0xca, target);
      const cursor = this.ram(0xff8cd6);
      assert.ok(cursor[0] <= 0x9e, `target=0x${target.toString(16)}`);
      assert.notEqual(cursor[0], target, `target=0x${target.toString(16)}`);
      const before = this.fram(0x1e6, 200);
      this.hold("F", () => {
        this.turnMulti(target === 0x84 ? -1 : 1);
        this.assertRam(0xff8cd6, cursor);
        const expectedToast = target === 0x84 ? 0xb0 : target;
        this.assertRam(0xff900b, new Uint8Array([expectedToast]));
      });
      assert.notDeepEqual(this.fram(0x1e6, 200), before, `target=0x${target.toString(16)}`);
    }
  }

  test_ptt_blocks_menu_writes(): void {
    this.idleScreen(0x84, 0x84);
    const idle = this.sim.snapshot();
    for (const shifted of [false, true]) {
      this.sim.restore(idle);
      if (shifted) {
        this.press("F", { settleMs: 300 });
      }
      this.ptt(true);
      assert.ok(Boolean(this.ram(0xff2011)[0] & 0x80), `shifted=${shifted}`);
      const before = this.fram(0x1e6, 200);
      this.turnMulti(-1);
      this.assertFram(0x1e6, before);
      assert.notEqual(this.ram(0xff900b)[0], 0x84, `shifted=${shifted}`);
      this.ptt(false);
      if (shifted) {
        this.release("F");
      }
    }
  }

  /** Set plain softkey A and Shift MULTI FRAM binding, then reboot. */
  #bindShiftMultiFram(entry: number, softkeyA = 9): void {
    const image = Uint8Array.from(this.sim.framBytes());
    image[0x16e] = softkeyA; // plain [A] (focused on boot; FRAM_KEYS = 0x16E)
    image.set(new Uint8Array([0x53, 0xca, entry]), FRAM_SM_BASE);
    this.sim.loadFram(image);
    this.powerCycle();
  }

  test_shifted_dsp_bar_multi_turn_and_handback(): void {
    // Verify all DSP-bar and AGC F-LIST bindings (WDH=10, DNR=15, SFT=9,
    // NCH=11, AGC=14, CNT=17, APF=32) across repeated detents (+1, +1, +1, -1)
    // while a *different* adjustable plain soft key is focused, plus immediate
    // plain MULTI handback after releasing [F] without needing a timeout.
    const cases: readonly (readonly [
      number,
      string,
      readonly string[],
      string,
      number,
      readonly string[],
      string,
    ])[] = [
      // (fid, modeCmd, setupCmds, query, plainAFid, plainSetup, plainQuery)
      [10, "MD02;", ["SH0112;"], "SH0;", 9, ["IS01+0000;"], "IS0;"], // WDH vs SFT
      [15, "MD02;", ["NR01;", "RL005;"], "RL0;", 9, ["IS01+0000;"], "IS0;"], // DNR vs SFT
      [9, "MD02;", ["IS01+0000;"], "IS0;", 10, ["SH0112;"], "SH0;"], // SFT vs WDH
      [11, "MD02;", ["BP00001;", "BP01100;"], "BP01;", 9, ["IS01+0000;"], "IS0;"], // NCH vs SFT
      [14, "MD02;", ["GT02;"], "GT0;", 9, ["IS01+0000;"], "IS0;"], // AGC vs SFT
      [17, "MD02;", ["CO000001;", "CO010500;"], "CO01;", 9, ["IS01+0000;"], "IS0;"], // CNT vs SFT
      [32, "MD03;", ["CO020001;", "CO030000;"], "CO03;", 9, ["IS01+0000;"], "IS0;"], // APF vs SFT
    ];
    for (const [fid, modeCmd, setupCmds, query, plainAFid, plainSetup, plainQuery] of cases) {
      this.sim.restore(this.bootSnapshot);
      this.#bindShiftMultiFram(0xc0 + fid, plainAFid);
      this.cat(modeCmd);
      for (const cmd of [...setupCmds, ...plainSetup]) {
        this.cat(cmd);
      }

      const plainInitial = this.cat(plainQuery);
      const v0 = this.cat(query);
      let v4 = v0;
      this.hold("F", () => {
        this.turnMulti(1);
        const v1 = this.cat(query);
        assert.notEqual(
          v1,
          v0,
          `fid=${fid}: click 1 did not change target (popup=0x${this.ram(0xff2031)[0].toString(16)})`,
        );
        assert.equal(this.cat(plainQuery), plainInitial, `fid=${fid}: click 1 mutated plain soft key`);

        this.turnMulti(1);
        const v2 = this.cat(query);
        assert.notEqual(
          v2,
          v1,
          `fid=${fid}: click 2 did not change target (popup=0x${this.ram(0xff2031)[0].toString(16)}, plain=${this.cat(plainQuery)})`,
        );
        assert.equal(this.cat(plainQuery), plainInitial, `fid=${fid}: click 2 mutated plain soft key`);

        this.turnMulti(1);
        const v3 = this.cat(query);
        assert.notEqual(v3, v2, `fid=${fid}: click 3 did not change target`);
        assert.equal(this.cat(plainQuery), plainInitial, `fid=${fid}: click 3 mutated plain soft key`);

        this.turnMulti(-1);
        v4 = this.cat(query);
        assert.equal(v4, v2, `fid=${fid}: reversal (-1) did not return to v2`);
        assert.equal(this.cat(plainQuery), plainInitial, `fid=${fid}: reversal mutated plain soft key`);
      });

      // Immediately after releasing [F] (even while the Shift MULTI
      // DSP-bar or Meter/AGC popup is still visible), plain MULTI
      // must close our popup and adjust the focused plain soft key.
      this.turnMulti(1);
      this.assertOnOperatingScreen();
      assert.notEqual(
        this.cat(plainQuery),
        plainInitial,
        `fid=${fid}: immediate plain MULTI did not adjust plain soft key`,
      );
      assert.equal(
        this.cat(query),
        v4,
        `fid=${fid}: immediate plain MULTI mutated Shift target`,
      );
    }
  }

  test_shifted_dsp_bar_from_active_plain_popup_and_toast(): void {
    // 1. Active plain SFT DSP bar (bit 3, timer 200) -> [F]+turn MULTI
    //    works for DSP-bar (WDH), default TOOL:PWR, and toast (MON) targets,
    //    never mutating SFT and handing plain MULTI cleanly back to SFT.
    const activeBarCases: readonly (readonly [number, string, readonly string[], number, string])[] =
      [
        [0xc0 + 10, "MD02;", ["SH0112;"], 1, "SH0;"], // WDH (DSP bar)
        [0xa5, "MD02;", ["PC050;"], -1, "PC;"], // TOOL:PWR (Menu)
        [0xc0 + 3, "MD02;", ["ML0001;", "ML1020;"], 1, "ML1;"], // MON (toast)
      ];
    for (const [binding, modeCmd, setupCmds, step, query] of activeBarCases) {
      this.sim.restore(this.bootSnapshot);
      this.#bindShiftMultiFram(binding, 9); // A=SFT
      this.cat(modeCmd);
      this.cat("IS01+0000;");
      for (const cmd of setupCmds) {
        this.cat(cmd);
      }

      // Open plain SFT DSP bar with a plain MULTI turn.
      this.turnMulti(1);
      const sftAfterPlain = this.cat("IS0;");
      assert.notEqual(sftAfterPlain, "IS01+0000;", `binding=0x${binding.toString(16)}`);
      assert.ok(Boolean(this.ram(0xff2031)[0] & 0x08), `binding=0x${binding.toString(16)}`);

      // While SFT bar is open, hold [F] and turn MULTI twice.
      const target0 = this.cat(query);
      let target2 = target0;
      this.hold("F", () => {
        this.turnMulti(step);
        const target1 = this.cat(query);
        assert.notEqual(target1, target0, `binding=0x${binding.toString(16)}`);
        assert.equal(this.cat("IS0;"), sftAfterPlain, `binding=0x${binding.toString(16)}`);

        this.turnMulti(step);
        target2 = this.cat(query);
        assert.notEqual(target2, target1, `binding=0x${binding.toString(16)}`);
        assert.equal(this.cat("IS0;"), sftAfterPlain, `binding=0x${binding.toString(16)}`);
      });

      // Immediate plain MULTI returns to SFT, not the Shift target.
      this.turnMulti(1);
      assert.notEqual(this.cat("IS0;"), sftAfterPlain, `binding=0x${binding.toString(16)}`);
      assert.equal(this.cat(query), target2, `binding=0x${binding.toString(16)}`);
    }

    // 2. Active plain toast (MON on [C]) -> [F]+turn MULTI (WDH) -> plain MULTI
    //    returns cleanly to MON without touching WDH.
    this.sim.restore(this.bootSnapshot);
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(new Uint8Array([9, 15, 3]), 0x16e); // A=SFT, B=DNR, C=MON (FRAM_KEYS=0x16E)
    image.set(new Uint8Array([0x53, 0xca, 0xc0 + 10]), FRAM_SM_BASE); // Shift=WDH
    this.sim.loadFram(image);
    this.powerCycle();
    this.cat("MD02;SH0112;ML0000;ML1020;");
    this.tap("C"); // focus C and turn MON ON, opening its toast
    this.turnMulti(1);
    this.assertCat("ML1;", "ML1021;");
    assert.notEqual(this.toastTimer(), 0);
    let w2 = "";
    this.hold("F", () => {
      this.turnMulti(1);
      const w1 = this.cat("SH0;");
      assert.notEqual(w1, "SH0112;");
      this.turnMulti(1);
      w2 = this.cat("SH0;");
      assert.notEqual(w2, w1);
      this.assertCat("ML1;", "ML1021;");
    });
    this.turnMulti(1);
    this.assertCat("ML1;", "ML1022;");
    this.assertCat("SH0;", w2);

    // 3. Releasing [F] immediately closes Shift MULTI's WDH DSP bar (0x534d),
    //    and tapping plain [B] (DNR) opens a stock DSP bar (timer 200) that
    //    stays open across frames and plain MULTI turns.
    this.cat("NR00;RL005;IS01+0000;");
    this.hold("F", () => {
      this.turnMulti(1);
      assert.deepEqual(this.ram(0xff247e, 2), asciiBytes("SM"));
      assert.ok(Boolean(this.ram(0xff2031)[0] & 0x08));
    });
    const w3 = this.cat("SH0;");
    assert.deepEqual(this.ram(0xff247e, 2), new Uint8Array([0x00, 0x00]));
    assert.equal(this.ram(0xff2031)[0] & 0x08, 0);
    this.tap("B"); // focuses DNR and turns it ON (timer = 200)
    this.advance(200);
    assert.ok(Boolean(this.ram(0xff2031)[0] & 0x08));
    this.turnMulti(1);
    assert.equal(this.cat("SH0;"), w3);
    assert.notEqual(this.cat("RL0;"), "RL005;");
  }
}

/** End-to-end Menu 19-xx support on shift-multi with menu-bus + menu-favorites. */
export class ShiftMultiMenuBusTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "menu-bus",
    "swr-tone", // 19-02 (slot 1 -> live 159)
    "swr-hold", // 19-08 (slot 7 -> live 160)
    "menu-favorites",
    "shift-multi",
  ] as const;
  static override readonly contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "shift-multi:menu-probe",
      codeRanges: [[0x52000, 0x521b8]],
      ramRanges: [[0xff8ffc, 0xff9000]],
      framRanges: [[0x5f80, 0x5f84]],
    },
  ];

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(main);
    const written = new Uint8Array(main.length);
    const spec = readSpec(MENU_PROBE);
    const tmp = mkdtempSync(join(tmpdir(), "ft891-shift-multi-probe-"));
    try {
      for (const region of linkTarget(
        spec.targets.main,
        spec.root,
        binutilsDir(),
        session.gccImage,
        join(tmp, "probe"),
      )) {
        applyRegionChecked(image, written, region, {
          board: "main",
          owner: basename(spec.root),
        });
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    return [image, panel];
  }

  test_bind_preview_live_turn_ro_reject_and_cat_fk(): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e; // 18-03
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();

    // 1. Open Menu, scroll to editable 19-08 (live=160), bind via [F]+push MULTI.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(0x9e, { editing: false });
    this.turnMulti(1); // 19-02 (159)
    this.turnMulti(1); // 19-08 (160)
    this.assertInMenu(160, { editing: false });
    this.chord("F", "MULTI");
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x42, 0xca, 7]));

    // 2. Scroll to READ_ONLY 19-96 (live=164): [F]+MULTI binds ['B', 0xca, 95],
    //    [F]+turn MULTI is a safe no-op, and [F]+push MULTI on RX opens Menu browse at 164.
    for (let i = 0; i < 4; i++) {
      this.turnMulti(1);
    }
    this.assertInMenu(164, { editing: false });
    this.chord("F", "MULTI");
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x42, 0xca, 95]));
    this.tap("F");
    this.assertOnOperatingScreen();
    this.hold(
      "F",
      () => {
        this.turnMulti(1);
        this.assertNoToast({ board: "panel" });
      },
      { holdMs: 550 },
    );
    this.chord("F", "MULTI");
    this.assertInMenu(164, { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();

    // Re-bind 19-08 via CAT FK for live-turn test below.
    this.assertCat("FK01Q,MULTI,SHIFT,MENU:1996;", "FK01Q,MULTI,SHIFT,MENU:1996,Y;");
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:1996;");
    this.assertCat("FK01W,MULTI,SHIFT,MENU:1908;", "FK01V,MULTI,SHIFT,MENU:1908;");
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x42, 0xca, 7]));

    // 3. [F]-hold previews "MLT:SWR HOLD"; [F]+turn MULTI live-steps & commits 19-08.
    const beforeVal = this.cat("EX1908;");
    this.hold(
      "F",
      () => {
        this.assertSubLine("MLT:SWR HOLD", { board: "panel" });
        this.turnMulti(1);
        this.assertToast("SWR HOLD", { board: "panel" });
      },
      { holdMs: 550 },
    );
    // Releasing [F] dismisses Shift MULTI toast cleanly.
    this.assertNoToast({ board: "panel" });
    const afterVal = this.cat("EX1908;");
    assert.notEqual(afterVal, beforeVal);
    this.powerCycle();
    assert.equal(this.cat("EX1908;"), afterVal);

    // 4. CAT FK v1 (FKM2): R/Q/W for Menu 19 (including RO 19-96), uninstalled rejection, zero-write no-op.
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:1908;");
    this.assertCat("FK01Q,MULTI,SHIFT,MENU:1902;", "FK01Q,MULTI,SHIFT,MENU:1902,Y;");
    this.assertCat("FK01Q,MULTI,SHIFT,MENU:1996;", "FK01Q,MULTI,SHIFT,MENU:1996,Y;");
    this.assertCat("FK01W,MULTI,SHIFT,MENU:1996;", "FK01V,MULTI,SHIFT,MENU:1996;");
    this.assertCat("FK01Q,MULTI,SHIFT,MENU:1901;", "FK01Q,MULTI,SHIFT,MENU:1901,N;");
    this.assertCat("FK01W,MULTI,SHIFT,MENU:1902;", "FK01V,MULTI,SHIFT,MENU:1902;");
    this.assertFram(FRAM_SM_BASE, new Uint8Array([0x42, 0xca, 1]));
    const writes = this.sim.status().framWriteCount;
    this.assertCat("FK01W,MULTI,SHIFT,MENU:1902;", "FK01V,MULTI,SHIFT,MENU:1902;");
    assert.equal(this.sim.status().framWriteCount, writes);

    // 5. Uninstalled slot (pre-seed ['B', 0xca, 0] for 19-01): preview shows MLT:19-XX N/A,
    //    shifted turn is clean no-op, and FK01R still reports MENU:1901.
    const framUninstalled = Uint8Array.from(this.sim.framBytes());
    framUninstalled.set(new Uint8Array([0x42, 0xca, 0]), FRAM_SM_BASE);
    this.sim.loadFram(framUninstalled);
    this.powerCycle();
    this.hold(
      "F",
      () => {
        this.assertSubLine("MLT:19-XX N/A", { board: "panel" });
        this.turnMulti(1);
        this.assertNoToast({ board: "panel" });
      },
      { holdMs: 550 },
    );
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:1901;");
    this.assertWdtHealthy();
  }
}

/** Verify physical slot_k stability across all three shortcut patches when Menu 19 mods shift. */
export class CrossPatchOrdinalStabilityTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "menu-bus",
    "swr-tone", // 19-02 (slot 1)
    "eco-dim", // 19-04 (slot 3) — inserted before 19-08, shifting live index 160 -> 161!
    "swr-hold", // 19-08 (slot 7 -> live 161)
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
  ] as const;

  test_bindings_for_1908_survive_lower_slot_insertion_across_all_three_patches(): void {
    // Pre-seed FRAM bindings as captured when ONLY 19-02 + 19-08 were installed (slot_k=7):
    //   - menu-favorites slot A: primary 0x9f at 0x5801, sidecar ['B', 7, 0xff, 0xff] at 0x5bf0
    //   - softkey-pages SSB P1 A: hybrid header at 0x5ba0 + ['B', 0, 7, ~7] at 0x5bb4
    //   - shift-multi: ['B', 0xca, 7] at 0x5804
    const fram = Uint8Array.from(this.sim.framBytes());
    fram.set(new Uint8Array([0x46, 0x9f, 0xc5, 0xca]), 0x5800);
    fram.set(new Uint8Array([0x42, 7, 0xff, 0xff]), 0x5bf0);
    fram.set(new Uint8Array([0x42, 0xca, 7]), 0x5804);
    fram.set(
      new Uint8Array([
        0x48, 0, 10, 9, 16, 30, 31, 32, 6, 12, 9, 39, 36, 37, 4, 13, 7, 0xff, 0xff, 0xff,
      ]),
      0x5ba0,
    );
    fram.set(new Uint8Array([0x42, 0, 7, 7 ^ 0xff]), 0x5bb4);
    this.sim.loadFram(fram);
    this.powerCycle();

    // Despite eco-dim (19-04) now occupying live index 160, ALL THREE patches resolve 19-08 (SWR HOLD)!
    this.assertSoftkey(0, "19-08", { board: "panel" });
    this.hold(
      "F",
      () => {
        this.assertSoftkey(0, "19-08", { inverted: true, board: "panel" });
        this.assertSubLine("MLT:SWR HOLD", { board: "panel" });
      },
      { holdMs: 550 },
    );

    // 1. Plain A (softkey-pages -> FMB1) edits SWR HOLD (EX1908), NOT ECO DIM (EX1904).
    const ecoBefore = this.cat("EX1904;");
    const hold0 = this.cat("EX1908;");
    this.tap("A");
    this.assertToast("SWR HOLD", { board: "panel" });
    this.turnMulti(1);
    this.tap("MULTI");
    const hold1 = this.cat("EX1908;");
    assert.notEqual(hold1, hold0);
    assert.equal(this.cat("EX1904;"), ecoBefore);

    // 2. [F]+[A] (menu-favorites) edits SWR HOLD (EX1908), NOT ECO DIM.
    this.chord("F", "A");
    this.assertToast("SWR HOLD", { board: "panel" });
    this.turnMulti(-1);
    this.tap("MULTI");
    assert.equal(this.cat("EX1908;"), hold0);
    assert.equal(this.cat("EX1904;"), ecoBefore);

    // 3. [F]+turn MULTI (shift-multi) edits SWR HOLD (EX1908), NOT ECO DIM.
    this.hold(
      "F",
      () => {
        this.turnMulti(1);
        this.assertToast("SWR HOLD", { board: "panel" });
      },
      { holdMs: 550 },
    );
    assert.equal(this.cat("EX1908;"), hold1);
    assert.equal(this.cat("EX1904;"), ecoBefore);

    // 4. CAT FK v1 reports MENU:1908 on all three resources.
    this.assertCat("FK01R,FAV,A;", "FK01V,FAV,A,MENU:1908;");
    this.assertCat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,MENU:1908;");
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:1908;");
    this.assertWdtHealthy();
  }
}
