/** Real-firmware dual-MCU acceptance tests for patches/cat-atas-tune. */

import assert from "node:assert/strict";
import { spawn, type ChildProcess } from "node:child_process";
import { accessSync, constants as fsConstants, statSync } from "node:fs";
import { delimiter, join } from "node:path";
import type { Readable } from "node:stream";
import {
  RadioTestCase,
  SkipTestError,
  type RadioSimLike,
} from "../../tools/acceptance.ts";

const ATAS_FLAGS = 0xff2054; // bit 7 queued start, bit 5 busy
const ATAS_SEQ = 0xff8b7f;
const ATAS_DELAY = 0xff8b86;
const ATAS_TARGET_HZ = 0xff8b82;
const ATAS_PERSISTED = 0xff8cfd; // bit 6 tuned-valid
const ATAS_LAST_HZ = 0xff8cfe;
const ATAS_MOTOR_DAC = 0xff245f;
const TX_RX_SEQ = 0xff23fc;
const BEEP_SEQ = 0xff2464; // beep_seq_table_ptr, beep_next_tone_ptr
const BEEP_FLAGS = 0xff2043;
const AT_TARGET_IDX = 0xff9038; // atas-tune preset index
const FRAM_ATAS_FLAGS = 0x17d;
const FRAM_ATAS_FREQ = 0x17e;
const TUNE_LIMIT_MS = 90000;

// The same requests, in order, for every tuner selection.
const SEQUENCE: readonly string[] = [
  "AC;",
  "AC001;",
  "AC;",
  "AC021;",
  "AC;",
  "AC020;",
  "AC;",
  "AC023;",
  "AC;",
  "AC0234;",
  "AC012;",
  "AC;",
  "AC000;",
  "AC;",
];

// Stock MAIN 01-10 replies ("" = accepted without a reply). P1/P2 are ignored,
// so with a detected FC-50, AC021/AC020/AC012 act as on/off/tune.
const STOCK_REJECTS: readonly string[] = SEQUENCE.map(cmd => (cmd === "AC;" ? "AC000;" : "?;"));
const STOCK_REPLIES: Readonly<Record<string, readonly string[]>> = {
  off: STOCK_REJECTS,
  "external, no tuner": STOCK_REJECTS,
  "external, FC-50": [
    "AC000;",
    "",
    "AC001;",
    "",
    "AC001;",
    "",
    "AC000;",
    "?;",
    "AC000;",
    "?;",
    "",
    "AC002;",
    "",
    "AC000;",
  ],
  lamp: STOCK_REJECTS,
};

type AtasTraceState = readonly [number, number, number, number];
type AtasTraceStep = readonly [number, AtasTraceState];

function u32be(value: number): Uint8Array {
  return new Uint8Array([
    (value >>> 24) & 0xff,
    (value >>> 16) & 0xff,
    (value >>> 8) & 0xff,
    value & 0xff,
  ]);
}

function u16beAt(bytes: Uint8Array): number {
  return (bytes[0] << 8) | bytes[1];
}

function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function traceStateEqual(a: AtasTraceState, b: AtasTraceState): boolean {
  return a[0] === b[0] && a[1] === b[1] && a[2] === b[2] && a[3] === b[3];
}

/** Shared setup and probes for cat-atas-tune acceptance classes. */
class AtasHelpers extends RadioTestCase {
  protected u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  protected u32(addr: number): number {
    const raw = this.sim.readMainRamBytes(addr, 4);
    return ((raw[0] << 24) | (raw[1] << 16) | (raw[2] << 8) | raw[3]) >>> 0;
  }

  protected selectTuner(tunerCase: string): void {
    const selectionMap: Record<string, number> = { off: 0, lamp: 3, atas: 2 };
    const selection = selectionMap[tunerCase] ?? 1;
    this.cat(`EX1615${selection};`, { waitMs: 150 });
    if (tunerCase === "external, FC-50") {
      // The radio detects an FC-50 only at power-on.
      this.setFc50({ attached: true });
      this.powerCycle();
      this.advance(400);
    }
  }

