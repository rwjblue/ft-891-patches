/** Zero-Java native C674x behavioral acceptance tests for patches/dsp-idle. */

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join, resolve } from "node:path";
import {
  AcceptanceConfigError,
  AcceptanceTestCase,
  SkipTestError,
  discoverStudyDir,
  getActiveSession,
} from "../../tools/acceptance.ts";
import {
  composeDspDat,
  decodeDspL2Image,
  linkDspTarget,
  type DspPatchDocumentInput,
} from "../../tools/c674x/index.ts";
import { ROOT, patchDocument, readSpec, toDspTargetSpec } from "../../tools/patchbuild.ts";
import { cargoBuildArtifact } from "../../tools/radiosim.ts";

const CLAMP_SPECIAL: readonly (readonly [number, number])[] = [
  [0x40200000, 0x3f666666], // +2.5f -> +0.9f
  [0x3f666667, 0x3f666666], // nextafter(+0.9f, +inf) -> +0.9f
  [0x3f666666, 0x3f666666], // +0.9f -> +0.9f
  [0x3f000000, 0x3f000000], // +0.5f -> +0.5f
  [0x00000000, 0x00000000], // +0.0f -> +0.0f
  [0x80000000, 0x80000000], // -0.0f -> -0.0f
  [0xbf000000, 0xbf000000], // -0.5f -> -0.5f
  [0xbf666666, 0xbf666666], // -0.9f -> -0.9f
  [0xbf666667, 0xbf666666], // nextafter(-0.9f, -inf) -> -0.9f
  [0xc0200000, 0xbf666666], // -2.5f -> -0.9f
  [0x7f800000, 0x3f666666], // +inf -> +0.9f
  [0xff800000, 0xbf666666], // -inf -> -0.9f
  [0x7fc00000, 0x7fc00000], // qNaN -> untouched
  [0x00000001, 0x00000001], // tiny subnormal -> untouched
];

interface Uart0ReplyRow {
  readonly label?: string;
  readonly reply?: string;
  readonly [key: string]: unknown;
}

interface EmuMetrics {
  readonly status?: string;
  readonly reached_dsp_main?: boolean;
  readonly int5_frames?: number;
  readonly audio_frame_overruns?: number;
  readonly uart0_max_reply_latency_us?: number;
  readonly tx_toggle_tested?: boolean;
  readonly tx_active_observed?: boolean;
  readonly rx_return_observed?: boolean;
  readonly emifa_writes?: number;
  readonly emifa_sbl_faults?: number;
  readonly dvs_state_unexpected_writes?: number;
  readonly profile?: {
    readonly int5_overruns?: number;
    readonly frame4ms_overruns?: number;
    readonly [key: string]: unknown;
  };
  readonly uart0_replies?: readonly Uart0ReplyRow[];
  readonly tx_audio_blocks?: number;
  readonly tx_audio_checksum?: string;
  readonly total_cycles?: number;
  readonly megpd_sleep_cycles?: number;
  readonly idle_cycles?: number;
  readonly megpd_idle_entries?: number;
  readonly spi1_transfers?: number;
  readonly spi1_rate_hz?: number;
  readonly patches_applied?: readonly string[];
  readonly [key: string]: unknown;
}

interface C674xCallRow {
  readonly status?: number;
  readonly stopped?: boolean;
  readonly cycles?: number;
  readonly val?: string;
  readonly pc?: string;
  readonly a4?: string;
  readonly b3?: string;
  readonly total_cycles?: number;
  readonly megpd_sleep_cycles?: number;
  readonly idle_cycles?: number;
  readonly audio_frame_overruns?: number;
  readonly emifa_writes?: number;
  readonly emifa_sbl_faults?: number;
  readonly tx_audio_checksum?: string;
  readonly [key: string]: unknown;
}

interface UnmutedProbeResult extends C674xCallRow {
  readonly dnr_cur: number;
  readonly dnr_prev: number;
  readonly dnf_cache: number;
}

interface ToggleProbeResult {
  readonly p1_megpd_ratio: number;
  readonly p2_megpd_ratio: number;
  readonly p3_megpd_ratio: number;
  readonly p2_dnr_cur: number;
  readonly p2_dnr_prev: number;
  readonly p2_dnr_ramp: number;
  readonly p3_dnr_cur: number;
  readonly p3_dnr_prev: number;
  readonly p3_dnr_ramp: number;
  readonly p4_dnr_prev: number;
  readonly p4_dnr_ramp: number;
  readonly p2_dnf_cache: number;
  readonly p2_dnf_fcnt: number;
  readonly p3_dnf_cache: number;
  readonly p4_dnf_cache: number;
  readonly p4_dnf_fcnt: number;
  readonly overruns: number;
  readonly emifa_writes: number;
}

