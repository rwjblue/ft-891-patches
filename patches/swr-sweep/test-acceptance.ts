/** Exercise the selectable SWR Sweep patch stack on stock MAIN and PANEL. */

import assert from "node:assert/strict";
import {
  RadioTestCase,
  UPSTREAM_RECOMMENDED,
  type FramSetupSpec,
} from "../../tools/acceptance.ts";

const BASE = [
  "key-bus",
  "lifecycle-bus",
  "function-pages",
  "tx-bus",
  "scratch-bus",
  "swr-meter",
  "swr-replay",
  "swr-sweep",
] as const;

const TOKEN = 0xff90fc;
const PHASE = 0xff9092;
const TRACE = 0xff909c;
const SB_TOKEN = 0xff9094;
const SB_TTL = 0xff9098;
const SB_PHASE = 0xff909a;
const TX = 0xff23a6;
const SEQ = 0xff23fc;
const BUS = 0xff9034;
const GRID = 0xff2a19;

const REST = 0x0a;
const NEXT = 0x0b;
const RESULT = 0x08;
const BLANK = 0x0c;
const STEP_SETTLE = 0x0d;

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

function readU16Be(bytes: Uint8Array): number {
  return ((bytes[0] << 8) | bytes[1]) >>> 0;
}

function readU32Be(bytes: Uint8Array): number {
  return (((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) >>> 0);
}

function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function bytesIncludes(haystack: Uint8Array, needle: Uint8Array): boolean {
  if (needle.length === 0) return true;
  outer: for (let i = 0; i <= haystack.length - needle.length; i++) {
    for (let j = 0; j < needle.length; j++) {
      if (haystack[i + j] !== needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

function rstripAscii(bytes: Uint8Array): Uint8Array {
  let end = bytes.length;
  while (end > 0) {
    const b = bytes[end - 1];
    if (b === 0x20 || b === 0x09 || b === 0x0a || b === 0x0b || b === 0x0c || b === 0x0d) {
      end--;
    } else {
      break;
    }
  }
  return bytes.subarray(0, end);
}

function popcount8(b: number): number {
  let x = b & 0xff;
  let c = 0;
  while (x !== 0) {
    x &= x - 1;
    c++;
  }
  return c;
}

function rangeStep(start: number, stopExclusive: number, step: number): number[] {
  const out: number[] = [];
  for (let v = start; v < stopExclusive; v += step) {
    out.push(v);
  }
  return out;
}

interface OperatingSnapshot {
  readonly vfoRecords: Uint8Array;
  readonly bothVfos: Uint8Array;
  readonly offsetAndFreq: Uint8Array;
  readonly split: Uint8Array;
  readonly meterSel: Uint8Array;
  readonly powerSettings: Uint8Array;
  readonly rxMode: number;
  readonly widthCode: readonly number[];
  readonly rxIfShift: number;
  readonly txIfShift: number;
  readonly fc50CmdCount: number;
}

class ScanStack extends RadioTestCase {
  static override patches: readonly string[] = BASE;
  static scale = 128;

  protected phaseByte(): number {
    return this.ram(PHASE, 1)[0];
  }

  protected assertReleased(): void {
    this.assertRam(TOKEN, new Uint8Array(4));
    this.assertRam(PHASE, new Uint8Array(2));
    this.assertRam(0xff901f, new Uint8Array(1));
    this.assertRam(0xff905d, new Uint8Array(1));
  }

  protected assertCenteredNotice(reason: string): void {
    assert.deepEqual(this.panelRam(GRID, 2), new Uint8Array([0x01, 0x0a]));
    assert.deepEqual(rstripAscii(this.panelRam(GRID + 3, 16)), asciiBytes(reason));
    assert.deepEqual(this.panelRam(GRID + 19, 6), new Uint8Array(6));
    assert.deepEqual(
      this.panelRam(GRID + 25, 6),
      new Uint8Array([0x84, ...Buffer.from("BACK ", "ascii")]),
    );
    assert.deepEqual(this.panelRam(GRID + 31, 6), new Uint8Array(6));
  }

  static override stackFramSetup(this: typeof ScanStack): FramSetupSpec {
    const scale = this.scale;
    return {
      tag: `swr-sweep-all-bands-${scale}`,
      transform(fram: Uint8Array): void {
        // Distinct synthetic 5/10/20/50/100 W curves, not hardware settings.
        const row = new Uint8Array([
          0xc0, 0xc0, 0xc0, 0x90, 0x90, 0x90, 0x60, 0x60, 0x60, 0x40, 0x40, 0x40, 0x20, 0x20, 0x20,
        ]);
        for (let band = 0; band < 10; band++) {
          fram.set(row, 0x3c + 15 * band);
        }
        for (const offset of [0xdf, 0xe3, 0xe7] as const) {
          fram[offset] = scale;
        }
      },
    };
  }

  protected setupVfo(setup: string): void {
    // A CAT command sent while boot is settling can be lost. Send mode (MD)
    // before frequency (FA) so stock CW pitch offset does not shift FA away
    // from the requested exact frequency, then verify both before opening MODS.
    const cmds = setup
      .split(";")
      .filter(c => c.length > 0)
      .map(c => `${c};`);
    const ordered = [
      ...cmds.filter(c => c.startsWith("MD")),
      ...cmds.filter(c => !c.startsWith("MD")),
    ];
    const faCmd = cmds.find(c => c.startsWith("FA")) ?? null;
    const mdCmd = cmds.find(c => c.startsWith("MD")) ?? null;
    for (let attempt = 0; attempt < 5; attempt++) {
      for (const cmd of ordered) {
        this.cat(cmd, { waitMs: 150 });
      }
      const okFa = faCmd === null || this.cat("FA;") === faCmd;
      const okMd = mdCmd === null || this.cat("MD0;") === mdCmd;
      if (okFa && okMd) return;
    }
    assert.fail(`Could not establish ${setup}`);
  }

  protected selectSweep(setup = "FA014200000;MD02;"): void {
    this.setupVfo(setup);
    this.highlightMod("SWEEP");
    this.assertRam(BUS, new Uint8Array(1));
  }

  protected start(options: { repeat?: boolean } = {}): void {
    const repeat = options.repeat ?? false;
    this.press("MULTI", { settleMs: repeat ? 1250 : 110 });
    this.assertRam(PHASE, new Uint8Array([1]));
    this.assertRam(BUS, new Uint8Array(1));
    this.release("MULTI", { settleMs: 1 });
  }

  protected gate(): boolean {
    return Boolean(this.sim.mainIoShadow(0xfffba4) & 4);
  }

  protected relay(): boolean {
    return Boolean(this.sim.mainIoShadow(0xfffba4) & 2);
  }

  protected hz(): number {
    return readU32Be(this.ram(TX, 4));
  }

  protected stopped(expectedHz = 14_200_000): void {
    this.advance(450);
    this.assertReleased();
    this.assertRam(TRACE, new Uint8Array(64));
    this.assertRam(BUS, new Uint8Array(1));
    this.assertRam(SEQ, new Uint8Array(1));
    assert.equal(this.gate(), false);
    assert.equal(this.relay(), false);
    assert.equal(this.ram(0xff2019, 1)[0] & 0x40, 0);
    this.assertRam(0xff23fe, new Uint8Array(1));
    assert.equal(this.hz(), expectedHz);
    this.assertWdtHealthy();
  }

  protected enterRest(): void {
    this.selectSweep();
    this.start({ repeat: true });
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.waitUntil(() => this.phaseByte() === REST, { pollMs: 5, timeoutMs: 10_000 });
    assert.equal(this.hz(), 14_200_000);
    assert.equal(this.gate(), false);
    this.assertRam(TRACE + 41, new Uint8Array([0x29]));
  }

  protected snapshotRam(...writes: ReadonlyArray<readonly [number, Uint8Array]>): void {
    // Modify a private in-memory RadioSim snapshot, never the stock image.
    for (const [addr, value] of writes) {
      this.pokeMainRam(addr, value);
    }
  }

  protected operatingState(): OperatingSnapshot {
    const status = this.sim.status();
    const dsp = this.dsp();
    assert.equal(Boolean(status.txLed || dsp.txActive || status.atasMotorDir), false);
    return {
      vfoRecords: this.ram(0xff20ca, 180), // active mode and VFO settings
      bothVfos: this.ram(0xff2372, 8), // both VFOs
      offsetAndFreq: this.ram(0xff20b8, 6), // offset and active frequency
      split: this.ram(0xff8cd3, 1), // split
      meterSel: this.ram(0xff8d1f, 1), // meter selection
      powerSettings: this.ram(0xff8dcc, 6), // power settings
      rxMode: dsp.rxMode,
      // Command 0x51 caches the last TX, not the current RX mode.
      // Check the next ordinary PTT separately after dismissal.
      widthCode: dsp.widthCode,
      rxIfShift: dsp.rxIfShift,
      txIfShift: dsp.txIfShift,
      fc50CmdCount: status.fc50CmdCount,
    };
  }

  protected sweep(
    center: number,
    mode: number,
    options: { step?: number; bottom?: number | null; cursor?: number } = {},
  ): void {
    const step = options.step ?? 5;
    const cursor = options.cursor ?? 20;
    const centerStr = String(center).padStart(9, "0");
    this.selectSweep(`FA${centerStr};MD0${mode};PC050;`);
    const original = this.operatingState();
    this.start();
    const writes = this.sim.status().framWriteCount;
    const before = this.sim.framBytes();
    const bottom =
      options.bottom !== undefined && options.bottom !== null
        ? options.bottom
        : Math.trunc((center + 500) / 1000) - 20 * step;
    const expectedMeta = new Uint8Array(4);
    expectedMeta[0] = step;
    expectedMeta[1] = cursor;
    expectedMeta.set(u16Be(bottom), 2);
    this.assertRam(TRACE + 42, expectedMeta);

    const points: number[] = [];
    const durations: number[] = [];
    let last = this.hz();
    let on: number | null = null;
    let wasRelay = false;
    let relayRises = 0;
    let relayFalls = 0;

    for (let ms = 0; ms < 12_000; ms += 5) {
      this.advance(5);
      const hz = this.hz();
      const gate = this.gate();
      const relay = this.relay();
      if (relay && !wasRelay) {
        relayRises += 1;
      } else if (!relay && wasRelay) {
        relayFalls += 1;
      }
      wasRelay = relay;
      if (hz !== last) {
        assert.equal(on, null);
        assert.equal(gate, false);
        if (points.length === 0 || points.length === 41) {
          assert.equal(relay, false);
          this.assertRam(SEQ, new Uint8Array(1));
          this.assertRam(BUS, new Uint8Array(1));
        } else {
          assert.equal(relay, true);
          this.assertRam(SEQ, new Uint8Array([3]));
          this.assertRam(BUS, new Uint8Array([7]));
        }
        last = hz;
      }
      if (gate) {
        assert.equal(relay, true);
        this.assertRam(BUS, new Uint8Array([7]));
        if (on === null) {
          on = ms;
          points.push(hz);
          // Two explicit gaps and a dip, supplied only after key-up.
          const i = points.length - 1;
          this.setMeters({
            fwdPower: i === 5 ? 0 : 100,
            revPower: i === 30 ? 0 : 8 + Math.abs(i - 17),
            settleMs: 0,
          });
        }
        if (ms - on >= 55) {
          this.assertRam(0xff2401, new Uint8Array([0x20]));
          this.assertRam(0xff2403, new Uint8Array([0x20]));
        }
      } else if (on !== null) {
        durations.push(ms - on);
        on = null;
      }
      if (this.phaseByte() === RESULT) break;
    }

    assert.deepEqual(
      points,
      Array.from({ length: 41 }, (_, i) => (bottom + step * i) * 1000),
    );
    assert.equal(durations.length, 41);
    assert.equal(relayRises, 1);
    assert.equal(relayFalls, 1);
    assert.equal(this.relay(), false);
    assert.equal(this.ram(0xff2019, 1)[0] & 0x40, 0);
    this.assertRam(0xff23fe, new Uint8Array(1));
    assert.ok(
      durations.every(t => t >= 65 && t <= 105),
      `durations=${JSON.stringify(durations)}`,
    );
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    assert.equal(this.hz(), center);
    this.advance(350);
    assert.deepEqual(this.operatingState(), original);
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.deepEqual(this.sim.framBytes(), before);

    const tag =
      step === 5
        ? new Uint8Array([...Buffer.from("SPLT1", "ascii"), 0])
        : new Uint8Array([...Buffer.from("SPLT2", "ascii"), step]);
    assert.deepEqual(this.panelRam(GRID + 2, 6), tag);
    assert.equal(readU16Be(this.panelRam(GRID + 63, 2)), bottom);
    const trace = this.panelRam(GRID + 65, 44);
    assert.deepEqual(trace.subarray(41), new Uint8Array([41, cursor, 4]));
    const gaps: number[] = [];
    for (let i = 0; i < 41; i++) {
      if (trace[i] === 0) gaps.push(i);
    }
    assert.deepEqual(gaps, [5, 30]);
    assert.equal(trace[17], 11);
    assert.ok(trace[0] > trace[17], `trace[0]=${trace[0]} <= trace[17]=${trace[17]}`);
    assert.ok(trace[40] > trace[17], `trace[40]=${trace[40]} <= trace[17]=${trace[17]}`);

    const prior = this.lcd();
    const direction = cursor === 40 ? -1 : 1;
    this.turnMulti(direction);
    this.advance(250);
    assert.deepEqual(this.panelRam(GRID + 65 + 42, 1), new Uint8Array([cursor + direction]));
    assert.notDeepEqual(prior, this.lcd());
    this.tap("F");
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.assertReleased();
    assert.equal(this.gate(), false);
    this.tap("F");
    this.ptt(true, { settleMs: 230 });
    assert.equal(this.dsp().txActive, true);
    assert.equal(this.dsp().txMode, original.rxMode);
    assert.equal(this.hz(), center);
    this.ptt(false);
    this.assertWdtHealthy();
  }
}

export class FrontPanelScan extends ScanStack {
  protected checkPass(center: number, options: { dirty?: boolean } = {}): void {
    const dirty = options.dirty ?? false;
    this.highlightMod("SWEEP");
    assert.equal(this.hz(), center);
    const original = this.operatingState();
    let writes = this.sim.status().framWriteCount;
    if (dirty) {
      assert.equal(this.ram(0xff200d, 1)[0] & 0xc0, 0x40);
    }
    this.start();
    if (dirty) {
      // Plain VFO: the stock save writes the band pair and a 90-byte record.
      assert.equal(this.sim.status().framWriteCount - writes, 92);
      assert.deepEqual(this.sim.framBytes().subarray(0x9f6, 0x9fa), u32Be(center));
    }
    const saved = this.sim.framBytes();
    writes = this.sim.status().framWriteCount;
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    const points: number[] = [];
    let keyedMs = 0;
    const checked: number[] = [];
    for (let i = 0; i < 1200; i++) {
      this.advance(10);
      if (this.gate()) {
        this.assertRam(BUS, new Uint8Array([0x07]));
        if (keyedMs === 0) {
          points.push(this.hz());
        }
        keyedMs += 10;
        if (keyedMs === 60) {
          const txName = this.dsp().txModeName;
          assert.ok(txName === "CW-U" || txName === "CW-L", `txModeName=${txName}`);
          this.assertRam(0xff2401, new Uint8Array([0x20]));
          this.assertRam(0xff2403, new Uint8Array([0x20]));
          checked.push(this.hz());
        }
      } else {
        keyedMs = 0;
      }
      if (this.phaseByte() === RESULT) break;
    }
    const low = Math.trunc((center + 500) / 1000) * 1000 - 100_000;
    assert.deepEqual(points, rangeStep(low, low + 200_001, 5000));
    assert.deepEqual(checked, points);
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    this.advance(350);
    assert.equal(this.hz(), center);
    assert.deepEqual(this.operatingState(), original);
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.deepEqual(this.sim.framBytes(), saved);
    this.assertWdtHealthy();
  }

  test_tuned_lsb(): void {
    this.setupVfo("FA007158990;MD01;");
    this.turnVfo(1);
    this.checkPass(7_159_000, { dirty: true });
  }

  test_panel_cw_to_lsb(): void {
    this.cat("MD03;", { waitMs: 350 });
    this.cat("FA007158300;", { waitMs: 350 });
    assert.equal(this.ram(0xff200d, 1)[0] & 0xc0, 0);
    this.longHold("BAND", { holdMs: 1200, settleMs: 350 });
    for (let i = 0; i < 16; i++) {
      this.sim.turnMainDial(-5, { stepMs: 0 });
      this.advance(35); // scroll the stock MODE picker, not the VFO
    }
    this.advance(3200);
    this.assertRam(0xff20ca, new Uint8Array([0x00]));
    this.checkPass(7_159_000, { dirty: true });
  }

  test_tuned_cw(): void {
    this.cat("MD03;", { waitMs: 350 });
    this.cat("FA007158995;", { waitMs: 350 });
    this.turnVfo(1);
    this.assertRam(0xff20ca, new Uint8Array([0x02]));
    this.checkPass(7_159_000, { dirty: true });
  }

  test_reboot_mid_pass_keeps_dial_frequency(): void {
    this.setupVfo("FA007158990;MD01;");
    this.turnVfo(1);
    this.highlightMod("SWEEP");
    this.start({ repeat: true });
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.waitUntil(() => this.gate(), { pollMs: 5 });
    assert.equal(this.hz(), 7_059_000);
    this.powerCycle();
    this.assertReleased();
    assert.equal(this.gate(), false);
    assert.equal(this.hz(), 7_159_000);
  }

  test_active_b(): void {
    this.cat("FA007155000;FB007159000;", { waitMs: 500 });
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x153] |= 0x80; // stock RX selector, not the split bit
    this.sim.loadFram(fram);
    this.powerCycle();
    assert.equal(this.ram(0xff8cd3, 1)[0] & 0x90, 0x80);
    assert.equal(this.hz(), 7_159_000);
    this.turnVfo(1);
    assert.equal(this.ram(0xff200d, 1)[0] & 0x30, 0x10);
    this.checkPass(7_159_010);
    assert.deepEqual(this.sim.framBytes().subarray(0x17ac, 0x17b0), u32Be(7_159_010));
  }

  test_switching_receiver_does_not_park_a_scan_point(): void {
    this.selectSweep();
    const records = this.ram(0xff20ca, 180);
    this.start();
    this.waitUntil(() => this.gate(), { pollMs: 5 });
    assert.notEqual(this.hz(), 14_200_000);
    this.snapshotRam([0xff8cd3, new Uint8Array([0x80])]);
    this.advance(500);
    this.assertReleased();
    assert.equal(this.gate(), false);
    this.assertRam(0xff20ca, records);
  }

  test_pending_full_and_frequency_saved_only_at_home(): void {
    this.selectSweep();
    this.snapshotRam([0xff200d, new Uint8Array([0xd0])]); // A full + frequency, B frequency
    this.start();
    assert.equal(this.ram(0xff200d, 1)[0] & 0xf0, 0x10);
    this.waitUntil(() => this.gate(), { pollMs: 5 });
    this.tap("F");
    this.stopped();
    assert.equal(this.ram(0xff200d, 1)[0] & 0xf0, 0x10);
  }

  test_dual_full_record_save_flushes_both_vfos_and_sweeps(): void {
    // Issue #291: stock MAIN sets 0xff200d bit 7 (VFO-A) or bit 5 (VFO-B)
    // without flushing on common front-panel operations and clears BOTH bits
    // on a full flush. Verify SWEEP flushes both records safely (no lost
    // saves, no SWEEP BUSY latch) for both active VFO-A and active VFO-B.
    this.setupVfo("FA014200000;MD02;");
    this.cat("FB007150000;", { waitMs: 300 });
    // Modify both RAM VFO records without flushing, then mark 0xf0 dirty.
    this.snapshotRam(
      [0xff20ca + 74, u32Be(14_215_000)],
      [0xff23a2, u32Be(14_215_000)],
      [0xff23a6, u32Be(14_215_000)],
      [0xff2124 + 74, u32Be(7_165_000)],
      [0xff200d, new Uint8Array([0xf0])],
    );
    this.highlightMod("SWEEP");
    this.start();
    // Both full saves cleared, active A freq bit cleared, inactive B freq bit preserved.
    assert.equal(this.ram(0xff200d, 1)[0] & 0xf0, 0x10);
    assert.equal(this.ram(0xff2012, 1)[0] & 0x08, 0x00);
    // Confirm both modified VFO records were persisted to FRAM!
    const framAfter = this.sim.framBytes();
    assert.equal(bytesIncludes(framAfter, u32Be(14_215_000)), true);
    assert.equal(bytesIncludes(framAfter, u32Be(7_165_000)), true);
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.waitUntil(() => this.phaseByte() === RESULT, { pollMs: 10, timeoutMs: 12_000 });
    assert.equal(this.hz(), 14_215_000);
    this.assertRam(SB_PHASE, new Uint8Array([0x01]));
    this.tap("F");
    this.stopped(14_215_000);

    // Now repeat with VFO-B active (split bit 7 = 1) and 0xf0 dirty.
    this.cat("FA014200000;FB007159000;", { waitMs: 500 });
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x153] |= 0x80;
    this.sim.loadFram(fram);
    this.powerCycle();
    assert.equal(this.ram(0xff8cd3, 1)[0] & 0x90, 0x80);
    this.snapshotRam(
      [0xff20ca + 74, u32Be(14_225_000)],
      [0xff2124 + 74, u32Be(7_175_000)],
      [0xff23a2, u32Be(7_175_000)],
      [0xff23a6, u32Be(7_175_000)],
      [0xff200d, new Uint8Array([0xf0])],
    );
    this.highlightMod("SWEEP");
    this.start();
    assert.equal(this.ram(0xff200d, 1)[0] & 0xf0, 0x40);
    assert.equal(this.ram(0xff2012, 1)[0] & 0x08, 0x08);
    const framAfterB = this.sim.framBytes();
    assert.equal(bytesIncludes(framAfterB, u32Be(14_225_000)), true);
    assert.equal(bytesIncludes(framAfterB, u32Be(7_175_000)), true);
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.waitUntil(() => this.phaseByte() === RESULT, { pollMs: 10, timeoutMs: 12_000 });
    assert.equal(this.hz(), 7_175_000);
    this.assertRam(SB_PHASE, new Uint8Array([0x01]));
    this.tap("F");
    this.stopped(7_175_000);
  }

  test_new_dial_save_before_release_cancels(): void {
    this.selectSweep();
    this.press("MULTI", { settleMs: 110 });
    this.snapshotRam([0xff200d, new Uint8Array([0x40])]);
    this.release("MULTI", { settleMs: 1 });
    this.stopped();
    assert.equal(this.ram(0xff200d, 1)[0] & 0x40, 0x40);
  }

  test_simplex_modes(): void {
    const boot = this.sim.snapshot();
    const cases: readonly (readonly [string, number])[] = [
      ["7", 3],
      ["5", 4],
      ["4", 5],
      ["6", 6],
      ["9", 7],
      ["8", 8],
      ["C", 9],
    ];
    for (const [md, mode] of cases) {
      this.sim.restore(boot);
      this.cat(`MD0${md};`, { waitMs: 350 });
      this.cat("FA014200370;", { waitMs: 350 });
      this.assertRam(0xff20ca, new Uint8Array([mode]));
      this.checkPass(14_200_370);
    }
  }
}

export class AdaptiveScan extends ScanStack {
  test_regional_40m_limit(): void {
    // Simulate a stock profile ending at 7.2 MHz. The old 200 kHz
    // plan would start and then fail partway through this pass.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[7] = 2;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.assertRam(0xff200b, new Uint8Array([0x02]));
    this.sweep(7_150_000, 1, { step: 2 });
  }

  test_repeat_narrow_grid(): void {
    this.selectSweep("FA010105370;MD03;");
    this.start({ repeat: true });
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.waitUntil(() => this.phaseByte() === REST, { pollMs: 5, timeoutMs: 10_000 });
    assert.equal(this.hz(), 10_105_370);
    this.advance(350);
    assert.deepEqual(
      this.panelRam(GRID + 2, 6),
      new Uint8Array([...Buffer.from("VPLT2", "ascii"), 0x01]),
    );
    this.waitUntil(() => this.gate(), { pollMs: 5 });
    assert.equal(this.hz(), 10_101_000);
    this.advance(500);
    assert.deepEqual(
      this.panelRam(GRID + 2, 6),
      new Uint8Array([...Buffer.from("UPLT2", "ascii"), 0x01]),
    );
    this.tap("MULTI");
    this.advance(350);
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    assert.equal(this.hz(), 10_105_370);
    assert.deepEqual(
      this.panelRam(GRID + 2, 6),
      new Uint8Array([...Buffer.from("WPLT2", "ascii"), 0x01]),
    );
    assert.deepEqual(this.panelRam(GRID + 65 + 42, 1), new Uint8Array([0x04]));
    assert.equal(this.gate(), false);
  }

  test_160m(): void {
    this.sweep(1_900_000, 1, { step: 4 });
  }

  test_80m(): void {
    this.sweep(3_570_000, 1, { step: 3 });
  }

  test_40m_lower_edge(): void {
    this.sweep(7_000_000, 1, { step: 1, bottom: 7001, cursor: 0 });
  }

  test_30m_upper_edge(): void {
    this.sweep(10_149_900, 2, { step: 1, bottom: 10109, cursor: 40 });
  }

  test_20m_cw(): void {
    this.sweep(14_050_000, 3, { step: 2 });
  }

  test_20m_phone(): void {
    this.sweep(14_300_000, 2, { step: 2 });
  }

  test_17m(): void {
    this.sweep(18_118_000, 2, { step: 2 });
  }

  test_15m(): void {
    this.sweep(21_200_000, 2);
  }

  test_12m(): void {
    this.sweep(24_940_000, 2, { step: 2 });
  }

  test_10m(): void {
    this.sweep(28_400_000, 2);
  }

  test_6m(): void {
    this.sweep(50_125_000, 2);
  }
}

export class AutomaticScan extends ScanStack {
  test_20m_scan(): void {
    this.sweep(14_200_370, 2);
  }

  testDocScreenshot(): void {
    this.selectSweep("FA014200000;MD02;PC050;");
    this.start();
    let idx = 0;
    let wasGate = false;
    for (let ms = 0; ms < 12_000; ms += 5) {
      this.advance(5);
      const gate = this.gate();
      if (gate && !wasGate) {
        // Resonant dipole curve on the 1-3 SWR scale (edges ~2.5-2.7:1, unique 1.1:1 minimum at idx=17).
        const d = idx - 17;
        const slope = d < 0 ? 0.115 : 0.068;
        const rev = d === 0 ? 6 : Math.min(46, Math.round(10 + d * d * slope));
        this.setMeters({ fwdPower: 100, revPower: rev, settleMs: 0 });
        idx += 1;
      }
      wasGate = gate;
      if (this.phaseByte() === RESULT) break;
    }
    assert.equal(idx, 41);
    this.advance(350);
    // Move review cursor onto the right slope so LOW (14.185) and CUR (14.255) are distinct.
    this.turnMulti(11, { stepMs: 25, settleMs: 250 });
    assert.deepEqual(
      this.panelRam(GRID + 2, 6),
      new Uint8Array([...Buffer.from("SPLT1", "ascii"), 0]),
    );
    this.captureScreenshot("swr-sweep");
  }

  test_tuner_header_and_marker_clarity(): void {
    // Issue #375: verify honest tuner path header (ATAS, OFF, EXT no-FC50 -> ?,
    // FC-50 BYP/IN) and bottom-row legend-to-marker glyphs (▲LOW vs [▼CUR])
    // across distinct CUR/LOW, coincident CUR == LOW, and CUR over a gap.
    const runQuickPass = (options: { withGapAt20?: boolean } = {}): Uint8Array => {
      const withGapAt20 = options.withGapAt20 ?? false;
      this.highlightMod("SWEEP");
      this.start();
      let idx = 0;
      let wasGate = false;
      for (let ms = 0; ms < 12_000; ms += 5) {
        this.advance(5);
        const gate = this.gate();
        if (gate && !wasGate) {
          const rev = withGapAt20 && idx === 20 ? 0 : idx === 17 ? 8 : 20;
          this.setMeters({ fwdPower: 100, revPower: rev, settleMs: 0 });
          idx += 1;
        }
        wasGate = gate;
        if (this.phaseByte() === RESULT) break;
      }
      assert.equal(idx, 41);
      this.advance(350);
      // Wait for PANEL's framebuffer flush to settle so we never sample mid-scan.
      let prev = Uint8Array.from(this.lcd());
      for (let i = 0; i < 10; i++) {
        this.advance(20);
        const cur = Uint8Array.from(this.lcd());
        if (Buffer.compare(prev, cur) === 0) return cur;
        prev = cur;
      }
      return prev;
    };

    // 1. 16-15 = ATAS (EX16152;): path == 3, header shows ATAS at 135..157 (no TNR ?).
    this.setupVfo("FA014200000;MD02;PC050;");
    this.cat("EX16152;", { waitMs: 150 });
    let lcd = runQuickPass({ withGapAt20: true });
    assert.equal(this.panelRam(GRID + 65 + 43, 1)[0], 3);
    assert.equal(lcd[117], 0); // no TNR prefix when ATAS
    assert.equal(lcd[135], 126); // A in ATAS
    assert.equal(lcd[141], 1); // T in ATAS
    assert.equal(lcd[153], 70); // S in ATAS

    // Bottom legend glyphs: ▲ next to LOW (cols 0..4), inverted ▼ in [▼CUR] (cols 79..103).
    assert.equal(lcd[5 * 160 + 0], 16);
    assert.equal(lcd[5 * 160 + 2], 28);
    assert.equal(lcd[5 * 160 + 6], 127); // L in LOW
    assert.equal(lcd[5 * 160 + 79], 255); // left inverted edge of [▼CUR]
    assert.equal(lcd[5 * 160 + 82], 227); // inverted ▼ tip inside [▼CUR]
    assert.equal(lcd[5 * 160 + 86], 193); // inverted C in [▼CUR]
    // CUR starts at index 20 (gap): dashed line + top ▼ at x=84, --- readout at col 159, no 3x3 dot.
    assert.equal(lcd[160 + 84], 46); // top CUR ▼ + dotted line
    assert.equal(lcd[4 * 160 + 73], 113); // curve at y=32 (bit 0) + bottom LOW ▲ (bits 4..6) at x=73
    assert.equal(lcd[5 * 160 + 159], 8); // final stroke of ---

    // Step CUR from 20 -> 17 (coincident CUR == LOW): both top ▼ and bottom ▲ at x=73, plus 3x3 dot.
    for (let i = 0; i < 3; i++) {
      this.turnMulti(-1);
    }
    this.advance(300);
    assert.equal(this.panelRam(GRID + 65 + 42, 1)[0], 17);
    lcd = this.lcd();
    assert.equal(lcd[160 + 73], 46); // top CUR ▼ at x=73
    assert.equal(lcd[4 * 160 + 73], 115); // 3x3 dot (y=32..33, bits 0..1) + bottom LOW ▲ (bits 4..6)
    assert.equal(lcd[5 * 160 + 2], 28); // ▲LOW intact
    assert.equal(lcd[5 * 160 + 82], 227); // [▼CUR] intact

    // Step CUR to 18 (distinct CUR != LOW): top ▼ at x=77, bottom ▲ still at x=73 without dot.
    this.turnMulti(1);
    this.advance(300);
    assert.equal(this.panelRam(GRID + 65 + 42, 1)[0], 18);
    lcd = this.lcd();
    assert.equal(lcd[160 + 77], 46); // top CUR ▼ at x=77
    assert.equal(lcd[4 * 160 + 73], 113); // curve at y=32 + bottom LOW ▲ at x=73 (no dot)

    this.tap("F");
    this.longHold("F");

    // 2. 16-15 = OFF (EX16150;): path == 4, header shows TNR OFF.
    this.cat("EX16150;", { waitMs: 150 });
    lcd = runQuickPass();
    assert.equal(this.panelRam(GRID + 65 + 43, 1)[0], 4);
    assert.equal(lcd[117], 1); // T in TNR
    assert.equal(lcd[141], 62); // O in OFF
    this.tap("F");
    this.longHold("F");

    // 3. 16-15 = EXTERNAL without FC-50 (EX16151;): path == 0, header shows TNR ?.
    this.cat("EX16151;", { waitMs: 150 });
    lcd = runQuickPass();
    assert.equal(this.panelRam(GRID + 65 + 43, 1)[0], 0);
    assert.equal(lcd[117], 1); // T in TNR
    assert.equal(lcd[141], 2); // ?
    this.tap("F");
    this.longHold("F");

    // 4. 16-15 = EXTERNAL with detected FC-50: AC000 -> TNR BYP (1), AC001 -> TNR IN (2).
    this.setFc50({ attached: true });
    this.powerCycle();
    this.advance(400);
    this.setupVfo("FA014200000;MD02;PC050;");
    this.cat("AC000;", { waitMs: 250 });
    lcd = runQuickPass();
    assert.equal(this.panelRam(GRID + 65 + 43, 1)[0], 1);
    assert.equal(lcd[117], 1); // T in TNR
    assert.equal(lcd[141], 127); // B in BYP
    this.tap("F");
    this.longHold("F");

    this.cat("AC001;", { waitMs: 250 });
    lcd = runQuickPass();
    assert.equal(this.panelRam(GRID + 65 + 43, 1)[0], 2);
    assert.equal(lcd[117], 1); // T in TNR
    assert.equal(lcd[142], 65); // I in IN
    this.tap("F");
    this.stopped();
  }

  test_repeat_renews_after_complete_passes_beyond_old_lease(): void {
    this.selectSweep();
    this.start({ repeat: true });
    const start = this.sim.status();
    const fram = this.sim.framBytes();
    const home = 14_200_000;
    const points: number[] = [];
    const rests: number[] = [];
    const handoffs: number[] = [];
    let wasOn = false;
    let priorPhase: number | null = null;
    let token = this.ram(TOKEN, 4);
    let seenRefresh = false;
    const passes = 8;
    const revByLap = [20, 10, 15] as const;

    for (let ms = 10; ms <= 110_000; ms += 10) {
      this.advance(10);
      const gate = this.gate();
      const phase = this.phaseByte();
      assert.ok(
        phase !== 0 && phase !== RESULT,
        `unexpected phase=${phase} at ms=${ms}, points=${points.length}`,
      );
      if (gate && !wasOn) {
        const lap = Math.trunc(points.length / 41);
        const slot = points.length % 41;
        points.push(this.hz());
        this.setMeters({
          fwdPower: 100,
          revPower: lap === 1 && slot === 0 ? 0 : revByLap[lap % 3],
          settleMs: 0,
        });
      }
      wasOn = gate;
      if (phase === REST || phase === NEXT) {
        assert.equal(this.hz(), home);
        assert.equal(gate, false);
        assert.equal(this.relay(), false);
        this.assertRam(SEQ, new Uint8Array([0]));
        this.assertRam(BUS, new Uint8Array([0]));
      }
      if (phase === REST && priorPhase !== REST) {
        rests.push(ms);
        assert.equal(points.length, 41 * rests.length);
      }
      const currentToken = this.ram(TOKEN, 4);
      if (!bytesEqual(currentToken, token)) {
        assert.equal(phase, NEXT);
        assert.equal(readU32Be(currentToken), readU32Be(token) + 256);
        assert.equal(points.length, 41 * rests.length);
        assert.ok(ms - rests[rests.length - 1] >= 1500);
        assert.ok(readU16Be(this.ram(SB_TTL, 2)) >= 3999);
        this.assertRam(SB_TOKEN, currentToken);
        handoffs.push(ms);
        token = currentToken;
      }
      if (
        points.length >= 44 &&
        points.length <= 48 &&
        this.panelRam(GRID + 2, 1)[0] === 0x55 /* 'U' */ &&
        this.panelRam(GRID + 65 + 42, 1)[0] >= 2
      ) {
        const record = this.panelRam(GRID + 65, 44);
        assert.equal(record[0], 0); // gap replaces the old reading
        assert.equal(record[1], 12);
        assert.equal(record[40], 0); // no stale tail at the new cursor
        assert.ok(record[42] >= 2 && record[42] < 8, `record[42]=${record[42]}`);
        seenRefresh = true;
      }
      if (rests.length === passes) break;
      priorPhase = phase;
    }

    assert.equal(seenRefresh, true);
    assert.equal(rests.length, passes);
    assert.equal(handoffs.length, passes - 1);
    assert.ok(handoffs[handoffs.length - 1] > 40_000);
    const singlePass = rangeStep(home - 100_000, home + 100_001, 5000);
    const expectedPoints: number[] = [];
    for (let i = 0; i < passes; i++) expectedPoints.push(...singlePass);
    assert.deepEqual(points, expectedPoints);

    this.tap("MULTI");
    this.advance(2000); // no automatic restart after a pause during RX rest
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    assert.deepEqual(this.panelRam(GRID + 2, 5), asciiBytes("SPLT1"));
    assert.deepEqual(this.panelRam(GRID + 65, 41), new Uint8Array(41).fill(12));
    assert.equal(this.hz(), home);
    this.assertRam(TOKEN, new Uint8Array(4));
    this.assertRam(TRACE, new Uint8Array(64));
    this.assertRam(SB_PHASE, new Uint8Array([0x01])); // free, no display timeout
    assert.equal(this.gate(), false);
    this.tap("F");
    this.stopped();
    assert.equal(this.sim.status().framWriteCount, start.framWriteCount);
    assert.deepEqual(this.sim.framBytes(), fram);
  }

  test_rx_rest_and_next_pass_faults_do_not_restart(): void {
    this.enterRest();
    const faults: readonly (readonly [number, Uint8Array])[] = [
      [0xff9091, new Uint8Array([0x07])], // global cancel, including at the handoff
      [SB_TTL, new Uint8Array([0x00, 0x01])], // expiry on the next tick wins over renewal
      [TRACE + 58, new Uint8Array([0x00, 0x00])], // overdue budget cannot wrap around
      [TRACE + 58, new Uint8Array([0x00, 0x01])], // no advancement on the deadline tick
      [TRACE + 41, new Uint8Array([0x28])], // not a completed 41-point pass
      [TRACE + 41, new Uint8Array([0xff])], // invalid point counter
      [PHASE + 1, new Uint8Array([0x00])], // invalid countdown cannot wrap around
      [0xff202f, new Uint8Array([0x00])], // loss of PANEL ready
      [0xff2031, new Uint8Array([0x40])], // stock popup wins
      [0xff2011, new Uint8Array([0x80])], // stock TX/display indication is not RX
    ];
    for (const phase of [REST, NEXT] as const) {
      this.waitUntil(
        () => this.phaseByte() === phase && this.ram(PHASE + 1, 1)[0] === 0x01,
        { pollMs: 1 },
      );
      const saved = this.sim.snapshot();
      const token = this.ram(SB_TOKEN, 4);
      for (const [addr, value] of faults) {
        this.sim.restore(saved);
        this.snapshotRam([addr, value]);
        for (let i = 0; i < 15; i++) {
          this.advance(10);
          assert.equal(this.ram(BUS, 1)[0] & 1, 0, `phase=${phase} addr=0x${addr.toString(16)}`);
          assert.equal(this.gate(), false, `phase=${phase} addr=0x${addr.toString(16)}`);
        }
        if (addr === 0xff2011) {
          // The synthetic stuck TX indication does not clear on
          // its own. The consumer must wait rather than assume RX.
          this.assertRam(PHASE, new Uint8Array([0x09]));
          this.assertRam(TOKEN, token);
          this.snapshotRam([addr, new Uint8Array([0])]);
        }
        this.stopped();
        this.advance(1600);
        this.assertReleased();
        this.assertRam(SB_TOKEN, token);
      }
      this.sim.restore(saved);
    }
  }

  test_rest_ack_stall_does_not_extend_the_deadline(): void {
    this.enterRest();
    const token = this.ram(TOKEN, 4);
    // Keep the stock PANEL TX-busy state stuck without a transmitter.
    // At ticks=1, the next acknowledged pulse would otherwise renew.
    this.snapshotRam(
      [0xff202f, new Uint8Array([0xc0])],
      [PHASE + 1, new Uint8Array([0x01])],
      [TRACE + 58, new Uint8Array([0x00, 0x05])],
    );
    this.advance(25);
    this.assertRam(PHASE, new Uint8Array([REST, 0x01]));
    assert.ok(readU16Be(this.ram(TRACE + 58, 2)) < 5);
    for (let i = 0; i < 12; i++) {
      this.advance(10);
      assert.equal(this.gate(), false);
      this.assertRam(BUS, new Uint8Array([0]));
    }
    this.stopped();
    this.assertRam(SB_TOKEN, token);
  }

  test_lease_generation_carry_and_exhaustion(): void {
    this.enterRest();
    const saved = this.sim.snapshot();
    const cases: readonly (readonly [number, number])[] = [
      [0x00ffff05, 0x01000005], // carry across two generation bytes
      [0xfffffe05, 0xffffff05], // last valid generation
      [0xffffff05, 0], // no wrap or retry
    ];
    for (const [generation, expected] of cases) {
      this.sim.restore(saved);
      const token = u32Be(generation);
      this.snapshotRam(
        [TOKEN, token],
        [SB_TOKEN, token],
        [PHASE + 1, new Uint8Array([0x01])],
      );
      if (expected !== 0) {
        this.waitUntil(() => this.phaseByte() === NEXT, { pollMs: 1 });
        this.assertRam(TOKEN, u32Be(expected));
        this.assertRam(TRACE + 41, new Uint8Array([0x29]));
        assert.equal(this.gate(), false);
        assert.equal(this.hz(), 14_200_000);
        this.waitUntil(() => this.gate(), { pollMs: 2 });
        assert.equal(this.hz(), 14_100_000);
        this.tap("F");
      }
      this.stopped();
      this.assertRam(SB_TOKEN, u32Be(expected !== 0 ? expected : generation));
      this.assertRam(SB_PHASE, new Uint8Array([0x01]));
    }
  }

  test_rest_preserves_external_vfo_changes_and_stock_ptt(): void {
    this.enterRest();
    this.cat("FA014225000;");
    this.advance(1800);
    this.assertReleased();
    assert.equal(this.hz(), 14_225_000);
    assert.equal(this.gate(), false);
    this.enterRest();
    const token = this.ram(SB_TOKEN, 4);
    this.ptt(true, { settleMs: 220 });
    assert.equal(this.gate(), true);
    assert.equal(this.hz(), 14_200_000);
    this.assertRam(BUS, new Uint8Array([0]));
    this.ptt(false);
    this.advance(1800);
    this.stopped();
    this.assertRam(SB_TOKEN, token);
  }

  test_pause_inspect_restart_and_exit(): void {
    this.selectSweep();
    this.start({ repeat: true });
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 1200 });
    assert.deepEqual(this.panelRam(GRID + 2, 5), asciiBytes("UPLT1"));
    this.tap("MULTI");
    this.advance(350);
    assert.equal(this.hz(), 14_200_000);
    this.assertRam(PHASE, new Uint8Array([0x08]));
    this.assertRam(TOKEN, new Uint8Array(4));
    this.assertRam(BUS, new Uint8Array(1));
    assert.equal(this.gate(), false);
    const frozen = this.panelRam(GRID + 65, 44);
    assert.equal(frozen[0], 15);
    assert.equal(frozen[40], 0);
    this.turnMulti(-1);
    this.advance(300);
    assert.deepEqual(this.panelRam(GRID + 65 + 42, 1), new Uint8Array([0x13]));
    this.start();
    this.advance(500);
    assert.deepEqual(this.panelRam(GRID + 2, 5), asciiBytes("TPLT1"));
    this.tap("MULTI");
    this.advance(350);
    this.assertRam(PHASE, new Uint8Array([0x08]));
    this.start({ repeat: true });
    this.advance(500);
    assert.deepEqual(this.panelRam(GRID + 2, 5), asciiBytes("UPLT1"));
    this.tap("F");
    this.stopped();
  }

  test_ptt_during_pause_discards_partial_result(): void {
    this.selectSweep();
    this.start();
    this.waitUntil(() => this.gate(), { pollMs: 2 });
    this.press("MULTI", { settleMs: 0 });
    this.waitUntil(() => this.phaseByte() === 0x09, { pollMs: 1 });
    this.ptt(true, { settleMs: 150 });
    this.release("MULTI");
    this.assertRam(PHASE, new Uint8Array([0x09]));
    this.ptt(false);
    this.stopped();
  }

  test_overlong_hold_cancelled(): void {
    this.selectSweep();
    this.longHold("MULTI", { holdMs: 2450 });
    this.stopped();
  }

  test_cancel_does_not_advance(): void {
    this.selectSweep();
    this.start();
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    for (const phase of [2, 3, 4, 12, 13] as const) {
      this.waitUntil(() => this.phaseByte() === phase, { pollMs: 2, timeoutMs: 300 });
      const saved = this.sim.snapshot();
      const expectedHz = this.hz();
      for (const action of ["CLAR", "MULTI", "F", "turn", "mic", "data"] as const) {
        this.sim.restore(saved);
        if (action === "data" || action === "mic") {
          const data = action === "data";
          this.ptt(true, { data, settleMs: 350 });
          assert.equal(this.ram(BUS, 1)[0] & 1, 0, `phase=${phase} action=${action}`);
          assert.equal(this.hz(), expectedHz, `phase=${phase} action=${action}`);
          this.ptt(false, { data });
        } else if (action === "turn") {
          this.turnMulti(1);
        } else {
          this.tap(action);
        }
        if (action === "MULTI") {
          this.advance(250);
          this.assertRam(PHASE, new Uint8Array([0x08]));
          this.tap("F");
        }
        this.stopped();
      }
      this.sim.restore(saved);
    }
    // Also verify end-of-pass DRAIN (5) and QUIET (6) cancellation paths.
    for (const phase of [5, 6] as const) {
      this.waitUntil(() => this.phaseByte() === phase, { pollMs: 2, timeoutMs: 8_000 });
      const saved = this.sim.snapshot();
      const expectedHz = this.hz();
      for (const action of ["F", "MULTI", "mic"] as const) {
        this.sim.restore(saved);
        if (action === "mic") {
          this.ptt(true, { data: false, settleMs: 350 });
          assert.equal(this.ram(BUS, 1)[0] & 1, 0, `phase=${phase} action=${action}`);
          assert.equal(this.hz(), expectedHz, `phase=${phase} action=${action}`);
          this.ptt(false, { data: false });
        } else {
          this.tap(action);
        }
        if (action === "MULTI") {
          this.advance(250);
          this.assertRam(PHASE, new Uint8Array([0x08]));
          this.tap("F");
        }
        this.stopped();
      }
      this.sim.restore(saved);
    }
  }

  test_relay_held_1ms_invariants_timeouts_and_segment_boundary(): void {
    // 1. Fine-grained 1 ms trace of a complete 41-point pass:
    //    - io_phdr bit 1 (TX/RX relay) cycles 0->1->0 exactly ONCE.
    //    - io_phdr bit 2 (RF carrier gate) drops to 0 before EVERY frequency step
    //      and stays 0 on every sample where tx_hz updates.
    this.selectSweep("FA014200000;MD02;");
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.start();
    let relayRises = 0;
    let relayFalls = 0;
    let gateRises = 0;
    let gateFalls = 0;
    let wasRelay = false;
    let wasGate = false;
    let lastHz = this.hz();
    const stepHzs: number[] = [];
    for (let i = 0; i < 9_000; i++) {
      this.advance(1);
      const relay = this.relay();
      const gate = this.gate();
      const hz = this.hz();
      if (relay && !wasRelay) relayRises += 1;
      else if (!relay && wasRelay) relayFalls += 1;
      if (gate && !wasGate) {
        assert.equal(relay, true);
        gateRises += 1;
      } else if (!gate && wasGate) {
        gateFalls += 1;
      }
      if (hz !== lastHz) {
        assert.equal(gate, false, `RF gate high during freq step ${lastHz}->${hz}`);
        stepHzs.push(hz);
        lastHz = hz;
      }
      wasRelay = relay;
      wasGate = gate;
      if (this.phaseByte() === RESULT) break;
    }
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    assert.equal(relayRises, 1);
    assert.equal(relayFalls, 1);
    assert.equal(gateRises, 41);
    assert.equal(gateFalls, 41);
    assert.deepEqual(stepHzs, [...rangeStep(14_100_000, 14_300_001, 5_000), 14_200_000]);
    this.tap("F");
    this.stopped();
    this.longHold("F"); // exit MODS back to operating screen

    // 2. TX Bus per-point burst timeout during SAMPLE and pass timeout during BLANK.
    this.selectSweep("FA014200000;MD02;");
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.start();
    this.waitUntil(() => this.phaseByte() === 0x04, { pollMs: 2 });
    this.snapshotRam([0xff957b, new Uint8Array([0x01])]); // txb_burst_ticks -> imminent expiry
    this.stopped();
    this.assertCenteredNotice("SWEEP ABORTED");
    this.tap("MULTI");
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));

    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.start();
    this.waitUntil(() => this.phaseByte() === BLANK, { pollMs: 1, timeoutMs: 500 });
    this.snapshotRam([0xff9032, new Uint8Array([0x00, 0x01])]); // txb_ticks -> imminent pass expiry
    this.stopped();
    this.assertCenteredNotice("SWEEP ABORTED");
    this.tap("MULTI");
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));

    // 3. Simulated RF segment boundary during STEP_SETTLE forces full RX teardown
    //    (DRAIN -> QUIET) and re-keys cleanly without hot-switching.
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.start();
    this.waitUntil(() => this.phaseByte() === STEP_SETTLE, { pollMs: 1, timeoutMs: 500 });
    // Perturb snapshot byte scratch[46] (saved lpf_band) so STEP_SETTLE sees a segment mismatch.
    const origLpf = this.ram(TRACE + 46, 1)[0];
    this.snapshotRam([TRACE + 46, new Uint8Array([origLpf ^ 1])]);
    let sawDrain = false;
    let sawRx = false;
    let sawRekey = false;
    for (let i = 0; i < 400; i++) {
      this.advance(5);
      if (this.phaseByte() === 0x05) sawDrain = true;
      if (sawDrain && !this.relay() && !this.gate()) sawRx = true;
      if (sawRx && this.relay() && this.gate() && this.hz() === 14_105_000) {
        sawRekey = true;
        break;
      }
    }
    assert.equal(sawDrain, true);
    assert.equal(sawRx, true);
    assert.equal(sawRekey, true);
    this.tap("F");
    this.stopped();
  }

  test_faults_with_carrier(): void {
    this.selectSweep();
    this.start();
    this.waitUntil(() => this.phaseByte() === 0x04, { pollMs: 2 });
    const saved = this.sim.snapshot();
    const silentFaults: readonly (readonly [number, Uint8Array])[] = [
      [0xff9091, new Uint8Array([0x07])], // lifecycle cancellation
      [SB_TTL, new Uint8Array([0x00, 0x01])], // lease expiry
      [0xff202f, new Uint8Array([0x00])], // lost PANEL ready
    ];
    for (const [addr, value] of silentFaults) {
      this.sim.restore(saved);
      this.snapshotRam([addr, value]);
      this.stopped();
      this.assertRam(0xff9050, new Uint8Array([0]));
    }
    // Pass deadline expiry surfaces SWEEP ABORTED notice after clean RX restore.
    this.sim.restore(saved);
    this.snapshotRam([TRACE + 58, new Uint8Array([0x00, 0x01])]);
    this.stopped();
    this.assertCenteredNotice("SWEEP ABORTED");
    // Hardware PLL unlock alarm (swr_display_flags bit 6, held across stock
    // state-6's 4-ms swr_alarm_clear_flags until the 10-ms lifecycle tick
    // observes it) drops TX, recovers home VFO, and shows PLL UNLOCKED.
    this.sim.restore(saved);
    for (let i = 0; i < 20; i++) {
      const swrFlagsNow = this.ram(0xff2013, 1)[0];
      this.snapshotRam(
        [0xff2013, new Uint8Array([swrFlagsNow | 0x40])],
        [0xff23ce, new Uint8Array([0xfa])],
      );
      this.advance(1);
      if (this.phaseByte() === 0x09) break;
    }
    this.stopped();
    this.assertCenteredNotice("PLL UNLOCKED");
    // Full-scale reflected detector clip (255) surfaces DETECTOR CLIP.
    this.sim.restore(saved);
    this.setMeters({ fwdPower: 100, revPower: 255, settleMs: 0 });
    this.stopped();
    this.assertCenteredNotice("DETECTOR CLIP");
  }

  test_refuse_erased_scale(): void {
    this.coldBootErasedFram();
    this.selectSweep();
    this.longHold("MULTI");
    this.stopped();
    assert.deepEqual(rstripAscii(this.panelRam(GRID + 3, 16)), asciiBytes("CHECK SWR CAL"));
  }

  test_no_restart_after_reset(): void {
    this.selectSweep();
    this.start();
    this.waitUntil(() => this.gate(), { pollMs: 5 });
    this.powerCycle();
    this.stopped();
    this.enterRest();
    this.waitUntil(() => this.phaseByte() === NEXT, { pollMs: 1, timeoutMs: 4000 });
    this.powerCycle();
    this.advance(1700);
    this.stopped();
  }

  protected denied(setup: string, reason: string): void {
    this.selectSweep(setup);
    this.tap("MULTI");
    this.advance(350);
    this.assertReleased();
    this.assertRam(BUS, new Uint8Array(1));
    assert.equal(this.gate(), false);
    this.assertCenteredNotice(reason);
    this.tap("MULTI"); // BACK, never a fresh request
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.assertReleased();
  }

  test_refuse_60m_even_with_wide_tx_table(): void {
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[7] = 0x40;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.assertRam(0xff200b, new Uint8Array([0x40]));
    this.denied("FA005358500;MD03;", "NO SWEEP RANGE");
  }

  test_refuse_outside_band(): void {
    this.denied("FA014350000;MD02;", "NO SWEEP RANGE");
  }

  test_refuse_split(): void {
    this.denied("FA014200000;MD02;ST1;", "USE SIMPLEX VFO");
  }

  test_consecutive_sweeps_across_exit_restart_pause_and_abort(): void {
    // Back-to-back passes must release scratch cleanly and never latch SWEEP BUSY.
    this.selectSweep("FA014200000;MD02;");
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });

    // Pass 1: normal completion -> review -> exit via F -> re-run from MODS.
    this.start();
    this.waitUntil(() => this.phaseByte() === RESULT, { pollMs: 10, timeoutMs: 12_000 });
    this.assertRam(SB_PHASE, new Uint8Array([0x01]));
    this.assertRam(TOKEN, new Uint8Array(4));
    const gen1 = readU32Be(this.ram(SB_TOKEN, 4));
    assert.equal(gen1 & 0xff, 5);
    this.tap("F");
    this.advance(200);
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));

    // Pass 2: normal completion -> restart directly via MULTI from frozen review.
    this.start();
    this.waitUntil(() => this.phaseByte() === RESULT, { pollMs: 10, timeoutMs: 12_000 });
    this.assertRam(SB_PHASE, new Uint8Array([0x01]));
    const gen2 = readU32Be(this.ram(SB_TOKEN, 4));
    assert.equal(gen2, gen1 + 256);

    // Pass 3: direct MULTI restart -> pause mid-pass -> exit via F.
    this.start();
    this.advance(600);
    this.tap("MULTI");
    this.advance(350);
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    this.assertRam(SB_PHASE, new Uint8Array([0x01]));
    const gen3 = readU32Be(this.ram(SB_TOKEN, 4));
    assert.equal(gen3, gen2 + 256);
    this.tap("F");
    this.advance(200);

    // Pass 4: reflected detector clip fault -> DETECTOR CLIP notice -> dismiss -> Pass 5 succeeds.
    this.setMeters({ fwdPower: 100, revPower: 255, settleMs: 0 });
    this.start();
    this.stopped();
    this.assertCenteredNotice("DETECTOR CLIP");
    this.assertRam(SB_PHASE, new Uint8Array([0x01]));
    const gen4 = readU32Be(this.ram(SB_TOKEN, 4));
    assert.equal(gen4, gen3 + 256);
    this.tap("MULTI");
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.start();
    this.waitUntil(() => this.phaseByte() === RESULT, { pollMs: 10, timeoutMs: 12_000 });
    this.assertRam(SB_PHASE, new Uint8Array([0x01]));
    assert.equal(readU32Be(this.ram(SB_TOKEN, 4)), gen4 + 256);
    this.tap("F");
    this.stopped();
  }

  test_adc_jitter_no_spurious_gaps_and_instability_still_gaps(): void {
    // Reproduce real-hardware 5 W +/-1 LSB ADC jitter toggling adjacent
    // tenths on 10 m (2.1 <-> 2.2) and 30 m (1.2 <-> 1.3), plus true
    // instability, reflected==0, weak forward, and floor rounding checks.
    this.selectSweep("FA028070000;MD03;");
    const original = this.operatingState();
    const writes = this.sim.status().framWriteCount;
    const before = this.sim.framBytes();
    this.start();
    let point = -1;
    let wasOn = false;
    let tickInPoint = 0;
    for (let i = 0; i < 2600; i++) {
      this.advance(5);
      const gate = this.gate();
      if (gate) {
        if (!wasOn) {
          point += 1;
          tickInPoint = 0;
        }
        let fwd: number;
        let rev: number;
        if (point < 20) {
          // 5 W 10 m +/-1 LSB jitter: F=25/24, R=9 -> floor 21 <-> 22
          fwd = Math.trunc(tickInPoint / 2) % 2 === 0 ? 25 : 24;
          rev = 9;
        } else if (point < 35) {
          // 5 W 30 m +/-1 LSB jitter: F=31/30, R=4 -> floor 12 <-> 13
          fwd = Math.trunc(tickInPoint / 2) % 2 === 0 ? 30 : 31;
          rev = 4;
        } else if (point === 35) {
          // Wild instability (1.2 <-> 2.5): must still record GAP.
          fwd = 100;
          rev = Math.trunc(tickInPoint / 2) % 2 === 0 ? 10 : 43;
        } else if (point === 36) {
          // Reflected == 0 with healthy forward: must stay GAP.
          fwd = 100;
          rev = 0;
        } else if (point === 37) {
          // Weak forward (< 10): must stay GAP.
          fwd = 9;
          rev = 2;
        } else {
          // Steady F=100, R=8 (1.1739): floor 11, not ceiling 12.
          fwd = 100;
          rev = 8;
        }
        this.setMeters({ fwdPower: fwd, revPower: rev, settleMs: 0 });
        tickInPoint += 1;
      }
      wasOn = gate;
      if (this.phaseByte() === RESULT) break;
    }
    assert.equal(point, 40);
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    this.advance(350);
    assert.equal(this.hz(), 28_070_000);
    assert.deepEqual(this.operatingState(), original);
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.deepEqual(this.sim.framBytes(), before);
    const trace = this.panelRam(GRID + 65, 41);
    // Zero spurious GAPs across all 35 jittered bins.
    for (let i = 0; i < 20; i++) {
      assert.ok(trace[i] === 21 || trace[i] === 22, `bin ${i}: ${trace[i]}`);
    }
    for (let i = 20; i < 35; i++) {
      assert.ok(trace[i] === 12 || trace[i] === 13, `bin ${i}: ${trace[i]}`);
    }
    // Only truly unstable / rev==0 / weak-forward bins drop to GAP.
    const gaps: number[] = [];
    for (let i = 0; i < trace.length; i++) {
      if (trace[i] === 0) gaps.push(i);
    }
    assert.deepEqual(gaps, [35, 36, 37]);
    assert.deepEqual(Array.from(trace.subarray(38, 41)), [11, 11, 11]);
    this.tap("F");
    this.stopped(28_070_000);
  }

  test_high_swr_and_overrange_plot_without_aborting(): void {
    // Issue #345: narrow-Q mobile antenna (e.g. ATAS-120A on 40 m) has high SWR
    // (>= 3.0:1, >= 5.0:1 setting stock swr_display_flags bits 3..4, and > 9.9:1
    // overrange) on the off-resonance edges and a dip near center. SWEEP must
    // complete and plot every point (clamping > 9.9:1 to 9.9) instead of aborting.
    this.selectSweep("FA007150000;MD01;");
    const original = this.operatingState();
    const writes = this.sim.status().framWriteCount;
    const before = this.sim.framBytes();
    this.start();
    let point = -1;
    let wasOn = false;
    let sawStockHiSwrBit3 = false;
    let sawStockHiSwrBit4 = false;
    const revForPoint = (idx: number): number => {
      if (idx < 10) return 95; // > 9.9:1 (SWR_HIGH) -> clamps to 99
      if (idx < 15) return 72; // 6.14:1 -> 61 (triggers stock HI-SWR bits 3 & 4)
      if (idx < 17) return 56; // 3.54:1 -> 35
      if (idx === 17) return 49; // 2.92:1 (floor=29, ceiling=30) -> 29
      if (idx <= 22) return 10; // 1.22:1 -> 12 (resonance dip)
      if (idx === 23) return 49; // 2.92:1 -> 29
      if (idx < 26) return 60; // 4.00:1 -> 40
      if (idx < 31) return 72; // 6.14:1 -> 61
      return 100; // R >= F (SWR_HIGH) -> clamps to 99
    };
    const expected = Array.from({ length: 41 }, (_, idx) => {
      if (idx < 10 || idx >= 31) return 99;
      if (idx < 15 || idx >= 26) return 61;
      if (idx < 17) return 35;
      if (idx === 17 || idx === 23) return 29;
      if (idx <= 22) return 12;
      return 40;
    });
    for (let i = 0; i < 2600; i++) {
      this.advance(5);
      const swrFlags = this.ram(0xff2013, 1)[0];
      if ((swrFlags & 0x08) !== 0) sawStockHiSwrBit3 = true;
      if ((swrFlags & 0x10) !== 0) sawStockHiSwrBit4 = true;
      const gate = this.gate();
      if (gate && !wasOn) {
        point += 1;
        this.setMeters({ fwdPower: 100, revPower: revForPoint(point), settleMs: 0 });
      }
      wasOn = gate;
      if (this.phaseByte() === RESULT) break;
    }
    assert.equal(point, 40);
    assert.equal(sawStockHiSwrBit3, true, "expected stock swr_display_flags bit 3 during >=5.0:1 points");
    assert.equal(sawStockHiSwrBit4, true, "expected stock swr_display_flags bit 4 during >=5.0:1 points");
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    this.advance(350);
    assert.equal(this.hz(), 7_150_000);
    assert.deepEqual(this.operatingState(), original);
    assert.equal(this.sim.status().framWriteCount, writes);
    assert.deepEqual(this.sim.framBytes(), before);
    const trace = Array.from(this.panelRam(GRID + 65, 41));
    assert.deepEqual(trace, expected);
    this.tap("F");
    this.stopped(7_150_000);
  }
}

