/** Use only RadioSim inputs. PLOT must never request TX or set frequency. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const TOKEN = 0xff9054;
const DATA = 0xff909c;
const GRID = 0xff2a19;
const BASE = [
  "key-bus",
  "lifecycle-bus",
  "function-pages",
  "scratch-bus",
  "swr-meter",
  "swr-replay",
  "swr-plot",
] as const;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function u16Be(value: number): Uint8Array {
  return new Uint8Array([(value >>> 8) & 0xff, value & 0xff]);
}

function u32Be(value: number): Uint8Array {
  return new Uint8Array([
    (value >>> 24) & 0xff,
    (value >>> 16) & 0xff,
    (value >>> 8) & 0xff,
    value & 0xff,
  ]);
}

class PlotStack extends RadioTestCase {
  static override patches: readonly string[] = BASE;

  protected prepare(): void {
    const cls = this.constructor as typeof PlotStack;
    const tag = `swr-plot-prepared:${cls.patches.join(",")}:${cls.upstreamPatches.join(",")}`;
    const snap = this.session.cachedSnapshot(tag, () => {
      // Synthetic group 1..3 calibration, not a suggested radio setting.
      const fram = Uint8Array.from(this.sim.framBytes());
      fram[0xe3] = 128;
      this.sim.loadFram(fram);
      this.powerCycle();
      this.assertRam(0xff8c7b, new Uint8Array([0x80]));
      this.cat("FA014200000;MD02;");
      this.openPlot();
      this.assertRam(DATA + 44, u16Be(14100));
      this.assertRam(DATA, new Uint8Array(41));
      this.tap("MULTI");
      this.assertOnOperatingScreen();
      return this.sim.snapshot();
    });
    this.sim.restore(snap);
    this.session.armWdt(this.sim);
  }

  protected openPlot(): void {
    this.highlightMod("PLOT ");
    this.tap("MULTI");
    this.advance(200);
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("PLT1"));
    assert.equal(this.sim.mainIoShadow(0xfffba4) & 4, 0);
    assert.equal(this.dsp().txActive, false);
  }

  protected reading(frequency: number, forward: number, reflected: number): void {
    const freqStr = String(frequency).padStart(9, "0");
    this.cat(`FA${freqStr};`);
    this.setMeters({ fwdPower: forward, revPower: reflected });
    this.ptt(true, { settleMs: 250 });
    this.assertRam(0xff23a6, u32Be(frequency));
    this.ptt(false, { settleMs: 350 });
    assert.equal(this.cat("FA;"), `FA${freqStr};`);
    this.assertWdtHealthy();
  }
}

export class ManualPlot extends PlotStack {
  test_collect_and_inspect(): void {
    this.prepare();
    this.reading(14_200_000, 100, 20);
    this.reading(14_210_000, 100, 10);
    const expected = new Uint8Array(41);
    expected[20] = 15;
    expected[21] = 0;
    expected[22] = 13;
    this.assertRam(DATA, expected);
    this.openPlot();
    assert.deepEqual(this.panelRam(GRID + 63, 2), u16Be(14100));
    const expectedGrid = new Uint8Array(44);
    expectedGrid.set(expected, 0);
    expectedGrid.set([41, 22, 4], 41);
    assert.deepEqual(this.panelRam(GRID + 65, 44), expectedGrid);
    const before = this.lcd();
    const settings = this.sim.framBytes();
    const writes = this.sim.status().framWriteCount;
    this.turnMulti(-1);
    this.advance(250);
    assert.notDeepEqual(this.lcd(), before);
    this.assertRam(DATA + 42, new Uint8Array([21]));
    assert.equal(this.cat("FA;"), "FA014210000;");
    assert.deepEqual(this.sim.framBytes(), settings);
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.equal(this.sim.mainIoShadow(0xfffba4) & 4, 0);
    this.longHold("MULTI");
    this.assertRam(TOKEN, new Uint8Array(4));
    this.assertRam(DATA, new Uint8Array(52));
    this.assertOnOperatingScreen();

    // Verify Menu 16-15 = ATAS reports ATAS (path 3) in PLOT header.
    this.cat("EX16152;", { waitMs: 150 });
    this.openPlot();
    assert.equal(this.panelRam(GRID + 65 + 43, 1)[0], 3);
    const atasLcd = this.lcd();
    assert.equal(atasLcd[117], 0);
    assert.equal(atasLcd[135], 126); // A in ATAS
    this.longHold("MULTI");
    this.assertOnOperatingScreen();
  }

  test_off_grid_and_invalid_pairs(): void {
    this.prepare();
    this.reading(14_200_000, 100, 20);
    this.reading(14_200_010, 100, 1);
    this.reading(14_305_000, 100, 1);
    this.assertRam(DATA + 20, new Uint8Array([15]));
    const invalidPairs: readonly (readonly [number, number])[] = [
      [9, 8],
      [100, 0],
      [255, 10],
      [100, 255],
      [100, 99],
    ];
    for (const [fwd, rev] of invalidPairs) {
      this.reading(14_200_000, fwd, rev);
      this.assertRam(DATA, new Uint8Array(41));
    }
    this.powerCycle();
    this.assertRam(TOKEN, new Uint8Array(4));
  }

  testDocScreenshot(): void {
    this.prepare();
    const samples: readonly (readonly [number, number])[] = [
      [14_120_000, 32],
      [14_140_000, 24],
      [14_160_000, 16],
      [14_180_000, 10],
      [14_200_000, 8],
      [14_220_000, 12],
      [14_240_000, 19],
      [14_260_000, 27],
      [14_280_000, 35],
    ];
    for (const [freq, rev] of samples) {
      this.reading(freq, 100, rev);
    }
    this.openPlot();
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("PLT1"));
    this.captureScreenshot("swr-plot");
  }

  test_no_background_recording_or_erased_calibration(): void {
    this.reading(14_200_000, 100, 20);
    this.assertRam(TOKEN, new Uint8Array(4));
    this.openPlot();
    this.tap("MULTI");
    this.assertRam(0xff8c7b, new Uint8Array([0xff]));
    this.reading(14_200_000, 100, 20);
    this.assertRam(DATA, new Uint8Array(41));
  }
}

export class QuickTunePlot extends PlotStack {
  static override readonly patches: readonly string[] = [
    ...BASE,
    "tx-bus",
    "display-bus",
    "quick-tune",
    "dual-tx-meter",
    "profiles",
    "menu-bus",
    "atas-tune",
  ];

  test_independent_quick_tune_and_review(): void {
    this.prepare();
    this.setMeters({ fwdPower: 100, revPower: 20 });
    this.startQuickTune();
    this.assertRam(DATA + 20, new Uint8Array([15]));
    this.tap("CLAR", { settleMs: 500 });
    this.assertRam(0xff9034, new Uint8Array([0]));
    this.openPlot();
    assert.deepEqual(this.panelRam(GRID + 65 + 20, 1), new Uint8Array([15]));
    this.assertRam(0xff9034, new Uint8Array([0]));
    this.assertWdtHealthy();
  }
}
