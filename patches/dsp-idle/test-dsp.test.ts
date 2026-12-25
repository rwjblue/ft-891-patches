/** Exhaustive offline unit tests for patches/dsp-idle (zero vendor firmware required). */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { join } from "node:path";
import { describe, test } from "node:test";
import {
  EMIFA_CS2_END,
  EMIFA_CS2_START,
  assembleC674x,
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
const SPEC_PATH = join(PATCH_DIR, "patch.toml");

const CAVE_BASE = 0x11836700;
const CAVE_SIZE = 288;

function syntheticStockDat(): Uint8Array {
  return serializeDspDat(0x11802000, [
    [0x11802000, new Uint8Array(32)],
    [0x11809280, new Uint8Array(32)], // DNF + DNR call sites
    [0x1180eb20, new Uint8Array(32)], // includes ft891_scope hook 0x1180eb24
    [0x11812ec0, new Uint8Array(0xc0)], // INT7
    [0x11815160, new Uint8Array(32)], // main loop
  ]);
}

describe("patches/dsp-idle DSP target", () => {
  const spec = readDspPatchSpec(SPEC_PATH);
  const dsp = spec.dsp;
  const { regions, assembledObjs, placedSymbols } = linkDspTarget(dsp, spec.root);
  assert.equal(assembledObjs.length, 1);
  const obj = assembledObjs[0];

  test("spec metadata, allocations, and hardware guard", () => {
    assert.equal(spec.version, "0.2.2");
    assert.deepEqual(new Set(spec.targetNames), new Set(["dsp"]));
    assert.equal(dsp.release, "02-05");
    assert.equal(dsp.imageFormat, "dat-l2");
    assert.equal(dsp.hardwareGuard.codec, "CS4270");
    assert.deepEqual(dsp.hardwareGuard.compatibleVersions, ["02-05"]);
    assert.deepEqual(dsp.hardwareGuard.incompatibleVersions, ["02-06", "02-08"]);
    assert.deepEqual(spec.allocations.dspL2Ram, []);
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
    assert.equal(placedSymbols.dsp_idle_loop, CAVE_BASE);
    assert.equal(placedSymbols.check_idle, CAVE_BASE + 13 * 4);
    assert.equal(placedSymbols.dsp_dnr_gate, CAVE_BASE + 33 * 4);
    assert.equal(placedSymbols.dsp_auto_notch_gate, CAVE_BASE + 45 * 4);
    assert.equal(placedSymbols.dnf_clamp_loop, CAVE_BASE + 58 * 4);

    assert.equal(CAVE_SIZE / 4, 72);
    for (let idx = 0; idx < 72; idx++) {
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

  test("cave assembly round-trips and contains expected key ops", () => {
    const words: number[] = [];
    for (let i = 0; i < CAVE_SIZE; i += 4) words.push(readU32Le(obj.data, i));
    assert.equal(words.length, 72);
    assert.ok(words.includes(0x0001e000));
    assert.deepEqual(words.slice(-4), [0, 0, 0, 0]);
  });

  test("eight in-place L2 edits and hooks match assembled C674x words", () => {
    const allInPlace = new Map<number, number>(
      [...regions.slice(1), ...dsp.edits].map(r => [r.address, readU32Le(r.data, 0)]),
    );
    const expectedInPlace = new Map<number, number>([
      [0x1180928c, readU32Le(assembleC674x("CALLP.S2 0x118367b4, B3 ||", 0x1180928c).data)],
      [0x11809294, readU32Le(assembleC674x("CALLP.S2 0x11836784, B3 ||", 0x11809294).data)],
      [0x11812ed0, readU32Le(assembleC674x("CALLP.S2 0x1180e08c, B3", 0x11812ed0).data)],
      [0x11812ed4, 0x00000000],
      [0x11812f00, readU32Le(assembleC674x("MVK.S1 51, A1 ||", 0x11812f00).data)],
      [0x11812f64, 0x00000000],
      [0x11812f68, readU32Le(assembleC674x("MVK.L2 7, B0", 0x11812f68).data)],
      [0x11815170, readU32Le(assembleC674x("B.S1 0x11836700", 0x11815170).data)],
    ]);
    assert.deepEqual(allInPlace, expectedInPlace);
    assert.equal(allInPlace.get(0x1180928c), 0x105aa693);
    assert.equal(allInPlace.get(0x1180928c)! & 1, 1);
    assert.equal(allInPlace.get(0x11809294), 0x105aa093);
    assert.equal(allInPlace.get(0x11809294)! & 1, 1);
    assert.equal(allInPlace.get(0x11812ed0), 0x1ff63992);
    assert.equal(allInPlace.get(0x11812f00), 0x008019a9);
    assert.equal(allInPlace.get(0x11812f68), 0x001ca35a);
    assert.equal(allInPlace.get(0x11815170), 0x0042b410);
  });

  test("zero EMIFA references and static audit passes", () => {
    assert.deepEqual(findEmifaReferences(obj), []);
    for (const [name, addr] of Object.entries(dsp.symbols)) {
      assert.ok(
        !(addr >= EMIFA_CS2_START && addr < EMIFA_CS2_END),
        `symbol ${name} (${hexAddr(addr)}) must not target EMIFA NOR flash`,
      );
    }
    const verified = auditDspTarget(dsp, spec.root, { patchName: "dsp-idle" });
    assert.equal(verified, 72);
  });

  test("clean-room dat-l2 JSON and stacking overlap tests", () => {
    const dspDoc = buildDspDatL2Target(dsp, regions);
    assert.equal(dspDoc.format, "dat-l2");
    assert.equal(dspDoc.dsp_release, "02-05");
    assert.deepEqual(dspDoc.hardware_guard, {
      codec: "CS4270",
      compatible_versions: ["02-05"],
      incompatible_versions: ["02-06", "02-08"],
    });
    assert.equal(dspDoc.sections?.length, 1);
    assert.equal(dspDoc.sections?.[0].address, "0x11836700");
    assert.equal(dspDoc.regions?.length, 8);
    for (const row of dspDoc.regions ?? []) {
      assert.equal(row.expect, undefined);
    }

    const stock = syntheticStockDat();
    const sha = createHash("sha256").update(stock).digest("hex");
    const synthDoc = {
      id: "dsp-idle",
      targets: { dsp: { ...dspDoc, base_size: stock.length, base_sha256: sha } },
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
    const ab = composeDspDat(stock, [scopePeer, synthDoc]);
    const ba = composeDspDat(stock, [synthDoc, scopePeer]);
    assert.equal(ab.length, ba.length);
    const [, l2Ab] = decodeDspL2Image(ab);
    const [, l2Ba] = decodeDspL2Image(ba);
    assert.deepEqual(l2Ab, l2Ba);

    for (const clashAddr of ["0x1180928c", "0x11809294", "0x11815170"]) {
      const clashHook = {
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
      assert.throws(() => composeDspDat(stock, [synthDoc, clashHook]), /L2 byte collision/);
    }

    const clashCave = {
      id: "clash-cave",
      targets: {
        dsp: {
          base_size: stock.length,
          base_sha256: sha,
          format: "dat-l2",
          sections: [{ address: "0x118367e0", hex: "00".repeat(32) }],
          regions: [],
        },
      },
    };
    assert.throws(() => composeDspDat(stock, [synthDoc, clashCave]), /overlaps/);
  });
});
