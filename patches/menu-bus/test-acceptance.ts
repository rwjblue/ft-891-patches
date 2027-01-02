/** Dual-MCU RadioSim acceptance tests for patches/menu-bus. */

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import {
  UPSTREAM_RECOMMENDED,
  RadioTestCase,
  applyRegionChecked,
  type AcceptanceSession,
  type ContractOverlaySpec,
} from "../../tools/acceptance.ts";
import { ROOT, binutilsDir, linkTarget, readSpec } from "../../tools/patchbuild.ts";

const PROBE = join(ROOT, "tests", "acceptance", "menu-probe", "fixture.toml");
const SUBSCREEN_PROBE = join(ROOT, "tests", "acceptance", "menu-subscreen-probe", "fixture.toml");
const PANEL_MENU_ROWS_BASE = 0xff2a8c;
const PANEL_MENU_ROW_STRIDE = 50;
const MAIN_MENU_SELECTED_INDEX = 0xff8cd6;
const MAIN_MENU_CURSOR_ROW = 0xff8cd7;
const MAIN_RADIO_MODE_FLAGS = 0xff2023;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function readPanelMenuRow(
  tc: RadioTestCase,
  row: number,
): readonly [Uint8Array, Uint8Array, Uint8Array, Uint8Array] {
  const raw = tc.panelRam(
    PANEL_MENU_ROWS_BASE + row * PANEL_MENU_ROW_STRIDE,
    PANEL_MENU_ROW_STRIDE,
  );
  return [raw.subarray(0, 5), raw.subarray(5, 15), raw.subarray(15, 30), raw.subarray(35, 45)];
}

function seedMenuCursor(tc: RadioTestCase, index: number, row = 3): void {
  const fram = Uint8Array.from(tc.sim.framBytes());
  fram[0x0156] = index;
  fram[0x0157] = row;
  tc.sim.loadFram(fram);
  tc.powerCycle();
}

export class EmptyMenuBus extends RadioTestCase {
  static override readonly patches = ["menu-bus"] as const;

  test_empty_bus_matches_stock_and_rejects_ex19(): void {
    const exercise = (): readonly [
      readonly [Uint8Array, Uint8Array],
      readonly [string, string],
      readonly [Uint8Array, number],
    ] => {
      seedMenuCursor(this, 0x9c, 1); // 18-01
      this.longHold("F", { holdMs: 1250 });
      this.assertInMenu(0x9c, { editing: false });
      for (let i = 0; i < 5; i++) {
        this.turnMulti(1);
      }
      // Clamps at 18-03 (0x9e) when no consumers are registered.
      this.assertInMenu(0x9e, { editing: false });
      const menuFrame: readonly [Uint8Array, Uint8Array] = [
        Uint8Array.from(this.lcd()),
        Uint8Array.from(this.panelRam(PANEL_MENU_ROWS_BASE, 4 * PANEL_MENU_ROW_STRIDE)),
      ];
      this.tap("F");
      this.assertOnOperatingScreen();
      const catPair: readonly [string, string] = [this.cat("EX1107;"), this.cat("EX1901;")];
      this.assertWdtHealthy();
      const framPair: readonly [Uint8Array, number] = [
        Uint8Array.from(this.sim.framBytes()),
        this.sim.status().framWriteCount,
      ];
      return [menuFrame, catPair, framPair];
    };

    const frames = exercise();
    assert.equal(frames[1][1], "?;");
    this.restoreBaseline(this.session.bootSnapshot()[0]);
    assert.deepEqual(frames, exercise());
  }

  test_empty_bus_ex1900_fresh_fram_no_writes(): void {
    const writesBefore = this.sim.status().framWriteCount;
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFFF;");
    assert.equal(this.sim.status().framWriteCount, writesBefore);
  }
}

class MenuBusProbeBase extends RadioTestCase {
  static override readonly patches: readonly string[] = ["menu-bus"];
  protected menuHoldMs = 1250;
  // softkey-pages temporarily flashes its 1 s bank hint over the selected
  // row's 10-byte group header right after Menu open; unselected 19-xx rows
  // always retain "MODS      ".
  protected selectedGroupHeaders: readonly Uint8Array[] = [asciiBytes("MODS      ")];
  protected leadingItems: readonly (readonly [Uint8Array, Uint8Array, Uint8Array])[] = [];

