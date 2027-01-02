/** Tri-MCU RadioSim + native C674x DSP acceptance tests for patches/cw-filter-600-700. */

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import {
  AcceptanceConfigError,
  AcceptanceTestCase,
  RadioTestCase,
  getActiveSession,
} from "../../tools/acceptance.ts";
import {
  composeDspDat,
  decodeDspL2Image,
  linkDspTarget,
  type DspPatchDocumentInput,
} from "../../tools/c674x/index.ts";
import { ROOT, patchDocument, readSpec, toDspTargetSpec } from "../../tools/patchbuild.ts";
import { buildC674xCall } from "../../tools/radiosim.ts";

const MAIN_CW_NORMAL_WIDTH_CODE = 0xff208b;
const MAIN_CW_NARROW_WIDTH_CODE = 0xff208a;
const MAIN_CW_LAST_QUEUED_WIDTH = 0xff2d4c;
const PANEL_OP_OVERLAY_FLAGS = 0xff2962; // bit 5 = DSP popup active
const PANEL_OP_DSP_POPUP_KIND = 0xff2963; // 1 = WIDTH
const PANEL_OP_DSP_POPUP_VAL = 0xff2964; // big-endian u16 Hz rendered by stock PANEL

function floatToU32Hex(val: number): string {
  const buf = new ArrayBuffer(4);
  new DataView(buf).setFloat32(0, val, true);
  return "0x" + new DataView(buf).getUint32(0, true).toString(16).padStart(8, "0");
}

function u32HexToFloat(hex: string): number {
  const buf = new ArrayBuffer(4);
  new DataView(buf).setUint32(0, Number.parseInt(hex, 16) >>> 0, true);
  return new DataView(buf).getFloat32(0, true);
}

function runC674xScript(
  runner: string,
  l2Path: string,
  cmds: readonly string[],
): Array<Record<string, unknown>> {
  const res = spawnSync(runner, [l2Path], {
    input: cmds.join("\n") + "\n",
    encoding: "utf8",
    maxBuffer: 64 * 1024 * 1024,
  });
  assert.equal(res.status, 0, `c674x-call failed (rc=${res.status}): ${res.stderr || res.stdout}`);
  return res.stdout
    .trim()
    .split("\n")
    .filter(Boolean)
    .map(line => JSON.parse(line) as Record<string, unknown>);
}

export class CwFilter600700MainAcceptance extends RadioTestCase {
  static override readonly patches = ["cw-filter-600-700"] as const;

