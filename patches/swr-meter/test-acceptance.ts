/** The arithmetic provider alone must be unreachable from stock code. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

export class MeterIsolation extends RadioTestCase {
  static override readonly patches = ["swr-meter"] as const;

  test_only_erased_main_space_changes(): void {
    const [main, panel] = this.session.buildStack(MeterIsolation.patches);
    const stock = this.session.stockMain;
    const start = 0x48600;
    const end = 0x48668;

    assert.equal(Buffer.compare(panel, this.session.stockPanel), 0);
    assert.equal(
      Buffer.compare(stock.subarray(start, end), new Uint8Array(end - start).fill(0xff)),
      0,
    );
    assert.notEqual(
      Buffer.compare(main.subarray(start, end), stock.subarray(start, end)),
      0,
    );
    assert.equal(Buffer.compare(main.subarray(0, start), stock.subarray(0, start)), 0);
    assert.equal(Buffer.compare(main.subarray(end), stock.subarray(end)), 0);

    this.assertOnOperatingScreen();
    assert.equal(this.sim.status().txLed, false);
    assert.equal(this.dsp().txActive, false);
  }
}