interface GateUnitProbeResult {
  readonly clamp_rc: number;
  readonly clamp_cycles: number;
  readonly clamp_mismatches: number;
  readonly callee_clobbers: number;
  readonly dnf_cached_after: number;
  readonly dnr_on_pc: string;
  readonly dnr_on_a4: string;
  readonly dnr_on_b3: string;
  readonly dnr_reset_pc: string;
  readonly dnr_reset_a4: string;
  readonly dnr_reset_b3: string;
  readonly dnr_off_pc: string;
}

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

function hex32(val: number): string {
  return (val >>> 0).toString(16).padStart(8, "0");
}

function hasNativeDspEmu(studyDir: string): boolean {
  return isFile(join(studyDir, "tools", "check-dsp-sys-emu.ts"));
}

function repliesByLabel(metrics: EmuMetrics): Record<string, Uart0ReplyRow> {
  const out: Record<string, Uart0ReplyRow> = {};
  for (const row of metrics.uart0_replies ?? []) {
    if (row && typeof row === "object" && row.label !== undefined) {
      out[String(row.label)] = row;
    }
  }
  return out;
}

/** Run stock, solo dsp-idle, and ft891_scope + dsp-idle on native C674x emu. */
export class DspIdleEmuAcceptanceTests extends AcceptanceTestCase {
  static _studyDir = "";
  static _scopePatchPath: string | null = null;
  static _tmpdir: string | null = null;
  static _stockDatPath = "";
  static _stockL2Path = "";
  static _dspIdlePatchPath = "";
  static _v02L2Path = "";
  static _v01L2Path = "";
  static _gatesOnlyL2Path = "";
  static _placedSyms: Readonly<Record<string, number>> = {};
  static _phase2ProbeBin: string | null = null;
  static _stockMetrics: EmuMetrics | null = null;

  static override setUpClass(): void {
    super.setUpClass();
    let session;
    try {
      session = getActiveSession();
    } catch (err) {
      if (err instanceof AcceptanceConfigError) {
        throw new SkipTestError(err.message);
      }
      throw err;
    }

    if (session.stockDsp === null) {
      throw new SkipTestError("stock AH065_V0205.dat not supplied (pass --zip or --dsp)");
    }

    let studyDir = session.studyDir;
    if (studyDir === null) {
      try {
        studyDir = discoverStudyDir();
      } catch (err) {
        if (err instanceof AcceptanceConfigError) {
          throw new SkipTestError(err.message);
        }
        throw err;
      }
    }

    if (!hasNativeDspEmu(studyDir)) {
      throw new SkipTestError(
        `native C674x DSP emulator not available in ${studyDir} ` +
          "(missing tools/check-dsp-sys-emu.ts)",
      );
    }

    let scopePatchPath: string | null = null;
    if (session.flashPatchesDir !== null) {
      const cand = join(session.flashPatchesDir, "ft891_scope.patch.json");
      if (isFile(cand)) {
        scopePatchPath = cand;
      }
    }

    const tmpPath = mkdtempSync(join(tmpdir(), "ft891-dsp-idle-emu-"));
    try {
      const stockDatPath = join(tmpPath, "AH065_V0205.dat");
      writeFileSync(stockDatPath, session.stockDsp);

      const [, stockL2] = decodeDspL2Image(session.stockDsp);
      const stockL2Path = join(tmpPath, "AH065_V0205.bin");
      writeFileSync(stockL2Path, stockL2);

      const spec = readSpec(join(ROOT, "patches", "dsp-idle", "patch.toml"));
      const { regions: linkedRegions, placedSymbols } = linkDspTarget(
        toDspTargetSpec(spec.targets.dsp),
        spec.root,
      );
      const patchDoc = patchDocument(
        spec,
        { dsp: linkedRegions },
        { dsp: session.stockDsp },
        { stackable: true },
      );
      const dspIdlePatchPath = join(tmpPath, "dsp-idle.patch.json");
      writeFileSync(dspIdlePatchPath, JSON.stringify(patchDoc, null, 2) + "\n", "utf8");

      // Compose v0.2.0, v0.1.0-equivalent (without Phase 2 DNR/DNF hooks),
      // and gates-only (without SPI1/IDLE) L2 binaries for Phase 2 emu tests.
      const v02Dat = composeDspDat(session.stockDsp, [
        patchDoc as unknown as DspPatchDocumentInput,
      ]);
      const [, v02L2] = decodeDspL2Image(v02Dat);
      const v02L2Path = join(tmpPath, "dsp-idle-v02.bin");
      writeFileSync(v02L2Path, v02L2);

      type MutableDspDoc = DspPatchDocumentInput & {
        targets: { dsp: { regions: Array<{ offset: string }> } };
      };
      const v01Doc = JSON.parse(JSON.stringify(patchDoc)) as MutableDspDoc;
      v01Doc.targets.dsp.regions = v01Doc.targets.dsp.regions.filter(
        row => row.offset !== "0x1180928c" && row.offset !== "0x11809294",
      );
      const v01Dat = composeDspDat(session.stockDsp, [v01Doc]);
      const [, v01L2] = decodeDspL2Image(v01Dat);
      const v01L2Path = join(tmpPath, "dsp-idle-v01.bin");
      writeFileSync(v01L2Path, v01L2);

      const gatesDoc = JSON.parse(JSON.stringify(patchDoc)) as MutableDspDoc;
      gatesDoc.targets.dsp.regions = gatesDoc.targets.dsp.regions.filter(
        row => row.offset === "0x1180928c" || row.offset === "0x11809294",
      );
      const gatesDat = composeDspDat(session.stockDsp, [gatesDoc]);
      const [, gatesL2] = decodeDspL2Image(gatesDat);
      const gatesOnlyL2Path = join(tmpPath, "dsp-idle-gates-only.bin");
      writeFileSync(gatesOnlyL2Path, gatesL2);

      this._studyDir = studyDir;
      this._scopePatchPath = scopePatchPath;
      this._tmpdir = tmpPath;
      this._stockDatPath = stockDatPath;
      this._stockL2Path = stockL2Path;
      this._dspIdlePatchPath = dspIdlePatchPath;
      this._v02L2Path = v02L2Path;
      this._v01L2Path = v01L2Path;
      this._gatesOnlyL2Path = gatesOnlyL2Path;
      this._placedSyms = placedSymbols;
      this._phase2ProbeBin = null;
      this._stockMetrics = null;
    } catch (err) {
      rmSync(tmpPath, { recursive: true, force: true });
      throw err;
    }
  }

