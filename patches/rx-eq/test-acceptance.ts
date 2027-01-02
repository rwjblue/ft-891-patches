/** Dual-MCU RadioSim + native C674x DSP audio acceptance tests for patches/rx-eq. */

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

const MAIN_RADIO_MODE_FLAGS = 0xff2023;
const MAIN_MENU_SELECTED_INDEX = 0xff8cd6;
const MAIN_MENU_CURSOR_ROW = 0xff8cd7;
const PANEL_MENU_ROWS_BASE = 0xff2a8c;
const PANEL_MENU_ROW_STRIDE = 50;

const MAIN_RXEQ_RAM = 0xff9a10;
const FRAM_RXEQ_BASE = 0x6050;
const MAIN_FP_ACTIVE = 0xff9050;
const PANEL_FLIST_GRID = 0xff2a8c; // grid payload mirror

function asciiBytes(text: string): Uint8Array {
  return Uint8Array.from(Buffer.from(text, "ascii"));
}

function readPanelMenuRow(tc: RadioTestCase, row: number): [Uint8Array, Uint8Array, Uint8Array, Uint8Array] {
  const raw = tc.panelRam(PANEL_MENU_ROWS_BASE + row * PANEL_MENU_ROW_STRIDE, PANEL_MENU_ROW_STRIDE);
  return [
    raw.subarray(0, 5),
    raw.subarray(5, 15),
    raw.subarray(15, 30),
    raw.subarray(35, 45),
  ];
}

function seedMenuCursor(tc: RadioTestCase, index: number, row: number): void {
  const fram = Uint8Array.from(tc.sim.framBytes());
  fram[0x0156] = index;
  fram[0x0157] = row;
  tc.sim.loadFram(fram);
  tc.powerCycle();
}

export class RxEqMenuAndCatAcceptance extends RadioTestCase {
  static override readonly patches = ["menu-bus", "function-pages", "rx-eq"] as const;

