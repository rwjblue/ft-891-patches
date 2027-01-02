/** Exhaustive offline unit tests for patches/cw-filter-600-700 DSP 02-05 target (zero vendor firmware required). */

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
import { loadProfile, patchDocument, PROFILE_PATH, readSpec } from "../../tools/patchbuild.ts";

const PATCH_DIR = import.meta.dirname;
const PATCHES_ROOT = dirname(PATCH_DIR);
const SPEC_PATH = join(PATCH_DIR, "patch.toml");

const CAVE_BASE = 0x1183c400;
const CAVE_SIZE = 544;
const RAM_BASE = 0x1183c700;
const RAM_END = 0x1183c710;

function syntheticStockDat(): Uint8Array {
  return serializeDspDat(0x11802000, [
    [0x11802000, new Uint8Array(32)],
    [0x118038c0, new Uint8Array(32)], // dsp_rx_if_filter_run hook (0x118038cc)
    [0x11804060, new Uint8Array(32)], // cat-dvs-upload INT5 hook (0x11804064)
    [0x11809280, new Uint8Array(64)], // dsp-idle DNR/DNF hooks + rx-eq hook (0x118092b8)
    [0x1180a6c0, new Uint8Array(32)], // cessb_proc_bypass hook (0x1180a6cc)
    [0x1180da40, new Uint8Array(32)], // spectral_dnr_hook (0x1180da40)
    [0x1180eb20, new Uint8Array(32)], // ft891_scope hook (0x1180eb24)
    [0x1180ebe0, new Uint8Array(32)], // cat-dvs-upload UART0 cmd hook (0x1180ebe0)
    [0x1180ec60, new Uint8Array(32)], // cat-dvs-upload UART0 poll hook (0x1180ec70)
    [0x11812ec0, new Uint8Array(0xc0)], // dsp-idle INT7 edits
    [0x11815100, new Uint8Array(64)], // spectral_dnr_boot_init (0x11815114) + rx_eq_boot_init (0x11815120)
    [0x11815160, new Uint8Array(32)], // dsp-idle main loop hook
    [0x11815c60, new Uint8Array(32)], // cessb_mod_ssb_hook (0x11815c70)
    [0x11816f00, new Uint8Array(96)], // dsp_entry_c_int00 (0x11816f28)
    [0x11817400, new Uint8Array(13836)], // stock sec5 (.cinit containing 0x118188a8/9b8/ab8 trims)
    [0x1181d090, new Uint8Array(6856)], // stock sec2 (FFT twiddles + tail)
  ]);
}

