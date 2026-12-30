/** Acceptance tests for patches/menu-favorites on the full dual-MCU simulator. */

import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  applyRegionChecked,
  EmbeddedMainTestCase,
  MAIN_SOFT_KEY_ASSIGNMENTS,
  OP_OFF_TOAST_CENTER,
  patchRegions,
  RadioTestCase,
  readUpstreamPatch,
  SkipTestError,
  type AcceptanceSession,
  type ContractOverlaySpec,
} from "../../tools/acceptance.ts";
import { binutilsDir, linkTarget, readSpec, ROOT } from "../../tools/patchbuild.ts";
import { parseToml } from "../../tools/toml.ts";

interface VectorsData {
  readonly exchange: {
    readonly preset: string;
    readonly resources: readonly string[];
    readonly probe: readonly [string, string];
    readonly before: readonly [string, string];
    readonly change: readonly [string, string];
    readonly verify: readonly [string, string];
  };
  readonly bindings: readonly (readonly [string, string, string, string, string, string])[];
  readonly limits: {
    readonly write: string;
    readonly request: string;
    readonly reply: string;
  };
  readonly transport: readonly (readonly [string, string])[];
  readonly reject: readonly (readonly [string, string, string])[];
  readonly blocked: {
    readonly request: string;
    readonly error: string;
  };
}

interface StockActionsData {
  readonly menu_counts: readonly number[];
  readonly fav_excluded: readonly number[];
  readonly functions: Readonly<Record<string, number>>;
}

const FIXTURES = join(ROOT, "tests", "fixtures", "fk-v1");
const MENU_PROBE = join(ROOT, "tests", "acceptance", "menu-probe", "fixture.toml");
const VECTORS = JSON.parse(
  readFileSync(join(FIXTURES, "vectors.json"), "utf8"),
) as VectorsData;
const STOCK = parseToml(readFileSync(join(FIXTURES, "actions.toml"), "utf8"))
  .stock as unknown as StockActionsData;

const FRAM_KEYS = 0x16e;
const FRAM_FAV_BASE = 0x5800;
const FRAM_FAV_MB_BASE = 0x5bf0;
const POWER_TITLES = [
  "HF SSB PWR",
  "HF AM PWR",
  "HF PWR",
  "50M SSB PWR",
  "50M AM PWR",
  "50M PWR",
] as const;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function latin1Bytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "latin1"));
}

function decodeAscii(bytes: Uint8Array): string {
  return Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("ascii");
}

function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  return Buffer.compare(a, b) === 0;
}

function assertBytesEqual(actual: Uint8Array, expected: Uint8Array, message?: string): void {
  assert.equal(Buffer.compare(actual, expected), 0, message);
}

function bytesContains(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

function concatBytes(...parts: readonly Uint8Array[]): Uint8Array {
  let total = 0;
  for (const p of parts) total += p.length;
  const out = new Uint8Array(total);
  let off = 0;
  for (const p of parts) {
    out.set(p, off);
    off += p.length;
  }
  return out;
}

function repeatBytes(src: Uint8Array, count: number): Uint8Array {
  const out = new Uint8Array(src.length * count);
  for (let i = 0; i < count; i++) {
    out.set(src, i * src.length);
  }
  return out;
}

function isAsciiSpace(b: number): boolean {
  return b === 0x20 || (b >= 0x09 && b <= 0x0d);
}

function trimBytes(bytes: Uint8Array): Uint8Array {
  let start = 0;
  let end = bytes.length;
  while (start < end && isAsciiSpace(bytes[start])) start += 1;
  while (end > start && isAsciiSpace(bytes[end - 1])) end -= 1;
  return Uint8Array.from(bytes.subarray(start, end));
}

function trimEndBytes(bytes: Uint8Array): Uint8Array {
  let end = bytes.length;
  while (end > 0 && isAsciiSpace(bytes[end - 1])) end -= 1;
  return Uint8Array.from(bytes.subarray(0, end));
}

function padEndBytes(bytes: Uint8Array, width: number, fill = 0x20): Uint8Array {
  if (bytes.length >= width) return Uint8Array.from(bytes);
  const out = new Uint8Array(width).fill(fill);
  out.set(bytes, 0);
  return out;
}

function pad2(n: number): string {
  return String(n).padStart(2, "0");
}

function pad3(n: number): string {
  return String(n).padStart(3, "0");
}

function bootSnapshot(t: RadioTestCase): Uint8Array {
  const snap = (t.constructor as typeof RadioTestCase)._bootSnapshot;
  assert.ok(snap !== null, "boot snapshot not initialized");
  return snap;
}

function assertCatPair(t: RadioTestCase, pair: readonly [string, string]): void {
  t.assertCat(pair[0], pair[1]);
}

// --- Shared LiveFavorites helpers and test bodies ---

function seedLiveFavorites(t: RadioTestCase): void {
  const image = Uint8Array.from(t.sim.framBytes());
  image.set(latin1Bytes("F\x0c\x84\x62"), FRAM_FAV_BASE);
  t.sim.loadFram(image);
  t.powerCycle();
}

function assertChoice(t: RadioTestCase, title: string, value: Uint8Array): void {
  t.assertOnOperatingScreen();
  t.assertToast(title, { board: "panel" });
  const pos = OP_OFF_TOAST_CENTER;
  const expected = concatBytes(padEndBytes(asciiBytes(title), 14), padEndBytes(value, 14));
  assertBytesEqual(t.operatingPayload({ board: "panel" }).subarray(pos, pos + 28), expected);
}

function assertPower(t: RadioTestCase, title: (typeof POWER_TITLES)[number], watts: number): void {
  t.assertOnOperatingScreen();
  t.assertToast(title, { board: "panel" });
  const pos = OP_OFF_TOAST_CENTER;
  const payload = t.operatingPayload({ board: "panel" });
  const expected = asciiBytes(`${title.padEnd(14)}${`${watts}W`.padEnd(14)}`);
  assertBytesEqual(payload.subarray(pos, pos + 28), expected);
  t.assertRam(0xff8dcc + POWER_TITLES.indexOf(title), new Uint8Array([watts]));
}

function runDefaultChoicesMatchStockEditorAndPanel(t: RadioTestCase): void {
  // Walk both ends and every choice via normal Menu edit, then replay
  // the same turns via Shift. Read the two packed bytes, not CAT MD
  // (which reports VFO mode, not the global BFO setting).
  const cases: readonly (readonly [string, number, string, number])[] = [
    ["A", 0x0c, "KEYER TYPE", 5],
    ["C", 0x62, "SSB BFO", 2],
  ];
  for (const [key, index, title, maximum] of cases) {
    t.sim.restore(bootSnapshot(t));
    const image = Uint8Array.from(t.sim.framBytes());
    image[0x156] = index;
    t.sim.loadFram(image);
    t.powerCycle();
    t.longHold("F", { holdMs: 2250 });
    t.assertInMenu(index, { editing: false });
    t.tap("MULTI");
    t.assertInMenu(index, { editing: true });

    const steps = [
      0,
      ...Array.from({ length: maximum + 1 }, () => -1),
      ...Array.from({ length: maximum + 1 }, () => 1),
      -1,
    ];
    const reference: Array<readonly [number, Uint8Array, Uint8Array]> = [];
    for (const step of steps) {
      if (step !== 0) t.turnMulti(step);
      const row = t.ram(0xff8cd7)[0];
      const field = t.panelRam(0xff2a91 + 50 * row + 10, 35);
      assertBytesEqual(trimBytes(field.subarray(0, 20)), asciiBytes(title));
      const value = trimEndBytes(field.subarray(20));
      assert.ok(value.length > 0 && value.length <= 14, `unexpected value length ${value.length}`);
      reference.push([step, Uint8Array.from(t.ram(0xff8d6c, 2)), value]);
    }
    const distinctValues = new Set(reference.map(([, , v]) => Buffer.from(v).toString("latin1")));
    assert.equal(distinctValues.size, maximum + 1, title);

    t.sim.restore(bootSnapshot(t));
    seedLiveFavorites(t);
    const cursor = Uint8Array.from(t.ram(0xff8cd6, 2));
    // Shift MULTI seeds its own dial record on first F preview.
    // Isolate recall, including release, from that earlier event.
    let before!: Uint8Array;
    t.hold("F", () => {
      before = Uint8Array.from(t.sim.framBytes());
      t.tap(key);
    });
    let previous: Uint8Array | null = null;
    for (const [step, expected, value] of reference) {
      if (step !== 0) {
        const old = Uint8Array.from(t.lcd());
        t.turnMulti(step);
        if (previous === null || !bytesEqual(value, previous)) {
          t.assertLcdChanged(old, { region: [36, 28, 88, 9] });
        }
      } else {
        assertBytesEqual(t.sim.framBytes(), before);
      }
      assertChoice(t, title, value);
      t.assertRam(0xff8d6c, expected);
      t.assertRam(0xff8cd6, cursor);
      previous = value;
    }
    t.tap("MULTI");
    t.powerCycle();
    const last = reference[reference.length - 1];
    t.assertRam(0xff8d6c, last[1]);
    t.assertRam(0xff8cd6, cursor);
    t.chord("F", key);
    assertChoice(t, title, last[2]);
    t.assertWdtHealthy();
  }
}

function runChoiceCancelTimeoutAndTxNeverEdit(t: RadioTestCase): void {
  seedLiveFavorites(t);
  const original = Uint8Array.from(t.ram(0xff8d6c, 2));
  let before!: Uint8Array;
  t.hold("F", () => {
    before = Uint8Array.from(t.sim.framBytes());
    t.tap("A");
  });
  assertChoice(t, "KEYER TYPE", asciiBytes("ELEKEY-B"));
  t.tap("F");
  t.assertRam(0xff9060, new Uint8Array(4));
  t.chord("F", "C");
  assertChoice(t, "SSB BFO", asciiBytes("AUTO"));
  t.advance(3200);
  t.assertRam(0xff9060, new Uint8Array(4));
  assertBytesEqual(t.sim.framBytes(), before);
  t.cat("FA014200000;");
  t.chord("F", "C");
  t.ptt(true);
  assert.ok((t.ram(0xff2011)[0] & 0x80) !== 0);
  t.assertRam(0xff9060, new Uint8Array(4));
  t.turnMulti(-1);
  t.ptt(false);
  t.turnMulti(-1);
  t.assertRam(0xff8d6c, original);
  t.assertWdtHealthy();
}

function runReleaseTurnDismissAndRestoreCursor(t: RadioTestCase): void {
  seedLiveFavorites(t);
  const cursor = Uint8Array.from(t.ram(0xff8cd6, 2));
  const favorites = Uint8Array.from(t.fram(FRAM_FAV_BASE, 4));
  t.chord("F", "B");
  assertPower(t, "HF SSB PWR", 50);
  t.assertFram(FRAM_FAV_BASE, favorites);
  for (const [step, watts] of [
    [-1, 49],
    [-1, 48],
    [1, 49],
  ] as const) {
    const before = Uint8Array.from(t.lcd());
    t.turnMulti(step);
    assertPower(t, "HF SSB PWR", watts);
    t.assertLcdChanged(before, { region: [36, 28, 88, 9] });
    t.assertCat("PC;", `PC${pad3(watts)};`);
    t.assertRam(0xff8cd6, cursor);
  }
  t.tap("MULTI");
  t.assertOnOperatingScreen();
  assert.equal(t.toast({ board: "panel" }), null);
  t.turnMulti(1);
  t.assertCat("PC;", "PC049;");
  t.powerCycle();
  t.assertCat("EX1601;", "EX1601049;");
  t.assertRam(0xff8cd6, cursor);
  t.assertFram(FRAM_FAV_BASE, favorites);
  t.assertWdtHealthy();
}

function runLimitsTimeoutAndNextFTap(t: RadioTestCase): void {
  seedLiveFavorites(t);
  t.chord("F", "B");
  // RadioSim factory defaults select the 50 W variant. Let the stock
  // editor decide both limits; don't assume the same cap on hardware.
  for (const [step, watts] of [
    [1, 50],
    [-46, 5],
    [-1, 5],
    [1, 6],
  ] as const) {
    t.turnMulti(step);
    assertPower(t, "HF SSB PWR", watts);
  }
  t.advance(2200);
  assertPower(t, "HF SSB PWR", 6);
  t.advance(1100);
  assert.equal(t.toast({ board: "panel" }), null);
  t.turnMulti(1);
  t.assertCat("PC;", "PC006;");
  t.tap("F");
  t.assertInFlist();
  t.assertWdtHealthy();
}

function runTxCancelsWithoutRearmingOnRx(t: RadioTestCase): void {
  seedLiveFavorites(t);
  t.cat("FA014200000;");
  t.chord("F", "B");
  assertPower(t, "HF SSB PWR", 50);
  t.ptt(true);
  assert.ok((t.ram(0xff2011)[0] & 0x80) !== 0);
  t.assertRam(0xff9060, new Uint8Array(4));
  t.turnMulti(-1);
  t.assertRam(0xff8dcc, new Uint8Array([50]));
  t.ptt(false);
  t.turnMulti(-1);
  t.assertCat("PC;", "PC050;");
  assert.equal(t.toast({ board: "panel" }), null);
  t.assertWdtHealthy();
}

// --- Shared OwnedLayout, LegacyPagesStack, and MultiLayout helpers ---

function assertNoGlobalKeys(
  t: RadioTestCase,
  options: { pages?: boolean; modes?: boolean } = {},
): void {
  const pages = options.pages ?? false;
  const modes = options.modes ?? false;
  const image = Uint8Array.from(t.sim.framBytes());
  const live = Uint8Array.from(t.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 4));
  const writes = t.sim.status().framWriteCount;
  let resources: readonly string[] = VECTORS.exchange.resources;
  if (pages && modes) {
    resources = [
      resources[0],
      "FK01C,01,MODEKEYS,FFF,02;",
      "FK01C,02,PAGES,038,03;",
      "FK01C,03,END;",
    ];
    t.assertCat("FK01R,PAGES,P1A;", "FK01E,SLOT;");
  } else if (pages) {
    resources = [resources[0], "FK01C,01,PAGES,03F,02;", "FK01C,02,END;"];
    t.assertCat("FK01R,MODEKEYS,CWA;", "FK01E,RESOURCE;");
  } else if (modes) {
    resources = [resources[0], "FK01C,01,MODEKEYS,FFF,02;", "FK01C,02,END;"];
    t.assertCat("FK01R,PAGES,P1A;", "FK01E,RESOURCE;");
    t.assertCat("FK01W,PAGES,P2B,MENU:1603;", "FK01E,RESOURCE;");
  } else {
    t.assertCat("FK01R,PAGES,P1A;", "FK01E,RESOURCE;");
    t.assertCat("FK01W,PAGES,P2B,MENU:1603;", "FK01E,RESOURCE;");
    t.assertCat("FK01R,MODEKEYS,CWA;", "FK01E,RESOURCE;");
  }
  for (let i = 0; i < resources.length; i++) {
    t.assertCat(`FK01C,${pad2(i)};`, resources[i]);
  }
  t.assertCat(`FK01C,${pad2(resources.length)};`, "FK01E,CURSOR;");
  for (const body of [
    "A,KEYS,A,000",
    "Q,KEYS,B,FUNC:00",
    "R,KEYS,C",
    "W,KEYS,A,FUNC:10",
    "W,KEYS,P1A,MENU:1603",
  ]) {
    t.assertCat(`FK01${body};`, "FK01E,RESOURCE;");
  }
  t.assertCat("FK01W,KEYS,B,FUNC:0;", "FK01E,FORMAT;");
  t.assertCat("FK01R,MULTI,NORMAL;", "FK01E,RESOURCE;");
  assert.equal(t.sim.status().framWriteCount, writes);
  assertBytesEqual(t.sim.framBytes(), image);
  t.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, live);
  assertCatPair(t, VECTORS.exchange.change);
  assertCatPair(t, VECTORS.exchange.verify);
  t.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, live);
}

