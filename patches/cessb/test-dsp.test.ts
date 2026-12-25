/** Exhaustive offline unit tests for patches/cessb (zero vendor firmware required). */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { dirname, join } from "node:path";
import { describe, test } from "node:test";
import {
  DSP_TWO_SECTOR_CEILING,
  EMIFA_CS2_END,
  EMIFA_CS2_START,
  FT891_SCOPE_DAT_SIZE,
  auditDspTarget,
  buildDspDatL2Target,
  bytesToHex,
  composeDspDat,
  decodeDspL2Image,
  findEmifaReferences,
  hexAddr,
  hexWord,
  linkDspTarget,
  packU32Le,
  readDspPatchSpec,
  readU32Le,
  serializeDspDat,
} from "../../tools/c674x/index.ts";

const PATCH_DIR = import.meta.dirname;
const PATCHES_ROOT = dirname(PATCH_DIR);
const SPEC_PATH = join(PATCH_DIR, "patch.toml");

const CAVE_BASE = 0x11836000;
const CAVE_SIZE = 1632;
const RAM_BASE = 0x11839000;
const RAM_END = 0x11839d00;

function syntheticStockDat(): Uint8Array {
  return serializeDspDat(0x11802000, [
    [0x11802000, new Uint8Array(32)],
    [0x11804060, new Uint8Array(32)], // cat-dvs-upload INT5 hook (0x11804064)
    [0x11809280, new Uint8Array(32)], // dsp-idle DNR/DNF hooks
    [0x1180a6c0, new Uint8Array(32)], // cessb_proc_bypass hook (0x1180a6cc)
    [0x1180eb20, new Uint8Array(32)], // ft891_scope hook (0x1180eb24)
    [0x1180ebe0, new Uint8Array(32)], // cat-dvs-upload UART0 cmd hook (0x1180ebe0)
    [0x1180ec60, new Uint8Array(32)], // cat-dvs-upload UART0 poll hook (0x1180ec70)
    [0x11812ec0, new Uint8Array(0xc0)], // dsp-idle INT7 edits
    [0x11815160, new Uint8Array(32)], // dsp-idle main loop hook
    [0x11815c60, new Uint8Array(32)], // cessb_mod_ssb_hook (0x11815c70)
  ]);
}

