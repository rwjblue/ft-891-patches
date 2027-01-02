/** Offline unit tests for tools/check-allocations.ts. */

import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { test } from "node:test";
import { hexAddr } from "../tools/c674x/index.ts";
import {
  PATCHES_DIR,
  ROOT,
  loadUpstream,
  validateAllocations,
} from "../tools/check-allocations.ts";
import { discoverPatchSpecPaths, readSpec } from "../tools/patchbuild.ts";

function withTempDir(fn: (dir: string) => void): void {
  const dir = mkdtempSync(join(tmpdir(), "ft891-alloc-test-"));
  try {
    fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function makePatch(
  root: string,
  name: string,
  caveAddr: number,
  caveSize: number | null,
  ramRange: readonly [number, number] | null = null,
  hookAddr: number | null = null,
  options?: {
    requires?: readonly string[];
    conflicts?: readonly string[];
    slotsRange?: readonly [number, number];
    ptrs?: readonly (readonly [number, string])[];
  },
): string {
  const pdir = join(root, name);
  mkdirSync(pdir);
  writeFileSync(join(pdir, "entry.s"), ".h8300sx\n.text\n.global _e\n_e:\n\trts\n");
  const sizeLine = caveSize !== null ? `size = ${caveSize}\n` : "";
  const metaLines: string[] = [];
  if (options?.requires?.length) {
    metaLines.push("requires = [" + options.requires.map(r => `"${r}"`).join(", ") + "]");
  }
  if (options?.conflicts?.length) {
    metaLines.push("conflicts = [" + options.conflicts.map(c => `"${c}"`).join(", ") + "]");
  }
  const metaBlock = metaLines.length ? metaLines.join("\n") + "\n" : "";
  const hookBlock =
    hookAddr !== null
      ? `
[[target.main.hook]]
address = ${hexAddr(hookAddr)}
insn = "jmp"
symbol = "_e"
`
      : "";
  const ptrBlock = (options?.ptrs ?? [])
    .map(
      ([addr, over]) => `
[[target.main.ptr]]
address = ${hexAddr(addr)}
symbol = "_e"
over = "${over}"
`,
    )
    .join("");
  const allocParts: string[] = [];
  if (ramRange) {
    allocParts.push(`
[[allocations.main_ram]]
start = ${hexAddr(ramRange[0])}
end = ${hexAddr(ramRange[1])}
note = "test"
`);
  }
  if (options?.slotsRange) {
    allocParts.push(`
[[allocations.main_slots]]
start = ${hexAddr(options.slotsRange[0])}
end = ${hexAddr(options.slotsRange[1])}
note = "slots"
`);
  }
  const allocBlock = allocParts.length ? "\n[allocations]" + allocParts.join("") : "";
  const spec = join(pdir, "patch.toml");
  writeFileSync(
    spec,
    `name = "${name}"
version = "0.1"
note = "fixture"
${metaBlock}
[target.main]
release = "01-10"

[[target.main.place]]
address = ${hexAddr(caveAddr)}
sources = ["entry.s"]
over = "erased"
${sizeLine}${hookBlock}${ptrBlock}${allocBlock}
`,
    "utf8",
  );
  return spec;
}

test("radio patches leave room for acceptance fixtures", () => {
  const patchPaths = discoverPatchSpecPaths(PATCHES_DIR);
  validateAllocations(patchPaths);

  const acceptanceDir = join(ROOT, "tests", "acceptance");
  const fixturePaths = readdirSync(acceptanceDir, { withFileTypes: true })
    .filter(e => e.isDirectory())
    .map(e => join(acceptanceDir, e.name, "fixture.toml"))
    .filter(p => {
      try {
        readFileSync(p);
        return true;
      } catch {
        return false;
      }
    })
    .sort();

  const excluded = new Set(["badge-probe", "swr-session", "swr-stop", "tx-interrupt"]);
  const nonExclusiveFixtures = fixturePaths.filter(p => !excluded.has(basename(dirname(p))));
  validateAllocations([...patchPaths, ...nonExclusiveFixtures]);

  for (const [probes, owners] of [
    [["swr-session"], new Set(["eco-dim", "cw-decode"])],
    [["swr-stop", "tx-interrupt"], new Set(["cw-decode"])],
  ] as const) {
    const fixtures = probes.map(probe => join(acceptanceDir, probe, "fixture.toml"));
    const otherPatches = patchPaths.filter(p => !owners.has(basename(dirname(p))));
    validateAllocations([...otherPatches, ...nonExclusiveFixtures, ...fixtures]);
  }

  const badgeProbe = join(acceptanceDir, "badge-probe", "fixture.toml");
  const nonBadgeClients = patchPaths.filter(
    p => !readSpec(p).requires.includes("badge-bus") && basename(dirname(p)) !== "band-badge",
  );
  validateAllocations([...nonBadgeClients, badgeProbe]);
});

test("sweep can only import matching provider symbols", () => {
  withTempDir(root => {
    const provider = makePatch(root, "function-pages", 0x49000, 32, [0xff9050, 0xff9054]);
    writeFileSync(
      provider,
      readFileSync(provider, "utf8") + "\n[target.main.symbols]\nfp_active = 0xff9050\n",
    );
    const client = makePatch(root, "swr-sweep", 0x4c000, 32, null, null, {
      requires: ["function-pages"],
    });
    const valid = readFileSync(client, "utf8") + "\n[target.main.symbols]\nfp_active = 0xff9050\n";
    writeFileSync(client, valid);
    validateAllocations([provider, client]);

    for (const bad of [valid.replace("9050", "9051"), valid.replace('"function-pages"', "")]) {
      writeFileSync(client, bad);
      assert.throws(() => validateAllocations([provider, client]), /fp_active/);
    }
  });
});

test("softkey-pages reads only the optional grid count", () => {
  withTempDir(root => {
    const client = makePatch(root, "softkey-pages", 0x46c00, 32);
    const valid = readFileSync(client, "utf8") + "\n[target.main.symbols]\nfp_count = 0xff9052\n";
    writeFileSync(client, valid);
    validateAllocations([client]);

    const grid = makePatch(root, "function-pages", 0x49000, 32, [0xff9050, 0xff9054]);
    writeFileSync(
      grid,
      readFileSync(grid, "utf8") + "\n[target.main.symbols]\nfp_count = 0xff9051\n",
    );
    assert.throws(() => validateAllocations([client, grid]), /fp_count/);

    for (const bad of [valid.replace("9052", "9051"), valid.replace("count", "cursor")]) {
      writeFileSync(client, bad);
      assert.throws(() => validateAllocations([client]), /fp_/);
    }
  });
});

test("menu-favorites modekeys inputs require exact upstream storage", () => {
  withTempDir(root => {
    const spec = makePatch(root, "menu-favorites", 0x40600, 32);
    const base = readFileSync(spec, "utf8") + "\n[target.main.symbols]\n";
    const valid = base + "modekeys_magic = 0xff8f0a\n";
    writeFileSync(spec, valid);
    validateAllocations([spec]);

    const upstream = loadUpstream();
    const rows = upstream.main_ram ?? [];
    const magic = rows.find(row => row.start === 0xff8f0a)!;
    const others = rows.filter(row => row !== magic);
    for (const replacement of [
      [],
      [{ ...magic, patch: "other" }],
      [{ ...magic, end: 0xff8f0b }],
    ]) {
      assert.throws(
        () => validateAllocations([spec], { ...upstream, main_ram: [...others, ...replacement] }),
        /modekeys_magic/,
      );
    }
    for (const bad of [valid.replace("8f0a", "8f0c"), valid.replace("magic", "scratch")]) {
      writeFileSync(spec, bad);
      assert.throws(() => validateAllocations([spec]), /modekeys_/);
    }
    const other = makePatch(root, "other", 0x40700, 32);
    writeFileSync(other, valid);
    assert.throws(() => validateAllocations([other]), /scratch symbol modekeys_magic/);
  });
});

test("bus registry validates lifecycle and workspace clients", () => {
  const providers = ["lifecycle-bus", "scratch-bus"].map(name =>
    join(PATCHES_DIR, name, "patch.toml"),
  );
  const lifecycle = "[lifecycle]\nabi = 1\nslot = 1\n";
  const workspace = "[workspace]\nabi = 1\nowner_id = 1\nsize = 44\n";
  withTempDir(root => {
    const a = makePatch(root, "first", 0x49000, 32, null, null, {
      requires: ["lifecycle-bus", "scratch-bus"],
      ptrs: [[0x48204, "erased"]],
    });
    const base = readFileSync(a, "utf8");
    const valid = base + lifecycle + workspace;
    writeFileSync(a, valid);
    validateAllocations([...providers, a]);

    for (const [bad, pattern] of [
      [base, /missing lifecycle/],
      [base + lifecycle, /missing workspace/],
      [valid.replace(', "scratch-bus"', ""), /both providers/],
      [valid.replace("slot = 1", "slot = 0"), /slot 0/],
      [valid.replace("slot = 1", "slot = 8"), /lifecycle ABI/],
      [valid.replace("slot = 1", "slot = 2"), /matching callback/],
      [valid.replace("abi = 1", "abi = 2"), /lifecycle ABI/],
      [base + lifecycle + workspace.replace("abi = 1", "abi = 2"), /workspace ABI/],
      [valid.replace("size = 44", "size = 97"), /workspace ABI/],
      [valid.replace("size = 44", "size = 0"), /workspace ABI/],
      [valid.replace("owner_id = 1", "owner_id = 255"), /workspace ABI/],
      [valid.replace("size = 44", "size = true"), /integer/],
      [valid + "[[allocations.main_ram]]\nstart=0xff909c\nend=0xff909e\n", /overlap/],
    ] as const) {
      writeFileSync(a, bad);
      assert.throws(() => validateAllocations([...providers, a]), pattern);
    }

    writeFileSync(a, valid);
    const b = makePatch(root, "second", 0x49100, 32, null, null, {
      requires: ["lifecycle-bus", "scratch-bus"],
      ptrs: [[0x48208, "erased"]],
    });
    const second = readFileSync(b, "utf8") + lifecycle.replace("slot = 1", "slot = 2") + workspace;
    writeFileSync(b, second.replace("slot = 2", "slot = 1").replace("0x48208", "0x48204"));
    assert.throws(() => validateAllocations([...providers, a, b]), /slot 1 already/);
    writeFileSync(b, second);
    assert.throws(() => validateAllocations([...providers, a, b]), /owner ID already/);
    writeFileSync(b, second.replace("owner_id = 1", "owner_id = 2"));
    validateAllocations([...providers, a, b]);
  });
});

test("upstream snapshot is internally consistent", () => {
  const counts = validateAllocations([]);
  assert.ok(counts.main_cave > 10);
  assert.ok(counts.main_ram > 10);
});

test("rejects flash cave and RAM overlaps with upstream", () => {
  withTempDir(tmp => {
    const spec = makePatch(tmp, "clash", 0x2f600, 32);
    assert.throws(() => validateAllocations([spec], loadUpstream()), /main_cave: overlap/);
  });
  withTempDir(tmp => {
    const spec = makePatch(tmp, "ramclash", 0x40000, 32, [0xff8f08, 0xff8f0a]);
    assert.throws(() => validateAllocations([spec], loadUpstream()), /main_ram: overlap/);
  });
});

test("upstream ROM hooks guard both boards and partial edits", () => {
  withTempDir(tmp => {
    const spec = makePatch(tmp, "demo", 0x40000, 2, null, 0xce88);
    assert.throws(() => validateAllocations([spec]), /main_hooks: overlap.*bandupdown/);
    for (const [board, release, addr] of [
      ["main", "01-10", 0x192dc],
      ["panel", "01-01", 0x5a75],
    ] as const) {
      writeFileSync(
        spec,
        `name = "demo"
version = "1"
note = "test"
[target.${board}]
release = "${release}"
[[target.${board}.bytes]]
address = ${addr}
hex = "01"
`,
      );
      assert.throws(() => validateAllocations([spec]), new RegExp(`${board}_hooks: overlap`));
    }
  });
});

test("experimental arenas and scratch symbols", () => {
  withTempDir(tmp => {
    const spec = makePatch(tmp, "demo", 0x40000, 2);
    const base = readFileSync(spec, "utf8");
    for (const [bucket, lo, hi] of [
      ["fram", 0x5800, 0x7000],
      ["main_ram", 0xff8f40, 0xffb000],
    ] as const) {
      for (const start of [lo - 1, hi - 1]) {
        writeFileSync(
          spec,
          base + `\n[[allocations.${bucket}]]\nstart = ${start}\nend = ${start + 2}\n`,
        );
        assert.throws(
          () => validateAllocations([spec], { ...loadUpstream(), main_ram: [] }),
          /outside arena/,
        );
      }
    }
    for (const addr of [0xff8f00, 0xff9002, 0xffbfdf]) {
      writeFileSync(
        spec,
        base +
          `\n[target.main.symbols]\nscratch = ${addr}\n` +
          "[[allocations.main_ram]]\nstart = 0xff9000\nend = 0xff9002\n",
      );
      assert.throws(() => validateAllocations([spec]), /scratch symbol/);
    }
  });
});

test("accepts disjoint high cave and RAM and rejects unsized caves or colliding hooks", () => {
  withTempDir(tmp => {
    const a = makePatch(tmp, "mod_a", 0x40000, 64, [0xff9000, 0xff9004]);
    const b = makePatch(tmp, "mod_b", 0x40040, 64, [0xff9004, 0xff9008]);
    const counts = validateAllocations([a, b], loadUpstream());
    assert.ok(counts.main_cave >= 18);
  });
  withTempDir(tmp => {
    const spec = makePatch(tmp, "unsized", 0x2f5fe, null);
    assert.throws(() => validateAllocations([spec], loadUpstream()), /must set an explicit size/);
  });
  withTempDir(tmp => {
    const a = makePatch(tmp, "mod_a", 0x40000, 64, null, 0x00cf8c);
    const b = makePatch(tmp, "mod_b", 0x40040, 64, null, 0x00cf8e);
    assert.throws(() => validateAllocations([a, b], loadUpstream()), /main_hooks: overlap/);
  });
});

test("erased ptr slot rules, alignment, requires, and conflicts", () => {
  withTempDir(tmp => {
    const bus = makePatch(tmp, "key-bus", 0x40280, 128, null, 0x00cf28, {
      slotsRange: [0x40000, 0x40280],
    });
    const fav = makePatch(tmp, "menu-favorites", 0x40400, 128, null, null, {
      requires: ["key-bus"],
      ptrs: [
        [0x40008, "erased"],
        [0x4000c, "erased"],
      ],
    });
    const idle = makePatch(tmp, "shift-multi", 0x40500, 128, null, null, {
      requires: ["key-bus"],
      ptrs: [
        [0x40000, "erased"],
        [0x40080, "erased"],
      ],
    });
    validateAllocations([bus, fav, idle], loadUpstream());
  });

  withTempDir(tmp => {
    const bus = makePatch(tmp, "key-bus", 0x40280, 128, null, null, {
      slotsRange: [0x40000, 0x40280],
    });
    const client = makePatch(tmp, "client", 0x40400, 64, null, null, {
      requires: ["key-bus"],
      ptrs: [[0x40002, "erased"]],
    });
    assert.throws(() => validateAllocations([bus, client]), /not aligned to a 4-byte slot/);
  });

  withTempDir(tmp => {
    const bus = makePatch(tmp, "key-bus", 0x40280, 128, null, null, {
      slotsRange: [0x40000, 0x40280],
    });
    const rogue = makePatch(tmp, "rogue-mod", 0x40400, 64, null, null, {
      ptrs: [[0x40008, "erased"]],
    });
    assert.throws(() => validateAllocations([bus, rogue], loadUpstream()), /not listed in requires/);
  });

  withTempDir(tmp => {
    const bus = makePatch(tmp, "key-bus", 0x40280, 128, null, null, {
      slotsRange: [0x40000, 0x40280],
    });
    const a = makePatch(tmp, "mod-a", 0x40400, 64, null, null, {
      requires: ["key-bus"],
      ptrs: [[0x40008, "erased"]],
    });
    const b = makePatch(tmp, "mod-b", 0x40500, 64, null, null, {
      requires: ["key-bus"],
      ptrs: [[0x40008, "erased"]],
    });
    assert.throws(() => validateAllocations([bus, a, b], loadUpstream()), /main_ptrs: overlap/);
  });

  withTempDir(tmp => {
    const bus = makePatch(tmp, "key-bus", 0x40280, 128, null, null, {
      slotsRange: [0x40000, 0x40280],
    });
    const bad = makePatch(tmp, "bad-cave", 0x40100, 64, null, null, {
      requires: ["key-bus"],
    });
    assert.throws(() => validateAllocations([bus, bad], loadUpstream()), /main_cave: overlap/);
  });

  withTempDir(tmp => {
    const a = makePatch(tmp, "alt-a", 0x40000, 64, null, 0x00cf8c, { conflicts: ["alt-b"] });
    const b = makePatch(tmp, "alt-b", 0x40000, 64, null, 0x00cf8c, { conflicts: ["alt-a"] });
    validateAllocations([a, b], loadUpstream());
  });

  withTempDir(tmp => {
    const a = makePatch(tmp, "alt-a", 0x40000, 64, null, null, { conflicts: ["alt-b"] });
    const b = makePatch(tmp, "alt-b", 0x40100, 64);
    assert.throws(() => validateAllocations([a, b], loadUpstream()), /does not declare conflict/);
  });

  withTempDir(tmp => {
    const bus = makePatch(tmp, "key-bus", 0x40280, 128, null, null, {
      slotsRange: [0x40000, 0x40280],
    });
    const a = makePatch(tmp, "mod-a", 0x40400, 64, null, null, {
      requires: ["key-bus"],
      ptrs: [[0x40008, "erased"]],
    });
    const b = makePatch(tmp, "mod-b", 0x40500, 64, null, null, {
      ptrs: [[0x40008, "stock"]],
    });
    assert.throws(() => validateAllocations([bus, a, b], loadUpstream()), /main_hooks: overlap/);
  });

  withTempDir(tmp => {
    const a = makePatch(tmp, "mod-a", 0x40400, 64, null, null, { ptrs: [[0x40300, "erased"]] });
    const b = makePatch(tmp, "mod-b", 0x40500, 64, null, null, { ptrs: [[0x40300, "stock"]] });
    assert.throws(() => validateAllocations([a, b], loadUpstream()), /main_ptrs: overlap/);
  });

  withTempDir(tmp => {
    const a = makePatch(tmp, "alt-a", 0x40280, 64, null, null, {
      slotsRange: [0x40000, 0x40010],
      conflicts: ["alt-b"],
    });
    const b = makePatch(tmp, "alt-b", 0x40400, 64, null, null, {
      ptrs: [[0x4000e, "erased"]],
      conflicts: ["alt-a"],
    });
    validateAllocations([a, b], loadUpstream());
  });
});

test("upstream hook overlap requires declared conflict and unknown requires/cycles fail", () => {
  withTempDir(tmp => {
    const ok = makePatch(tmp, "hybrid-ok", 0x40000, 32, null, 0x15ee, { conflicts: ["modekeys"] });
    validateAllocations([ok], loadUpstream());
    const badHook = makePatch(tmp, "hybrid-no-conflict", 0x40100, 32, null, 0x15ee);
    assert.throws(
      () => validateAllocations([badHook], loadUpstream()),
      /main_hooks: overlap.*modekeys/,
    );
    const badCave = makePatch(tmp, "hybrid-cave-clash", 0x2f600, 32, null, null, {
      conflicts: ["modekeys"],
    });
    assert.throws(() => validateAllocations([badCave], loadUpstream()), /main_cave: overlap/);
  });

  withTempDir(tmp => {
    const orphan = makePatch(tmp, "orphan-mod", 0x40000, 64, null, null, {
      requires: ["missing-bus"],
    });
    assert.throws(() => validateAllocations([orphan], loadUpstream()), /requires unknown patch/);
  });

  withTempDir(tmp => {
    const a = makePatch(tmp, "cyc-a", 0x40000, 64, null, null, { requires: ["cyc-b"] });
    const b = makePatch(tmp, "cyc-b", 0x40100, 64, null, null, { requires: ["cyc-a"] });
    assert.throws(() => validateAllocations([a, b], loadUpstream()), /dependency cycle/);
  });
});

test("fram_access validation", () => {
  const makeFramPatch = (root: string, name: string, framBlock: string): string => {
    const pdir = join(root, name);
    mkdirSync(pdir);
    writeFileSync(join(pdir, "entry.s"), ".h8300sx\n.text\n.global _e\n_e:\n\trts\n");
    const spec = join(pdir, "patch.toml");
    writeFileSync(
      spec,
      `name = "${name}"
version = "0.1"
note = "fixture"

[allocations]
${framBlock}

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
    return spec;
  };

  withTempDir(tmp => {
    const ok = makeFramPatch(
      tmp,
      "fram-ok",
      `[[allocations.fram]]
start = 0x5810
end = 0x5820
note = "owned"

[[allocations.fram_access]]
start = 0x016e
end = 0x0171
access = "write"
note = "stock sync"

[[allocations.fram_access]]
start = 0x5600
end = 0x560e
access = "read"
note = "legacy read"
`,
    );
    validateAllocations([ok], loadUpstream());
  });

  withTempDir(tmp => {
    const bad = makeFramPatch(
      tmp,
      "fram-exp-write",
      `[[allocations.fram_access]]
start = 0x5900
end = 0x5910
access = "write"
note = "wrong bucket"
`,
    );
    assert.throws(() => validateAllocations([bad], loadUpstream()), /experimental_fram/);
  });

  withTempDir(tmp => {
    const bad = makeFramPatch(
      tmp,
      "fram-upstream-write",
      `[[allocations.fram_access]]
start = 0x5600
end = 0x5602
access = "rw"
note = "clobbers upstream"
`,
    );
    assert.throws(() => validateAllocations([bad], loadUpstream()), /collides with allocated fram/);
  });

  withTempDir(tmp => {
    const bad = makeFramPatch(
      tmp,
      "fram-own-overlap",
      `[[allocations.fram]]
start = 0x5810
end = 0x5820
note = "owned"

[[allocations.fram_access]]
start = 0x5818
end = 0x5820
access = "read"
note = "redundant"
`,
    );
    assert.throws(() => validateAllocations([bad], loadUpstream()), /overlaps own allocations\.fram/);
  });
});

test("menu_items require parity and unique numbers", () => {
  const makeProvider = (root: string): string => {
    const pdir = join(root, "menu-bus");
    mkdirSync(pdir);
    writeFileSync(join(pdir, "entry.s"), ".h8300sx\n.text\n.global _e\n_e:\n\trts\n");
    const spec = join(pdir, "patch.toml");
    writeFileSync(
      spec,
      `name = "menu-bus"
version = "0.1.0"
bus_abi = 1
note = "provider"

[[allocations.main_slots]]
start = 0x51000
end = 0x51180
note = "slots"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x51184
sources = ["entry.s"]
over = "erased"
size = 2
`,
      "utf8",
    );
    return spec;
  };

  const makeConsumer = (root: string, slug: string, cave: number, extraToml: string): string => {
    const pdir = join(root, slug);
    mkdirSync(pdir);
    writeFileSync(join(pdir, "entry.s"), ".h8300sx\n.text\n.global _e\n_e:\n\trts\n");
    const spec = join(pdir, "patch.toml");
    writeFileSync(
      spec,
      `name = "${slug}"
version = "0.1.0"
note = "consumer"
requires = ["menu-bus"]
${extraToml}
[target.main]
release = "01-10"

[[target.main.place]]
address = ${hexAddr(cave)}
sources = ["entry.s"]
over = "erased"
size = 2
`,
      "utf8",
    );
    return spec;
  };

  withTempDir(root => {
    const bus = makeProvider(root);
    const c = makeConsumer(
      root,
      "mod-a",
      0x52000,
      `
[[menu_items]]
menu = "19-01"
descriptor = "_e"
title = "MOD A"
kind = "bool"
default = 0
summary = "Toggle mod A."

[[target.main.ptr]]
address = 0x51000
symbol = "_e"
over = "erased"
`,
    );
    validateAllocations([bus, c], loadUpstream());
  });

  withTempDir(root => {
    const bus = makeProvider(root);
    const c = makeConsumer(
      root,
      "mod-a",
      0x52000,
      `
[[target.main.ptr]]
address = 0x51000
symbol = "_e"
over = "erased"
`,
    );
    assert.throws(
      () => validateAllocations([bus, c], loadUpstream()),
      /requires matching \[\[menu_items\]\]/,
    );
  });

  withTempDir(root => {
    const bus = makeProvider(root);
    const c = makeConsumer(
      root,
      "mod-a",
      0x52000,
      `
[[menu_items]]
menu = "19-02"
descriptor = "_e"
title = "MOD A"
kind = "bool"
default = 0
summary = "Wrong slot."

[[target.main.ptr]]
address = 0x51000
symbol = "_e"
over = "erased"
`,
    );
    assert.throws(() => validateAllocations([bus, c], loadUpstream()), /must match erased/);
  });

  withTempDir(root => {
    const bus = makeProvider(root);
    const body = `
[[menu_items]]
menu = "19-01"
descriptor = "_e"
title = "DUP"
kind = "bool"
default = 0
summary = "Duplicate."

[[target.main.ptr]]
address = 0x51000
symbol = "_e"
over = "erased"
`;
    const a = makeConsumer(root, "mod-a", 0x52000, body);
    const b = makeConsumer(root, "mod-b", 0x52100, body);
    assert.throws(
      () => validateAllocations([bus, a, b], loadUpstream()),
      /duplicate Menu Bus item number: 19-01/,
    );
  });
});

test("stock_menu_items reject conflicting stock menu edits unless conflicts declared", () => {
  const makeStockMod = (
    root: string,
    slug: string,
    cave: number,
    conflictsLine = "",
  ): string => {
    const pdir = join(root, slug);
    mkdirSync(pdir);
    writeFileSync(join(pdir, "entry.s"), ".h8300sx\n.text\n.global _e\n_e:\n\trts\n");
    const spec = join(pdir, "patch.toml");
    writeFileSync(
      spec,
      `name = "${slug}"
version = "0.1.0"
note = "stock menu test"
${conflictsLine}

[[stock_menu_items]]
menu = "14-01"
title = "QUICK DIAL"
kind = "display"
summary = "Modifies 14-01."

[target.main]
release = "01-10"

[[target.main.place]]
address = ${hexAddr(cave)}
sources = ["entry.s"]
over = "erased"
size = 2
`,
      "utf8",
    );
    return spec;
  };

  withTempDir(root => {
    const a = makeStockMod(root, "mod-a", 0x52000);
    const b = makeStockMod(root, "mod-b", 0x52100);
    assert.throws(
      () => validateAllocations([a, b], loadUpstream()),
      /stock_menu_items: menu 14-01 is modified by both/,
    );
  });

  withTempDir(root => {
    const a = makeStockMod(root, "mod-a", 0x52000, 'conflicts = ["mod-b"]');
    const b = makeStockMod(root, "mod-b", 0x52100, 'conflicts = ["mod-a"]');
    validateAllocations([a, b], loadUpstream());
  });
});

test("DSP L2 cave, RAM, scope hook collision, and 2-sector budget checks", () => {
  const makeDsp = (
    root: string,
    name: string,
    caveAddr: number,
    caveSize: number,
    options?: { hookAddr?: number; ram?: readonly [number, number] },
  ): string => {
    const pdir = join(root, name);
    mkdirSync(pdir);
    writeFileSync(
      join(pdir, "dsp_entry.s"),
      "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
      "utf8",
    );
    const ramBlock = options?.ram
      ? `\n[allocations]\n[[allocations.dsp_l2_ram]]\nstart = ${hexAddr(options.ram[0])}\nend = ${hexAddr(options.ram[1])}\nnote = "scratch"\n`
      : "";
    const spec = join(pdir, "patch.toml");
    writeFileSync(
      spec,
      `name = "${name}"
version = "0.1.0"
note = "dsp fixture"
${ramBlock}
[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = ${hexAddr(caveAddr)}
sources = ["dsp_entry.s"]
over = "erased"
size = ${caveSize}

[[target.dsp.hook]]
address = ${hexAddr(options?.hookAddr ?? 0x11815170)}
insn = "b"
symbol = "dsp_entry"
`,
      "utf8",
    );
    return spec;
  };

  withTempDir(root => {
    const ok = makeDsp(root, "dsp-ok", 0x11836000, 32, { ram: [0x11838000, 0x11838020] });
    const counts = validateAllocations([ok], loadUpstream());
    assert.ok(counts.dsp_l2_cave >= 3);
    assert.ok(counts.dsp_l2_ram >= 2);

    const clashHook = makeDsp(root, "dsp-hook-clash", 0x11836100, 32, { hookAddr: 0x1180eb24 });
    assert.throws(() => validateAllocations([clashHook], loadUpstream()), /dsp_hooks: overlap.*scope/);

    const clashEqHook = makeDsp(root, "dsp-eq-hook-clash", 0x11836140, 32, { hookAddr: 0x11804580 });
    assert.throws(() => validateAllocations([clashEqHook], loadUpstream()), /dsp_hooks: overlap.*eq/);

    const clashCave = makeDsp(root, "dsp-cave-clash", 0x1183f000, 32);
    assert.throws(() => validateAllocations([clashCave], loadUpstream()), /dsp_l2_cave.*outside arena/);

    const clashEqCave = makeDsp(root, "dsp-eq-cave-clash", 0x1183d000, 32);
    assert.throws(() => validateAllocations([clashEqCave], loadUpstream()), /dsp_l2_cave.*outside arena/);

    const clashRam = makeDsp(root, "dsp-ram-clash", 0x11836200, 32, {
      ram: [0x1183a000, 0x1183a040],
    });
    assert.throws(() => validateAllocations([clashRam], loadUpstream()), /dsp_l2_ram: overlap/);

    const bigA = makeDsp(root, "dsp-big-a", 0x11836000, 1600, { hookAddr: 0x11815170 });
    const bigB = makeDsp(root, "dsp-big-b", 0x11836800, 1600, { hookAddr: 0x11815180 });
    validateAllocations([bigA], loadUpstream());
    assert.throws(
      () => validateAllocations([bigA, bigB], loadUpstream()),
      /dsp_dat_budget.*2-sector NOR/,
    );

    writeFileSync(
      bigA,
      readFileSync(bigA, "utf8").replace(
        'note = "dsp fixture"',
        'note = "dsp fixture"\nconflicts = ["dsp-big-b"]',
      ),
    );
    writeFileSync(
      bigB,
      readFileSync(bigB, "utf8").replace(
        'note = "dsp fixture"',
        'note = "dsp fixture"\nconflicts = ["dsp-big-a"]',
      ),
    );
    validateAllocations([bigA, bigB], loadUpstream());

    const soloOk = makeDsp(root, "dsp-solo-ok", 0x11836000, 3204, { hookAddr: 0x11815190 });
    writeFileSync(
      soloOk,
      readFileSync(soloOk, "utf8").replace(
        'note = "dsp fixture"',
        'note = "dsp fixture"\nconflicts = ["scope"]',
      ),
    );
    validateAllocations([soloOk], loadUpstream());

    const soloTooBig = makeDsp(root, "dsp-solo-big", 0x11836000, 6812, { hookAddr: 0x118151a0 });
    writeFileSync(
      soloTooBig,
      readFileSync(soloTooBig, "utf8").replace(
        'note = "dsp fixture"',
        'note = "dsp fixture"\nconflicts = ["scope"]',
      ),
    );
    assert.throws(
      () => validateAllocations([soloTooBig], loadUpstream()),
      /dsp_dat_budget.*stock DSP image/,
    );
  });
});

test("DSP L2 ft891_eq reclaim arena [0x1183C400, 0x1183F000) requires conflicts = [\"eq\"] and protects ft891_scope", () => {
  const makeDspReclaim = (
    root: string,
    name: string,
    options: {
      caveAddr: number;
      caveSize: number;
      ram?: readonly [number, number];
      conflicts?: readonly string[];
      hookAddr?: number;
      extraSymbols?: Readonly<Record<string, number>>;
      declareCaveAlloc?: boolean;
    },
  ): string => {
    const pdir = join(root, name);
    mkdirSync(pdir);
    writeFileSync(
      join(pdir, "dsp_entry.s"),
      "dsp_entry:\n  B.S1 dsp_entry\n  NOP 5\n  .align 32\n",
      "utf8",
    );
    const conflictsLine = options.conflicts?.length
      ? `conflicts = [${options.conflicts.map(c => `"${c}"`).join(", ")}]\n`
      : "";
    const allocParts: string[] = [];
    if (options.declareCaveAlloc) {
      allocParts.push(
        `[[allocations.dsp_l2_cave]]\nstart = ${hexAddr(options.caveAddr)}\nend = ${hexAddr(options.caveAddr + options.caveSize)}\nnote = "reclaimed cave"\n`,
      );
    }
    if (options.ram) {
      allocParts.push(
        `[[allocations.dsp_l2_ram]]\nstart = ${hexAddr(options.ram[0])}\nend = ${hexAddr(options.ram[1])}\nnote = "reclaimed ram"\n`,
      );
    }
    const allocBlock = allocParts.length ? `\n[allocations]\n${allocParts.join("\n")}` : "";
    const symLines = Object.entries(options.extraSymbols ?? {})
      .map(([k, v]) => `${k} = ${hexAddr(v)}`)
      .join("\n");
    const symBlock = symLines ? `\n[target.dsp.symbols]\n${symLines}\n` : "";
    const spec = join(pdir, "patch.toml");
    writeFileSync(
      spec,
      `name = "${name}"
version = "0.1.0"
note = "dsp eq-reclaim fixture"
${conflictsLine}${allocBlock}
[target.dsp]
release = "02-05"
hardware_codec = "CS4270"
compatible_dsp_versions = ["02-05"]
incompatible_dsp_versions = ["02-06", "02-08"]

[[target.dsp.place]]
address = ${hexAddr(options.caveAddr)}
sources = ["dsp_entry.s"]
over = "erased"
size = ${options.caveSize}

[[target.dsp.hook]]
address = ${hexAddr(options.hookAddr ?? 0x11815170)}
insn = "b"
symbol = "dsp_entry"
${symBlock}`,
      "utf8",
    );
    return spec;
  };

  withTempDir(root => {
    // 1. Declaring conflicts = ["eq"] unlocks cave + RAM across [0x1183C400, 0x1183F000).
    const okCaveAndRam = makeDspReclaim(root, "eq-reclaim-ok", {
      caveAddr: 0x1183c400,
      caveSize: 256,
      ram: [0x1183e780, 0x1183f000],
      conflicts: ["eq"],
      declareCaveAlloc: true,
      extraSymbols: { scratch_buf: 0x1183e780 },
    });
    validateAllocations([okCaveAndRam], loadUpstream());

    // 2. Two disjoint conflicts = ["eq"] patches coexist cleanly inside [0x1183C400, 0x1183F000).
    const okPeer = makeDspReclaim(root, "eq-reclaim-peer", {
      caveAddr: 0x1183c500,
      caveSize: 128,
      ram: [0x1183d000, 0x1183d100],
      conflicts: ["eq"],
      hookAddr: 0x11815180,
    });
    validateAllocations([okCaveAndRam, okPeer], loadUpstream());

    // 3. Two overlapping conflicts = ["eq"] patches still collide with each other.
    const overlapPeer = makeDspReclaim(root, "eq-reclaim-overlap", {
      caveAddr: 0x1183c480,
      caveSize: 64,
      conflicts: ["eq"],
      hookAddr: 0x11815190,
    });
    assert.throws(
      () => validateAllocations([okCaveAndRam, overlapPeer], loadUpstream()),
      /dsp_l2_cave: overlap/,
    );

    // 4. Cave-vs-RAM overlap inside [0x1183C400, 0x1183F000) is still rejected by unified dsp_l2 check.
    const selfOverlap = makeDspReclaim(root, "eq-reclaim-self-overlap", {
      caveAddr: 0x1183c400,
      caveSize: 256,
      ram: [0x1183c480, 0x1183c500],
      conflicts: ["eq"],
    });
    assert.throws(() => validateAllocations([selfOverlap], loadUpstream()), /dsp_l2: overlap/);

    // 5. Missing conflicts = ["eq"] fails for both eq-occupied rows and alignment gaps in [0x1183C400, 0x1183F000).
    const missingConflictRow = makeDspReclaim(root, "eq-missing-conflict-row", {
      caveAddr: 0x1183c400,
      caveSize: 64,
    });
    assert.throws(
      () => validateAllocations([missingConflictRow], loadUpstream()),
      /dsp_l2_cave.*outside arena/,
    );
    const missingConflictGap = makeDspReclaim(root, "eq-missing-conflict-gap", {
      caveAddr: 0x1183df80,
      caveSize: 32,
    });
    assert.throws(
      () => validateAllocations([missingConflictGap], loadUpstream()),
      /dsp_l2_cave.*outside arena/,
    );
    const missingConflictRam = makeDspReclaim(root, "eq-missing-conflict-ram", {
      caveAddr: 0x11836000,
      caveSize: 32,
      ram: [0x1183e780, 0x1183e7c0],
    });
    assert.throws(
      () => validateAllocations([missingConflictRam], loadUpstream()),
      /dsp_l2_ram: overlap/,
    );
    const missingConflictRamGap = makeDspReclaim(root, "eq-missing-conflict-ram-gap", {
      caveAddr: 0x11836000,
      caveSize: 32,
      ram: [0x1183df80, 0x1183dfa0],
    });
    assert.throws(
      () => validateAllocations([missingConflictRamGap], loadUpstream()),
      /dsp_l2_ram.*outside arena/,
    );

    // 6. ft891_scope RAM (0x1183A000..0x1183C400) and cave (0x1183F000..0x11840000) remain 100% protected even with conflicts = ["eq"].
    const scopeRamClash = makeDspReclaim(root, "eq-scope-ram-clash", {
      caveAddr: 0x1183c400,
      caveSize: 32,
      ram: [0x1183c3c0, 0x1183c400],
      conflicts: ["eq"],
    });
    assert.throws(() => validateAllocations([scopeRamClash], loadUpstream()), /dsp_l2_ram: overlap/);

    const scopeCaveClash = makeDspReclaim(root, "eq-scope-cave-clash", {
      caveAddr: 0x1183f000,
      caveSize: 32,
      conflicts: ["eq"],
    });
    assert.throws(
      () => validateAllocations([scopeCaveClash], loadUpstream()),
      /dsp_l2_cave.*outside arena/,
    );

    const straddleHigh = makeDspReclaim(root, "eq-straddle-high", {
      caveAddr: 0x1183efe0,
      caveSize: 64,
      conflicts: ["eq"],
    });
    assert.throws(
      () => validateAllocations([straddleHigh], loadUpstream()),
      /dsp_l2_cave.*outside arena/,
    );

    // 7. Undeclared DSP scratch symbols in [0x1183C400, 0x1183F000) are rejected.
    const undeclaredSym = makeDspReclaim(root, "eq-undeclared-sym", {
      caveAddr: 0x1183c400,
      caveSize: 32,
      conflicts: ["eq"],
      extraSymbols: { rogue_scratch: 0x1183e000 },
    });
    assert.throws(
      () => validateAllocations([undeclaredSym], loadUpstream()),
      /DSP scratch symbol rogue_scratch/,
    );
  });
});

test("optional function-pages action without requires", () => {
  withTempDir(root => {
    const fp = makePatch(root, "function-pages", 0x49020, 32, null, null, {
      slotsRange: [0x49e80, 0x49e98],
    });
    writeFileSync(
      fp,
      readFileSync(fp, "utf8") +
        `
[[allocations.main_slots]]
start = 0x49e00
end = 0x49e68
note = "descriptors"
`,
    );

    const opt = makePatch(root, "opt-tool", 0x43180, 32, null, null, {
      ptrs: [[0x49e80, "erased"]],
    });
    writeFileSync(
      opt,
      readFileSync(opt, "utf8") +
        `
[[actions]]
type = "tool"
id = "OPT"
label = "OPT"
assignable = true
code = 0xaf
callback = "_e"
`,
    );
    validateAllocations([fp, opt], loadUpstream());

    const rogue = makePatch(root, "rogue-tool", 0x43200, 32, null, null, {
      ptrs: [[0x49e84, "erased"]],
    });
    assert.throws(() => validateAllocations([fp, rogue], loadUpstream()), /not listed in requires/);
  });
});
