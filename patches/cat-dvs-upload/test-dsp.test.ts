/** Offline unit tests for patches/cat-dvs-upload DSP 02-05 target (zero stock firmware required). */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { join } from "node:path";
import { describe, test } from "node:test";
import {
  DSP_TWO_SECTOR_CEILING,
  auditDspTarget,
  buildDspDatL2Target,
  composeDspDat,
  decodeDspL2Image,
  findEmifaReferences,
  hexAddr,
  hexWord,
  linkDspTarget,
  readDspPatchSpec,
  readU32Le,
  serializeDspDat,
} from "../../tools/c674x/index.ts";

const PATCH_DIR = import.meta.dirname;
const SPEC_PATH = join(PATCH_DIR, "patch.toml");

const CAVE_BASE = 0x11836900;
const CAVE_SIZE = 1088;

function syntheticStockDat(): Uint8Array {
  return serializeDspDat(0x11802000, [
    [0x11802000, new Uint8Array(32)],
    [0x11804060, new Uint8Array(32)], // INT5 non-TX DVS recording hook @ 0x11804064
    [0x1180eb20, new Uint8Array(32)], // ft891_scope hook @ 0x1180EB24
    [0x1180ebe0, new Uint8Array(32)], // UART0 3-byte write ACK @ 0x1180EBE0
    [0x1180ec60, new Uint8Array(32)], // UART0 1-byte poll @ 0x1180EC70
  ]);
}

describe("patches/cat-dvs-upload DSP target", () => {
  const spec = readDspPatchSpec(SPEC_PATH);
  const dsp = spec.dsp;
  const { regions, assembledObjs, placedSymbols } = linkDspTarget(dsp, spec.root);
  assert.equal(assembledObjs.length, 1);
  const obj = assembledObjs[0];

  test("spec metadata, allocations, and hardware guard", () => {
    assert.equal(spec.version, "0.1.2");
    assert.deepEqual(spec.conflicts, []);
    assert.deepEqual(new Set(spec.targetNames), new Set(["main", "dsp"]));
    assert.equal(dsp.release, "02-05");
    assert.equal(dsp.imageFormat, "dat-l2");
    assert.equal(dsp.allowDvsNorReads, true);
    assert.equal(dsp.hardwareGuard.codec, "CS4270");
    assert.deepEqual(dsp.hardwareGuard.compatibleVersions, ["02-05"]);
    assert.deepEqual(dsp.hardwareGuard.incompatibleVersions, ["02-06", "02-08"]);
    assert.equal(spec.allocations.dspL2Ram.length, 1);
    assert.deepEqual(
      [spec.allocations.dspL2Ram[0].start, spec.allocations.dspL2Ram[0].end],
      [0x11838000, 0x11838480],
    );
    assert.equal(spec.allocations.dspL2Cave.length, 1);
    assert.deepEqual(
      [spec.allocations.dspL2Cave[0].start, spec.allocations.dspL2Cave[0].end],
      [CAVE_BASE, CAVE_BASE + CAVE_SIZE],
    );
  });

  test("cave alignment, entry symbols, and word-7 safety", () => {
    assert.equal(obj.baseAddress, CAVE_BASE);
    assert.equal(obj.data.length, CAVE_SIZE);
    assert.equal(obj.data.length % 32, 0);
    for (const sym of [
      "dsp_upload_cmd_hook",
      "dsp_upload_poll_hook",
      "dsp_upload_int5_hook",
      "adpcm_step_table",
    ]) {
      assert.ok(Object.hasOwn(placedSymbols, sym), `missing symbol ${sym}`);
    }

    for (let idx = 0; idx < CAVE_SIZE / 4; idx++) {
      const addr = CAVE_BASE + idx * 4;
      const word = readU32Le(obj.data, idx * 4);
      if ((addr & 0x1f) === 0x1c) {
        assert.notEqual(
          word >>> 28,
          0xe,
          `word 7 at ${hexAddr(addr)} has compact header nibble 0xE: ${hexWord(word)}`,
        );
      }
    }
  });

  test("static audit and EMIFA read-only discipline", () => {
    const audited = auditDspTarget(dsp, spec.root);
    assert.ok(audited > 200);
    // Without allowDvsNorReads, the DVS NOR readback address range is flagged
    assert.notEqual(findEmifaReferences(obj, { allowDvsNorReads: false }).length, 0);
    // With allowDvsNorReads: true, zero SBL/write violations exist
    assert.deepEqual(findEmifaReferences(obj, { allowDvsNorReads: true }), []);
  });

  test("three hooks preserve parallel bit and synthetic .dat composes", () => {
    const hookAddrs = dsp.hooks.map(h => h.address);
    assert.deepEqual(hookAddrs, [0x11804064, 0x1180ebe0, 0x1180ec70]);
    for (const h of dsp.hooks) assert.equal(h.parallel, true);

    const stockDat = syntheticStockDat();
    const dspDoc = buildDspDatL2Target(dsp, regions);
    for (const row of dspDoc.regions ?? []) {
      assert.equal(row.expect, undefined);
    }

    const synthDoc = {
      id: "cat-dvs-upload",
      targets: {
        dsp: {
          ...dspDoc,
          base_size: stockDat.length,
          base_sha256: createHash("sha256").update(stockDat).digest("hex"),
        },
      },
    };
    const composed = composeDspDat(stockDat, [synthDoc]);
    assert.ok(composed.length <= DSP_TWO_SECTOR_CEILING);
    const [, l2] = decodeDspL2Image(composed);
    for (const addr of hookAddrs) {
      const word = readU32Le(l2, addr - 0x11800000);
      assert.equal(word & 1, 1, `hook at ${hexAddr(addr)} lost parallel p-bit`);
    }
  });
});