const DEFAULT_MULTI_ACTIONS: readonly (readonly [string, string])[] = [["TOOL:PWR", "Y"]];

function runFkMultiWalkAndIndependentWrites(
  t: RadioTestCase,
  layout: string | readonly string[] | null,
  multiActions: readonly (readonly [string, string])[] = DEFAULT_MULTI_ACTIONS,
): void {
  const image = Uint8Array.from(t.sim.framBytes());
  const writes = t.sim.status().framWriteCount;
  const state = Uint8Array.from(t.ram(0xff9006, 6));
  const layouts: readonly string[] =
    typeof layout === "string" ? [layout] : layout ? [...layout] : [];
  const resources = ["FAV,007", ...layouts, "MULTI,002"];
  for (let i = 0; i < resources.length; i++) {
    t.assertCat(`FK01C,${pad2(i)};`, `FK01C,${pad2(i)},${resources[i]},${pad2(i + 1)};`);
  }
  const end = resources.length;
  t.assertCat(`FK01C,${pad2(end)};`, `FK01C,${pad2(end)},END;`);
  t.assertCat(`FK01C,${pad2(end + 1)};`, "FK01E,CURSOR;");
  for (const request of [
    "A,MULTI,NORMAL,000",
    "Q,MULTI,NORMAL,FUNC:10",
    "R,MULTI,NORMAL",
    "W,MULTI,NORMAL,FUNC:10",
  ]) {
    t.assertCat(`FK01${request};`, "FK01E,SLOT;");
  }
  for (let cursor = 0; cursor < multiActions.length; cursor++) {
    const [action, flag] = multiActions[cursor];
    t.assertCat(
      `FK01A,MULTI,SHIFT,${pad3(cursor)};`,
      `FK01A,MULTI,SHIFT,${pad3(cursor)},${action},${flag},${pad3(cursor + 1)};`,
    );
  }
  const endCursor = multiActions.length;
  t.assertCat(
    `FK01A,MULTI,SHIFT,${pad3(endCursor)};`,
    `FK01A,MULTI,SHIFT,${pad3(endCursor)},END;`,
  );
  t.assertCat("FK01Q,MULTI,SHIFT,TOOL:PWR;", "FK01Q,MULTI,SHIFT,TOOL:PWR,Y;");
  t.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:PWR;");
  t.assertCat("FK01W,MULTI,SHIFT,TOOL:PWR;", "FK01V,MULTI,SHIFT,TOOL:PWR;");
  t.assertRam(0xff9006, state);
  assert.equal(t.sim.status().framWriteCount, writes);
  assertBytesEqual(t.sim.framBytes(), image);

  // No preview yet: even a changed first write must not seed twice.
  const record = latin1Bytes("S\xca\xc3");
  for (let i = 0; i < 2; i++) {
    t.assertCat("FK01W,MULTI,SHIFT,FUNC:03;", "FK01V,MULTI,SHIFT,FUNC:03;");
    t.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;");
  }
  image.set(record, 0x5804);
  assert.equal(t.sim.status().framWriteCount, writes + 3);
  assertBytesEqual(t.sim.framBytes(), image);
  t.assertRam(0xff9006, concatBytes(new Uint8Array([0x1d, 0x1e]), record));
  assert.equal(t.subLine({ board: "panel" }), null);
  assert.equal(t.toastTimer(), 0);
  t.assertOnOperatingScreen();
  assert.equal(t.dsp().txActive, false);
  t.hold("F", () => {
    t.assertSubLine("MLT:MON", { board: "panel" });
  });
  assertCatPair(t, VECTORS.exchange.change);

  const layoutTargetMap: Readonly<Record<string, string>> = {
    "KEYS,007": "KEYS,B",
    "PAGES,03F": "PAGES,P2B",
    "PAGES,038": "PAGES,P2B",
    "MODEKEYS,FFF": "MODEKEYS,CWB",
  };
  let targets: string[] = [];
  if (layouts.length > 0) {
    targets = layouts.map(item => layoutTargetMap[item]);
    for (const target of targets) {
      t.assertCat(`FK01W,${target},FUNC:10;`, `FK01V,${target},FUNC:10;`);
    }
  } else {
    t.assertCat("FK01R,KEYS,B;", "FK01E,RESOURCE;");
    t.assertCat("FK01R,PAGES,P2B;", "FK01E,RESOURCE;");
  }
  t.powerCycle();
  t.assertCat("FK01R,MULTI,NORMAL;", "FK01E,SLOT;");
  t.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;");
  for (const [bank, , , , request, reply] of VECTORS.bindings) {
    if (bank === "multi" && request.includes(",SHIFT,")) {
      t.assertCat(request, reply);
    }
  }
  t.assertFram(0x5804, latin1Bytes("S\xca\x84"));
  assertCatPair(t, VECTORS.exchange.verify);
  for (const target of targets) {
    t.assertCat(`FK01R,${target};`, `FK01V,${target},FUNC:10;`);
  }
  t.assertCat("EX1601;", "EX1601050;");
  t.assertWdtHealthy();
}

function legacyPagesStackImages(
  session: AcceptanceSession,
  patches: readonly string[],
): readonly [Uint8Array, Uint8Array] {
  // Simulate a panel-only owner, including SKA2 but no FKH1 API.
  const [main, panel] = session.buildStack(patches);
  assertBytesEqual(main.subarray(0x461fc, 0x46200), asciiBytes("FKH1"));
  const image = Uint8Array.from(main);
  image.fill(0xff, 0x461f4, 0x46200);
  return [image, panel];
}

const FAV_CAT_PATCHES = ["key-bus", "display-bus", "menu-favorites"] as const;
const PAGED_CAT_PATCHES = [...FAV_CAT_PATCHES, "softkey-pages"] as const;
const MODE_KEYS_UPSTREAM = ["ft891_modekeys"] as const;

// --- Exported Acceptance Test Suites ---

export class EmbeddedPowerTests extends EmbeddedMainTestCase {
  static override readonly patches: readonly string[] = [
    ...EmbeddedMainTestCase.patches,
    "panel-relay",
  ];

  test_default_choices_match_stock_editor_and_panel(): void {
    runDefaultChoicesMatchStockEditorAndPanel(this);
  }

  test_choice_cancel_timeout_and_tx_never_edit(): void {
    runChoiceCancelTimeoutAndTxNeverEdit(this);
  }

  test_release_turn_dismiss_and_restore_cursor(): void {
    runReleaseTurnDismissAndRestoreCursor(this);
  }

  test_limits_timeout_and_next_f_tap(): void {
    runLimitsTimeoutAndNextFTap(this);
  }

  test_tx_cancels_without_rearming_on_rx(): void {
    runTxCancelsWithoutRearmingOnRx(this);
  }

  test_all_six_named_power_keys_and_shift_are_independent(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    // Seed hybrid 2.0 header + default banks + SSB P1 (0..2) and P2 (12..14) records.
    const keys = Uint8Array.from(this.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
    image.set(
      concatBytes(
        latin1Bytes("H\x00"),
        repeatBytes(keys, 4),
        new Uint8Array([10, 15, 3, 0xff, 0xff, 0xff]),
      ),
      0x5ba0,
    );
    const powerSlots = [0, 1, 2, 12, 13, 14] as const;
    for (let i = 0; i < powerSlots.length; i++) {
      const slot = powerSlots[i];
      const start = 0x5bb4 + slot * 4;
      const index = 0x84 + i;
      image.set(new Uint8Array([0x4b /* 'K' */, slot, index, index ^ 255]), start);
    }
    image.set(latin1Bytes("F\x89\x85\x88"), 0x5800); // 50M PWR, HF AM, 50M AM
    image[0x156] = 0x35; // unrelated saved Menu cursor
    this.sim.loadFram(image);
    this.powerCycle();
    const cursor = Uint8Array.from(this.ram(0xff8cd6, 2));
    const settings = Uint8Array.from(this.ram(0xff8dcc, 6));
    const abc = ["A", "B", "C"] as const;
    for (const page of [0, 1]) {
      if (page !== 0) {
        this.chord("F", "CLAR");
      }
      for (let i = 0; i < abc.length; i++) {
        const key = abc[i];
        const slot = page * 3 + i;
        const before = Uint8Array.from(this.sim.framBytes());
        this.tap(key);
        assertPower(this, POWER_TITLES[slot], settings[slot]);
        assertBytesEqual(this.sim.framBytes(), before);
        this.turnMulti(-1);
        settings[slot] -= 1;
        assertPower(this, POWER_TITLES[slot], settings[slot]);
        this.assertRam(0xff8dcc, settings);
        this.assertRam(0xff8cd6, cursor);
        this.tap("MULTI");
      }
      // Shared Shift slots must never dispatch the page key or Shift MULTI.
      for (const [key, slot] of [
        ["A", 5],
        ["B", 1],
        ["C", 4],
      ] as const) {
        this.chord("F", key);
        assertPower(this, POWER_TITLES[slot], settings[slot]);
        this.turnMulti(-1);
        settings[slot] -= 1;
        assertPower(this, POWER_TITLES[slot], settings[slot]);
        this.assertRam(0xff8dcc, settings);
        this.tap("F");
      }
    }
    this.tap("B");
    assertPower(this, "50M AM PWR", settings[4]);
    this.advance(3200);
    this.assertRam(0xff9060, new Uint8Array(4));
    this.turnMulti(-1);
    this.assertRam(0xff8dcc, settings);
    this.powerCycle();
    this.assertRam(0xff8cd6, cursor);
    this.assertRam(0xff8dcc, settings);
    this.assertSoftkeys(["6SP", "6AP", "6PW"], { board: "panel" });
    this.cat("FA014200000;");
    this.tap("C");
    assertPower(this, "50M PWR", settings[5]);
    this.ptt(true);
    assert.ok((this.ram(0xff2011)[0] & 0x80) !== 0);
    this.assertRam(0xff9060, new Uint8Array(4));
    this.turnMulti(-1);
    this.ptt(false);
    this.turnMulti(-1);
    this.assertRam(0xff8dcc, settings);
    this.assertWdtHealthy();
  }

  test_plain_choices_on_both_pages_and_global_sideband(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    const keys = Uint8Array.from(this.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
    image.set(
      concatBytes(
        latin1Bytes("H\x00"),
        repeatBytes(keys, 4),
        new Uint8Array([10, 15, 3, 0xff, 0xff, 0xff]),
      ),
      0x5ba0,
    );
    for (const [slot, index] of [
      [0, 0x0c],
      [1, 0x62],
      [12, 0x62],
      [13, 0x0c],
    ] as const) {
      const start = 0x5bb4 + slot * 4;
      image.set(new Uint8Array([0x4b /* 'K' */, slot, index, index ^ 255]), start);
    }
    image.set(latin1Bytes("F\x0c\x84\x62"), FRAM_FAV_BASE);
    this.sim.loadFram(image);
    this.powerCycle();
    this.assertSoftkeys(["KEY", "BFO", "DNF"], { board: "panel" });
    const saved = Uint8Array.from(this.sim.framBytes());
    this.tap("A");
    assertChoice(this, "KEYER TYPE", asciiBytes("ELEKEY-B"));
    assertBytesEqual(this.sim.framBytes(), saved);
    this.turnMulti(1);
    assertChoice(this, "KEYER TYPE", asciiBytes("ELEKEY-Y"));
    this.tap("MULTI");
    this.tap("B");
    assertChoice(this, "SSB BFO", asciiBytes("AUTO"));
    this.turnMulti(-1);
    assertChoice(this, "SSB BFO", asciiBytes("LSB"));
    this.tap("F");
    this.chord("F", "CLAR");
    this.cat("FA014200000;");
    this.powerCycle();
    this.assertSoftkeys(["BFO", "KEY", "MON"], { board: "panel" });
    this.tap("A");
    assertChoice(this, "SSB BFO", asciiBytes("LSB"));
    this.turnMulti(1);
    assertChoice(this, "SSB BFO", asciiBytes("AUTO"));
    this.tap("MULTI");
    this.tap("B");
    assertChoice(this, "KEYER TYPE", asciiBytes("ELEKEY-Y"));
    this.tap("F");
    this.hold("F", () => {
      this.tap("A");
      this.turnMulti(-1);
      assertChoice(this, "KEYER TYPE", asciiBytes("ELEKEY-B"));
    });
    this.assertRam(0xff8dcc, new Uint8Array([50, 25, 50]));
    this.assertWdtHealthy();
  }

  test_other_page_exact_setting_even_with_f_still_down(): void {
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(0x86);
    this.assertInMenu("16-03", { editing: false });
    this.longHold("A");
    this.tap("F");
    this.assertFram(FRAM_FAV_BASE, latin1Bytes("F\x86\xc5\xca"));
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "NAR"], { board: "panel" });
    this.hold(
      "F",
      () => {
        this.assertSoftkey(0, "HFP", { inverted: true, board: "panel" });
        this.tap("A");
        assertPower(this, "HF PWR", 50);
        this.turnMulti(-1);
        assertPower(this, "HF PWR", 49);
      },
      { holdMs: 400 },
    );
    this.turnMulti(-2);
    assertPower(this, "HF PWR", 47);
    this.assertCat("EX1603;", "EX1603047;");
    this.assertCat("PC;", "PC050;"); // SSB; the Shift MULTI binding didn't run
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.equal(this.toast({ board: "panel" }), null);
    this.cat("MD03;");
    this.assertCat("PC;", "PC047;");
    this.powerCycle();
    this.assertCat("PC;", "PC047;");
    this.assertCat("EX1601;", "EX1601050;");
    this.chord("F", "A");
    assertPower(this, "HF PWR", 47);
    this.assertWdtHealthy();
  }