  static override tearDownClass(): void {
    if (this._tmpdir !== null) {
      rmSync(this._tmpdir, { recursive: true, force: true });
      this._tmpdir = null;
    }
    this._stockMetrics = null;
    super.tearDownClass();
  }

  static _emuSupportsFailOnOverrun(): boolean {
    const script = join(this._studyDir, "tools", "check-dsp-sys-emu.ts");
    return readFileSync(script, "utf8").includes("--fail-on-overrun");
  }

  static _runEmu(
    options: { patchJsons?: readonly string[]; includeStockDat?: boolean } = {},
  ): EmuMetrics {
    const script = join(this._studyDir, "tools", "check-dsp-sys-emu.ts");
    const cmd: string[] = [
      script,
      this._stockL2Path,
      "--backend",
      "native",
      "--skip-stock-assertions",
      "--json",
    ];
    if (this._emuSupportsFailOnOverrun()) {
      cmd.push("--fail-on-overrun");
    }
    if (options.includeStockDat) {
      cmd.push("--stock-dat", this._stockDatPath);
    }
    for (const patchPath of options.patchJsons ?? []) {
      cmd.push("--patch-json", patchPath);
    }

    const proc = spawnSync(process.execPath, cmd, {
      cwd: this._studyDir,
      encoding: "utf8",
      timeout: 180_000,
      maxBuffer: 32 * 1024 * 1024,
    });
    if (proc.error) {
      assert.fail(`check-dsp-sys-emu.ts spawn error: ${proc.error.message}`);
    }
    if (proc.status !== 0) {
      const detail = (proc.stderr || proc.stdout || "").trim();
      assert.fail(`check-dsp-sys-emu.ts failed (rc=${proc.status}): ${detail}`);
    }
    return JSON.parse(proc.stdout) as EmuMetrics;
  }

  static _getStockMetrics(): EmuMetrics {
    if (this._stockMetrics === null) {
      this._stockMetrics = this._runEmu();
    }
    return this._stockMetrics;
  }

  static _ensureC674xCall(): string {
    if (this._phase2ProbeBin !== null && isFile(this._phase2ProbeBin)) {
      return this._phase2ProbeBin;
    }
    const binPath = resolve(
      cargoBuildArtifact(["--release", "-p", "ft891-sim-cli", "--bin", "c674x-call"], {
        targetName: "c674x-call",
        kind: "bin",
        studyDir: this._studyDir,
      }),
    );
    this._phase2ProbeBin = binPath;
    return binPath;
  }

  static _runC674xCall(imgPath: string, commands: readonly string[]): C674xCallRow[] {
    const runner = this._ensureC674xCall();
    const script = [...commands, "quit"].join("\n") + "\n";
    const proc = spawnSync(runner, [imgPath], {
      input: script,
      encoding: "utf8",
      timeout: 180_000,
      maxBuffer: 32 * 1024 * 1024,
    });
    if (proc.error) {
      assert.fail(`c674x-call spawn error on ${basename(imgPath)}: ${proc.error.message}`);
    }
    if (proc.status !== 0) {
      const detail = (proc.stderr || proc.stdout || "").trim();
      assert.fail(
        `c674x-call failed on ${basename(imgPath)} (rc=${proc.status}): ${detail}`,
      );
    }
    return proc.stdout
      .split(/\r?\n/)
      .filter(line => line.trim().length > 0)
      .map(line => JSON.parse(line) as C674xCallRow);
  }

