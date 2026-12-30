/** Exercise stock comparison, transport and PANEL rendering, not just RAM hints. */

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import {
  UPSTREAM_RECOMMENDED,
  RadioTestCase,
  applyRegionChecked,
  lcdRegionDiffCount,
  type AcceptanceSession,
  type ContractOverlaySpec,
} from "../../tools/acceptance.ts";
import { ROOT, binutilsDir, linkTarget, readSpec } from "../../tools/patchbuild.ts";

const BUS = ["display-bus", "badge-bus"] as const;
const PROBE = join(ROOT, "tests", "acceptance", "badge-probe", "fixture.toml");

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

function badgeBytes(attr: number, label: string): Uint8Array {
  return concatBytes(new Uint8Array([attr]), asciiBytes(label));
}

function containsBytes(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

export class EmptyBadgeBus extends RadioTestCase {
  static override readonly patches = BUS;

  test_empty_bus_matches_stock(): void {
    const exercise = (): Array<readonly [Uint8Array, Uint8Array] | readonly [Uint8Array, number]> => {
      const out: Array<readonly [Uint8Array, Uint8Array] | readonly [Uint8Array, number]> = [];
      this.cat("FA014200000;MD02;");
      for (const tx of [false, true, false]) {
        this.ptt(tx, { settleMs: 350 });
        out.push([Uint8Array.from(this.lcd()), Uint8Array.from(this.operatingPayload({ board: "panel" }))]);
      }
      this.assertWdtHealthy();
      out.push([Uint8Array.from(this.sim.framBytes()), this.sim.status().framWriteCount]);
      return out;
    };

    const frames = exercise();
    this.restoreBaseline(this.session.bootSnapshot()[0]);
    assert.deepEqual(frames, exercise());
  }
}

class BadgeProbeBase extends RadioTestCase {
  static override readonly patches: readonly string[] = [...BUS, "lifecycle-bus"];
  static override readonly contractOverlays: readonly ContractOverlaySpec[] = [
    {
      name: "badge-bus:probe",
      codeRanges: [[0x4df00, 0x4df58]],
      ramRanges: [[0xff8ffc, 0xff8ffd]],
      lifecycleSlot: 7,
      symbols: [[0x4df00, "_clock"]],
    },
  ];

  static override stackImages(
    this: typeof BadgeProbeBase,
    session: AcceptanceSession,
  ): readonly [Uint8Array, Uint8Array] {
    const [main, panel] = session.buildStack(this.patches, this.upstreamPatches);
    const image = Uint8Array.from(main);
    const written = new Uint8Array(main.length);
    const spec = readSpec(PROBE);
    const tmp = mkdtempSync(join(tmpdir(), "ft891-badge-probe-"));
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

  test_compact_then_upgrade_beside_split_and_lock(): void {
    for (const cmd of [
      "FA014200000;MD02;FB014210000;ST1;VX1;PR01;LK1;",
      "PA00;",
      "RA01;",
      "NA01;",
      "NB01;",
      "FS1;",
    ]) {
      assert.equal(this.cat(cmd), "");
    }
    this.advance(200);
    const base = this.operatingPayload({ board: "panel" });
    assert.deepEqual(
      base.subarray(60, 68),
      concatBytes(badgeBytes(0xc0, "VOX"), badgeBytes(0xc0, "PRC")),
    );
    assert.deepEqual(
      base.subarray(72, 100),
      concatBytes(
        badgeBytes(0xc0, "SPL"),
        badgeBytes(0xc0, "LCK"),
        badgeBytes(0xc0, "IPO"),
        badgeBytes(0xc0, "ATT"),
        badgeBytes(0xc0, "NAR"),
        badgeBytes(0xe0, "NB "),
        badgeBytes(0xc0, "FST"),
      ),
    );
    this.ptt(true, { settleMs: 300 });
    this.ptt(false, { settleMs: 250 });
    const compact = this.operatingPayload({ board: "panel" });
    assert.ok(containsBytes(compact.subarray(56, 76), badgeBytes(0xc0, "1.5")));
    assert.ok(!containsBytes(compact.subarray(56, 76), badgeBytes(0xc0, "SWR")));
    for (let off = 56; off < 100; off += 4) {
      if ((base[off] & 0x80) !== 0) {
        assert.deepEqual(compact.subarray(off, off + 4), base.subarray(off, off + 4));
      }
    }
    assert.equal(this.cat("NA00;"), "");
    assert.equal(this.cat("NB00;", { waitMs: 250 }), "");
    const expanded = this.operatingPayload({ board: "panel" });
    assert.deepEqual(
      expanded.subarray(88, 100),
      concatBytes(badgeBytes(0xc0, "SWR"), badgeBytes(0xc0, "1.5"), badgeBytes(0xc0, "FST")),
    );
    assert.ok(!containsBytes(expanded.subarray(56, 76), asciiBytes("1.5")));
    this.advance(900);
    assert.deepEqual(this.operatingPayload({ board: "panel" }).subarray(88, 96), new Uint8Array(8));
    this.assertWdtHealthy();
  }

  test_hidden_expiry_in_function_list(): void {
    this.cat("FA014200000;MD02;");
    this.ptt(true);
    this.ptt(false, { settleMs: 250 });
    assert.ok(containsBytes(this.operatingPayload({ board: "panel" }), badgeBytes(0xc0, "SWR")));
    this.tap("F");
    assert.equal(this.onOperatingScreen(), false);
    this.advance(1250);
    this.tap("CLAR");
    this.assertOnOperatingScreen();
    const shown = this.operatingPayload({ board: "panel" });
    assert.ok(!containsBytes(shown, badgeBytes(0xc0, "SWR")));
    assert.ok(!containsBytes(shown, badgeBytes(0xc0, "TST")));
    this.assertWdtHealthy();
  }

  test_two_requests_expire_on_stationary_screen(): void {
    this.cat("FA014200000;MD02;", { waitMs: 400 });
    this.ptt(true, { settleMs: 350 });
    assert.ok(!containsBytes(this.operatingPayload({ board: "panel" }), asciiBytes("TST")));
    this.ptt(false, { settleMs: 450 });
    const shown = this.operatingPayload({ board: "panel" });
    const pixels = this.lcd();
    assert.deepEqual(
      shown.subarray(88, 96),
      concatBytes(badgeBytes(0xc0, "SWR"), badgeBytes(0xc0, "1.5")),
    );
    assert.deepEqual(shown.subarray(84, 88), badgeBytes(0xc0, "TST"));
    this.advance(900);
    const cleared = this.operatingPayload({ board: "panel" });
    assert.deepEqual(cleared.subarray(84, 96), new Uint8Array(12));
    assert.deepEqual(
      concatBytes(shown.subarray(0, 84), shown.subarray(96, 182)),
      concatBytes(cleared.subarray(0, 84), cleared.subarray(96, 182)),
    );
    const after = this.lcd();
    const delta = lcdRegionDiffCount(pixels, after);
    assert.ok(delta > 0);
    const boxes: readonly (readonly [number, number, number, number])[] = [
      [141, 8, 19, 7],
      [141, 16, 19, 15],
    ];
    const boxDelta = boxes.reduce(
      (sum, box) => sum + lcdRegionDiffCount(pixels, after, { region: box }),
      0,
    );
    assert.equal(delta, boxDelta);
    this.assertWdtHealthy();
  }
}

export class BadgeProbe extends BadgeProbeBase {}

export class BadgeBusDocScreenshot extends RadioTestCase {
  static override readonly patches = [
    "display-bus",
    "badge-bus",
    "swr-meter",
    "menu-bus",
    "swr-hold",
    "us-60m-vfo",
  ] as const;

  testDocScreenshot(): void {
    // Unity reverse scale across band groups so fwd=128, rev=27 reads 1.5:1 on swr-hold.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0xdf] = 128;
    fram[0xe3] = 128;
    this.sim.loadFram(fram);
    this.powerCycle();
    this.cat("PC050;MD03;FA005358500;FS1;", { waitMs: 300 });
    this.setMeters({ smeter: 12, fwdPower: 128, revPower: 27, settleMs: 800 });
    this.ptt(true, { data: true, settleMs: 300 });
    this.ptt(false, { data: true, settleMs: 500 });
    const shown = this.operatingPayload({ board: "panel" }).subarray(56, 100);
    assert.ok(containsBytes(shown, badgeBytes(0x80, "SWR")));
    assert.ok(containsBytes(shown, badgeBytes(0x80, "1.5")));
    assert.ok(containsBytes(shown, badgeBytes(0xc0, "60M")));
    assert.ok(containsBytes(shown, badgeBytes(0xe0, "9W ")));
    assert.ok(containsBytes(shown, badgeBytes(0xc0, "FST")));
    this.captureScreenshot("badge-bus");
  }
}

export class StackedBadgeProbe extends BadgeProbeBase {
  static override readonly patches = [
    ...BadgeProbeBase.patches,
    "key-bus",
    "softkey-pages",
    "menu-bus",
    "dual-tx-meter",
  ] as const;
  static override readonly upstreamPatches = UPSTREAM_RECOMMENDED;
}
