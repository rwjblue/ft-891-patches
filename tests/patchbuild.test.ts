/** Offline unit tests for tools/patchbuild.ts. */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import {
  linkSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { readU32Le, serializeDspDat } from "../tools/c674x/index.ts";
import {
  ROOT,
  buildPatch,
  effectiveTesting,
  linkTarget,
  menuItemCat,
  menuItemCatDigits,
  menuItemKindFlagsByte,
  menuItemPtrAddress,
  menuItemSlot,
  patchDocument,
  ptrResolvedExpect,
  readSpec,
  type Region,
  type StockProfile,
  type Target,
} from "../tools/patchbuild.ts";

function withTempDir(fn: (dir: string) => void): void {
  const dir = mkdtempSync(join(tmpdir(), "ft891-pb-test-"));
  try {
    fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function writeFixture(root: string, extraToml = ""): string {
  writeFileSync(
    join(root, "entry.s"),
    ".h8300sx\n.text\n.global _entry\n_entry:\n\trts\n",
    "utf8",
  );
  const specPath = join(root, "patch.toml");
  writeFileSync(
    specPath,
    `name = "Synthetic Patch"
version = "0.1"
note = "Unit test fixture."

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40000
sources = ["entry.s"]
over = "erased"
size = 2

[[target.main.hook]]
address = 0x1000
insn = "jsr"
symbol = "_entry"
expect = "5e002000"

[target.main.symbols]
_stock_fn = 0x2000
${extraToml}
`,
    "utf8",
  );
  return specPath;
}

test("reads spec with expect and allocations", () => {
  withTempDir(tmp => {
    const specPath = writeFixture(
      tmp,
      `
[allocations]
[[allocations.main_ram]]
start = 0xFF9000
end = 0xFF9004
note = "scratch state"
`,
    );
    const spec = readSpec(specPath);
    assert.equal(spec.name, "Synthetic Patch");
    assert.deepEqual(spec.targets.main.hooks[0].expect, new Uint8Array(Buffer.from("5e002000", "hex")));
    assert.equal(spec.allocations.main_ram.length, 1);
    assert.equal(spec.allocations.main_ram[0].start, 0xff9000);
  });
});

test("rejects bad hook expect length", () => {
  withTempDir(tmp => {
    writeFileSync(join(tmp, "entry.s"), ".h8300sx\n.text\n.global _entry\n_entry:\n\trts\n");
    const specPath = join(tmp, "patch.toml");
    writeFileSync(
      specPath,
      `name = "Bad Expect"
version = "0.1"
note = "Short expect."

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40000
sources = ["entry.s"]

[[target.main.hook]]
address = 0x1000
insn = "jsr"
symbol = "_entry"
expect = "5e00"
`,
      "utf8",
    );
    assert.throws(() => readSpec(specPath), /4 bytes/);
  });
});

test("stackable document populates erased and hook expect", () => {
  withTempDir(tmp => {
    const spec = readSpec(writeFixture(tmp));
    const linked: Record<string, Region[]> = {
      main: [
        {
          address: 0x40000,
          data: new Uint8Array([0x54, 0x70]),
          erased: true,
          expect: new Uint8Array([0xff, 0xff]),
        },
        {
          address: 0x1000,
          data: new Uint8Array([0x5e, 0x04, 0x00, 0x00]),
          erased: false,
          expect: new Uint8Array(Buffer.from("5e002000", "hex")),
        },
      ],
    };
    const doc = patchDocument(spec, linked, {}, { stackable: true });
    const regions = doc.targets.main.regions;
    assert.equal(regions[0].offset, "0x1000");
    assert.equal(regions[0].expect, "5e002000");
    assert.equal(regions[1].offset, "0x40000");
    assert.equal(regions[1].expect, "ffff");
    assert.equal(Object.hasOwn(doc.targets.main, "result_sha256"), false);
  });
});

test("stackable rejects missing hook expect", () => {
  withTempDir(tmp => {
    const spec = readSpec(writeFixture(tmp));
    const linked: Record<string, Region[]> = {
      main: [
        {
          address: 0x40000,
          data: new Uint8Array([0x54, 0x70]),
          erased: true,
          expect: new Uint8Array([0xff, 0xff]),
        },
        {
          address: 0x1000,
          data: new Uint8Array([0x5e, 0x04, 0x00, 0x00]),
          erased: false,
          expect: null,
        },
      ],
    };
    assert.throws(() => patchDocument(spec, linked, {}, { stackable: true }), /needs expect bytes/);
  });
});

test("reads ptrs, slots, and dependency metadata", () => {
  withTempDir(tmp => {
    const root = join(tmp, "my-feature");
    mkdirSync(root);
    writeFileSync(join(root, "entry.s"), ".h8300sx\n.text\n.global _entry\n_entry:\n\trts\n");
    const specPath = join(root, "patch.toml");
    writeFileSync(
      specPath,
      `name = "Feature Patch"
version = "0.1"
note = "Uses key-bus ptr slot."
aliases = ["former-id"]
requires = ["key-bus"]
conflicts = ["other-feature"]

[allocations]
[[allocations.main_slots]]
start = 0x41000
end = 0x41010
note = "sub-slots"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40400
sources = ["entry.s"]
over = "erased"
size = 2

[[target.main.ptr]]
address = 0x40008
symbol = "_entry"
over = "erased"

[[target.main.ptr]]
address = 0x00d248
symbol = "_entry"
over = "stock"
expect = "0000d280"
`,
      "utf8",
    );
    const spec = readSpec(specPath);
    assert.deepEqual(spec.requires, ["key-bus"]);
    assert.deepEqual(spec.conflicts, ["other-feature"]);
    assert.equal(spec.allocations.main_slots.length, 1);
    assert.equal(spec.allocations.main_slots[0].start, 0x41000);
    const ptrs = spec.targets.main.ptrs;
    assert.equal(ptrs.length, 2);
    assert.deepEqual(ptrResolvedExpect(ptrs[0]), new Uint8Array([0xff, 0xff, 0xff, 0xff]));
    assert.deepEqual(ptrResolvedExpect(ptrs[1]), new Uint8Array(Buffer.from("0000d280", "hex")));

    const linked: Record<string, Region[]> = {
      main: [
        {
          address: 0x40400,
          data: new Uint8Array([0x54, 0x70]),
          erased: true,
          expect: new Uint8Array([0xff, 0xff]),
        },
        {
          address: 0x40008,
          data: new Uint8Array([0x00, 0x04, 0x04, 0x00]),
          erased: true,
          expect: new Uint8Array([0xff, 0xff, 0xff, 0xff]),
        },
      ],
    };
    const doc = patchDocument(spec, linked, {}, { stackable: true });
    assert.equal(doc.id, "my-feature");
    assert.deepEqual(doc.aliases, ["former-id"]);
    assert.deepEqual(doc.allocations, {
      main_slots: [{ start: 0x41000, end: 0x41010, note: "sub-slots" }],
      panel_slots: [],
      main_ram: [],
      fram: [],
    });
    assert.deepEqual(doc.requires, ["key-bus"]);
    assert.deepEqual(doc.conflicts, ["other-feature"]);
    assert.equal(doc.targets.main.regions[0].offset, "0x40008");
    assert.equal(doc.targets.main.regions[0].expect, "ffffffff");
  });
});

test("rejects invalid ptr and dependency metadata", () => {
  withTempDir(tmp => {
    const root = join(tmp, "bad-mod");
    mkdirSync(root);
    writeFileSync(join(root, "entry.s"), ".h8300sx\n.text\n.global _entry\n_entry:\n\trts\n");

    const cases: Array<[string, RegExp]> = [
      ['aliases = ["bad-mod"]', /cannot alias itself/],
      ['aliases = ["old", "old"]', /duplicate patch id/],
      ['aliases = ["Old"]', /expected lowercase patch id/],
      ['requires = ["bad-mod"]', /cannot require itself/],
      ['requires = ["key-bus"]\nconflicts = ["key-bus"]', /both requires and conflicts/],
    ];
    for (const [header, pattern] of cases) {
      const specPath = join(root, "patch.toml");
      writeFileSync(
        specPath,
        `name = "Bad"
version = "0.1"
note = "Bad metadata."
${header}

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40400
sources = ["entry.s"]
over = "erased"
size = 2
`,
        "utf8",
      );
      assert.throws(() => readSpec(specPath), pattern);
    }

    const specPath = join(root, "patch.toml");
    writeFileSync(
      specPath,
      `name = "Bad Ptr"
version = "0.1"
note = "Erased ptr with non-ff expect."

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40400
sources = ["entry.s"]
over = "erased"
size = 2

[[target.main.ptr]]
address = 0x40008
symbol = "_entry"
over = "erased"
expect = "00001234"
`,
      "utf8",
    );
    assert.throws(() => readSpec(specPath), /conflicts with non-ff expect/);
  });
});

test("private outputs and overwrite guards", () => {
  withTempDir(tmp => {
    const repo = join(tmp, "repo");
    mkdirSync(join(repo, ".git"), { recursive: true });
    const specDir = join(tmp, "bytes-only");
    mkdirSync(specDir);
    const spec = join(specDir, "patch.toml");
    writeFileSync(
      spec,
      'name = "Bytes Only"\n' +
        'version = "0.1.0"\n' +
        'note = "Single-byte test fixture."\n' +
        "[target.main]\n" +
        'release = "01-10"\n' +
        "[[target.main.bytes]]\n" +
        "address = 0x001e75\n" +
        'hex = "10"\n',
      "utf8",
    );
    assert.throws(
      () => buildPatch(spec, join(repo, "patch.json"), { stackable: true }),
      /inside VCS/,
    );
    assert.throws(
      () => buildPatch(spec, join(repo, "patch.json"), { images: [join(tmp, "not-read.bin")] }),
      /inside VCS/,
    );

    const out = join(tmp, "out.json");
    const original = join(repo, "keep");
    writeFileSync(original, "unchanged", "utf8");
    symlinkSync(original, out);
    assert.throws(() => buildPatch(spec, out, { overwrite: true }), /symlink/);
    unlinkSync(out);

    linkSync(original, out);
    assert.throws(() => buildPatch(spec, out), /overwrite/);
    buildPatch(spec, out, { overwrite: true });
    assert.ok(readFileSync(out, "utf8").includes('"allocations"'));
    assert.equal(readFileSync(original, "utf8"), "unchanged");
  });
});

test("bytes-only target skips linking and emits edit regions", () => {
  withTempDir(tmp => {
    const root = join(tmp, "bytes-only");
    mkdirSync(root);
    const specPath = join(root, "patch.toml");
    writeFileSync(
      specPath,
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
    const spec = readSpec(specPath);
    const linked = linkTarget(
      spec.targets.main,
      spec.root,
      "/nonexistent-binutils",
      null,
      join(root, "work"),
    );
    assert.deepEqual(linked, []);
    const doc = patchDocument(spec, { main: linked }, {});
    assert.deepEqual(doc.targets.main.regions, [{ offset: "0x1000", hex: "10" }]);
  });
});

test("testing metadata and SemVer carryover", () => {
  withTempDir(tmp => {
    const root = join(tmp, "radio-mod");
    mkdirSync(root);
    writeFileSync(join(root, "entry.s"), ".h8300sx\n.text\n_e:\n\trts\n");
    const specPath = join(root, "patch.toml");

    const load = (version: string, testingBlock: string) => {
      writeFileSync(
        specPath,
        `name = "Radio Mod"
version = "${version}"
note = "Test."
${testingBlock}
[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
`,
        "utf8",
      );
      return readSpec(specPath);
    };

    const s1 = load("1.0.0", '[testing]\nstatus = "bench"\ntested_version = "1.0"\nnote = "OK"');
    assert.deepEqual(effectiveTesting(s1), ["bench", "OK"]);
    const doc1 = patchDocument(s1, { main: [] }, {});
    assert.deepEqual(doc1.testing, { status: "bench", tested_version: "1.0", note: "OK" });

    const s2 = load("1.0.2", '[testing]\nstatus = "bench"\ntested_version = "1.0"\nnote = "OK"');
    assert.deepEqual(effectiveTesting(s2), ["bench", "OK"]);

    const s3 = load("1.1.0", '[testing]\nstatus = "bench"\ntested_version = "1.0"\nnote = "OK"');
    assert.deepEqual(effectiveTesting(s3), ["cpu", null]);
    const doc3 = patchDocument(s3, { main: [] }, {});
    assert.deepEqual(doc3.testing, { status: "cpu", tested_version: "1.0" });

    assert.throws(() => load("1.0.0", '[testing]\nstatus = "bench"'), /tested_version/);
  });
});

test("fram_access parsing and validation", () => {
  withTempDir(tmp => {
    const root = join(tmp, "fram-mod");
    mkdirSync(root);
    writeFileSync(join(root, "entry.s"), ".h8300sx\n.text\n_e:\n\trts\n");
    const specPath = join(root, "patch.toml");

    const load = (allocBlock: string) => {
      writeFileSync(
        specPath,
        `name = "FRAM Mod"
version = "1.0.0"
note = "Test."

[allocations]
${allocBlock}

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1000
hex = "10"
`,
        "utf8",
      );
      return readSpec(specPath);
    };

    const spec = load(`[[allocations.fram_access]]
start = 0x016e
end = 0x0171
access = "write"
note = "Sync stock soft_key_assignments"

[[allocations.fram_access]]
start = 0x5600
end = 0x560e
access = "read"
note = "Legacy migration read"
`);
    assert.deepEqual(spec.allocations.fram_access, [
      { start: 0x016e, end: 0x0171, access: "write", note: "Sync stock soft_key_assignments" },
      { start: 0x5600, end: 0x560e, access: "read", note: "Legacy migration read" },
    ]);

    assert.throws(
      () =>
        load(
          '[[allocations.fram_access]]\nstart = 0x16e\nend = 0x171\naccess = "exec"\nnote = "bad"',
        ),
      /access/,
    );
    assert.throws(
      () =>
        load(
          '[[allocations.fram_access]]\nstart = 0x16e\nend = 0x171\naccess = "read"\nnote = ""',
        ),
      /note/,
    );
    assert.throws(
      () =>
        load(
          '[[allocations.fram_access]]\nstart = 0x7ff0\nend = 0x8004\naccess = "read"\nnote = "too high"',
        ),
      /32 KiB FRAM/,
    );
  });
});

test("multi-target emits per-target requires", () => {
  const ecoSpec = readSpec(join(ROOT, "patches", "eco-dim", "patch.toml"));
  const ecoDoc = patchDocument(ecoSpec, { main: [], panel: [] }, {});
  assert.deepEqual(ecoDoc.requires, ["key-bus", "lifecycle-bus", "menu-bus"]);
  assert.deepEqual(ecoDoc.targets.main.requires, ["key-bus", "lifecycle-bus", "menu-bus"]);
  assert.deepEqual(ecoDoc.targets.panel.requires, []);

  const dtmSpec = readSpec(join(ROOT, "patches", "dual-tx-meter", "patch.toml"));
  const dtmDoc = patchDocument(dtmSpec, { main: [], panel: [] }, {});
  assert.deepEqual(dtmDoc.requires, ["menu-bus"]);
  assert.deepEqual(dtmDoc.targets.main.requires, ["menu-bus"]);
  assert.deepEqual(dtmDoc.targets.panel.requires, []);

  withTempDir(tmpNoReq => {
    const noReqDir = join(tmpNoReq, "dual-no-req");
    mkdirSync(noReqDir);
    const noReqPath = join(noReqDir, "patch.toml");
    writeFileSync(
      noReqPath,
      'name = "Dual No Req"\nversion = "0.1.0"\nnote = "standalone"\n' +
        '[target.main]\nrelease = "01-10"\n' +
        '[[target.main.bytes]]\naddress = 0x1000\nhex = "10"\n' +
        '[target.panel]\nrelease = "01-01"\n' +
        '[[target.panel.bytes]]\naddress = 0x1000\nhex = "20"\n',
      "utf8",
    );
    const noReqDoc = patchDocument(readSpec(noReqPath), { main: [], panel: [] }, {});
    assert.equal(Object.hasOwn(noReqDoc, "requires"), false);
    assert.equal(Object.hasOwn(noReqDoc.targets.main, "requires"), false);
    assert.equal(Object.hasOwn(noReqDoc.targets.panel, "requires"), false);
  });

  withTempDir(tmp => {
    const depDefs: readonly (readonly [string, readonly string[]])[] = [
      ["main-bus", ["main"]],
      ["panel-bus", ["panel"]],
      ["dual-bus", ["main", "panel"]],
    ];
    for (const [slug, boards] of depDefs) {
      const d = join(tmp, slug);
      mkdirSync(d);
      const sections: string[] = [];
      if (boards.includes("main")) {
        sections.push(
          '[target.main]\nrelease = "01-10"\n[[target.main.bytes]]\naddress = 0x1000\nhex = "10"\n',
        );
      }
      if (boards.includes("panel")) {
        sections.push(
          '[target.panel]\nrelease = "01-01"\n[[target.panel.bytes]]\naddress = 0x1000\nhex = "20"\n',
        );
      }
      writeFileSync(
        join(d, "patch.toml"),
        `name = "${slug}"\nversion = "0.1.0"\nnote = "dep"\n` + sections.join("\n"),
        "utf8",
      );
    }

    const modDir = join(tmp, "dual-feature");
    mkdirSync(modDir);
    const specPath = join(modDir, "patch.toml");
    writeFileSync(
      specPath,
      `name = "Dual Feature"
version = "0.1.0"
note = "Multi-board consumer."
requires = ["main-bus", "panel-bus", "dual-bus"]

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1004
hex = "aa"

[target.panel]
release = "01-01"
[[target.panel.bytes]]
address = 0x1004
hex = "bb"
`,
      "utf8",
    );
    const doc = patchDocument(readSpec(specPath), { main: [], panel: [] }, {});
    assert.deepEqual(doc.requires, ["main-bus", "panel-bus", "dual-bus"]);
    assert.deepEqual(doc.targets.main.requires, ["main-bus", "dual-bus"]);
    assert.deepEqual(doc.targets.panel.requires, ["panel-bus", "dual-bus"]);

    const singleDir = join(tmp, "single-feature");
    mkdirSync(singleDir);
    const singleSpecPath = join(singleDir, "patch.toml");
    writeFileSync(
      singleSpecPath,
      `name = "Single Feature"
version = "0.1.0"
note = "MAIN-only consumer."
requires = ["main-bus"]

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1004
hex = "aa"
`,
      "utf8",
    );
    const singleDoc = patchDocument(readSpec(singleSpecPath), { main: [] }, {});
    assert.deepEqual(singleDoc.requires, ["main-bus"]);
    assert.equal(Object.hasOwn(singleDoc.targets.main, "requires"), false);

    const badDir = join(tmp, "bad-dual");
    mkdirSync(badDir);
    const badSpecPath = join(badDir, "patch.toml");
    writeFileSync(
      badSpecPath,
      `name = "Bad Dual"
version = "0.1.0"
note = "Missing dep."
requires = ["missing-bus"]

[target.main]
release = "01-10"
[[target.main.bytes]]
address = 0x1004
hex = "aa"

[target.panel]
release = "01-01"
[[target.panel.bytes]]
address = 0x1004
hex = "bb"
`,
      "utf8",
    );
    assert.throws(
      () => patchDocument(readSpec(badSpecPath), { main: [], panel: [] }, {}),
      /cannot resolve target boards/,
    );
  });
});

test("parses and validates menu_items", () => {
  withTempDir(tmp => {
    const specPath = writeFixture(
      tmp,
      `
[[menu_items]]
menu = "19-01"
descriptor = "my_enum_desc"
title = "BAND KEY"
kind = "enum"
default = 1
vfo_refresh = true
summary = "Choose BAND key behavior."
options = [
  { value = 0, label = "PICKER", description = "Stock/mode-select BAND SELECT." },
  { value = 1, label = "UP-DN", description = "One-press band stepping." },
]

[[menu_items]]
menu = "19-96"
descriptor = "my_int_desc"
title = "WAIT DEFER"
kind = "int"
default = 10
min = 0
max = 30
step = 5
unit = "fr"
read_only = true
summary = "WAIT hold-off frames."
`,
    );
    const spec = readSpec(specPath);
    assert.equal(spec.menuItems.length, 2);
    const [first, second] = spec.menuItems;
    assert.deepEqual([first.menu, menuItemSlot(first), menuItemCat(first)], ["19-01", 0, "EX1901"]);
    assert.equal(menuItemPtrAddress(first), 0x51000);
    assert.equal(menuItemKindFlagsByte(first), 0x21);
    assert.equal(menuItemCatDigits(first), 1);
    assert.deepEqual(
      [second.menu, menuItemSlot(second), menuItemCat(second)],
      ["19-96", 95, "EX1996"],
    );
    assert.equal(menuItemPtrAddress(second), 0x5117c);
    assert.equal(menuItemKindFlagsByte(second), 0x12);
    assert.equal(menuItemCatDigits(second), 2);
  });

  for (const [menuLine, pattern] of [
    ['menu = "18-01"', /19-01/],
    ['menu = "19-00"', /19-01/],
    ['menu = "19-97"', /19-01/],
  ] as const) {
    withTempDir(tmp => {
      const specPath = writeFixture(
        tmp,
        `
[[menu_items]]
${menuLine}
descriptor = "d"
title = "BAD"
kind = "bool"
default = 0
summary = "Bad menu."
`,
      );
      assert.throws(() => readSpec(specPath), pattern);
    });
  }

  withTempDir(tmp => {
    const specPath = writeFixture(
      tmp,
      `
[[menu_items]]
menu = "19-02"
descriptor = "d"
title = "BAD INT"
kind = "int"
default = 1
min = 0
max = 2
summary = "Bad int."
options = [{ value = 0, label = "ZERO" }]
`,
    );
    assert.throws(() => readSpec(specPath), /int items cannot declare options/);
  });
});

test("parses and validates stock_menu_items", () => {
  withTempDir(tmp => {
    const specPath = writeFixture(
      tmp,
      `
[[stock_menu_items]]
menu = "14-01"
title = "QUICK DIAL"
kind = "enum"
default = "AUTO"
summary = "Adds mode-aware AUTO step."
options = [
  { value = 6, label = "AUTO", description = "Mode-aware step." },
  { value = 0, label = "1kHz", description = "Fixed 1 kHz step." },
]

[[stock_menu_items]]
menu = "02-02"
title = "KEY BACKLIGHT"
cat = "EX0202 / DA"
kind = "int"
range = "00..15"
summary = "Allows 00 true off."
options = [
  { value = "00", label = "00", description = "True 0% off." },
  { value = "01..15", label = "01-15", description = "Stock levels." },
]

[[stock_menu_items]]
menu = "18-01"
title = "MAIN"
cat = ""
kind = "display"
summary = "Build identity readout."
`,
    );
    const spec = readSpec(specPath);
    assert.equal(spec.stockMenuItems.length, 3);
    const [qdl, bkl, mainVer] = spec.stockMenuItems;
    assert.equal(qdl.cat, "EX1401");
    assert.equal(qdl.default, "AUTO");
    assert.equal(qdl.options.length, 2);
    assert.equal(bkl.cat, "EX0202 / DA");
    assert.equal(bkl.range, "00..15");
    assert.equal(mainVer.cat, null);
    assert.equal(mainVer.kind, "display");
  });

  const badCases: Array<[string, RegExp]> = [
    [
      `[[stock_menu_items]]
menu = "19-01"
title = "BAD"
kind = "bool"
summary = "Wrong array."`,
      /belong in \[\[menu_items\]\]/,
    ],
    [
      `[[stock_menu_items]]
menu = "18-04"
title = "BAD"
kind = "display"
summary = "Out of range stock menu."`,
      /not a valid stock FT-891 menu/,
    ],
    [
      `[[stock_menu_items]]
menu = "14-01"
title = "BAD ENUM"
kind = "enum"
summary = "Too few options."
options = [{ value = 0, label = "ONLY" }]`,
      /at least 2 options/,
    ],
    [
      `[[stock_menu_items]]
menu = "02-02"
title = "BAD INT"
kind = "int"
summary = "Missing range and options."`,
      /require range or options/,
    ],
    [
      `[[stock_menu_items]]
menu = "14-01"
title = "DUP 1"
kind = "display"
summary = "First."

[[stock_menu_items]]
menu = "14-01"
title = "DUP 2"
kind = "display"
summary = "Second."`,
      /duplicate stock_menu_items entry for menu: 14-01/,
    ],
  ];

  for (const [block, pattern] of badCases) {
    withTempDir(tmp => {
      const specPath = writeFixture(tmp, `\n${block}\n`);
      assert.throws(() => readSpec(specPath), pattern);
    });
  }
});

test("DSP target dat-l2 with synthetic image populates expect and sha", () => {
  const stockDat = serializeDspDat(0x11802000, [
    [0x11802000, new Uint8Array(32)],
    [0x11815160, new Uint8Array(32)],
  ]);
  const profile: StockProfile = {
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
  withTempDir(tmp => {
    const root = join(tmp, "dsp-demo");
    mkdirSync(root);
    writeFileSync(
      join(root, "dsp_entry.s"),
      "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
      "utf8",
    );
    const specPath = join(root, "patch.toml");
    writeFileSync(
      specPath,
      `name = "DSP Demo"
version = "0.1.0"
note = "Synthetic DSP target."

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
    const spec = readSpec(specPath, { profile });
    const linked = linkTarget(spec.targets.dsp, spec.root, null, null, root);
    const solo = patchDocument(spec, { dsp: linked }, { dsp: stockDat }, { stackable: false });
    const stackable = patchDocument(spec, { dsp: linked }, { dsp: stockDat }, { stackable: true });
    assert.equal(solo.targets.dsp.format, "dat-l2");
    assert.equal(solo.targets.dsp.regions[0].expect, "00000000");
    assert.equal(Object.hasOwn(solo.targets.dsp, "result_sha256"), true);
    assert.equal(Object.hasOwn(solo.targets.dsp, "result_size"), false);
    assert.equal(Object.hasOwn(stackable.targets.dsp, "result_sha256"), false);
    assert.equal(Object.hasOwn(stackable.targets.dsp, "result_size"), false);
  });
});

test("hook parallel and writable_args are DSP-only and validated", () => {
  withTempDir(tmp => {
    const root = join(tmp, "par-dsp");
    mkdirSync(root);
    writeFileSync(
      join(root, "dsp_entry.s"),
      "dsp_gate:\n  B.S2 B3\n  NOP 5\n  .align 32\n",
      "utf8",
    );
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
address = 0x1180928c
insn = "callp"
symbol = "dsp_gate"
parallel = true

[[target.dsp.hook]]
address = 0x11815170
insn = "b"
symbol = "dsp_gate"
`,
      "utf8",
    );
    const spec = readSpec(specPath);
    const hooks = spec.targets.dsp.hooks;
    assert.equal(hooks[0].parallel, true);
    assert.equal(hooks[1].parallel, null);
    const regions = linkTarget(spec.targets.dsp, spec.root, null, null, root);
    const byAddr = new Map(regions.slice(1).map(r => [r.address, readU32Le(r.data, 0)]));
    assert.equal(byAddr.get(0x1180928c)! & 1, 1);
    assert.equal(byAddr.get(0x11815170)! & 1, 0);

    // Non-boolean parallel rejected
    writeFileSync(
      specPath,
      readFileSync(specPath, "utf8").replace("parallel = true", "parallel = 1"),
      "utf8",
    );
    assert.throws(() => readSpec(specPath), /parallel: expected a boolean/);

    // parallel rejected on non-DSP target in TOML
    const mainRoot = join(tmp, "par-main");
    mkdirSync(mainRoot);
    writeFileSync(
      join(mainRoot, "entry.s"),
      ".h8300sx\n.text\n.global foo\nfoo:\n  rts\n",
      "utf8",
    );
    const mainSpecPath = join(mainRoot, "patch.toml");
    writeFileSync(
      mainSpecPath,
      `name = "Bad Main Parallel"
version = "0.1.0"
note = "Invalid parallel hook on MAIN."

[target.main]
release = "01-10"
[[target.main.place]]
address = 0x5c000
sources = ["entry.s"]
[[target.main.hook]]
address = 0x1000
insn = "jsr"
symbol = "foo"
parallel = true
`,
      "utf8",
    );
    assert.throws(() => readSpec(mainSpecPath), /parallel: only supported on DSP targets/);

    // Programmatic Hook(parallel=true) on non-DSP target fails loudly in linkTarget
    writeFileSync(
      mainSpecPath,
      readFileSync(mainSpecPath, "utf8").replace("parallel = true\n", ""),
      "utf8",
    );
    const mainSpec = readSpec(mainSpecPath);
    const t = mainSpec.targets.main;
    const badTarget: Target = {
      ...t,
      hooks: [
        { address: 0x1000, insn: "jsr", symbol: "foo", expect: null, parallel: true, writableArgs: [] },
      ],
    };
    assert.throws(
      () => linkTarget(badTarget, mainSpec.root, tmp, null, join(tmp, "work")),
      /parallel is only supported on DSP targets/,
    );

    // writable_args validation on DSP and non-DSP targets
    writeFileSync(
      specPath,
      readFileSync(specPath, "utf8").replace(
        "parallel = 1",
        'parallel = true\nwritable_args = ["A4"]',
      ),
      "utf8",
    );
    const specWa = readSpec(specPath);
    assert.deepEqual(specWa.targets.dsp.hooks[0].writableArgs, ["A4"]);

    writeFileSync(
      specPath,
      readFileSync(specPath, "utf8").replace('writable_args = ["A4"]', 'writable_args = ["B3"]'),
      "utf8",
    );
    assert.throws(() => readSpec(specPath), /writable_args: expected one of/);

    writeFileSync(
      specPath,
      readFileSync(specPath, "utf8").replace(
        'writable_args = ["B3"]',
        'writable_args = ["A4", "A4"]',
      ),
      "utf8",
    );
    assert.throws(() => readSpec(specPath), /duplicate register/);

    writeFileSync(
      mainSpecPath,
      readFileSync(mainSpecPath, "utf8") + 'writable_args = ["A4"]\n',
      "utf8",
    );
    assert.throws(() => readSpec(mainSpecPath), /writable_args: only supported on DSP targets/);

    const badWaTarget: Target = {
      ...t,
      hooks: [
        {
          address: 0x1000,
          insn: "jsr",
          symbol: "foo",
          expect: null,
          parallel: null,
          writableArgs: ["A4"],
        },
      ],
    };
    assert.throws(
      () => linkTarget(badWaTarget, mainSpec.root, tmp, null, join(tmp, "work")),
      /writable_args is only supported on DSP targets/,
    );
  });
});

test("buildPatch emits deterministic offline patch JSON for DSP and bytes-only specs", () => {
  withTempDir(tmp => {
    for (const slug of ["dsp-idle", "true-ipo"]) {
      const specPath = join(ROOT, "patches", slug, "patch.toml");
      const outA = join(tmp, `a-${slug}.json`);
      const outB = join(tmp, `b-${slug}.json`);
      buildPatch(specPath, outA);
      buildPatch(specPath, outB);
      const jsonA = readFileSync(outA, "utf8");
      const jsonB = readFileSync(outB, "utf8");
      assert.equal(jsonA, jsonB, `non-deterministic output for ${slug}`);
      const doc = JSON.parse(jsonA) as {
        name: string;
        version: string;
        targets: Record<string, { format?: string; regions?: unknown[]; sections?: unknown[] }>;
      };
      assert.ok(doc.name.length > 0);
      assert.ok(Object.keys(doc.targets).length > 0);
      if (slug === "dsp-idle") {
        assert.equal(doc.targets.dsp.format, "dat-l2");
        assert.ok((doc.targets.dsp.sections?.length ?? 0) > 0);
        assert.ok((doc.targets.dsp.regions?.length ?? 0) > 0);
      } else {
        assert.ok((doc.targets.main.regions?.length ?? 0) > 0);
      }
    }
  });
});
