/** MODS navigation with real tools and simulation-only fixtures. */

import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  UPSTREAM_RECOMMENDED,
  RadioTestCase,
  type AcceptanceSession,
} from "../../tools/acceptance.ts";
import {
  ROOT,
  actionDescriptor,
  binutilsDir,
  linkTarget,
  readSpec,
  type Action,
  type Place,
  type Ptr,
  type Target,
} from "../../tools/patchbuild.ts";

interface FkVectors {
  readonly bindings: ReadonlyArray<readonly [string, string, string, string, string, string]>;
}

const FIXTURES = join(ROOT, "tests", "fixtures", "fk-v1");
const VECTORS = JSON.parse(readFileSync(join(FIXTURES, "vectors.json"), "utf8")) as FkVectors;
const PATCH_DIR = import.meta.dirname;
const BASE = ["key-bus", "lifecycle-bus", "function-pages"] as const;
const PAGE = 0xff8cf1;
const STATE = 0xff9050;
const GRID = 0xff2a19;
const PROBE = 0xff9054; // Test-only selected ID and call counter

const HYBRID_BASE = 0x5ba0;
const RECORDS = 0x5bb4;
const PROBE_ACTION: Action = {
  type: "tool",
  id: "TEST",
  label: "QTUNE",
  assignable: true,
  code: 0xfe,
  callback: "_qtune",
};
const BANK_INFO: Readonly<Record<string | number, readonly [string, number]>> = {
  1: ["SSB", 0],
  2: ["P2 ", 12],
  SSB: ["SSB", 0],
  CW: ["CW ", 3],
  DATA: ["DAT", 6],
  FM: ["FM ", 9],
  P2: ["P2 ", 12],
};

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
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

function filledBytes(length: number, value: number): Uint8Array {
  return new Uint8Array(length).fill(value);
}

function withToolsImages(
  session: AcceptanceSession,
  patches: readonly string[],
  slots: readonly (readonly [number, string])[],
  action: Action | null = null,
): readonly [Uint8Array, Uint8Array] {
  const [main, panel] = session.buildStack(patches);
  const image = Uint8Array.from(main);
  const target = readSpec(join(PATCH_DIR, "patch.toml")).targets.main;
  const places: readonly Place[] = [
    { address: 0x49a00, sources: ["probe.s"], headers: [], over: "erased", size: null },
  ];
  const ptrs: readonly Ptr[] = slots.map(([slot, name]) => ({
    address: 0x49000 + slot * 4,
    symbol: name,
    over: "erased",
    expect: null,
  }));
  const fixture: Target = {
    ...target,
    places,
    hooks: [],
    ptrs,
    symbols: { probe_selected: PROBE, probe_calls: PROBE + 1 },
  };
  const tmp = mkdtempSync(join(tmpdir(), "ft891-fp-tools-"));
  try {
    const regions = linkTarget(fixture, PATCH_DIR, binutilsDir(), null, join(tmp, "fixture"));
    if (action !== null) {
      regions.push(actionDescriptor(action, fixture.ptrs));
    }
    for (const region of regions) {
      for (let i = 0; i < region.data.length; i++) {
        if (image[region.address + i] !== 0xff) {
          throw new Error("tool fixture collision");
        }
      }
      image.set(region.data, region.address);
    }
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
  return [image, panel];
}

function withTools(
  session: AcceptanceSession,
  patches: readonly string[],
  slots: readonly (readonly [number, string])[],
  action: Action | null = null,
): Uint8Array {
  const [main, panel] = withToolsImages(session, patches, slots, action);
  return session.snapshotImages(main, panel)[0];
}

class AssignmentsTestCase extends RadioTestCase {
  protected watchRx(ms: number): void {
    for (let i = 0; i < ms; i++) {
      this.advance(1);
      this.assertRam(0xff9034, new Uint8Array([0])); // TX Bus request and lock
      assert.equal(this.ram(0xff2019)[0] & 2, 0); // CW carrier
      assert.equal(this.ram(0xff2018)[0] & 0x4f, 0); // MOX/REQ/VOX
      assert.equal(this.ram(0xff201c)[0] & 0x80, 0); // TXW
      this.assertRam(0xff23fc, new Uint8Array([0]));
      assert.equal(this.sim.mainIoShadow(0xfffba4) & 4, 0);
      this.assertRam(0xff9092, new Uint8Array([0])); // no sweep arm, even before TX
    }
  }

  protected exchange(request: string, reply: string): void {
    this.sim.catWrite(request);
    this.watchRx(80);
    assert.deepEqual(this.sim.catRead(), asciiBytes(reply), request);
  }

  protected assertActions(dest: string, rows: readonly (readonly [string, string])[]): void {
    for (let i = 0; i < rows.length; i++) {
      const [value, flag] = rows[i];
      const prefix = `FK01A,${dest},${String(i).padStart(3, "0")}`;
      this.exchange(`${prefix};`, `${prefix},${value},${flag},${String(i + 1).padStart(3, "0")};`);
      const probe = `FK01Q,${dest},${value}`;
      this.exchange(`${probe};`, `${probe},${flag};`);
    }
    const end = `FK01A,${dest},${String(rows.length).padStart(3, "0")}`;
    this.exchange(`${end};`, `${end},END;`);
    this.exchange(
      `FK01A,${dest},${String(rows.length + 1).padStart(3, "0")};`,
      "FK01E,CURSOR;",
    );
  }

  protected inert(key: string, ms = 100): void {
    this.sim.keyDown(key);
    this.watchRx(ms);
    this.sim.keyUp(key);
    this.watchRx(260);
  }

  protected bindMod(bank: number | string, letter: string, code: number | null): void {
    const [tag, base] = BANK_INFO[bank];
    const slot = base + "ABC".indexOf(letter);
    const before = Uint8Array.from(this.sim.framBytes());
    const live = Uint8Array.from(this.ram(0xff8cee, 3));
    const writes = this.sim.status().framWriteCount;
    this.inert(letter, 1400);
    const expected = `MODS ${tag} ${letter} ${code !== null ? "SAVED" : "DENY "}`;
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes(expected));
    const offset = RECORDS + 4 * slot;
    if (code !== null) {
      if (before[HYBRID_BASE] !== 0x48) {
        const page = base === 12 ? 1 : 0;
        before.set(
          [
            0x48,
            page,
            10,
            9,
            16,
            30,
            31,
            32,
            6,
            12,
            9,
            39,
            36,
            37,
            4,
            13,
            7,
            0xff,
            0xff,
            0xff,
          ],
          HYBRID_BASE,
        );
        before.set([0x4d, 14, 0xa0, 0xa0 ^ 0xff], RECORDS + 4 * 14);
        before.set(live, 0x16e);
      }
      before.set([0x4d, slot, code, code ^ 0xff], offset);
    } else {
      assert.equal(this.sim.status().framWriteCount, writes);
    }
    assert.deepEqual(this.sim.framBytes(), before);
  }

  protected prompt(): void {
    this.inert("CLAR");
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("BIND MODS: A B C"));
  }
}

export class InertShortcut extends AssignmentsTestCase {
  static override readonly patches = [...BASE, "softkey-pages"] as const;

