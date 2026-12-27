/** Exercise the synthetic SWEEP subscriber only in a dual-MCU simulator. */

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  RadioTestCase,
  applyRegionChecked,
  type AcceptanceSession,
  type ContractOverlaySpec,
} from "../../tools/acceptance.ts";
import { hexToBytes } from "../../tools/c674x/index.ts";
import {
  ROOT,
  binutilsDir,
  linkTarget,
  readSpec,
  type Spec,
  type Target,
} from "../../tools/patchbuild.ts";
import { FIXTURE, validateSweepFixtureAllocations } from "../../tools/sweep-fixture.ts";

const GRID = 0xff2a19;
const PRIVATE = 0xff9058;
const TOKEN = 0xff9094;
const PHASE = TOKEN + 6;
const RECORD = TOKEN + 8;

const SAMPLES = new Uint8Array([
  28, 27, 25, 23, 21, 20, 19, 18, 16, 16, 15, 14, 13, 13, 13, 13, 12, 13, 13, 13, 13, 13, 14, 14,
  14, 15, 16, 16, 17, 18, 19, 20, 20, 22, 23, 24, 25, 26, 28, 29, 30,
]);

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function expectedRecord(count: number, cursor: number, flags: number): Uint8Array {
  const out = new Uint8Array(44);
  out.set(SAMPLES.subarray(0, count), 0);
  out[41] = count;
  out[42] = cursor;
  out[43] = flags;
  return out;
}

class SessionStack extends RadioTestCase {
  static busy = false;
  static override patches: readonly string[] = [
    "key-bus",
    "lifecycle-bus",
    "scratch-bus",
    "function-pages",
    "swr-replay",
  ];
  static override contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "swr-session:fixture",
      codeRanges: [[0x49a00, 0x49c40]],
      ramRanges: [[0xff9058, 0xff905d]],
      lifecycleSlot: 3,
      maxScratchBytes: 44,
      scratchOwnerId: 3,
      symbols: [[0x49a00, "_sweep"]],
    },
  ];

  static targets(this: typeof SessionStack, spec: Spec): readonly [Target, Target | null] {
    return [spec.targets.main, null];
  }

  static override stackImages(
    this: typeof SessionStack,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    validateSweepFixtureAllocations();
    const [main, panel] = session.buildStack(this.patches);
    const images: Record<"main" | "panel", Uint8Array> = {
      main: Uint8Array.from(main),
      panel: Uint8Array.from(panel),
    };
    const masks: Record<"main" | "panel", Uint8Array> = {
      main: new Uint8Array(images.main.length),
      panel: new Uint8Array(images.panel.length),
    };
    const spec = readSpec(FIXTURE);
    const tmp = mkdtempSync(join(tmpdir(), "ft891-swr-session-"));
    try {
      const add = (
        target: Target,
        root: string,
        name: string,
        board: "main" | "panel" = "main",
      ): void => {
        for (const region of linkTarget(target, root, binutilsDir(), null, join(tmp, name))) {
          applyRegionChecked(images[board], masks[board], region, { board, owner: name });
        }
      };

      const [mainTarget, panelTarget] = this.targets(spec);
      add(mainTarget, spec.root, "SWEEP");
      if (panelTarget !== null) {
        add(panelTarget, spec.root, "display", "panel");
      }
      if (this.busy) {
        // Reuse the scratch supervisor's slot 1 sentinel owner.
        const root = join(ROOT, "patches", "scratch-bus");
        const base = readSpec(join(root, "patch.toml")).targets.main;
        const probe: Target = {
          ...base,
          places: [{ address: 0x48800, sources: ["probe.s"], headers: [], over: "erased", size: null }],
          ptrs: [{ address: 0x48204, symbol: "_probe", over: "erased", expect: null }],
        };
        add(probe, root, "probe");
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    return [images.main, images.panel];
  }

  openPage(): void {
    for (let i = 0; i < 4; i++) {
      this.tap("F");
    }
    assert.deepEqual(
      this.panelRam(GRID + 19, 6),
      Uint8Array.from([0x05, ...Buffer.from("SWEEP", "ascii")]),
    );
  }
}

export class BusyWorkspace extends SessionStack {
  static override busy = true;
  static override contractOverlays: readonly ContractOverlaySpec[] = [
    ...SessionStack.contractOverlays,
    {
      name: "scratch-bus:probe",
      codeRanges: [[0x48800, 0x48a00]],
      ramRanges: [[0xff90fc, 0xff9100]],
      lifecycleSlot: 1,
      lifecycleEntry: 0x48800,
      maxScratchBytes: 96,
      symbols: [[0x48800, "_probe"]],
    },
  ];

  test_refuse_foreign_lease(): void {
    this.openPage();
    for (let i = 0; i < 2; i++) {
      this.tap("MULTI");
      this.assertRam(PRIVATE, new Uint8Array(5));
      this.assertRam(TOKEN, new Uint8Array([0x00, 0x00, 0x03, 0x01]));
      this.assertRam(PHASE, new Uint8Array([0x02]));
      this.assertRam(RECORD, new Uint8Array(96).fill(0xa5));
    }
  }
}

class RunningSession extends SessionStack {
  assertIdle(): void {
    this.assertRam(PRIVATE, new Uint8Array(5));
    this.assertRam(PHASE, new Uint8Array([0x01]));
    this.assertRam(RECORD, new Uint8Array(96));
  }

  override openPage(): void {
    super.openPage();
    this.assertIdle();
  }

  assertRunning(): void {
    this.assertRam(PHASE, new Uint8Array([0x02]));
    this.assertRam(PRIVATE, this.ram(TOKEN, 4));
    const record = this.ram(RECORD, 44);
    const count = record[41];
    assert.ok(count > 0, `expected count > 0, got ${count}`);
    assert.ok(count < 41, `expected count < 41, got ${count}`);
    assert.deepEqual(record, expectedRecord(count, 255, 1));
  }

  operatingState() {
    const status = this.sim.status();
    const dsp = this.dsp();
    assert.equal(Boolean(status.txLed || dsp.txActive || status.atasMotorDir), false);
    return {
      vfos: Uint8Array.from(this.ram(0xff2372, 8)), // both VFOs
      offsetAndFrequency: Uint8Array.from(this.ram(0xff20b8, 6)), // clarifier offset and active frequency
      split: Uint8Array.from(this.ram(0xff8cd3)), // split
      meterSelection: Uint8Array.from(this.ram(0xff8d1f)), // meter selection
      powerSettings: Uint8Array.from(this.ram(0xff8dcc, 6)), // HF and 50 MHz power settings
      rxMode: dsp.rxMode,
      txMode: dsp.txMode,
      widthCode: [...dsp.widthCode],
      rxIfShift: dsp.rxIfShift,
      txIfShift: dsp.txIfShift,
      fc50CmdCount: status.fc50CmdCount,
      framWriteCount: status.framWriteCount,
      framBytes: Uint8Array.from(this.sim.framBytes()),
    };
  }

  interrupt(): void {
    this.openPage();
    const before = this.operatingState();
    this.tap("MULTI");
    this.assertRunning();
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("SIM1"));
    this.advance(900);
    this.assertIdle();
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    assert.deepEqual(before, this.operatingState());
    this.advance(800);
    this.assertIdle();
  }
}

