/** Dual-MCU RadioSim acceptance tests for patches/spectral-dnr MAIN Menu 19-16 / EX1916 toggle. */

import assert from "node:assert/strict";
import { RadioTestCase } from "../../tools/acceptance.ts";

const MAIN_SDNR_RAM_MAGIC = 0xff9640; // 0x5344 ('SD')
const MAIN_SDNR_ENABLED = 0xff9642; // 0 = YAESU, 1 = SPECTRAL
const FRAM_SDNR_BASE = 0x5ec4; // [0xAA, enabled 0|1]
const SDNR_FRAM_MAGIC = 0xaa;

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

export class SpectralDnrMenuToggleAcceptance extends RadioTestCase {
  static override readonly patches = ["menu-bus", "spectral-dnr"] as const;

  #lastOp(op: number): { op: number; arg: number } | undefined {
    const log = this.sim.dspLog?.(128) ?? [];
    for (let i = log.length - 1; i >= 0; i--) {
      if (log[i].op === op) return { op: log[i].op, arg: log[i].arg };
    }
    return undefined;
  }

  test_fresh_boot_default_cat_ex1916_and_0x48_signaling(): void {
    // Fresh boot defaults SPECTRAL (1) without writing FRAM until first change.
    assert.equal(this.cat("EX1916;"), "EX19161;");
    this.assertRam(MAIN_SDNR_RAM_MAGIC, new Uint8Array([0x53, 0x44]));
    this.assertRam(MAIN_SDNR_ENABLED, new Uint8Array([0x01]));
    this.assertFram(FRAM_SDNR_BASE, new Uint8Array([0xff, 0xff]));

    // 1. Enable USB RX + DNR ON level 6 -> pushes 0x48 = 1 before 0x45 = 6.
    this.cat("MD02;"); // USB
    this.cat("RL006;");
    this.cat("NR01;");
    this.waitUntil(
      () => this.#lastOp(0x48)?.arg === 1 && this.#lastOp(0x45)?.arg === 6,
      {
        timeoutMs: 500,
        pollMs: 20,
        description: "initial DSP 0x48=1 (SPECTRAL) + 0x45=6 sync",
      },
    );

    // 2. Live toggle to YAESU via CAT EX19160; -> persists FRAM and pushes 0x48 = 0 immediately.
    assert.equal(this.cat("EX19160;"), "");
    assert.equal(this.cat("EX1916;"), "EX19160;");
    this.assertFram(FRAM_SDNR_BASE, new Uint8Array([SDNR_FRAM_MAGIC, 0]));
    this.waitUntil(() => this.#lastOp(0x48)?.arg === 0, {
      timeoutMs: 500,
      pollMs: 20,
      description: "live CAT EX19160 pushes DSP opcode 0x48 = 0 (YAESU)",
    });

    // 3. Live toggle back to SPECTRAL via CAT EX19161; -> pushes 0x48 = 1 immediately.
    assert.equal(this.cat("EX19161;"), "");
    assert.equal(this.cat("EX1916;"), "EX19161;");
    this.assertFram(FRAM_SDNR_BASE, new Uint8Array([SDNR_FRAM_MAGIC, 1]));
    this.waitUntil(() => this.#lastOp(0x48)?.arg === 1, {
      timeoutMs: 500,
      pollMs: 20,
      description: "live CAT EX19161 pushes DSP opcode 0x48 = 1 (SPECTRAL)",
    });

    // Verify initial cold-boot sync sent 0x48=1 immediately before 0x45=6,
    // followed by live EX19160 -> 0x48=0 and EX19161 -> 0x48=1.
    const ops48 = (this.sim.dspLog?.(64) ?? []).filter(c => c.op === 0x48);
    assert.ok(ops48.length >= 3);
    const last3 = ops48.slice(-3).map(c => c.arg);
    assert.deepEqual(last3, [1, 0, 1]);

    this.assertWdtHealthy();
  }

  test_menu_19_16_ui_toggle_and_fram_persistence_across_reboot(): void {
    // Position stock Menu cursor at 18-03 (0x9E) so +1 turn lands on 19-16 DNR TYPE.
    const fram = Uint8Array.from(this.sim.framBytes());
    fram[0x0156] = 0x9e;
    fram[0x0157] = 3;
    this.sim.loadFram(fram);
    this.powerCycle();

    this.longHold("F", { holdMs: 1250 });
    this.turnMulti(1); // 19-16 DNR TYPE (only Menu 19 item installed here)
    const row = this.ram(0xff8cd7, 1)[0];
    const raw = this.panelRam(0xff2a8c + row * 50, 50);
    assert.deepEqual(raw.subarray(0, 5), asciiBytes("19-16"));
    assert.deepEqual(raw.subarray(5, 15), asciiBytes("MODS      "));
    assert.deepEqual(raw.subarray(15, 30), asciiBytes("DNR TYPE       "));
    assert.deepEqual(raw.subarray(35, 45), asciiBytes("SPECTRAL  "));

    // Toggle SPECTRAL -> YAESU via MULTI, save, exit Menu, and verify persistence across reboot.
    this.tap("MULTI");
    this.turnMulti(-1);
    assert.deepEqual(this.panelRam(0xff2a8c + row * 50 + 35, 10), asciiBytes("YAESU     "));
    this.tap("MULTI");
    this.tap("F");
    this.assertOnOperatingScreen();

    this.powerCycle();
    assert.equal(this.cat("EX1916;"), "EX19160;");
    this.assertRam(MAIN_SDNR_ENABLED, new Uint8Array([0x00]));
    this.assertFram(FRAM_SDNR_BASE, new Uint8Array([SDNR_FRAM_MAGIC, 0]));

    // Persisted YAESU sends 0x48 = 0 on first DNR sync after cold boot.
    this.cat("MD02;");
    this.cat("RL006;");
    this.cat("NR01;");
    this.waitUntil(
      () => this.#lastOp(0x48)?.arg === 0 && this.#lastOp(0x45)?.arg === 6,
      {
        timeoutMs: 500,
        pollMs: 20,
        description: "persisted YAESU pushes 0x48 = 0 on first cold-boot DNR sync",
      },
    );
    this.assertWdtHealthy();
  }
}