  static override stackImages(
    this: typeof InertShortcut,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    return withToolsImages(
      session,
      this.patches,
      [
        [0, "_sweep"],
        [5, "_qtune"],
      ],
      PROBE_ACTION,
    );
  }

  test_sparse_page_and_one_press_only(): void {
    this.highlightMod("QTUNE");
    for (const key of ["A", "F", "CLAR", "MULTI"]) {
      this.prompt();
      this.inert(key);
      this.assertRam(STATE, new Uint8Array([1, 1, 2]));
    }
    this.prompt();
    this.bindMod(1, "A", 0xa0);
    this.bindMod(1, "C", 0xfe);
    this.turnMulti(1);
    this.bindMod(1, "C", null); // Legacy entry without metadata.
    this.turnMulti(1);
    this.longHold("F");
    this.assertSoftkey(0, "MODS", { board: "panel" });
    this.assertSoftkey(2, "QTUNE", { board: "panel" });
    const writes = this.sim.status().framWriteCount;
    this.inert("A", 1700);
    this.assertRam(STATE, new Uint8Array([1, 1, 2]));
    this.assertRam(PROBE, new Uint8Array(2));
    this.longHold("F");
    this.press("C", { settleMs: 130 });
    this.assertRam(PROBE, new Uint8Array([2, 1]));
    this.watchRx(2200);
    this.release("C");
    this.assertRam(PROBE, new Uint8Array([2, 1]));
    assert.equal(this.sim.status().framWriteCount, writes);
  }

  test_missing_revoked_returning_and_reordered(): void {
    this.highlightMod("QTUNE");
    this.bindMod(1, "B", 0xfe);
    this.longHold("F");
    const saved = Uint8Array.from(this.sim.framBytes());
    const stacks = [
      this.session.bootSnapshot(["key-bus", "softkey-pages"])[0],
      this.session.bootSnapshot(InertShortcut.patches)[0],
      withTools(this.session, InertShortcut.patches, [[5, "_sweep"]]),
      withTools(this.session, InertShortcut.patches, [[5, "_qtune"]], {
        ...PROBE_ACTION,
        assignable: false,
      }),
    ];
    for (const stack of stacks) {
      this.restoreBaseline(stack);
      this.sim.loadFram(saved);
      this.powerCycle();
      this.assertSoftkey(1, "N/A", { board: "panel" });
      const writes = this.sim.status().framWriteCount;
      this.inert("B", 1300);
      assert.equal(this.sim.status().framWriteCount, writes);
      this.assertRam(PROBE, new Uint8Array(2));
      assert.equal(this.ram(0xff202b)[0] & 2, 0); // no stock scope
      this.assertFram(RECORDS, saved.subarray(RECORDS, RECORDS + 60));
    }
    this.restoreBaseline(
      withTools(
        this.session,
        InertShortcut.patches,
        [
          [1, "_qtune"],
          [4, "_sweep"],
        ],
        { ...PROBE_ACTION, label: "NEW" },
      ),
    );
    this.sim.loadFram(saved);
    this.powerCycle();
    this.assertSoftkey(1, "NEW", { board: "panel" });
    this.assertRam(PROBE, new Uint8Array(2));
    this.inert("B");
    this.assertRam(PROBE, new Uint8Array([2, 1]));
  }

  test_interrupted_binding_and_loss_of_grid_never_leak_the_hold(): void {
    this.highlightMod("QTUNE");
    const before = Uint8Array.from(this.sim.framBytes());
    this.press("C");
    this.turnMulti(1);
    this.watchRx(1300);
    this.release("C");
    this.assertRam(STATE, new Uint8Array([1, 1, 2]));
    this.prompt();
    this.press("A");
    this.ptt(true);
    assert.equal(this.inFlist(), false);
    this.ptt(false);
    this.watchRx(1300);
    this.release("A");
    this.assertOnOperatingScreen();
    this.assertRam(PROBE, new Uint8Array(2));
    assert.deepEqual(this.sim.framBytes(), before);
  }
}

export class EmptyPages extends RadioTestCase {
  static override readonly patches = BASE;

  test_no_entries_is_stock(): void {
    const walk = (): Array<readonly [Uint8Array, Uint8Array] | readonly [Uint8Array, number]> => {
      const out: Array<readonly [Uint8Array, Uint8Array] | readonly [Uint8Array, number]> = [];
      for (let i = 0; i < 4; i++) {
        this.tap("F");
        out.push([Uint8Array.from(this.lcd()), Uint8Array.from(this.ram(PAGE, 8))]);
      }
      out.push([Uint8Array.from(this.sim.framBytes()), this.sim.status().framWriteCount]);
      return out;
    };

    const actual = walk();
    this.assertRam(STATE, new Uint8Array(3));
    this.restoreBaseline(this.session.bootSnapshot(BASE.slice(0, -1))[0]);
    assert.deepEqual(actual, walk());
  }
}

export class TwoTools extends AssignmentsTestCase {
  static override readonly patches = [
    ...BASE,
    "scratch-bus",
    "tx-bus",
    "swr-meter",
    "quick-tune",
    "menu-bus",
    "atas-tune",
    "display-bus",
    "menu-favorites",
    "shift-multi",
    "softkey-pages",
  ] as const;

  static override stackImages(
    this: typeof TwoTools,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    return withToolsImages(session, this.patches, [[0, "_sweep"]]);
  }

  protected openPage(): void {
    this.assertRam(STATE, new Uint8Array([0, 0, 2]));
    for (let i = 0; i < 4; i++) {
      this.tap("F");
    }
    this.assertInFlist();
    assert.deepEqual(
      this.panelRam(GRID, 31),
      concatBytes(
        new Uint8Array([0x00, 0x05, 0x00]),
        asciiBytes("MODS  CLAR:BIND "),
        new Uint8Array([0x05]),
        asciiBytes("SWEEP"),
        new Uint8Array([0x05]),
        asciiBytes("QTUNE"),
      ),
    );
  }

