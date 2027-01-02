/** Exhaustive offline unit tests for patches/rx-eq DSP 02-05 target (zero vendor firmware required). */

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

const CAVE_BASE = 0x11837b00;
const RAM_BASE = 0x11839d00;
const RAM_END = 0x11839e00;

function syntheticStockDat(): Uint8Array {
  return serializeDspDat(0x11802000, [
    [0x11802000, new Uint8Array(32)],
    [0x11804060, new Uint8Array(32)], // cat-dvs-upload INT5 hook (0x11804064)
    [0x11809280, new Uint8Array(64)], // dsp-idle DNR/DNF hooks + rx-eq L-Cut hook (0x118092b8)
    [0x1180a6c0, new Uint8Array(32)], // cessb_proc_bypass hook (0x1180a6cc)
    [0x1180da40, new Uint8Array(32)], // spectral_dnr_hook (0x1180da40)
    [0x1180eb20, new Uint8Array(32)], // ft891_scope hook (0x1180eb24)
    [0x1180ebe0, new Uint8Array(32)], // cat-dvs-upload UART0 cmd hook (0x1180ebe0)
    [0x1180ec60, new Uint8Array(32)], // cat-dvs-upload UART0 poll hook (0x1180ec70)
    [0x11812ec0, new Uint8Array(0xc0)], // dsp-idle INT7 edits
    [0x11815100, new Uint8Array(64)], // spectral_dnr_boot_init (0x11815114) + rx_eq_boot_init (0x11815120)
    [0x11815160, new Uint8Array(32)], // dsp-idle main loop hook
    [0x11815c60, new Uint8Array(32)], // cessb_mod_ssb_hook (0x11815c70)
    [0x1181d090, new Uint8Array(6856)], // stock sec2 (4096 B 1024-pt + 2048 B 512-pt twiddles + 712 B tail)
  ]);
}

describe("patches/rx-eq DSP target", () => {
  const spec = readDspPatchSpec(SPEC_PATH);
  const dsp = spec.dsp;
  const { regions, assembledObjs, placedSymbols } = linkDspTarget(dsp, spec.root);
  assert.equal(assembledObjs.length, 1);
  const obj = assembledObjs[0];

  test("spec metadata, allocations, and hardware guard", () => {
    assert.equal(spec.version, "0.1.0");
    assert.deepEqual(spec.conflicts, []);
    assert.deepEqual(new Set(spec.targetNames), new Set(["main", "dsp"]));
    assert.deepEqual(spec.requires, ["menu-bus", "function-pages"]);
    assert.deepEqual(spec.menuNumbers, ["19-31"]);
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
    assert.equal(spec.allocations.dspL2Cave[0].start, CAVE_BASE);
  });

  test("cave alignment, symbols, and word-7 non-compact safety", () => {
    assert.equal(obj.baseAddress, CAVE_BASE);
    assert.equal(obj.data.length % 32, 0);
    assert.equal(placedSymbols.rx_eq_boot_init, CAVE_BASE);
    for (const name of [
      "rx_eq_boot_init",
      "rx_eq_lcut_hook",
      "rxeq_slow_path",
      "rxeq_clamp_loop",
      "rxeq_band_loop",
      "rxeq_limit_loop",
      "rxeq_flush_all",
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

  test("hooks preserve exact parallel p-bits and CALLP encoding", () => {
    const edits = new Map(regions.slice(1).map(r => [r.address, readU32Le(r.data, 0)]));
    assert.deepEqual(new Set(edits.keys()), new Set([0x11815120, 0x118092b8]));
    assert.equal(edits.get(0x11815120)! & 1, 0, "0x11815120 must preserve p=0");
    assert.equal(edits.get(0x118092b8)! & 1, 1, "0x118092b8 must preserve p=1");
    for (const [addr, word] of edits) {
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
    const verified = auditDspTarget(dsp, spec.root, { patchName: "rx-eq" });
    assert.ok(verified > 100);
  });

  test("6-way stack (incl. ft891_scope + spectral-dnr) and 5-way stack (without spectral-dnr) fit under 2-sector ceiling", () => {
    const dspDoc = buildDspDatL2Target(dsp, regions);
    assert.deepEqual(dspDoc.trim_sections, [{ address: "0x1181e090", size: 2048 }]);

    const idleSpec = readDspPatchSpec(join(PATCHES_ROOT, "dsp-idle/patch.toml"));
    const idleLinked = linkDspTarget(idleSpec.dsp, idleSpec.root);
    const dvsSpec = readDspPatchSpec(join(PATCHES_ROOT, "cat-dvs-upload/patch.toml"));
    const dvsLinked = linkDspTarget(dvsSpec.dsp, dvsSpec.root);
    const cessbSpec = readDspPatchSpec(join(PATCHES_ROOT, "cessb/patch.toml"));
    const cessbLinked = linkDspTarget(cessbSpec.dsp, cessbSpec.root);
    const sdnrSpec = readDspPatchSpec(join(PATCHES_ROOT, "spectral-dnr/patch.toml"));
    const sdnrLinked = linkDspTarget(sdnrSpec.dsp, sdnrSpec.root);

    const fiveWayNoSdnr =
      FT891_SCOPE_DAT_SIZE +
      (idleLinked.assembledObjs[0].data.length + 8) +
      (dvsLinked.assembledObjs[0].data.length + 8) +
      (cessbLinked.assembledObjs[0].data.length + 8) +
      (obj.data.length + 8) -
      2048;
    assert.ok(
      fiveWayNoSdnr <= DSP_TWO_SECTOR_CEILING,
      `5-way DSP stack without spectral-dnr (${fiveWayNoSdnr} B) exceeds ${DSP_TWO_SECTOR_CEILING} B`,
    );

    const sixWayTotal =
      fiveWayNoSdnr + (sdnrLinked.assembledObjs[0].data.length + 8) - 4096;
    assert.ok(
      sixWayTotal <= DSP_TWO_SECTOR_CEILING,
      `6-way DSP stack (${sixWayTotal} B) exceeds ${DSP_TWO_SECTOR_CEILING} B`,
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
      mk("rx-eq", dspDoc),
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
    const doc = patchDocument(
      fullSpec,
      { main: [], dsp: regions },
      {},
      { depTargets: { "menu-bus": ["main"], "function-pages": ["main"] } },
    );
    assert.deepEqual(doc.targets.dsp.trim_sections, [{ address: "0x1181e090", size: 2048 }]);
  });
});