  test_return_to_stock_monitor_focus(): void {
    seedLiveFavorites(this);
    this.assertCat("FK01W,PAGES,P2C,FUNC:03;", "FK01V,PAGES,P2C,FUNC:03;");
    this.chord("F", "CLAR");
    this.tap("C");
    this.assertToast("MONITOR", { board: "panel" });
    this.tap("F"); // stock closes the existing box first
    const monitor = this.ram(0xff8ce6)[0];
    this.chord("F", "B");
    assertPower(this, "HF SSB PWR", 50);
    this.turnMulti(-1);
    assertPower(this, "HF SSB PWR", 49);
    this.assertRam(0xff8ce6, new Uint8Array([monitor]));
    this.tap("MULTI");
    this.turnMulti(1);
    this.assertToast("MONITOR", { board: "panel" });
    this.assertRam(0xff8ce6, new Uint8Array([monitor + 1]));
    this.assertCat("PC;", "PC049;");
    this.assertWdtHealthy();
  }

  test_filled_identity_and_browse_only_version(): void {
    this.assertCat("VS;", EmbeddedMainTestCase.vsReply, { waitMs: 500 });
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(latin1Bytes("F\x9c\x9b\x8a"), 0x5800); // MAIN, reset, SSB MIC GAIN
    this.sim.loadFram(image);
    this.powerCycle();
    for (const [key, item] of [
      ["A", "18-01"],
      ["B", "17-01"],
      ["C", "16-07"],
    ] as const) {
      this.chord("F", key);
      this.assertInMenu(item, { editing: false });
      this.assertRam(0xff9060, new Uint8Array(4));
      if (key === "A") {
        assert.equal(bytesContains(this.ram(0xff254a, 385), asciiBytes("0CC-000QW3")), true);
      }
      this.tap("F");
    }
    this.sim.catWrite("ZZPE089105;");
    this.waitUntil(() => this.ram(0xff254a)[0] === 0x71, { timeoutMs: 3000 });
    this.assertRam(0xff255f, asciiBytes("MAIN:0CC-000QW3+81CF"));
    assert.equal(bytesContains(this.ram(0xff2587, 20), asciiBytes("LCD")), true);
    this.assertWdtHealthy();
  }
}

export class MenuFavoritesAcceptanceTests extends RadioTestCase {
  static override readonly patches: readonly string[] = FAV_CAT_PATCHES;

  test_default_choices_match_stock_editor_and_panel(): void {
    runDefaultChoicesMatchStockEditorAndPanel(this);
  }

  test_choice_cancel_timeout_and_tx_never_edit(): void {
    runChoiceCancelTimeoutAndTxNeverEdit(this);
  }

  test_release_turn_dismiss_and_restore_cursor(): void {
    runReleaseTurnDismissAndRestoreCursor(this);
  }

  test_limits_timeout_and_next_f_tap(): void {
    runLimitsTimeoutAndNextFTap(this);
  }

  test_tx_cancels_without_rearming_on_rx(): void {
    runTxCancelsWithoutRearmingOnRx(this);
  }

  test_all_power_slots_match_normal_menu_edit(): void {
    // RadioSim's 50 W configuration: AM starts at 25 W but can reach 40 W.
    // The stock row supplies the reference text; use actual encoders for
    // the endpoints, reversals and the single/double digit transitions.
    for (let slot = 0; slot < POWER_TITLES.length; slot++) {
      const title = POWER_TITLES[slot];
      const index = 0x84 + slot;
      this.sim.restore(bootSnapshot(this));
      const image = Uint8Array.from(this.sim.framBytes());
      image[0x156] = index;
      image.set(new Uint8Array([0x46 /* 'F' */, 12, index, 98]), FRAM_FAV_BASE);
      image[0x24c + slot] = 9;
      this.sim.loadFram(image);
      this.powerCycle();
      const saved = this.sim.snapshot();
      const initial = Uint8Array.from(this.ram(0xff8dcc, 6));
      assert.equal(initial[slot], 9);
      this.longHold("F", { holdMs: 2250 });
      this.assertInMenu(index, { editing: false });
      this.tap("MULTI");
      this.assertInMenu(index, { editing: true });

      const reference: Array<readonly [number, number, Uint8Array]> = [];
      const maximum = slot === 1 || slot === 4 ? 40 : 50;
      for (const step of [0, 1, -1, -4, -1, 1, maximum - 7, 1, 1, -1]) {
        if (step !== 0) this.turnMulti(step);
        const row = this.ram(0xff8cd7)[0];
        const field = this.panelRam(0xff2a91 + 50 * row + 10, 35);
        assertBytesEqual(trimEndBytes(field.subarray(0, 20)), asciiBytes(title));
        const watts = Number.parseInt(decodeAscii(field.subarray(20)).trim(), 10);
        assert.ok(!Number.isNaN(watts));
        const expected = Uint8Array.from(initial);
        expected[slot] = watts;
        this.assertRam(0xff8dcc, expected);
        reference.push([step, watts, expected]);
      }
      assert.deepEqual(
        reference.map(([, w]) => w),
        [9, 10, 9, 5, 5, 6, maximum - 1, maximum, maximum, maximum - 1],
      );

      this.sim.restore(saved);
      const before = Uint8Array.from(this.sim.framBytes());
      this.chord("F", "B");
      assertBytesEqual(this.sim.framBytes(), before);
      for (const [step, watts, settings] of reference) {
        if (step !== 0) this.turnMulti(step);
        assertPower(this, title, watts);
        this.assertRam(0xff8dcc, settings);
        this.assertFram(0x24c, settings);
      }
      this.tap("MULTI");
      this.powerCycle();
      this.assertRam(0xff8dcc, reference[reference.length - 1][2]);
      this.assertWdtHealthy();
    }
  }

  test_shift_preview_shows_default_inverted_labels_and_restores_on_release(): void {
    this.assertOnOperatingScreen();
    const stockLabels = this.softkeys()
      .slice(0, 3)
      .map(k => k.label);

    this.hold("F", () => {
      this.assertSoftkeys(["DNR", "IPO", "WDH"], { inverted: [true, true, true] });
      // PANEL MCU receives the same inverted preview labels over the wire link.
      this.assertSoftkeys(["DNR", "IPO", "WDH"], {
        inverted: [true, true, true],
        board: "panel",
      });
    });

    this.assertOnOperatingScreen();
    this.assertSoftkeys(stockLabels, { inverted: [false, false, false] });
  }

  testDocScreenshot(): void {
    seedLiveFavorites(this);
    this.cat("FA014230000;MD02;");
    this.setMeters({ smeter: 12, settleMs: 180 });
    let shiftFb!: Uint8Array;
    this.hold("F", () => {
      assert.ok(
        this.softkeys({ board: "panel" })
          .slice(0, 3)
          .every(k => k.inverted),
      );
      shiftFb = Uint8Array.from(this.lcd());
    });
    this.chord("F", "B");
    assertPower(this, "HF SSB PWR", 50);
    const editFb = Uint8Array.from(this.lcd());
    this.captureScreenshotStrip("menu-favorites", [
      { fb: shiftFb, label: "Hold [F] (Shift preview)" },
      { fb: editFb, label: "[F]+[B] (Live edit overlay)" },
    ]);
  }

  test_rebind_menu_favorite_on_radio_persists_across_power_cycle(): void {
    // Open Menu via 2s [F] hold and scroll from 01-01 to 02-01 (+3 detents).
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu("01-01", { editing: false });
    this.turnMulti(3);
    this.assertInMenu("02-01", { editing: false });
    const bound = this.menuState();

    // Long-hold [A] in Menu browse mode to bind slot 0.
    this.longHold("A");
    // FRAM should now record magic 'F' (0x46) and slot 0 = bound.index.
    this.assertFram(FRAM_FAV_BASE, new Uint8Array([0x46, bound.index]));

    // Exit Menu back to operating screen and power-cycle the radio.
    this.tap("F");
    this.assertOnOperatingScreen();
    this.powerCycle();

    // After cold boot from FRAM, [F]+[A] recalls 02-01 and previews its abbreviation.
    this.hold("F", () => {
      this.assertSoftkey(0, "CTR", { inverted: true });
    });
    this.chord("F", "A");
    this.assertInMenu("02-01", { editing: false });
  }

  test_rebind_flist_favorite_and_recall_from_operating_screen(): void {
    // Open F-LIST and bind the highlighted function to slot B via [F] + [B].
    this.tap("F");
    this.assertInFlist();
    this.chord("F", "B", { preMs: 150, keyMs: 150 });

    // Binding from F-LIST closes F-LIST automatically and stores 0xC0 + func_id in slot B.
    this.assertOnOperatingScreen();
    const slotB = this.fram(FRAM_FAV_BASE + 2, 1)[0];
    assert.ok(slotB >= 0xc0 && slotB <= 0xea, `slotB=0x${slotB.toString(16)}`);

    // Power cycle and confirm the bound F-LIST label persists on Shift preview.
    this.powerCycle();
    this.hold("F", () => {
      const skB = this.softkeys()[1];
      assert.equal(skB.inverted, true);
      assert.notEqual(skB.label, "HSP");
    });
  }

  test_recall_adjustable_favorites_and_turn_multi(): void {
    const fids = [3, 8, 10] as const; // MON, NB, WDH
    const keys = ["A", "B", "C"] as const;
    for (let slot = 0; slot < fids.length; slot++) {
      const fid = fids[slot];
      const key = keys[slot];
      this.sim.restore(bootSnapshot(this));
      this.tap("F");
      this.turnMulti(fid);
      this.chord("F", key, { preMs: 150 });
      this.assertFram(FRAM_FAV_BASE + 1 + slot, new Uint8Array([0xc0 + fid]));
      this.assertOnOperatingScreen();
      this.chord("F", key);
      this.assertRam(0xff2426, new Uint8Array([fid]));
      assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
      if (fid === 10) {
        assert.notEqual(Buffer.compare(this.ram(0xff247e, 2), new Uint8Array(2)), 0);
        const before = this.cat("SH0;");
        this.turnMulti(1);
        const after1 = this.cat("SH0;");
        assert.notEqual(after1, before);
        this.turnMulti(1);
        assert.notEqual(this.cat("SH0;"), after1);
      } else {
        const addr = fid === 3 ? 0xff8ce6 : 0xff8dc5;
        const level = this.ram(addr)[0];
        this.turnMulti(1);
        assert.equal(this.ram(addr)[0], level + 1);
        assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
        this.turnMulti(1);
        assert.equal(this.ram(addr)[0], level + 2);
        assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
      }
      this.assertRam(0xff2426, new Uint8Array([fid]));
    }
  }

  test_recall_cw_speed_from_flist_stays_focused_across_multi_turns(): void {
    // Exact repro of ft-891-firmware-study#658: bind F-LIST SPD (30) to slot A
    // from F-LIST while plain [A] is SFT (IF Shift), recall [F]+[A], and turn
    // MULTI multiple detents without jumping to SHIFT after the first click.
    this.cat("MD03;"); // CW-U
    this.cat("KS012;");
    assert.equal(this.cat("IS0;"), "IS00+0000;");
    assert.equal(this.softkeys()[0].label, "SFT");

    // Open F-LIST -> page 2 (starts at func_id 30 = SPD) -> bind [F]+[A].
    for (let i = 0; i < 3; i++) this.tap("F");
    this.assertInFlist();
    this.chord("F", "A", { preMs: 150 });
    this.assertFram(FRAM_FAV_BASE + 1, new Uint8Array([0xc0 + 30]));
    this.assertOnOperatingScreen();

    // Recall [F]+[A] and turn MULTI across multiple detents in both directions.
    this.chord("F", "A");
    this.assertRam(0xff2426, new Uint8Array([30]));
    assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
    this.assertToast("SPEED", { board: "panel" });
    this.assertToast("12wpm", { board: "panel" });

    for (const [delta, expectedKs, expectedToast] of [
      [1, "KS013;", "13wpm"],
      [1, "KS014;", "14wpm"],
      [1, "KS015;", "15wpm"],
      [-1, "KS014;", "14wpm"],
    ] as const) {
      this.turnMulti(delta);
      assert.equal(this.cat("KS;"), expectedKs);
      assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
      this.assertRam(0xff2426, new Uint8Array([30]));
      this.assertToast("SPEED", { board: "panel" });
      this.assertToast(expectedToast, { board: "panel" });
      assert.equal(this.cat("IS0;"), "IS00+0000;");
    }

    // Tapping MULTI dismisses the toast and clears temporary focus cleanly.
    this.tap("MULTI");
    this.assertRam(0xff247a, new Uint8Array(2));
    assert.equal(this.ram(0xff2024)[0] & 2, 0);
  }