  test_full_stack_turn_select_and_wrap(): void {
    this.cat("FA014200000;MD02;");
    this.openPage();
    const before = Uint8Array.from(this.sim.framBytes());
    let writes = this.sim.status().framWriteCount;
    const first = Uint8Array.from(this.lcd());
    this.turnMulti(-1);
    assert.deepEqual(this.panelRam(GRID), new Uint8Array([0x01]));
    assert.notDeepEqual(this.lcd(), first);
    this.tap("MULTI");
    this.assertRam(0xff9034, new Uint8Array([0x03]));
    assert.equal(this.dsp().txActive, true);
    this.tap("F");
    this.assertRam(0xff9034, new Uint8Array([0]));
    this.assertOnOperatingScreen();
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.deepEqual(this.sim.framBytes(), before);
    this.tap("F"); // last real page
    this.tap("F");
    this.assertRam(STATE, new Uint8Array([1, 1, 2]));
    writes = this.sim.status().framWriteCount;
    this.turnMulti(1);
    assert.deepEqual(this.lcd(), first);
    this.longHold("MULTI");
    this.assertRam(PROBE, new Uint8Array([1, 1]));
    this.assertRam(PAGE, new Uint8Array([0x02]));
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.deepEqual(this.sim.framBytes(), before);
    this.assertRam(0xff909a, new Uint8Array([0x01])); // scratch is still FREE
    this.tap("F");
    assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("FUNCTION-1"));
    this.assertRam(PAGE, new Uint8Array([0]));
  }

  test_no_hidden_assignment_or_chord_and_long_f_closes(): void {
    this.openPage();
    const before = Uint8Array.from(this.sim.framBytes());
    for (const key of ["A", "B", "C"]) {
      this.inert(key);
      this.inert(key, 1600); // No descriptor: still grid-only.
      this.chord("F", key);
    }
    for (const key of ["MULTI", "QMB", "AB", "CLAR"]) {
      this.chord("F", key);
      assert.equal(this.dsp().txActive, false);
    }
    this.assertRam(PROBE, new Uint8Array(2));
    assert.deepEqual(this.sim.framBytes(), before);
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.longHold("F");
    this.assertOnOperatingScreen();
    this.tap("F");
    assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("CW SETTING"));
  }

  test_selection_and_shift_turn_never_request_tx(): void {
    this.openPage();
    const before = Uint8Array.from(this.sim.framBytes());
    // Sample requests through the gesture, not just the settled LED.
    for (const key of ["MULTI", "F"]) {
      this.sim.keyDown(key);
      for (let ms = 0; ms < 450; ms++) {
        if (ms === 100 && key === "F") {
          this.sim.turnMulti(1, { stepMs: 1 });
        }
        if (ms === 240) {
          this.sim.keyUp(key);
        }
        this.advance(1);
        assert.equal(this.ram(0xff2018)[0] & 0x4f, 0); // MOX/REQ/VOX
        assert.equal(this.ram(0xff201c)[0] & 0x80, 0); // TXW
        this.assertRam(0xff23fc, new Uint8Array([0])); // sequencer
        this.assertRam(0xff9034, new Uint8Array([0])); // Quick Tune
      }
    }
    this.assertRam(PROBE, new Uint8Array([1, 1]));
    this.assertRam(STATE, new Uint8Array([1, 0, 2]));
    assert.deepEqual(this.sim.framBytes(), before);
  }

  test_restart_restores_stock_cursor(): void {
    this.openPage();
    this.turnMulti(1);
    const before = Uint8Array.from(this.fram(0x16e, 12));
    this.powerCycle();
    this.assertRam(STATE, new Uint8Array([0, 0, 2]));
    this.tap("F");
    assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("CW SETTING"));
    assert.deepEqual(this.fram(0x16e, 12), before);
  }

  test_all_optional_page_combinations(): void {
    const cls = this.constructor as typeof TwoTools;
    for (let bits = 0; bits < 8; bits++) {
      this.sim.restore(cls._bootSnapshot!);
      const image = Uint8Array.from(this.sim.framBytes());
      image[0x220] = (image[0x220] & 0x1f) | (bits << 5);
      this.sim.loadFram(image);
      this.powerCycle();
      const pages = [0, 1, 2, ...[3, 4, 5].filter(p => (bits & (1 << (5 - p))) !== 0)];
      for (const page of pages) {
        this.tap("F", { settleMs: 170 });
        this.assertRam(PAGE, new Uint8Array([page]));
        assert.deepEqual(this.panelRam(GRID + 1), new Uint8Array([page]), `bits=${bits}`);
      }
      const writes = this.sim.status().framWriteCount;
      this.tap("F");
      assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"), `bits=${bits}`);
      this.assertRam(PAGE, new Uint8Array([pages[pages.length - 1]]));
      assert.equal(this.sim.status().framWriteCount, writes, `bits=${bits}`);
      this.tap("F");
      assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("FUNCTION-1"), `bits=${bits}`);
    }
  }
}

export class ProfileSubpage extends RadioTestCase {
  static override readonly patches = [...TwoTools.patches, "profiles"] as const;

  static override stackImages(
    this: typeof ProfileSubpage,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    return withToolsImages(session, this.patches, [[5, "_sweep"]]);
  }

  test_back_returns_to_profl_between_two_other_tools(): void {
    for (let i = 0; i < 4; i++) {
      this.tap("F");
    }
    this.turnMulti(1);
    const root = Uint8Array.from(this.lcd());
    const before = Uint8Array.from(this.sim.framBytes());
    assert.deepEqual(
      this.panelRam(GRID + 25, 6),
      concatBytes(new Uint8Array([0x85]), asciiBytes("PROFL")), // inverted
    );
    this.longHold("MULTI");
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("PROFILE 1: EMPTY"));
    this.turnMulti(-1);
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("PROFILE 4: EMPTY"));
    this.tap("F");
    assert.deepEqual(this.lcd(), root);
    this.assertRam(STATE, new Uint8Array([1, 1, 3]));
    this.turnMulti(1);
    this.tap("MULTI");
    this.assertRam(PROBE, new Uint8Array([1, 1]));
    this.assertRam(0xff909a, new Uint8Array([0x01])); // scratch still FREE
    assert.deepEqual(this.sim.framBytes(), before);
    this.tap("F");
    assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("FUNCTION-1"));
  }

  testDocScreenshot(): void {
    // Open F-LIST on FUNCTION-1, then brief-hold [F] (~0.5 s) to wrap backward into MODS.
    this.tap("F");
    assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("FUNCTION-1"));
    this.sim.keyDown("F");
    this.advance(600);
    this.sim.keyUp("F");
    this.advance(260);
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.captureScreenshot("function-pages");
  }
}

export class SixTools extends RadioTestCase {
  static override readonly patches = BASE;

  static override stackImages(
    this: typeof SixTools,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const slots: Array<readonly [number, string]> = [];
    for (let i = 0; i < 6; i++) {
      slots.push([i, i % 2 !== 0 ? "_qtune" : "_sweep"]);
    }
    return withToolsImages(session, this.patches, slots);
  }

  test_short_f_leaving_mods_plays_key_click(): void {
    for (let i = 0; i < 4; i++) {
      this.tap("F");
    }
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    assert.equal(this.sim.status().sidetoneHz, 0);
    this.press("F", { settleMs: 100 });
    this.release("F", { settleMs: 0 });
    this.waitUntil(() => this.sim.status().sidetoneHz === 880, {
      timeoutMs: 200,
      pollMs: 1,
      description: "the stock key click when leaving MODS",
    });
    this.advance(260);
    assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("FUNCTION-1"));
  }

  test_two_rows_and_remembered_cursor(): void {
    for (let i = 0; i < 4; i++) {
      this.tap("F");
    }
    assert.deepEqual(this.panelRam(GRID + 1), new Uint8Array([0x02]));
    const slotOrder = [0, 1, 2, 5, 6, 7];
    for (let index = 0; index < slotOrder.length; index++) {
      const slot = slotOrder[index];
      const expected = concatBytes(
        new Uint8Array([0x05]),
        asciiBytes(index % 2 !== 0 ? "QTUNE" : "SWEEP"),
      );
      assert.deepEqual(this.panelRam(GRID + 19 + slot * 6, 6), expected);
    }
    const frames = new Set<string>();
    for (let i = 0; i < 6; i++) {
      assert.deepEqual(this.panelRam(GRID), new Uint8Array([i]));
      frames.add(Buffer.from(this.lcd()).toString("hex"));
      this.turnMulti(1);
    }
    assert.equal(frames.size, 6);
    this.turnMulti(-1);
    assert.deepEqual(this.panelRam(GRID), new Uint8Array([0x05]));
    for (let i = 0; i < 4; i++) {
      this.tap("F");
    }
    assert.deepEqual(this.panelRam(GRID), new Uint8Array([0x05]));
    this.tap("MULTI");
    this.assertRam(PROBE, new Uint8Array([2, 1]));
  }
}