  static _runUnmutedProbe(imgPath: string, minInt5 = 120): UnmutedProbeResult {
    const rows = this._runC674xCall(imgPath, [
      "board_reset",
      "board_rx_unmuted 1",
      "board_default_uart",
      `board_run ${minInt5} 40000000 100`,
      "board_read16 0x1182f5c4",
      "board_read16 0x1182f5c6",
      "board_read16 0x11822006",
    ]);
    const [runRow, dnrCur, dnrPrev, dnfCache] = rows;
    if (Number(runRow.status) !== 0) {
      assert.fail(`phase2 unmuted board_run failed: ${JSON.stringify(runRow)}`);
    }
    return {
      ...runRow,
      dnr_cur: Number.parseInt(String(dnrCur.val), 16),
      dnr_prev: Number.parseInt(String(dnrPrev.val), 16),
      dnf_cache: Number.parseInt(String(dnfCache.val), 16),
    };
  }

  static _runToggleProbe(
    mode: "toggle-dnr" | "toggle-dnf",
    imgPath: string,
  ): ToggleProbeResult {
    const testDnf = mode === "toggle-dnf";
    const onCmd = testDnf ? "dnf_on 460100 1" : "dnr_on 450500 1";
    const offCmd = testDnf ? "dnf_off 460000 1" : "dnr_off 450000 1";
    const reOnCmd = testDnf ? "dnf_re_on 460100 1" : "dnr_re_on 450500 1";
    const rows = this._runC674xCall(imgPath, [
      "board_reset",
      "board_rx_unmuted 1",
      "board_default_uart",
      // Phase 1: OFF
      "board_run 72 25000000 100",
      // Phase 2: ON
      `board_uart_cmd ${onCmd}`,
      "board_run 168 60000000 100",
      "board_read16 0x1182f5c4",
      "board_read16 0x1182f5c6",
      "board_read32 0x1182f5d0",
      "board_read16 0x11822006",
      "board_read32 0x11835e74",
      // Phase 3: OFF
      `board_uart_cmd ${offCmd}`,
      "board_run 264 95000000 100",
      "board_read16 0x1182f5c4",
      "board_read16 0x1182f5c6",
      "board_read32 0x1182f5d0",
      "board_read16 0x11822006",
      // Phase 4: RE-ON (2 frames)
      `board_uart_cmd ${reOnCmd}`,
      "board_run 288 110000000 100",
      "board_read16 0x1182f5c6",
      "board_read32 0x1182f5d0",
      "board_read16 0x11822006",
      "board_read32 0x11835e74",
    ]);

    let idx = 0;
    const next = (): C674xCallRow => rows[idx++];
    const p1 = next();
    const p2 = next();
    const p2DnrCur = Number.parseInt(String(next().val), 16);
    const p2DnrPrev = Number.parseInt(String(next().val), 16);
    const p2DnrRamp = Number.parseInt(String(next().val), 16);
    const p2DnfCache = Number.parseInt(String(next().val), 16);
    const p2DnfFcnt = Number.parseInt(String(next().val), 16);
    const p3 = next();
    const p3DnrCur = Number.parseInt(String(next().val), 16);
    const p3DnrPrev = Number.parseInt(String(next().val), 16);
    const p3DnrRamp = Number.parseInt(String(next().val), 16);
    const p3DnfCache = Number.parseInt(String(next().val), 16);
    const p4 = next();
    const p4DnrPrev = Number.parseInt(String(next().val), 16);
    const p4DnrRamp = Number.parseInt(String(next().val), 16);
    const p4DnfCache = Number.parseInt(String(next().val), 16);
    const p4DnfFcnt = Number.parseInt(String(next().val), 16);

    const phases = [p1, p2, p3, p4];
    for (let i = 0; i < phases.length; i++) {
      if (Number(phases[i].status) !== 0) {
        assert.fail(`phase2 ${mode} phase ${i + 1} failed: ${JSON.stringify(phases[i])}`);
      }
    }
    const c1 = Number(p1.total_cycles);
    const m1 = Number(p1.megpd_sleep_cycles);
    const c2 = Number(p2.total_cycles);
    const m2 = Number(p2.megpd_sleep_cycles);
    const c3 = Number(p3.total_cycles);
    const m3 = Number(p3.megpd_sleep_cycles);
    return {
      p1_megpd_ratio: m1 / c1,
      p2_megpd_ratio: (m2 - m1) / (c2 - c1),
      p3_megpd_ratio: (m3 - m2) / (c3 - c2),
      p2_dnr_cur: p2DnrCur,
      p2_dnr_prev: p2DnrPrev,
      p2_dnr_ramp: p2DnrRamp,
      p3_dnr_cur: p3DnrCur,
      p3_dnr_prev: p3DnrPrev,
      p3_dnr_ramp: p3DnrRamp,
      p4_dnr_prev: p4DnrPrev,
      p4_dnr_ramp: p4DnrRamp,
      p2_dnf_cache: p2DnfCache,
      p2_dnf_fcnt: p2DnfFcnt,
      p3_dnf_cache: p3DnfCache,
      p4_dnf_cache: p4DnfCache,
      p4_dnf_fcnt: p4DnfFcnt,
      overruns: Number(p4.audio_frame_overruns),
      emifa_writes: Number(p4.emifa_writes),
    };
  }

