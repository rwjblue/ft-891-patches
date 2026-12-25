/** Exercise actual installed entry addresses with an in-memory test subscriber. */

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  RadioTestCase,
  type AcceptanceSession,
  type ContractOverlaySpec,
} from "../../tools/acceptance.ts";
import {
  binutilsDir,
  linkTarget,
  readSpec,
  type Place,
  type Ptr,
  type Target,
} from "../../tools/patchbuild.ts";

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

export class ScratchBus extends RadioTestCase {
  static override readonly patches = ["lifecycle-bus", "scratch-bus"] as const;

  test_no_implicit_consumer(): void {
    this.assertOnOperatingScreen();
    const before = this.sim.framBytes();
    this.advance(500);
    const expected = new Uint8Array(6 + 2 + 96);
    expected[6] = 0x01;
    this.assertRam(0xff9094, expected);
    assert.deepEqual(this.sim.framBytes(), before);
  }
}

export class SyntheticLease extends RadioTestCase {
  static readonly existing = [
    "key-bus",
    "display-bus",
    "menu-favorites",
    "softkey-pages",
    "shift-multi",
    "lifecycle-bus",
    "function-pages",
    "profiles",
    "tx-bus",
    "swr-meter",
    "quick-tune",
    "menu-bus",
    "atas-tune",
  ] as const;

  static override readonly patches = [...SyntheticLease.existing, "scratch-bus"] as const;

  static override readonly contractOverlays: readonly ContractOverlaySpec[] = [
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

  static override stackImages(session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(SyntheticLease.patches);
    const image = Uint8Array.from(main);
    const root = import.meta.dirname;
    const provider = readSpec(join(root, "patch.toml")).targets.main;
    const probePlace: Place = {
      address: 0x48800,
      sources: ["probe.s"],
      headers: [],
      over: "erased",
      size: null,
    };
    const probePtr: Ptr = {
      address: 0x48204,
      symbol: "_probe",
      over: "erased",
      expect: null,
    };
    const probe: Target = {
      ...provider,
      places: [probePlace],
      ptrs: [probePtr],
    };
    const tmpDir = mkdtempSync(join(tmpdir(), "scratch-bus-probe-"));
    try {
      for (const r of linkTarget(probe, root, binutilsDir(), null, join(tmpDir, "probe"))) {
        const span = image.subarray(r.address, r.address + r.data.length);
        for (let i = 0; i < span.length; i++) {
          if (span[i] !== 0xff) {
            throw new Error("test subscriber collision");
          }
        }
        image.set(r.data, r.address);
      }
    } finally {
      rmSync(tmpDir, { recursive: true, force: true });
    }
    return [image, panel];
  }

  test_existing_ui_and_persistence(): void {
    const exercise = (): Uint8Array[] => {
      const out: Uint8Array[] = [];
      out.push(this.lcd());
      this.tap("F");
      this.assertInFlist();
      this.turnMulti(1);
      out.push(this.lcd());
      this.tap("F"); // next function page
      this.assertInFlist();
      out.push(this.lcd());
      out.push(this.sim.framBytes());
      return out;
    };

    const observed = exercise();
    this.assertRam(0xff909c, new Uint8Array(96).fill(0xa5));
    this.restoreBaseline(this.session.bootSnapshot(SyntheticLease.existing)[0]);
    assert.deepEqual(observed, exercise());
  }

  test_order_timeout_cancel_and_restart(): void {
    for (let i = 0; i < 2; i++) {
      this.assertOnOperatingScreen();
      assert.equal(this.sim.status().txLed, false);
      this.assertRam(0xff90fc, new Uint8Array([0x01, 0x04])); // one INIT, probe complete
      this.assertRam(0xff9094, u32Be(0x301));
      this.assertRam(0xff909a, new Uint8Array([0x02, 0x00]));
      this.assertRam(0xff909c, new Uint8Array(96).fill(0xa5));
      const start = readU16Be(this.ram(0xff90fe, 2));
      this.advance(1000);
      const ticks = readU16Be(this.ram(0xff90fe, 2)) - start;
      assert.ok(ticks >= 95 && ticks <= 105, `ticks=${ticks}`);
      this.tap("F");
      this.assertInFlist();
      this.turnMulti(1);
      this.assertRam(0xff909c, new Uint8Array(96).fill(0xa5));
      this.powerCycle();
    }
  }
}
