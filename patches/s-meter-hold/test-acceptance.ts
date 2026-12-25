/** Run the normal FM ADC and SSB DSP meter paths through MAIN and PANEL. */

import assert from "node:assert/strict";
import { RadioTestCase, UPSTREAM_RECOMMENDED } from "../../tools/acceptance.ts";

const BASE = ["display-bus", "badge-bus", "menu-bus", "s-meter-hold"] as const;
const STATE = 0xff8f50;

function latin1Bytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "latin1"));
}

function bytesContains(haystack: Uint8Array, needle: Uint8Array): boolean {
  return Buffer.from(haystack.buffer, haystack.byteOffset, haystack.byteLength).includes(
    Buffer.from(needle.buffer, needle.byteOffset, needle.byteLength),
  );
}

export class ReceivePeak extends RadioTestCase {
  static override readonly patches: readonly string[] = BASE;

  protected badges(): Uint8Array {
    return this.operatingPayload({ board: "panel" }).subarray(56, 100);
  }

  test_fm_rolling_window_and_frozen_deadline(): void {
    this.cat("FA014200000;MD04;");
    this.setMeters({ smeter: 100, settleMs: 350 });
    this.setMeters({ smeter: 148, settleMs: 250 });
    this.setMeters({ smeter: 100, settleMs: 4800 });
    assert.equal(bytesContains(this.badges(), latin1Bytes("PK ")), false);
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("\xe0S9 \xc0+10")), true);
    this.setMeters({ smeter: 0, settleMs: 4600 });
    assert.equal(bytesContains(this.badges(), latin1Bytes("\xe0S9 \xc0+10")), true);
    this.advance(400);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+10")), false);
    this.ptt(false);
    this.setMeters({ smeter: 148, settleMs: 250 });
    this.setMeters({ smeter: 100, settleMs: 5200 });
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("\xe0PK \xe0S7 ")), true);
    this.ptt(false);
    assert.equal(bytesContains(this.badges(), latin1Bytes("PK ")), false);
    this.assertWdtHealthy();
  }

  test_ssb_split_and_recovery(): void {
    this.cat("FA014200000;MD02;FB014210000;ST1;");
    this.setMeters({ smeter: 32, settleMs: 300 });
    this.assertRam(0xff2446, new Uint8Array([0xff]));
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("\xe0S9 \xc0+60")), true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("SPL")), true);
    this.ptt(false, { settleMs: 60 });
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+60")), false);
    this.assertRam(STATE + 10, new Uint8Array([0]));
    this.ptt(false);
    this.assertWdtHealthy();
  }

  test_retune_and_mode_change_discard_old_peak(): void {
    this.cat("FA014200000;MD02;");
    this.setMeters({ smeter: 32, settleMs: 500 });
    this.cat("MD04;");
    this.setMeters({ smeter: 0, settleMs: 300 });
    this.turnVfo(5, { settleMs: 350 });
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("\xe0PK \xe0S0 ")), true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+60")), false);
    this.assertWdtHealthy();
  }

  test_menu_1909_off_3s_and_fram_persistence(): void {
    // Default 2 (5s)
    assert.equal(this.cat("EX1909;"), "EX19092;");
    assert.equal(this.cat("EX19094;"), "?;");

    // Set 1 (3s) -> persists across power cycle and expires after ~3 s during TX
    assert.equal(this.cat("EX19091;"), "");
    this.powerCycle();
    assert.equal(this.cat("EX1909;"), "EX19091;");
    this.cat("FA014200000;MD02;", { waitMs: 150 });
    this.setMeters({ smeter: 32, settleMs: 300 });
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("\xe0S9 \xc0+60")), true);
    this.advance(2500);
    assert.equal(bytesContains(this.badges(), latin1Bytes("\xe0S9 \xc0+60")), true);
    this.advance(600);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+60")), false);
    this.ptt(false);

    // Set 0 (OFF) -> no TX badge
    assert.equal(this.cat("EX19090;"), "");
    this.setMeters({ smeter: 32, settleMs: 300 });
    this.ptt(true);
    assert.equal(bytesContains(this.badges(), latin1Bytes("+60")), false);
    assert.equal(bytesContains(this.badges(), latin1Bytes("PK ")), false);
    this.ptt(false);
    this.assertWdtHealthy();
  }
}

export class StackedReceivePeak extends ReceivePeak {
  static override readonly patches: readonly string[] = [
    ...BASE,
    "key-bus",
    "softkey-pages",
    "dual-tx-meter",
  ];
  static override readonly upstreamPatches: readonly string[] = UPSTREAM_RECOMMENDED;
}