export class DetectorClip extends ScanStack {
  // #101: stock's corrected byte wraps at this synthetic scale when R = 255.
  static override scale = 129;

  protected assertClipAbortedWithNotice(options: { checkTailZero?: boolean } = {}): void {
    this.stopped();
    this.assertCenteredNotice("DETECTOR CLIP");
    if (options.checkTailZero ?? false) {
      const frozenTail: readonly (readonly [number, number])[] = [
        [0xff9040, 16],
        [0xff9064, 12],
      ];
      for (const [addr, size] of frozenTail) {
        this.assertRam(addr, new Uint8Array(size));
      }
    }
    this.tap("MULTI"); // BACK returns to MODS without starting TX
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.assertReleased();
  }

  test_reflected_254_clamps_to_99_while_255_aborts_with_notice(): void {
    // R = 254 is unclipped overrange (> 9.9:1): completes sweep plotting 9.9 (99).
    this.selectSweep();
    this.setMeters({ fwdPower: 100, revPower: 254, settleMs: 0 });
    this.start();
    this.waitUntil(() => this.phaseByte() === RESULT, { pollMs: 10, timeoutMs: 12_000 });
    this.advance(350);
    assert.deepEqual(this.panelRam(GRID + 65, 41), new Uint8Array(41).fill(99));
    this.tap("F");
    this.stopped();
    this.longHold("F");

    // R = 255 is full-scale reflected ADC saturation: aborts on point 0 with DETECTOR CLIP.
    this.selectSweep();
    this.setMeters({ fwdPower: 100, revPower: 255, settleMs: 0 });
    this.start();
    const points: number[] = [];
    let wasOn = false;
    for (let i = 0; i < 2200; i++) {
      this.advance(5);
      const gate = this.gate();
      if (gate && !wasOn) points.push(this.hz());
      wasOn = gate;
      const p = this.phaseByte();
      if (p === 0 || p === RESULT) break;
    }
    assert.deepEqual(points, [14_100_000]);
    this.assertClipAbortedWithNotice();
  }