export class QuickShortcut extends AssignmentsTestCase {
  static override readonly patches = [
    ...BASE,
    "softkey-pages",
    "tx-bus",
    "display-bus",
    "menu-bus",
    "swr-meter",
    "quick-tune",
  ] as const;

  protected setupKey(): void {
    this.cat("FA014200000;MD02;");
    this.highlightMod("QTUNE");
    this.bindMod(1, "B", 0xa1);
    this.prompt();
    this.bindMod(1, "A", 0xa0);
    this.inert("F", 1200);
    this.assertSoftkeys(["MODS", "QTUNE", "DNF"], { board: "panel" });
  }

  test_bind_cancel_page_recall_then_one_guarded_request(): void {
    this.setupKey();
    const before = Uint8Array.from(this.sim.framBytes());
    this.inert("A", 1250);
    this.assertRam(STATE, new Uint8Array([1, 0, 1]));
    this.prompt();
    this.inert("MULTI");
    this.inert("F", 1250);
    this.assertOnOperatingScreen();
    this.press("B", { settleMs: 180 });
    this.assertRam(0xff9034, new Uint8Array([0x03]));
    assert.equal(this.dsp().txActive, true);
    this.advance(1250);
    const timer = this.ram(0xff9032, 2);
    assert.ok(((timer[0] << 8) | timer[1]) < 2900);
    this.press("F", { settleMs: 300 }); // Abort even with opening B held.
    this.watchRx(200);
    this.release("F");
    this.release("B", { settleMs: 0 });
    this.watchRx(350);
    assert.deepEqual(this.sim.framBytes(), before);
    this.tap("B");
    assert.equal(this.dsp().txActive, true);
    this.tap("B");
    this.watchRx(300);
    this.assertWdtHealthy();
  }

  test_rejection_does_not_queue_or_leak_scope(): void {
    this.setupKey();
    this.ptt(true);
    assert.equal(this.dsp().txActive, true);
    this.press("B");
    this.assertRam(0xff9034, new Uint8Array([0]));
    this.ptt(false);
    this.watchRx(1300);
    this.release("B", { settleMs: 0 });
    this.watchRx(300);
    assert.equal(this.ram(0xff202b)[0] & 2, 0);
    this.cat("FA010000000;");
    this.assertCat("FA;", "FA010000000;");
    this.inert("B", 1500);
    this.assertOnOperatingScreen();
  }
}

export class StackedAssignments extends AssignmentsTestCase {
  static override readonly patches = [
    ...TwoTools.patches,
    "profiles",
    "swr-replay",
    "swr-plot",
    "swr-sweep",
  ] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;