export class LostAck extends RunningSession {
  static override targets(
    this: typeof LostAck,
    spec: Spec,
  ): readonly [Target, Target | null] {
    const [main] = SessionStack.targets.call(this, spec);
    const panelBase = readSpec(join(ROOT, "patches", "swr-replay", "patch.toml")).targets.panel;
    const panel: Target = {
      ...panelBase,
      places: [
        { address: 0x10a00, sources: ["drop-ack.s"], headers: [], over: "erased", size: null },
      ],
      hooks: [
        {
          address: 0x9460,
          insn: "jsr",
          symbol: "_drop_ack",
          expect: hexToBytes("5e00967e"),
          parallel: null,
          writableArgs: [],
        },
      ],
    };
    return [main, panel];
  }

  test_lost_ack_discards_unfinished_record(): void {
    this.interrupt();
    this.assertRam(PHASE + 1, new Uint8Array([0x01])); // link loss, not expiry
    this.tap("MULTI");
    this.assertRunning(); // fresh gesture and generation required
    this.assertRam(TOKEN, new Uint8Array([0, 0, 2, 3]));
  }
}

export class ShortLease extends RunningSession {
  static override targets(
    this: typeof ShortLease,
    spec: Spec,
  ): readonly [Target, Target | null] {
    const [main, panel] = SessionStack.targets.call(this, spec);
    return [{ ...main, symbols: { ...main.symbols, lease_ticks: 60 } }, panel];
  }

  test_expire_mid_trace(): void {
    this.interrupt();
    this.assertRam(PHASE + 1, new Uint8Array([0xff]));
  }
}