  protected ready(frequency = "FA014200000;"): void {
    this.selectTuner("atas");
    // 100 ms CAT TOT avoids RadioSim's 11.5 ms SCI5 0x20 TX starving SCI4 RX
    // past the stock 10 ms default when a CAT read straddles a panel refresh.
    this.cat("EX05071;", { waitMs: 150 });
    this.sim.setAtas({ attached: true, posUm: 250000, minSwr10: 12, coastMs: 45 });
    this.cat(frequency, { waitMs: 150 });
    assert.equal(this.u8(ATAS_SEQ), 0);
    assert.equal(this.u8(ATAS_FLAGS) & 0xa0, 0);
  }

  protected bindTnrToA(): void {
    // F-LIST slot 0 is TNR; a long hold on A assigns it to soft key A.
    this.tap("F");
    this.assertInFlist();
    this.longHold("A");
    this.assertOnOperatingScreen();
    this.assertSoftkey(0, "TNR");
  }

  protected assertStarted(): void {
    assert.notEqual(this.u8(ATAS_FLAGS) & 0xa0, 0, "no ATAS start queued");
    this.waitUntil(() => this.u8(ATAS_SEQ) === 1, { timeoutMs: 200, pollMs: 10 });
    assert.notEqual(this.u8(ATAS_FLAGS) & 0x20, 0);
    this.assertCat("AC;", "AC002;");
  }

  protected idle(): boolean {
    return this.u8(ATAS_SEQ) === 0 && (this.u8(ATAS_FLAGS) & 0xa0) === 0;
  }

  protected waitIdle(timeoutMs: number): void {
    this.waitUntil(() => this.idle(), { timeoutMs, description: "ATAS sequencer idle" });
  }

  protected waitTransmitting(): void {
    this.waitUntil(() => this.u8(TX_RX_SEQ) === 3 && this.u8(ATAS_SEQ) >= 4, {
      timeoutMs: 70000,
      description: "ATAS tune transmitting",
    });
    assert.equal(this.dsp().txActive, true);
  }

  protected assertCarrierDrops(options: { withinMs?: number } = {}): void {
    const withinMs = options.withinMs ?? 30;
    this.waitUntil(() => !this.dsp().txActive && this.u8(TX_RX_SEQ) === 0, {
      timeoutMs: withinMs,
      pollMs: 5,
      description: "carrier off",
    });
  }

  protected beepState(): Uint8Array {
    const out = new Uint8Array(9);
    out.set(this.ram(BEEP_SEQ, 8), 0);
    out.set(this.ram(BEEP_FLAGS, 1), 8);
    return out;
  }

  protected beeps(action: () => void, windowMs = 400): boolean {
    // Run action and report whether any beep starts within the window.
    const before = this.beepState();
    action();
    for (let ms = 0; ms < windowMs; ms += 5) {
      if (!bytesEqual(this.beepState(), before)) return true;
      this.advance(5);
    }
    return false;
  }

  protected replies(): string[] {
    return SEQUENCE.map(cmd => this.cat(cmd, { waitMs: 120 }));
  }

  protected assertNonAtasSelectionsAreStock(): void {
    const initial = this.sim.snapshot();
    for (const [tunerCase, expected] of Object.entries(STOCK_REPLIES)) {
      this.sim.restore(initial);
      this.selectTuner(tunerCase);
      assert.deepEqual(this.replies(), [...expected], `selection=${tunerCase}`);
      assert.equal(this.u8(ATAS_SEQ), 0, `selection=${tunerCase}`);
      assert.equal(this.u8(ATAS_FLAGS) & 0xa0, 0, `selection=${tunerCase}`);
    }
  }

  protected trace(start: () => void, limitMs = TUNE_LIMIT_MS): readonly [AtasTraceStep[], number] {
    // Run start and record ATAS/TX state changes until idle again.
    // Returns the timed state transitions and how many 10 ms polls saw the
    // DSP carrier. Time zero is the first poll that sees the start request.
    start();
    const steps: AtasTraceStep[] = [];
    let carrier = 0;
    let began: number | null = null;
    for (let ms = 0; ms < limitMs; ms += 10) {
      const flags = this.u8(ATAS_FLAGS);
      const state: AtasTraceState = [
        this.u8(ATAS_SEQ),
        flags & 0xb0,
        this.u8(TX_RX_SEQ),
        this.u8(ATAS_MOTOR_DAC),
      ];
      if (began !== null && this.dsp().txActive) {
        carrier += 1;
      }
      if (began === null && (flags & 0xa0) !== 0) {
        began = ms;
      }
      if (
        began !== null &&
        (steps.length === 0 || !traceStateEqual(steps[steps.length - 1][1], state))
      ) {
        steps.push([ms - began, state]);
      }
      if (began !== null && ms - began > 400 && this.idle()) {
        return [steps, carrier];
      }
      this.advance(10);
    }
    assert.fail(`tune did not finish within ${limitMs} ms`);
  }
}

