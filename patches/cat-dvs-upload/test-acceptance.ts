/** Tri-MCU RadioSim acceptance tests for patches/cat-dvs-upload (DS01). */

import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  AcceptanceConfigError,
  AcceptanceTestCase,
  getActiveSession,
  SkipTestError,
} from "../../tools/acceptance.ts";
import {
  composeDspDat,
  decodeDspL2Image,
  DSP_TWO_SECTOR_CEILING,
  linkDspTarget,
  type DspPatchDocumentInput,
} from "../../tools/c674x/index.ts";
import {
  binutilsDir,
  linkTarget,
  patchDocument,
  readSpec,
  ROOT,
  toDspTargetSpec,
  type PatchDocument,
} from "../../tools/patchbuild.ts";
import type { RadioSim } from "../../tools/radiosim.ts";
import {
  applyStockDvsSentinel,
  decodeImaAdpcm,
  Ds01Client,
  type CatTransport,
} from "./dvs-upload.ts";

/** Adapter bridging Ds01Client to RadioSim's CAT UART. */
class RadioSimCatTransport implements CatTransport {
  readonly #sim: RadioSim;
  readonly #waitMs: number;

  constructor(sim: RadioSim, waitMs = 80) {
    this.#sim = sim;
    this.#waitMs = waitMs;
  }

  exchange(cmd: string): string {
    const reply = this.#sim.cat(cmd, { waitMs: this.#waitMs });
    if (!reply) {
      throw new Error(`no CAT reply for ${JSON.stringify(cmd)}`);
    }
    return reply;
  }

  sleep(_seconds: number): void {
    this.#sim.stepMs(20);
  }
}

function unpackInt16LE(bytes: Uint8Array): number[] {
  assert.equal(bytes.length % 2, 0);
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const out: number[] = [];
  for (let i = 0; i < bytes.length; i += 2) {
    out.push(dv.getInt16(i, true));
  }
  return out;
}

function buildPatchedImages(
  stockMain: Uint8Array,
  stockDsp: Uint8Array,
): { patchedMain: Uint8Array; patchedDsp: Uint8Array; dspDoc: PatchDocument } {
  const spec = readSpec(join(ROOT, "patches", "cat-dvs-upload", "patch.toml"));
  const td = mkdtempSync(join(tmpdir(), "ft891-cat-dvs-accept-"));
  let mainRegions;
  try {
    mainRegions = linkTarget(spec.targets.main, spec.root, binutilsDir(), null, join(td, "main"));
  } finally {
    rmSync(td, { recursive: true, force: true });
  }
  const patchedMain = Uint8Array.from(stockMain);
  for (const region of mainRegions) {
    patchedMain.set(region.data, region.address);
  }

  const linkedDsp = linkDspTarget(toDspTargetSpec(spec.targets.dsp), spec.root);
  const dspOnlySpec = { ...spec, targets: { dsp: spec.targets.dsp } };
  const dspDoc = patchDocument(
    dspOnlySpec,
    { dsp: linkedDsp.regions },
    { dsp: stockDsp },
    { stackable: true },
  );
  const patchedDsp = composeDspDat(stockDsp, [dspDoc as unknown as DspPatchDocumentInput]);
  return { patchedMain, patchedDsp, dspDoc };
}

export class CatDvsUploadAcceptanceTests extends AcceptanceTestCase {
  static _sim: RadioSim | null = null;
  static _patchedMain: Uint8Array | null = null;
  static _patchedDsp: Uint8Array | null = null;
  static _dspDoc: PatchDocument | null = null;

  static override setUpClass(): void {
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
    if (typeof (session.radiosim.RadioSim.prototype as Partial<RadioSim>).readDspDvsNor !== "function") {
      throw new SkipTestError(
        "RadioSim lacks readDspDvsNor(); pull latest ft-891-firmware-study",
      );
    }
    const { patchedMain, patchedDsp, dspDoc } = buildPatchedImages(
      session.stockMain,
      session.stockDsp,
    );
    const sim = new session.radiosim.RadioSim(patchedMain, session.stockPanel, {
      dspImage: patchedDsp,
      dspAot: true,
      dspAllowDvsFlash: true,
    }) as RadioSim;
    try {
      sim.bootToOperating();
    } catch (err) {
      sim.close();
      throw err;
    }
    CatDvsUploadAcceptanceTests._patchedMain = patchedMain;
    CatDvsUploadAcceptanceTests._patchedDsp = patchedDsp;
    CatDvsUploadAcceptanceTests._dspDoc = dspDoc;
    CatDvsUploadAcceptanceTests._sim = sim;
  }

  static override tearDownClass(): void {
    if (CatDvsUploadAcceptanceTests._sim !== null) {
      CatDvsUploadAcceptanceTests._sim.close();
      CatDvsUploadAcceptanceTests._sim = null;
    }
  }