  #lastDspOp(op: number): number | undefined {
    const log = this.sim.dspLog?.(256) ?? [];
    for (let i = log.length - 1; i >= 0; i--) {
      if (log[i].op === op) return log[i].arg;
    }
    return undefined;
  }

  #enterCwWidthAdjust(): void {
    // Switch to CW-U, ensure NAR off (normal bank), enable WDH at 500 Hz via stock CAT SH0110;
    assert.equal(this.cat("MD03;"), "");
    assert.equal(this.cat("NA00;"), "");
    assert.equal(this.cat("SH0110;"), "");
    assert.equal(this.cat("SH0;"), "SH0110;");
    this.waitUntil(() => this.#lastDspOp(0x34) === 9, {
      timeoutMs: 600,
      pollMs: 20,
      description: "DSP opcode 0x34 receives code 9 (500 Hz)",
    });
  }

  #assertPanelWidthPopup(expectedHz: number): void {
    const flags = this.panelRam(PANEL_OP_OVERLAY_FLAGS, 1)[0];
    const kind = this.panelRam(PANEL_OP_DSP_POPUP_KIND, 1)[0];
    const valBytes = this.panelRam(PANEL_OP_DSP_POPUP_VAL, 2);
    const hz = (valBytes[0] << 8) | valBytes[1];
    assert.ok(
      (flags & 0x20) !== 0,
      `expected PANEL DSP popup flag (bit 5) active, got flags=0x${flags.toString(16)}\n${this.formatScreenDebug()}`,
    );
    assert.equal(
      kind,
      1,
      `expected PANEL DSP popup kind=1 (WIDTH), got ${kind}\n${this.formatScreenDebug()}`,
    );
    assert.equal(
      hz,
      expectedHz,
      `expected PANEL WIDTH popup ${expectedHz} Hz, got ${hz} Hz\n${this.formatScreenDebug()}`,
    );
  }

  #focusWidthOnSoftkeyA(): void {
    // Bind WDH (F-LIST FUNCTION-1 index 10) to softkey A so tapping A focuses WDH on the operating screen.
    this.tap("F", { settleMs: 180 });
    this.assertInFlist();
    this.turnMulti(10);
    this.longHold("A", { holdMs: 1300, settleMs: 250 });
    this.assertOnOperatingScreen();
    this.assertSoftkey(0, "WDH", { board: "panel" });
    // Tap A to focus WIDTH (if already ON from SH0110;, tapping A toggles OFF -> tap again to turn ON & focus)
    this.tap("A", { settleMs: 180 });
    if (this.cat("SH0;").startsWith("SH00")) {
      this.tap("A", { settleMs: 180 });
    }
    // Re-seed 500 Hz while MULTI is focused on WIDTH
    assert.equal(this.cat("SH0110;"), "");
    assert.equal(this.ram(MAIN_CW_NORMAL_WIDTH_CODE)[0] & 0x1f, 9);
  }

  test_multi_step_sequence_and_panel_display(): void {
    this.#enterCwWidthAdjust();
    this.#focusWidthOnSoftkeyA();

    // Step CW through 500 -> 600 -> 700 -> 800 -> 1200 Hz, checking PANEL WIDTH popup, LCD redraw, & DSP 0x34!
    const forwardExpected: ReadonlyArray<[number, string, number]> = [
      [17, "SH0118;", 600],
      [18, "SH0119;", 700],
      [10, "SH0111;", 800],
      [11, "SH0112;", 1200],
    ];
    for (const [code, shResp, expectedHz] of forwardExpected) {
      const beforeLcd = this.lcd().slice();
      this.turnMulti(1);
      assert.equal(this.ram(MAIN_CW_NORMAL_WIDTH_CODE)[0] & 0x1f, code);
      assert.equal(this.cat("SH0;"), shResp);
      this.#assertPanelWidthPopup(expectedHz);
      this.assertLcdChanged(beforeLcd, { minDiffPixels: 8 });
      this.waitUntil(() => this.#lastDspOp(0x34) === code, {
        timeoutMs: 600,
        pollMs: 20,
        description: `DSP 0x34 receives code ${code} (${expectedHz} Hz)`,
      });
      assert.equal(this.ram(MAIN_CW_LAST_QUEUED_WIDTH)[0], code);
    }

    // Step CCW back through 800 -> 700 -> 600 -> 500 -> clamped at 500 Hz
    const reverseExpected: ReadonlyArray<[number, string, number, boolean]> = [
      [10, "SH0111;", 800, true],
      [18, "SH0119;", 700, true],
      [17, "SH0118;", 600, true],
      [9, "SH0110;", 500, true],
      [9, "SH0110;", 500, false], // clamped at 500 Hz
    ];
    for (const [code, shResp, expectedHz, expectLcdChange] of reverseExpected) {
      const beforeLcd = this.lcd().slice();
      this.turnMulti(-1);
      assert.equal(this.ram(MAIN_CW_NORMAL_WIDTH_CODE)[0] & 0x1f, code);
      assert.equal(this.cat("SH0;"), shResp);
      this.#assertPanelWidthPopup(expectedHz);
      if (expectLcdChange) {
        this.assertLcdChanged(beforeLcd, { minDiffPixels: 8 });
      }
    }

    // Step back to 600 Hz via MULTI (which flushes FRAM immediately) and verify power-cycle persistence!
    this.turnMulti(1);
    assert.equal(this.cat("SH0;"), "SH0118;");
    this.#assertPanelWidthPopup(600);
    this.powerCycle();
    assert.equal(this.cat("SH0;"), "SH0118;");
    assert.equal(this.ram(MAIN_CW_NORMAL_WIDTH_CODE)[0] & 0x1f, 17);
    this.waitUntil(() => this.#lastDspOp(0x34) === 17, {
      timeoutMs: 800,
      pollMs: 20,
      description: "Reboot restores DSP 0x34 code 17 (600 Hz)",
    });
    this.assertWdtHealthy();
  }

  testDocScreenshot(): void {
    this.#enterCwWidthAdjust();
    this.#focusWidthOnSoftkeyA();

    // Step to 600 Hz, then 700 Hz, then back to 500 Hz so every frame has the live WIDTH popup open.
    this.turnMulti(1);
    this.#assertPanelWidthPopup(600);
    const fb600 = Uint8Array.from(this.lcd());

    this.turnMulti(1);
    this.#assertPanelWidthPopup(700);
    const fb700 = Uint8Array.from(this.lcd());

    this.turnMulti(-2);
    this.#assertPanelWidthPopup(500);
    const fb500 = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("cw-filter-600-700", [
      { fb: fb500, label: "500 Hz (stock)" },
      { fb: fb600, label: "600 Hz (new)" },
      { fb: fb700, label: "700 Hz (new)" },
    ]);
  }

  test_cat_sh0_extended_and_stock_parity_and_narrow_bank(): void {
    assert.equal(this.cat("MD03;"), ""); // CW-U
    assert.equal(this.cat("NA00;"), ""); // Normal bank

    // Extended CAT write + readback round-trip
    assert.equal(this.cat("SH0118;"), "");
    assert.equal(this.cat("SH0;"), "SH0118;");
    this.waitUntil(() => this.#lastDspOp(0x34) === 17, {
      timeoutMs: 600,
      pollMs: 20,
      description: "CAT SH0118; queues DSP 0x34 code 17 (600 Hz)",
    });

    assert.equal(this.cat("SH0119;"), "");
    assert.equal(this.cat("SH0;"), "SH0119;");
    this.waitUntil(() => this.#lastDspOp(0x34) === 18, {
      timeoutMs: 600,
      pollMs: 20,
      description: "CAT SH0119; queues DSP 0x34 code 18 (700 Hz)",
    });

    // Out-of-range CAT write rejected and preserves 700 Hz
    assert.equal(this.cat("SH0120;"), "?;");
    assert.equal(this.cat("SH0105;"), "?;"); // narrow-only index rejected in normal bank
    assert.equal(this.cat("SH0;"), "SH0119;");

    // Toggle NAR ON: narrow bank stays strictly stock (0..9) and preserves normal 700 Hz
    assert.equal(this.cat("NA01;"), "");
    assert.equal(this.cat("SH0118;"), "?;");
    assert.equal(this.cat("SH0119;"), "?;");
    assert.equal(this.cat("SH0105;"), ""); // 250 Hz narrow
    assert.equal(this.cat("SH0;"), "SH0105;");
    assert.equal(this.ram(MAIN_CW_NARROW_WIDTH_CODE)[0] & 0x1f, 4);

    // Toggle NAR OFF: saved 700 Hz (code 18) returns immediately
    assert.equal(this.cat("NA00;"), "");
    assert.equal(this.cat("SH0;"), "SH0119;");
    this.waitUntil(() => this.#lastDspOp(0x34) === 18, {
      timeoutMs: 600,
      pollMs: 20,
      description: "Returning from NAR restores DSP 0x34 code 18 (700 Hz)",
    });

    // CW-U -> USB -> CW-U and CW-L mode switches preserve code 18 (700 Hz)
    assert.equal(this.cat("MD02;"), ""); // USB
    assert.equal(this.cat("MD03;"), ""); // CW-U
    assert.equal(this.cat("SH0;"), "SH0119;");
    assert.equal(this.cat("MD07;"), ""); // CW-L
    assert.equal(this.cat("SH0;"), "SH0119;");

    // Verify CW-L also accepts SH0118; (600 Hz) and queues DSP 0x34 code 17
    assert.equal(this.cat("SH0118;"), "");
    assert.equal(this.cat("SH0;"), "SH0118;");
    assert.equal(this.ram(MAIN_CW_NORMAL_WIDTH_CODE)[0] & 0x1f, 17);
    this.waitUntil(() => this.#lastDspOp(0x34) === 17, {
      timeoutMs: 800,
      pollMs: 20,
      description: "CW-L SH0118; queues DSP 0x34 code 17 (600 Hz)",
    });
    this.assertWdtHealthy();
  }
}