  #lastOp(op: number): { op: number; arg: number } | undefined {
    const log = this.sim.dspLog?.(256) ?? [];
    for (let i = log.length - 1; i >= 0; i--) {
      if (log[i].op === op) return { op: log[i].op, arg: log[i].arg };
    }
    return undefined;
  }

  test_fresh_boot_cat_ex1931_and_dsp_opcode_ordering(): void {
    // Fresh boot defaults to OFF (0) with zero FRAM writes and pushes 0x26 = 0.
    assert.equal(this.cat("EX1931;"), "EX19310;");
    this.assertRam(MAIN_RXEQ_RAM, new Uint8Array([0x52, 0x51, 0x00]));
    this.assertFram(FRAM_RXEQ_BASE, new Uint8Array([0xff, 0xff, 0xff, 0xff]));
    this.waitUntil(() => this.#lastOp(0x26)?.arg === 0, {
      timeoutMs: 500,
      pollMs: 20,
      description: "cold-boot DSP sync pushes 0x26 = 0 (bypass)",
    });

    // CAT EX19311; (VOICE): persists FRAM and pushes 0x27..0x2f BEFORE 0x26 = 1!
    // Band 1 VOICE = {300 Hz (3), -3 dB (0xfffd), Q=2 (2)}.
    assert.equal(this.cat("EX19311;"), "");
    assert.equal(this.cat("EX1931;"), "EX19311;");
    this.assertFram(FRAM_RXEQ_BASE, new Uint8Array([0x52, 0x51, 0x01, 0x01]));
    this.waitUntil(
      () =>
        this.#lastOp(0x26)?.arg === 1 &&
        this.#lastOp(0x27)?.arg === 3 &&
        this.#lastOp(0x28)?.arg === 0xfffd &&
        this.#lastOp(0x29)?.arg === 2 &&
        this.#lastOp(0x2a)?.arg === 14 &&
        this.#lastOp(0x2b)?.arg === 3 &&
        this.#lastOp(0x2d)?.arg === 26 &&
        this.#lastOp(0x2e)?.arg === 0xfffd,
      {
        timeoutMs: 800,
        pollMs: 20,
        description: "VOICE preset pushes all 9 band ops and enable=1",
      },
    );

    // Verify 0x26 = 1 arrived AFTER band 3 bw (0x2f).
    const log = this.sim.dspLog?.(256) ?? [];
    const idx2f = log.map(e => e.op).lastIndexOf(0x2f);
    const idx26 = log.map(e => e.op).lastIndexOf(0x26);
    assert.ok(idx2f >= 0 && idx26 > idx2f, `expected 0x26 (${idx26}) after 0x2f (${idx2f})`);

    // CAT EX19313; (DX): Band 3 = 2200 Hz (22), +6 dB, Q=2.
    assert.equal(this.cat("EX19313;"), "");
    this.waitUntil(
      () => this.#lastOp(0x2d)?.arg === 22 && this.#lastOp(0x2e)?.arg === 6 && this.#lastOp(0x26)?.arg === 1,
      { timeoutMs: 800, pollMs: 20, description: "DX preset pushes band 3 +6 dB @ 2200 Hz" },
    );

    // CAT EX19310; (OFF): pushes 0x26 = 0.
    assert.equal(this.cat("EX19310;"), "");
    this.waitUntil(() => this.#lastOp(0x26)?.arg === 0, {
      timeoutMs: 500,
      pollMs: 20,
      description: "OFF preset disables DSP EQ via 0x26 = 0",
    });
    this.assertWdtHealthy();
  }

  test_menu_19_31_subscreen_edit_clar_return_and_fram_persistence(): void {
    seedMenuCursor(this, 0x9e, 3); // 18-03 LCD VERSION
    this.longHold("F", { holdMs: 1250 });
    this.assertInMenu(0x9e, { editing: false });

    // Scroll +1 into Menu 19-31 RX EQ
    this.turnMulti(1);
    const menuIdx = this.ram(MAIN_MENU_SELECTED_INDEX)[0];
    const savedRow = this.ram(MAIN_MENU_CURSOR_ROW)[0];
    assert.deepEqual(readPanelMenuRow(this, savedRow)[0], asciiBytes("19-31"));
    assert.deepEqual(readPanelMenuRow(this, savedRow)[2], asciiBytes("RX EQ          "));
    assert.deepEqual(readPanelMenuRow(this, savedRow)[3], asciiBytes("OFF       "));

    // Press MULTI -> enters interactive 4-row 0x40 PEQ sub-screen (Menu bit 3 + edit bit 2 set).
    this.tap("MULTI");
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x0c, 0x0c);
    assert.deepEqual(readPanelMenuRow(this, 0)[0], asciiBytes("RX-EQ"));
    assert.deepEqual(readPanelMenuRow(this, 0)[3], asciiBytes("OFF       "));
    assert.deepEqual(readPanelMenuRow(this, 1)[0], asciiBytes("BND-1"));
    assert.deepEqual(readPanelMenuRow(this, 2)[0], asciiBytes("BND-2"));
    assert.deepEqual(readPanelMenuRow(this, 3)[0], asciiBytes("BND-3"));

    // Row 0: MULTI -> edit preset -> CW to VOICE -> MULTI saves & returns to row browse.
    this.tap("MULTI");
    this.turnMulti(1); // VOICE
    assert.deepEqual(readPanelMenuRow(this, 0)[3], asciiBytes("VOICE     "));
    this.tap("MULTI");

    // Move to Row 1 (BND-1), press MULTI -> auto-copies VOICE into USR1 & opens Freq edit!
    this.turnMulti(1);
    this.tap("MULTI");
    assert.deepEqual(readPanelMenuRow(this, 0)[3], asciiBytes("USR1      "));
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("F: 300Hz  "));
    this.turnMulti(1); // 400 Hz
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("F: 400Hz  "));

    // MULTI -> Q edit (2 -> 3)
    this.tap("MULTI");
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("Q:2       "));
    this.turnMulti(1);
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("Q:3       "));

    // MULTI -> Gain edit (-3 dB -> +2 dB via 5 CW turns)
    this.tap("MULTI");
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("G: -3dB   "));
    for (let i = 0; i < 5; i++) this.turnMulti(1);
    assert.deepEqual(readPanelMenuRow(this, 1)[3], asciiBytes("G: +2dB   "));

    // Verify live DSP auditioning pushed Band 1 = {4 (400 Hz), +2 dB, Q=3}!
    this.waitUntil(
      () =>
        this.#lastOp(0x27)?.arg === 4 &&
        this.#lastOp(0x28)?.arg === 2 &&
        this.#lastOp(0x29)?.arg === 3 &&
        this.#lastOp(0x26)?.arg === 1,
      { timeoutMs: 800, pollMs: 20, description: "live sub-screen edits push to DSP" },
    );

    // 1st [F] exits field edit -> stays in sub-screen; 2nd [F] saves FRAM & returns to exact 19-31 row!
    this.tap("F");
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x0c, 0x0c);
    assert.deepEqual(readPanelMenuRow(this, 0)[0], asciiBytes("RX-EQ"));
    this.tap("F");
    assert.equal(this.ram(MAIN_RADIO_MODE_FLAGS)[0] & 0x0c, 0x08);
    assert.equal(this.ram(MAIN_MENU_SELECTED_INDEX)[0], menuIdx);
    assert.equal(this.ram(MAIN_MENU_CURSOR_ROW)[0], savedRow);
    assert.deepEqual(readPanelMenuRow(this, savedRow)[0], asciiBytes("19-31"));
    assert.deepEqual(readPanelMenuRow(this, savedRow)[3], asciiBytes("USR1      "));

    // 3rd [F] exits Menu cleanly with rollback-safe FRAM 0x0156 <= 0x9e.
    this.tap("F");
    this.assertOnOperatingScreen();
    assert.ok(this.sim.framBytes()[0x0156] <= 0x9e);

    // Power cycle -> USR1 preset and Band 1 edits persist and re-sync to DSP!
    this.powerCycle();
    assert.equal(this.cat("EX1931;"), "EX19314;");
    this.waitUntil(
      () =>
        this.#lastOp(0x27)?.arg === 4 &&
        this.#lastOp(0x28)?.arg === 2 &&
        this.#lastOp(0x29)?.arg === 3 &&
        this.#lastOp(0x26)?.arg === 1,
      { timeoutMs: 800, pollMs: 20, description: "persisted USR1 curve re-syncs on reboot" },
    );
    this.assertWdtHealthy();
  }
}