  test_all_toast_flist_favorites_stay_focused_across_multiple_turns(): void {
    // Audit coverage for all 9 toast-based adjustable F-LIST functions whose
    // stock MULTI handlers invoke softkey_clear_temp_and_arm (0x00bcb6).
    const cases: readonly (readonly [number, string, readonly string[], string, boolean])[] = [
      [2, "MD02;", ["PL010;"], "PL;", true], // PRC (Speech Processor)
      [3, "MD02;", ["ML1010;"], "ML1;", true], // MON (Monitor level)
      [8, "MD02;", ["NL0002;"], "NL0;", true], // NB (Noise Blanker)
      [30, "MD03;", ["KS012;"], "KS;", true], // SPD (CW speed)
      [33, "MD03;", ["KP05;"], "KP;", true], // PTC (CW pitch)
      [36, "MD04;", ["CT00;"], "CT0;", false], // T/D (FM Tone/DCS mode)
      [37, "MD04;", ["CN00001;"], "CN00;", false], // TNE (CTCSS tone)
      [38, "MD04;", ["CN01001;"], "CN01;", false], // DCS (DCS code)
      [39, "MD04;", ["OS00;"], "OS0;", false], // RPT (Repeater shift)
    ];
    for (const [fid, modeCmd, setupCmds, query, checkShift] of cases) {
      this.sim.restore(bootSnapshot(this));
      this.cat(modeCmd);
      for (const cmd of setupCmds) this.cat(cmd);
      const shiftBefore = checkShift ? this.cat("IS0;") : "";
      this.assertCat(`FK01W,FAV,A,FUNC:${pad2(fid)};`, `FK01V,FAV,A,FUNC:${pad2(fid)};`);
      this.chord("F", "A");
      this.assertRam(0xff2426, new Uint8Array([fid]));
      assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
      assert.notEqual(Buffer.compare(this.ram(0xff247a, 2), new Uint8Array(2)), 0);

      const v0 = this.cat(query);
      this.turnMulti(1);
      const v1 = this.cat(query);
      assert.notEqual(v1, v0);
      assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
      this.assertRam(0xff2426, new Uint8Array([fid]));

      this.turnMulti(1);
      const v2 = this.cat(query);
      assert.notEqual(v2, v1);
      assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
      this.assertRam(0xff2426, new Uint8Array([fid]));
      if (checkShift) {
        assert.equal(this.cat("IS0;"), shiftBefore);
      }
    }
  }

  test_dsp_bar_favorite_dismissed_by_toggle_key_clears_temp_focus(): void {
    // Secondary audit regression: dismissing an aux DSP-bar favorite (WDH=10)
    // with a non-adjustable toggle key (IPO=5) closes panel_popup_aux without
    // calling toast_overlay_clear; bit 1 must be cleared so subsequent MULTI
    // turns no longer adjust WDH.
    this.assertCat("FK01W,KEYS,A,FUNC:00;", "FK01V,KEYS,A,FUNC:00;"); // TNR
    this.assertCat("FK01W,KEYS,B,FUNC:05;", "FK01V,KEYS,B,FUNC:05;"); // IPO
    this.assertCat("FK01W,FAV,A,FUNC:10;", "FK01V,FAV,A,FUNC:10;"); // WDH

    this.chord("F", "A");
    this.assertRam(0xff2426, new Uint8Array([10]));
    assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
    assert.notEqual(Buffer.compare(this.ram(0xff247e, 2), new Uint8Array(2)), 0);

    const w0 = this.cat("SH0;");
    this.turnMulti(1);
    const w1 = this.cat("SH0;");
    assert.notEqual(w1, w0);
    this.turnMulti(1);
    const w2 = this.cat("SH0;");
    assert.notEqual(w2, w1);

    // Dismiss the WDH DSP bar with plain [B] (IPO).
    this.tap("B");
    this.assertRam(0xff247e, new Uint8Array(2));
    assert.equal(this.ram(0xff2024)[0] & 2, 0);

    // Next MULTI turn must not re-open or change WDH.
    this.turnMulti(1);
    assert.equal(this.cat("SH0;"), w2);
    this.assertRam(0xff247e, new Uint8Array(2));
  }

  test_recall_toggle_and_short_release_flist_favorites(): void {
    // Recall toggle and short-release F-LIST favorites (SPL, NAR, IPO, ATT, BKI):
    // each toggles ON and OFF cleanly without disturbing plain [A]/[B]/[C] or
    // stealing MULTI focus from the focused plain soft key (SFT).
    const cases: readonly (readonly [string, number, string, string, string, string])[] = [
      ["SPL", 4, "MD02;", "ST;", "ST0;", "ST1;"],
      ["NAR", 7, "MD02;", "NA0;", "NA00;", "NA01;"],
      ["IPO", 5, "MD02;", "PA0;", "PA01;", "PA00;"],
      ["ATT", 6, "MD02;", "RA0;", "RA00;", "RA01;"],
      ["BKI", 35, "MD03;", "BI;", "BI0;", "BI1;"],
    ];
    for (const [, fid, modeCmd, query, offVal, onVal] of cases) {
      this.sim.restore(bootSnapshot(this));
      this.cat(modeCmd);
      const plainBefore = Uint8Array.from(this.ram(MAIN_SOFT_KEY_ASSIGNMENTS, 3));
      const labelsBefore = this.softkeys()
        .slice(0, 3)
        .map(k => k.label);
      assert.equal(labelsBefore[0], "SFT");

      // Focus plain [A] (SFT) and dismiss its bar so MULTI belongs to SFT.
      this.tap("A");
      this.tap("F");
      const shiftStart = this.cat("IS0;");
      assert.equal(shiftStart, "IS01+0000;");

      // Bind SPL via on-panel F-LIST [F]+[A] and the rest via CAT FK.
      if (fid === 4) {
        this.tap("F");
        this.turnMulti(fid);
        this.chord("F", "A", { preMs: 150 });
        this.assertOnOperatingScreen();
      } else {
        this.assertCat(`FK01W,FAV,A,FUNC:${pad2(fid)};`, `FK01V,FAV,A,FUNC:${pad2(fid)};`);
      }

      assert.equal(this.cat(query), offVal);

      // First recall: toggles ON without touching plain keys or MULTI focus.
      this.chord("F", "A");
      this.assertOnOperatingScreen();
      assert.equal(this.cat(query), onVal);
      this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, plainBefore);
      this.assertSoftkeys(labelsBefore);
      assert.equal(this.ram(0xff2024)[0] & 2, 0);

      // Plain MULTI still drives focused plain [A] (SFT), not the toggled item.
      this.turnMulti(1);
      const shiftMid = this.cat("IS0;");
      assert.notEqual(shiftMid, shiftStart);
      assert.equal(this.cat(query), onVal);
      this.tap("F"); // dismiss SFT bar

      // Second recall: toggles OFF cleanly, plain keys & MULTI focus undisturbed.
      this.chord("F", "A");
      this.assertOnOperatingScreen();
      assert.equal(this.cat(query), offVal);
      this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, plainBefore);
      this.assertSoftkeys(labelsBefore);
      assert.equal(this.ram(0xff2024)[0] & 2, 0);
      this.turnMulti(-1);
      assert.equal(this.cat("IS0;"), shiftStart);
      assert.equal(this.cat(query), offVal);
    }
    this.assertWdtHealthy();
  }

  test_live_favorite_3s_timeout_hands_back_to_focused_plain_key(): void {
    // After 3-second timeout expiry of live Menu favorites (16-01 PWR, 04-01 KEY,
    // 11-07 BFO), turning plain MULTI hands back cleanly to focused plain [A] (SFT).
    for (const [key, menuId, title, step] of [
      ["B", "1601", "HF SSB PWR", -1],
      ["A", "0401", "KEYER TYPE", 1],
      ["C", "1107", "SSB BFO", -1],
    ] as const) {
      this.sim.restore(bootSnapshot(this));
      this.assertCat(`FK01W,FAV,${key},MENU:${menuId};`, `FK01V,FAV,${key},MENU:${menuId};`);
      this.tap("A");
      this.tap("F");
      const shiftBefore = this.cat("IS0;");
      assert.equal(shiftBefore, "IS01+0000;");

      this.chord("F", key);
      this.assertToast(title, { board: "panel" });
      this.turnMulti(step);
      assert.equal(this.cat("IS0;"), shiftBefore);
      const pwrAfter = Uint8Array.from(this.ram(0xff8dcc, 6));
      const choicesAfter = Uint8Array.from(this.ram(0xff8d6c, 2));

      // Wait past the 3-second live-overlay timeout.
      this.advance(3300);
      this.assertRam(0xff9060, new Uint8Array(4));
      assert.equal(this.toast({ board: "panel" }), null);

      // Plain MULTI now adjusts previously focused plain [A] (SFT) cleanly.
      this.turnMulti(1);
      assert.notEqual(this.cat("IS0;"), shiftBefore);
      this.assertRam(0xff8dcc, pwrAfter);
      this.assertRam(0xff8d6c, choicesAfter);
    }
    this.assertWdtHealthy();
  }

  test_recalled_flist_favorites_hand_back_to_sft_on_dismissal_and_survive_pause(): void {
    // Stock MAIN 01-10 F-LIST toasts (0xFF247A) and DSP bars (0xFF247E) stay open
    // until explicitly dismissed (MULTI or F). Verify recalled SPD, MON, WDH, and
    // DNR keep editing cleanly across a 3.3s pause and then hand MULTI back to the
    // previously focused plain soft key (SFT) once dismissed.
    const cases: readonly (readonly [
      string,
      number,
      string,
      readonly string[],
      string,
      number,
      boolean,
    ])[] = [
      ["SPD", 30, "MD03;", ["KS012;"], "KS;", 0xff247a, true],
      ["MON", 3, "MD02;", ["ML1010;"], "ML1;", 0xff247a, true],
      ["WDH", 10, "MD02;", [], "SH0;", 0xff247e, false],
      ["DNR", 15, "MD02;", [], "RL0;", 0xff247e, false],
    ];
    for (const [, fid, modeCmd, setupCmds, query, timerAddr, isToast] of cases) {
      for (const dismissKey of ["MULTI", "F"] as const) {
        this.sim.restore(bootSnapshot(this));
        this.cat(modeCmd);
        for (const cmd of setupCmds) this.cat(cmd);
        assert.equal(this.softkeys()[0].label, "SFT");
        // Focus plain [A] (SFT), then dismiss its bar so focus rests on SFT.
        this.tap("A");
        this.tap("F");
        const shiftBefore = this.cat("IS0;");
        assert.equal(shiftBefore, "IS01+0000;");

        this.assertCat(`FK01W,FAV,A,FUNC:${pad2(fid)};`, `FK01V,FAV,A,FUNC:${pad2(fid)};`);
        this.chord("F", "A");
        this.assertRam(0xff2426, new Uint8Array([fid]));
        assert.ok((this.ram(0xff2024)[0] & 2) !== 0);

        // Multi-detent turns edit the favorite while leaving SFT untouched.
        const v0 = this.cat(query);
        this.turnMulti(1);
        const v1 = this.cat(query);
        assert.notEqual(v1, v0);
        this.turnMulti(1);
        const v2 = this.cat(query);
        assert.notEqual(v2, v1);
        this.turnMulti(-1);
        const v3 = this.cat(query);
        assert.equal(v3, v1);
        assert.equal(this.cat("IS0;"), shiftBefore);

        // After a 3.3s pause, stock overlay remains active until dismissed.
        this.advance(3300);
        assert.notEqual(Buffer.compare(this.ram(timerAddr, 2), new Uint8Array(2)), 0);
        if (isToast) {
          assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
        } else {
          assert.ok((this.ram(0xff2031)[0] & 8) !== 0);
        }

        // Dismiss cleanly and verify plain MULTI hands back to SFT.
        this.tap(dismissKey);
        this.assertRam(timerAddr, new Uint8Array(2));
        assert.equal(this.ram(0xff2024)[0] & 2, 0);
        assert.equal(this.ram(0xff2031)[0] & 8, 0);

        this.turnMulti(1);
        assert.equal(this.cat(query), v3);
        assert.notEqual(this.cat("IS0;"), shiftBefore);
      }
    }
    this.assertWdtHealthy();
  }

  test_dsp_bar_flist_favorites_multi_detent_and_dismissal(): void {
    // Exercise SFT, DNR, NCH, and APF recalled from OFF via FAV across multi-detent
    // turns and dismissal while plain [A] is bound to non-adjustable TNR (FUNC:00).
    const cases: readonly (readonly [
      string,
      number,
      string,
      string,
      readonly [number, number, number],
    ])[] = [
      ["SFT", 9, "MD02;", "IS0;", [1, 1, -1]],
      ["DNR", 15, "MD02;", "RL0;", [1, 1, -1]],
      ["NCH", 11, "MD02;", "BP01;", [1, 1, -1]],
      ["APF", 32, "MD03;", "CO03;", [-1, -1, 1]],
    ];
    for (const [, fid, modeCmd, query, steps] of cases) {
      this.sim.restore(bootSnapshot(this));
      this.cat(modeCmd);
      this.assertCat("FK01W,KEYS,A,FUNC:00;", "FK01V,KEYS,A,FUNC:00;"); // TNR
      this.assertCat(`FK01W,FAV,A,FUNC:${pad2(fid)};`, `FK01V,FAV,A,FUNC:${pad2(fid)};`);

      this.chord("F", "A");
      this.assertRam(0xff2426, new Uint8Array([fid]));
      assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
      assert.ok((this.ram(0xff2031)[0] & 8) !== 0);
      assert.notEqual(Buffer.compare(this.ram(0xff247e, 2), new Uint8Array(2)), 0);

      const v0 = this.cat(query);
      this.turnMulti(steps[0]);
      const v1 = this.cat(query);
      assert.notEqual(v1, v0);
      assert.ok((this.ram(0xff2031)[0] & 8) !== 0);
      assert.notEqual(Buffer.compare(this.ram(0xff247e, 2), new Uint8Array(2)), 0);

      this.turnMulti(steps[1]);
      const v2 = this.cat(query);
      assert.notEqual(v2, v1);
      assert.ok((this.ram(0xff2031)[0] & 8) !== 0);
      assert.notEqual(Buffer.compare(this.ram(0xff247e, 2), new Uint8Array(2)), 0);

      this.turnMulti(steps[2]);
      const v3 = this.cat(query);
      assert.equal(v3, v1);
      assert.ok((this.ram(0xff2031)[0] & 8) !== 0);

      // Dismiss cleanly via MULTI tap; next MULTI turn must not edit the favorite.
      this.tap("MULTI");
      this.assertRam(0xff247e, new Uint8Array(2));
      assert.equal(this.ram(0xff2031)[0] & 8, 0);
      assert.equal(this.ram(0xff2024)[0] & 2, 0);
      this.turnMulti(steps[0]);
      assert.equal(this.cat(query), v3);
      this.assertRam(0xff247e, new Uint8Array(2));
    }
    this.assertWdtHealthy();
  }

  test_momentary_bind_rejected(): void {
    for (const fid of [18, 19]) {
      this.sim.restore(bootSnapshot(this));
      this.hold("F", () => {
        this.assertSoftkey(0, "DNR", { inverted: true });
      });
      const saved = Uint8Array.from(this.fram(FRAM_FAV_BASE, 4));
      this.tap("F");
      this.tap("F"); // second grid starts at function 12
      this.turnMulti(fid - 12);
      this.assertRam(0xff8cf3, new Uint8Array([fid - 12]));
      this.chord("F", "A", { preMs: 150 });
      this.assertFram(FRAM_FAV_BASE, saved);
      assert.equal(this.ram(0xff2018)[0] & 0x40, 0);
      assert.equal(this.dsp().txActive, false);
    }
  }

  test_old_momentary_slots_cannot_key_or_hold_tx_watch(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(new Uint8Array([0x46, 0xd2, 0xd3, 0x0c]), FRAM_FAV_BASE);
    this.sim.loadFram(image);
    this.powerCycle();
    this.cat("ST1;");
    for (const key of ["B", "A"] as const) {
      this.chord("F", key);
      assert.equal(this.ram(0xff2018)[0] & 0x40, 0);
      assert.equal(this.ram(0xff201c)[0] & 0x80, 0);
      const activeFn = this.ram(0xff241c)[0];
      assert.ok(activeFn !== 18 && activeFn !== 19, `unexpected activeFn ${activeFn}`);
      assert.equal(this.dsp().txActive, false);
      this.assertOnOperatingScreen();
    }
  }

  test_ptt_after_shift_blocks_recall(): void {
    for (const key of ["A", "B", "C"] as const) {
      this.sim.restore(bootSnapshot(this));
      this.hold(
        "F",
        () => {
          this.ptt(true);
          assert.ok((this.ram(0xff2011)[0] & 0x80) !== 0);
          this.tap(key, { settleMs: 50 });
          assert.equal(this.ram(0xff2023)[0] & 8, 0);
        },
        { holdMs: 300 },
      );
      this.ptt(false);
      this.assertOnOperatingScreen();
    }
  }

  test_menu_edit_leaves_live_rx_overlay_working_and_menu_guarded(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    image.set(new Uint8Array([0x46 /* 'F' */, 0x0c, 0x84, 0x62]), FRAM_FAV_BASE);
    this.sim.loadFram(image);
    this.powerCycle();

    this.editMenuSettingAndExit();

    // Live RX power overlay still opens and edits cleanly with radio_mode_flags == 0x02.
    const beforeWatts = this.ram(0xff8dcc)[0];
    this.chord("F", "B");
    assertPower(this, "HF SSB PWR", beforeWatts);
    this.turnMulti(-1);
    assertPower(this, "HF SSB PWR", beforeWatts - 1);
    assert.equal(this.ram(0xff8dcc)[0], beforeWatts - 1);
    this.tap("MULTI");
    this.assertOnOperatingScreen();
    this.assertNoToast({ board: "panel" });

    // Active Menu (0x0a) and Menu edit (0x0e) must not arm live RX focus.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(null, { editing: false });
    this.assertRam(0xff9060, new Uint8Array(4));
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    this.assertRam(0xff9060, new Uint8Array(4));
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}