  static _runGateUnitProbe(
    imgPath: string,
    dnrGatePc: number,
    dnfGatePc: number,
  ): GateUnitProbeResult {
    const bufAddr = 0x1183d000;
    const retAddr = 0x1183d200;
    const expBits: number[] = [];
    const cmds: string[] = ["reset"];
    for (let i = 0; i < 48; i++) {
      let inW: number;
      let expW: number;
      if (i < CLAMP_SPECIAL.length) {
        [inW, expW] = CLAMP_SPECIAL[i];
      } else if (i === 47) {
        inW = 0x41200000;
        expW = 0x3f666666;
      } else {
        inW = 0x3e800000;
        expW = 0x3e800000;
      }
      expBits.push(expW >>> 0);
      cmds.push(`write32 0x${hex32(bufAddr + i * 4)} 0x${hex32(inW)}`);
    }
    cmds.push("write16 0x11832098 0", "write16 0x11822006 1");
    for (let r = 10; r < 16; r++) {
      cmds.push(`reg A${r} 0x${hex32(0xa0000000 | r)}`);
      cmds.push(`reg B${r} 0x${hex32(0xb0000000 | r)}`);
    }
    cmds.push(
      `reg A4 0x${hex32(bufAddr)}`,
      `reg B3 0x${hex32(retAddr)}`,
      `run 0x${hex32(dnfGatePc)} 0x${hex32(retAddr)} 50000`,
    );
    for (let i = 0; i < 48; i++) {
      cmds.push(`read32 0x${hex32(bufAddr + i * 4)}`);
    }
    for (let r = 10; r < 16; r++) {
      cmds.push(`read_reg A${r}`);
      cmds.push(`read_reg B${r}`);
    }
    cmds.push("read16 0x11822006");

    const dnrCases: readonly (readonly [number, number, number])[] = [
      [5, 0, 0x1180da0c],
      [0, 5, 0x1180d800],
      [0, 0, retAddr],
    ];
    for (const [lvl, prev, bp] of dnrCases) {
      cmds.push(
        "reset",
        `write16 0x11832096 ${lvl}`,
        `write16 0x1182f5c6 ${prev}`,
        `reg A4 0x${hex32(bufAddr)}`,
        `reg B3 0x${hex32(retAddr)}`,
        `run 0x${hex32(dnrGatePc)} 0x${hex32(bp)} 1000`,
      );
    }

    const rows = this._runC674xCall(imgPath, cmds);
    let idx = 0;
    const next = (): C674xCallRow => rows[idx++];
    const clampRun = next();
    let clampMismatches = 0;
    for (const expW of expBits) {
      if ((Number.parseInt(String(next().val), 16) >>> 0) !== expW) {
        clampMismatches += 1;
      }
    }
    let calleeClobbers = 0;
    for (let r = 10; r < 16; r++) {
      if ((Number.parseInt(String(next().val), 16) >>> 0) !== ((0xa0000000 | r) >>> 0)) {
        calleeClobbers += 1;
      }
      if ((Number.parseInt(String(next().val), 16) >>> 0) !== ((0xb0000000 | r) >>> 0)) {
        calleeClobbers += 1;
      }
    }
    const dnfCachedAfter = Number.parseInt(String(next().val), 16);
    const dnrRuns = [next(), next(), next()];
    for (let i = 0; i < dnrRuns.length; i++) {
      const rrow = dnrRuns[i];
      if (Number(rrow.status) !== 0 || !rrow.stopped) {
        assert.fail(`phase2 gate-unit DNR case ${i} failed: ${JSON.stringify(rrow)}`);
      }
    }
    return {
      clamp_rc: Number(clampRun.status),
      clamp_cycles: Number(clampRun.cycles),
      clamp_mismatches: clampMismatches,
      callee_clobbers: calleeClobbers,
      dnf_cached_after: dnfCachedAfter,
      dnr_on_pc: String(dnrRuns[0].pc),
      dnr_on_a4: String(dnrRuns[0].a4),
      dnr_on_b3: String(dnrRuns[0].b3),
      dnr_reset_pc: String(dnrRuns[1].pc),
      dnr_reset_a4: String(dnrRuns[1].a4),
      dnr_reset_b3: String(dnrRuns[1].b3),
      dnr_off_pc: String(dnrRuns[2].pc),
    };
  }