  get #sim(): RadioSim {
    assert.ok(CatDvsUploadAcceptanceTests._sim !== null, "RadioSim not initialized");
    return CatDvsUploadAcceptanceTests._sim;
  }

  override setUp(): void {
    const sim = this.#sim;
    sim.cat("TX0;", { waitMs: 80 });
    sim.cat("DS01A;", { waitMs: 80 });
    sim.stepMs(60);
  }

  #client(): Ds01Client {
    return new Ds01Client(new RadioSimCatTransport(this.#sim));
  }

  async test_probe_non_ds01_fallback_and_erase(): Promise<void> {
    const sim = this.#sim;
    assert.equal(sim.cat("ID;", { waitMs: 80 }), "ID0650;");
    assert.equal(sim.cat("DS;", { waitMs: 80 }), "?;");
    assert.equal(sim.cat("DS00;", { waitMs: 80 }), "?;");

    const client = this.#client();
    const info = await client.probe({ pollDelay: 0 });
    assert.equal(info.ready, true);
    assert.notEqual(info.dspStat & 0x8000, 0);
    assert.equal(info.uploadMode, 0);
    assert.equal(info.dvsStage, 0);

    const beforeWrites = sim.dspRtStatus().emifaWrites;
    await client.erase(1, { pollDelay: 0 });
    const rt = sim.dspRtStatus();
    // 8 x 64 KiB sectors x 6 CFI cycles
    assert.equal(rt.emifaWrites - beforeWrites, 48);
    assert.equal(rt.emifaSblFaults, 0);
    assert.deepEqual(sim.readDspDvsNor(0x60180000, 32), new Uint8Array(32).fill(0xff));
  }

  async test_raw_bit_exact_upload_readback_and_stock_playback(): Promise<void> {
    const sim = this.#sim;
    const client = this.#client();
    const samples: number[] = [];
    for (let i = 0; i < 480; i++) {
      samples.push(Math.round(12000 * Math.sin((2.0 * Math.PI * 750.0 * i) / 12000.0)));
    }
    const adpcm = await client.uploadSamples(1, samples, { mode: "raw", pollDelay: 0 });
    const expected = applyStockDvsSentinel(decodeImaAdpcm(adpcm));

    const rt = sim.dspRtStatus();
    assert.equal(rt.emifaSblFaults, 0);
    assert.ok(rt.emifaWrites > 48);

    const norBytes = sim.readDspDvsNor(0x60180000, expected.length * 2);
    const norSamples = unpackInt16LE(norBytes);
    assert.deepEqual(norSamples, expected);
    // First halfword past clip must remain erased 0xFFFF sentinel
    assert.deepEqual(
      sim.readDspDvsNor(0x60180000 + expected.length * 2, 4),
      new Uint8Array([0xff, 0xff, 0xff, 0xff]),
    );

    const { samples: dlSamples } = await client.downloadSamples(1, {
      maxBytes: (expected.length + 16) * 2,
      pollDelay: 0,
    });
    assert.deepEqual(dlSamples, expected);

    // Stock playback must execute cleanly with zero overruns or SBL faults
    sim.cat("PB01;", { waitMs: 100 });
    sim.stepMs(200);
    const rtPb = sim.dspRtStatus();
    assert.equal(rtPb.cpuStatus, 0);
    assert.equal(rtPb.audioFrameOverruns, 0);
    assert.equal(rtPb.emifaSblFaults, 0);
  }

  async test_processed_mode_runs_tx_chain_and_speech_processor(): Promise<void> {
    const sim = this.#sim;
    const client = this.#client();
    const samples: number[] = [];
    for (let i = 0; i < 480; i++) {
      samples.push(Math.round(10000 * Math.sin((2.0 * Math.PI * 750.0 * i) / 12000.0)));
    }

    // Ensure SSB mode (USB = MD02) with Speech Processor OFF first -> CH2
    sim.cat("MD02;", { waitMs: 80 });
    sim.cat("PR00;", { waitMs: 80 });
    const adpcm = await client.uploadSamples(2, samples, { mode: "processed", pollDelay: 0 });
    const rawExpected = applyStockDvsSentinel(decodeImaAdpcm(adpcm));

    const procOffBytes = Uint8Array.from(sim.readDspDvsNor(0x60200000, rawExpected.length * 2));
    const procOffSamples = unpackInt16LE(procOffBytes);
    const { samples: dlCh2 } = await client.downloadSamples(2, {
      maxBytes: (rawExpected.length + 16) * 2,
      pollDelay: 0,
    });
    assert.deepEqual(dlCh2, procOffSamples);
    assert.notDeepEqual(procOffSamples, rawExpected);
    assert.ok(procOffSamples.filter(s => Math.abs(s) > 100).length > 300);

    // Enable TX Speech Processor (PR01; PL080;) -> CH3 and confirm waveform changes
    sim.cat("PR01;", { waitMs: 80 });
    sim.cat("PL080;", { waitMs: 80 });
    await client.uploadSamples(3, samples, { mode: "processed", pollDelay: 0 });
    const procOnBytes = sim.readDspDvsNor(0x60280000, rawExpected.length * 2);
    const procOnSamples = unpackInt16LE(procOnBytes);
    assert.notDeepEqual(procOnSamples, procOffSamples);
    // CH2 remained untouched when CH3 was erased & written
    assert.deepEqual(sim.readDspDvsNor(0x60200000, rawExpected.length * 2), procOffBytes);

    // Stock playback of CH3 runs cleanly
    sim.cat("PB03;", { waitMs: 100 });
    sim.stepMs(200);
    const rt = sim.dspRtStatus();
    assert.equal(rt.cpuStatus, 0);
    assert.equal(rt.emifaSblFaults, 0);
  }

  async test_tx_active_refusal_and_abort_recovery(): Promise<void> {
    const sim = this.#sim;
    const client = this.#client();
    const info = await client.probe({ pollDelay: 0 });
    assert.equal(info.ready, true);

    // Abort mid-upload must return cleanly to upload_mode=0, dvs_stage=0
    assert.equal(sim.cat("DS01S1R;", { waitMs: 80 }), "DS01S1R;");
    assert.equal(sim.cat("DS01A;", { waitMs: 80 }), "DS01A0;");
    sim.stepMs(100);
    const st = await client.probe({ pollDelay: 0 });
    assert.equal(st.uploadMode, 0);
    assert.equal(st.dvsStage, 0);

    // While TX is active, DS01S must refuse with ?;
    sim.cat("TX1;", { waitMs: 100 });
    try {
      assert.equal(sim.cat("DS01S1P;", { waitMs: 80 }), "?;");
      assert.equal(sim.cat("DS01E1;", { waitMs: 80 }), "?;");
    } finally {
      sim.cat("TX0;", { waitMs: 100 });
    }
  }

  async test_unpatched_stock_dsp_refuses_upload_and_readback(): Promise<void> {
    const session = getActiveSession();
    assert.ok(CatDvsUploadAcceptanceTests._patchedMain !== null && session.stockDsp !== null);
    const stockDspSim = new session.radiosim.RadioSim(
      CatDvsUploadAcceptanceTests._patchedMain,
      session.stockPanel,
      {
        dspImage: session.stockDsp,
        dspAot: true,
        dspAllowDvsFlash: true,
      },
    ) as RadioSim;
    try {
      stockDspSim.bootToOperating();
      const client = new Ds01Client(new RadioSimCatTransport(stockDspSim));
      await assert.rejects(
        () => client.probe({ attempts: 3, pollDelay: 0 }),
        /DSP cave signature/,
      );
      assert.equal(stockDspSim.cat("DS01E1;", { waitMs: 80 }), "?;");
      assert.equal(stockDspSim.cat("DS01S1P;", { waitMs: 80 }), "?;");
      assert.equal(stockDspSim.cat("DS01R1000000;", { waitMs: 80 }), "?;");
    } finally {
      stockDspSim.close();
    }
  }

  test_three_way_dsp_stacking_with_dsp_idle_and_scope(): void {
    const session = getActiveSession();
    assert.ok(session.stockDsp !== null && CatDvsUploadAcceptanceTests._dspDoc !== null);
    const idleSpec = readSpec(join(ROOT, "patches", "dsp-idle", "patch.toml"));
    const linkedIdle = linkDspTarget(toDspTargetSpec(idleSpec.targets.dsp), idleSpec.root);
    const idleDoc = patchDocument(
      idleSpec,
      { dsp: linkedIdle.regions },
      { dsp: session.stockDsp },
      { stackable: true },
    );
    const docs: DspPatchDocumentInput[] = [
      CatDvsUploadAcceptanceTests._dspDoc as unknown as DspPatchDocumentInput,
      idleDoc as unknown as DspPatchDocumentInput,
    ];
    if (session.flashPatchesDir !== null) {
      const scopePath = join(session.flashPatchesDir, "ft891_scope.patch.json");
      if (existsSync(scopePath) && statSync(scopePath).isFile()) {
        docs.push(JSON.parse(readFileSync(scopePath, "utf8")) as DspPatchDocumentInput);
      }
    }

    const fwd = composeDspDat(session.stockDsp, docs);
    const rev = composeDspDat(session.stockDsp, [...docs].reverse());
    assert.ok(fwd.length <= DSP_TWO_SECTOR_CEILING);
    assert.ok(rev.length <= DSP_TWO_SECTOR_CEILING);
    const [, fwdL2] = decodeDspL2Image(fwd);
    const [, revL2] = decodeDspL2Image(rev);
    assert.deepEqual(fwdL2, revL2);
  }
}