  test_both_banks_cold_boot_replacement_and_shift(): void {
    this.cat("FA014200000;MD02;");
    const original = Uint8Array.from(this.ram(0xff8cee, 3));
    const favorites = Uint8Array.from(this.fram(0x5800, 4));
    this.highlightMod("QTUNE");
    this.bindMod(1, "A", 0xa1);
    this.turnMulti(1); // PLOT (assignable -> binds and launches direct picker)
    this.bindMod(1, "A", 0xa4);
    this.turnMulti(1); // PROFL (assignable -> binds and launches direct picker)
    this.bindMod(1, "A", 0xa3);
    this.turnMulti(-2); // restore QTUNE on A
    this.bindMod(1, "A", 0xa1);
    this.prompt();
    this.bindMod(1, "C", 0xa0);
    this.inert("F", 1200);
    this.assertSoftkeys(["QTUNE", "SFT", "MODS"], { board: "panel" });
    this.assertRam(0xff8cee, original);
    this.chord("F", "A");
    assert.equal(this.cat("NR0;"), "NR01;");
    this.inert("F");
    this.chord("F", "CLAR");
    this.assertSoftkeys(["SPL", "SCP", "MODS"], { board: "panel" });
    this.highlightMod("SWEEP");
    this.bindMod(2, "C", 0xa2);
    this.prompt();
    this.bindMod(2, "A", 0xa0);
    this.inert("F", 1200);
    this.assertSoftkeys(["MODS", "SCP", "SWEEP"], { board: "panel" });
    const saved = Uint8Array.from(this.fram(RECORDS, 60));
    this.powerCycle();
    this.assertFram(RECORDS, saved);
    this.assertSoftkeys(["MODS", "SCP", "SWEEP"], { board: "panel" });
    this.inert("A");
    this.assertRam(STATE, new Uint8Array([1, 0, 4])); // QTUNE highlighted
    assert.deepEqual(this.panelRam(GRID + 20, 5), asciiBytes("QTUNE"));
    this.inert("F", 1200);
    this.longHold("F", { holdMs: 2250 });
    const index = this.menuState().index;
    this.tap("C");
    this.tap("C");
    this.tap("F");
    this.assertFram(RECORDS + 56, new Uint8Array([0x4b, 14, index, index ^ 0xff]));
    this.assertFram(RECORDS, saved.subarray(0, 56));
    this.chord("F", "CLAR");
    this.assertSoftkeys(["QTUNE", "SFT", "MODS"], { board: "panel" });
    this.inert("C");
    this.tap("F"); // wrap from MODS to FUNCTION-1
    assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("FUNCTION-1"));
    this.turnMulti(10);
    this.inert("A", 1300); // restore WDH, the same underlying ID
    this.assertSoftkey(0, "WDH", { board: "panel" });
    this.assertFram(RECORDS, filledBytes(4, 0xff));
    this.assertFram(RECORDS + 4, saved.subarray(4, 56));
    this.assertFram(0x5800, favorites);
    this.powerCycle();
    this.assertSoftkeys(["WDH", "SFT", "MODS"], { board: "panel" });
    this.assertWdtHealthy();
  }

  test_fk_pages_panel_shortcuts_are_readable_not_invoked_or_queued(): void {
    this.cat("FA014200000;MD02;");
    this.highlightMod("QTUNE");
    this.bindMod(1, "A", 0xa1);
    this.prompt();
    this.bindMod(1, "C", 0xa0);
    this.inert("F", 1200);
    this.chord("F", "CLAR");
    this.highlightMod("SWEEP");
    this.bindMod(2, "C", 0xa2);
    this.inert("F", 1200);

    const before = Uint8Array.from(this.sim.framBytes());
    const writes = this.sim.status().framWriteCount;
    const checks: readonly (readonly [string, string])[] = [
      ["MODEKEYS,SSBA", "TOOL:QTUNE"],
      ["MODEKEYS,SSBC", "PAGE:MODS"],
      ["PAGES,P2C", "TOOL:SWEEP"],
    ];
    for (const [dest, value] of checks) {
      this.exchange(`FK01R,${dest};`, `FK01V,${dest},${value};`);
      this.exchange(`FK01Q,${dest},${value};`, `FK01Q,${dest},${value},Y;`);
      this.exchange(`FK01W,${dest},${value};`, `FK01V,${dest},${value};`);
    }
    this.exchange("FK01A,MODEKEYS,SSBA,000;", "FK01A,MODEKEYS,SSBA,000,PAGE:MODS,Y,001;");
    this.exchange("FK01W,PAGES,P2B,TOOL:CWDEC;", "FK01E,VALUE;");
    this.exchange("FK01W,PAGES,P2B,FUNC:13;", "FK01V,PAGES,P2B,FUNC:13;");
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.deepEqual(this.sim.framBytes(), before);
    this.exchange("FK01W,PAGES,P2B,FUNC:18;", "FK01V,PAGES,P2B,FUNC:18;");
    before[0x16f] = 18;
    before[HYBRID_BASE + 2 + 13] = 18;
    assert.deepEqual(this.sim.framBytes(), before);
    this.exchange("FK01W,MODEKEYS,SSBA,FUNC:10;", "FK01V,MODEKEYS,SSBA,FUNC:10;");
    before.set(filledBytes(4, 0xff), RECORDS);
    this.exchange("FK01W,PAGES,P2C,MENU:1603;", "FK01V,PAGES,P2C,MENU:1603;");
    before.set([0x4b, 0x0e, 0x86, 0x79], RECORDS + 56);
    assert.deepEqual(this.sim.framBytes(), before);
    this.watchRx(500);
    this.assertSoftkeys(["SPL", "MOX", "HFP"], { board: "panel" });
    this.powerCycle();
    this.watchRx(500);
    this.exchange("FK01R,MODEKEYS,SSBC;", "FK01V,MODEKEYS,SSBC,PAGE:MODS;");
    this.assertSoftkeys(["SPL", "MOX", "HFP"], { board: "panel" });
    this.assertWdtHealthy();
  }

  test_fk_dynamic_both_pages_and_shift_multi(): void {
    const rows: readonly (readonly [string, string])[] = [
      ["PAGE:MODS", "Y"],
      ["TOOL:QTUNE", "Y"],
      ["TOOL:SWEEP", "Y"],
      ["TOOL:PROFL", "Y"],
      ["TOOL:PLOT", "Y"],
    ];
    const favRows: readonly (readonly [string, string])[] = [...rows, ["TOOL:PWR", "Y"]];
    this.exchange("FK01C,01;", "FK01C,01,MODEKEYS,FFF,02;");
    this.exchange("FK01C,02;", "FK01C,02,PAGES,038,03;");
    this.exchange("FK01C,03;", "FK01C,03,MULTI,002,04;");
    this.exchange("FK01C,04;", "FK01C,04,END;");
    this.exchange("FK01W,MULTI,SHIFT,FUNC:03;", "FK01V,MULTI,SHIFT,FUNC:03;");
    const before = Uint8Array.from(this.sim.framBytes());
    const live = Uint8Array.from(this.ram(0xff8cee, 3));
    const state = Uint8Array.from(this.ram(STATE, 4));
    let writes = this.sim.status().framWriteCount;
    for (const destination of ["MULTI,SHIFT", "FAV,A"]) {
      this.assertActions(destination, favRows);
      for (const action of [
        "PAGE:MODS",
        "TOOL:QTUNE",
        "TOOL:SWEEP",
        "TOOL:PROFL",
        "TOOL:PLOT",
      ]) {
        this.exchange(`FK01Q,${destination},${action};`, `FK01Q,${destination},${action},Y;`);
      }
      this.exchange(`FK01Q,${destination},TOOL:CWDEC;`, `FK01Q,${destination},TOOL:CWDEC,N;`);
      this.exchange(`FK01W,${destination},TOOL:CWDEC;`, "FK01E,VALUE;");
    }
    for (const value of [
      "TOOL:CWDEC",
      "TOOL:MODS",
      "PAGE:QTUNE",
      "TOOL:QTUN",
      "TOOL:QTUNE2",
      "PAGE:ABCDEFGHIJKLMNOPQR",
    ]) {
      this.exchange(`FK01Q,PAGES,P2A,${value};`, `FK01Q,PAGES,P2A,${value},N;`);
      this.exchange(`FK01W,PAGES,P2A,${value};`, "FK01E,VALUE;");
    }
    this.exchange("FK01Q,PAGES,P1A,TOOL:QTUNE;", "FK01E,SLOT;");
    this.exchange("FK01Q,MODEKEYS,SSBA,TOOL:ABCDEFGHIJKLMNOPQRS;", "FK01E,FORMAT;");
    this.exchange("FK01A,PAGES,P2C,100;", "FK01E,CURSOR;");
    this.exchange("FK01A,PAGES,P2C,-01;", "FK01E,FORMAT;");

    const destGroups: readonly (readonly [string, number])[] = [
      ["PAGES,P2", 12],
      ["MODEKEYS,SSB", 0],
    ];
    for (const [destPrefix, base] of destGroups) {
      for (const [bank, slot, , , request] of VECTORS.bindings) {
        if (bank !== "pages") continue;
        const letter = slot[2];
        const dest = `${destPrefix}${letter}`;
        this.assertActions(dest, rows);
        const index = "ABC".indexOf(letter);
        const target = base + index;
        const code = 0xa0 + index;
        const action = request.slice(request.lastIndexOf(",") + 1).replace(/;+$/, "");
        const write = `FK01W,${dest},${action};`;
        const effective = `FK01V,${dest},${action};`;
        this.exchange(write, effective);
        this.exchange(write, effective);
        this.exchange(`FK01R,${dest};`, effective);
        if (before[HYBRID_BASE] !== 0x48) {
          before.set(
            [
              0x48,
              0x00,
              10,
              9,
              16,
              30,
              31,
              32,
              6,
              12,
              9,
              39,
              36,
              37,
              4,
              13,
              7,
              0xff,
              0xff,
              0xff,
            ],
            HYBRID_BASE,
          );
          before.set([0x4d, 14, 0xa0, 0xa0 ^ 0xff], RECORDS + 4 * 14);
          before.set(live, 0x16e);
          writes += 83;
        } else {
          writes += 4;
        }
        const offset = RECORDS + 4 * target;
        before.set([0x4d, target, code, code ^ 0xff], offset);
        assert.equal(this.sim.status().framWriteCount, writes);
        assert.deepEqual(this.sim.framBytes(), before);
        this.assertRam(0xff8cee, live);
        this.assertRam(STATE, state);
      }
      if (base === 12) {
        this.assertSoftkeys(["WDH", "SFT", "DNF"], { board: "panel" });
      }
    }
    this.watchRx(300);
    this.assertSoftkeys(["MODS", "QTUNE", "SWEEP"], { board: "panel" });
    this.chord("F", "CLAR");
    this.assertSoftkeys(["MODS", "QTUNE", "SWEEP"], { board: "panel" });
    this.highlightMod("QTUNE");
    this.bindMod(2, "C", 0xa1);
    this.inert("F", 1200);
    this.exchange("FK01R,PAGES,P2C;", "FK01V,PAGES,P2C,TOOL:QTUNE;");
    this.exchange("FK01R,MODEKEYS,SSBC;", "FK01V,MODEKEYS,SSBC,TOOL:SWEEP;");
    this.powerCycle();
    this.watchRx(300);
    this.assertSoftkeys(["MODS", "QTUNE", "QTUNE"], { board: "panel" });
    this.exchange("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,FUNC:03;");
    this.chord("F", "CLAR");
    this.assertSoftkeys(["MODS", "QTUNE", "SWEEP"], { board: "panel" });
    this.assertWdtHealthy();
  }

  test_profl_and_sweep_direct_shortcuts_across_all_hotkey_banks(): void {
    this.cat("FA014200000;MD02;");
    // Bind PROFL to plain P1 [A], FAV [B], and Shift MULTI via CAT FK.
    for (const dest of ["MODEKEYS,SSBA", "FAV,B", "MULTI,SHIFT"]) {
      this.exchange(`FK01W,${dest},TOOL:PROFL;`, `FK01V,${dest},TOOL:PROFL;`);
    }
    // Plain [A] opens PROFILE child picker directly; hold [F] closes back to RX.
    this.tap("A");
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("PROFILE 1: EMPTY"));
    this.longHold("F");
    this.assertOnOperatingScreen();
    // FAV [F]+[B] opens PROFILE child picker directly.
    this.hold("F", () => {
      this.assertSoftkey(1, "PROFL", { inverted: true, board: "panel" });
      this.assertSubLine("MLT:PROFL", { board: "panel" });
    });
    this.chord("F", "B");
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("PROFILE 1: EMPTY"));
    this.longHold("F");
    this.assertOnOperatingScreen();
    // Shift MULTI [F]+turn is a safe no-op; [F]+push opens PROFILE child picker directly.
    this.hold("F", () => {
      this.turnMulti(1);
    });
    this.assertOnOperatingScreen();
    assert.equal(this.dsp().txActive, false);
    this.chord("F", "MULTI");
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("PROFILE 1: EMPTY"));
    this.longHold("F");
    this.assertOnOperatingScreen();
    // Bind SWEEP to FAV [C] and Shift MULTI: seed SWR cal so SWEEP runs live,
    // verify [F]+turn no-ops, and verify [F]+[C] and [F]+push MULTI start a sweep!
    this.exchange("FK01W,FAV,C,TOOL:SWEEP;", "FK01V,FAV,C,TOOL:SWEEP;");
    this.exchange("FK01W,MULTI,SHIFT,TOOL:SWEEP;", "FK01V,MULTI,SHIFT,TOOL:SWEEP;");
    const fram = Uint8Array.from(this.sim.framBytes());
    for (const offset of [0xdf, 0xe3, 0xe7]) {
      fram[offset] = 128;
    }
    this.sim.loadFram(fram);
    this.powerCycle();
    this.cat("FA014200000;MD02;");
    this.hold("F", () => {
      this.assertSoftkey(2, "SWEEP", { inverted: true, board: "panel" });
      this.assertSubLine("MLT:SWEEP", { board: "panel" });
      this.turnMulti(1);
    });
    assert.equal(this.dsp().txActive, false);
    this.chord("F", "C", { preMs: 80, keyMs: 80, settleMs: 200 });
    this.waitUntil(() => this.dsp().txActive, { timeoutMs: 2500 });
    this.tap("MULTI"); // pause/stop sweep
    this.longHold("F");
    this.watchRx(300);
    this.chord("F", "MULTI", { preMs: 80, keyMs: 80, settleMs: 200 });
    this.waitUntil(() => this.dsp().txActive, { timeoutMs: 2500 });
    this.tap("MULTI"); // pause/stop sweep
    this.longHold("F");
    this.watchRx(300);
    this.assertWdtHealthy();
  }
}