describe("patches/cessb DSP target", () => {
  const spec = readDspPatchSpec(SPEC_PATH);
  const dsp = spec.dsp;
  const { regions, assembledObjs, placedSymbols } = linkDspTarget(dsp, spec.root);
  assert.equal(assembledObjs.length, 1);
  const obj = assembledObjs[0];

  test("spec metadata, allocations, and hardware guard", () => {
    assert.equal(spec.version, "0.2.2");
    assert.deepEqual(spec.conflicts, []);
    assert.deepEqual(new Set(spec.targetNames), new Set(["main", "dsp"]));
    assert.deepEqual(spec.requires, ["menu-bus"]);
    assert.deepEqual(spec.menuNumbers, ["19-13"]);
    assert.equal(dsp.release, "02-05");
    assert.equal(dsp.imageFormat, "dat-l2");
    assert.equal(dsp.hardwareGuard.codec, "CS4270");
    assert.deepEqual(dsp.hardwareGuard.compatibleVersions, ["02-05"]);
    assert.deepEqual(dsp.hardwareGuard.incompatibleVersions, ["02-06", "02-08"]);
    assert.equal(spec.allocations.dspL2Ram.length, 1);
    assert.deepEqual(
      [spec.allocations.dspL2Ram[0].start, spec.allocations.dspL2Ram[0].end],
      [RAM_BASE, RAM_END],
    );
    assert.equal(spec.allocations.dspL2Cave.length, 1);
    assert.deepEqual(
      [spec.allocations.dspL2Cave[0].start, spec.allocations.dspL2Cave[0].end],
      [CAVE_BASE, CAVE_BASE + CAVE_SIZE],
    );
  });

  test("cave size, alignment, and packet safety", () => {
    assert.equal(obj.baseAddress, CAVE_BASE);
    assert.equal(obj.data.length, CAVE_SIZE);
    assert.equal(obj.data.length % 32, 0);
    assert.equal(placedSymbols.cessb_proc_bypass, CAVE_BASE);
    for (const name of [
      "cessb_mod_ssb_hook",
      "cessb_fir_pair",
      "cessb_mag_sq",
      "cessb_scale_mag",
      "cessb_div_scale",
      "cessb_weaver_rot",
      "cessb_weaver_lut",
      "cessb_consts",
      "cessb_poly_q15",
      "cessb_fir_q15",
    ]) {
      assert.ok(Object.hasOwn(placedSymbols, name), `missing symbol ${name}`);
    }

    for (const insn of obj.instructions) {
      if (!insn.isData && (insn.address & 0x1f) === 0x1c) {
        assert.notEqual(
          insn.word >>> 28,
          0xe,
          `code word 7 at ${hexAddr(insn.address)} has compact nibble 0xE: ${hexWord(insn.word)}`,
        );
      }
    }
  });

  test("hooks preserve parallel p-bit", () => {
    const edits = new Map(regions.slice(1).map(r => [r.address, readU32Le(r.data, 0)]));
    assert.deepEqual(new Set(edits.keys()), new Set([0x1180a6cc, 0x11815c70]));
    for (const [addr, word] of edits) {
      assert.equal(word & 1, 1, `hook at ${hexAddr(addr)} must preserve p=1`);
      assert.equal((word >>> 28) & 0xf, 0x1, `hook at ${hexAddr(addr)} must be CALLP`);
    }
  });

  test("zero EMIFA references and static audit passes", () => {
    assert.deepEqual(findEmifaReferences(obj), []);
    for (const [name, addr] of Object.entries(dsp.symbols)) {
      assert.ok(
        !(addr >= EMIFA_CS2_START && addr < EMIFA_CS2_END),
        `symbol ${name} (${hexAddr(addr)}) must not target EMIFA NOR flash`,
      );
    }
    const verified = auditDspTarget(dsp, spec.root, { patchName: "cessb" });
    assert.ok(verified > 300);
  });

  test("clean-room dat-l2 and 4-way stack under 2-sector ceiling", () => {
    const dspDoc = buildDspDatL2Target(dsp, regions);
    assert.equal(dspDoc.format, "dat-l2");
    assert.equal(dspDoc.dsp_release, "02-05");
    assert.equal(dspDoc.sections?.length, 1);
    assert.equal(dspDoc.sections?.[0].address, "0x11836000");
    assert.equal(dspDoc.regions?.length, 2);
    for (const row of dspDoc.regions ?? []) {
      assert.equal(row.expect, undefined);
    }

    const idleSpec = readDspPatchSpec(join(PATCHES_ROOT, "dsp-idle/patch.toml"));
    const idleLinked = linkDspTarget(idleSpec.dsp, idleSpec.root);
    const dvsSpec = readDspPatchSpec(join(PATCHES_ROOT, "cat-dvs-upload/patch.toml"));
    const dvsLinked = linkDspTarget(dvsSpec.dsp, dvsSpec.root);

    const fourWayTotal =
      FT891_SCOPE_DAT_SIZE +
      (idleLinked.assembledObjs[0].data.length + 8) +
      (dvsLinked.assembledObjs[0].data.length + 8) +
      (obj.data.length + 8);
    assert.ok(fourWayTotal <= DSP_TWO_SECTOR_CEILING);

    const stock = syntheticStockDat();
    const sha = createHash("sha256").update(stock).digest("hex");
    const cessbSynth = {
      id: "cessb",
      targets: { dsp: { ...dspDoc, base_size: stock.length, base_sha256: sha } },
    };
    const idleDoc = buildDspDatL2Target(idleSpec.dsp, idleLinked.regions);
    const idleSynth = {
      id: "dsp-idle",
      targets: { dsp: { ...idleDoc, base_size: stock.length, base_sha256: sha } },
    };
    const dvsDoc = buildDspDatL2Target(dvsSpec.dsp, dvsLinked.regions);
    const dvsSynth = {
      id: "cat-dvs-upload",
      targets: { dsp: { ...dvsDoc, base_size: stock.length, base_sha256: sha } },
    };
    const scopePeer = {
      id: "synthetic-scope",
      targets: {
        dsp: {
          base_size: stock.length,
          base_sha256: sha,
          format: "dat-l2",
          sections: [{ address: "0x1183f000", hex: "00".repeat(64) }],
          regions: [{ offset: "0x1180eb24", hex: bytesToHex(packU32Le(0x10609c13)) }],
        },
      },
    };

    const abcd = composeDspDat(stock, [scopePeer, idleSynth, dvsSynth, cessbSynth]);
    const dcba = composeDspDat(stock, [cessbSynth, dvsSynth, idleSynth, scopePeer]);
    assert.equal(abcd.length, dcba.length);
    const [, l2Abcd] = decodeDspL2Image(abcd);
    const [, l2Dcba] = decodeDspL2Image(dcba);
    assert.deepEqual(l2Abcd, l2Dcba);

    for (const clashAddr of ["0x1180a6cc", "0x11815c70"]) {
      const clash = {
        id: `clash-${clashAddr}`,
        targets: {
          dsp: {
            base_size: stock.length,
            base_sha256: sha,
            format: "dat-l2",
            sections: [],
            regions: [{ offset: clashAddr, hex: "00000000" }],
          },
        },
      };
      assert.throws(() => composeDspDat(stock, [cessbSynth, clash]), /L2 byte collision/);
    }
  });
});