export class FavoritesCATTests extends RadioTestCase {
  static override readonly patches: readonly string[] = FAV_CAT_PATCHES;

  test_fk_example_no_invocation_unchanged_write_and_restart(): void {
    const exchange = VECTORS.exchange;
    this.assertCat("AI;", "AI0;");
    const settings = Uint8Array.from(this.ram(0xff8dcc, 6));
    const cursor = Uint8Array.from(this.ram(0xff8cd6, 2));
    // Fresh uninitialized defaults report DNR/IPO/WDH with zero FRAM writes.
    let writes = this.sim.status().framWriteCount;
    this.assertCat("FK01R,FAV,A;", "FK01V,FAV,A,FUNC:15;");
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;");
    this.assertCat("FK01R,FAV,C;", "FK01V,FAV,C,FUNC:10;");
    assert.equal(this.sim.status().framWriteCount, writes);
    // Seed prior saved 04-01/16-01/11-07 for the pinned v1 conformance exchange.
    const seeded = Uint8Array.from(this.sim.framBytes());
    seeded.set(latin1Bytes("F\x0c\x84\x62"), FRAM_FAV_BASE);
    this.sim.loadFram(seeded);
    this.powerCycle();
    const original = Uint8Array.from(this.sim.framBytes());
    writes = this.sim.status().framWriteCount;
    this.assertCat("FK01C,00;", exchange.resources[0]);
    this.assertCat("FK01C,01;", "FK01C,01,KEYS,007,02;");
    this.assertCat("FK01C,02;", "FK01C,02,END;");
    for (const slot of ["A", "B", "C"]) {
      this.assertCat(`FK01A,FAV,${slot},000;`, `FK01A,FAV,${slot},000,TOOL:PWR,Y,001;`);
      this.assertCat(`FK01A,FAV,${slot},001;`, `FK01A,FAV,${slot},001,END;`);
    }
    assertCatPair(this, exchange.probe);
    assertCatPair(this, exchange.before);
    this.assertCat("FK01W,FAV,B,MENU:1601;", exchange.before[1]);
    assert.equal(this.sim.status().framWriteCount, writes);
    assertBytesEqual(this.sim.framBytes(), original);
    assertCatPair(this, exchange.change);
    assertCatPair(this, exchange.verify);
    assertCatPair(this, exchange.change);
    assert.equal(this.sim.status().framWriteCount, writes + 4);
    const record = latin1Bytes("F\x0c\x86\x62");
    const expectedFram = Uint8Array.from(original);
    expectedFram.set(record, FRAM_FAV_BASE);
    assertBytesEqual(this.sim.framBytes(), expectedFram);
    this.assertRam(0xff9002, record);
    this.assertRam(0xff8dcc, settings);
    this.assertRam(0xff8cd6, cursor);
    this.assertRam(0xff9060, new Uint8Array(4));
    this.assertOnOperatingScreen();
    assert.equal(this.dsp().txActive, false);
    this.hold("F", () => {
      this.assertSoftkeys(["KEY", "HFP", "BFO"], {
        inverted: [true, true, true],
        board: "panel",
      });
    });
    this.powerCycle();
    assertCatPair(this, exchange.verify);
    this.assertRam(0xff8dcc, settings);
    this.assertFram(FRAM_FAV_BASE, record);
    this.chord("F", "B");
    this.assertToast("HF PWR", { board: "panel" });
    this.assertWdtHealthy();
  }