export class CwFilter600700BandFiltersStackAcceptance extends RadioTestCase {
  static override readonly patches = ["menu-bus", "band-filters", "cw-filter-600-700"] as const;

  test_band_filters_preserves_600_and_700_hz_per_band(): void {
    // 40 m CW-U: set 600 Hz (SH0118;)
    assert.equal(this.cat("BS02;"), "");
    assert.equal(this.cat("MD03;"), "");
    assert.equal(this.cat("NA00;"), "");
    assert.equal(this.cat("SH0118;"), "");
    assert.equal(this.cat("SH0;"), "SH0118;");

    // 20 m CW-U: set 700 Hz (SH0119;)
    assert.equal(this.cat("BS05;"), "");
    assert.equal(this.cat("MD03;"), "");
    assert.equal(this.cat("NA00;"), "");
    assert.equal(this.cat("SH0119;"), "");
    assert.equal(this.cat("SH0;"), "SH0119;");

    // Return to 40 m -> 600 Hz restored; survive A/B swap and powerCycle via band-filters!
    assert.equal(this.cat("BS02;"), "");
    assert.equal(this.cat("SH0;"), "SH0118;");
    this.tap("AB");
    this.tap("AB");
    assert.equal(this.cat("SH0;"), "SH0118;");
    this.powerCycle();
    assert.equal(this.cat("SH0;"), "SH0118;");
    assert.equal(this.cat("BS05;"), "");
    assert.equal(this.cat("SH0;"), "SH0119;");
    this.assertWdtHealthy();
  }
}