/** Verify QTUNE and PAGE:MODS bind and invoke on FAV and Shift MULTI WITHOUT softkey-pages. */
export class StandaloneShiftShortcutsWithoutSoftkeyPages extends AssignmentsTestCase {
  static override readonly patches = [
    ...BASE,
    "tx-bus",
    "display-bus",
    "menu-bus",
    "swr-meter",
    "quick-tune",
    "menu-favorites",
    "shift-multi",
  ] as const;

  test_qtune_and_page_mods_bind_preview_and_invoke_without_softkey_pages(): void {
    this.cat("FA014200000;MD02;");
    // 1. On-panel MODS -> QTUNE + F+A binds to FAV A (0x5801 = 0xa1).
    this.highlightMod("QTUNE");
    this.chord("F", "A", { preMs: 150 });
    this.assertOnOperatingScreen();
    this.assertFram(0x5800, new Uint8Array([0x46, 0xa1, 0xc5, 0xca]));

    // 2. CLAR -> BIND MODS: F+KEY + F+B binds PAGE:MODS to FAV B without softkey-pages.
    this.highlightMod("QTUNE");
    this.tap("CLAR");
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("BIND MODS: F+KEY"));
    this.chord("F", "B", { preMs: 150 });
    this.assertOnOperatingScreen();
    this.assertFram(0x5800, new Uint8Array([0x46, 0xa1, 0xa0, 0xca]));

    // 3. MODS -> QTUNE + F+MULTI binds to Shift MULTI (0x5804 = ['S', 0xca, 0xa1]).
    this.highlightMod("QTUNE");
    this.chord("F", "MULTI", { preMs: 150 });
    this.assertOnOperatingScreen();
    this.assertFram(0x5804, new Uint8Array([0x53, 0xca, 0xa1]));

    // 4. [F]-hold previews inverted QTUNE, MODS, and MLT:QTUNE; [F]+turn MULTI never keys TX!
    this.hold("F", () => {
      this.assertSoftkey(0, "QTUNE", { inverted: true, board: "panel" });
      this.assertSoftkey(1, "MODS", { inverted: true, board: "panel" });
      this.assertSubLine("MLT:QTUNE", { board: "panel" });
      this.turnMulti(1);
      assert.equal(this.dsp().txActive, false);
    });
    assert.equal(this.dsp().txActive, false);

    // 5. [F]+[B] opens MODS grid directly.
    this.chord("F", "B");
    this.assertRam(STATE, new Uint8Array([1, 0, 1]));
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.longHold("F");
    this.assertOnOperatingScreen();

    // 6. [F]+[A] starts Quick Tune and survives chord release; next tap cancels.
    this.chord("F", "A", { preMs: 80, keyMs: 80, settleMs: 250 });
    this.assertRam(0xff9034, new Uint8Array([0x03]));
    assert.equal(this.dsp().txActive, true);
    this.advance(300);
    assert.equal(this.dsp().txActive, true);
    this.tap("A");
    this.watchRx(300);
    this.assertRam(0xff9034, new Uint8Array([0]));

    // 7. [F]+push MULTI starts Quick Tune and survives chord release; next tap cancels.
    this.chord("F", "MULTI", { preMs: 80, keyMs: 80, settleMs: 250 });
    this.assertRam(0xff9034, new Uint8Array([0x03]));
    assert.equal(this.dsp().txActive, true);
    this.advance(300);
    assert.equal(this.dsp().txActive, true);
    this.tap("F");
    this.watchRx(300);
    this.assertRam(0xff9034, new Uint8Array([0]));