/** Pins the stock replies that the patch must reproduce. */
export class StockAcReferenceTests extends AtasHelpers {
  static override readonly patches = [] as const;

  test_non_atas_selections(): void {
    this.assertNonAtasSelectionsAreStock();
  }

  test_atas_rejects_every_write(): void {
    this.ready();
    assert.deepEqual(this.replies(), [...STOCK_REJECTS]);
    assert.equal(this.u8(ATAS_SEQ), 0);
  }
}

export class CatAtasTuneAcceptanceTests extends AtasHelpers {
  static override readonly patches = ["cat-atas-tune"] as const;

  test_non_atas_selections_are_stock(): void {
    this.assertNonAtasSelectionsAreStock();
  }

  test_ac002_runs_a_stock_tune_and_reports_progress(): void {
    this.ready();
    this.assertCat("AC;", "AC000;");
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertStarted();

    this.waitIdle(TUNE_LIMIT_MS);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    assert.equal(this.dsp().txActive, false);
    assert.notEqual(this.u8(ATAS_PERSISTED) & 0x40, 0, "tune not marked valid");
    assert.notEqual(this.fram(FRAM_ATAS_FLAGS)[0] & 0x40, 0);
    this.assertFram(FRAM_ATAS_FREQ, u32be(14200000));
    assert.ok(this.sim.status().atasSwr10 <= 15);
    this.assertCat("AC;", "AC000;");

    // Already tuned here: stock consumes the request without transmitting.
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.advance(300);
    assert.equal(this.u8(ATAS_SEQ), 0);
    assert.equal(this.u8(TX_RX_SEQ), 0);
    this.assertCat("AC;", "AC000;");
    this.assertWdtHealthy();
  }

  test_cat_start_matches_a_tnr_press(): void {
    // The whole tune, step by step, is the one the TNR key produces.
    this.bindTnrToA();
    this.ready();
    const ready = this.sim.snapshot();

    const [panel, panelCarrier] = this.trace(() => this.tap("A", { settleMs: 0 }));
    const panelResult = [
      this.u8(ATAS_PERSISTED) & 0x40,
      Uint8Array.from(this.fram(FRAM_ATAS_FLAGS, 5)),
      this.sim.status().atasSwr10,
    ] as const;

    this.sim.restore(ready);
    const [cat, catCarrier] = this.trace(() => {
      this.cat("AC002;", { waitMs: 0 });
    });
    const catResult = [
      this.u8(ATAS_PERSISTED) & 0x40,
      Uint8Array.from(this.fram(FRAM_ATAS_FLAGS, 5)),
      this.sim.status().atasSwr10,
    ] as const;

    assert.deepEqual(
      cat.map(([, s]) => s),
      panel.map(([, s]) => s),
    );
    assert.ok(Math.abs(catCarrier - panelCarrier) <= 1);
    assert.ok(catCarrier > 1000); // about 16.8 s on the air
    assert.equal(cat.length, panel.length);
    for (let i = 0; i < cat.length; i++) {
      const [catMs, state] = cat[i];
      const [panelMs] = panel[i];
      assert.ok(
        Math.abs(catMs - panelMs) <= 50,
        `timing of ${JSON.stringify(state)}: cat=${catMs}ms panel=${panelMs}ms`,
      );
    }
    assert.deepEqual(catResult, panelResult);
    assert.notEqual(catResult[0], 0, "tune not marked valid");
  }

  test_stock_client_forms_start_a_tune(): void {
    this.ready();
    const ready = this.sim.snapshot();
    for (const command of ["AC002;", "AC012;", "AC122;", "ac002;"]) {
      this.sim.restore(ready);
      this.assertCat(command, "", { waitMs: 20 });
      this.assertStarted();
    }

    // Hamlib vfo_op TUNE: AC002; then ID; with nothing in between.
    this.sim.restore(ready);
    this.assertCat("AC002;ID;", "ID0650;", { waitMs: 150 });
    this.assertStarted();
  }

