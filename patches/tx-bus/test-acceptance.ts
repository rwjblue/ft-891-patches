/** Without a client the bus must not request TX or cap stock PTT. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

export class TxBusAlone extends RadioTestCase {
  static override readonly patches = ["tx-bus"] as const;

  test_stock_ptt_without_client(): void {
    const exercise = (): Array<readonly [Uint8Array, Uint8Array, string, Uint8Array]> => {
      let established = false;
      for (let i = 0; i < 5; i++) {
        this.cat("MD02;", { waitMs: 150 });
        this.cat("FA014200000;", { waitMs: 150 });
        this.cat("PC050;", { waitMs: 150 });
        if (this.cat("FA;MD0;PC;") === "FA014200000;MD02;PC050;") {
          established = true;
          break;
        }
      }
      if (!established) {
        assert.fail("Could not establish FA014200000;MD02;PC050;");
      }

      const samples: Array<readonly [Uint8Array, Uint8Array, string, Uint8Array]> = [];
      for (const active of [false, true, false]) {
        this.ptt(active, { settleMs: 400 });
        this.assertRam(0xff9034, new Uint8Array([0]));
        assert.equal(Boolean(this.sim.mainIoShadow(0xfffba4) & 4), active);
        assert.equal(this.dsp().txActive, active);
        this.assertWdtHealthy();
        samples.push([
          Uint8Array.from(this.ram(0xff2401, 3)),
          Uint8Array.from(this.lcd()),
          this.cat("PC;"),
          Uint8Array.from(this.sim.framBytes()),
        ]);
      }
      return samples;
    };

    const observed = exercise();
    this.restoreBaseline(this.session.bootSnapshot([], [])[0]);
    assert.deepEqual(observed, exercise());
  }
}