  test_transient_clip_after_renewal_aborts_without_a_stale_low(): void {
    this.enterRest();
    this.waitUntil(() => this.phaseByte() === NEXT, { pollMs: 1, timeoutMs: 4000 });
    this.waitUntil(() => this.gate(), { pollMs: 1, timeoutMs: 500 });
    assert.equal(this.hz(), 14_100_000);
    this.waitUntil(() => !this.gate(), { pollMs: 1, timeoutMs: 200 });
    this.waitUntil(() => this.gate(), { pollMs: 1, timeoutMs: 500 });
    assert.equal(this.hz(), 14_105_000);
    // Clipping occurs before the late readings, after a valid point and
    // with an old curve still available. Returning to valid is not a retry.
    this.setMeters({ fwdPower: 100, revPower: 255, settleMs: 25 });
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    for (let i = 0; i < 170; i++) {
      this.advance(10);
      if (this.gate()) assert.equal(this.hz(), 14_105_000);
      assert.notEqual(this.phaseByte(), RESULT);
    }
    this.assertClipAbortedWithNotice({ checkTailZero: true });
    this.assertRam(SB_PHASE, new Uint8Array([0x01]));
  }
}

export class MixedScan extends ScanStack {
  static override readonly patches: readonly string[] = [
    ...BASE,
    "display-bus",
    "quick-tune",
    "profiles",
    "dual-tx-meter",
    "menu-bus",
    "atas-tune",
  ];