  test_abort_and_cooldown(): void {
    this.ready();
    const before = this.u8(ATAS_PERSISTED) & 0x40;
    const ready = this.sim.snapshot();
    for (const command of ["AC000;", "AC010;"]) {
      this.sim.restore(ready);
      this.assertCat("AC002;", "", { waitMs: 20 });
      this.assertStarted();
      this.advance(2000);
      assert.equal(this.u8(ATAS_SEQ), 1, command);

      this.assertCat(command, "", { waitMs: 20 });
      assert.equal(this.u8(ATAS_SEQ), 8, command);
      assert.equal(this.u8(ATAS_FLAGS) & 0x30, 0, command);
      assert.equal(this.u8(ATAS_MOTOR_DAC), 0x60, command);
      this.assertCat("AC;", "AC000;");
      this.assertCat("AC002;", "?;", { waitMs: 20 }); // still cooling down

      this.waitIdle(3000);
      assert.equal(this.dsp().txActive, false, command);
      assert.equal(this.u8(ATAS_PERSISTED) & 0x40, before, command);
      this.assertCat("AC002;", "", { waitMs: 20 });
      this.assertStarted();
    }

    // Stop with nothing running is accepted and changes nothing.
    this.sim.restore(ready);
    this.assertCat("AC000;", "", { waitMs: 20 });
    assert.equal(this.u8(ATAS_SEQ), 0);
    assert.equal(this.u8(ATAS_FLAGS) & 0xa0, 0);
  }

  test_interruptions_while_transmitting(): void {
    // Every way to stop a tune works once the carrier is up.
    this.bindTnrToA();
    this.ready();
    const beforeValid = this.u8(ATAS_PERSISTED) & 0x40;
    const beforeFreq = Uint8Array.from(this.fram(FRAM_ATAS_FREQ, 4));
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.waitTransmitting();
    this.assertCat("AC;", "AC002;");
    const keyed = this.sim.snapshot();

    const catStop = (command: string): void => {
      this.assertCat(command, "", { waitMs: 0 });
    };

    const stops: readonly (readonly [string, () => void])[] = [
      ["AC000;", () => catStop("AC000;")],
      ["AC010;", () => catStop("AC010;")],
      ["TNR key", () => this.tap("A", { settleMs: 0 })],
      [
        "overcurrent",
        () =>
          this.sim.setAtas({
            attached: true,
            posUm: -1,
            minSwr10: 12,
            coastMs: 45,
            overcurrent: true,
          }),
      ],
    ];
    for (const [name, stop] of stops) {
      this.sim.restore(keyed);
      stop();
      // A key press takes a scan cycle and its hold time to register.
      this.assertCarrierDrops({ withinMs: name === "TNR key" ? 200 : 30 });
      assert.equal(this.u8(ATAS_SEQ), 8, name);
      assert.equal(this.u8(ATAS_FLAGS) & 0x30, 0, name);
      this.assertCat("AC;", "AC000;");
      this.sim.setAtas({ attached: true, posUm: -1, minSwr10: 12, coastMs: 45 });
      this.waitIdle(3000);
      assert.equal(this.u8(ATAS_MOTOR_DAC), 0, name);
      assert.equal(this.u8(ATAS_PERSISTED) & 0x40, beforeValid, name);
      this.assertFram(FRAM_ATAS_FREQ, beforeFreq);
      this.assertCat("AC002;", "", { waitMs: 20 });
      this.assertStarted();
    }

    // Power loss
    this.sim.restore(keyed);
    this.powerCycle();
    assert.equal(this.dsp().txActive, false);
    assert.equal(this.idle(), true);
    this.assertCat("AC;", "AC000;");
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertStarted();
    this.assertWdtHealthy();
  }