  test_fk_keys_live_labels_unchanged_write_panel_rebind_and_restart(): void {
    assertCatPair(this, VECTORS.exchange.change);
    const image = Uint8Array.from(this.sim.framBytes());
    let writes = this.sim.status().framWriteCount;
    for (const [letter, code] of [
      ["A", 9],
      ["B", 13],
      ["C", 8],
    ] as const) {
      this.assertCat(`FK01A,KEYS,${letter},000;`, `FK01A,KEYS,${letter},000,END;`);
      this.assertCat(`FK01R,KEYS,${letter};`, `FK01V,KEYS,${letter},FUNC:${pad2(code)};`);
    }
    this.assertCat("FK01Q,KEYS,B,FUNC:00;", "FK01Q,KEYS,B,FUNC:00,Y;");
    this.assertCat("FK01W,KEYS,B,FUNC:13;", "FK01V,KEYS,B,FUNC:13;");
    assert.equal(this.sim.status().framWriteCount, writes);
    assertBytesEqual(this.sim.framBytes(), image);
    this.assertSoftkeys(["SFT", "SCP", "NB"], { board: "panel" });
    for (const [letter, code] of [
      ["B", 0],
      ["A", 10],
      ["C", 3],
    ] as const) {
      const reply = `FK01V,KEYS,${letter},FUNC:${pad2(code)};`;
      for (let i = 0; i < 2; i++) {
        this.assertCat(`FK01W,KEYS,${letter},FUNC:${pad2(code)};`, reply);
        this.assertCat(`FK01R,KEYS,${letter};`, reply);
      }
      image[FRAM_KEYS + "ABC".indexOf(letter)] = code;
      writes += 2; // one stock word, never a second save for the same ID
      assert.equal(this.sim.status().framWriteCount, writes);
      assertBytesEqual(this.sim.framBytes(), image);
      this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, image.subarray(FRAM_KEYS, FRAM_KEYS + 4));
    }
    this.assertSoftkeys(["WDH", "TNR", "MON"], { board: "panel" });
    assertCatPair(this, VECTORS.exchange.verify);
    this.hold("F", () => {
      this.assertSoftkeys(["DNR", "HFP", "WDH"], {
        inverted: [true, true, true],
        board: "panel",
      });
    });
    this.powerCycle();
    this.assertSoftkeys(["WDH", "TNR", "MON"], { board: "panel" });
    this.assertCat("FK01R,KEYS,B;", "FK01V,KEYS,B,FUNC:00;");
    this.tap("F");
    this.tap("F"); // second F-LIST grid
    this.turnMulti(6); // MOX is assignable on a plain button, not F+B
    this.assertInFlist();
    this.assertCat("FK01W,KEYS,B,FUNC:10;", "FK01E,BUSY;");
    this.longHold("B");
    this.assertCat("FK01R,KEYS,B;", "FK01V,KEYS,B,FUNC:18;");
    this.assertCat("FK01W,KEYS,C,FUNC:08;", "FK01V,KEYS,C,FUNC:08;");
    this.assertFram(FRAM_KEYS, new Uint8Array([10, 18, 8, 1])); // C shares the page byte
    this.powerCycle();
    this.assertSoftkeys(["WDH", "MOX", "NB"], { board: "panel" });
    this.assertCat("FK01R,KEYS,B;", "FK01V,KEYS,B,FUNC:18;");
    assertCatPair(this, VECTORS.exchange.verify);
    this.assertWdtHealthy();
  }

  test_fk_keys_all_stock_ids_without_invocation(): void {
    // MAIN saves the ID before testing whether it runs in this mode.
    // Plain buttons have matching releases, unlike FAV.
    const active = Uint8Array.from(this.ram(0xff241c));
    const image = Uint8Array.from(this.sim.framBytes());
    for (const code of Object.values(STOCK.functions)) {
      const value = `FUNC:${pad2(code)}`;
      const reply = `FK01V,KEYS,A,${value};`;
      this.assertCat(`FK01Q,KEYS,A,${value};`, `FK01Q,KEYS,A,${value},Y;`, { waitMs: 30 });
      this.assertCat(`FK01W,KEYS,A,${value};`, reply, { waitMs: 30 });
      this.assertCat("FK01R,KEYS,A;", reply, { waitMs: 30 });
      image[FRAM_KEYS] = code;
      assertBytesEqual(this.sim.framBytes(), image);
      this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([code, 13, 8]));
      this.assertRam(0xff241c, active);
      this.assertRam(0xff23fc, new Uint8Array([0]));
      assert.equal(this.dsp().txActive, false);
    }
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }

  test_fk_corrupt_record_uses_panel_defaults_without_repair(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    const record = latin1Bytes("F\x9f\xca\x03"); // one invalid slot invalidates the whole panel record
    image.set(record, FRAM_FAV_BASE);
    this.sim.loadFram(image);
    this.powerCycle();
    const writes = this.sim.status().framWriteCount;
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;");
    this.assertCat("FK01W,FAV,B,FUNC:05;", "FK01V,FAV,B,FUNC:05;");
    assert.equal(this.sim.status().framWriteCount, writes);
    this.assertFram(FRAM_FAV_BASE, record);
    this.hold("F", () => {
      this.assertSoftkeys(["DNR", "IPO", "WDH"], { inverted: [true, true, true] });
    });
  }

  test_fk_panel_rebinds_visible_without_restart(): void {
    assertCatPair(this, VECTORS.exchange.change);
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(3);
    this.assertInMenu("02-01", { editing: false });
    this.longHold("B");
    this.tap("F");
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,MENU:0201;");
    this.tap("F");
    this.assertCat("FK01W,FAV,B,FUNC:00;", "FK01E,BUSY;");
    this.turnMulti(10);
    this.chord("F", "B", { preMs: 150 });
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:10;");
    for (const [bank, , , , request, reply] of VECTORS.bindings) {
      if (bank === "favorites" || bank === "plain") {
        this.assertCat(request, reply);
      } else {
        this.assertCat(request, "FK01E,RESOURCE;");
      }
    }
    this.assertFram(FRAM_FAV_BASE, latin1Bytes("F\xca\x86\xe4"));
    this.hold("F", () => {
      this.assertSoftkey(0, "WDH", { inverted: true, board: "panel" });
    });
    assert.equal(this.dsp().txActive, false);
  }

  test_fk_transport_and_stock_gates(): void {
    for (const [request, reply] of VECTORS.transport) {
      const expected = request === "fk01r,fav,b;" ? "FK01V,FAV,B,FUNC:05;" : reply;
      this.assertCat(request, expected);
    }
    // Stock's CAT queue pop decrements count before advancing head while RX
    // interrupts stay enabled, so a back-to-back second command whose
    // terminator lands inside that narrow copy window (~5% of ms phases at
    // RadioSim's fast SCI4 feed rate) returns `?;` for the second command.
    // Shift phase slightly if that exact drop signature occurs, while still
    // requiring both pipelined commands to succeed together in one burst.
    for (const [command, , fullReply] of [
      ["FK01C,00;ID;", "FK01C,00,FAV,007,01;", "FK01C,00,FAV,007,01;ID0650;"],
      ["FK02W,FAV,B,MENU:1603;ID;", "FK01E,VERSION;", "FK01E,VERSION;ID0650;"],
    ] as const) {
      let reply = this.cat(command);
      for (let i = 0; i < 2; i++) {
        if (reply === fullReply || !reply.endsWith("?;")) break;
        this.advance(4);
        reply = this.cat(command);
      }
      assert.equal(
        reply,
        fullReply,
        `CAT ${JSON.stringify(command)} replied ${JSON.stringify(reply)}, expected ${JSON.stringify(fullReply)}`,
      );
    }
    for (const [direction, request, code] of VECTORS.reject) {
      const isUpper = request === request.toUpperCase() && request !== request.toLowerCase();
      if (
        direction === "request" &&
        isUpper &&
        request.endsWith(";") &&
        request.split(";").length - 1 === 1
      ) {
        this.assertCat(request, `FK01E,${code};`);
      }
    }
    // A long gap expires the partial frame in stock RX. A split within
    // the inter-byte timeout goes through as one write, never two.
    for (const [gap, reply] of [
      [50, "?;"],
      [5, VECTORS.exchange.change[1]],
    ] as const) {
      this.sim.catWrite("FK01W,FAV,B,ME");
      this.advance(gap);
      assert.equal(this.sim.catRead().length, 0);
      this.assertFram(FRAM_FAV_BASE, new Uint8Array(4).fill(0xff));
      this.assertCat("NU:1603;", reply);
    }
    this.cat("ST1;");
    this.cat("TS1;");
    this.assertCat("TS;", "TS1;");
    this.assertCat("FK02W,INVALID;", "?;");
    this.cat("TS0;");
    this.cat("AI1;");
    this.assertCat("AI;", "AI1;");
    assertCatPair(this, VECTORS.exchange.verify);
    this.assertCat("AI;", "AI1;"); // the client, not FK, enforces AI0
    this.assertWdtHealthy();
  }

  test_fk_errors_do_not_mutate_or_persist_defaults(): void {
    const writes = this.sim.status().framWriteCount;
    for (const [request, code] of [
      ["FK;", "VERSION"],
      ["FK0;", "VERSION"],
      ["FK0XW,FAV,A,FUNC:10;", "VERSION"],
      ["FK01C,0;", "FORMAT"],
      ["FK01C,03;", "CURSOR"],
      ["FK01A,FAV,B,002;", "CURSOR"],
      ["FK01A,FAV,B,100;", "CURSOR"],
      ["FK01A,FAV,P1B,999;", "SLOT"],
      ["FK01A,KEYS,P1B,999;", "SLOT"],
      ["FK01A,KEYS,B,001;", "CURSOR"],
      ["FK01R,KEYS,D;", "SLOT"],
      ["FK01R,KEYS,CWA;", "SLOT"],
      ["FK01R,KEYS1,A;", "RESOURCE"],
      ["FK01W,KEYS,A,FUNC:18,;", "FORMAT"],
      ["FK01W,KEYS,A,FUNC:1;", "FORMAT"],
      ["FK01W,KEYS,A,MENU:123;", "FORMAT"],
      ["FK01R,FAV,;", "FORMAT"],
      ["FK01R,FAV,A,;", "FORMAT"],
      ["FK01W,FAV,A,MENU:1603,;", "FORMAT"],
      ["FK01W,FAV,B,FUNC:5;", "FORMAT"],
      ["FK01W,KEYS,D,MENU:1X01;", "FORMAT"],
      ["FK01Q,FAV,D,TOOL:1;", "FORMAT"],
      ["FK01Q,FAV,D,TOOL:A_A;", "FORMAT"],
      ["FK01R,FAV,AAAAAAA;", "FORMAT"],
      ["FK01R,ABCDEFGHI,A;", "FORMAT"],
      ["FK01W,FAV,B,ITEM:1603;", "FORMAT"],
      ["FK01W,FAV,D,FUNC:18;", "SLOT"],
      [VECTORS.limits.write, "RESOURCE"],
      [VECTORS.limits.request, "RESOURCE"],
      [VECTORS.blocked.request, "RESOURCE"],
    ] as const) {
      this.assertCat(request, `FK01E,${code};`);
    }
    const invalidFavActions = [
      "MENU:0001",
      "MENU:0100",
      "MENU:1624",
      "MENU:1901",
      "FUNC:43",
      "FUNC:99",
      "PAGE:MODS",
      "TOOL:ABCDEFGHIJKLMNOPQR",
      ...STOCK.fav_excluded.map(i => `FUNC:${pad2(i)}`),
    ];
    for (const action of invalidFavActions) {
      this.assertCat(`FK01Q,FAV,B,${action};`, `FK01Q,FAV,B,${action},N;`);
      this.assertCat(`FK01W,FAV,B,${action};`, "FK01E,VALUE;");
    }
    for (const action of [
      "MENU:1603",
      "PAGE:MODS",
      "TOOL:QTUNE",
      "TOOL:SWEEP",
      "FUNC:43",
      "FUNC:99",
    ]) {
      this.assertCat(`FK01Q,KEYS,B,${action};`, `FK01Q,KEYS,B,${action},N;`);
      this.assertCat(`FK01W,KEYS,B,${action};`, "FK01E,VALUE;");
    }
    assert.equal(this.sim.status().framWriteCount, writes);
    this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([9, 13, 8]));
    this.assertRam(0xff9000, new Uint8Array(6));
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;");
    assert.equal(this.dsp().txActive, false);
  }

  test_fk_busy_all_operations_and_precedence(): void {
    const busy = (): void => {
      for (const body of [
        "C,00",
        "Q,FAV,B,FUNC:10",
        "A,FAV,B,000",
        "R,FAV,B",
        "W,FAV,B,MENU:1603",
        "W,KEYS,D,FUNC:18",
        "W,KEYS,A,FUNC:18",
        "Q,KEYS,C,FUNC:10",
        "A,KEYS,C,000",
        "R,KEYS,A",
      ]) {
        this.assertCat(`FK01${body};`, "FK01E,BUSY;");
      }
      this.assertCat("FK02W,INVALID;", "FK01E,VERSION;");
      this.assertCat("FK01W,KEYS,D,MENU:;", "FK01E,FORMAT;");
    };

    this.hold("F", () => {
      busy();
    });
    this.longHold("F", { holdMs: 2250 });
    this.tap("MULTI");
    this.assertInMenu(null, { editing: true });
    busy();
    this.tap("MULTI");
    this.tap("F");
    this.chord("F", "C");
    assert.ok((this.ram(0xff2031)[0] & 8) !== 0);
    busy();
    this.tap("F");
    this.cat("FA014200000;");
    this.ptt(true);
    assert.ok((this.ram(0xff2011)[0] & 0x80) !== 0);
    busy();
    this.ptt(false);
    this.cat("MD03;");
    this.cat("CS1;");
    this.assertCat("CS;", "CS1;");
    this.assertRam(0xff23fc, new Uint8Array([0])); // Spot is active without TX sequencing.
    busy();
    this.cat("CS0;");
    this.assertFram(FRAM_FAV_BASE, new Uint8Array(4).fill(0xff));
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;");
  }

  test_fk_all_assignable_wire_ids_match_panel_bytes(): void {
    const entries: Array<readonly [number, string]> = [];
    let menuIdx = 0;
    for (let section = 1; section <= STOCK.menu_counts.length; section++) {
      const count = STOCK.menu_counts[section - 1];
      for (let row = 1; row <= count; row++) {
        entries.push([menuIdx, `MENU:${pad2(section)}${pad2(row)}`]);
        menuIdx += 1;
      }
    }
    const excluded = new Set(STOCK.fav_excluded);
    for (const n of Object.values(STOCK.functions)) {
      if (!excluded.has(n)) {
        entries.push([0xc0 + n, `FUNC:${pad2(n)}`]);
      }
    }
    for (const [entry, action] of entries) {
      this.assertCat(`FK01Q,FAV,A,${action};`, `FK01Q,FAV,A,${action},Y;`, { waitMs: 10 });
      this.assertCat(`FK01W,FAV,A,${action};`, `FK01V,FAV,A,${action};`, { waitMs: 10 });
      this.assertFram(FRAM_FAV_BASE, new Uint8Array([0x46, entry, 0xc5, 0xca]));
    }
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }

  test_fk_fav_dynamic_power_standalone(): void {
    // TOOL:PWR works natively on FAV even without function-pages or dynamic-power.
    this.assertCat("FK01Q,FAV,B,TOOL:PWR;", "FK01Q,FAV,B,TOOL:PWR,Y;");
    this.assertCat("FK01W,FAV,B,TOOL:PWR;", "FK01V,FAV,B,TOOL:PWR;");
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,TOOL:PWR;");
    this.assertFram(FRAM_FAV_BASE, latin1Bytes("F\xcf\xa5\xca"));
    this.hold("F", () => {
      this.assertSoftkeys(["DNR", "PWR", "WDH"], {
        inverted: [true, true, true],
        board: "panel",
      });
    });
    this.powerCycle();
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,TOOL:PWR;");
    for (const [freq, mode, title] of [
      ["FA014200000;", "MD02;", "AUTO:HF SSB"],
      ["FA014060000;", "MD03;", "AUTO:HF OTHER"],
      ["FA050125000;", "MD03;", "AUTO:50M OTHER"],
      ["FA050400000;", "MD05;", "AUTO:50M AM"],
    ] as const) {
      this.cat(freq);
      this.cat(mode);
      this.chord("F", "B");
      this.assertToast(title, { board: "panel" });
      this.tap("MULTI");
    }
    this.assertWdtHealthy();
  }
}

export class PagedCATTests extends RadioTestCase {
  static override readonly patches: readonly string[] = PAGED_CAT_PATCHES;

  test_fk_keys_absent_on_both_pages(): void {
    assertNoGlobalKeys(this, { pages: true, modes: true });
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "NAR"], { board: "panel" });
    assertNoGlobalKeys(this, { pages: true, modes: true });
  }
}

export class LegacyPagesCATTests extends RadioTestCase {
  static override readonly patches: readonly string[] = PAGED_CAT_PATCHES;
  static override readonly contractIgnoredByteSpans: readonly (readonly [number, number])[] = [
    [0x461f4, 0x46200],
  ];

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    return legacyPagesStackImages(session, this.patches);
  }

  test_fk_old_pages_suppress_both_plain_resources(): void {
    assertNoGlobalKeys(this);
  }
}

export class MultiCATTests extends RadioTestCase {
  static override readonly patches: readonly string[] = [...FAV_CAT_PATCHES, "shift-multi"];

  test_fk_multi_walk_and_independent_writes(): void {
    runFkMultiWalkAndIndependentWrites(this, "KEYS,007");
  }

  test_fk_multi_panel_eligibility_and_no_invocation(): void {
    // All non-momentary F-LIST IDs, all stock Menu 01-01..18-03 items, and TOOL:PWR.
    const momentary = new Set([18, 19, 41, 42]);
    const choices: Array<readonly [string, number | null]> = Object.values(STOCK.functions).map(
      n => [`FUNC:${pad2(n)}`, momentary.has(n) ? null : 0xc0 + n] as const,
    );
    for (let section = 1; section <= STOCK.menu_counts.length; section++) {
      const count = STOCK.menu_counts[section - 1];
      for (let row = 1; row <= count; row++) {
        choices.push([
          `MENU:${pad2(section)}${pad2(row)}`,
          this.menuIndex(`${pad2(section)}-${pad2(row)}`),
        ]);
      }
    }
    choices.push(["TOOL:PWR", 0xa5]);

    const image = Uint8Array.from(this.sim.framBytes());
    const settings = Uint8Array.from(this.ram(0xff8dcc, 6));
    const cursor = Uint8Array.from(this.ram(0xff8cd6, 2));
    const focus = Uint8Array.from(this.ram(0xff8ced, 4));
    const active = Uint8Array.from(this.ram(0xff241c));

    for (const [value, entry] of choices) {
      const flag = entry === null ? "N" : "Y";
      this.assertCat(`FK01Q,MULTI,SHIFT,${value};`, `FK01Q,MULTI,SHIFT,${value},${flag};`, {
        waitMs: 15,
      });
      const reply = entry === null ? "FK01E,VALUE;" : `FK01V,MULTI,SHIFT,${value};`;
      this.assertCat(`FK01W,MULTI,SHIFT,${value};`, reply, { waitMs: 15 });
      if (entry !== null) {
        image.set(new Uint8Array([0x53, 0xca, entry]), 0x5804);
      }
      assertBytesEqual(this.sim.framBytes(), image);
      this.assertRam(0xff241c, active);
      this.assertRam(0xff8dcc, settings);
      this.assertRam(0xff8cd6, cursor);
      this.assertRam(0xff8ced, focus);
      this.assertRam(0xff9060, new Uint8Array(4));
      assert.equal(this.toastTimer(), 0);
      assert.equal(this.dsp().txActive, false);
    }
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }

  test_fk_multi_invalid_and_busy_are_read_only(): void {
    let writes = this.sim.status().framWriteCount;
    for (const value of [
      "MENU:0000",
      "MENU:1624",
      "FUNC:43",
      "FUNC:99",
      "PAGE:MODS",
      "TOOL:QTUNE",
      "TOOL:ABCDEFGHIJKLMNOPQR",
    ]) {
      this.assertCat(`FK01Q,MULTI,SHIFT,${value};`, `FK01Q,MULTI,SHIFT,${value},N;`);
      this.assertCat(`FK01W,MULTI,SHIFT,${value};`, "FK01E,VALUE;");
    }
    for (const [body, error] of [
      ["A,MULTI,SHIFT,999", "CURSOR"],
      ["A,MULTI,NORMA,999", "SLOT"],
      ["W,MULTI,SHIFTA,FUNC:43", "SLOT"],
      ["R,MULTI,SHIFT01", "FORMAT"],
      ["Q,MULTI,SHIFT,TOOL:ABCDEFGHIJKLMNOPQRS", "FORMAT"],
      ["R,MULTIX,NORMAL", "RESOURCE"],
      ["R,MULTI,SHIF", "SLOT"],
    ] as const) {
      this.assertCat(`FK01${body};`, `FK01E,${error};`);
    }
    assert.equal(this.sim.status().framWriteCount, writes);
    this.assertFram(0x5804, new Uint8Array(3).fill(0xff));
    let image!: Uint8Array;
    this.hold("F", () => {
      // Shift MULTI 0.5+ lazy-seeds in RAM only; preview leaves FRAM untouched.
      this.assertFram(0x5804, new Uint8Array(3).fill(0xff));
      image = Uint8Array.from(this.sim.framBytes());
      writes = this.sim.status().framWriteCount;
      for (const body of [
        "C,02",
        "A,MULTI,NORMAL,002",
        "R,MULTI,SHIFT",
        "Q,MULTI,NORMAL,FUNC:04",
        "W,MULTI,X,FUNC:10",
        "W,MULTI,SHIFT,FUNC:03",
      ]) {
        this.assertCat(`FK01${body};`, "FK01E,BUSY;");
      }
      this.assertCat("FK02R,MULTI,SHIFT;", "FK01E,VERSION;");
      this.assertCat("FK01W,MULTI,NORMAL,FUNC:0;", "FK01E,FORMAT;");
    });
    this.assertCat("FK01W,MULTI,SHIFT,TOOL:PWR;", "FK01V,MULTI,SHIFT,TOOL:PWR;");
    assert.equal(this.sim.status().framWriteCount, writes);
    assertBytesEqual(this.sim.framBytes(), image);
    this.cat("FA014200000;");
    this.ptt(true);
    assert.ok((this.ram(0xff2011)[0] & 0x80) !== 0);
    this.assertCat("FK01W,MULTI,NORMAL,MENU:1603;", "FK01E,BUSY;");
    this.ptt(false);
    this.assertFram(0x5804, new Uint8Array(3).fill(0xff));
  }

  test_fk_multi_panel_edits_and_divergence(): void {
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(this.menuIndex("02-01"));
    this.assertCat("FK01W,MULTI,SHIFT,FUNC:03;", "FK01E,BUSY;");
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertInMenu("02-01", { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,MENU:0201;");
    this.tap("F");
    this.turnMulti(3);
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;");
    const image = Uint8Array.from(this.sim.framBytes());
    image[0x5806] = 0xca;
    this.sim.loadFram(image);
    const writes = this.sim.status().framWriteCount;
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;");
    this.assertCat("FK01W,MULTI,SHIFT,FUNC:03;", "FK01E,SAVE;");
    this.assertCat("FK01W,MULTI,SHIFT,MENU:1601;", "FK01E,SAVE;");
    assert.equal(this.sim.status().framWriteCount, writes);
    assertBytesEqual(this.sim.framBytes(), image);
    this.assertRam(0xff9008, latin1Bytes("S\xca\xc3"));
  }

  test_fk_multi_bad_magic_or_shift_defaults_without_seeding(): void {
    for (const invalid of [
      latin1Bytes("X\x03\xc3"),
      latin1Bytes("M\x03\xff"),
      latin1Bytes("M\x03\xe9"),
      latin1Bytes("M\x03\xa5"),
    ]) {
      this.sim.restore(bootSnapshot(this));
      const image = Uint8Array.from(this.sim.framBytes());
      image.set(invalid, 0x5804);
      this.sim.loadFram(image);
      const writes = this.sim.status().framWriteCount;
      this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:PWR;");
      this.assertCat("FK01W,MULTI,SHIFT,TOOL:PWR;", "FK01V,MULTI,SHIFT,TOOL:PWR;");
      assert.equal(this.sim.status().framWriteCount, writes);
      assertBytesEqual(this.sim.framBytes(), image);
      this.assertCat("FK01W,MULTI,SHIFT,MENU:1623;", "FK01V,MULTI,SHIFT,MENU:1623;");
      image.set(latin1Bytes("S\xca\x9a"), 0x5804);
      assert.equal(this.sim.status().framWriteCount, writes + 3);
      assertBytesEqual(this.sim.framBytes(), image);
    }
  }

  test_shift_multi_takes_over_from_recalled_toast_favorite(): void {
    this.cat("MD03;");
    this.cat("KS012;");
    this.assertCat("FK01W,FAV,A,FUNC:30;", "FK01V,FAV,A,FUNC:30;");
    this.assertCat("FK01W,MULTI,SHIFT,MENU:1603;", "FK01V,MULTI,SHIFT,MENU:1603;");
    const pwrBefore = this.cat("EX1603;");

    // Recall SPD and verify plain MULTI adjusts CW speed across turns.
    this.chord("F", "A");
    this.turnMulti(1);
    assert.equal(this.cat("KS;"), "KS013;");
    assert.ok((this.ram(0xff2024)[0] & 2) !== 0);

    // Pressing [F] dismisses the SPD toast; a fresh [F]+turn MULTI hands
    // off cleanly to shift-multi (sentinel 0xfe) without interference.
    this.tap("F");
    assert.equal(this.ram(0xff2024)[0] & 2, 0);
    this.hold("F", () => {
      this.turnMulti(-1);
      assert.notEqual(this.cat("EX1603;"), pwrBefore);
      this.assertRam(0xff2426, new Uint8Array([0xfe]));
      assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
      assert.equal(this.cat("KS;"), "KS013;");
      // Subsequent ticks while [F] stays held leave shift-multi's 0xfe sentinel intact.
      this.advance(50);
      this.assertRam(0xff2426, new Uint8Array([0xfe]));
      assert.ok((this.ram(0xff2024)[0] & 2) !== 0);
    });
    // Releasing [F] immediately dismisses shift-multi's 0xfe toast.
    assert.equal(this.ram(0xff2024)[0] & 2, 0);
    this.assertNoToast({ board: "panel" });
  }
}

export class IncompatibleMultiCATTests extends RadioTestCase {
  static override readonly patches: readonly string[] = MultiCATTests.patches;
  static override readonly contractIgnoredByteSpans: readonly (readonly [number, number])[] = [
    [0x469fc, 0x46a00],
  ];

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(this.patches);
    assertBytesEqual(main.subarray(0x469fc, 0x46a00), asciiBytes("FKM2"));
    const image = Uint8Array.from(main);
    image.set(asciiBytes("FKM1"), 0x469fc);
    return [image, panel];
  }

  test_fk_multi_unknown_abi_not_discoverable_or_callable(): void {
    this.hold("F", () => {
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
    });
    const writes = this.sim.status().framWriteCount;
    this.assertCat("FK01C,01;", "FK01C,01,KEYS,007,02;");
    this.assertCat("FK01C,02;", "FK01C,02,END;");
    for (const body of [
      "R,MULTI,NORMAL",
      "A,MULTI,BAD,001",
      "Q,MULTI,SHIFT,FUNC:10",
      "W,MULTI,SHIFT,FUNC:10",
    ]) {
      this.assertCat(`FK01${body};`, "FK01E,RESOURCE;");
    }
    assert.equal(this.sim.status().framWriteCount, writes);
    this.assertFram(0x5804, new Uint8Array(3).fill(0xff));
  }
}

export class MultiLegacyPagesCATTests extends RadioTestCase {
  static override readonly patches: readonly string[] = [...PAGED_CAT_PATCHES, "shift-multi"];
  static override readonly contractIgnoredByteSpans: readonly (readonly [number, number])[] = [
    [0x461f4, 0x46200],
  ];

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    return legacyPagesStackImages(session, this.patches);
  }

  test_fk_multi_walk_and_independent_writes(): void {
    runFkMultiWalkAndIndependentWrites(this, null);
  }
}

export class ModeKeysCATTests extends RadioTestCase {
  static override readonly patches: readonly string[] = FAV_CAT_PATCHES;
  static override readonly upstreamPatches: readonly string[] = MODE_KEYS_UPSTREAM;

  test_fk_keys_absent_with_community_modekeys(): void {
    assertNoGlobalKeys(this, { modes: true });
    this.cat("MD03;");
    this.assertCat("MD0;", "MD03;");
    assertNoGlobalKeys(this, { modes: true });
  }

  test_fk_modes_all_slots_and_mode_transitions(): void {
    const before = Uint8Array.from(this.ram(0xff2070));
    const image = Uint8Array.from(this.sim.framBytes());
    let writes = this.sim.status().framWriteCount;
    const prefixes = ["SSB", "CW", "DATA", "FM"] as const;
    const letters = ["A", "B", "C"] as const;
    for (let bank = 0; bank < prefixes.length; bank++) {
      const prefix = prefixes[bank];
      for (let i = 0; i < letters.length; i++) {
        const slot = prefix + letters[i];
        this.assertCat(`FK01A,MODEKEYS,${slot},000;`, `FK01A,MODEKEYS,${slot},000,END;`);
        const offset = 0x5602 + 3 * bank + i;
        const initial = image[offset];
        this.assertCat(`FK01R,MODEKEYS,${slot};`, `FK01V,MODEKEYS,${slot},FUNC:${pad2(initial)};`);
        const code = 20 + 3 * bank + i;
        const value = `FUNC:${pad2(code)}`;
        const reply = `FK01V,MODEKEYS,${slot},${value};`;
        this.assertCat(`FK01Q,MODEKEYS,${slot},${value};`, `FK01Q,MODEKEYS,${slot},${value},Y;`);
        for (let rep = 0; rep < 2; rep++) {
          this.assertCat(`FK01W,MODEKEYS,${slot},${value};`, reply);
          this.assertCat(`FK01R,MODEKEYS,${slot};`, reply);
        }
        image[offset] = code;
        writes += 3;
        assert.equal(this.sim.status().framWriteCount, writes);
        assertBytesEqual(this.sim.framBytes(), image);
        this.assertRam(0xff2070, before);
        this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, image.subarray(0x5602, 0x5605));
      }
    }
    this.powerCycle();
    // Both sidebands, CW/R, RTTY-L/U, DATA-L/U and FM/AM.
    const allCodes = Uint8Array.from({ length: 12 }, (_, idx) => 20 + idx);
    for (const [command, bank] of [
      ["3", 1],
      ["7", 1],
      ["6", 2],
      ["9", 2],
      ["8", 2],
      ["C", 2],
      ["4", 3],
      ["5", 3],
      ["1", 0],
      ["2", 0],
    ] as const) {
      this.cat(`MD0${command};`);
      this.assertRam(0xff8f08, new Uint8Array([bank]));
      this.assertRam(
        MAIN_SOFT_KEY_ASSIGNMENTS,
        new Uint8Array([20 + bank * 3, 21 + bank * 3, 22 + bank * 3]),
      );
      this.assertFram(0x5602, allCodes);
    }
    this.assertWdtHealthy();
  }

  test_fk_modes_live_panel_edits_and_snapshot(): void {
    this.tap("F");
    this.tap("F");
    this.turnMulti(6);
    this.assertInFlist();
    this.assertCat("FK01W,MODEKEYS,SSBC,FUNC:10;", "FK01E,BUSY;");
    this.longHold("B");
    this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([9, 18, 8, 1]));
    // modekeys 1.1 persists an in-mode F-LIST edit to FRAM immediately.
    this.assertFram(0x5602, new Uint8Array([9, 18, 8]));
    this.powerCycle();
    this.assertSoftkeys(["SFT", "MOX", "NB"], { board: "panel" });
    this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([9, 18, 8, 1]));
    const writes = this.sim.status().framWriteCount;
    const stock = Uint8Array.from(this.fram(FRAM_KEYS, 4));
    this.assertCat("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:18;");
    this.assertCat("FK01W,MODEKEYS,SSBB,FUNC:18;", "FK01V,MODEKEYS,SSBB,FUNC:18;");
    this.assertCat("FK01W,MODEKEYS,SSBA,FUNC:09;", "FK01V,MODEKEYS,SSBA,FUNC:09;");
    assert.equal(this.sim.status().framWriteCount, writes);
    this.assertCat("FK01W,MODEKEYS,CWC,FUNC:03;", "FK01V,MODEKEYS,CWC,FUNC:03;");
    this.assertSoftkeys(["SFT", "MOX", "NB"], { board: "panel" });
    this.assertFram(0x5602, new Uint8Array([9, 18, 8, 9, 13, 3]));
    this.assertCat("FK01W,MODEKEYS,SSBC,FUNC:10;", "FK01V,MODEKEYS,SSBC,FUNC:10;");
    this.assertFram(0x5602, new Uint8Array([9, 18, 10, 9, 13, 3]));
    this.assertFram(FRAM_KEYS, stock);
    assert.equal(this.sim.status().framWriteCount, writes + 6);
    this.assertSoftkeys(["SFT", "MOX", "WDH"], { board: "panel" });
    this.powerCycle();
    this.assertSoftkeys(["SFT", "MOX", "WDH"], { board: "panel" });
    this.cat("MD03;");
    this.assertSoftkeys(["SFT", "SCP", "MON"], { board: "panel" });
    this.assertCat("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:18;");
    this.assertCat("FK01W,MODEKEYS,SSBB,FUNC:15;", "FK01V,MODEKEYS,SSBB,FUNC:15;");
    this.cat("MD02;");
    this.assertSoftkeys(["SFT", "DNR", "WDH"], { board: "panel" });
    this.assertWdtHealthy();
  }

  test_fk_modes_invalid_seed_or_partial_triple_does_not_repair(): void {
    const original = Uint8Array.from(this.sim.framBytes());
    for (const address of [0x5600, 0x5607]) {
      const image = Uint8Array.from(original);
      image[address] = 0xff;
      this.sim.loadFram(image);
      const writes = this.sim.status().framWriteCount;
      this.assertCat("FK01R,MODEKEYS,SSBA;", "FK01V,MODEKEYS,SSBA,FUNC:09;");
      this.assertCat("FK01R,MODEKEYS,CWA;", "FK01E,SAVE;");
      this.assertCat("FK01W,MODEKEYS,CWA,FUNC:10;", "FK01E,SAVE;");
      if (address === 0x5600) {
        this.assertCat("FK01W,MODEKEYS,SSBB,FUNC:10;", "FK01E,SAVE;");
      }
      assert.equal(this.sim.status().framWriteCount, writes);
      assertBytesEqual(this.sim.framBytes(), image);
      this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([9, 13, 8]));
    }
  }
}