  test_40m_scan(): void {
    this.sweep(7_150_000, 1);
  }

  test_quick_tune_still_owns_its_request_after_repeat(): void {
    this.enterRest();
    this.waitUntil(() => this.phaseByte() === NEXT, { pollMs: 1, timeoutMs: 4000 });
    this.waitUntil(() => this.gate(), { pollMs: 2, timeoutMs: 500 });
    assert.equal(this.hz(), 14_100_000);
    this.tap("F");
    this.stopped();
    this.cat("FA014200000;MD02;");
    this.startQuickTune();
    this.assertRam(BUS, new Uint8Array([0x03]));
    assert.equal(this.gate(), true);
    this.tap("CLAR");
    this.stopped();
  }
}

export class StackedScan extends ScanStack {
  static override readonly upstreamPatches: readonly string[] = UPSTREAM_RECOMMENDED;
  static override readonly patches: readonly string[] = [
    ...MixedScan.patches,
    "menu-favorites",
    "shift-multi",
    "band-filters",
    "softkey-pages",
    "data-wide-default",
    "swr-plot",
  ];

  test_full_stack(): void {
    this.sweep(14_200_000, 2);
  }

  test_repeat_after_front_panel_tuning(): void {
    this.setupVfo("FA007158990;MD01;");
    this.turnVfo(1);
    assert.equal(this.hz(), 7_159_000);
    this.highlightMod("SWEEP");
    this.start({ repeat: true });
    const saved = this.sim.framBytes();
    const writes = this.sim.status().framWriteCount;
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    this.waitUntil(() => this.phaseByte() === REST, { pollMs: 10, timeoutMs: 12_000 });
    assert.equal(this.hz(), 7_159_000);
    this.waitUntil(() => this.gate(), { pollMs: 5 });
    assert.equal(this.hz(), 7_059_000);
    this.tap("MULTI");
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    assert.equal(this.hz(), 7_159_000);
    assert.deepEqual(this.sim.framBytes(), saved);
    assert.equal(this.sim.status().framWriteCount, writes);
  }