  test_panel_and_cat_share_one_tune(): void {
    this.bindTnrToA();
    this.ready();
    const ready = this.sim.snapshot();

    // CAT start, TNR abort
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertStarted();
    this.tap("A");
    assert.equal(this.u8(ATAS_SEQ), 8);
    this.assertCat("AC;", "AC000;");

    // TNR start, CAT reads and aborts
    this.sim.restore(ready);
    this.tap("A", { settleMs: 100 });
    assert.notEqual(this.u8(ATAS_FLAGS) & 0x20, 0);
    this.assertCat("AC;", "AC002;");
    // A CAT start must not toggle the panel's tune off.
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertCat("AC012;", "", { waitMs: 20 });
    assert.equal(this.u8(ATAS_SEQ), 1);
    this.assertCat("AC000;", "", { waitMs: 20 });
    assert.equal(this.u8(ATAS_SEQ), 8);
  }

  test_transmit_sources_refuse_a_start(): void {
    this.ready();
    const ready = this.sim.snapshot();
    const sources: readonly (readonly [string, () => void, () => void])[] = [
      [
        "CAT TX1",
        () => {
          this.cat("TX1;", { waitMs: 200 });
        },
        () => {
          this.cat("TX0;");
        },
      ],
      ["mic PTT", () => this.ptt(true), () => this.ptt(false)],
      [
        "data PTT",
        () => this.ptt(true, { data: true }),
        () => this.ptt(false, { data: true }),
      ],
    ];
    for (const [name, key, unkey] of sources) {
      this.sim.restore(ready);
      key();
      assert.notEqual(this.u8(TX_RX_SEQ), 0, name);
      this.assertCat("AC002;", "?;", { waitMs: 20 });
      this.assertCat("AC012;", "?;", { waitMs: 20 });
      assert.equal(this.u8(ATAS_FLAGS) & 0xa0, 0, name);
      unkey();
      this.waitUntil(() => this.u8(TX_RX_SEQ) === 0, { timeoutMs: 1000 });
      assert.equal(this.u8(ATAS_SEQ), 0, name);
      this.assertCat("AC002;", "", { waitMs: 20 });
      this.assertStarted();
    }
  }

  test_split_tunes_the_transmit_vfo(): void {
    this.ready("FA014200000;FB014250000;ST1;");
    this.assertCat("ST;", "ST1;");
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertStarted();
    assert.equal(this.u32(ATAS_TARGET_HZ), 14250000);
  }

  test_cat_requests_never_beep(): void {
    // No key click or long-hold beep for CAT, unlike the panel key.
    this.ready();
    const ready = this.sim.snapshot();
    assert.equal(
      this.beeps(() => this.tap("multi", { holdMs: 80, settleMs: 100 })),
      true,
    ); // control
    this.sim.restore(ready);
    const commands = [
      "AC;",
      "AC001;",
      "AC000;",
      "AC002;",
      "AC002;",
      "AC012;",
      "AC000;",
      "AC002;", // cooldown: ?;
    ];
    for (const command of commands) {
      assert.equal(
        this.beeps(() => {
          this.sim.catWrite(command);
        }),
        false,
        `command=${command}`,
      );
    }
  }

  test_refusals_change_nothing(): void {
    this.ready();
    const ready = this.sim.snapshot();
    for (const command of ["AC001;", "AC021;", "AC023;", "AC003;", "AC0024;", "AC00;"]) {
      this.sim.restore(ready);
      this.assertCat(command, "?;", { waitMs: 20 });
      this.advance(200);
      assert.equal(this.u8(ATAS_SEQ), 0, command);
      assert.equal(this.u8(ATAS_FLAGS) & 0xa0, 0, command);
      assert.equal(this.u8(TX_RX_SEQ), 0, command);
    }

    // A second start while one runs neither restarts nor toggles it.
    this.sim.restore(ready);
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertStarted();
    this.advance(1000);
    const delay = u16beAt(this.ram(ATAS_DELAY, 2));
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertCat("AC012;", "", { waitMs: 20 });
    assert.equal(this.u8(ATAS_SEQ), 1);
    assert.ok(u16beAt(this.ram(ATAS_DELAY, 2)) < delay);
    this.assertCat("AC;", "AC002;");
  }
}

/** CAT starts the same sequencer that ATAS Tune refines. */
export class CatAtasTuneWithAtasTuneTests extends AtasHelpers {
  static override readonly patches = ["menu-bus", "atas-tune", "cat-atas-tune"] as const;