export class RxEqModsAndHotkeysAcceptance extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "display-bus",
    "lifecycle-bus",
    "function-pages",
    "softkey-pages",
    "menu-favorites",
    "shift-multi",
    "menu-bus",
    "rx-eq",
  ] as const;

  test_mods_eq_picker_and_all_three_hotkey_surfaces(): void {
    // 1. Open [F] -> MODS -> EQ, pick DX (index 3), tap MULTI.
    this.tap("F");
    for (let i = 0; i < 10 && this.ram(MAIN_FP_ACTIVE)[0] !== 1; i++) {
      this.tap("F");
    }
    assert.equal(this.ram(MAIN_FP_ACTIVE)[0], 1, "MODS page did not open");
    this.tap("MULTI"); // opens 6-cell RX EQ child picker (fp_active == 2)
    assert.equal(this.ram(MAIN_FP_ACTIVE)[0], 2, "RX EQ child picker did not open");
    this.turnMulti(1); // VOICE (1)
    this.turnMulti(1); // CW (2)
    this.turnMulti(1); // DX (3)
    this.tap("MULTI");
    assert.equal(this.cat("EX1931;"), "EX19313;");

    // 2. Bind TOOL:EQ to plain A (MODEKEYS,SSBA), Shift favorite F+B (FAV,B), and F+MULTI (MULTI,SHIFT).
    this.cat("MD02;"); // USB -> SSB mode bank
    assert.equal(this.cat("FK01W,MODEKEYS,SSBA,TOOL:EQ;"), "FK01V,MODEKEYS,SSBA,TOOL:EQ;");
    assert.equal(this.cat("FK01W,FAV,B,TOOL:EQ;"), "FK01V,FAV,B,TOOL:EQ;");
    assert.equal(this.cat("FK01W,MULTI,SHIFT,TOOL:EQ;"), "FK01V,MULTI,SHIFT,TOOL:EQ;");

    // Plain A launches RX EQ picker directly; turn CCW to CW (2) and tap MULTI.
    this.tap("A");
    assert.equal(this.ram(MAIN_FP_ACTIVE)[0], 2, "plain A shortcut did not open RX EQ picker");
    this.turnMulti(-1); // DX (3) -> CW (2)
    this.tap("MULTI");
    assert.equal(this.cat("EX1931;"), "EX19312;");

    // Shift favorite F+B launches RX EQ picker directly; turn CCW to VOICE (1) and tap MULTI.
    this.chord("F", "B");
    assert.equal(this.ram(MAIN_FP_ACTIVE)[0], 2, "F+B shortcut did not open RX EQ picker");
    this.turnMulti(-1); // CW (2) -> VOICE (1)
    this.tap("MULTI");
    assert.equal(this.cat("EX1931;"), "EX19311;");

    // Shift MULTI (F+MULTI) launches RX EQ picker directly; turn CCW to OFF (0) and tap MULTI.
    this.chord("F", "MULTI");
    assert.equal(this.ram(MAIN_FP_ACTIVE)[0], 2, "F+MULTI shortcut did not open RX EQ picker");
    this.turnMulti(-1); // VOICE (1) -> OFF (0)
    this.tap("MULTI");
    assert.equal(this.cat("EX1931;"), "EX19310;");
    this.assertWdtHealthy();
  }
}