  static override readonly contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "menu-bus:probe",
      codeRanges: [[0x52000, 0x521b8]],
      ramRanges: [[0xff8ffc, 0xff9000]],
      framRanges: [[0x5f80, 0x5f84]],
    },
  ];

  static override stackImages(
    this: typeof MenuBusProbeBase,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(main);
    const written = new Uint8Array(main.length);
    const spec = readSpec(PROBE);
    const tmp = mkdtempSync(join(tmpdir(), "ft891-menu-probe-"));
    try {
      for (const region of linkTarget(
        spec.targets.main,
        spec.root,
        binutilsDir(),
        null,
        join(tmp, "probe"),
      )) {
        applyRegionChecked(image, written, region, { board: "main", owner: basename(spec.root) });
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    return [image, panel];
  }

  protected openMenuAt(stockIndex: number, row = 3): void {
    seedMenuCursor(this, stockIndex, row);
    this.longHold("F", { holdMs: this.menuHoldMs });
    this.assertInMenu(stockIndex, { editing: false });
  }

  test_scroll_render_edit_reset_commit_and_rollback_safe_cursor(): void {
    this.openMenuAt(0x9e, 3); // Start on 18-03 LCD VERSION

    // Scroll CW through any leading real items + ceiling probe slots:
    // 19-91 -> 19-93 -> 19-95 -> 19-96, then clamp.
    const probeItems: readonly (readonly [Uint8Array, Uint8Array, Uint8Array])[] = [
      [asciiBytes("19-91"), asciiBytes("PROBE BOOL     "), asciiBytes("OFF       ")],
      [asciiBytes("19-93"), asciiBytes("PROBE ENUM     "), asciiBytes("UP-DN     ")],
      [asciiBytes("19-95"), asciiBytes("PROBE CB       "), asciiBytes("<=1.5     ")],
      [asciiBytes("19-96"), asciiBytes("PROBE RO       "), asciiBytes("42        ")],
    ];
    const allItems = [...this.leadingItems, ...probeItems];
    const probeBase = 159 + this.leadingItems.length;
    for (let i = 0; i < allItems.length; i++) {
      const idx = 159 + i;
      const [num, title, val] = allItems[i];
      this.turnMulti(1);
      assert.equal(this.ram(MAIN_MENU_SELECTED_INDEX)[0], idx);
      const row = this.ram(MAIN_MENU_CURSOR_ROW)[0];
      const [rNum, rGrp, rTitle, rVal] = readPanelMenuRow(this, row);
      assert.deepEqual(rNum, num);
      assert.ok(
        this.selectedGroupHeaders.some(hdr => bytesEqual(rGrp, hdr)),
        `unexpected group header ${Buffer.from(rGrp).toString("ascii")}`,
      );
      assert.deepEqual(rTitle, title);
      assert.deepEqual(rVal, val);
    }
    // Once 4 custom items fill the window, unselected rows still carry "MODS      ".
    assert.deepEqual(readPanelMenuRow(this, 0)[1], asciiBytes("MODS      "));

    // Extra CW turn clamps cleanly at last item (19-96)
    const lastIdx = probeBase + 3;
    this.turnMulti(1);
    assert.equal(this.ram(MAIN_MENU_SELECTED_INDEX)[0], lastIdx);

    // READ_ONLY item (19-96): MULTI edit + turn + CLAR leaves value 42 unchanged
    this.tap("MULTI");
    assert.equal(Boolean(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x04), true);
    this.turnMulti(1);
    this.tap("CLAR");
    const [, , , roVal] = readPanelMenuRow(this, this.ram(MAIN_MENU_CURSOR_ROW)[0]);
    assert.deepEqual(roVal, asciiBytes("42        "));
    this.tap("MULTI");
    assert.equal(Boolean(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x04), false);

    // Step back to 19-93 (probeBase + 1), edit -> CW to HYBRID -> CLAR reset to UP-DN -> CW to HYBRID -> MULTI commit
    this.turnMulti(-1); // 19-95
    this.turnMulti(-1); // 19-93
    assert.equal(this.ram(MAIN_MENU_SELECTED_INDEX)[0], probeBase + 1);
    this.tap("MULTI");
    assert.equal(Boolean(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x04), true);

    const beforeLcd = this.lcd();
    this.turnMulti(1); // UP-DN (1) -> HYBRID (2)
    this.assertLcdChanged(beforeLcd);
    const row = this.ram(MAIN_MENU_CURSOR_ROW)[0];
    assert.deepEqual(readPanelMenuRow(this, row)[3], asciiBytes("HYBRID    "));

    this.tap("CLAR"); // Reset to default (1 = UP-DN)
    assert.deepEqual(readPanelMenuRow(this, row)[3], asciiBytes("UP-DN     "));

    this.turnMulti(1); // Back to HYBRID (2)
    this.tap("MULTI"); // Commit to FRAM + clear edit bit 2
    const flags = this.ram(MAIN_RADIO_MODE_FLAGS)[0];
    assert.equal(Boolean(flags & 0x04), false);
    // Custom edit must NOT set stock's sticky bit 1 (0x02) dirty flag
    assert.equal(Boolean(flags & 0x02), false);

    // Exit Menu with [F] while on 19-93: FRAM 0x0156 must clamp <= 0x9e (rollback safety)
    this.tap("F");
    this.assertOnOperatingScreen();
    const fram = this.sim.framBytes();
    assert.ok(fram[0x0156] <= 0x9e);
    assert.deepEqual(fram.subarray(0x5f80, 0x5f84), new Uint8Array([0x4d, 0x00, 0x02, 0x00]));

    // Power cycle and confirm persisted HYBRID value & pinned bitmap bit (slot 92 = byte 11 bit 4 -> 0xEF)
    this.powerCycle();
    assert.equal(this.cat("EX1993;"), "EX19932;");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFEF;");

    // Re-open Menu on 19-93: enter edit mode & exit without turning -> leaves pinned bit 0 untouched
    this.openMenuAt(0x9e, 3);
    for (let i = 0; i < 2 + this.leadingItems.length; i++) {
      this.turnMulti(1); // advance to 19-93
    }
    this.tap("MULTI");
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFEF;");

    // Re-open Menu on 19-93: press [CLAR] + [MULTI] -> resets value to default (1) AND restores bitmap bit to 1!
    this.openMenuAt(0x9e, 3);
    for (let i = 0; i < 2 + this.leadingItems.length; i++) {
      this.turnMulti(1); // advance to 19-93
    }
    this.tap("MULTI");
    this.tap("CLAR");
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();
    assert.equal(this.cat("EX1993;"), "EX19931;");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFFF;");

    // Enter edit mode on 19-91 (unpinned), exit without changing -> leaves bit 1 untouched!
    // Then enter edit mode on 19-91, turn MULTI, exit via [F] without committing -> leaves bit 1 untouched!
    this.openMenuAt(0x9e, 3);
    for (let i = 0; i < 1 + this.leadingItems.length; i++) {
      this.turnMulti(1); // advance to 19-91
    }
    this.tap("MULTI");
    this.tap("MULTI");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFFF;");
    this.tap("MULTI");
    this.turnMulti(1);
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFFF;");
    this.assertWdtHealthy();
  }

  test_mbh1_abi_marker_and_trampolines_placed_at_fixed_addresses(): void {
    const cls = this.constructor as typeof MenuBusProbeBase;
    const [main] = cls.stackImages(this.session);
    assert.deepEqual(main.subarray(0x51180, 0x51184), asciiBytes("MBB1"));
    assert.deepEqual(main.subarray(0x51184, 0x51188), asciiBytes("MBH1"));
    for (const addr of [0x51188, 0x5118c, 0x51190, 0x51194, 0x51198]) {
      assert.equal(main[addr], 0x5a); // H8SX jmp @aa:24
    }
  }

  test_cat_ex19_read_write_errors_and_live_menu_refresh(): void {
    // Initial reads across populated, uninstalled, and out-of-range slots
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFFF;");
    assert.equal(this.cat("EX1991;"), "EX19910;");
    assert.equal(this.cat("EX1993;"), "EX19931;");
    assert.equal(this.cat("EX1995;"), "EX19950;");
    assert.equal(this.cat("EX1996;"), "EX1996042;");
    assert.equal(this.cat("EX1992;"), "?;"); // uninstalled gap slot 91
    assert.equal(this.cat("EX1997;"), "?;");

    // Reject invalid writes (out of range, wrong width, READ_ONLY) & leave bitmap untouched
    assert.equal(this.cat("EX19912;"), "?;");
    assert.equal(this.cat("EX199302;"), "?;");
    assert.equal(this.cat("EX1996050;"), "?;");
    assert.equal(this.cat("EX1996;"), "EX1996042;");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFFF;");

    // Reject invalid EX1900 reset commands
    assert.equal(this.cat("EX1900R00;"), "?;");
    assert.equal(this.cat("EX1900R97;"), "?;");
    assert.equal(this.cat("EX1900X91;"), "?;");
    assert.equal(this.cat("EX1900R0A;"), "?;");
    assert.equal(this.cat("EX1900R1;"), "?;");
    assert.equal(this.cat("EX1900R001;"), "?;");
    assert.equal(this.cat("EX19000;"), "?;");

    // Stock EX passes through untouched
    assert.ok(this.cat("EX1107;").startsWith("EX1107"));

    // Valid CAT writes persist immediately and pin slots 90 (19-91 -> byte 11 bit 2 = 0x04)
    // and 94 (19-95 -> byte 11 bit 6 = 0x40) -> byte 11 = 0xFF & ~0x44 = 0xBB.
    assert.equal(this.cat("EX19911;"), "");
    assert.equal(this.cat("EX19953;"), "");
    assert.equal(this.cat("EX1991;"), "EX19911;");
    assert.equal(this.cat("EX1995;"), "EX19953;");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFBB;");
    this.powerCycle();
    assert.equal(this.cat("EX1991;"), "EX19911;");
    assert.equal(this.cat("EX1995;"), "EX19953;");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFBB;");

    // CAT EX1900R91; restores slot 90 bit to 1 (0xBF) while preserving value EX19911;
    assert.equal(this.cat("EX1900R91;"), "");
    assert.equal(this.cat("EX1991;"), "EX19911;");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFBF;");
    this.powerCycle();
    assert.equal(this.cat("EX1991;"), "EX19911;");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFBF;");

    // Live LCD Menu screen refreshes when CAT EX19910; arrives while Menu is open
    this.openMenuAt(0x9e, 3);
    for (let i = 0; i < 1 + this.leadingItems.length; i++) {
      this.turnMulti(1); // advance to 19-91 (currently ON)
    }
    const row = this.ram(MAIN_MENU_CURSOR_ROW)[0];
    assert.deepEqual(readPanelMenuRow(this, row)[0], asciiBytes("19-91"));
    assert.deepEqual(readPanelMenuRow(this, row)[3], asciiBytes("ON        "));
    assert.equal(this.cat("EX19910;", { waitMs: 250 }), "");
    assert.deepEqual(readPanelMenuRow(this, row)[3], asciiBytes("OFF       "));
    this.assertWdtHealthy();
  }
}

export class MenuBusProbe extends MenuBusProbeBase {}

export class MenuBusDocScreenshot extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "tx-bus",
    "swr-meter",
    "menu-bus",
    "atas-tune",
    "swr-tone",
    "scope-auto-level",
    "eco-dim",
  ] as const;

  static override readonly contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "menu-bus:subscreen-probe",
      codeRanges: [[0x511a0, 0x51458]],
      ramRanges: [[0xff9a00, 0xff9a08]],
      framRanges: [[0x5f84, 0x5f88]],
    },
  ];

  static override stackImages(
    this: typeof MenuBusDocScreenshot,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(main);
    const written = new Uint8Array(main.length);
    const spec = readSpec(SUBSCREEN_PROBE);
    const tmp = mkdtempSync(join(tmpdir(), "ft891-menu-doc-subprobe-"));
    try {
      for (const region of linkTarget(
        spec.targets.main,
        spec.root,
        binutilsDir(),
        null,
        join(tmp, "subprobe"),
      )) {
        applyRegionChecked(image, written, region, { board: "main", owner: basename(spec.root) });
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    return [image, panel];
  }

  testDocScreenshot(): void {
    seedMenuCursor(this, 0x9e, 3); // 18-03 LCD VERSION
    this.longHold("F", { holdMs: 1250 });
    this.assertInMenu(0x9e, { editing: false });
    // Step into the 4 real operator 19-01..19-04 MODS rows.
    for (let i = 0; i < 4; i++) {
      this.turnMulti(1);
    }
    assert.deepEqual(readPanelMenuRow(this, 0)[0], asciiBytes("19-01"));
    assert.deepEqual(readPanelMenuRow(this, 1)[0], asciiBytes("19-02"));
    assert.deepEqual(readPanelMenuRow(this, 2)[0], asciiBytes("19-03"));
    assert.deepEqual(readPanelMenuRow(this, 3)[0], asciiBytes("19-04"));
    assert.deepEqual(readPanelMenuRow(this, 0)[1], asciiBytes("MODS      "));
    const menuRowsFb = Uint8Array.from(this.lcd());

    // Step to 19-92 SUBSCREEN DEMO, open the interactive 0x40 sub-screen, and invert row 1 in edit mode.
    this.turnMulti(1);
    assert.deepEqual(readPanelMenuRow(this, 3)[0], asciiBytes("19-92"));
    this.tap("MULTI");
    this.turnMulti(1);
    this.tap("MULTI");
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x0c, 0x0c);
    assert.deepEqual(readPanelMenuRow(this, 0)[0], asciiBytes("SUB-0"));
    assert.deepEqual(readPanelMenuRow(this, 1)[0], asciiBytes("SUB-1"));
    const subscreenFb = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("menu-bus", [
      { fb: menuRowsFb, label: "Menu 19-xx MODS rows" },
      { fb: subscreenFb, label: "Interactive 0x40 sub-screen (row 1 editing)" },
    ]);
  }
}