  test_ac002_tune_completes_with_atas_tune(): void {
    this.ready();
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertStarted();
    this.waitIdle(TUNE_LIMIT_MS);
    assert.notEqual(this.u8(ATAS_PERSISTED) & 0x40, 0, "tune not marked valid");
    this.assertFram(FRAM_ATAS_FREQ, u32be(14200000));
    assert.ok(this.sim.status().atasSwr10 <= 15);
    assert.equal(this.dsp().txActive, false);
    this.assertCat("AC;", "AC000;");
    this.assertWdtHealthy();
  }

  test_ex1901_target_persists_through_cat_tune(): void {
    this.ready();
    assert.equal(this.u8(AT_TARGET_IDX), 0);
    this.assertCat("EX1901;", "EX19010;");
    this.assertCat("EX19011;", "", { waitMs: 150 });
    this.assertCat("EX1901;", "EX19011;");
    assert.equal(this.u8(AT_TARGET_IDX), 1);
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertStarted();
    assert.equal(this.u8(AT_TARGET_IDX), 1);
  }
}

/** Menu Favorites also replaces a CAT table entry (FK); both must work. */
export class CatAtasTuneWithFavoritesTests extends AtasHelpers {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "menu-favorites",
    "cat-atas-tune",
  ] as const;

  test_fk_and_ac_coexist(): void {
    this.advance(500);
    this.assertCat("AI;", "AI0;");
    this.assertCat("FK01C,00;", "FK01C,00,FAV,", { prefix: true });
    this.ready();
    // Menu 16-15 = ATAS sets 0xFF2054 bit 6 while idle; FK must still succeed.
    assert.notEqual(this.u8(ATAS_FLAGS) & 0x40, 0);
    this.assertCat("FK01C,00;", "FK01C,00,FAV,", { prefix: true });
    this.assertCat("AC002;", "", { waitMs: 20 });
    this.assertStarted();
    // While an ATAS tune is active (bit 5), FK must refuse as BUSY.
    this.assertCat("FK01C,00;", "FK01E,BUSY;");
    this.assertCat("AC000;", "", { waitMs: 20 });
    assert.equal(this.u8(ATAS_SEQ), 8);
    this.waitIdle(3000);
    assert.notEqual(this.u8(ATAS_FLAGS) & 0x40, 0);
    this.assertCat("FK01C,00;", "FK01C,00,FAV,", { prefix: true });
    this.assertCat("AC;", "AC000;");
    this.assertWdtHealthy();
  }
}

// --- Local POSIX PTY bridge for optional live Hamlib rigctl tests ---

const POSIX_ONLY = process.platform !== "win32";

function findExecutable(name: string): string | null {
  const envPath = process.env.PATH ?? "";
  for (const dir of envPath.split(delimiter)) {
    if (!dir) continue;
    const cand = join(dir, name);
    try {
      accessSync(cand, fsConstants.X_OK);
      if (statSync(cand).isFile()) return cand;
    } catch {
      // keep searching PATH
    }
  }
  return null;
}

const RIGCTL = findExecutable("rigctl");
const PYTHON = findExecutable("python3") ?? findExecutable("python");

const PTY_BRIDGE_PY = [
  "import os, select, termios, tty",
  "master, slave = os.openpty()",
  "tty.setraw(slave)",
  "attrs = termios.tcgetattr(slave)",
  "attrs[3] &= ~termios.ECHO",
  "termios.tcsetattr(slave, termios.TCSANOW, attrs)",
  "os.write(3, (os.ttyname(slave) + '\\n').encode('utf-8'))",
  "os.close(3)",
  "try:",
  "    while True:",
  "        r, _, _ = select.select([master, 0], [], [])",
  "        if master in r:",
  "            try:",
  "                chunk = os.read(master, 512)",
  "            except OSError:",
  "                chunk = b''",
  "            if chunk:",
  "                os.write(1, chunk)",
  "        if 0 in r:",
  "            chunk = os.read(0, 512)",
  "            if not chunk:",
  "                break",
  "            os.write(master, chunk)",
  "finally:",
  "    for fd in (master, slave):",
  "        try:",
  "            os.close(fd)",
  "        except OSError:",
  "            pass",
].join("\n");