    // 8. CAT FK v1 round-trip works for FAV and MULTI,SHIFT without softkey-pages.
    const expectedActions: readonly (readonly [string, string])[] = [
      ["PAGE:MODS", "Y"],
      ["TOOL:QTUNE", "Y"],
      ["TOOL:PWR", "Y"],
    ];
    for (const dest of ["FAV,A", "MULTI,SHIFT"]) {
      this.assertActions(dest, expectedActions);
    }
    this.exchange("FK01R,FAV,A;", "FK01V,FAV,A,TOOL:QTUNE;");
    this.exchange("FK01R,FAV,B;", "FK01V,FAV,B,PAGE:MODS;");
    this.exchange("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,TOOL:QTUNE;");
    this.exchange("FK01W,MULTI,SHIFT,PAGE:MODS;", "FK01V,MULTI,SHIFT,PAGE:MODS;");
    this.exchange("FK01R,MULTI,SHIFT;", "FK01V,MULTI,SHIFT,PAGE:MODS;");
    this.assertWdtHealthy();
  }
}

export class DynamicCATTests extends AssignmentsTestCase {
  static override readonly patches = [
    ...BASE,
    "display-bus",
    "menu-favorites",
    "softkey-pages",
  ] as const;

  protected assertNoQuick(rows: readonly (readonly [string, string])[]): void {
    const writes = this.sim.status().framWriteCount;
    this.assertActions("MODEKEYS,SSBB", rows);
    this.exchange("FK01Q,MODEKEYS,SSBB,TOOL:QTUNE;", "FK01Q,MODEKEYS,SSBB,TOOL:QTUNE,N;");
    this.exchange("FK01W,MODEKEYS,SSBB,TOOL:QTUNE;", "FK01E,VALUE;");
    assert.equal(this.sim.status().framWriteCount, writes);
  }

  test_fk_dynamic_empty_or_legacy_only_grid(): void {
    this.assertNoQuick([]);
    this.exchange("FK01Q,MODEKEYS,SSBB,PAGE:MODS;", "FK01Q,MODEKEYS,SSBB,PAGE:MODS,N;");
    this.exchange("FK01W,MODEKEYS,SSBB,PAGE:MODS;", "FK01E,VALUE;");
    this.restoreBaseline(withTools(this.session, DynamicCATTests.patches, [[5, "_qtune"]]));
    this.assertNoQuick([["PAGE:MODS", "Y"]]);
    this.exchange("FK01W,MODEKEYS,SSBB,PAGE:MODS;", "FK01V,MODEKEYS,SSBB,PAGE:MODS;");
    this.assertRam(PROBE, new Uint8Array(2));
    this.assertRam(STATE, new Uint8Array([0, 0, 1]));
  }

  test_fk_dynamic_moved_renamed_then_revoked(): void {
    const quick = readSpec(join(ROOT, "patches", "quick-tune", "patch.toml")).actions[0];
    const action: Action = { ...quick, callback: "_qtune", label: "NEW" };
    const slots: readonly (readonly [number, string])[] = [
      [0, "_sweep"],
      [5, "_qtune"],
    ];
    this.restoreBaseline(withTools(this.session, DynamicCATTests.patches, slots, action));
    this.assertActions("MODEKEYS,SSBB", [
      ["PAGE:MODS", "Y"],
      ["TOOL:QTUNE", "Y"],
    ]);
    this.exchange("FK01W,MODEKEYS,SSBB,TOOL:NEW;", "FK01E,VALUE;");
    this.exchange("FK01W,MODEKEYS,SSBB,TOOL:QTUNE;", "FK01V,MODEKEYS,SSBB,TOOL:QTUNE;");
    this.watchRx(300);
    this.assertSoftkey(1, "NEW", { board: "panel" });
    this.assertRam(PROBE, new Uint8Array(2));
    const before = Uint8Array.from(this.sim.framBytes());
    this.restoreBaseline(
      withTools(this.session, DynamicCATTests.patches, slots, { ...action, assignable: false }),
    );
    this.sim.loadFram(before);
    this.powerCycle();
    this.assertNoQuick([
      ["PAGE:MODS", "Y"],
      ["TOOL:QTUNE", "N"],
    ]);
    this.exchange("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,TOOL:QTUNE;");
    this.assertSoftkey(1, "N/A", { board: "panel" });
    this.assertFram(RECORDS + 4, new Uint8Array([0x4d, 0x01, 0xa1, 0x5e]));
    this.assertRam(PROBE, new Uint8Array(2));
  }

  test_fk_dynamic_incompatible_owners_and_malformed_rows(): void {
    const [main, panel] = this.session.buildStack([
      ...DynamicCATTests.patches,
      "tx-bus",
      "menu-bus",
      "swr-meter",
      "quick-tune",
      "profiles",
    ]);
    const installed: readonly (readonly [string, string])[] = [
      ["PAGE:MODS", "Y"],
      ["TOOL:PROFL", "Y"],
    ];
    const mutations: readonly (readonly [number, Uint8Array, readonly (readonly [string, string])[]])[] =
      [
        [0x46bfc, asciiBytes("FKA2"), []],
        [0x46bf8, filledBytes(4, 0xff), []],
        [0x4901c, asciiBytes("FPA2"), []],
        [0x49004, new Uint8Array([0x00, 0x04, 0x00, 0x01]), installed], // odd pointer
        [0x49e08, new Uint8Array([0xa0]), installed.slice(1)], // page code collision
        [0x49e09, new Uint8Array([0x02]), installed], // malformed policy
        [0x49e0a, new Uint8Array([0x06]), installed], // invalid label length
        [0x49e18, new Uint8Array([0xa1, 0xff]), installed.slice(0, 1)], // malformed duplicate
      ];
    for (const [address, change, rows] of mutations) {
      const image = Uint8Array.from(main);
      image.set(change, address);
      this.restoreBaseline(this.session.snapshotImages(image, panel)[0]);
      this.assertNoQuick(rows);
      if (!rows.some(([val, flag]) => val === "PAGE:MODS" && flag === "Y")) {
        this.exchange("FK01W,PAGES,P2C,PAGE:MODS;", "FK01E,VALUE;");
      }
      this.exchange("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:09;");
      this.assertWdtHealthy();
    }
  }

