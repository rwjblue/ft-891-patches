/** No subscribers: compare the installed loop wrapper against stock. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

export class EmptyLifecycleBus extends RadioTestCase {
  static override readonly patches = ["lifecycle-bus"] as const;

  test_normal_loop_only_and_no_ui_changes(): void {
    const session = this.session;
    const [patched, panel] = session.buildStack(EmptyLifecycleBus.patches);
    assert.equal(Buffer.compare(panel, session.stockPanel), 0);
    // Compare the displaced JSR by target, without embedding vendor bytes.
    const stock = session.stockMain;
    assert.equal(stock[0x15ba], 0x5e);
    assert.equal((stock[0x15bb] << 16) | (stock[0x15bc] << 8) | stock[0x15bd], 0x2a86c);
    assert.equal(Buffer.compare(patched.subarray(0, 0x15ba), stock.subarray(0, 0x15ba)), 0);
    assert.equal(
      Buffer.compare(patched.subarray(0x15be, 0x48220), stock.subarray(0x15be, 0x48220)),
      0,
    );
    // Extended slots 8..15 at 0x58e40..0x58e60 remain erased (0xFF) with no subscribers.
    assert.equal(
      Buffer.compare(patched.subarray(0x58e40, 0x58e60), Buffer.alloc(32, 0xff)),
      0,
    );
    this.assertRam(0xff9090, new Uint8Array([0x01, 0x00]));

    const exercise = (): readonly [Uint8Array, Uint8Array, Uint8Array, Uint8Array] => {
      this.assertOnOperatingScreen();
      const lcd0 = Uint8Array.from(this.lcd());
      this.tap("F");
      this.assertInFlist();
      this.turnMulti(1);
      const lcd1 = Uint8Array.from(this.lcd());
      this.powerCycle();
      this.assertOnOperatingScreen();
      const lcd2 = Uint8Array.from(this.lcd());
      const fram = Uint8Array.from(this.sim.framBytes());
      return [lcd0, lcd1, lcd2, fram];
    };

    const observed = exercise();
    this.assertRam(0xff9090, new Uint8Array([0x01, 0x00]));
    this.restoreBaseline(session.bootSnapshot([], [])[0]);
    assert.deepEqual(observed, exercise());
  }
}
