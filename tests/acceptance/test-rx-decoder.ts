/** DSP 02-05 IF-to-UART decoder experiment; no MAIN or PANEL patch. */

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  AcceptanceConfigError,
  AcceptanceTestCase,
  discoverStudyDir,
  getActiveSession,
  readUpstreamPatch,
} from "../../tools/acceptance.ts";
import {
  bytesEqual,
  composeDspDat,
  decodeDspL2Image,
  DSP_TWO_SECTOR_CEILING,
  encodeDspHook,
  linkDspTarget,
  type DspPatchDocumentInput,
} from "../../tools/c674x/index.ts";
import { ROOT, patchDocument, readSpec, toDspTargetSpec } from "../../tools/patchbuild.ts";
import { buildCoreRlib } from "../../tools/radiosim.ts";

const FIXTURE = join(import.meta.dirname, "rx-decoder");

function buildDspDocument(specPath: string, stock: Uint8Array): DspPatchDocumentInput {
  const spec = readSpec(specPath);
  const dspTarget = toDspTargetSpec(spec.targets.dsp);
  const { regions } = linkDspTarget(dspTarget, spec.root);
  return patchDocument(spec, { dsp: regions }, { dsp: stock }, { stackable: true }) as unknown as DspPatchDocumentInput;
}

export class RxDecoderTests extends AcceptanceTestCase {
  test_receive(): void {
    let session;
    try {
      session = getActiveSession();
    } catch (err) {
      if (err instanceof AcceptanceConfigError) {
        this.skip(err.message);
      }
      throw err;
    }

    const stock = session.stockDsp;
    if (stock === null) {
      this.skip("DSP 02-05 required (--zip or --dsp)");
    }

    const [, image] = decodeDspL2Image(stock);
    // Don't include firmware bytes in CI diagnostics on a mismatch.
    const expected = encodeDspHook(0x1180929c, "callp", 0x11811e8c, { parallel: true });
    assert.ok(bytesEqual(image.subarray(0x929c, 0x92a0), expected), "unexpected Contour call");

    const detector = buildDspDocument(join(FIXTURE, "fixture.toml"), stock);
    const solo = composeDspDat(stock, [detector]);
    const studyDir = discoverStudyDir(session.studyDir);
    const rlib = buildCoreRlib(studyDir);

    const work = mkdtempSync(join(tmpdir(), "ft891-rx-decoder-probe-"));
    try {
      const stockPath = join(work, "stock.dat");
      const probeDatPath = join(work, "probe.dat");
      writeFileSync(stockPath, stock);
      writeFileSync(probeDatPath, solo);

      const cc = process.env.CC || "cc";
      const objPath = join(work, "decoder_ffi.o");
      const libPath = join(work, "libdecoder.a");
      const cProc = spawnSync(
        cc,
        [
          "-std=c99",
          "-O2",
          "-Wall",
          "-Wextra",
          "-Werror",
          `-I${FIXTURE}`,
          "-c",
          join(FIXTURE, "decoder_ffi.c"),
          "-o",
          objPath,
        ],
        { cwd: work, encoding: "utf8" },
      );
      assert.equal(cProc.status, 0, `cc decoder_ffi.c failed:\n${cProc.stderr}`);

      const arProc = spawnSync("ar", ["rcs", libPath, objPath], { cwd: work, encoding: "utf8" });
      assert.equal(arProc.status, 0, `ar libdecoder.a failed:\n${arProc.stderr}`);

      const rustc = (process.env.RUSTC ?? "").trim() || "rustc";
      const probeBin = join(work, "probe");
      const rProc = spawnSync(
        rustc,
        [
          "--edition=2024",
          "-O",
          "--extern",
          `ft891_sim_core=${rlib}`,
          "-L",
          `native=${work}`,
          "-l",
          "static=decoder",
          join(FIXTURE, "probe.rs"),
          "-o",
          probeBin,
        ],
        { cwd: work, encoding: "utf8" },
      );
      assert.equal(rProc.status, 0, `rustc probe.rs failed:\n${rProc.stderr}`);

      const runProc = spawnSync(probeBin, [stockPath, probeDatPath], {
        cwd: work,
        encoding: "utf8",
        timeout: 360_000,
      });
      assert.equal(
        runProc.status,
        0,
        `rx-decoder probe failed (rc=${runProc.status}):\n${runProc.stderr}\n${runProc.stdout}`,
      );
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }

  test_dsp_stack(): void {
    let session;
    try {
      session = getActiveSession();
    } catch (err) {
      if (err instanceof AcceptanceConfigError) {
        this.skip(err.message);
      }
      throw err;
    }

    const stock = session.stockDsp;
    if (stock === null || session.flashPatchesDir === null) {
      this.skip("DSP 02-05 and pinned scope patch required");
    }

    const detector = buildDspDocument(join(FIXTURE, "fixture.toml"), stock);
    const idle = buildDspDocument(join(ROOT, "patches/dsp-idle/patch.toml"), stock);
    const scope = JSON.parse(
      Buffer.from(readUpstreamPatch(join(session.flashPatchesDir, "ft891_scope.patch.json"))).toString("utf8"),
    ) as DspPatchDocumentInput;

    const first = composeDspDat(stock, [detector, idle, scope]);
    const last = composeDspDat(stock, [scope, idle, detector]);
    assert.ok(first.length <= DSP_TWO_SECTOR_CEILING, `stacked size ${first.length} > 0x20000`);
    assert.equal(
      createHash("sha256").update(decodeDspL2Image(first)[1]).digest("hex"),
      createHash("sha256").update(decodeDspL2Image(last)[1]).digest("hex"),
    );
  }
}