  test_fk_dynamic_busy_precedence_and_stale_record(): void {
    this.restoreBaseline(
      this.session.bootSnapshot([...DynamicCATTests.patches, "profiles"])[0],
    );
    this.tap("F");
    let writes = this.sim.status().framWriteCount;
    for (const request of [
      "A,MODEKEYS,SSBB,000",
      "A,MODEKEYS,SSBB,999",
      "Q,MODEKEYS,SSBB,PAGE:MODS",
      "W,MODEKEYS,SSBB,PAGE:MODS",
      "W,PAGES,P1X,TOOL:PROFL",
    ]) {
      this.exchange(`FK01${request};`, "FK01E,BUSY;");
    }
    this.exchange("FK01A,MODEKEYS,SSBB,-01;", "FK01E,FORMAT;");
    this.exchange("FK02A,MODEKEYS,SSBB,-01;", "FK01E,VERSION;");
    assert.equal(this.sim.status().framWriteCount, writes);
    this.inert("F", 1200);
    this.assertNoQuick([
      ["PAGE:MODS", "Y"],
      ["TOOL:PROFL", "Y"],
    ]);
    this.exchange("FK01R,MODEKEYS,SSBB;", "FK01V,MODEKEYS,SSBB,FUNC:09;");
    // Persist header first, then corrupt FRAM behind RAM's back.
    this.exchange("FK01W,MODEKEYS,SSBA,PAGE:MODS;", "FK01V,MODEKEYS,SSBA,PAGE:MODS;");
    const image = Uint8Array.from(this.sim.framBytes());
    image.set([0x4d, 0x01, 0xa3, 0x5c], RECORDS + 4);
    this.sim.loadFram(image);
    writes = this.sim.status().framWriteCount;
    this.exchange("FK01W,MODEKEYS,SSBB,PAGE:MODS;", "FK01E,SAVE;");
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.deepEqual(this.sim.framBytes(), image);
  }
}

export class BriefFHoldStepBack extends AssignmentsTestCase {
  static override readonly patches = [
    ...BASE,
    "menu-bus",
    "display-bus",
    "menu-favorites",
    "shift-multi",
    "softkey-pages",
    "profiles",
    "dynamic-power",
  ] as const;

  protected briefHoldF(holdMs = 600): void {
    this.sim.keyDown("F");
    this.watchRx(holdMs);
    this.sim.keyUp("F");
    this.watchRx(260);
  }

  test_brief_f_hold_steps_back_across_all_optional_pages_and_mods(): void {
    const cls = this.constructor as typeof BriefFHoldStepBack;
    for (const bits of [0, 2, 5, 7]) {
      this.sim.restore(cls._bootSnapshot!);
      const image = Uint8Array.from(this.sim.framBytes());
      image[0x220] = (image[0x220] & 0x1f) | (bits << 5);
      this.sim.loadFram(image);
      this.powerCycle();

      const pages = [0, 1, 2, ...[3, 4, 5].filter(p => (bits & (1 << (5 - p))) !== 0)];
      // Open F-LIST on FUNCTION-1 (page 0).
      this.tap("F");
      this.assertInFlist();
      this.assertRam(PAGE, new Uint8Array([0]));
      assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("FUNCTION-1"));

      // Brief [F] hold (~600 ms) wraps backward from FUNCTION-1 -> MODS without writing FRAM.
      const writesBeforeMods = this.sim.status().framWriteCount;
      this.briefHoldF(600);
      this.assertInFlist();
      this.assertRam(STATE, new Uint8Array([1, 0, 2]));
      assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
      assert.equal(this.sim.status().framWriteCount, writesBeforeMods);

      // Forward short tap from MODS returns cleanly to FUNCTION-1, then step back to MODS again.
      this.tap("F");
      this.assertRam(STATE, new Uint8Array([0, 0, 2]));
      this.assertRam(PAGE, new Uint8Array([0]));
      this.briefHoldF(600);
      assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));

      // Step backward through every enabled stock page down to FUNCTION-1.
      for (let i = pages.length - 1; i >= 0; i--) {
        this.briefHoldF(600);
        this.assertInFlist();
        this.assertRam(STATE, new Uint8Array([0, 0, 2]));
        this.assertRam(PAGE, new Uint8Array([pages[i]]));
        assert.deepEqual(this.panelRam(GRID + 1), new Uint8Array([pages[i]]), `bits=${bits}`);
      }

      // Stock 1.0 s [F] long-hold still closes F-LIST cleanly.
      this.longHold("F");
      this.assertOnOperatingScreen();
    }
    this.assertWdtHealthy();
  }

  test_audio_cue_at_500ms_and_bind_chords_preserved(): void {
    this.cat("FA014200000;MD02;");
    this.tap("F");
    this.assertInFlist();
    this.assertRam(PAGE, new Uint8Array([0]));

    // Hold [F] past ~500 ms and verify the cue beep fires before release.
    this.sim.keyDown("F");
    this.watchRx(320); // let press-down click finish
    this.waitUntil(() => this.sim.status().sidetoneHz === 880, {
      timeoutMs: 350,
      pollMs: 2,
      description: "0.5 s brief-hold audio cue inside F-LIST",
    });
    this.sim.keyUp("F");
    this.watchRx(260);
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));

    // Inside MODS: [F]+A binds PROFL (code 0xa3) to Shift favorite A and closes MODS cleanly.
    this.chord("F", "A");
    this.assertOnOperatingScreen();
    assert.equal(this.fram(0x5801, 1)[0], 0xa3, "F+A on MODS should bind PROFL");

    // Reopen F-LIST (opens on CW SETTING = page 2, matching closing from MODS)
    // and verify [F]+B bind chord still works even when [F] is held > 500 ms.
    this.tap("F");
    this.assertRam(PAGE, new Uint8Array([2]));
    const pageBeforeChord = this.ram(PAGE)[0];
    this.chord("F", "B", { preMs: 560 });
    this.assertOnOperatingScreen();
    assert.equal(this.ram(PAGE)[0], pageBeforeChord, "F+B bind chord must not fire page step");

    // Reopen F-LIST and verify F+MULTI bind chord cleanly binds and closes.
    this.tap("F");
    this.assertInFlist();
    const smBefore = this.fram(0x5806, 1)[0];
    this.chord("F", "MULTI", { preMs: 120 });
    this.assertOnOperatingScreen();
    assert.notEqual(this.fram(0x5806, 1)[0], smBefore, "F+MULTI on stock F-LIST should bind");

    // Verify 1.0 s long-hold [F] closes F-LIST cleanly from MODS too.
    this.tap("F"); // opens CW SETTING (page 2)
    this.tap("F"); // wraps forward to MODS
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.longHold("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}

export class BriefFHoldTwoPageMods extends RadioTestCase {
  static override readonly patches = [
    ...BASE,
    "menu-bus",
    "display-bus",
    "tx-bus",
    "swr-meter",
    "quick-tune",
    "profiles",
    "dynamic-power",
    "cw-decode",
    "mode-select",
    "wspr-beacon",
    "sotamat",
  ] as const;

  protected briefHoldF(holdMs = 600): void {
    this.sim.keyDown("F");
    this.advance(holdMs);
    this.sim.keyUp("F");
    this.advance(260);
  }

  test_reverse_wrap_through_two_page_mods(): void {
    this.tap("F");
    this.assertRam(PAGE, new Uint8Array([0]));
    // FUNCTION-1 -> MODS 2/2 -> MODS 1/2 -> CW SETTING (page 2)
    this.briefHoldF(600);
    this.assertRam(STATE, new Uint8Array([1, 6, 7]));
    assert.deepEqual(this.panelRam(GRID + 3, 8), asciiBytes("MODS 2/2"));
    this.briefHoldF(600);
    this.assertRam(STATE, new Uint8Array([1, 0, 7]));
    assert.deepEqual(this.panelRam(GRID + 3, 8), asciiBytes("MODS 1/2"));
    this.briefHoldF(600);
    this.assertRam(STATE, new Uint8Array([0, 0, 7]));
    this.assertRam(PAGE, new Uint8Array([2]));
    this.longHold("F");
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}