  test_busy_lease_preserved(): void {
    this.cat("FA014200000;MD02;");
    this.highlightMod("PLOT ");
    this.tap("MULTI");
    this.tap("MULTI");
    const token = this.ram(0xff9094, 4);
    assert.equal(token[3], 4);
    const payload = this.ram(TRACE, 52);
    this.selectSweep();
    this.longHold("MULTI");
    this.advance(350);
    this.assertReleased();
    this.assertRam(BUS, new Uint8Array(1));
    this.assertRam(0xff9094, token);
    this.assertRam(TRACE, payload);
    assert.equal(this.gate(), false);
    this.assertCenteredNotice("SWEEP BUSY");
    // Confirm the inverted [BACK] box renders in the horizontal center (x=57..101),
    // not in the leftmost 4-cell slot.
    const lcd = this.lcd();
    let centerBand = 0;
    for (let x = 57; x < 102; x++) centerBand += popcount8(lcd[2 * 160 + x]);
    let leftBand = 0;
    for (let x = 3; x < 48; x++) leftBand += popcount8(lcd[2 * 160 + x]);
    let rightBand = 0;
    for (let x = 111; x < 156; x++) rightBand += popcount8(lcd[2 * 160 + x]);
    assert.ok(centerBand > leftBand * 2, `centerBand=${centerBand} leftBand=${leftBand}`);
    assert.ok(centerBand > rightBand * 2, `centerBand=${centerBand} rightBand=${rightBand}`);
  }
}