  #assertCommonInvariants(metrics: EmuMetrics, label: string): void {
    assert.equal(metrics.status, "ok", `${label}: status != ok`);
    assert.ok(metrics.reached_dsp_main, `${label}: DSP did not reach dsp_main`);
    assert.ok(
      Number(metrics.int5_frames ?? 0) >= 40,
      `${label}: expected >= 40 INT5 audio frames`,
    );
    assert.equal(
      Number(metrics.audio_frame_overruns ?? -1),
      0,
      `${label}: unexpected audio frame overruns`,
    );
    assert.ok(
      Number(metrics.uart0_max_reply_latency_us ?? Number.POSITIVE_INFINITY) <= 1000.0,
      `${label}: UART0 max reply latency exceeded 1000 us`,
    );
    assert.ok(metrics.tx_toggle_tested, `${label}: tx_toggle_tested was not true`);
    assert.ok(metrics.tx_active_observed, `${label}: tx_active_observed was not true`);
    assert.ok(metrics.rx_return_observed, `${label}: rx_return_observed was not true`);
    assert.equal(Number(metrics.emifa_writes ?? -1), 0, `${label}: unexpected EMIFA writes`);
    assert.equal(
      Number(metrics.emifa_sbl_faults ?? -1),
      0,
      `${label}: unexpected EMIFA SBL faults`,
    );
    if (metrics.dvs_state_unexpected_writes !== undefined) {
      assert.equal(
        Number(metrics.dvs_state_unexpected_writes),
        0,
        `${label}: unexpected dsp_dvs_state writes`,
      );
    }
    if (metrics.profile && typeof metrics.profile === "object") {
      assert.equal(
        Number(metrics.profile.int5_overruns ?? -1),
        0,
        `${label}: unexpected INT5 CPU budget overruns`,
      );
      assert.equal(
        Number(metrics.profile.frame4ms_overruns ?? -1),
        0,
        `${label}: unexpected 4 ms AF-frame CPU budget overruns`,
      );
    }