export class StackedMenuBusProbe extends MenuBusProbeBase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "lifecycle-bus",
    "function-pages",
    "softkey-pages",
    "menu-favorites",
    "shift-multi",
    "build-version",
    "mode-select",
    "eco-dim",
    "menu-bus",
  ] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;
  protected override menuHoldMs = 2250; // key-bus extends [F] Menu hold to 2.0 s
  protected override selectedGroupHeaders = [asciiBytes("MODS      "), asciiBytes("SSB: A B C")];
  protected override leadingItems = [
    [asciiBytes("19-04"), asciiBytes("ECO DIM        "), asciiBytes("OFF       ")],
  ] as const;

  test_build_version_1801_and_menu_mods_coexist_with_19xx(): void {
    // Open at 18-03 (row 3) -> turn CW once -> 4-row screen shows 18-01, 18-02, 18-03, 19-04 (eco-dim)
    this.openMenuAt(0x9e, 3);
    this.turnMulti(1);
    assert.equal(this.ram(MAIN_MENU_SELECTED_INDEX)[0], 159);
    assert.equal(this.ram(MAIN_MENU_CURSOR_ROW)[0], 3);

    // Row 0 is 18-01 MAIN: build-version's live 0x0253a2 hook must still populate its code
    const [num0, , , val0] = readPanelMenuRow(this, 0);
    assert.deepEqual(num0, asciiBytes("18-01"));
    // Stock 18-01 starts with "V01-10"; build-version replaces with 10-char DDD-MMMMMM
    assert.notDeepEqual(val0.subarray(0, 6), asciiBytes("V01-10"));
    assert.deepEqual(val0.subarray(3, 4), asciiBytes("-"));

    // Row 3 is 19-04 ECO DIM
    const [num3, , title3] = readPanelMenuRow(this, 3);
    assert.deepEqual(num3, asciiBytes("19-04"));
    assert.deepEqual(title3, asciiBytes("ECO DIM        "));

    // Holding A on 19-04 (slot 3 = eco-dim) passes through softkey-pages to
    // menu-favorites, which stores tag 0x9f in 0x5801 and slot_k=3 in 0x5bf1.
    this.longHold("A", { holdMs: 1100 });
    assert.deepEqual(
      this.sim.framBytes().subarray(0x5800, 0x5804),
      new Uint8Array([0x46, 0x9f, 0xc5, 0xca]),
    );
    assert.deepEqual(
      this.sim.framBytes().subarray(0x5bf0, 0x5bf4),
      new Uint8Array([0x42, 0x03, 0xff, 0xff]),
    );

    // Edit 19-04 (slot 3 -> byte 0 bit 3 -> 0xF7), commit, exit Menu, and verify bitmap + MODE SELECT
    this.tap("MULTI");
    this.turnMulti(1);
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.cat("EX1900;"), "EX1900F7FFFFFFFFFFFFFFFFFFFFFF;");

    // Reset slot 3 via EX1900R04;, bind 19-04 to F+MULTI (shift-multi), step via F+turn MULTI -> re-pins slot 3!
    assert.equal(this.cat("EX1900R04;"), "");
    assert.equal(this.cat("EX1900;"), "EX1900FFFFFFFFFFFFFFFFFFFFFFFF;");
    this.openMenuAt(0x9e, 3);
    this.turnMulti(1); // 19-04
    this.chord("F", "MULTI"); // bind 19-04 to F+MULTI (shift-multi)
    this.tap("F");
    this.assertOnOperatingScreen();
    this.hold(
      "F",
      () => {
        this.turnMulti(-1); // step 19-04 ON -> OFF via mb_api_step_and_commit
      },
      { holdMs: 550 },
    );
    assert.equal(this.cat("EX1904;"), "EX19040;");
    assert.equal(this.cat("EX1900;"), "EX1900F7FFFFFFFFFFFFFFFFFFFFFF;");

    // bandupdown v3.0 suppresses stock key processing while BAND is held, so open MODE SELECT via MODS -> MODE.
    this.tap("F");
    for (let i = 0; i < 10 && this.ram(0xff9050)[0] !== 1; i++) {
      this.tap("F");
    }
    assert.equal(this.ram(0xff9050)[0], 1, "MODS page did not appear when cycling F-LIST");
    this.tap("MULTI");
    assert.equal(Boolean(this.ram(0xff2031)[0] & 0x20), true); // MODE SELECT open
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}