export class SweepShortcut extends ScanStack {
  static override readonly patches: readonly string[] = [...BASE, "softkey-pages"];

  protected assign(): void {
    this.selectSweep();
    this.longHold("A");
    this.assertFram(0x5bb4, new Uint8Array([0x4d, 0x00, 0xa2, 0x5d]));
    this.longHold("F");
    this.assertSoftkey(0, "SWEEP", { board: "panel" });
  }

  test_one_pass_never_repeats_or_uses_grid_hold_mode(): void {
    this.assign();
    this.press("A", { settleMs: 160 });
    this.assertRam(PHASE, new Uint8Array([0x01])); // Request accepted before release.
    this.assertRam(BUS, new Uint8Array([0]));
    this.release("A", { settleMs: 0 });
    this.setMeters({ fwdPower: 100, revPower: 20, settleMs: 0 });
    const points: number[] = [];
    let keyed = false;
    for (let i = 0; i < 2400; i++) {
      this.advance(5);
      if (this.gate() && !keyed) {
        this.assertRam(BUS, new Uint8Array([0x07]));
        points.push(this.hz());
      }
      keyed = this.gate();
      const p = this.phaseByte();
      assert.ok(p !== REST && p !== NEXT, `unexpected phase=${p}`);
      if (p === RESULT) break;
    }
    assert.deepEqual(points, rangeStep(14_100_000, 14_300_001, 5000));
    this.advance(2000);
    this.assertRam(PHASE, new Uint8Array([RESULT]));
    assert.equal(this.hz(), 14_200_000);
    assert.equal(this.gate(), false);
    assert.deepEqual(this.panelRam(GRID + 2, 5), asciiBytes("SPLT1"));
    this.tap("F");
    this.assertReleased();
  }

