/** Offline unit tests for tools/c674x/ and [target.dsp] build/audit support. */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, test, type TestContext } from "node:test";
import { verifyDspPatchComposition } from "../tools/acceptance.ts";
import {
  DSP_DVS_NOR_WRITERS,
  DSP_TWO_SECTOR_CEILING,
  FT891_SCOPE_DAT_SIZE,
  STOCK_DSP_DAT_SIZE,
  assembleC674x,
  auditDspCfg,
  auditDspTarget,
  buildDspDatL2Target,
  bytesToHex,
  composeDspDat,
  decodeDspL2Image,
  encodeDspHook,
  hexAddr,
  hexToBytes,
  linkDspTarget,
  packU32Le,
  parseDspDat,
  readDspPatchSpec,
  readU32Le,
  serializeDspDat,
  type DspPatchDocumentInput,
} from "../tools/c674x/index.ts";
import { patchDocument, readSpec, toDspTargetSpec } from "../tools/patchbuild.ts";

const REPO_ROOT = resolve(import.meta.dirname, "..");

function makeTempDir(t: TestContext): string {
  const root = mkdtempSync(join(tmpdir(), "ft891-c674x-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return root;
}

function sha256Hex(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

function packWords(...words: number[]): Uint8Array {
  const out = new Uint8Array(words.length * 4);
  const view = new DataView(out.buffer);
  for (let i = 0; i < words.length; i++) view.setUint32(i * 4, words[i] >>> 0, true);
  return out;
}

function unpackWords(data: Uint8Array): number[] {
  assert.equal(data.length % 4, 0);
  const view = new DataView(data.buffer, data.byteOffset, data.byteLength);
  const out: number[] = [];
  for (let i = 0; i < data.length; i += 4) out.push(view.getUint32(i, true));
  return out;
}

function syntheticStockDat(): Uint8Array {
  const entry = 0x11802000;
  const sec0 = new Uint8Array(32); // 32 B @ 0x11802000
  const sec1 = new Uint8Array(64); // 64 B @ 0x11810000
  return serializeDspDat(entry, [
    [0x11802000, sec0],
    [0x11810000, sec1],
  ]);
}

function makeLegacyDatPatch(
  stockDat: Uint8Array,
  editL2Addr: number,
  editBytes: Uint8Array,
  newSecAddr: number,
  newSecData: Uint8Array,
): DspPatchDocumentInput {
  const table = parseDspDat(stockDat);
  const targetSec = table.sections.find(
    s => s.address <= editL2Addr && editL2Addr < s.end,
  );
  assert.ok(targetSec, "editL2Addr must fall in a stock section");
  const editFileOff = targetSec.fileOffset + (editL2Addr - targetSec.address);

  const patchedSecs: Array<[number, Uint8Array]> = [];
  for (const s of table.sections) {
    const buf = new Uint8Array(s.data);
    if (s.address === targetSec.address) {
      buf.set(editBytes, editL2Addr - s.address);
    }
    patchedSecs.push([s.address, buf]);
  }
  patchedSecs.push([newSecAddr, newSecData]);
  const patchedDat = serializeDspDat(table.entryPoint, patchedSecs);

  const termOff = stockDat.length - 4;
  return {
    id: "synthetic_legacy",
    name: "Synthetic Legacy DSP Patch",
    version: "1.0",
    note: "Unit test fixture.",
    targets: {
      dsp: {
        base_name: "SYNTH.dat",
        base_size: stockDat.length,
        base_sha256: sha256Hex(stockDat),
        result_sha256: sha256Hex(patchedDat),
        format: "dat",
        result_size: patchedDat.length,
        regions: [
          {
            offset: "0x0",
            hex: bytesToHex(patchedDat.subarray(0, 8)),
            expect: bytesToHex(stockDat.subarray(0, 8)),
          },
          {
            offset: hexAddr(editFileOff),
            hex: bytesToHex(editBytes),
            expect: bytesToHex(stockDat.subarray(editFileOff, editFileOff + editBytes.length)),
          },
          {
            offset: hexAddr(termOff),
            hex: bytesToHex(patchedDat.subarray(termOff, termOff + 4)),
            expect: bytesToHex(stockDat.subarray(termOff, termOff + 4)),
          },
          {
            offset: hexAddr(stockDat.length),
            hex: bytesToHex(patchedDat.subarray(stockDat.length)),
          },
        ],
      },
    },
  };
}

function writeDspSpec(
  root: string,
  asm: string,
  options?: {
    extraTarget?: string;
    guardLines?: string;
    size?: number;
  },
): string {
  const pdir = join(root, "demo-dsp");
  mkdirSync(pdir, { recursive: true });
  writeFileSync(join(pdir, "dsp_entry.s"), asm, "utf8");
  const guardLines =
    options?.guardLines ??
    'hardware_codec = "CS4270"\n' +
      'compatible_dsp_versions = ["02-05"]\n' +
      'incompatible_dsp_versions = ["02-06", "02-08"]\n';
  const sizeLine = options?.size !== undefined ? `size = ${options.size}\n` : "";
  const extraTarget = options?.extraTarget ?? "";
  const specPath = join(pdir, "patch.toml");
  writeFileSync(
    specPath,
    `name = "Demo DSP"
version = "0.1.0"
note = "Unit test DSP spec."

[testing]
status = "cpu"

[target.dsp]
release = "02-05"
${guardLines}
[[target.dsp.place]]
address = 0x1183e000
sources = ["dsp_entry.s"]
over = "erased"
${sizeLine}
[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_entry"
${extraTarget}
`,
    "utf8",
  );
  return specPath;
}

describe("C674x assembler", () => {
  function word(asm: string, base = 0x1183e000, symbols?: Record<string, number>): number {
    const obj = assembleC674x(asm, base, { symbols });
    assert.equal(obj.data.length, 4);
    return readU32Le(obj.data, 0);
  }

  test("known-good instruction encodings", () => {
    // NOP / NOP n / IDLE
    assert.equal(word("NOP"), 0x00000000);
    assert.equal(word("NOP 1"), 0x00000000);
    assert.equal(word("NOP 2"), 0x00002000);
    assert.equal(word("NOP 5"), 0x00008000);
    assert.equal(word("IDLE"), 0x0001e000);

    // MVK / MVKL / MVKH (.S, .L, .D)
    assert.equal(word("MVK.S1 10000, A1 ||"), 0x00938829);
    assert.equal(word("MVK.S1 51, A1 ||"), 0x008019a9);
    assert.equal(word("MVKL.S1 0x1183fe13, A0"), 0x007f09a8);
    assert.equal(word("MVKH.S1 0x1183fe13, A0"), 0x0008c1e8);
    assert.equal(word("MVK.L1 0, A0"), 0x0000a358);
    assert.equal(word("[B0] MVK.L2 7, B0"), 0x201ca35a);
    assert.equal(word("MVK.L2 7, B0"), 0x001ca35a);
    assert.equal(word("MVK.D1 3, A2"), 0x01006040);

    // Memory loads & stores (LDHU, LDW, LDBU, STW, STB)
    assert.equal(word("STW.D1T1 A0, *A10"), 0x00280274);
    assert.equal(word("LDW.D1T1 *A1, A2"), 0x01040264);
    assert.equal(word("LDHU.D1T1 *A1, A0"), 0x00040204);
    assert.equal(word("LDBU.D1T1 *+A1[3], A4"), 0x02046214);
    assert.equal(word("STB.D2T2 B5, *+B2[1]"), 0x028822b6);

    // ALU (OR, ADD, SUB, CMPEQ, ZERO)
    assert.equal(word("OR.L1 A2, A3, A2"), 0x010c4ff8);
    assert.equal(word("OR.S1 1, A2, A3"), 0x018826a0);
    assert.equal(word("ADD.L1 A1, A2, A3"), 0x01882078);
    assert.equal(word("ADD.L1 5, A2, A3"), 0x0188a058);
    assert.equal(word("SUB.L1 A2, A2, A2"), 0x010840f8);
    assert.equal(word("ZERO.L1 A2"), 0x010840f8);
    assert.equal(word("CMPEQ.L1 0, A1, A0"), 0x00040a58);
    assert.equal(word("CMPEQ.L2 B1, B2, B0"), 0x00082a7a);

    // Branches & CALLP (relative to 32-byte fetch-packet base)
    assert.equal(word("B.S1 0x11815160", 0x11815170), 0x00000010);
    assert.equal(word("B.S1 0x1183E000", 0x11815170), 0x0051d410);
    assert.equal(word("CALLP.S2 0x1183F000, B3 ||", 0x1180eb24), 0x10609c13);
    assert.equal(word("CALLP.S2 0x1180E08C, B3", 0x11812ed0), 0x1ff63992);

    // Predicated branch [A0] / [!A0]
    assert.equal(word("[A0] B.S1 0x1183E000", 0x1183e020), 0xcffffc10);
    assert.equal(word("[!A0] B.S1 0x1183E040", 0x1183e014), 0xd0000810);

    // BNOP disp12 + count
    assert.equal(word("BNOP.S1 0x1183E020, 5", 0x1183e004), 0x0008a120);

    // Register branch B.S2 B3 and BNOP.S2 B3, 5
    assert.equal(word("B.S2 B3"), 0x000c0362);
    assert.equal(word("BNOP.S2 B3, 5"), 0x008ca362);
  });

  test("parallel, .align, .word, and labels", () => {
    const src = `
      start:
          MVKL.S1 0x11825c9c, A1
      ||  ZERO.L2 B0
          MVKH.S1 0x11825c9c, A1
          B.S1 start
          NOP 5
          .align 32
      data_tbl:
          .word 0x12345678, start
    `;
    const obj = assembleC674x(src, 0x1183e000);
    assert.equal(obj.symbols.start, 0x1183e000);
    assert.equal(obj.symbols.data_tbl, 0x1183e020);
    assert.equal(obj.data.length, 40);
    const words = unpackWords(obj.data);
    assert.equal(words[0] & 1, 1);
    assert.equal(words[1] & 1, 0);
    assert.equal(words[8], 0x12345678);
    assert.equal(words[9], 0x1183e000);
  });

  test("encodeDspHook and range checks", () => {
    const bBytes = encodeDspHook(0x11815170, "b", 0x1183e000);
    assert.deepEqual(bBytes, packU32Le(0x0051d410));
    const cBytes = encodeDspHook(0x1180eb24, "callp", 0x1183f000, { parallel: true });
    assert.deepEqual(cBytes, packU32Le(0x10609c13));

    assert.throws(() => encodeDspHook(0x11815172, "b", 0x1183e000), /4-byte aligned/);
    assert.throws(() => encodeDspHook(0x11801ffc, "b", 0x1183e000), /reserved low L2/);
    assert.throws(() => encodeDspHook(0x11815170, "b", 0x11801000), /reserved low L2/);
    assert.throws(() => encodeDspHook(0x11815170, "b", 0x1283e000), /L2 RAM/);
    assert.throws(() => encodeDspHook(0x11815170, "jmp", 0x1183e000), /unsupported DSP hook/);
  });
});

describe("DSP .dat composition", () => {
  test("round-trip and header validation", () => {
    const stock = syntheticStockDat();
    const table = parseDspDat(stock);
    assert.equal(table.fileLength, stock.length);
    assert.equal(table.entryPoint, 0x11802000);
    assert.equal(table.sections.length, 2);

    const badCsum = new Uint8Array(stock);
    badCsum[4] ^= 0x01;
    assert.throws(() => parseDspDat(badCsum), /checksum mismatch/);

    const badLen = new Uint8Array(stock.length + 4);
    badLen.set(stock, 0);
    assert.throws(() => parseDspDat(badLen), /does not match file size/);
  });

  test("legacy dat lift and dat-l2 stacking in both orders", () => {
    const stock = syntheticStockDat();
    const legacy = makeLegacyDatPatch(
      stock,
      0x11810004,
      packU32Le(0x10609c13),
      0x1183f000,
      packWords(0x00000000, 0x00002000, 0x0001e000, 0),
    );
    const soloLegacy = composeDspDat(stock, [legacy]);
    assert.equal(sha256Hex(soloLegacy), legacy.targets!.dsp.result_sha256);

    const datL2: DspPatchDocumentInput = {
      id: "synthetic-l2",
      targets: {
        dsp: {
          base_name: "SYNTH.dat",
          base_size: stock.length,
          base_sha256: sha256Hex(stock),
          format: "dat-l2",
          sections: [
            {
              address: "0x1183e000",
              hex: bytesToHex(packWords(0x0001e000, 0, 0, 0)),
            },
          ],
          regions: [
            {
              offset: "0x11810010",
              hex: bytesToHex(packU32Le(0x0051d410)),
              expect: "00000000",
            },
          ],
        },
      },
    };

    const ab = composeDspDat(stock, [legacy, datL2]);
    const ba = composeDspDat(stock, [datL2, legacy]);
    assert.equal(ab.length, ba.length);
    const [, l2Ab] = decodeDspL2Image(ab);
    const [, l2Ba] = decodeDspL2Image(ba);
    assert.deepEqual(l2Ab, l2Ba);
  });

  test("overlap, reserved low L2, and 2-sector ceiling rejection", () => {
    const stock = syntheticStockDat();
    const stockSha = sha256Hex(stock);
    const p1: DspPatchDocumentInput = {
      id: "p1",
      targets: {
        dsp: {
          base_size: stock.length,
          base_sha256: stockSha,
          format: "dat-l2",
          sections: [{ address: "0x1183e000", hex: "00".repeat(16) }],
          regions: [{ offset: "0x11810000", hex: "11223344" }],
        },
      },
    };
    const p2EditClash: DspPatchDocumentInput = {
      id: "p2",
      targets: {
        dsp: {
          base_size: stock.length,
          base_sha256: stockSha,
          format: "dat-l2",
          sections: [],
          regions: [{ offset: "0x11810000", hex: "55667788" }],
        },
      },
    };
    assert.throws(() => composeDspDat(stock, [p1, p2EditClash]), /L2 byte collision/);

    const p2SecClash: DspPatchDocumentInput = {
      id: "p2",
      targets: {
        dsp: {
          base_size: stock.length,
          base_sha256: stockSha,
          format: "dat-l2",
          sections: [{ address: "0x1183e008", hex: "00".repeat(16) }],
          regions: [],
        },
      },
    };
    assert.throws(() => composeDspDat(stock, [p1, p2SecClash]), /overlaps/);

    assert.throws(
      () => composeDspDat(stock, [p1], { maxBytes: stock.length + 8 }),
      /2-sector NOR/,
    );

    const stockWithLow = serializeDspDat(0x11802000, [
      [0x11800000, new Uint8Array(32)],
      [0x11802000, new Uint8Array(32)],
      [0x11810000, new Uint8Array(64)],
    ]);
    const pLowEdit: DspPatchDocumentInput = {
      id: "p-low-edit",
      targets: {
        dsp: {
          base_size: stockWithLow.length,
          base_sha256: sha256Hex(stockWithLow),
          format: "dat-l2",
          sections: [],
          regions: [{ offset: "0x11800000", hex: "11223344" }],
        },
      },
    };
    assert.throws(() => composeDspDat(stockWithLow, [pLowEdit]), /reserved low L2/);

    const pLowSec: DspPatchDocumentInput = {
      id: "p-low-sec",
      targets: {
        dsp: {
          base_size: stock.length,
          base_sha256: stockSha,
          format: "dat-l2",
          sections: [{ address: "0x11801fe0", hex: "00".repeat(32) }],
          regions: [],
        },
      },
    };
    assert.throws(() => composeDspDat(stock, [pLowSec]), /reserved low L2/);
  });
});

describe("DSP spec parsing and static auditor", () => {
  test("mandatory hardware_guard enforced in readDspPatchSpec", t => {
    const root = makeTempDir(t);
    const goodAsm = "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n";
    const spec = readDspPatchSpec(writeDspSpec(root, goodAsm));
    assert.equal(spec.dsp.imageFormat, "dat-l2");
    assert.equal(spec.dsp.hardwareGuard.codec, "CS4270");
    assert.deepEqual(spec.dsp.hardwareGuard.compatibleVersions, ["02-05"]);
    assert.deepEqual(spec.dsp.hardwareGuard.incompatibleVersions, ["02-06", "02-08"]);

    const badGuards: Array<[string, RegExp]> = [
      [
        'compatible_dsp_versions = ["02-05"]\nincompatible_dsp_versions = ["02-06"]\n',
        /hardware_codec/,
      ],
      [
        'hardware_codec = "CS4270"\nincompatible_dsp_versions = ["02-06"]\n',
        /compatible_dsp_versions/,
      ],
      [
        'hardware_codec = "CS4270"\ncompatible_dsp_versions = ["02-05"]\n',
        /incompatible_dsp_versions/,
      ],
      [
        'hardware_codec = "CS4270"\ncompatible_dsp_versions = ["02-06"]\nincompatible_dsp_versions = ["02-08"]\n',
        /must include release/,
      ],
      [
        'hardware_codec = "CS4270"\ncompatible_dsp_versions = ["02-05"]\nincompatible_dsp_versions = ["02-05", "02-08"]\n',
        /both compatible and incompatible/,
      ],
    ];
    for (const [guardLines, pattern] of badGuards) {
      assert.throws(
        () => readDspPatchSpec(writeDspSpec(root, goodAsm, { guardLines })),
        pattern,
      );
    }
  });

  test("auditDspTarget catches hazards", t => {
    const root = makeTempDir(t);

    const auditAsm = (
      asm: string,
      opts?: {
        extraTarget?: string;
        size?: number;
        maxStackedBytes?: number;
        conflictsWithScope?: boolean;
      },
    ): number => {
      const spec = readDspPatchSpec(
        writeDspSpec(root, asm, { extraTarget: opts?.extraTarget, size: opts?.size }),
      );
      return auditDspTarget(spec.dsp, spec.root, {
        maxStackedBytes: opts?.maxStackedBytes,
        conflictsWithScope: opts?.conflictsWithScope,
      });
    };

    // Valid code passes
    const good = "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n";
    assert.equal(auditAsm(good, { size: 32 }), 8);

    // Missing 5 delay slots after B
    assert.throws(() => auditAsm("dsp_entry:\n  B.S1 dsp_entry\n  NOP 3\n"), /delay-slot/);

    // BNOP with count < 5 must validate remaining delay slots
    assert.throws(
      () => auditAsm("dsp_entry:\n  BNOP.S1 dsp_entry, 0\n  .word 0xdeadbeef\n"),
      /BNOP delay slot reaches \.word/,
    );
    assert.throws(
      () => auditAsm("dsp_entry:\n  BNOP.S2 B3, 2\n  NOP 2\n"),
      /BNOP has only 4\/5 delay-slot/,
    );
    auditAsm("dsp_entry:\n  BNOP.S1 dsp_entry, 3\n  NOP 2\n");
    auditAsm("dsp_entry:\n  BNOP.S2 B3, 5\n");

    // IDLE inside B delay slots
    assert.throws(
      () => auditAsm("dsp_entry:\n  B.S1 dsp_entry\n  IDLE\n  NOP 5\n"),
      /IDLE.*inside B's 5 delay slots/,
    );

    // Word 7 with 0xE top nibble (compact FP header hazard)
    const badFp =
      "dsp_entry:\n  NOP\n  NOP\n  NOP\n  NOP\n  NOP\n  NOP\n  NOP\n  .word 0xE0000000\n";
    assert.throws(() => auditAsm(badFp), /word 7 has top nibble 0xE/);

    // EMIFA NOR flash address construction rejected
    const badEmifa =
      "dsp_entry:\n  MVKL.S1 0x60000000, A1\n  MVKH.S1 0x60000000, A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badEmifa), /EMIFA NOR flash/);

    // Direct calls and indirect references to DVS NOR writers rejected
    for (const writer of [...DSP_DVS_NOR_WRITERS].sort((a, b) => a - b)) {
      const badCall = `dsp_entry:\n  CALLP.S2 ${hexAddr(writer)}, B3\n  B.S1 dsp_entry\n  NOP 5\n`;
      assert.throws(
        () =>
          auditAsm(badCall, {
            extraTarget: `\n[target.dsp.symbols]\ndvs_fn = ${hexAddr(writer)}\n`,
          }),
        /DVS NOR writer/,
      );
    }

    const badIndirectWriter =
      "dsp_entry:\n  MVKL.S2 0x1180ac34, B4\n  MVKH.S2 0x1180ac34, B4\n  B.S2 B4\n  NOP 5\n";
    assert.throws(() => auditAsm(badIndirectWriter), /DVS NOR writer/);

    // Computed register branch destination targeting DVS NOR writer (0x1180ac30 + 4 = 0x1180ac34)
    const badComputedWriter =
      "dsp_entry:\n  MVKL.S2 0x1180ac30, B4\n  MVKH.S2 0x1180ac30, B4\n  ADD.D2 B4, 4, B4\n  BNOP.S2 B4, 5\n";
    assert.throws(() => auditAsm(badComputedWriter), /DVS NOR writer.*0x1180ac34/);

    // Reading dsp_dvs_state is allowed, writing it is rejected
    const goodDvsRead =
      "dsp_entry:\n  MVKL.S1 0x11833310, A1\n  MVKH.S1 0x11833310, A1\n  LDHU.D1T1 *A1, A0\n  NOP 4\n  B.S1 dsp_entry\n  NOP 5\n";
    auditAsm(goodDvsRead);

    const badDvsWrite =
      "dsp_entry:\n  MVKL.S1 0x11833310, A1\n  MVKH.S1 0x11833310, A1\n  ZERO.L1 A2\n  STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsWrite), /dsp_dvs_state/);

    const badDvsOffsetWrite =
      "dsp_entry:\n  MVKL.S1 0x118332fc, A1\n  MVKH.S1 0x118332fc, A1\n  ZERO.L1 A2\n  STW.D1T1 A2, *+A1[1]\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsOffsetWrite), /dsp_dvs_state/);

    const badDvsSubDWrite =
      "dsp_entry:\n  MVKL.S1 0x11833328, A1\n  MVKH.S1 0x11833328, A1\n  SUB.D1 A1, 4, A1\n  ZERO.L1 A2\n  STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsSubDWrite), /dsp_dvs_state.*0x11833324/);

    const badDvsMvklAddMvkh =
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  ADD.D1 A1, 4, A1\n  MVKH.S1 0x11833300, A1\n  ZERO.L1 A2\n  STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsMvklAddMvkh), /dsp_dvs_state.*0x11833304/);

    const badDvsPredicatedClear =
      "dsp_entry:\n  ZERO.L2 B0\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  [B0] ZERO.L1 A1\n  ZERO.L1 A2\n  STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsPredicatedClear), /dsp_dvs_state.*0x11833300/);

    const badDvsParallelClear =
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  ZERO.L1 A2\n  ZERO.L1 A1\n|| STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsParallelClear), /dsp_dvs_state.*0x11833300/);

    const badDvsBranchSkipClear =
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  ZERO.L1 A2\n  B.S1 store\n  NOP 5\n  ZERO.L1 A1\nstore:\n  STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsBranchSkipClear), /dsp_dvs_state.*0x11833300/);

    const badDvsDelaySlotAdd =
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  ZERO.L1 A2\n  B.S1 store\n  ADD.D1 A1, 4, A1\n  NOP 4\n  ZERO.L1 A1\nstore:\n  STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsDelaySlotAdd), /dsp_dvs_state.*0x11833304/);

    const badDvsRegBranch =
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  MVKL.S2 store, B4\n  MVKH.S2 store, B4\n  ZERO.L1 A2\n  BNOP.S2 B4, 5\n  ZERO.L1 A1\nstore:\n  STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsRegBranch), /dsp_dvs_state.*0x11833300/);

    const badRegBranchToWord =
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  MVKL.S2 payload, B4\n  MVKH.S2 payload, B4\n  BNOP.S2 B4, 5\npayload:\n  .word 0x01040274\n";
    assert.throws(() => auditAsm(badRegBranchToWord), /non-instruction or undeclared/);

    const badFallthroughToWord =
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  .word 0x01040274\n";
    assert.throws(() => auditAsm(badFallthroughToWord), /non-instruction or undeclared/);

    const badLoadOverwriteDelay =
      "dsp_entry:\n  LDW.D1T1 *A4, A1\n  ZERO.L1 A1\n  NOP 4\n  ZERO.L1 A2\n  STW.D1T1 A2, *A1\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(
      () => auditAsm(badLoadOverwriteDelay),
      /overwrites load destination A1 inside LDW's 4 load delay slots/,
    );

    const badLoadReadDelay =
      "dsp_entry:\n  MVKL.S1 0x11825c9c, A1\n  MVKH.S1 0x11825c9c, A1\n  LDHU.D1T1 *A1, A0\n  NOP 2\n  [A0] B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badLoadReadDelay), /4 load delay slots/);

    const badDvsRegCopy =
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  OR.L1 A1, A1, A3\n  ZERO.L1 A2\n  STW.D1T1 A2, *A3\n  B.S1 dsp_entry\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsRegCopy), /dsp_dvs_state.*0x11833300/);

    const badDvsSaturatedLoop =
      "dsp_entry:\n  MVKL.S1 0x11833100, A1\n  MVKH.S1 0x11833100, A1\n  ZERO.L1 A2\nloop:\n  STW.D1T1 A2, *A1\n  ADD.D1 A1, 4, A1\n  B.S1 loop\n  NOP 5\n";
    assert.throws(() => auditAsm(badDvsSaturatedLoop), /unprovable\/dynamic base address/);

    const badTrailingParallelLabel =
      "dsp_entry:\n  ZERO.L1 A1 ||\ninside: ZERO.L2 B1\n  B.S1 inside\n  NOP 5\n";
    assert.throws(() => auditAsm(badTrailingParallelLabel), /inside a parallel execute packet/);

    const badMidPacketBranch =
      "dsp_entry:\n  ZERO.L1 A1 ||\n  ZERO.L2 B1\n  B.S1 0x1183e004\n  NOP 5\n";
    assert.throws(() => auditAsm(badMidPacketBranch), /not an instruction boundary/);

    // In-place bytes edit in reserved low L2 rejected
    assert.throws(
      () =>
        auditAsm(good, {
          size: 32,
          extraTarget: '\n[[target.dsp.bytes]]\naddress = 0x11801000\nhex = "00000000"\n',
        }),
      /reserved low L2/,
    );

    // 2-sector NOR budget overflow when stacked with ft891_scope
    assert.throws(
      () => auditAsm(good, { size: 32, maxStackedBytes: FT891_SCOPE_DAT_SIZE + 16 }),
      /2-sector NOR/,
    );

    // Scope-conflicting 3,204-byte cave fits solo stock image but exceeds stacked budget
    const largeCave3204 = "dsp_entry:\n  BNOP.S2 B3, 5\n" + "  NOP\n".repeat(800);
    assert.throws(() => auditAsm(largeCave3204, { size: 3204 }), /stacked with ft891_scope/);
    auditAsm(largeCave3204, { size: 3204, conflictsWithScope: true });
    assert.throws(
      () =>
        auditAsm(largeCave3204, {
          size: 3204,
          conflictsWithScope: true,
          maxStackedBytes: STOCK_DSP_DAT_SIZE + 3204,
        }),
      /solo DSP image/,
    );

    // Clobbering B3 via load strips return provenance and is rejected
    const badClobberedB3Load =
      "dsp_entry:\n  MVKL.S1 target_word, A4\n  MVKH.S1 target_word, A4\n  LDW.D1T2 *A4, B3\n  NOP 4\n  BNOP.S2 B3, 5\ntarget_word:\n  .word 0x1180ac34\n";
    assert.throws(
      () => auditAsm(badClobberedB3Load),
      /indirect register branch uses unprovable\/dynamic target/,
    );

    // Arithmetic on incoming B3 strips return provenance and is rejected
    const badModifiedB3Add = "dsp_entry:\n  ADD.D2 B3, 4, B3\n  BNOP.S2 B3, 5\n";
    assert.throws(
      () => auditAsm(badModifiedB3Add),
      /indirect register branch uses unprovable\/dynamic target/,
    );

    // Saving unmodified B3 via identity OR 0 across CALLP and returning passes
    const goodSavedB3 =
      "dsp_entry:\n  OR.L2 0, B3, B10\n  CALLP.S2 helper, B3\n  OR.L2 0, B10, B3\n  BNOP.S2 B3, 5\nhelper:\n  BNOP.S2 B3, 5\n";
    auditAsm(goodSavedB3);
  });

  test("clean-room dat-l2 document emission without binutils", t => {
    const root = makeTempDir(t);
    const asm = "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n";
    const spec = readDspPatchSpec(writeDspSpec(root, asm, { size: 32 }));
    const { regions } = linkDspTarget(spec.dsp, spec.root);
    const dsp = buildDspDatL2Target(spec.dsp, regions);
    assert.equal(dsp.format, "dat-l2");
    assert.equal(dsp.dsp_release, "02-05");
    assert.deepEqual(dsp.hardware_guard, {
      codec: "CS4270",
      compatible_versions: ["02-05"],
      incompatible_versions: ["02-06", "02-08"],
    });
    assert.equal(dsp.sections?.length, 1);
    assert.equal(dsp.sections?.[0].address, "0x1183e000");
    assert.equal(dsp.regions?.length, 1);
    assert.equal(dsp.regions?.[0].offset, "0x11815170");
    assert.equal(dsp.regions?.[0].expect, undefined);
  });

  test("multi-place DSP target resolves cross-cave symbols and fall-through", t => {
    const tmp = makeTempDir(t);
    const root = join(tmp, "multi-cave");
    mkdirSync(root);
    writeFileSync(join(root, "entry.s"), "dsp_entry:\n  B.S1 helper_fn\n  NOP 5\n  .align 32\n");
    writeFileSync(join(root, "helper.s"), "helper_fn:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n");
    const specPath = join(root, "patch.toml");
    writeFileSync(
      specPath,
      `name = "Multi Cave DSP"
version = "0.1.0"
note = "Cross-cave branch test."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["entry.s"]
over = "erased"
size = 32

[[target.dsp.place]]
address = 0x1183e100
sources = ["helper.s"]
over = "erased"
size = 32

[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_entry"
`,
    );
    const spec = readDspPatchSpec(specPath);
    assert.equal(auditDspTarget(spec.dsp, spec.root), 16);

    // Cross-cave CFG propagation catches dsp_dvs_state write in cave B from cave A pointer
    writeFileSync(
      join(root, "entry.s"),
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n  B.S1 helper_fn\n  NOP 5\n  .align 32\n",
    );
    writeFileSync(
      join(root, "helper.s"),
      "helper_fn:\n  ZERO.L1 A2\n  STW.D1T1 A2, *A1\n  BNOP.S2 B3, 5\n  .align 32\n",
    );
    assert.throws(() => auditDspTarget(spec.dsp, spec.root), /dsp_dvs_state.*0x11833300/);

    // Contiguous adjacent places propagate fall-through register state across objects
    writeFileSync(
      join(root, "entry.s"),
      "dsp_entry:\n  MVKL.S1 0x11833300, A1\n  MVKH.S1 0x11833300, A1\n",
    );
    writeFileSync(
      join(root, "helper.s"),
      "helper_fn:\n  ZERO.L1 A2\n  STW.D1T1 A2, *A1\n  BNOP.S2 B3, 5\n",
    );
    writeFileSync(
      specPath,
      `name = "Adjacent Cave DSP"
version = "0.1.0"
note = "Contiguous fall-through test."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["entry.s"]
over = "erased"
size = 8

[[target.dsp.place]]
address = 0x1183e008
sources = ["helper.s"]
over = "erased"
size = 12

[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_entry"
`,
    );
    const adjSpec = readDspPatchSpec(specPath);
    assert.throws(() => auditDspTarget(adjSpec.dsp, adjSpec.root), /dsp_dvs_state.*0x11833300/);
  });

  test("DSP hook preserves parallel bit and rejects mismatch", t => {
    const tmp = makeTempDir(t);
    const root = join(tmp, "parallel-hook");
    mkdirSync(root);
    writeFileSync(join(root, "dsp_entry.s"), "dsp_entry:\n  BNOP.S2 B3, 5\n  .align 32\n");

    const writeHookSpec = (hookExtra: string): string => {
      const specPath = join(root, "patch.toml");
      writeFileSync(
        specPath,
        `name = "Parallel Hook DSP"
version = "0.1.0"
note = "Parallel hook test."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["dsp_entry.s"]
over = "erased"
size = 32

[[target.dsp.hook]]
address = 0x1180eb24
insn = "callp"
symbol = "dsp_entry"
${hookExtra}
`,
      );
      return specPath;
    };

    const specExpect = readDspPatchSpec(writeHookSpec('expect = "01000000"\n'));
    const { regions: rExpect } = linkDspTarget(specExpect.dsp, root);
    assert.equal(rExpect[1].data[0] & 1, 1);

    const specExplicit = readDspPatchSpec(writeHookSpec("parallel = true\n"));
    const { regions: rExplicit } = linkDspTarget(specExplicit.dsp, root);
    assert.equal(rExplicit[1].data[0] & 1, 1);

    assert.throws(
      () => readDspPatchSpec(writeHookSpec('expect = "01000000"\nparallel = false\n')),
      /conflicts with expect/,
    );

    const stockDat = serializeDspDat(0x11802000, [
      [0x11802000, new Uint8Array(32)],
      [0x1180eb20, packWords(0, 0x00000001, 0, 0, 0, 0, 0, 0)],
    ]);
    const specAuto = readDspPatchSpec(writeHookSpec(""), {
      profile: [
        {
          board: "DSP",
          version: "02-05",
          name: "AH065_V0205.dat",
          bytes: stockDat.length,
          sha256: sha256Hex(stockDat),
        },
      ],
    });
    const { regions: rAuto } = linkDspTarget(specAuto.dsp, root);
    const dspDoc = buildDspDatL2Target(specAuto.dsp, rAuto, { stockDat });
    const hookHex = dspDoc.regions![0].hex;
    assert.equal(hexToBytes(hookHex)[0] & 1, 1);
  });

  test("STH, CMPGTSP, CMPLTSP assembly and audit", t => {
    const asm = `
entry:
    STH.D1T1   A0, *A1
    STH.D2T2   B2, *+B4[3]
    CMPGTSP.S1 A7, A5, A1
    CMPLTSP.S1 A7, A6, A2
    CMPGTSP.S2X B7, A5, B1
    CMPLTSP.S2 B7, B6, B2
    B.S2       B3
    NOP        5
`;
    const obj = assembleC674x(asm, 0x1183e000);
    const words = unpackWords(obj.data);
    assert.equal(words[0], 0x00040254);
    assert.equal(
      words[1],
      ((2 << 23) | (4 << 18) | (3 << 13) | (1 << 9) | (1 << 7) | 0x54 | 2) >>> 0,
    );
    assert.equal(words[2], 0x0094ee60);
    assert.equal(words[3], 0x0118eea0);
    assert.equal(words[4], 0x0094fe62);
    assert.equal(words[5], 0x0118eea2);

    assert.throws(() => assembleC674x("CMPGTSP.S1 1, A5, A1", 0x1183e000), /3 register operands/);
    assert.throws(
      () => assembleC674x("CMPLTSP.L1 A7, A6, A2", 0x1183e000),
      /requires \.S1 or \.S2/,
    );

    const root = makeTempDir(t);
    const badSth =
      "dsp_entry:\n  MVKL.S1 0x11833310, A1\n  MVKH.S1 0x11833310, A1\n  ZERO.L1 A0\n  STH.D1T1 A0, *A1\n  B.S2 B3\n  NOP 5\n";
    const specSth = readDspPatchSpec(writeDspSpec(root, badSth));
    assert.throws(() => auditDspTarget(specSth.dsp, specSth.root), /dsp_dvs_state.*0x11833310/);

    const badCmpHazard =
      "dsp_entry:\n  MVKL.S1 0x11832000, A4\n  MVKH.S1 0x11832000, A4\n  LDW.D1T1 *A4, A7\n  NOP 3\n  CMPGTSP.S1 A7, A5, A1\n  B.S2 B3\n  NOP 5\n";
    const specCmp = readDspPatchSpec(writeDspSpec(root, badCmpHazard));
    assert.throws(() => auditDspTarget(specCmp.dsp, specCmp.root), /A7.*load delay slots/);
  });

  test("writable_args hook contract soundness", t => {
    const root = makeTempDir(t);

    const writeArgSpec = (asm: string, extraHook = ""): string => {
      writeFileSync(join(root, "entry.s"), asm, "utf8");
      const specPath = join(root, "patch.toml");
      writeFileSync(
        specPath,
        `name = "Writable Arg Test"
version = "0.1.0"
note = "Test writable_args audit."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["entry.s"]
over = "erased"

[[target.dsp.hook]]
address = 0x1180928c
insn = "callp"
symbol = "dsp_entry"
writable_args = ["A4"]
${extraHook}
[target.dsp.symbols]
helper = 0x1180d800
`,
      );
      return specPath;
    };

    const goodLoop =
      "dsp_entry:\n  MVK.S2 48, B0\n  ZERO.L1 A5\nloop:\n  STW.D1T1 A5, *A4\n  ADD.L2 -1, B0, B0\n  [B0] B.S2 loop\n  ADD.D1 A4, 4, A4\n  NOP 4\n  B.S2 B3\n  NOP 5\n";
    const specGood = readDspPatchSpec(writeArgSpec(goodLoop));
    auditDspTarget(specGood.dsp, specGood.root);

    const specSecondHook = readDspPatchSpec(
      writeArgSpec(
        goodLoop,
        '\n[[target.dsp.hook]]\naddress = 0x11809294\ninsn = "callp"\nsymbol = "dsp_entry"\n',
      ),
    );
    assert.throws(
      () => auditDspTarget(specSecondHook.dsp, specSecondHook.root),
      /unprovable\/dynamic base address/,
    );

    const badNegStride =
      "dsp_entry:\n  ZERO.L1 A5\n  ADD.L1 -4, A4, A4\n  STW.D1T1 A5, *A4\n  B.S2 B3\n  NOP 5\n";
    assert.throws(
      () => {
        const s = readDspPatchSpec(writeArgSpec(badNegStride));
        auditDspTarget(s.dsp, s.root);
      },
      /unprovable\/dynamic base address/,
    );

    const badNegOffset =
      "dsp_entry:\n  ZERO.L1 A5\n  STW.D1T1 A5, *-A4[1]\n  B.S2 B3\n  NOP 5\n";
    assert.throws(
      () => {
        const s = readDspPatchSpec(writeArgSpec(badNegOffset));
        auditDspTarget(s.dsp, s.root);
      },
      /unprovable\/dynamic base address/,
    );

    const badRegAdd =
      "dsp_entry:\n  ZERO.L1 A5\n  MVK.S1 4, A1\n  ADD.D1 A4, A1, A4\n  STW.D1T1 A5, *A4\n  B.S2 B3\n  NOP 5\n";
    assert.throws(
      () => {
        const s = readDspPatchSpec(writeArgSpec(badRegAdd));
        auditDspTarget(s.dsp, s.root);
      },
      /unprovable\/dynamic base address/,
    );

    const badBranchArg = "dsp_entry:\n  B.S2X A4\n  NOP 5\n";
    assert.throws(
      () => {
        const s = readDspPatchSpec(writeArgSpec(badBranchArg));
        auditDspTarget(s.dsp, s.root);
      },
      /unprovable\/dynamic target/,
    );

    const badAfterCallp =
      "dsp_entry:\n  CALLP.S2 helper, B3\n  ZERO.L1 A5\n  STW.D1T1 A5, *A4\n  B.S2 B3\n  NOP 5\n";
    assert.throws(
      () => {
        const s = readDspPatchSpec(writeArgSpec(badAfterCallp));
        auditDspTarget(s.dsp, s.root);
      },
      /unprovable\/dynamic base address/,
    );
  });

  test("LDH, AND, shifts, compares, INTSP, MPYSP, and FP4 hazards", () => {
    const src = `
      entry:
        LDH.D1T1   *+A4[1], A5
        NOP 4
        AND.L1     15, A5, A6
        AND.S2     B4, B5, B6
        AND.D1     A5, A6, A7
        SHL.S1     A6, 1, A8
        SHRU.S2    B6, 4, B7
        SHR.S1     A5, 2, A9
        CMPLT.L1   0, A5, A1
        CMPGT.L1   A6, A5, A2
        CMPLTU.L2  10, B4, B0
        CMPGTU.L2  B4, B5, B1
        INTSP.L1   A5, A4
        NOP 3
        MPYSP.M1   A4, A6, A7
        NOP 3
        BNOP.S2    B3, 5
    `;
    const obj = assembleC674x(src, 0x1183e200);
    const words = obj.instructions.map(i => i.word);
    assert.equal(words[0], ((5 << 23) | (4 << 18) | (1 << 13) | (1 << 9) | 0x44) >>> 0);
    assert.equal(words[2], ((6 << 23) | (5 << 18) | (15 << 13) | 0x0f58) >>> 0);
    assert.equal(words[5], ((8 << 23) | (6 << 18) | (1 << 13) | 0x0ca0) >>> 0);
    assert.equal(words[12], ((4 << 23) | (5 << 18) | 0x0958) >>> 0);
    assert.equal(words[14], ((7 << 23) | (6 << 18) | (4 << 13) | 0x0e00) >>> 0);

    const badIntsp =
      "entry:\n  INTSP.L1 A5, A4\n  NOP 2\n  MPYSP.M1 A4, A6, A7\n  NOP 3\n  BNOP.S2 B3, 5\n";
    const badObj = assembleC674x(badIntsp, 0x1183e200);
    const { loadHazardErrors } = auditDspCfg(badObj);
    assert.ok(
      loadHazardErrors.some(h => h.includes("4-cycle FP delay slots")),
      `expected FP4 hazard, got ${JSON.stringify(loadHazardErrors)}`,
    );
  });

  test("bounded ring store and read-only DVS NOR audit", t => {
    const tmp = makeTempDir(t);
    const root = join(tmp, "dvs-nor-read");
    mkdirSync(root);

    const writeNorSpec = (asmText: string, allowReads: boolean): string => {
      writeFileSync(join(root, "dsp_entry.s"), asmText, "utf8");
      const specPath = join(root, "patch.toml");
      writeFileSync(
        specPath,
        `name = "DVS NOR Read Audit Test"
version = "0.1.0"
note = "Tests bounded ring stores and read-only DVS NOR allowance."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]
allow_dvs_nor_reads = ${allowReads ? "true" : "false"}

[[target.dsp.place]]
address = 0x1183e200
sources = ["dsp_entry.s"]
over = "erased"

[[target.dsp.hook]]
address = 0x1180ec70
insn = "callp"
symbol = "dsp_entry"
parallel = true
`,
      );
      return specPath;
    };

    const goodAsm = `
      dsp_entry:
        MVKL.S1 0x11838400, A5
        MVKH.S1 0x11838400, A5
        LDW.D1T1 *A5, A6
        NOP 4
        MVK.S1 0x1FF, A7
        AND.L1 A7, A6, A6
        SHL.S1 A6, 1, A6
        MVKL.S1 0x11838000, A8
        MVKH.S1 0x11838000, A8
        OR.L1 A8, A6, A8
        STH.D1T1 A4, *A8
        MVKL.S1 0x60180000, A9
        MVKH.S1 0x60180000, A9
        LDHU.D1T1 *A9, A4
        NOP 4
        BNOP.S2 B3, 5
    `;
    const specOk = readDspPatchSpec(writeNorSpec(goodAsm, true));
    assert.ok(auditDspTarget(specOk.dsp, root) > 0);

    const specDisallowed = readDspPatchSpec(writeNorSpec(goodAsm, false));
    assert.throws(
      () => auditDspTarget(specDisallowed.dsp, root),
      /EMIFA NOR flash address 0x60180000/,
    );

    const badSblRead = `
      dsp_entry:
        MVKL.S1 0x6017fffe, A9
        MVKH.S1 0x6017fffe, A9
        LDHU.D1T1 *A9, A4
        NOP 4
        BNOP.S2 B3, 5
    `;
    const specSbl = readDspPatchSpec(writeNorSpec(badSblRead, true));
    assert.throws(
      () => auditDspTarget(specSbl.dsp, root),
      /EMIFA NOR flash address 0x6017fffe/,
    );

    const badNorStore = `
      dsp_entry:
        MVKL.S1 0x60180000, A9
        MVKH.S1 0x60180000, A9
        STH.D1T1 A4, *A9
        BNOP.S2 B3, 5
    `;
    const specStore = readDspPatchSpec(writeNorSpec(badNorStore, true));
    assert.throws(
      () => auditDspTarget(specStore.dsp, root),
      /writes EMIFA NOR flash at 0x60180000/,
    );
  });

  test("CESSB FP and MV encodings and ADDSP FP4 hazard audit", t => {
    const asm = `
      entry:
        ADDSP.L1  A4, A5, A6
        SUBSP.L2X B4, A5, B6
        RCPSP.S1  A4, A7
        RSQRSP.S2X A5, B7
        MV.L1     A6, A8
        MV.S2     B6, B8
        MV.D1     A7, A9
        NOP       3
        BNOP.S2   B3, 5
    `;
    const obj = assembleC674x(asm, 0x1183d000);
    const words = obj.instructions.slice(0, 7).map(i => i.word);
    assert.equal(words[0], ((6 << 23) | (5 << 18) | (4 << 13) | 0x0218) >>> 0);
    assert.equal(
      words[1],
      ((6 << 23) | (5 << 18) | (4 << 13) | (1 << 12) | 0x0238 | 2) >>> 0,
    );
    assert.equal(words[2], ((7 << 23) | (4 << 18) | 0x0f60) >>> 0);
    assert.equal(words[3], ((7 << 23) | (5 << 18) | (1 << 12) | 0x0fa0 | 2) >>> 0);
    assert.equal(words[4], ((8 << 23) | (6 << 18) | (0x7e << 5) | 0x18) >>> 0);
    assert.equal(words[5], ((8 << 23) | (6 << 18) | (0x1a << 6) | 0x20 | 2) >>> 0);
    assert.equal(words[6], ((9 << 23) | (7 << 18) | 0x08f0) >>> 0);

    const root = makeTempDir(t);
    const badAsm = `
      dsp_entry:
        ADDSP.L1  A4, A5, A6
        NOP       2
        ADDSP.L1  A6, A5, A7
        NOP       3
        BNOP.S2   B3, 5
        NOP       1
        NOP       1
        NOP       1
    `;
    writeFileSync(join(root, "dsp_entry.s"), badAsm, "utf8");
    const specPath = join(root, "patch.toml");
    writeFileSync(
      specPath,
      `name = "ADDSP Hazard Test"
version = "0.1.0"
note = "Synthetic ADDSP 4-cycle latency hazard test."
[testing]
status = "cpu"
note = "Unit test fixture."
[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]
[[target.dsp.place]]
address = 0x1183d000
sources = ["dsp_entry.s"]
over = "erased"
size = 32
`,
    );
    const spec = readDspPatchSpec(specPath);
    assert.throws(() => auditDspTarget(spec.dsp, root), /FP4|latency|ADDSP/);
  });

  test("C674x functional-unit write-port structural hazard audit", t => {
    // 1. Old cessb 0.2.2 pattern: INTSP.L2 (i+0, retires E4=i+3) collides with ADD.L2 (i+3, E1=i+3)
    const oldCessb = `
      entry:
        INTSP.L2  B4, B4
        ADD.L2    B5, B7, B5
        ADD.L1    -1, A3, A3
        ADD.L2    -1, B0, B0
        MPYSP.M1X A4, B4, A6
        NOP       3
        BNOP.S2   B3, 5
    `;
    const oldCessbAudit = auditDspCfg(assembleC674x(oldCessb, 0x1183d000), { patchName: "cessb" });
    assert.ok(
      oldCessbAudit.writePortHazardErrors.some(
        e => e.includes("ADD") && e.includes(".L2 write port") && e.includes("INTSP"),
      ),
      `expected .L2 write-port hazard, got ${JSON.stringify(oldCessbAudit.writePortHazardErrors)}`,
    );

    // Fixed cessb 0.2.3 pattern: ADD.L2 at i+2, ADD.L1 at i+3 -> zero write-port collision
    const fixedCessb = `
      entry:
        INTSP.L2  B4, B4
        ADD.L2    B5, B7, B5
        ADD.L2    -1, B0, B0
        ADD.L1    -1, A3, A3
        MPYSP.M1X A4, B4, A6
        NOP       3
        BNOP.S2   B3, 5
    `;
    const fixedCessbAudit = auditDspCfg(assembleC674x(fixedCessb, 0x1183d000), {
      patchName: "cessb",
    });
    assert.deepEqual(fixedCessbAudit.loadHazardErrors, []);
    assert.deepEqual(fixedCessbAudit.writePortHazardErrors, []);

    // 2. Old cat-dvs-upload 0.1.2 pattern: INTSP.L1 (i+0, E4=i+3) collides with CMPEQ.L1 (i+3, E1=i+3)
    const oldDvs = `
      entry:
        INTSP.L1  A5, A5
        OR.L1     A4, A3, A3
        ADD.L1    1, A6, A6
        CMPEQ.L1  4, A6, A0
        MPYSP.M1  A9, A5, A5
        NOP       3
        BNOP.S2   B3, 5
    `;
    const oldDvsAudit = auditDspCfg(assembleC674x(oldDvs, 0x1183d100), {
      patchName: "cat-dvs-upload",
    });
    assert.ok(
      oldDvsAudit.writePortHazardErrors.some(
        e => e.includes("CMPEQ") && e.includes(".L1 write port") && e.includes("INTSP"),
      ),
      `expected .L1 write-port hazard, got ${JSON.stringify(oldDvsAudit.writePortHazardErrors)}`,
    );

    // Fixed cat-dvs-upload 0.1.3 pattern: ADD.L2 at i+3, CMPEQ.L1 in MPYSP delay slot -> clean
    const fixedDvs = `
      entry:
        INTSP.L1  A5, A5
        OR.L1     A4, A3, A3
        ADD.L1    1, A6, A6
        ADD.L2    1, B7, B7
        MPYSP.M1  A9, A5, A5
        CMPEQ.L1  4, A6, A0
        NOP       2
        BNOP.S2   B3, 5
    `;
    const fixedDvsAudit = auditDspCfg(assembleC674x(fixedDvs, 0x1183d100), {
      patchName: "cat-dvs-upload",
    });
    assert.deepEqual(fixedDvsAudit.loadHazardErrors, []);
    assert.deepEqual(fixedDvsAudit.writePortHazardErrors, []);

    // 3. ADDSP/SUBSP 4-cycle .L write-port collisions rejected; cross-side .L passes
    const badAddsp = `
      entry:
        ADDSP.L1  A4, A5, A6
        NOP       2
        ZERO.L1   A7
        BNOP.S2   B3, 5
    `;
    assert.ok(
      auditDspCfg(assembleC674x(badAddsp, 0x1183d200)).writePortHazardErrors.some(
        e => e.includes("ZERO") && e.includes(".L1 write port") && e.includes("ADDSP"),
      ),
    );

    // 4. SPRUFE8B accuracy: LDW.D1T1 writes via T1 load path (E5=i+4), NOT .D1 ALU write port
    const validLoadThenDAlu = `
      entry:
        LDW.D1T1  *A4, A7
        NOP       3
        ADD.D1    A4, 4, A4
        BNOP.S2   B3, 5
    `;
    const validLoadAudit = auditDspCfg(assembleC674x(validLoadThenDAlu, 0x1183d300));
    assert.deepEqual(validLoadAudit.loadHazardErrors, []);
    assert.deepEqual(validLoadAudit.writePortHazardErrors, []);

    // 5. Same-packet load port collision (T1 vs T1 rejected; T1 + T2 accepted)
    const badParallelLoad = `
      entry:
        LDW.D1T1  *A4, A7
     || LDW.D2T1  *B4, A8
        NOP       4
        BNOP.S2   B3, 5
    `;
    assert.ok(
      auditDspCfg(assembleC674x(badParallelLoad, 0x1183d400)).writePortHazardErrors.some(e =>
        e.includes("T1 load write port"),
      ),
    );
    const goodParallelLoad = `
      entry:
        LDW.D1T1  *A4, A7
     || LDW.D2T2  *B4, B8
        NOP       4
        BNOP.S2   B3, 5
    `;
    assert.deepEqual(
      auditDspCfg(assembleC674x(goodParallelLoad, 0x1183d400)).writePortHazardErrors,
      [],
    );

    // 6. Cross-CFG branch delay-slot write-port collision (INTSP in delay slot 3 -> ADD at target)
    const badBranchDelay = `
      entry:
        B.S1      target
        NOP       2
        INTSP.L1  A5, A5
        NOP       2
      target:
        ADD.L1    1, A6, A6
        BNOP.S2   B3, 5
    `;
    assert.ok(
      auditDspCfg(assembleC674x(badBranchDelay, 0x1183d500)).writePortHazardErrors.some(
        e => e.includes("ADD") && e.includes(".L1 write port") && e.includes("INTSP"),
      ),
    );

    // 6b. Delay slots after an unconditional branch must NOT fall through lexically into a
    //     subsequent separately-called helper (regression guard against false positives).
    const safeBranchDelayThenHelper = `
      entry:
        B.S1      target
        NOP       2
        INTSP.L1  A5, A5
        NOP       2
      helper:
        ADD.L1    1, A6, A6
        BNOP.S2   B3, 5
      target:
        NOP       4
        BNOP.S2   B3, 5
    `;
    const safeDelayAudit = auditDspCfg(assembleC674x(safeBranchDelayThenHelper, 0x1183d540), {
      entryAddrs: [0x1183d540],
    });
    assert.deepEqual(safeDelayAudit.writePortHazardErrors, []);

    // 6c. Predicated BNOP executes its NOP cycles unconditionally even when not taken
    //     (TI SPRUFE8B), so an in-flight INTSP in the same packet drains before fallthrough.
    const safePredBnopFallthrough = `
      entry:
        [A0] BNOP.S2 target, 5
     ||      INTSP.L1 A5, A5
        NOP       2
        ADD.L1    1, A6, A6
        BNOP.S2   B3, 5
      target:
        BNOP.S2   B3, 5
    `;
    const safeBnopAudit = auditDspCfg(assembleC674x(safePredBnopFallthrough, 0x1183d580), {
      entryAddrs: [0x1183d580],
    });
    assert.deepEqual(safeBnopAudit.loadHazardErrors, []);
    assert.deepEqual(safeBnopAudit.writePortHazardErrors, []);

    // 6d. Mutually exclusive predicates with unchanged predicate register do not collide,
    //     while clobbering the predicate register in between (even via an in-flight load)
    //     or matching polarities MUST still be flagged as a write-port collision.
    const safeMutexPred = `
      entry:
        [A0]  INTSP.L1  A5, A5
        NOP             2
        [!A0] ADD.L1    1, A6, A6
        NOP             3
        BNOP.S2         B3, 5
    `;
    assert.deepEqual(
      auditDspCfg(assembleC674x(safeMutexPred, 0x1183d5c0)).writePortHazardErrors,
      [],
    );

    const badClobberedPred = `
      entry:
        [A0]  INTSP.L1  A5, A5
        CMPEQ.L1        0, A1, A0
        NOP             1
        [!A0] ADD.L1    1, A6, A6
        NOP             3
        BNOP.S2         B3, 5
    `;
    assert.ok(
      auditDspCfg(assembleC674x(badClobberedPred, 0x1183d600)).writePortHazardErrors.some(
        e => e.includes("ADD") && e.includes(".L1 write port") && e.includes("INTSP"),
      ),
    );

    const badSamePred = `
      entry:
        [A0]  INTSP.L1  A5, A5
        NOP             2
        [A0]  ADD.L1    1, A6, A6
        NOP             3
        BNOP.S2         B3, 5
    `;
    assert.ok(
      auditDspCfg(assembleC674x(badSamePred, 0x1183d640)).writePortHazardErrors.some(
        e => e.includes("ADD") && e.includes(".L1 write port") && e.includes("INTSP"),
      ),
    );

    // 7. End-to-end auditDspTarget throws on write-port hazard
    const root = makeTempDir(t);
    const badSpec = readDspPatchSpec(
      writeDspSpec(
        root,
        "dsp_entry:\n  INTSP.L2 B4, B4\n  ADD.L2 B5, B7, B5\n  ADD.L1 -1, A3, A3\n  ADD.L2 -1, B0, B0\n  BNOP.S2 B3, 5\n",
      ),
    );
    assert.throws(() => auditDspTarget(badSpec.dsp, badSpec.root), /\.L2 write port/);
  });

  test("real DSP patches link and pass static audit deterministically", () => {
    const slugs = ["cat-dvs-upload", "cessb", "dsp-idle"];
    for (const slug of slugs) {
      const spec = readDspPatchSpec(join(REPO_ROOT, "patches", slug, "patch.toml"));
      const first = linkDspTarget(spec.dsp, spec.root);
      const second = linkDspTarget(spec.dsp, spec.root);
      const audited = auditDspTarget(spec.dsp, spec.root, {
        patchName: slug,
        conflictsWithScope: spec.conflicts.includes("scope"),
      });
      assert.ok(audited > 0, `${slug}: expected audited instruction count > 0`);
      assert.ok(first.regions.length > 0, `${slug}: expected non-empty linked regions`);
      assert.ok(
        Object.keys(first.placedSymbols).length > 0,
        `${slug}: expected non-empty placed symbols`,
      );
      assert.deepEqual(first.placedSymbols, second.placedSymbols, `${slug}: non-deterministic symbols`);
      assert.deepEqual(
        first.regions.map(r => ({ address: r.address, hex: bytesToHex(r.data), erased: r.erased })),
        second.regions.map(r => ({ address: r.address, hex: bytesToHex(r.data), erased: r.erased })),
        `${slug}: non-deterministic regions`,
      );
    }
  });

  test("verifyDspPatchComposition supports mixed MAIN+DSP specs and conflicts=['scope']", t => {
    const root = makeTempDir(t);
    const stockDat = serializeDspDat(0x11802000, [
      [0x11802000, new Uint8Array(32)],
      [0x11815160, new Uint8Array(32)],
    ]);
    const stockSha = createHash("sha256").update(stockDat).digest("hex");
    const profile = {
      component: [
        {
          board: "MAIN",
          version: "01-10",
          name: "AH065_M_V0110.SFL",
          bytes: 16,
          sha256: "0".repeat(64),
          decoded_bytes: 0x60000,
          decoded_sha256: "0".repeat(64),
        },
        {
          board: "DSP",
          version: "02-05",
          name: "AH065_V0205.dat",
          bytes: stockDat.length,
          sha256: stockSha,
          image_base: 0x11800000,
          decoded_bytes: 0x40000,
        },
      ],
    };
    const pdir = join(root, "patches", "mixed-dsp");
    mkdirSync(pdir, { recursive: true });
    writeFileSync(join(pdir, "dsp_entry.s"), "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n", "utf8");
    const tomlPath = join(pdir, "patch.toml");
    writeFileSync(
      tomlPath,
      `name = "Mixed MAIN+DSP"
version = "0.1.0"
note = "Unit test mixed target."

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "01"

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["dsp_entry.s"]
over = "erased"
size = 32

[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_entry"
`,
      "utf8",
    );
    const summary = verifyDspPatchComposition("mixed-dsp", stockDat, { rootDir: root, profile });
    assert.equal(summary.patch, "mixed-dsp");
    assert.equal(summary.solo_sections, 3);
    assert.equal(summary.conflicts_with_scope, false);

    const scopePatch = join(root, "ft891_scope.patch.json");
    writeFileSync(
      scopePatch,
      JSON.stringify({
        name: "ft891_scope",
        targets: {
          dsp: {
            format: "dat-l2",
            regions: [{ offset: "0x11815170", data: "ffffffff" }],
            sections: [],
          },
        },
      }),
      "utf8",
    );
    writeFileSync(
      tomlPath,
      readFileSync(tomlPath, "utf8").replace(
        'note = "Unit test mixed target."',
        'note = "Unit test mixed target."\nconflicts = ["scope"]',
      ),
      "utf8",
    );
    const soloOnly = verifyDspPatchComposition("mixed-dsp", stockDat, {
      rootDir: root,
      profile,
      scopePatchPath: scopePatch,
    });
    assert.equal(soloOnly.conflicts_with_scope, true);
    assert.equal("stacked_l2_sha256" in soloOnly, false);
  });

  test("patchDocument preserves stock parallel bit on DSP hooks", t => {
    const root = join(makeTempDir(t), "parallel-hook");
    mkdirSync(root, { recursive: true });
    writeFileSync(join(root, "dsp_entry.s"), "dsp_entry:\n  BNOP.S2 B3, 5\n  .align 32\n", "utf8");
    const specPath = join(root, "patch.toml");
    writeFileSync(
      specPath,
      `name = "Parallel Hook DSP"
version = "0.1.0"
note = "Parallel hook test."

[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = 0x1183e000
sources = ["dsp_entry.s"]
over = "erased"
size = 32

[[target.dsp.hook]]
address = 0x1180eb24
insn = "callp"
symbol = "dsp_entry"
`,
      "utf8",
    );
    const block = new Uint8Array(32);
    block.set(packU32Le(0x00000001), 4);
    const stockDat = serializeDspDat(0x11802000, [
      [0x11802000, new Uint8Array(32)],
      [0x1180eb20, block],
    ]);
    const profile = {
      component: [
        {
          board: "DSP",
          version: "02-05",
          name: "AH065_V0205.dat",
          bytes: stockDat.length,
          sha256: createHash("sha256").update(stockDat).digest("hex"),
          image_base: 0x11800000,
          decoded_bytes: 0x40000,
        },
      ],
    };
    const specAuto = readSpec(specPath, { profile });
    const { regions } = linkDspTarget(toDspTargetSpec(specAuto.targets.dsp), root);
    const doc = patchDocument(specAuto, { dsp: regions }, { dsp: stockDat }, { stackable: true });
    const hookHex = doc.targets.dsp.regions[0].hex;
    assert.equal(hexToBytes(hookHex)[0] & 1, 1);
  });
});

// Keep DSP_TWO_SECTOR_CEILING referenced to assert exact constant value.
test("DSP two-sector NOR ceiling constant is 128 KiB", () => {
  assert.equal(DSP_TWO_SECTOR_CEILING, 131072);
});