export class CwFilter600700DspNativeAcceptance extends AcceptanceTestCase {
  test_c674x_boot_cinit_passband_ifshift_and_stepping(): void {
    const session = getActiveSession();
    const stockDsp = session.stockDsp;
    if (!stockDsp) {
      throw new AcceptanceConfigError("stock DSP 02-05 image unavailable in acceptance session");
    }

    const spec = readSpec(resolve(ROOT, "patches/cw-filter-600-700/patch.toml"));
    const dspSpec = toDspTargetSpec(spec.targets.dsp!);
    const linked = linkDspTarget(dspSpec, spec.root);
    const doc = patchDocument(spec, { main: [], dsp: linked.regions }, {});
    const patchedDat = composeDspDat(stockDsp, [
      { id: "cw-filter-600-700", targets: { dsp: doc.targets.dsp as DspPatchDocumentInput["targets"] extends infer T ? T[keyof T] : never } },
    ]);

    const [, stockL2] = decodeDspL2Image(stockDsp);
    const [, patchedL2] = decodeDspL2Image(patchedDat);

    // Poison unloaded/trimmed L2 regions with 0xDEADBEEF to prove cold-SRAM safety!
    const poisonedL2 = new Uint8Array(patchedL2);
    const pView = new DataView(poisonedL2.buffer, poisonedL2.byteOffset, poisonedL2.byteLength);
    for (const [start, size] of [
      [0x118188a8, 192],
      [0x118189b8, 160],
      [0x11818ab8, 192],
    ] as const) {
      for (let off = 0; off < size; off += 4) {
        pView.setUint32(start - 0x11800000 + off, 0xdeadbeef, true);
      }
    }

    const runner = buildC674xCall();
    const tmp = mkdtempSync(join(tmpdir(), "cw600-dsp-"));
    try {
      const stockPath = join(tmp, "stock.l2");
      const patchedPath = join(tmp, "patched-poisoned.l2");
      writeFileSync(stockPath, stockL2);
      writeFileSync(patchedPath, poisonedL2);

      const RET = 0x1183fffc;
      const BUF = 0x1183c800; // 32-float RX IF block inside reclaimed eq arena (free in test)

      // 1. Cold boot from dsp_entry_c_int00 (0x11816f00 -> stop at 0x11816f4c before dsp_args_main):
      //    Verify ALL 6 reconstructed RX IF filter tables (118 floats = 472 B) match stock BIT-EXACT
      //    even when trimmed L2 regions start filled with 0xDEADBEEF!
      const tableChecks: ReadonlyArray<[string, number, number]> = [
        ["ssb_hi_edge", 0x1182d090, 21],
        ["ssb_lo_edge", 0x1182d0e8, 21],
        ["cw_hi_edge", 0x1182d188, 17],
        ["cw_lo_edge", 0x1182d1d0, 17],
        ["usb_center_offset", 0x1182d270, 21],
        ["cw_bw", 0x1182d2c8, 21],
      ];
      const bootReadCmds = ["reset", "run 0x11816f00 0x11816f4c 500000"];
      for (const [, base, count] of tableChecks) {
        for (let i = 0; i < count; i++) {
          bootReadCmds.push(`read32 0x${(base + i * 4).toString(16)}`);
        }
      }
      const stockBoot = runC674xScript(runner, stockPath, bootReadCmds);
      const patchedBoot = runC674xScript(runner, patchedPath, bootReadCmds);
      const stockWords = stockBoot.filter(r => r.val !== undefined).map(r => String(r.val));
      const patchedWords = patchedBoot.filter(r => r.val !== undefined).map(r => String(r.val));
      assert.equal(patchedWords.length, 118);
      assert.deepEqual(
        patchedWords,
        stockWords,
        "reconstructed RX IF filter tables must match stock bit-exact from poisoned cold SRAM",
      );

      // 2. Measure exact passband (-3 dB, -6 dB, -60 dB, peak center) via impulse response
      //    of dsp_rx_if_filter_run (0x118037ec) on stock vs patched DSP!
      const measurePassband = (
        l2Path: string,
        code: number,
        shiftSteps = 0,
      ): { peakHz: number; bw3: number; bw6: number; bw60: number; ir: number[] } => {
        const cmds: string[] = [
          "reset",
          "run 0x11816f00 0x11816f4c 500000", // full c_int00 + cinit + reconstruction
          `reg B3 0x${RET.toString(16)}`,
          `run 0x11803a0c 0x${RET.toString(16)} 100000`, // dsp_rx_if_filter_init
          "write16 0x1183206e 2", // CW-U
          `write16 0x1183208e ${shiftSteps & 0xffff}`, // dsp_reg_rx_if_shift (opcode 0x41)
          `write16 0x11832074 ${code}`,
        ];
        // Seed callee-saved sentinels A10..A15, B10..B13
        for (let r = 10; r <= 15; r++) {
          cmds.push(`reg A${r} 0x${((0xa0000000 | r) >>> 0).toString(16)}`);
        }
        for (let r = 10; r <= 13; r++) {
          cmds.push(`reg B${r} 0x${((0xb0000000 | r) >>> 0).toString(16)}`);
        }
        const NBLOCKS = 128; // 4096 samples @ 96 kHz
        for (let blk = 0; blk < NBLOCKS; blk++) {
          for (let i = 0; i < 32; i++) {
            cmds.push(`write32 0x${(BUF + i * 4).toString(16)} ${floatToU32Hex(blk === 0 && i === 0 ? 1.0 : 0.0)}`);
          }
          cmds.push(
            `reg A4 0x${BUF.toString(16)}`,
            `reg B3 0x${RET.toString(16)}`,
            `run 0x118037ec 0x${RET.toString(16)} 500000`,
          );
          for (let i = 0; i < 32; i++) {
            cmds.push(`read32 0x${(BUF + i * 4).toString(16)}`);
          }
        }
        for (let r = 10; r <= 15; r++) cmds.push(`read_reg A${r}`);
        for (let r = 10; r <= 13; r++) cmds.push(`read_reg B${r}`);

        const rows = runC674xScript(runner, l2Path, cmds);
        const regRows = rows.slice(-10);
        for (let i = 0; i < 6; i++) {
          assert.equal(
            Number.parseInt(String(regRows[i].val), 16) >>> 0,
            (0xa0000000 | (10 + i)) >>> 0,
            `callee-saved A${10 + i} clobbered`,
          );
        }
        for (let i = 0; i < 4; i++) {
          assert.equal(
            Number.parseInt(String(regRows[6 + i].val), 16) >>> 0,
            (0xb0000000 | (10 + i)) >>> 0,
            `callee-saved B${10 + i} clobbered`,
          );
        }
        const ir = rows
          .slice(0, -10)
          .filter(r => r.val !== undefined)
          .map(r => u32HexToFloat(String(r.val)));
        assert.equal(ir.length, NBLOCKS * 32);
        for (const v of ir) {
          assert.ok(Number.isFinite(v), `non-finite sample ${v}`);
        }

        const fs = 96000;
        const fine: Array<[number, number]> = [];
        let maxM = 0;
        let maxF = 24000;
        for (let f = 22000; f <= 26000; f += 5) {
          let re = 0;
          let im = 0;
          const w = (2 * Math.PI * f) / fs;
          for (let n = 0; n < ir.length; n++) {
            re += ir[n] * Math.cos(w * n);
            im -= ir[n] * Math.sin(w * n);
          }
          const mag = Math.hypot(re, im);
          if (mag > maxM) {
            maxM = mag;
            maxF = f;
          }
          fine.push([f, mag]);
        }
        const db = (m: number) => 20 * Math.log10(Math.max(m, 1e-12) / maxM);
        const idx0 = fine.findIndex(([f]) => f === maxF);
        const findEdge = (targetDb: number, dir: 1 | -1): number => {
          for (let i = idx0; i >= 0 && i < fine.length; i += dir) {
            if (db(fine[i][1]) <= targetDb) return fine[i][0];
          }
          return Number.NaN;
        };
        const lo6 = findEdge(-6, -1);
        const hi6 = findEdge(-6, 1);
        return {
          peakHz: (lo6 + hi6) / 2,
          bw3: findEdge(-3, 1) - findEdge(-3, -1),
          bw6: hi6 - lo6,
          bw60: findEdge(-60, 1) - findEdge(-60, -1),
          ir,
        };
      };

      // 2a. Stock parity: 500 Hz (code 9) and 800 Hz (code 10) must be bit-exact vs unmodified stock!
      const stock500 = measurePassband(stockPath, 9);
      const patched500 = measurePassband(patchedPath, 9);
      assert.deepEqual(patched500.ir, stock500.ir, "500 Hz (code 9) must be bit-exact vs stock");

      const stock800 = measurePassband(stockPath, 10);
      const patched800 = measurePassband(patchedPath, 10);
      assert.deepEqual(patched800.ir, stock800.ir, "800 Hz (code 10) must be bit-exact vs stock");

      // 2b. Exact 24-biquad CW passband for 600 Hz (code 17) and 700 Hz (code 18)!
      const bw600 = measurePassband(patchedPath, 17);
      assert.ok(
        Math.abs(bw600.bw6 - 600) <= 15,
        `expected 600 Hz -6 dB bandwidth, got ${bw600.bw6} Hz`,
      );
      assert.ok(
        bw600.bw60 >= 840 && bw600.bw60 <= 910,
        `expected sharp 24-biquad -60 dB ~870 Hz for 600 Hz, got ${bw600.bw60} Hz`,
      );
      assert.ok(
        Math.abs(bw600.peakHz - 24000) <= 10,
        `expected 600 Hz centered at 24000 Hz, got ${bw600.peakHz} Hz`,
      );

      const bw700 = measurePassband(patchedPath, 18);
      assert.ok(
        Math.abs(bw700.bw6 - 700) <= 15,
        `expected 700 Hz -6 dB bandwidth, got ${bw700.bw6} Hz`,
      );
      assert.ok(
        bw700.bw60 >= 940 && bw700.bw60 <= 1010,
        `expected sharp 24-biquad -60 dB ~970 Hz for 700 Hz, got ${bw700.bw60} Hz`,
      );
      assert.ok(
        Math.abs(bw700.peakHz - 24000) <= 10,
        `expected 700 Hz centered at 24000 Hz, got ${bw700.peakHz} Hz`,
      );

      // 2c. Runtime IF-SHIFT (+200 Hz = +20 steps) at 600 Hz (code 17) shifts passband accurately!
      const bw600Shifted = measurePassband(patchedPath, 17, 20);
      assert.ok(
        Math.abs(bw600Shifted.bw6 - 600) <= 15,
        `expected 600 Hz -6 dB under +200 Hz IF-SHIFT, got ${bw600Shifted.bw6} Hz`,
      );
      assert.ok(
        Math.abs(Math.abs(bw600Shifted.peakHz - 24000) - 200) <= 15,
        `expected ~200 Hz center shift under IF-SHIFT +20, got center ${bw600Shifted.peakHz} Hz`,
      );

      // 3. Zero-glitch live stepping across 500 -> 600 -> 700 -> 800 -> 700 -> 600 -> 500 Hz
      //    plus CW -> USB -> CW mode switch and live IF-SHIFT change during continuous 24 kHz tone!
      const stepCmds: string[] = [
        "reset",
        "run 0x11816f00 0x11816f4c 500000",
        `reg B3 0x${RET.toString(16)}`,
        `run 0x11803a0c 0x${RET.toString(16)} 100000`,
        "write16 0x1183206e 2", // CW-U
        "write16 0x1183208e 0", // dsp_reg_rx_if_shift = 0
      ];
      const schedule: ReadonlyArray<{ mode: number; width: number; shift: number }> = [
        { mode: 2, width: 9, shift: 0 },   // 500 Hz
        { mode: 2, width: 17, shift: 0 },  // 600 Hz
        { mode: 2, width: 17, shift: 10 }, // 600 Hz + runtime IF-SHIFT +100 Hz
        { mode: 2, width: 18, shift: 0 },  // 700 Hz
        { mode: 2, width: 10, shift: 0 },  // 800 Hz
        { mode: 1, width: 18, shift: 0 },  // USB mode switch
        { mode: 2, width: 18, shift: 0 },  // back to CW-U 700 Hz (cached width invalidated by mode change)
        { mode: 2, width: 17, shift: 0 },  // 600 Hz
        { mode: 2, width: 9, shift: 0 },   // back to 500 Hz (slot 9 restored intact!)
      ];
      let sampleIdx = 0;
      for (const stage of schedule) {
        stepCmds.push(
          `write16 0x1183206e ${stage.mode}`,
          `write16 0x1183208e ${stage.shift & 0xffff}`,
          `write16 0x11832074 ${stage.width}`,
        );
        for (let blk = 0; blk < 16; blk++) {
          for (let i = 0; i < 32; i++) {
            const x = 0.25 * Math.sin((2 * Math.PI * 24000 * sampleIdx) / 96000);
            sampleIdx++;
            stepCmds.push(`write32 0x${(BUF + i * 4).toString(16)} ${floatToU32Hex(x)}`);
          }
          stepCmds.push(
            `reg A4 0x${BUF.toString(16)}`,
            `reg B3 0x${RET.toString(16)}`,
            `run 0x118037ec 0x${RET.toString(16)} 500000`,
          );
          for (let i = 0; i < 32; i++) {
            stepCmds.push(`read32 0x${(BUF + i * 4).toString(16)}`);
          }
        }
      }
      // Also verify slot 9 of stock cw_center_hz_table is still 16250.0f after all transitions!
      stepCmds.push("read32 0x1182d164", "read32 0x1182d1ac", "read32 0x1182d1f4");

      const stepRows = runC674xScript(runner, patchedPath, stepCmds);
      const valRows = stepRows.filter(r => r.val !== undefined).map(r => u32HexToFloat(String(r.val)));
      const slot9Check = valRows.slice(-3);
      const audioSamples = valRows.slice(0, -3);
      assert.deepEqual(slot9Check, [16250, 32500, 16250], "stock 500 Hz slot 9 must stay restored");
      let maxAbs = 0;
      for (const v of audioSamples) {
        assert.ok(Number.isFinite(v), `non-finite audio sample during live stepping: ${v}`);
        if (Math.abs(v) > maxAbs) maxAbs = Math.abs(v);
      }
      assert.ok(maxAbs > 0.05 && maxAbs < 1.0, `unexpected peak amplitude across transitions: ${maxAbs}`);
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  }
}
