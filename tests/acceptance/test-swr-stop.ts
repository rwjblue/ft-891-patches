/** RadioSim baselines for #101. These are not SWEEP release criteria. */

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import {
  RadioTestCase,
  UPSTREAM_RECOMMENDED,
  applyRegionChecked,
  type AcceptanceSession,
  type ContractOverlaySpec,
} from "../../tools/acceptance.ts";
import { validateAllocations } from "../../tools/check-allocations.ts";
import {
  ROOT,
  binutilsDir,
  discoverPatchSpecPaths,
  linkTarget,
  readSpec,
} from "../../tools/patchbuild.ts";

const FIXTURE = join(import.meta.dirname, "swr-stop", "fixture.toml");
const INTERRUPT = join(import.meta.dirname, "tx-interrupt", "fixture.toml");
const PHASE = 0xff905e;
const ELAPSED = 0xff905f;
const PHDR = 0xfffba4;
const QT_ACTIVE = 0xff9034;

function packU32Be(value: number): Uint8Array {
  const buf = new Uint8Array(4);
  buf[0] = (value >>> 24) & 0xff;
  buf[1] = (value >>> 16) & 0xff;
  buf[2] = (value >>> 8) & 0xff;
  buf[3] = value & 0xff;
  return buf;
}

export class StockPowerFloor extends RadioTestCase {
  test_cw_below_five_watts_rejected_not_clamped(): void {
    // All six power menus, three region columns, min/max pairs.
    const limits = this.session.stockMain.subarray(0xc968, 0xc98c);
    const mins = new Set<number>();
    for (let i = 0; i < limits.length; i += 2) {
      mins.add(limits[i]);
    }
    assert.deepEqual(mins, new Set([5]));

    for (const frequency of [14_200_000, 50_150_000]) {
      const freqStr = String(frequency).padStart(9, "0");
      this.cat(`MD03;FA${freqStr};PC010;`);
      assert.equal(this.cat("FA;MD0;PC;"), `FA${freqStr};MD03;PC010;`, `frequency=${frequency}`);
      for (const value of [1, 4]) {
        const valStr = String(value).padStart(3, "0");
        assert.equal(this.cat(`PC${valStr};`), "?;", `frequency=${frequency} value=${value}`);
        assert.equal(this.cat("PC;"), "PC010;", `frequency=${frequency} value=${value}`);
      }
      assert.equal(this.cat("PC005;PC;"), "PC005;", `frequency=${frequency}`);
      assert.equal(this.sim.mainIoShadow(PHDR) & 4, 0, `frequency=${frequency}`);
    }
  }
}