class CatPty {
  readonly sim: RadioSimLike;
  readonly path: string;
  readonly #bridge: ChildProcess;
  readonly #stepMs: number;
  readonly #speed: number;
  readonly #sentChunks: Buffer[] = [];
  readonly #receivedChunks: Buffer[] = [];
  #pending: Buffer = Buffer.alloc(0);
  #timer: ReturnType<typeof setTimeout> | null = null;
  #stopped = false;
  #error: unknown = null;

  private constructor(
    sim: RadioSimLike,
    path: string,
    bridge: ChildProcess,
    stepMs: number,
    speed: number,
  ) {
    this.sim = sim;
    this.path = path;
    this.#bridge = bridge;
    this.#stepMs = stepMs;
    this.#speed = speed;

    bridge.stdout!.on("data", (chunk: Buffer) => {
      this.#pending = this.#pending.length === 0 ? chunk : Buffer.concat([this.#pending, chunk]);
    });

    const startWallMs = performance.now();
    let simMs = 0;
    const tick = (): void => {
      if (this.#stopped) return;
      try {
        if (this.#pending.length > 0) {
          const taken = this.sim.catWrite(this.#pending);
          if (taken > 0) {
            this.#sentChunks.push(Buffer.from(this.#pending.subarray(0, taken)));
            this.#pending = this.#pending.subarray(taken);
          }
        }
        this.sim.stepMs(this.#stepMs);
        simMs += this.#stepMs;
        const out = this.sim.catRead(512);
        if (out.length > 0) {
          const buf = Buffer.from(out);
          this.#receivedChunks.push(buf);
          if (!this.#bridge.stdin!.destroyed) {
            this.#bridge.stdin!.write(buf);
          }
        }
        const lagMs = simMs / this.#speed - (performance.now() - startWallMs);
        this.#timer = setTimeout(tick, Math.max(0, Math.round(lagMs)));
      } catch (err) {
        this.#error = err;
        this.#stopped = true;
      }
    };
    this.#timer = setTimeout(tick, 0);
  }

  static async open(
    sim: RadioSimLike,
    options: { stepMs?: number; speed?: number } = {},
  ): Promise<CatPty> {
    const stepMs = options.stepMs ?? 5;
    const speed = options.speed ?? 1.0;
    if (stepMs <= 0) throw new RangeError("stepMs must be > 0");
    if (speed <= 0) throw new RangeError("speed must be > 0");
    if (!PYTHON) throw new Error("python3/python required for CatPty POSIX bridge");

    const bridge = spawn(PYTHON, ["-u", "-c", PTY_BRIDGE_PY], {
      stdio: ["pipe", "pipe", "pipe", "pipe"],
    });
    const pathStream = bridge.stdio[3] as Readable;
    const ttyPath = await new Promise<string>((resolve, reject) => {
      let buf = "";
      let errBuf = "";
      bridge.stderr!.on("data", (d: Buffer) => {
        errBuf += d.toString("utf8");
      });
      pathStream.on("data", (d: Buffer) => {
        buf += d.toString("utf8");
        const nl = buf.indexOf("\n");
        if (nl >= 0) {
          resolve(buf.slice(0, nl).trim());
        }
      });
      bridge.once("error", reject);
      bridge.once("exit", code => {
        if (!buf.includes("\n")) {
          reject(new Error(`CAT PTY bridge exited early (${code}): ${errBuf}`));
        }
      });
    });
    return new CatPty(sim, ttyPath, bridge, stepMs, speed);
  }

  get sent(): Buffer {
    return Buffer.concat(this.#sentChunks);
  }

  get received(): Buffer {
    return Buffer.concat(this.#receivedChunks);
  }

  readMainRamBytes(addr: number, length: number): Uint8Array {
    return this.sim.readMainRamBytes(addr, length);
  }

  async close(): Promise<void> {
    this.#stopped = true;
    if (this.#timer !== null) {
      clearTimeout(this.#timer);
      this.#timer = null;
    }
    const exitPromise = new Promise<void>(resolve => {
      if (this.#bridge.exitCode !== null || this.#bridge.signalCode !== null) {
        resolve();
        return;
      }
      const killTimer = setTimeout(() => {
        this.#bridge.kill("SIGKILL");
      }, 5000);
      this.#bridge.once("exit", () => {
        clearTimeout(killTimer);
        resolve();
      });
    });
    if (!this.#bridge.stdin!.destroyed) {
      this.#bridge.stdin!.end();
    }
    await exitPromise;
    if (this.#error !== null) {
      throw new Error("CAT PTY bridge failed", { cause: this.#error });
    }
  }
}

interface RigctlResult {
  readonly returncode: number;
  readonly stdout: string;
  readonly stderr: string;
}

function runRigctl(
  port: CatPty,
  args: readonly string[],
  model = 1036,
): Promise<RigctlResult> {
  assert.ok(RIGCTL !== null, "rigctl executable not found");
  return new Promise((resolve, reject) => {
    const proc = spawn(
      RIGCTL,
      [
        "-m",
        String(model),
        "-r",
        port.path,
        "-s",
        "38400",
        "--set-conf=serial_handshake=None,timeout=500",
        ...args,
      ],
      { stdio: ["ignore", "pipe", "pipe"] },
    );
    let stdout = "";
    let stderr = "";
    proc.stdout.on("data", (d: Buffer) => {
      stdout += d.toString("utf8");
    });
    proc.stderr.on("data", (d: Buffer) => {
      stderr += d.toString("utf8");
    });
    const timeout = setTimeout(() => {
      proc.kill("SIGKILL");
      reject(new Error(`rigctl timed out after 60s: ${args.join(" ")}`));
    }, 60_000);
    proc.once("error", err => {
      clearTimeout(timeout);
      reject(err);
    });
    proc.once("close", code => {
      clearTimeout(timeout);
      resolve({ returncode: code ?? -1, stdout, stderr });
    });
  });
}

/** Real Hamlib against stock firmware: the Hamlib #2079 symptom. */
export class HamlibStockTests extends AtasHelpers {
  static override readonly patches = [] as const;

  static override setUpClass(): void {
    if (!RIGCTL || !POSIX_ONLY || !PYTHON) {
      throw new SkipTestError("Hamlib rigctl not installed");
    }
    super.setUpClass();
  }

  async test_tune_does_not_start_atas(): Promise<void> {
    this.ready();
    const port = await CatPty.open(this.sim);
    try {
      await runRigctl(port, ["G", "TUNE"]);
      const freq = await runRigctl(port, ["f"]);
      assert.equal(freq.stdout.trim(), "14200000");
    } finally {
      await port.close();
    }
    assert.ok(port.sent.includes("AC002;"));
    assert.ok(port.received.includes("?;"));
    assert.equal(this.idle(), true);
  }
}

/** Real Hamlib (model 1036) drives the patched radio over a PTY. */
export class HamlibCatAtasTuneTests extends AtasHelpers {
  static override readonly patches = ["cat-atas-tune"] as const;

  static override setUpClass(): void {
    if (!RIGCTL || !POSIX_ONLY || !PYTHON) {
      throw new SkipTestError("Hamlib rigctl not installed");
    }
    super.setUpClass();
  }

  async test_tune_button_and_tuner_off(): Promise<void> {
    this.ready();
    let started = 0;
    let stopped = 0;
    const port = await CatPty.open(this.sim);
    try {
      const tune = await runRigctl(port, ["G", "TUNE"]);
      assert.equal(tune.returncode, 0, tune.stderr);
      started = port.readMainRamBytes(ATAS_FLAGS, 1)[0] & 0x20;
      // Hamlib reports the tuner as on only for P3 '1'.
      const tunerState = await runRigctl(port, ["u", "TUNER"]);
      assert.equal(tunerState.stdout.trim(), "0");
      const off = await runRigctl(port, ["U", "TUNER", "0"]);
      assert.equal(off.returncode, 0, off.stderr);
      stopped = port.readMainRamBytes(ATAS_SEQ, 1)[0];
      const freq = await runRigctl(port, ["f"]);
      assert.equal(freq.stdout.trim(), "14200000");
    } finally {
      await port.close();
    }
    assert.notEqual(started, 0, "Tune did not start ATAS");
    assert.equal(stopped, 8);
    assert.ok(port.sent.includes("AC002;"));
    assert.ok(port.sent.includes("AC000;"));
    assert.equal(port.received.includes("?;"), false);
  }
}

// Keep documented RAM constant referenced alongside neighbors.
void ATAS_LAST_HZ;