  test_long_hold_chord_and_late_release_cancel_then_abort(): void {
    this.assign();
    const cases: readonly (readonly [number, boolean])[] = [
      [1400, false],
      [2600, false],
      [400, true],
    ];
    for (const [ms, chord] of cases) {
      this.sim.keyDown("A");
      for (let elapsed = 0; elapsed < ms + 600; elapsed++) {
        if (chord && elapsed === 150) this.sim.keyDown("F");
        if (chord && elapsed === 300) this.sim.keyUp("F");
        if (elapsed === ms) this.sim.keyUp("A");
        this.advance(1);
        this.assertRam(BUS, new Uint8Array([0]));
        this.assertRam(SEQ, new Uint8Array([0]));
        assert.equal(this.gate(), false);
        assert.equal(this.hz(), 14_200_000);
      }
      this.assertReleased();
    }
    this.tap("A", { settleMs: 1 });
    this.waitUntil(() => this.gate(), { pollMs: 2 });
    this.tap("A");
    this.stopped();
  }
}

export class StackedShortcut extends ScanStack {
  static override readonly patches: readonly string[] = StackedScan.patches;
  static override readonly upstreamPatches: readonly string[] = UPSTREAM_RECOMMENDED;

  test_shortcut_resolves_sweep_not_remembered_qtune_and_rechecks_lease(): void {
    this.selectSweep();
    this.longHold("C");
    this.longHold("F");
    this.assertSoftkey(2, "SWEEP", { board: "panel" });
    this.highlightMod("PLOT ");
    this.tap("MULTI");
    this.tap("MULTI");
    const token = this.ram(SB_TOKEN, 4);
    assert.equal(token[3], 4);
    this.tap("C");
    this.assertReleased();
    this.assertRam(SB_TOKEN, token);
    this.assertRam(BUS, new Uint8Array([0]));
    this.powerCycle();
    this.setupVfo("FA014200000;MD02;");
    this.assertRam(0xff9051, new Uint8Array([0])); // QTUNE
    this.assertSoftkey(2, "SWEEP", { board: "panel" });
    this.tap("C", { settleMs: 0 });
    this.waitUntil(() => this.gate(), { pollMs: 2 });
    this.assertRam(BUS, new Uint8Array([0x07]));
    this.assertRam(0xff9051, new Uint8Array([0x03])); // SWEEP
    this.advance(180);
    assert.deepEqual(this.panelRam(GRID + 2, 5), asciiBytes("TPLT1"));
    this.tap("F");
    this.stopped();
  }
}