describe("patches/cw-filter-600-700 DSP target", () => {
  const spec = readDspPatchSpec(SPEC_PATH);
  const dsp = spec.dsp;
  const { regions, assembledObjs, placedSymbols } = linkDspTarget(dsp, spec.root);
  assert.equal(assembledObjs.length, 1);
  const obj = assembledObjs[0];

  test("spec metadata, reclaimed ft891_eq allocations, and hardware guard", () => {
    assert.equal(spec.version, "0.1.0");
    assert.deepEqual(spec.conflicts, ["eq"]);
    assert.deepEqual(new Set(spec.targetNames), new Set(["main", "dsp"]));
    assert.deepEqual(spec.requires, []);
    assert.equal(dsp.release, "02-05");
    assert.equal(dsp.imageFormat, "dat-l2");
    assert.equal(dsp.hardwareGuard.codec, "CS4270");
    assert.deepEqual(dsp.hardwareGuard.compatibleVersions, ["02-05"]);
    assert.deepEqual(dsp.hardwareGuard.incompatibleVersions, ["02-06", "02-08"]);
    assert.equal(spec.allocations.dspL2Cave.length, 1);
    assert.deepEqual(
      [spec.allocations.dspL2Cave[0].start, spec.allocations.dspL2Cave[0].end],
      [CAVE_BASE, CAVE_BASE + CAVE_SIZE],
    );
    assert.equal(spec.allocations.dspL2Ram.length, 1);
    assert.deepEqual(
      [spec.allocations.dspL2Ram[0].start, spec.allocations.dspL2Ram[0].end],
      [RAM_BASE, RAM_END],
    );
  });

  test("cave alignment, entry symbols, and word-7 non-compact safety", () => {
    assert.equal(obj.baseAddress, CAVE_BASE);
    assert.equal(obj.data.length, CAVE_SIZE);
    assert.equal(obj.data.length % 32, 0);
    assert.equal(placedSymbols.cw_boot_cinit_hook, CAVE_BASE);
    for (const name of [
      "cw_boot_cinit_hook",
      "cw600_cinit_loop",
      "cw_width_build_hook",
      "cw600_ext_lo",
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

  test("hooks preserve exact parallel p-bits and instruction encodings", () => {
    const edits = new Map(regions.slice(1).map(r => [r.address, readU32Le(r.data, 0)]));
    assert.deepEqual(new Set(edits.keys()), new Set([0x11816f28, 0x118038cc]));
    assert.equal(edits.get(0x11816f28)! & 1, 0, "0x11816f28 must preserve p=0");
    assert.equal(edits.get(0x118038cc)! & 1, 1, "0x118038cc must preserve p=1");
    assert.equal((edits.get(0x118038cc)! >>> 28) & 0xf, 0x1, "0x118038cc must be CALLP");
  });

  test("zero EMIFA references and static audit passes", () => {
    assert.deepEqual(findEmifaReferences(obj), []);
    for (const [name, addr] of Object.entries(dsp.symbols)) {
      assert.ok(
        !(addr >= EMIFA_CS2_START && addr < EMIFA_CS2_END),
        `symbol ${name} (${hexAddr(addr)}) must not target EMIFA NOR flash`,
      );
    }
    const verified = auditDspTarget(dsp, spec.root, { patchName: "cw-filter-600-700" });
    assert.ok(verified > 100);
  });

  test("5-way, 6-way, and 7-way stacks (incl. ft891_scope & synthetic rx-eq) fit under 2-sector ceiling", () => {
    const dspDoc = buildDspDatL2Target(dsp, regions);
    assert.deepEqual(dspDoc.trim_sections, [
      { address: "0x118188a8", size: 192 },
      { address: "0x118189b8", size: 160 },
      { address: "0x11818ab8", size: 192 },
    ]);

    const idleSpec = readDspPatchSpec(join(PATCHES_ROOT, "dsp-idle/patch.toml"));
    const idleLinked = linkDspTarget(idleSpec.dsp, idleSpec.root);
    const dvsSpec = readDspPatchSpec(join(PATCHES_ROOT, "cat-dvs-upload/patch.toml"));
    const dvsLinked = linkDspTarget(dvsSpec.dsp, dvsSpec.root);
    const cessbSpec = readDspPatchSpec(join(PATCHES_ROOT, "cessb/patch.toml"));
    const cessbLinked = linkDspTarget(cessbSpec.dsp, cessbSpec.root);
    const sdnrSpec = readDspPatchSpec(join(PATCHES_ROOT, "spectral-dnr/patch.toml"));
    const sdnrLinked = linkDspTarget(sdnrSpec.dsp, sdnrSpec.root);

    // Conservative interior-split trim savings: (192-8) + (160-8) + (192-8) = 520 B.
    const trimSavings = (192 - 8) + (160 - 8) + (192 - 8);
    const cwNetOverhead = obj.data.length + 8 - trimSavings;
    const fiveWayNoSdnr =
      FT891_SCOPE_DAT_SIZE +
      (idleLinked.assembledObjs[0].data.length + 8) +
      (dvsLinked.assembledObjs[0].data.length + 8) +
      (cessbLinked.assembledObjs[0].data.length + 8) +
      cwNetOverhead;
    assert.ok(
      fiveWayNoSdnr <= DSP_TWO_SECTOR_CEILING,
      `5-way DSP stack (${fiveWayNoSdnr} B) exceeds ${DSP_TWO_SECTOR_CEILING} B`,
    );

    const sixWayWithSdnr =
      fiveWayNoSdnr + (sdnrLinked.assembledObjs[0].data.length + 8) - 6136;
    assert.ok(
      sixWayWithSdnr <= DSP_TWO_SECTOR_CEILING,
      `6-way DSP stack (${sixWayWithSdnr} B) exceeds ${DSP_TWO_SECTOR_CEILING} B`,
    );

    // Full 7-way stack with in-flight #405 rx-eq (992 B cave, 2048 B twiddle_512 trim, spectral-dnr 4096 B twiddle_1024 trim):
    const sevenWayWithRxEq =
      fiveWayNoSdnr +
      (sdnrLinked.assembledObjs[0].data.length + 8 - 4088) +
      (992 + 8 - 2040);
    assert.ok(
      sevenWayWithRxEq <= DSP_TWO_SECTOR_CEILING,
      `7-way DSP stack (${sevenWayWithRxEq} B) exceeds ${DSP_TWO_SECTOR_CEILING} B`,
    );

    const stock = syntheticStockDat();
    const sha = createHash("sha256").update(stock).digest("hex");
    const mk = (id: string, doc: ReturnType<typeof buildDspDatL2Target>) => ({
      id,
      targets: { dsp: { ...doc, base_size: stock.length, base_sha256: sha } },
    });
    const scopeSynth = {
      id: "synthetic-scope",
      targets: {
        dsp: {
          base_size: stock.length,
          base_sha256: sha,
          format: "dat-l2" as const,
          sections: [{ address: "0x1183f000", hex: "00".repeat(3720) }],
          regions: [{ offset: "0x1180eb24", hex: bytesToHex(packU32Le(0x10609c13)) }],
        },
      },
    };
    const items = [
      scopeSynth,
      mk("dsp-idle", buildDspDatL2Target(idleSpec.dsp, idleLinked.regions)),
      mk("cat-dvs-upload", buildDspDatL2Target(dvsSpec.dsp, dvsLinked.regions)),
      mk("cessb", buildDspDatL2Target(cessbSpec.dsp, cessbLinked.regions)),
      mk("spectral-dnr", buildDspDatL2Target(sdnrSpec.dsp, sdnrLinked.regions)),
      mk("cw-filter-600-700", dspDoc),
    ];

    const fwd = composeDspDat(stock, items);
    const rev = composeDspDat(stock, [...items].reverse());
    assert.equal(fwd.length, rev.length);
    const [, l2Fwd] = decodeDspL2Image(fwd);
    const [, l2Rev] = decodeDspL2Image(rev);
    assert.deepEqual(l2Fwd, l2Rev);
  });

  test("production patchDocument() emits trim_sections matching buildDspDatL2Target()", () => {
    const fullSpec = readSpec(SPEC_PATH, { profile: loadProfile(PROFILE_PATH) });
    const doc = patchDocument(fullSpec, { main: [], dsp: regions }, {});
    assert.deepEqual(doc.targets.dsp.trim_sections, [
      { address: "0x118188a8", size: 192 },
      { address: "0x118189b8", size: 160 },
      { address: "0x11818ab8", size: 192 },
    ]);
  });
});