class StopProbe extends RadioTestCase {
  static override patches: readonly string[] = [
    "key-bus",
    "lifecycle-bus",
    "scratch-bus",
    "function-pages",
    "tx-bus",
    "display-bus",
    "menu-bus",
    "swr-meter",
    "quick-tune",
  ];
  static stallMs = 0;
  static clearGate: boolean | null = null; // No interrupt wrapper for baseline measurements.
  static override contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "swr-stop:probe",
      codeRanges: [[0x48a00, 0x48a60]],
      ramRanges: [[0xff905e, 0xff905f]],
      lifecycleSlot: 4,
      lifecycleEntry: 0x48a00,
      maxCallbackFgInsns: 2_500_000,
      symbols: [[0x48a00, "_observe"]],
    },
    {
      name: "tx-interrupt:probe",
      codeRanges: [[0x48800, 0x48860]],
      ramRanges: [[0xff905f, 0xff9060]],
      symbols: [[0x48800, "_tick"]],
    },
  ];

  static override stackImages(
    this: typeof StopProbe,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const fixtures = new Map<string, Record<string, number>>();
    fixtures.set(FIXTURE, { stall_ms: this.stallMs });
    if (this.clearGate !== null) {
      // Import the owners' actual symbols; don't allocate mirrors.
      const bus = readSpec(join(ROOT, "patches", "tx-bus", "patch.toml"));
      fixtures.set(INTERRUPT, {
        clear_gate: this.clearGate ? 1 : 0,
        phase: readSpec(FIXTURE).targets.main.symbols.phase,
        txb_active: bus.targets.main.symbols.txb_active,
      });
    }
    // The in-memory probe uses CW Decode's lifecycle slot in this stack.
    const patchSpecs = discoverPatchSpecPaths(join(ROOT, "patches")).filter(
      p => basename(dirname(p)) !== "cw-decode",
    );
    validateAllocations([...patchSpecs, ...fixtures.keys()]);
    const [main, panel] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(main);
    const written = new Uint8Array(main.length);
    const tmp = mkdtempSync(join(tmpdir(), "ft891-swr-stop-"));
    try {
      for (const [path, symbols] of fixtures.entries()) {
        const spec = readSpec(path);
        const baseTarget = spec.targets.main;
        const target = { ...baseTarget, symbols: { ...baseTarget.symbols, ...symbols } };
        const ownerName = basename(spec.root);
        for (let region of linkTarget(
          target,
          spec.root,
          binutilsDir(),
          null,
          join(tmp, ownerName),
        )) {
          if (path === INTERRUPT && !region.erased) {
            if (region.address !== 88 * 4) {
              throw new Error("expected only the TGI0A vector");
            }
            region = { ...region, expect: packU32Be(target.symbols.stock_tick) };
          }
          applyRegionChecked(image, written, region, { board: "main", owner: ownerName });
        }
      }
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
    return [image, panel];
  }

  startProbe(): void {
    this.cat("FA014200000;MD02;");
    this.highlightMod("QTUNE");
    this.assertRam(PHASE, new Uint8Array([0x00]));
    assert.equal(this.sim.mainIoShadow(PHDR) & 4, 0);
    this.press("MULTI", { settleMs: 0 });
    this.waitUntil(() => this.ram(PHASE)[0] !== 0, { timeoutMs: 300, pollMs: 1 });
    assert.notEqual(this.sim.mainIoShadow(PHDR) & 4, 0);
  }

  checkCleanup(): void {
    this.waitUntil(() => this.ram(PHASE)[0] === 0x03, { timeoutMs: 50, pollMs: 1 });
    // Allow two more nominal ticks. CLEANUP is not an RF-off acknowledgement.
    this.advance(20);
    this.assertRam(QT_ACTIVE, new Uint8Array([0x03]));
    assert.notEqual(this.sim.mainIoShadow(PHDR) & 4, 0);
    this.release("MULTI");
    this.tap("CLAR");
    this.assertRam(QT_ACTIVE, new Uint8Array([0x00]));
    assert.equal(this.sim.mainIoShadow(PHDR) & 4, 0);
    assert.equal(this.dsp().txActive, false);
    this.assertWdtHealthy();
  }
}

export class ForegroundCancel extends StopProbe {
  test_dispatch_does_not_own_the_carrier(): void {
    this.startProbe();
    this.checkCleanup();
  }
}

export class StalledForeground extends StopProbe {
  static override stallMs = 120;

  test_watchdog_does_not_bound_a_hundred_ms_point(): void {
    // Use the clock divider and counter programmed by stock MAIN rather
    // than the acceptance harness's shorter wall-time override.
    this.sim.setWdtTimeout?.({ mainMs: 0, panelMs: this.session.wdtTimeoutMs });
    this.startProbe();
    const before = this.sim.status();
    assert.equal(before.mainWdtEnabled, true);
    this.assertRam(0xff9091, new Uint8Array([0x07])); // pending global cancellation
    for (let i = 0; i < 105; i++) {
      this.advance(1);
      this.assertRam(PHASE, new Uint8Array([0x01]));
      assert.notEqual(this.sim.mainIoShadow(PHDR) & 4, 0);
    }
    const after = this.sim.status();
    assert.equal(after.simMs - before.simMs, 105);
    assert.ok(after.panelWdtKicks > before.panelWdtKicks);
    assert.equal(after.mainWdtKicks, before.mainWdtKicks);
    assert.equal(after.mainWdtOverflows, 0);
    this.assertRam(0xff9091, new Uint8Array([0x07]));
    this.checkCleanup();
  }
}

