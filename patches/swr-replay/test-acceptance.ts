/** A renderer without a tagged frame must delegate to stock. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

function toBytes(view: Uint8Array): Uint8Array {
  return new Uint8Array(view.buffer, view.byteOffset, view.byteLength);
}

export class ReplayIsolation extends RadioTestCase {
  static override readonly patches = ["swr-replay"] as const;

  test_only_renderer_and_layout_call_change(): void {
    const [rawMain, rawPanel] = this.session.buildStack(ReplayIsolation.patches);
    const main = toBytes(rawMain);
    const panel = toBytes(rawPanel);
    assert.deepEqual(main, toBytes(this.session.stockMain));
    const stock = toBytes(this.session.stockPanel);
    const start = 0x10200;
    const end = 0x1098a;
    assert.deepEqual(stock.subarray(start, end), new Uint8Array(end - start).fill(0xff));
    assert.notDeepEqual(panel.subarray(start, end), stock.subarray(start, end));
    assert.deepEqual(panel.subarray(0, 0x28f0), stock.subarray(0, 0x28f0));
    assert.deepEqual(panel.subarray(0x28f4, start), stock.subarray(0x28f4, start));
    assert.deepEqual(panel.subarray(end), stock.subarray(end));
  }

  test_boot_and_function_list_match_stock(): void {
    const state = (): readonly [Uint8Array, number, Uint8Array] => {
      const status = this.sim.status();
      assert.equal(status.txLed, false);
      assert.equal(this.dsp().txActive, false);
      return [this.lcd(), status.framWriteCount, this.sim.framBytes()];
    };

    const exercise = (): Array<readonly [Uint8Array, number, Uint8Array]> => {
      const states: Array<readonly [Uint8Array, number, Uint8Array]> = [];
      this.assertOnOperatingScreen();
      states.push(state());
      this.tap("F");
      this.assertInFlist();
      states.push(state());
      this.turnMulti(1);
      this.assertInFlist();
      states.push(state());
      this.powerCycle();
      this.assertOnOperatingScreen();
      states.push(state());
      return states;
    };

    const patched = exercise();
    const [stock] = this.session.bootSnapshot([], []);
    this.restoreBaseline(stock);
    assert.deepEqual(patched, exercise());
  }
}
