/** Dual-MCU RadioSim acceptance tests for patches/cessb MAIN Menu 19-13 / EX1913 toggle. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_CESSB_RAM_MAGIC = 0xff958c; // 0x4345 ('CE')
const MAIN_CESSB_ENABLED = 0xff958e; // 1 = CESSB ON, 0 = Stock PROC
const FRAM_CESSB_BASE = 0x5b7c; // [0xAA, enabled 0|1]
const CESSB_FRAM_MAGIC = 0xaa;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

export class CessbMenuToggleAcceptance extends RadioTestCase {
  static override readonly patches = ["menu-bus", "cessb"] as const;

  #enterUsbTx(options: { procOn: boolean; procLevel?: number }): void {
    const procLevel = options.procLevel ?? 50;
    this.cat("FA014200000;");
    this.cat("MD02;"); // USB
    this.cat(`PL${String(procLevel).padStart(3, "0")};`);
    this.cat(options.procOn ? "PR01;" : "PR00;");
    this.cat("TX1;");
    this.advance(120);
  }

  #exitTx(): void {
    this.cat("TX0;");
    this.advance(80);
  }

  test_fresh_boot_default_cat_ex1913_and_0x56_bit14_signaling(): void {
    // Fresh boot defaults ON without writing FRAM until first change.
    assert.equal(this.cat("EX1913;"), "EX19131;");
    this.assertRam(MAIN_CESSB_RAM_MAGIC, new Uint8Array([0x43, 0x45]));
    this.assertRam(MAIN_CESSB_ENABLED, new Uint8Array([0x01]));
    this.assertFram(FRAM_CESSB_BASE, new Uint8Array([0xff, 0xff]));

    // 1. USB TX with PROC ON (50) and 19-13 CESSB = ON -> bit 14 == 0, non-zero level.
    this.#enterUsbTx({ procOn: true, procLevel: 50 });
    const txOn = this.sim.dspSummary().txProcLevel;
    assert.ok((txOn & 0x0fff) > 0);
    assert.equal(txOn & 0xc000, 0x0000);

    // 2. Live mid-TX toggle OFF via CAT EX19130; -> invalidates 0xFF2E98 and pushes bit 14 = 1.
    assert.equal(this.cat("EX19130;"), "");
    assert.equal(this.cat("EX1913;"), "EX19130;");
    this.assertFram(FRAM_CESSB_BASE, new Uint8Array([CESSB_FRAM_MAGIC, 0]));
    this.waitUntil(() => this.sim.dspSummary().txProcLevel === (0x4000 | txOn), {
      timeoutMs: 500,
      pollMs: 20,
      description: "live mid-TX 0x56 bit-14 bypass word",
    });

    // 3. Live mid-TX toggle back ON via CAT EX19131; -> clears bit 14 immediately.
    assert.equal(this.cat("EX19131;"), "");
    assert.equal(this.cat("EX1913;"), "EX19131;");
    this.assertFram(FRAM_CESSB_BASE, new Uint8Array([CESSB_FRAM_MAGIC, 1]));
    this.waitUntil(() => this.sim.dspSummary().txProcLevel === txOn, {
      timeoutMs: 500,
      pollMs: 20,
      description: "live mid-TX 0x56 CESSB re-enable word",
    });
    this.#exitTx();

    // 4. With 19-13 CESSB = OFF and PROC OFF -> 0x56 MUST remain exact 0x1000 (never 0x5000).
    assert.equal(this.cat("EX19130;"), "");
    this.#enterUsbTx({ procOn: false, procLevel: 50 });
    this.waitUntil(() => this.sim.dspSummary().txProcLevel === 0x1000, {
      timeoutMs: 500,
      pollMs: 20,
      description: "PROC OFF preserves exact 0x1000 stock limiter word",
    });
    this.#exitTx();
    this.assertWdtHealthy();
  }

  test_menu_19_13_ui_toggle_and_fram_persistence_across_reboot(): void {
    // Position stock Menu cursor at 18-03 (0x9E) so +1 turn lands on 19-13 CESSB.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e;
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();

    this.longHold("F", { holdMs: 1250 });
    this.turnMulti(1); // 19-13 CESSB (only Menu 19 item installed here)
    const row = this.ram(0xff8cd7, 1)[0];
    const raw = this.panelRam(0xff2a8c + row * 50, 50);
    assert.deepEqual(raw.subarray(0, 5), asciiBytes("19-13"));
    assert.deepEqual(raw.subarray(5, 15), asciiBytes("MODS      "));
    assert.deepEqual(raw.subarray(15, 30), asciiBytes("CESSB          "));
    assert.deepEqual(raw.subarray(35, 45), asciiBytes("ON        "));

    // Toggle ON -> OFF via MULTI, save, exit Menu, and verify persistence across power cycle.
    this.tap("MULTI");
    this.turnMulti(-1);
    assert.deepEqual(this.panelRam(0xff2a8c + row * 50 + 35, 10), asciiBytes("OFF       "));
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();

    this.powerCycle();
    assert.equal(this.cat("EX1913;"), "EX19130;");
    this.assertRam(MAIN_CESSB_ENABLED, new Uint8Array([0x00]));
    this.assertFram(FRAM_CESSB_BASE, new Uint8Array([CESSB_FRAM_MAGIC, 0]));

    // Verify persisted OFF sends bit 14 = 1 on first TX after cold boot.
    this.#enterUsbTx({ procOn: true, procLevel: 50 });
    const txOff = this.sim.dspSummary().txProcLevel;
    assert.ok((txOff & 0x0fff) > 0);
    assert.equal(txOff & 0xc000, 0x4000);
    this.#exitTx();
    this.assertWdtHealthy();
  }
}