export class InterruptStop extends StopProbe {
  static override stallMs = 120;
  static override clearGate: boolean | null = false;

  interruptAbort(options: { ptt?: boolean } = {}): void {
    const cls = this.constructor as typeof InterruptStop;
    this.sim.setWdtTimeout?.({ mainMs: 0, panelMs: this.session.wdtTimeoutMs });
    this.startProbe();
    const before = this.sim.status();
    assert.equal(before.mainWdtEnabled, true);
    assert.ok(this.ram(ELAPSED)[0] < 3);
    if (options.ptt) {
      this.sim.setPtt({ mic: true });
    }
    this.advance(70);
    this.assertRam(QT_ACTIVE, new Uint8Array([0x03]));
    assert.notEqual(this.sim.mainIoShadow(PHDR) & 4, 0);
    this.waitUntil(() => this.ram(ELAPSED)[0] === 75, { timeoutMs: 10, pollMs: 1 });
    for (let i = 0; i < 30; i++) {
      this.assertRam(PHASE, new Uint8Array([0x01]));
      this.assertRam(QT_ACTIVE, new Uint8Array([0x02])); // withdrawn, power lock retained
      assert.equal(Boolean(this.sim.mainIoShadow(PHDR) & 4), !cls.clearGate);
      this.advance(1);
    }
    const after = this.sim.status();
    assert.equal(after.mainWdtKicks, before.mainWdtKicks);
    assert.equal(after.mainWdtOverflows, 0);
    assert.ok(after.panelWdtKicks > before.panelWdtKicks);
    assert.equal(after.framWriteCount, before.framWriteCount);
  }

  verifyRx(): void {
    this.release("MULTI", { settleMs: 500 });
    this.assertRam(PHASE, new Uint8Array([0x03]));
    this.assertRam(QT_ACTIVE, new Uint8Array([0x00]));
    assert.equal(this.sim.mainIoShadow(PHDR) & 4, 0);
    assert.equal(this.dsp().txActive, false);
    this.assertWdtHealthy();
  }

  test_abort_during_stall(): void {
    this.interruptAbort();
    this.verifyRx();
  }
}

export class OneShotClear extends InterruptStop {
  static override clearGate: boolean | null = true;

  test_no_mod_request_leaves_stock_ptt_alone(): void {
    this.sim.setWdtTimeout?.({ mainMs: 0, panelMs: this.session.wdtTimeoutMs });
    this.cat("FA014200000;MD02;");
    this.sim.setPtt({ mic: true });
    this.waitUntil(() => this.ram(ELAPSED)[0] === 75, { timeoutMs: 300, pollMs: 1 });
    this.assertRam(PHASE, new Uint8Array([0x01]));
    this.assertRam(QT_ACTIVE, new Uint8Array([0x00]));
    assert.notEqual(this.sim.mainIoShadow(PHDR) & 4, 0);
    this.ptt(false, { settleMs: 500 });
    assert.equal(this.sim.mainIoShadow(PHDR) & 4, 0);
    assert.equal(this.dsp().txActive, false);
    this.assertWdtHealthy();
  }

  test_held_ptt_rekeys_after_one_shot_clear(): void {
    this.interruptAbort({ ptt: true });
    this.waitUntil(() => (this.sim.mainIoShadow(PHDR) & 4) !== 0, { timeoutMs: 150, pollMs: 1 });
    this.assertRam(QT_ACTIVE, new Uint8Array([0x02]));
    this.assertRam(PHASE, new Uint8Array([0x03]));
    this.sim.setPtt();
    this.verifyRx();
  }
}

export class StackedStop extends StalledForeground {
  static override upstreamPatches: readonly string[] = UPSTREAM_RECOMMENDED;
  static override patches: readonly string[] = [
    ...StopProbe.patches,
    "menu-favorites",
    "shift-multi",
    "dual-tx-meter",
    "band-filters",
    "softkey-pages",
    "profiles",
    "data-wide-default",
  ];
}

export class StackedClear extends OneShotClear {
  static override upstreamPatches: readonly string[] = UPSTREAM_RECOMMENDED;
  static override patches: readonly string[] = [...StackedStop.patches, "atas-tune"];
}