export class MixedModeKeysCATTests extends RadioTestCase {
  static override readonly patches: readonly string[] = [
    ...FAV_CAT_PATCHES,
    "shift-multi",
    "function-pages",
    "lifecycle-bus",
    "tx-bus",
    "menu-bus",
    "swr-meter",
    "quick-tune",
    "mode-select",
  ];
  static override readonly upstreamPatches: readonly string[] = [
    ...MODE_KEYS_UPSTREAM,
    "ft891_keyhook_chain",
    "ft891_bandupdown",
    "ft891_voltmeter",
  ];

  test_fk_multi_walk_and_independent_writes(): void {
    runFkMultiWalkAndIndependentWrites(this, "MODEKEYS,FFF", [
      ["PAGE:MODS", "Y"],
      ["TOOL:QTUNE", "Y"],
      ["TOOL:PWR", "Y"],
      ["TOOL:MODE", "Y"],
    ]);
  }

  test_fk_modes_all_stock_ids_no_invocation(): void {
    const image = Uint8Array.from(this.sim.framBytes());
    const active = Uint8Array.from(this.ram(0xff241c));
    for (const code of Object.values(STOCK.functions)) {
      const value = `FUNC:${pad2(code)}`;
      const reply = `FK01V,MODEKEYS,SSBA,${value};`;
      this.assertCat(`FK01Q,MODEKEYS,SSBA,${value};`, `FK01Q,MODEKEYS,SSBA,${value},Y;`, {
        waitMs: 80,
      });
      this.assertCat(`FK01W,MODEKEYS,SSBA,${value};`, reply, { waitMs: 80 });
      this.assertCat("FK01R,MODEKEYS,SSBA;", reply, { waitMs: 80 });
      image[0x5602] = code;
      assertBytesEqual(this.sim.framBytes(), image);
      this.assertRam(MAIN_SOFT_KEY_ASSIGNMENTS, new Uint8Array([code, 13, 8]));
      this.assertRam(0xff241c, active);
      this.assertRam(0xff23fc, new Uint8Array([0]));
      assert.equal(this.dsp().txActive, false);
    }
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }

  test_fk_modes_busy_precedence_and_denials(): void {
    let image!: Uint8Array;
    let writes = 0;
    this.hold("F", () => {
      // The first Shift MULTI preview seeds its own three bytes.
      this.assertSubLine("MLT:HF SSB PWR", { board: "panel" });
      image = Uint8Array.from(this.sim.framBytes());
      writes = this.sim.status().framWriteCount;
      for (const body of [
        "C,01",
        "A,MODEKEYS,CWA,001",
        "Q,MODEKEYS,FMB,FUNC:13",
        "R,MODEKEYS,SSBA",
        "W,MODEKEYS,DATAC,FUNC:36",
        "W,MODEKEYS,X,FUNC:99",
      ]) {
        this.assertCat(`FK01${body};`, "FK01E,BUSY;");
      }
      this.assertCat("FK02R,MODEKEYS,SSBA;", "FK01E,VERSION;");
      this.assertCat("FK01W,MODEKEYS,X,FUNC:1;", "FK01E,FORMAT;");
    });
    for (const value of [
      "FUNC:43",
      "FUNC:99",
      "MENU:1603",
      "PAGE:MODS",
      "TOOL:QTUNE",
      "TOOL:ABCDEFGHIJKLMNOPQR",
    ]) {
      this.assertCat(`FK01Q,MODEKEYS,DATAC,${value};`, `FK01Q,MODEKEYS,DATAC,${value},N;`);
      this.assertCat(`FK01W,MODEKEYS,DATAC,${value};`, "FK01E,VALUE;");
    }
    for (const slot of ["SSB", "SSBD", "CWAA", "RTTYA", "AMA", "DATAAA", "DATABX"]) {
      this.assertCat(`FK01W,MODEKEYS,${slot},FUNC:99;`, "FK01E,SLOT;");
    }
    this.assertCat("FK01R,MODEKEYX,CWA;", "FK01E,RESOURCE;");
    this.assertCat("FK01A,MODEKEYS,FMB,001;", "FK01E,CURSOR;");
    this.assertCat("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:PWR;");
    assert.equal(this.sim.status().framWriteCount, writes);
    assertBytesEqual(this.sim.framBytes(), image);
    assertCatPair(this, VECTORS.exchange.change);
    this.assertCat("FK01W,MODEKEYS,DATAC,FUNC:36;", "FK01V,MODEKEYS,DATAC,FUNC:36;");
    assertCatPair(this, VECTORS.exchange.verify);
    this.assertWdtHealthy();
  }
}

export class FavoritesCATBusTests extends RadioTestCase {
  static override readonly patches: readonly string[] = [
    ...FAV_CAT_PATCHES,
    "lifecycle-bus",
    "function-pages",
    "tx-bus",
    "menu-bus",
    "swr-meter",
    "quick-tune",
  ];

  test_fk_rejects_write_during_quick_tune(): void {
    this.assertCat("FK01C,01;", "FK01C,01,KEYS,007,02;");
    this.assertCat("FK01Q,KEYS,B,TOOL:QTUNE;", "FK01Q,KEYS,B,TOOL:QTUNE,N;");
    this.assertCat("FK01W,KEYS,B,TOOL:QTUNE;", "FK01E,VALUE;");
    this.cat("FA014200000;MD02;");
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;");
    this.startQuickTune();
    this.assertCat(VECTORS.exchange.change[0], "FK01E,BUSY;");
    this.assertCat("FK01W,KEYS,B,FUNC:00;", "FK01E,BUSY;");
    this.assertRam(0xff9034, new Uint8Array([0x03])); // FK did not cancel the bus owner.
    this.tap("F");
    this.assertRam(0xff9034, new Uint8Array([0]));
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,FUNC:05;");
    this.assertFram(FRAM_FAV_BASE, new Uint8Array(4).fill(0xff));
    this.assertWdtHealthy();
  }
}

export class FavoritesCATStackTests extends EmbeddedMainTestCase {
  static override readonly patches: readonly string[] = [...EmbeddedMainTestCase.patches, "tx-bus"];

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    // Scope also patches DSP, which RadioSim doesn't execute. Exercise
    // just its pinned MAIN parser hook alongside VS and the other mods.
    if (session.flashPatchesDir === null) {
      throw new SkipTestError("needs ft891_scope from the pinned 891flash revision");
    }
    const path = join(session.flashPatchesDir, "ft891_scope.patch.json");
    if (!existsSync(path)) {
      throw new SkipTestError("needs ft891_scope from the pinned 891flash revision");
    }
    const raw = readUpstreamPatch(path);
    const parsed = JSON.parse(Buffer.from(raw).toString("utf8")) as {
      targets: { main: unknown };
    };
    const scope = { targets: { main: parsed.targets.main } };
    const regions = patchRegions(scope, { main: session.stockMain }, "scope").main;
    const [main] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(this.fillSlots(main));
    const written = new Uint8Array(image.length);
    for (let i = 0; i < image.length; i++) {
      written[i] = image[i] !== session.stockMain[i] ? 1 : 0;
    }
    for (const region of regions) {
      applyRegionChecked(image, written, region, { board: "main", owner: "scope" });
    }
    return [image, session.stockPanel];
  }

  test_fk_multi_walk_and_independent_writes(): void {
    runFkMultiWalkAndIndependentWrites(this, ["MODEKEYS,FFF", "PAGES,038"]);
  }

  test_fk_coexists_with_id_ex_vs_zs(): void {
    this.assertCat("FK01W,FAV,B,MENU:1601;", "FK01V,FAV,B,MENU:1601;");
    for (const [request, reply] of VECTORS.transport) {
      this.assertCat(request, reply);
    }
    for (const pair of [VECTORS.exchange.change, VECTORS.exchange.verify]) {
      this.assertCat("ID;", "ID0650;");
      this.assertCat("EX1601;", "EX1601050;");
      this.assertCat("VS;", EmbeddedMainTestCase.vsReply, { waitMs: 250 });
      this.assertCat("ZS300;", "ZS00;");
      assertCatPair(this, pair);
    }
    this.hold("F", () => {
      this.assertSoftkey(1, "HFP", { inverted: true, board: "panel" });
    });
    this.assertWdtHealthy();
  }
}

/** End-to-end Menu 19-xx binding, preview, live overlay, RO browse, and CAT FK. */
export class MenuFavoritesMenuBusTests extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "menu-bus",
    "swr-tone", // 19-02 (slot 1)
    "swr-hold", // 19-08 (slot 7)
    "menu-favorites",
  ] as const;

  static override readonly contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "menu-favorites:menu-probe",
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
    const tmp = mkdtempSync(join(tmpdir(), "ft891-menu-probe-"));
    try {
      for (const region of linkTarget(
        spec.targets.main,
        spec.root,
        binutilsDir(),
        null,
        join(tmp, "probe"),
      )) {
        applyRegionChecked(image, written, region, { board: "main", owner: "menu-probe" });
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    return [image, panel];
  }

  test_bind_preview_live_edit_ro_browse_and_cat_fk(): void {
    // Seed menu cursor at 18-03 (0x9e) so Menu browse opens right before 19-02.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e;
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();

    // Open Menu (key-bus 2.0 s hold), scroll to 19-08 (slot 7 -> live 160), long-hold A.
    this.longHold("F", { holdMs: 2250 });
    this.assertInMenu(0x9e, { editing: false });
    this.turnMulti(1); // 19-02 (159)
    this.turnMulti(1); // 19-08 (160)
    this.assertInMenu(160, { editing: false });
    this.longHold("A", { holdMs: 1100 });

    // Scroll to 19-96 READ_ONLY probe (19-91=161, 19-93=162, 19-95=163, 19-96=164), long-hold B.
    for (let i = 0; i < 4; i++) this.turnMulti(1);
    this.assertInMenu(164, { editing: false });
    this.longHold("B", { holdMs: 1100 });
    this.tap("F");
    this.assertOnOperatingScreen();

    // Verify FRAM persistence (primary 0x5800 + sidecar 0x5bf0) and Shift preview labels.
    this.assertFram(FRAM_FAV_BASE, new Uint8Array([0x46, 0x9f, 0x9f, 0xca]));
    this.assertFram(FRAM_FAV_MB_BASE, new Uint8Array([0x42, 7, 95, 0xff]));
    this.hold("F", () => {
      this.assertSoftkey(0, "19-08", { inverted: true, board: "panel" });
      this.assertSoftkey(1, "19-96", { inverted: true, board: "panel" });
    });

    // Recall [F]+[A] -> editable 19-08 opens live RX MULTI overlay, step CW commits across reboot.
    const beforeVal = this.cat("EX1908;");
    this.chord("F", "A");
    this.assertOnOperatingScreen();
    this.assertToast("SWR HOLD", { board: "panel" });
    this.turnMulti(1);
    const afterVal = this.cat("EX1908;");
    assert.notEqual(afterVal, beforeVal);
    this.tap("MULTI"); // dismiss overlay
    this.powerCycle();
    assert.equal(this.cat("EX1908;"), afterVal);

    // Recall [F]+[B] -> READ_ONLY 19-96 opens Menu browse at live index 164 (never live overlay).
    this.chord("F", "B");
    this.assertInMenu(164, { editing: false });
    this.tap("F");
    this.assertOnOperatingScreen();

    // CAT FK v1: Q/W/R for installed 19-xx, zero-write no-op, and invalid/uninstalled rejections.
    this.assertCat("FK01R,FAV,A;", "FK01V,FAV,A,MENU:1908;");
    this.assertCat("FK01R,FAV,B;", "FK01V,FAV,B,MENU:1996;");
    this.assertCat("FK01Q,FAV,C,MENU:1902;", "FK01Q,FAV,C,MENU:1902,Y;");
    this.assertCat("FK01Q,FAV,C,MENU:1901;", "FK01Q,FAV,C,MENU:1901,N;");
    this.assertCat("FK01Q,FAV,C,MENU:1900;", "FK01Q,FAV,C,MENU:1900,N;");
    this.assertCat("FK01Q,FAV,C,MENU:1997;", "FK01Q,FAV,C,MENU:1997,N;");
    this.assertCat("FK01W,FAV,C,MENU:1901;", "FK01E,VALUE;");
    this.assertCat("FK01Q,KEYS,A,MENU:1902;", "FK01Q,KEYS,A,MENU:1902,N;");
    this.assertCat("FK01W,FAV,C,MENU:1902;", "FK01V,FAV,C,MENU:1902;");
    const writesBefore = this.sim.status().framWriteCount;
    this.assertCat("FK01W,FAV,C,MENU:1902;", "FK01V,FAV,C,MENU:1902;");
    assert.equal(this.sim.status().framWriteCount, writesBefore);

    // Uninstalled slot (pre-seed slot 0 / 19-01 in FAV A): Shift preview shows N/A,
    // recall does not open Menu, and FK01R still reports MENU:1901.
    const fram2 = Uint8Array.from(this.sim.framBytes());
    fram2.set(new Uint8Array([0x46, 0x9f, 0x9f, 0x9f]), FRAM_FAV_BASE);
    fram2.set(new Uint8Array([0x42, 0, 95, 1]), FRAM_FAV_MB_BASE);
    this.sim.loadFram(fram2);
    this.powerCycle();
    this.hold("F", () => {
      this.assertSoftkey(0, "N/A", { inverted: true, board: "panel" });
    });
    this.chord("F", "A");
    this.assertOnOperatingScreen();
    this.assertCat("FK01R,FAV,A;", "FK01V,FAV,A,MENU:1901;");
    this.assertWdtHealthy();
  }
}
