/** Offline unit tests for tools/verify-patches.ts. */

import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { hexAddr } from "../tools/c674x/index.ts";
import type { MenuItem, Region } from "../tools/patchbuild.ts";
import {
  auditDisassembly,
  auditHookDisassembly,
  auditMenuItemDescriptors,
  auditPtrRegion,
  parsePlaceTextEnds,
  verifyPatchBuildAndAudit,
  verifyPatchStructure,
} from "../tools/verify-patches.ts";

function withTempDir(fn: (dir: string) => void): void {
  const dir = mkdtempSync(join(tmpdir(), "ft891-vp-test-"));
  try {
    fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function u32Be(value: number): Uint8Array {
  const out = new Uint8Array(4);
  new DataView(out.buffer).setUint32(0, value >>> 0, false);
  return out;
}

test("audit accepts valid cave branches and declared calls", () => {
  const listing = `
Disassembly of section .place0:

00040000 <_entry>:
   40000:\ta8 9e       \tcmp.b\t#0x9e,r0l
   40002:\t58 30 00 04 \tbls\t.+4 (0x4000a)
   40006:\t5e 01 e8 3a \tjsr\t@0x1e83a:24
   4000a:\t5a 00 d4 6c \tjmp\t@0xd46c:24
`;
  const count = auditDisassembly(listing, {
    placeRange: [0x40000, 0x4000e],
    allowedSymbols: new Set([0x1e83a, 0xd46c]),
  });
  assert.equal(count, 4);
});

test("audit rejects wrapped branch escaping cave", () => {
  const listing = `
   40000:\ta8 01       \tcmp.b\t#0x1,r0l
   40002:\t46 96       \tbne\t.-106 (0x3ff9a)
   40004:\t54 70       \trts
`;
  assert.throws(
    () =>
      auditDisassembly(listing, {
        placeRange: [0x40000, 0x40006],
        allowedSymbols: new Set(),
      }),
    /escapes cave/,
  );
});

test("audit rejects undeclared absolute call target", () => {
  const listing = `
   40000:\t5e 01 23 44 \tjsr\t@0x12344:24
   40004:\t54 70       \trts
`;
  assert.throws(
    () =>
      auditDisassembly(listing, {
        placeRange: [0x40000, 0x40006],
        allowedSymbols: new Set([0x1e83a]),
      }),
    /neither in a placed cave nor declared/,
  );
});

test("audit rejects known simulator hazard opcodes", () => {
  const listingCcr = `
   40000:\t01 40 6d f0 \tstc\tccr,@-er7
   40004:\t54 70       \trts
`;
  assert.throws(
    () =>
      auditDisassembly(listingCcr, {
        placeRange: [0x40000, 0x40006],
        allowedSymbols: new Set(),
      }),
    /stc\/ldc ccr stack op/,
  );

  const listingCmp = `
   40000:\t01 0a 48 27 \tcmp.l\t@0x48020:32,er7
   40008:\t54 70       \trts
`;
  assert.throws(
    () =>
      auditDisassembly(listingCmp, {
        placeRange: [0x40000, 0x4000a],
        allowedSymbols: new Set(),
      }),
    /memory-operand cmp\.l/,
  );
});

test("auditHookDisassembly validates target and insn", () => {
  const listing = "   cf8c:\t5a 04 00 00 \tjmp\t@0x40000:24\n";
  auditHookDisassembly(listing, {
    expectedInsn: "jmp",
    knownAddrs: new Set([0x40000, 0x40004]),
  });
  assert.throws(
    () =>
      auditHookDisassembly(listing, {
        expectedInsn: "jmp",
        knownAddrs: new Set([0x40002]),
      }),
    /not an instruction entry/,
  );
});

test("auditPtrRegion validates target and length", () => {
  const good: Region = {
    address: 0x40008,
    data: new Uint8Array(Buffer.from("00040400", "hex")),
    erased: true,
    expect: null,
  };
  auditPtrRegion(good, { board: "main", knownAddrs: new Set([0x40400, 0x40404]) });
  assert.throws(
    () => auditPtrRegion(good, { board: "main", knownAddrs: new Set([0x40402]) }),
    /not an instruction entry/,
  );

  const short: Region = {
    address: 0x40008,
    data: new Uint8Array([0x00, 0x04]),
    erased: true,
    expect: null,
  };
  assert.throws(
    () => auditPtrRegion(short, { board: "main", knownAddrs: new Set([0x40400]) }),
    /expected 4-byte pointer/,
  );
});

test("lifecycle pointer must be dispatchable even at an instruction", () => {
  const label = "patches/test-client (main .ptr0)";
  for (const target of [0x3f000, 0x40001, 0x60000]) {
    assert.throws(
      () =>
        auditPtrRegion(
          { address: 0x48208, data: u32Be(target), erased: true, expect: null },
          { board: "main", knownAddrs: new Set([target]), label },
        ),
      new RegExp(`test-client.*0x48208.*lifecycle.*${hexAddr(target)}`),
    );
  }
  for (const [slot, target] of [
    [0x48200, 0x40000],
    [0x4821c, 0x5fffe],
    [0x58e40, 0x40000],
    [0x58e5c, 0x5fffe],
  ] as const) {
    const ptr: Region = { address: slot, data: u32Be(target), erased: true, expect: null };
    auditPtrRegion(ptr, { board: "main", knownAddrs: new Set([target]) });
    assert.throws(
      () => auditPtrRegion(ptr, { board: "main", knownAddrs: new Set([target - 2]) }),
      /not an instruction entry/,
    );
  }
});

test("display and badge callbacks must be dispatchable", () => {
  for (const slot of [0x44308, 0x4430c, 0x44310, 0x44314, 0x44318, 0x4d000, 0x4d00c]) {
    for (const target of [0x3fffe, 0x40001, 0x60000]) {
      assert.throws(
        () =>
          auditPtrRegion(
            { address: slot, data: u32Be(target), erased: true, expect: null },
            { board: "main", knownAddrs: new Set([target]) },
          ),
        /callback/,
      );
    }
  }
});

test("menu-bus descriptor pointer allows rodata inside place bounds", () => {
  const ptr: Region = { address: 0x51008, data: u32Be(0x52100), erased: true, expect: null };
  auditPtrRegion(ptr, {
    board: "main",
    knownAddrs: new Set([0x52000]),
    placeBounds: [[0x52000, 0x52140]],
  });
  assert.throws(
    () =>
      auditPtrRegion(ptr, {
        board: "main",
        knownAddrs: new Set([0x52000]),
        placeBounds: [[0x52000, 0x52080]],
      }),
    /does not lie inside a placed cave/,
  );
  for (const bad of [0x3fffe, 0x52001, 0x60000]) {
    assert.throws(
      () =>
        auditPtrRegion(
          { address: 0x51000, data: u32Be(bad), erased: true, expect: null },
          { board: "main", knownAddrs: new Set(), placeBounds: [[0x30000, 0x61000]] },
        ),
      /menu-bus descriptor/,
    );
  }
});

test("auditMenuItemDescriptors verifies binary parity", () => {
  const item: MenuItem = {
    menu: "19-03",
    descriptor: "my_desc",
    title: "BAND KEY",
    kind: "enum",
    default: 1,
    min: 0,
    max: 1,
    step: 1,
    summary: "Band key mode.",
    options: [
      { value: 0, label: "PICKER", description: "" },
      { value: 1, label: "UP-DN", description: "" },
    ],
    unit: null,
    readOnly: false,
    vfoRefresh: true,
    subscreen: false,
  };
  const opsAddr = 0x52000;
  const descAddr = 0x52020;
  const optsAddr = 0x52040;
  const goodDesc = Buffer.concat([
    Buffer.from([1, 0x21, 1, 0, 1, 1, 0, 0]),
    Buffer.from(u32Be(optsAddr)),
    Buffer.from(u32Be(opsAddr)),
    Buffer.from("BAND KEY       ", "ascii"),
    Buffer.from([0]),
  ]);
  const goodOpts = Buffer.from("PICKER    UP-DN     ", "ascii");
  const cave = new Uint8Array(0x60);
  cave.set(goodDesc, 0x20);
  cave.set(goodOpts, 0x40);
  const ptrRegions: Region[] = [
    { address: 0x51008, data: u32Be(descAddr), erased: true, expect: null },
  ];
  const placeRegions: Region[] = [{ address: 0x52000, data: cave, erased: true, expect: null }];

  auditMenuItemDescriptors([item], {
    ptrRegions,
    placeRegions,
    knownAddrs: new Set([opsAddr]),
  });

  const subCave = new Uint8Array(cave);
  subCave[0x21] = 0x61; // ENUM (1) | VFO_REFRESH (0x20) | SUBSCREEN (0x40)
  auditMenuItemDescriptors([{ ...item, subscreen: true }], {
    ptrRegions,
    placeRegions: [{ address: 0x52000, data: subCave, erased: true, expect: null }],
    knownAddrs: new Set([opsAddr]),
  });

  const badCave = new Uint8Array(cave);
  badCave.set(Buffer.from("BROKEN", "ascii"), 0x40);
  assert.throws(
    () =>
      auditMenuItemDescriptors([item], {
        ptrRegions,
        placeRegions: [{ address: 0x52000, data: badCave, erased: true, expect: null }],
        knownAddrs: new Set([opsAddr]),
      }),
    /enum labels/,
  );
});

test("lifecycle range does not apply to other tables", () => {
  for (const [board, slot] of [
    ["main", 0x40008],
    ["panel", 0x48208],
  ] as const) {
    auditPtrRegion(
      { address: slot, data: u32Be(0x3f000), erased: true, expect: null },
      { board, knownAddrs: new Set([0x3f000]) },
    );
  }
});

test("structure check catches missing required file and catalog entry", () => {
  withTempDir(root => {
    const pdir = join(root, "demo-mod");
    mkdirSync(pdir);
    writeFileSync(join(pdir, "entry.s"), ".h8300sx\n.text\n_e:\n\trts\n");
    writeFileSync(
      join(pdir, "patch.toml"),
      `name = "demo"
version = "0.1"
note = "demo"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40000
sources = ["entry.s"]
over = "erased"
size = 2
`,
      "utf8",
    );
    const catalog = join(root, "README.md");
    writeFileSync(catalog, "# Patches\n", "utf8");
    assert.throws(() => verifyPatchStructure(root, catalog), /missing required file bench-card\.md/);
  });
});

test("parsePlaceTextEnds extracts rodata boundary", () => {
  const symtab = `
00040600 g       .place0\t00000000 _entry
00040984 g       .place0\t00000000 __place0_text_end
00040984 l       .place0\t00000000 fav_menu_abbr_table
00041200 g       .place1\t00000000 __place1_text_end
`;
  assert.deepEqual(parsePlaceTextEnds(symtab), { 0: 0x40984, 1: 0x41200 });
});

test("verifyPatchBuildAndAudit accepts bytes-only patch", () => {
  withTempDir(tmp => {
    const pdir = join(tmp, "bytes-only");
    mkdirSync(pdir);
    writeFileSync(
      join(pdir, "patch.toml"),
      `name = "Bytes Only"
version = "0.1"
note = "Single-byte ROM edits."

[target.main]
release = "01-10"

[[target.main.bytes]]
address = 0x1000
hex = "10"
`,
      "utf8",
    );
    const insns = verifyPatchBuildAndAudit(pdir, "/nonexistent-binutils");
    assert.equal(insns, 0);
  });
});

test("structure check enforces SemVer and testing table", () => {
  withTempDir(root => {
    const pdir = join(root, "demo-mod");
    mkdirSync(pdir);
    for (const req of ["README.md", "bench-card.md", "test_host.c", "test_sim.s", "test-acceptance.ts"]) {
      writeFileSync(join(pdir, req), "placeholder\n", "utf8");
    }
    writeFileSync(join(pdir, "entry.s"), ".h8300sx\n.text\n_e:\n\trts\n");
    const catalog = join(root, "README.md");
    writeFileSync(catalog, "demo-mod/README.md\n", "utf8");

    writeFileSync(
      join(pdir, "patch.toml"),
      `name = "demo"
version = "0.1"
note = "demo"

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
`,
      "utf8",
    );
    assert.throws(() => verifyPatchStructure(root, catalog), /SemVer/);

    writeFileSync(
      join(pdir, "patch.toml"),
      `name = "demo"
version = "0.2.0"
note = "demo"

[testing]
status = "bench"
tested_version = "0.2"

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
`,
      "utf8",
    );
    assert.throws(() => verifyPatchStructure(root, catalog), />= 1\.0\.0/);

    writeFileSync(
      join(pdir, "patch.toml"),
      `name = "demo"
version = "1.0.0"
note = "demo"

[testing]
status = "bench"
tested_version = "1.0"

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
`,
      "utf8",
    );
    verifyPatchStructure(root, catalog);

    // Reject legacy Python test_acceptance.py (alone or alongside test-acceptance.ts)
    writeFileSync(join(pdir, "test_acceptance.py"), "# legacy\n", "utf8");
    assert.throws(
      () => verifyPatchStructure(root, catalog),
      /legacy test_acceptance\.py is not allowed/,
    );
    unlinkSync(join(pdir, "test-acceptance.ts"));
    assert.throws(
      () => verifyPatchStructure(root, catalog),
      /missing required file test-acceptance\.ts/,
    );
    unlinkSync(join(pdir, "test_acceptance.py"));
    writeFileSync(join(pdir, "test-acceptance.ts"), "export {};\n", "utf8");
    verifyPatchStructure(root, catalog);
  });
});

test("structure check rejects sticky radio_mode RX guards", () => {
  withTempDir(tmp => {
    const root = join(tmp, "patches");
    const pdir = join(root, "demo");
    mkdirSync(pdir, { recursive: true });
    for (const fname of ["README.md", "bench-card.md", "test_host.c", "test_sim.s", "test-acceptance.ts"]) {
      writeFileSync(join(pdir, fname), "ok\n", "utf8");
    }
    const catalog = join(root, "README.md");
    writeFileSync(catalog, "[demo](demo/README.md)\n", "utf8");
    writeFileSync(
      join(pdir, "patch.toml"),
      `name = "demo"
version = "0.1.0"
note = "demo"

[testing]
status = "cpu"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x50600
sources = ["entry.s"]
over = "erased"
size = 64

[target.main.symbols]
radio_mode_flags = 0xff2023
wait_tuner_flags = 0xff2027
`,
      "utf8",
    );

    for (const badMask of ["0x8f", "0x8d", "0x06", "0x02", "0x04"]) {
      writeFileSync(join(pdir, "entry.s"), `\tRX_GUARD_ENTRY radio_mode_flags, ${badMask}\n`, "utf8");
      assert.throws(() => verifyPatchStructure(root, catalog), /0xff2023 bits 1\.\.2/);
    }
    for (const badTuner of ["0xc0", "0x40"]) {
      writeFileSync(join(pdir, "entry.s"), `\tRX_GUARD_ENTRY wait_tuner_flags, ${badTuner}\n`, "utf8");
      assert.throws(() => verifyPatchStructure(root, catalog), /0xff2027 bit 6/);
    }
    writeFileSync(join(pdir, "entry.s"), "\tmov.b @radio_mode_flags:24, r0l\n\tbne .Lskip:16\n", "utf8");
    assert.throws(() => verifyPatchStructure(root, catalog), /unmasked branch on 0xff2023/);

    for (const goodAsm of [
      "\tRX_GUARD_ENTRY radio_mode_flags, 0x89\n",
      "\tRX_GUARD_ENTRY radio_mode_flags, 0x80\n",
      "\tRX_GUARD_ENTRY wait_tuner_flags, 0x80\n",
      "\tmov.b @radio_mode_flags:24, r0l\n\tand.b #0x89, r0l\n\tbne .Lskip:16\n",
      "\tmov.b @radio_mode_flags:24, r0l\n\tand.b #0x8d, r0l\n\tcmp.b #0x08, r0l\n\tbne .Lskip:16\n",
    ]) {
      writeFileSync(join(pdir, "entry.s"), goodAsm, "utf8");
      verifyPatchStructure(root, catalog);
    }
  });
});

test("structure check supports DSP-only patch without H8 files", () => {
  withTempDir(tmp => {
    const root = join(tmp, "patches");
    const pdir = join(root, "demo-dsp");
    mkdirSync(pdir, { recursive: true });
    for (const fname of ["README.md", "bench-card.md", "test-dsp.test.ts"]) {
      writeFileSync(join(pdir, fname), "ok\n", "utf8");
    }
    writeFileSync(
      join(pdir, "dsp_entry.s"),
      "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
      "utf8",
    );
    writeFileSync(
      join(pdir, "patch.toml"),
      `name = "Demo DSP"
version = "0.1.0"
note = "DSP-only fixture."

[testing]
status = "cpu"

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
    const catalog = join(root, "README.md");
    writeFileSync(catalog, "[demo-dsp](demo-dsp/README.md)\n", "utf8");
    verifyPatchStructure(root, catalog);
    assert.equal(verifyPatchBuildAndAudit(pdir, null), 8);

    unlinkSync(join(pdir, "test-dsp.test.ts"));
    assert.throws(
      () => verifyPatchStructure(root, catalog),
      /missing required file test-dsp\.test\.ts/,
    );
  });
});
