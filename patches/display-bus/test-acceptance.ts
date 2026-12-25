/** Stock MAIN/PANEL operating display with the Display Bus and no clients. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

export class EmptyDisplayBusAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["display-bus"] as const;

  test_empty_bus_preserves_stock_operating_frames(): void {
    const exercise = (): readonly [
      readonly [Uint8Array, Uint8Array],
      readonly [Uint8Array, Uint8Array],
      readonly [Uint8Array, Uint8Array],
      readonly [Uint8Array, Uint8Array],
      readonly [Uint8Array, number],
    ] => {
      this.cat("FA014200000;MD02;", { waitMs: 250 });
      const s0 = [
        Uint8Array.from(this.lcd()),
        Uint8Array.from(this.operatingPayload({ board: "panel" })),
      ] as const;
      this.turnVfo(2);
      const s1 = [
        Uint8Array.from(this.lcd()),
        Uint8Array.from(this.operatingPayload({ board: "panel" })),
      ] as const;
      this.ptt(true, { settleMs: 300 });
      const s2 = [
        Uint8Array.from(this.lcd()),
        Uint8Array.from(this.operatingPayload({ board: "panel" })),
      ] as const;
      this.ptt(false, { settleMs: 300 });
      const s3 = [
        Uint8Array.from(this.lcd()),
        Uint8Array.from(this.operatingPayload({ board: "panel" })),
      ] as const;
      this.assertWdtHealthy();
      const s4 = [
        Uint8Array.from(this.sim.framBytes()),
        this.sim.status().framWriteCount,
      ] as const;
      return [s0, s1, s2, s3, s4];
    };

    const patched = exercise();
    this.restoreBaseline(this.session.bootSnapshot()[0]);
    assert.deepEqual(patched, exercise());
  }
}