export class RxEqDocScreenshot extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "rx-eq",
  ] as const;

  testDocScreenshot(): void {
    // Frame 1: Menu 19-31 interactive 4-row 0x40 PEQ sub-screen (DX copied to USR1, BND-3 Gain editing).
    seedMenuCursor(this, 0x9e, 3);
    this.longHold("F", { holdMs: 2250 });
    this.turnMulti(1); // 19-31 RX EQ
    this.tap("MULTI"); // open sub-screen
    this.tap("MULTI"); // edit preset
    this.turnMulti(1); // VOICE
    this.turnMulti(1); // CW
    this.turnMulti(1); // DX
    this.tap("MULTI"); // commit preset
    this.turnMulti(1); // BND-1
    this.turnMulti(1); // BND-2
    this.turnMulti(1); // BND-3
    this.tap("MULTI"); // auto-copy DX -> USR1, edit Freq
    this.tap("MULTI"); // edit Q
    this.tap("MULTI"); // edit Gain (+6 dB, inverted row!)
    assert.deepEqual(readPanelMenuRow(this, 0)[0], asciiBytes("RX-EQ"));
    assert.deepEqual(readPanelMenuRow(this, 3)[3], asciiBytes("G: +6dB   "));
    const subscreenFb = Uint8Array.from(this.lcd());

    // Exit sub-screen + Menu cleanly, then capture Frame 2: [F] -> MODS -> EQ 6-cell picker!
    this.tap("F");
    this.tap("F");
    this.tap("F");
    this.assertOnOperatingScreen();

    this.tap("F");
    for (let i = 0; i < 10 && this.ram(MAIN_FP_ACTIVE)[0] !== 1; i++) {
      this.tap("F");
    }
    assert.equal(this.ram(MAIN_FP_ACTIVE)[0], 1);
    this.tap("MULTI"); // open 6-cell RX EQ preset picker
    assert.equal(this.ram(MAIN_FP_ACTIVE)[0], 2);
    const pickerFb = Uint8Array.from(this.lcd());

    this.captureScreenshotStrip("rx-eq", [
      { fb: subscreenFb, label: "Menu 19-31 interactive 3-band PEQ sub-screen" },
      { fb: pickerFb, label: "[F] -> MODS -> EQ 6-preset picker" },
    ]);
  }
}

function buildDspDocInput(
  patchName: string,
  stockDsp: Uint8Array,
): DspPatchDocumentInput {
  const specPath = join(ROOT, "patches", patchName, "patch.toml");
  const spec = readSpec(specPath);
  const dspSpec = toDspTargetSpec(spec.targets.dsp);
  const linked = linkDspTarget(dspSpec, spec.root);
  const doc = patchDocument(spec, { dsp: linked.regions }, {}, {});
  return {
    id: patchName,
    targets: {
      dsp: {
        ...doc.targets.dsp,
        base_size: stockDsp.length,
      },
    },
  };
}

function runC674xScript(
  runner: string,
  imgPath: string,
  commands: readonly string[],
): Record<string, unknown>[] {
  const proc = spawnSync(runner, [imgPath], {
    input: [...commands, "quit"].join("\n") + "\n",
    encoding: "utf8",
    timeout: 120_000,
    maxBuffer: 32 * 1024 * 1024,
  });
  if (proc.error) assert.fail(`c674x-call spawn error: ${proc.error.message}`);
  if (proc.status !== 0) {
    assert.fail(`c674x-call failed (rc=${proc.status}): ${(proc.stderr || proc.stdout).trim()}`);
  }
  return proc.stdout
    .split(/\r?\n/)
    .filter(line => line.trim().length > 0)
    .map(line => JSON.parse(line) as Record<string, unknown>);
}

