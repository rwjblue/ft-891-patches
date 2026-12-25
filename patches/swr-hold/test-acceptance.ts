/** Indicated SWR, using only simulator ADC inputs and synthetic calibration. */

import assert from "node:assert/strict";
import { RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

const BASE = ["display-bus", "badge-bus", "swr-meter", "menu-bus", "swr-hold"] as const;
const STATE = 0xff8f44;

function rawBytes(...parts: ReadonlyArray<number | string>): Uint8Array {
  const out: number[] = [];
  for (const part of parts) {
    if (typeof part === "number") {
      out.push(part & 0xff);
    } else {
      for (let i = 0; i < part.length; i++) {
        out.push(part.charCodeAt(i) & 0xff);
      }
    }
  }
  return Uint8Array.from(out);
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

export class Hold extends RadioTestCase {
  static override patches: readonly string[] = BASE;

  protected prepare(): void {
    const cls = this.constructor as typeof Hold;
    const tag = `swr-hold-prepared:${cls.patches.join(",")}:${cls.upstreamPatches.join(",")}`;
    const snap = this.session.cachedSnapshot(tag, () => {
      // Set only the simulator's group 1..3 reverse scale to unity.
      const fram = Uint8Array.from(this.sim.framBytes());
      fram[0xe3] = 128;
      this.sim.loadFram(fram);
      this.powerCycle();
      this.advance(350);
      this.assertRam(0xff8c7b, new Uint8Array([0x80]));
      this.cat("FA014200000;MD02;", { waitMs: 400 });
      assert.equal(this.cat("FA;MD0;"), "FA014200000;MD02;");
      return this.sim.snapshot();
    });
    this.sim.restore(snap);
    this.session.armWdt(this.sim);
  }

  protected badges(): Uint8Array {
    return this.operatingPayload({ board: "panel" }).subarray(56, 100);
  }

  test_peak_between_frames_then_lower_and_empty(): void {
    this.prepare();
    const cases: readonly (readonly [number, number])[] = [
      [2, 0],
      [1, 1],
      [3, 2],
    ];
    for (const [ms, mode] of cases) {
      this.cat(`MS${ms};`);
      this.setMeters({ fwdPower: 128, revPower: 13 });
      this.ptt(true);
      assert.equal(this.operatingPayload({ board: "panel" })[12] & 7, mode, `mode=${mode}`);
      this.assertRam(STATE, new Uint8Array([0x01, 0x0c]));
      assert.equal(bytesIncludes(this.badges(), rawBytes("SWR")), false, `mode=${mode}`);
      this.setMeters({ fwdPower: 128, revPower: 27, settleMs: 15 });
      this.setMeters({ fwdPower: 128, revPower: 15 });
      this.assertRam(STATE, new Uint8Array([0x01, 0x0f]));
      this.ptt(false);
      assert.equal(
        bytesIncludes(this.badges(), rawBytes(0xc0, "SWR", 0xc0, "1.5")),
        true,
        `mode=${mode}`,
      );
    }
    this.ptt(true);
    this.ptt(false);
    assert.equal(bytesIncludes(this.badges(), rawBytes(0xc0, "SWR", 0xc0, "1.2")), true);
    this.setMeters({ fwdPower: 9, revPower: 0 });
    this.ptt(true);
    this.ptt(false);
    assert.equal(bytesIncludes(this.badges(), rawBytes("SWR")), false);
    this.assertWdtHealthy();
  }

  test_split_expiry_and_retune(): void {
    this.prepare();
    assert.equal(this.cat("FB014210000;ST1;ST;"), "ST1;");
    this.setMeters({ fwdPower: 128, revPower: 0 });
    this.ptt(true);
    this.ptt(false);
    assert.equal(bytesIncludes(this.badges(), rawBytes(0xc0, "SWR", 0xc0, "1.0")), true);
    assert.equal(bytesIncludes(this.badges(), rawBytes("SPL")), true);
    this.advance(9600);
    assert.equal(bytesIncludes(this.badges(), rawBytes("1.0")), true);
    this.advance(400);
    assert.equal(bytesIncludes(this.badges(), rawBytes("SWR")), false);
    this.ptt(true);
    this.ptt(false);
    assert.equal(bytesIncludes(this.badges(), rawBytes("1.0")), true);
    this.turnVfo(2);
    assert.equal(bytesIncludes(this.badges(), rawBytes("SWR")), false);
    this.assertWdtHealthy();
  }

  test_warning_keeps_priority_without_wrapping_the_peak(): void {
    this.prepare();
    this.setMeters({ fwdPower: 128, revPower: 128 });
    this.ptt(true, { settleMs: 500 });
    assert.notEqual(this.ram(0xff2013, 1)[0] & 0x10, 0);
    assert.equal(bytesIncludes(this.badges(), rawBytes(0xc0, "SWR")), false);
    this.assertRam(STATE, new Uint8Array([1, 99]));
    this.ptt(false, { settleMs: 500 });
    assert.equal(bytesIncludes(this.badges(), rawBytes(0xc0, "SWR", 0xc0, "9.9")), true);
    this.assertWdtHealthy();
  }

  test_erased_scale_cannot_wrap_to_perfect_match(): void {
    this.assertRam(0xff8c7b, new Uint8Array([0xff]));
    this.setMeters({ fwdPower: 100, revPower: 129 });
    this.ptt(true);
    this.assertRam(0xff243b, new Uint8Array([100, 129]));
    this.ptt(false);
    assert.equal(bytesIncludes(this.badges(), rawBytes("SWR")), false);
    this.assertRam(STATE, new Uint8Array(4));
  }

  test_menu_1908_off_3s_and_fram_persistence(): void {
    this.prepare();
    // Default 3 (10s)
    assert.equal(this.cat("EX1908;"), "EX19083;");
    assert.equal(this.cat("EX19085;"), "?;");

    // Set 1 (3s) via CAT -> persists across power cycle & expires after ~3 s
    assert.equal(this.cat("EX19081;"), "");
    assert.equal(this.cat("EX1908;"), "EX19081;");
    this.powerCycle();
    assert.equal(this.cat("EX1908;"), "EX19081;");
    this.cat("FA014200000;MD02;", { waitMs: 200 });
    this.setMeters({ fwdPower: 128, revPower: 0 });
    this.ptt(true);
    this.ptt(false);
    assert.equal(bytesIncludes(this.badges(), rawBytes(0xc0, "SWR", 0xc0, "1.0")), true);
    this.advance(2500);
    assert.equal(bytesIncludes(this.badges(), rawBytes("1.0")), true);
    this.advance(600);
    assert.equal(bytesIncludes(this.badges(), rawBytes("SWR")), false);

    // Set 0 (OFF) -> no badge appears after TX, and active badge clears immediately
    assert.equal(this.cat("EX19080;"), "");
    this.ptt(true);
    this.ptt(false);
    assert.equal(bytesIncludes(this.badges(), rawBytes("SWR")), false);
    this.assertWdtHealthy();
  }
}

export class StackedHold extends Hold {
  static override readonly patches: readonly string[] = [
    ...BASE,
    "key-bus",
    "softkey-pages",
    "dual-tx-meter",
  ];
  static override readonly upstreamPatches: readonly string[] = UPSTREAM_RECOMMENDED;
}
