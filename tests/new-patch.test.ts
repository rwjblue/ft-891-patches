/** Offline unit tests for tools/new-patch.ts. */

import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { loadUpstream, validateAllocations } from "../tools/check-allocations.ts";
import { nextFreeAddress, scaffoldPatch } from "../tools/new-patch.ts";
import { discoverPatchSpecPaths } from "../tools/patchbuild.ts";
import { verifyPatchStructure } from "../tools/verify-patches.ts";

function withTempDir(fn: (dir: string) => void): void {
  const dir = mkdtempSync(join(tmpdir(), "ft891-np-test-"));
  try {
    fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test("nextFreeAddress respects gaps and alignment", () => {
  const addr = nextFreeAddress(0x40000, 0x60000, [[0x40000, 0x403f4]], {
    size: 256,
    alignment: 0x10,
  });
  assert.equal(addr, 0x40400);
});

test("nextFreeAddress enforces arenaHi with span above arena", () => {
  assert.throws(
    () =>
      nextFreeAddress(0xff9000, 0xff9400, [[0xff9500, 0xff9502]], {
        size: 0x500,
        alignment: 2,
      }),
    /no free/,
  );
});

test("scaffoldPatch produces valid structure and allocations", () => {
  withTempDir(patchesDir => {
    const upstream = loadUpstream();
    const first = scaffoldPatch("alpha-mod", {
      patchesDir,
      upstream,
      ramBytes: 4,
      framBytes: 2,
    });
    const second = scaffoldPatch("beta-mod", {
      patchesDir,
      upstream,
      ramBytes: 4,
      framBytes: 2,
    });
    assert.equal(first.caveAddr, 0x40000);
    assert.deepEqual(first.ramSpan, [0xff8f40, 0xff8f44]);
    assert.deepEqual(first.framSpan, [0x5800, 0x5802]);

    assert.equal(second.caveAddr, 0x40010);
    assert.deepEqual(second.ramSpan, [0xff8f44, 0xff8f48]);
    assert.deepEqual(second.framSpan, [0x5802, 0x5804]);

    const catalog = join(patchesDir, "README.md");
    writeFileSync(catalog, "alpha-mod/README.md\nbeta-mod/README.md\n", "utf8");
    verifyPatchStructure(patchesDir, catalog);
    validateAllocations(discoverPatchSpecPaths(patchesDir), upstream);

    unlinkSync(join(patchesDir, "alpha-mod", "test-acceptance.ts"));
    assert.throws(
      () => verifyPatchStructure(patchesDir, catalog),
      /missing required file test-acceptance\.ts/,
    );
  });
});

test("scaffold handles ram-only, fram-only, and zero allocations", () => {
  withTempDir(patchesDir => {
    const upstream = loadUpstream();
    const combos: Array<[string, number, number]> = [
      ["zero-mod", 0, 0],
      ["ram-only", 4, 0],
      ["fram-only", 0, 2],
      ["both-mod", 4, 2],
    ];
    for (const [name, ramBytes, framBytes] of combos) {
      scaffoldPatch(name, { patchesDir, upstream, ramBytes, framBytes });
    }
    const catalog = join(patchesDir, "README.md");
    writeFileSync(catalog, combos.map(([name]) => `${name}/README.md`).join("\n") + "\n", "utf8");
    verifyPatchStructure(patchesDir, catalog);
    validateAllocations(discoverPatchSpecPaths(patchesDir), upstream);
  });
});

test("scaffold avoids reserved slots and erased ptrs", () => {
  withTempDir(patchesDir => {
    const upstream = loadUpstream();
    const busDir = join(patchesDir, "key-bus");
    mkdirSync(busDir);
    writeFileSync(join(busDir, "entry.s"), ".h8300sx\n.text\n.global _e\n_e:\n\trts\n");
    writeFileSync(
      join(busDir, "patch.toml"),
      `name = "Key Bus"
version = "0.1"
note = "fixture"

[allocations]
[[allocations.main_slots]]
start = 0x40000
end = 0x40280
note = "slot table"

[target.main]
release = "01-10"

[[target.main.place]]
address = 0x40280
sources = ["entry.s"]
over = "erased"
size = 16
`,
      "utf8",
    );
    const info = scaffoldPatch("next-mod", { patchesDir, upstream });
    assert.equal(info.caveAddr, 0x40290);
  });
});