class InjectedEvent extends RunningSession {
  static scenario = 0;
  static override contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "swr-session:fixture",
      codeRanges: [
        [0x49a00, 0x49c40],
        [0x49d00, 0x49e00],
      ],
      ramRanges: [[0xff9058, 0xff905d]],
      lifecycleSlot: 3,
      maxScratchBytes: 44,
      scratchOwnerId: 3,
      symbols: [
        [0x49a00, "_sweep"],
        [0x49d00, "_interrupt"],
      ],
    },
  ];

  static override targets(
    this: typeof InjectedEvent,
    spec: Spec,
  ): readonly [Target, Target | null] {
    const [main, panel] = SessionStack.targets.call(this, spec);
    const [event, tool] = main.ptrs;
    return [
      {
        ...main,
        places: [
          ...main.places,
          { address: 0x49d00, sources: ["interrupt.s"], headers: [], over: "erased", size: null },
        ],
        ptrs: [event, { ...tool, symbol: "_interrupt" }],
        symbols: { ...main.symbols, scenario: this.scenario },
      },
      panel,
    ];
  }
}

export class Fault extends InjectedEvent {
  static override scenario = 1;

  test_global_fault_closes_the_grid(): void {
    this.openPage();
    const before = this.operatingState();
    this.tap("MULTI");
    this.assertRunning();
    this.advance(800);
    this.assertOnOperatingScreen();
    this.assertIdle();
    this.assertRam(PHASE + 1, new Uint8Array([0x07]));
    assert.deepEqual(before, this.operatingState());
    this.advance(600);
    this.assertIdle();
  }
}

export class WarningOverlay extends InjectedEvent {
  static override scenario = 2;

  test_warning_preempts_trace(): void {
    this.openPage();
    const page = Uint8Array.from(this.lcd());
    const before = this.operatingState();
    this.tap("MULTI");
    this.assertRunning();
    this.waitUntil(() => this.toast({ board: "panel" }) !== null, { timeoutMs: 600, pollMs: 5 });
    this.advance(15); // let PANEL finish the stock flush
    this.assertToast("SIM WARNING", { board: "panel" });
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    assert.notDeepEqual(page, this.lcd());
    this.assertIdle();
    this.advance(800);
    this.assertIdle();
    assert.deepEqual(page, this.lcd());
    assert.deepEqual(before, this.operatingState());
  }
}

export class WithProfiles extends RunningSession {
  static override patches: readonly string[] = [...RunningSession.patches, "profiles"];

  test_back_releases_preview_and_routes_turns_to_the_picker(): void {
    this.openPage();
    assert.deepEqual(
      this.panelRam(GRID + 25, 6),
      Uint8Array.from([0x05, ...Buffer.from("PROFL", "ascii")]),
    );
    const before = this.operatingState();
    this.tap("MULTI");
    this.assertRunning();
    this.tap("F");
    this.assertIdle();
    assert.deepEqual(this.panelRam(GRID), new Uint8Array([0x00]));
    this.turnMulti(1);
    this.tap("MULTI");
    this.turnMulti(1);
    assert.deepEqual(this.panelRam(GRID + 3, 16), asciiBytes("PROFILE 2: EMPTY"));
    this.tap("F");
    assert.deepEqual(this.panelRam(GRID), new Uint8Array([0x01]));
    this.assertIdle();
    assert.deepEqual(before, this.operatingState());
  }
}

export class ReplaySession extends RunningSession {
  test_hold_once_complete_and_dismiss(): void {
    this.openPage();
    const page = Uint8Array.from(this.lcd());
    const before = this.operatingState();
    this.longHold("MULTI");
    this.assertRunning();
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("SIM1"));
    const panelCount = this.panelRam(GRID + 65 + 41)[0];
    assert.ok(panelCount > 0 && panelCount < 41, `panelCount=${panelCount}`);
    assert.deepEqual(before, this.operatingState());
    this.advance(2500);
    this.assertRam(RECORD, expectedRecord(41, 30, 1));
    this.advance(500);
    assert.deepEqual(this.panelRam(GRID + 65, 44), expectedRecord(41, 30, 1));
    const original = Uint8Array.from(this.lcd());
    // Same page-order pixels as the direct-call PANEL renderer.
    assert.equal(original[2], 185); // inverted S in SIM
    assert.equal(original[160 + 119], 46); // cursor
    assert.equal(original[4 * 160 + 70], 112); // minimum
    this.turnMulti(1);
    assert.deepEqual(this.panelRam(GRID + 65, 44), expectedRecord(41, 31, 1));
    assert.equal(this.lcd()[4 * 160 + 70], 112);
    assert.deepEqual(before, this.operatingState());
    assert.notDeepEqual(this.lcd(), original);
    this.turnMulti(-1);
    assert.deepEqual(this.lcd(), original);
    this.tap("MULTI");
    this.assertIdle();
    assert.deepEqual(this.lcd(), page);
    assert.deepEqual(before, this.operatingState());
    this.longHold("F");
    this.assertOnOperatingScreen();