class MenuBusSubscreenProbeBase extends RadioTestCase {
  static override readonly patches: readonly string[] = ["menu-bus"];
  protected menuHoldMs = 1250;
  protected leadingCount = 0;

  static override readonly contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "menu-bus:subscreen-probe",
      codeRanges: [[0x511a0, 0x51458]],
      ramRanges: [[0xff9a00, 0xff9a08]],
      framRanges: [[0x5f84, 0x5f88]],
    },
  ];

  static override stackImages(
    this: typeof MenuBusSubscreenProbeBase,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(main);
    const written = new Uint8Array(main.length);
    const spec = readSpec(SUBSCREEN_PROBE);
    const tmp = mkdtempSync(join(tmpdir(), "ft891-menu-subprobe-"));
    try {
      for (const region of linkTarget(
        spec.targets.main,
        spec.root,
        binutilsDir(),
        null,
        join(tmp, "subprobe"),
      )) {
        applyRegionChecked(image, written, region, { board: "main", owner: basename(spec.root) });
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    return [image, panel];
  }

  test_subscreen_enter_navigate_edit_clar_return_and_exit_menu(): void {
    seedMenuCursor(this, 0x9e, 3); // 18-03 LCD VERSION
    this.longHold("F", { holdMs: this.menuHoldMs });
    this.assertInMenu(0x9e, { editing: false });

    for (let i = 0; i < 1 + this.leadingCount; i++) {
      this.turnMulti(1);
    }
    const targetIdx = 159 + this.leadingCount;
    assert.equal(this.ram(MAIN_MENU_SELECTED_INDEX)[0], targetIdx);
    const savedRow = this.ram(MAIN_MENU_CURSOR_ROW)[0];
    assert.deepEqual(readPanelMenuRow(this, savedRow)[0], asciiBytes("19-92"));
    assert.deepEqual(readPanelMenuRow(this, savedRow)[2], asciiBytes("SUBSCREEN DEMO "));
    assert.deepEqual(readPanelMenuRow(this, savedRow)[3], asciiBytes("3         "));

    // Press MULTI -> enters 4-row 0x40 sub-screen while keeping Menu bit 3 + edit bit 2 set.
    this.tap("MULTI");
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x0c, 0x0c);
    assert.deepEqual(readPanelMenuRow(this, 0)[0], asciiBytes("SUB-0"));
    assert.deepEqual(readPanelMenuRow(this, 0)[1], asciiBytes("DEMO      "));
    assert.deepEqual(readPanelMenuRow(this, 0)[2], asciiBytes("ROW 0          "));
    assert.deepEqual(readPanelMenuRow(this, 0)[3], asciiBytes("V=3       "));
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("V=4       "));
    assert.deepEqual(readPanelMenuRow(this, 2)[3], asciiBytes("V=5       "));
    assert.deepEqual(readPanelMenuRow(this, 3)[3], asciiBytes("V=6       "));

    // CCW at row 0 must clamp to row 0 (not wrap to 255).
    this.turnMulti(-1);
    assert.equal(this.ram(0xff9a01)[0], 0);

    // Turn MULTI CW -> selects row 1; press MULTI -> enter row-1 value edit;
    // CCW past 0 clamps at 0 (not 255), then CW to V=6; press MULTI -> save.
    this.turnMulti(1);
    this.tap("MULTI");
    for (let i = 0; i < 6; i++) {
      this.turnMulti(-1);
    }
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("V=0       "));
    assert.equal(this.ram(0xff9a05)[0], 0);
    for (let i = 0; i < 6; i++) {
      this.turnMulti(1);
    }
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("V=6       "));
    this.tap("MULTI"); // exit inner edit & save to FRAM (still inside sub-screen)
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x0c, 0x0c);

    // Move back to row 0, edit -> CW -> V=4 -> CW -> V=5 -> CLAR reset -> V=3 -> CW -> V=4 -> [F] exits inner edit (stays in sub-screen!).
    this.turnMulti(-1);
    this.tap("MULTI");
    this.turnMulti(1);
    this.turnMulti(1);
    assert.deepEqual(readPanelMenuRow(this, 0)[3], asciiBytes("V=5       "));
    this.tap("CLAR");
    assert.deepEqual(readPanelMenuRow(this, 0)[3], asciiBytes("V=3       "));
    this.turnMulti(1);
    assert.deepEqual(readPanelMenuRow(this, 0)[3], asciiBytes("V=4       "));
    this.tap("F"); // 1st [F] exits inner value edit, stays in sub-screen
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x0c, 0x0c);
    assert.deepEqual(readPanelMenuRow(this, 0)[0], asciiBytes("SUB-0"));

    // 2nd [F] exits sub-screen back to exact 19-92 Menu row (bit 3=1, bit 2=0, cursor preserved)!
    this.tap("F");
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x0c, 0x08);
    assert.equal(this.ram(MAIN_MENU_SELECTED_INDEX)[0], targetIdx);
    assert.equal(this.ram(MAIN_MENU_CURSOR_ROW)[0], savedRow);
    assert.deepEqual(readPanelMenuRow(this, savedRow)[0], asciiBytes("19-92"));
    assert.deepEqual(readPanelMenuRow(this, savedRow)[3], asciiBytes("4         "));

    // 3rd [F] exits Menu cleanly to operating screen with rollback-safe FRAM 0x0156 <= 0x9e!
    this.tap("F");
    this.assertOnOperatingScreen();
    const fram = this.sim.framBytes();
    assert.ok(fram[0x0156] <= 0x9e);
    assert.deepEqual(fram.subarray(0x5f84, 0x5f88), new Uint8Array([0x53, 4, 6, 5]));

    // Power cycle -> CAT EX1992 reads persisted value 4, CAT write EX19927 persists 7.
    this.powerCycle();
    assert.equal(this.cat("EX1992;"), "EX19924;");
    assert.equal(this.cat("EX19927;"), "");
    assert.equal(this.cat("EX1992;"), "EX19927;");
    this.assertWdtHealthy();
  }
}

export class MenuBusSubscreenProbe extends MenuBusSubscreenProbeBase {}

export class StackedMenuBusSubscreenProbe extends MenuBusSubscreenProbeBase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "lifecycle-bus",
    "function-pages",
    "softkey-pages",
    "menu-favorites",
    "shift-multi",
    "menu-bus",
  ] as const;
  protected override menuHoldMs = 2250;
}