    const replies = repliesByLabel(metrics);
    assert.equal(replies.version?.reply, "0502", `${label}: UART0 version reply mismatch`);
    assert.equal(replies.rx_mode_usb?.reply, "06", `${label}: UART0 rx_mode_usb reply mismatch`);
  }

  #assertDspIdleInvariants(metrics: EmuMetrics, stock: EmuMetrics, label: string): void {
    this.#assertCommonInvariants(metrics, label);

    // Bit-exact audio fidelity vs stock AH065_V0205
    assert.ok(Number(metrics.tx_audio_blocks ?? 0) > 0, `${label}: expected > 0 TX audio blocks`);
    assert.equal(
      metrics.tx_audio_checksum,
      stock.tx_audio_checksum,
      `${label}: tx_audio_checksum diverged from stock`,
    );

    // Real MEGPD sleep savings
    const totalCycles = Number(metrics.total_cycles ?? 0);
    const megpdSleep = Number(metrics.megpd_sleep_cycles ?? 0);
    const idleCycles = Number(metrics.idle_cycles ?? 0);
    assert.ok(totalCycles > 0, `${label}: total_cycles must be > 0`);
    assert.ok(
      megpdSleep / totalCycles >= 0.6,
      `${label}: megpd_sleep_cycles / total_cycles below 0.60`,
    );
    assert.ok(Number(metrics.megpd_idle_entries ?? 0) > 0, `${label}: expected megpd_idle_entries > 0`);
    assert.equal(megpdSleep, idleCycles, `${label}: megpd_sleep_cycles must equal idle_cycles`);

    // Throttled SPI1 / INT7 polling (~250 Hz, once per 4 ms audio frame)
    assert.ok(
      Number(metrics.spi1_transfers ?? 999) <= 10,
      `${label}: SPI1 transfers not throttled to <= 10`,
    );
    const spiRate = Number(metrics.spi1_rate_hz ?? 0.0);
    assert.ok(spiRate >= 200.0, `${label}: spi1_rate_hz below 200.0 Hz`);
    assert.ok(spiRate <= 300.0, `${label}: spi1_rate_hz above 300.0 Hz`);

    // Fast S-meter readiness (ready in 4 ms -> "fe00" vs stock "ff00")
    const replies = repliesByLabel(metrics);
    assert.equal(
      replies.smeter?.reply,
      "fe00",
      `${label}: UART0 0xa1 S-meter reply expected 'fe00'`,
    );
  }

  test_stock_dsp_baseline(): void {
    const stock = DspIdleEmuAcceptanceTests._getStockMetrics();
    this.#assertCommonInvariants(stock, "stock");
    assert.deepEqual(stock.patches_applied, []);
    assert.ok(
      Number(stock.spi1_transfers ?? 0) >= 200,
      "stock: expected >= 200 SPI1 transfers at ~48 kHz",
    );
    assert.equal(Number(stock.megpd_sleep_cycles ?? -1), 0);
    assert.equal(Number(stock.megpd_idle_entries ?? -1), 0);
    const replies = repliesByLabel(stock);
    assert.equal(
      replies.smeter?.reply,
      "ff00",
      "stock: expected 'ff00' S-meter reply before 40 s warm-up",
    );
  }

  test_dsp_idle_solo(): void {
    const stock = DspIdleEmuAcceptanceTests._getStockMetrics();
    const metrics = DspIdleEmuAcceptanceTests._runEmu({
      patchJsons: [DspIdleEmuAcceptanceTests._dspIdlePatchPath],
    });
    assert.deepEqual(metrics.patches_applied, ["dsp-idle"]);
    this.#assertDspIdleInvariants(metrics, stock, "dsp-idle solo");
  }

  test_dsp_idle_stacked_with_ft891_scope(): void {
    const scopePatchPath = DspIdleEmuAcceptanceTests._scopePatchPath;
    if (scopePatchPath === null) {
      this.skip("ft891_scope.patch.json not available (set FT891_FLASH_DIR)");
    }
    const stock = DspIdleEmuAcceptanceTests._getStockMetrics();
    const metrics = DspIdleEmuAcceptanceTests._runEmu({
      patchJsons: [scopePatchPath, DspIdleEmuAcceptanceTests._dspIdlePatchPath],
      includeStockDat: true,
    });
    const applied = metrics.patches_applied ?? [];
    assert.equal(applied.length, 2);
    assert.ok(applied.includes("dsp-idle"));
    this.#assertDspIdleInvariants(metrics, stock, "ft891_scope + dsp-idle");
  }

  /** Verify Phase 2 DNR/DNF gating boosts active-RX MEGPD sleep with bit-exact audio. */
  test_dsp_idle_phase2_unmuted_rx_sleep_boost_and_audio_parity(): void {
    const stock = DspIdleEmuAcceptanceTests._runUnmutedProbe(
      DspIdleEmuAcceptanceTests._stockL2Path,
      120,
    );
    const gates = DspIdleEmuAcceptanceTests._runUnmutedProbe(
      DspIdleEmuAcceptanceTests._gatesOnlyL2Path,
      120,
    );
    const v01 = DspIdleEmuAcceptanceTests._runUnmutedProbe(
      DspIdleEmuAcceptanceTests._v01L2Path,
      120,
    );
    const v02 = DspIdleEmuAcceptanceTests._runUnmutedProbe(
      DspIdleEmuAcceptanceTests._v02L2Path,
      120,
    );

    const rows: readonly (readonly [string, UnmutedProbeResult])[] = [
      ["stock", stock],
      ["gates", gates],
      ["v01", v01],
      ["v02", v02],
    ];
    for (const [label, row] of rows) {
      assert.equal(row.status, 0, `${label}: CPU status != C674X_OK`);
      assert.equal(row.audio_frame_overruns, 0, `${label}: audio overruns`);
      assert.equal(row.emifa_writes, 0, `${label}: EMIFA writes`);
      assert.equal(row.emifa_sbl_faults, 0, `${label}: EMIFA SBL faults`);
    }

    // DNR/DNF gates alone are 100% bit-identical to stock in active unmuted RX.
    assert.equal(
      gates.tx_audio_checksum,
      stock.tx_audio_checksum,
      "DNR/DNF gates diverged from stock audio in active unmuted RX",
    );
    // Full v0.2.0 is 100% bit-identical to v0.1.0 in active unmuted RX.
    assert.equal(
      v02.tx_audio_checksum,
      v01.tx_audio_checksum,
      "dsp-idle v0.2.0 diverged from v0.1.0 audio in active unmuted RX",
    );

    // Significant MEGPD sleep gain when AF chain is active (DNR=OFF, DNF=OFF):
    // v0.1.0 ~53.1% -> v0.2.0 ~70.9% (+17.7% absolute sleep gain).
    const v01Ratio = Number(v01.megpd_sleep_cycles) / Number(v01.total_cycles);
    const v02Ratio = Number(v02.megpd_sleep_cycles) / Number(v02.total_cycles);
    assert.ok(
      v02Ratio >= 0.7,
      `v0.2.0 unmuted MEGPD ratio too low: ${v02Ratio.toFixed(4)}`,
    );
    assert.ok(
      v02Ratio - v01Ratio >= 0.15,
      `v0.2.0 Phase 2 sleep gain too small: v01=${v01Ratio.toFixed(4)}, v02=${v02Ratio.toFixed(4)}`,
    );
    assert.equal(v02.megpd_sleep_cycles, v02.idle_cycles);
    assert.equal(v02.dnr_cur, 999);
    assert.equal(v02.dnr_prev, 0);
    assert.equal(v02.dnf_cache, 0);
  }

  /** Verify live UART0 0x45 (DNR) and 0x46 (DNF) OFF->ON->OFF->RE-ON transitions. */
  test_dsp_idle_phase2_dnr_and_dnf_toggle_resets(): void {
    const dnr = DspIdleEmuAcceptanceTests._runToggleProbe(
      "toggle-dnr",
      DspIdleEmuAcceptanceTests._v02L2Path,
    );
    assert.equal(dnr.overruns, 0);
    assert.equal(dnr.emifa_writes, 0);
    assert.ok(dnr.p1_megpd_ratio > 0.68);
    assert.ok(dnr.p2_megpd_ratio < dnr.p1_megpd_ratio - 0.08);
    assert.ok(dnr.p3_megpd_ratio > dnr.p2_megpd_ratio + 0.06);
    assert.equal(dnr.p2_dnr_cur, 5);
    assert.equal(dnr.p2_dnr_prev, 5);
    assert.ok(dnr.p2_dnr_ramp > 0);
    // Disabling DNR (5 -> 0) triggers dsp_dnr_init once: resets cur=999, prev=0, ramp=0.
    assert.equal(dnr.p3_dnr_cur, 999);
    assert.equal(dnr.p3_dnr_prev, 0);
    assert.equal(dnr.p3_dnr_ramp, 0);
    // Re-enabling DNR (0 -> 5) starts cleanly from 0 ramp (strictly below phase 2's ramp).
    assert.equal(dnr.p4_dnr_prev, 5);
    assert.ok(dnr.p4_dnr_ramp > 0);
    assert.ok(dnr.p4_dnr_ramp < dnr.p2_dnr_ramp);

    const dnf = DspIdleEmuAcceptanceTests._runToggleProbe(
      "toggle-dnf",
      DspIdleEmuAcceptanceTests._v02L2Path,
    );
    assert.equal(dnf.overruns, 0);
    assert.equal(dnf.emifa_writes, 0);
    assert.ok(dnf.p1_megpd_ratio > 0.68);
    assert.ok(dnf.p2_megpd_ratio < dnf.p1_megpd_ratio - 0.05);
    assert.ok(dnf.p3_megpd_ratio > dnf.p2_megpd_ratio + 0.04);
    assert.equal(dnf.p2_dnf_cache, 1);
    assert.ok(dnf.p2_dnf_fcnt > 1);
    // Disabling DNF (1 -> 0) clears 0x11822006 so next 0 -> 1 triggers full stock LMS reset.
    assert.equal(dnf.p3_dnf_cache, 0);
    assert.equal(dnf.p4_dnf_cache, 1);
    assert.ok(dnf.p4_dnf_fcnt < dnf.p2_dnf_fcnt);
  }

  /** Execute dsp_auto_notch_gate and dsp_dnr_gate directly on native C674x core. */
  test_dsp_idle_phase2_gate_clamp_and_dispatch_units(): void {
    const res = DspIdleEmuAcceptanceTests._runGateUnitProbe(
      DspIdleEmuAcceptanceTests._v02L2Path,
      DspIdleEmuAcceptanceTests._placedSyms.dsp_dnr_gate,
      DspIdleEmuAcceptanceTests._placedSyms.dsp_auto_notch_gate,
    );
    assert.equal(res.clamp_rc, 0);
    assert.equal(res.clamp_mismatches, 0);
    assert.equal(res.callee_clobbers, 0);
    assert.equal(res.dnf_cached_after, 0);
    assert.ok(res.clamp_cycles < 1000);
    // DNR gate tail-branch targets and A4/B3 preservation
    assert.equal(res.dnr_on_pc, "0x1180da0c");
    assert.equal(res.dnr_on_a4, "0x1183d000");
    assert.equal(res.dnr_on_b3, "0x1183d200");
    assert.equal(res.dnr_reset_pc, "0x1180d800");
    assert.equal(res.dnr_reset_a4, "0x1183d000");
    assert.equal(res.dnr_reset_b3, "0x1183d200");
    assert.equal(res.dnr_off_pc, "0x1183d200");
  }
}