    const scope = (): readonly [Uint8Array, Uint8Array] => {
      this.assertSoftkey(1, "SCP");
      this.tap("B");
      this.advance(500);
      assert.ok((this.ram(0xff202b)[0] & 2) !== 0);
      // Compare level, span, RX/TX/center and softkeys against stock.
      // The simulator samples noise at different times in each boot.
      const block = this.panelRam(0xff2b8f, 184);
      assert.ok(new Set(block.subarray(15, 166)).size > 1);
      return [Uint8Array.from(block.subarray(0, 15)), Uint8Array.from(block.subarray(166))];
    };

    const actual = scope();
    this.restoreBaseline(this.session.bootSnapshot([])[0]);
    assert.deepEqual(actual, scope());
  }

  test_no_transient_requests(): void {
    this.openPage();
    const before = this.operatingState();
    const { vfos, offsetAndFrequency } = before;
    this.sim.keyDown("MULTI");
    for (let ms = 0; ms < 4000; ms++) {
      if (ms === 100) {
        this.sim.keyUp("MULTI");
      } else if (ms === 3600) {
        this.sim.keyDown("MULTI");
      } else if (ms === 3700) {
        this.sim.keyUp("MULTI");
      }
      this.advance(1);
      assert.equal(this.ram(0xff2018)[0] & 0x4f, 0); // MOX/REQ/VOX
      assert.equal(this.ram(0xff201c)[0] & 0x80, 0); // TXW
      this.assertRam(0xff23fc, new Uint8Array([0x00])); // sequencer
      this.assertRam(0xff2372, vfos);
      this.assertRam(0xff20b8, offsetAndFrequency);
      if (ms === 3500) {
        this.assertRam(RECORD, expectedRecord(41, 30, 1));
      }
    }
    this.assertIdle();
    assert.deepEqual(before, this.operatingState());
  }

  test_competing_inputs_discard_progress(): void {
    this.openPage();
    const page = Uint8Array.from(this.lcd());
    const before = this.operatingState();
    const actions: readonly (() => void)[] = [
      () => this.turnMulti(1),
      () => this.tap("A"),
    ];
    for (const action of actions) {
      this.tap("MULTI");
      this.assertRunning();
      action();
      this.advance(350);
      this.assertIdle();
      assert.deepEqual(this.lcd(), page);
      assert.deepEqual(this.operatingState(), before);
    }
  }

  test_cancel_and_expire(): void {
    this.openPage();
    this.tap("MULTI");
    this.assertRunning();
    this.tap("MULTI");
    this.assertIdle();
    this.tap("MULTI");
    this.assertRunning();
    this.assertRam(TOKEN, new Uint8Array([0, 0, 2, 3]));
    this.advance(8200);
    this.assertIdle();
    this.assertRam(PHASE + 1, new Uint8Array([0xff]));
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
  }

  test_long_f_dismisses_without_resume(): void {
    this.openPage();
    this.tap("MULTI");
    this.assertRunning();
    this.longHold("F");
    this.assertOnOperatingScreen();
    this.assertIdle();
  }

  test_leave_grid_and_restart(): void {
    this.openPage();
    this.tap("MULTI");
    this.assertRunning();
    this.tap("F");
    this.assertIdle();
    assert.deepEqual(this.panelRam(GRID + 3, 4), asciiBytes("MODS"));
    this.tap("F");
    assert.deepEqual(this.panelRam(GRID + 3, 10), asciiBytes("FUNCTION-1"));
    for (let i = 0; i < 3; i++) {
      this.tap("F");
    }
    this.assertIdle();
    this.tap("MULTI");
    this.assertRunning();
    this.powerCycle();
    this.assertIdle();
    this.assertOnOperatingScreen();
  }

  testDocScreenshot(): void {
    this.openPage();
    this.tap("MULTI");
    this.assertRunning();
    this.advance(3000);
    assert.deepEqual(this.panelRam(GRID + 65, 44), expectedRecord(41, 30, 1));
    this.captureScreenshot("swr-replay");
  }
}