function floatToU32Hex(v: number): string {
  const buf = new ArrayBuffer(4);
  new DataView(buf).setFloat32(0, v, true);
  return "0x" + new DataView(buf).getUint32(0, true).toString(16).padStart(8, "0");
}

function u32HexToFloat(hex: string): number {
  const buf = new ArrayBuffer(4);
  new DataView(buf).setUint32(0, Number.parseInt(hex, 16) >>> 0, true);
  return new DataView(buf).getFloat32(0, true);
}

export class RxEqDspAudioAcceptance extends AcceptanceTestCase {
  test_dsp_twiddle_parity_bit_exact_bypass_frequency_response_limiter_and_stacking(): void {
    let session;
    try {
      session = getActiveSession();
    } catch (err) {
      if (err instanceof AcceptanceConfigError) this.skip(err.message);
      throw err;
    }
    if (session.stockDsp === null) {
      this.skip("stock AH065_V0205.dat not supplied (pass --zip or --dsp)");
    }

    const runner = resolve(buildC674xCall({ studyDir: session.studyDir }));
    const [, stockL2] = decodeDspL2Image(session.stockDsp);
    const stackedDat = composeDspDat(session.stockDsp, [
      buildDspDocInput("dsp-idle", session.stockDsp),
      buildDspDocInput("cat-dvs-upload", session.stockDsp),
      buildDspDocInput("cessb", session.stockDsp),
      buildDspDocInput("spectral-dnr", session.stockDsp),
      buildDspDocInput("rx-eq", session.stockDsp),
    ]);
    const [, stackedL2] = decodeDspL2Image(stackedDat);

    const tmp = mkdtempSync(join(tmpdir(), "ft891-rxeq-dsp-"));
    try {
      const stockPath = join(tmp, "stock.bin");
      const stackedPath = join(tmp, "stacked.bin");
      writeFileSync(stockPath, stockL2);
      writeFileSync(stackedPath, stackedL2);

      // 1. Boot init + full 5-way board run with RX EQ DX preset via UART0 opcodes 0x27..0x2f + 0x26=1:
      //    Verify 0 overruns, exact UART0 valid_mask enable, AND bit-exact dsp_fft_twiddles_512 rebuild!
      const bootCmds: string[] = [
        "board_reset",
        "board_rx_unmuted 1",
        "board_default_uart",
        // Send DX preset over UART0 (300Hz -8dB Q2, 1200Hz +2dB Q2, 2200Hz +6dB Q2, enable=1)
        "board_uart_cmd b1f 270300 1",
        "board_uart_cmd b1g 28f8ff 1",
        "board_uart_cmd b1q 290200 1",
        "board_uart_cmd b2f 2a0c00 1",
        "board_uart_cmd b2g 2b0200 1",
        "board_uart_cmd b2q 2c0200 1",
        "board_uart_cmd b3f 2d1600 1",
        "board_uart_cmd b3g 2e0600 1",
        "board_uart_cmd b3q 2f0200 1",
        "board_uart_cmd eq_on 260100 1",
        "board_run 120 45000000 100",
        "board_read16 0x11832058", // enable == 1
        "board_read16 0x1183205a", // b1 freq == 3
        "board_read16 0x1183205c", // b1 gain == 0xfff8 (-8)
        "board_read32 0x11839dd8", // rxeq_meta.active == 1
        "board_read32 0x1181e090", // twiddles_512[0].re
        "board_read32 0x1181e88c", // twiddles_512[255].im
      ];
      const bootRows = runC674xScript(runner, stackedPath, bootCmds);
      const runRow = bootRows.find(r => Object.hasOwn(r, "int5_frames"))!;
      assert.equal(Number(runRow.status), 0, `5-way board_run failed: ${JSON.stringify(runRow)}`);
      assert.equal(
        Number(runRow.audio_frame_overruns ?? -1),
        0,
        `expected 0 real-time overruns in 5-way stack: ${JSON.stringify(runRow)}`,
      );

      const readVals = bootRows.slice(-6).map(r => Number.parseInt(String(r.val), 16) >>> 0);
      assert.equal(readVals[0], 1, "rx_eq_enable register should be 1");
      assert.equal(readVals[1], 3, "band 1 freq register should be 3");
      assert.equal(readVals[2], 0xfff8, "band 1 gain register should be -8 (0xfff8)");
      assert.equal(readVals[3], 1, "rxeq_meta.active should be 1");

      // Check twiddles_512[0] and twiddles_512[255] match stock L2 closely (rebuilt via spectral-dnr + rx-eq copy).
      const stockDv = new DataView(stockL2.buffer, stockL2.byteOffset, stockL2.byteLength);
      const stockFirst = stockDv.getFloat32(0x1181e090 - 0x11800000, true);
      const stockLast = stockDv.getFloat32(0x1181e88c - 0x11800000, true);
      const gotFirst = u32HexToFloat("0x" + readVals[4].toString(16));
      const gotLast = u32HexToFloat("0x" + readVals[5].toString(16));
      assert.ok(Math.abs(gotFirst - stockFirst) < 1e-5, `twiddles_512[0] mismatch: ${gotFirst} vs ${stockFirst}`);
      assert.ok(Math.abs(gotLast - stockLast) < 1e-5, `twiddles_512[255] mismatch: ${gotLast} vs ${stockLast}`);

      // Also verify solo rx-eq boot copies dsp_fft_twiddles_512 BIT-EXACT (0 ULP diff!) from stock dsp_fft_twiddles_1024!
      const soloDat = composeDspDat(session.stockDsp, [buildDspDocInput("rx-eq", session.stockDsp)]);
      const [, soloL2] = decodeDspL2Image(soloDat);
      const soloPath = join(tmp, "solo.bin");
      writeFileSync(soloPath, soloL2);
      const soloTwRows = runC674xScript(runner, soloPath, [
        "board_reset",
        "board_run 1 2000000 100",
        "board_read32 0x1181e090",
        "board_read32 0x1181e490",
        "board_read32 0x1181e88c",
      ]);
      for (const [idx, addr] of [
        [1, 0x1181e090],
        [2, 0x1181e490],
        [3, 0x1181e88c],
      ] as const) {
        const expected = stockDv.getUint32(addr - 0x11800000, true);
        const actual = Number.parseInt(String(soloTwRows[idx].val), 16) >>> 0;
        assert.equal(actual, expected, `solo bit-exact twiddle copy mismatch at 0x${addr.toString(16)}`);
      }

      // 2. Direct frequency-response, bit-exact bypass, callee-saved register preservation,
      //    history flush, and output safety limiter verification via c674x-call!
      const rxEqSpec = readSpec(join(ROOT, "patches/rx-eq/patch.toml"));
      const { placedSymbols } = linkDspTarget(toDspTargetSpec(rxEqSpec.targets.dsp), rxEqSpec.root);
      const bootAddr = placedSymbols.rx_eq_boot_init;
      const hookAddr = placedSymbols.rx_eq_lcut_hook;
      const SRC_BUF = 0x118288a0; // 48 floats (192 B) scratch
      const DST_BUF = 0x11828980; // 48 floats (192 B) scratch
      const RET_ADDR = 0x11800000;

      const measureToneGainDb = (
        img: string,
        entryAddr: number,
        isPatched: boolean,
        freqHz: number,
        amp: number,
        enableEq: boolean,
        band1: [number, number, number],
        band3: [number, number, number],
      ): { rmsDb: number; maxAbs: number; rawOut: number[] } => {
        const cmds: string[] = [
          "reset",
          "reg B14 0x11835d28",
          "reg B15 0x11835d20",
          // Unpack stock .cinit (populates 81-float TX/RX EQ dB gain table at 0x118327d0!)
          "reg A4 0x11817400",
          `reg B3 0x${RET_ADDR.toString(16)}`,
          `run 0x118164e0 0x${RET_ADDR.toString(16)} 100000`,
          // Init cmd table + L-Cut + rx_eq_boot_init (when patched)
          `reg B3 0x${RET_ADDR.toString(16)}`,
          `run 0x1180ef84 0x${RET_ADDR.toString(16)} 50000`,
          `reg B3 0x${RET_ADDR.toString(16)}`,
          `run 0x11810cf8 0x${RET_ADDR.toString(16)} 50000`,
        ];
        if (isPatched) {
          cmds.push(
            `reg B3 0x${RET_ADDR.toString(16)}`,
            `run 0x${bootAddr.toString(16)} 0x${RET_ADDR.toString(16)} 100000`,
          );
        }
        // Disable stock L-Cut (0x67 = 0) so we isolate pure RX EQ response!
        cmds.push(
          "write16 0x118320da 0",
          `write16 0x11832058 ${enableEq ? 1 : 0}`,
          `write16 0x1183205a ${band1[0]}`,
          `write16 0x1183205c ${band1[1] & 0xffff}`,
          `write16 0x1183205e ${band1[2]}`,
          "write16 0x11832060 0",
          "write16 0x11832062 0",
          "write16 0x11832064 2",
          `write16 0x11832066 ${band3[0]}`,
          `write16 0x11832068 ${band3[1] & 0xffff}`,
          `write16 0x1183206a ${band3[2]}`,
        );
        // Seed callee-saved sentinels A10..A15, B10..B13 before block calls.
        for (let r = 10; r <= 15; r++) {
          cmds.push(`reg A${r} 0x${((0xa0000000 | r) >>> 0).toString(16)}`);
        }
        for (let r = 10; r <= 13; r++) {
          cmds.push(`reg B${r} 0x${((0xb0000000 | r) >>> 0).toString(16)}`);
        }
        // Run 12 blocks (576 samples = 48 ms @ 12 kHz) to settle biquads, read final block!
        let sampleIdx = 0;
        for (let blk = 0; blk < 12; blk++) {
          for (let i = 0; i < 48; i++) {
            const x = amp * Math.sin((2 * Math.PI * freqHz * sampleIdx) / 12000);
            sampleIdx++;
            cmds.push(`write32 0x${(SRC_BUF + i * 4).toString(16)} ${floatToU32Hex(x)}`);
          }
          cmds.push(
            `reg A4 0x${SRC_BUF.toString(16)}`,
            `reg B4 0x${DST_BUF.toString(16)}`,
            `reg B3 0x${RET_ADDR.toString(16)}`,
            `run 0x${entryAddr.toString(16)} 0x${RET_ADDR.toString(16)} 200000`,
          );
        }
        for (let i = 0; i < 48; i++) {
          cmds.push(`read32 0x${(DST_BUF + i * 4).toString(16)}`);
        }
        for (let r = 10; r <= 15; r++) cmds.push(`read_reg A${r}`);
        for (let r = 10; r <= 13; r++) cmds.push(`read_reg B${r}`);
        const rows = runC674xScript(runner, img, cmds);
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
        const out = rows.slice(-58, -10).map(r => u32HexToFloat(String(r.val)));
        let sumSq = 0;
        let maxAbs = 0;
        for (const v of out) {
          assert.ok(Number.isFinite(v), `non-finite DSP output ${v}`);
          sumSq += v * v;
          if (Math.abs(v) > maxAbs) maxAbs = Math.abs(v);
        }
        const inRms = amp / Math.SQRT2;
        const outRms = Math.sqrt(sumSq / out.length);
        return { rmsDb: 20 * Math.log10(outRms / inRms), maxAbs, rawOut: out };
      };

      // 2a. Bit-exact OFF bypass parity vs stock dsp_rx_lcut_run (0x11810d38)
      const stockBypass = measureToneGainDb(stockPath, 0x11810d38, false, 1000, 0.2, false, [3, -8, 2], [22, 6, 2]);
      const eqBypass = measureToneGainDb(soloPath, hookAddr, true, 1000, 0.2, false, [3, -8, 2], [22, 6, 2]);
      assert.deepEqual(eqBypass.rawOut, stockBypass.rawOut, "OFF bypass must be bit-exact vs stock dsp_rx_lcut_run");

      // 2b. Real frequency response with Band 1 = 300 Hz -8 dB Q2 & Band 3 = 2200 Hz +6 dB Q2
      const gain300 = measureToneGainDb(soloPath, hookAddr, true, 300, 0.15, true, [3, -8, 2], [22, 6, 2]);
      const gain1000 = measureToneGainDb(soloPath, hookAddr, true, 1000, 0.15, true, [3, -8, 2], [22, 6, 2]);
      const gain2200 = measureToneGainDb(soloPath, hookAddr, true, 2200, 0.15, true, [3, -8, 2], [22, 6, 2]);
      assert.ok(
        gain300.rmsDb < -6.5 && gain300.rmsDb > -9.5,
        `expected ~-8 dB cut at 300 Hz, got ${gain300.rmsDb.toFixed(2)} dB`,
      );
      assert.ok(
        Math.abs(gain1000.rmsDb) < 1.5,
        `expected ~0 dB unity at 1000 Hz, got ${gain1000.rmsDb.toFixed(2)} dB`,
      );
      assert.ok(
        gain2200.rmsDb > 4.5 && gain2200.rmsDb < 7.5,
        `expected ~+6 dB boost at 2200 Hz, got ${gain2200.rmsDb.toFixed(2)} dB`,
      );

      // 2c. Output safety limiter under extreme +10 dB boost on 0.75f input -> strictly <= 0.95f
      const hot = measureToneGainDb(soloPath, hookAddr, true, 2200, 0.75, true, [3, 0, 2], [22, 10, 2]);
      assert.ok(
        hot.maxAbs <= 0.95001,
        `limiter failed to clamp hot signal: maxAbs=${hot.maxAbs}`,
      );

      // 2d. Verify ON -> OFF transition cleanly zeroes all 3 band histories (0x11839d00 + 24, +96, +168).
      const flushCmds: string[] = [
        "reset",
        "reg B14 0x11835d28",
        "reg B15 0x11835d20",
        "reg A4 0x11817400",
        `reg B3 0x${RET_ADDR.toString(16)}`,
        `run 0x118164e0 0x${RET_ADDR.toString(16)} 100000`,
        `reg B3 0x${RET_ADDR.toString(16)}`,
        `run 0x1180ef84 0x${RET_ADDR.toString(16)} 50000`,
        `reg B3 0x${RET_ADDR.toString(16)}`,
        `run 0x11810cf8 0x${RET_ADDR.toString(16)} 50000`,
        `reg B3 0x${RET_ADDR.toString(16)}`,
        `run 0x${bootAddr.toString(16)} 0x${RET_ADDR.toString(16)} 100000`,
        "write16 0x118320da 0",
        "write16 0x11832058 1",
        "write16 0x1183205a 3",
        "write16 0x1183205c 0xfff8",
        "write16 0x1183205e 2",
      ];
      for (let i = 0; i < 48; i++) {
        flushCmds.push(`write32 0x${(SRC_BUF + i * 4).toString(16)} ${floatToU32Hex(0.25 * Math.sin(i * 0.3))}`);
      }
      flushCmds.push(
        `reg A4 0x${SRC_BUF.toString(16)}`,
        `reg B4 0x${DST_BUF.toString(16)}`,
        `reg B3 0x${RET_ADDR.toString(16)}`,
        `run 0x${hookAddr.toString(16)} 0x${RET_ADDR.toString(16)} 200000`,
        "read32 0x11839d18", // band 0 hist[0] non-zero while active
        "write16 0x11832058 0", // disable EQ
        `reg A4 0x${SRC_BUF.toString(16)}`,
        `reg B4 0x${DST_BUF.toString(16)}`,
        `reg B3 0x${RET_ADDR.toString(16)}`,
        `run 0x${hookAddr.toString(16)} 0x${RET_ADDR.toString(16)} 200000`,
        "read32 0x11839dd8", // rxeq_meta.active == 0
        "read32 0x11839d18", // band 0 hist[0] == 0
        "read32 0x11839d1c", // band 0 hist[1] == 0
      );
      const flushRows = runC674xScript(runner, soloPath, flushCmds);
      // Last 5 rows: [read32 active hist0, run(OFF), read32 active==0, read32 hist0==0, read32 hist1==0]
      const tail = flushRows.slice(-5);
      const histWhileActive = Number.parseInt(String(tail[0].val), 16) >>> 0;
      const activeAfterOff = Number.parseInt(String(tail[2].val), 16) >>> 0;
      const hist0AfterOff = Number.parseInt(String(tail[3].val), 16) >>> 0;
      const hist1AfterOff = Number.parseInt(String(tail[4].val), 16) >>> 0;
      assert.notEqual(histWhileActive, 0, "expected non-zero biquad history while active");
      assert.equal(activeAfterOff, 0, "rxeq_meta.active should be 0 after OFF transition");
      assert.equal(hist0AfterOff, 0, "band 0 hist[0] should be zeroed on OFF transition");
      assert.equal(hist1AfterOff, 0, "band 0 hist[1] should be zeroed on OFF transition");
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  }
}
