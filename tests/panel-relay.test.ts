/** Protect the non-shipping boundary without firmware or cross tools. */

import assert from "node:assert/strict";
import { join } from "node:path";
import { describe, test } from "node:test";
import { BENCH_STAGES, LOCAL_PATCH_ORDER, stageMainPatches } from "../tools/bench-kit.ts";
import { ROOT, discoverPatchSpecPaths, emptyAllocations, readSpec } from "../tools/patchbuild.ts";

describe("panel-relay non-shipping boundary", () => {
  test("standalone main experiment", () => {
    const name = "panel-relay";
    const spec = readSpec(join(ROOT, "patches", name, "patch.toml"));
    assert.equal(spec.version, "0.1.0");
    assert.deepEqual(Object.keys(spec.targets), ["main"]);
    assert.deepEqual(spec.allocations, emptyAllocations());
    assert.deepEqual(spec.requires, []);

    const main = spec.targets.main;
    assert.equal(main.edits.length, 0);
    assert.equal(main.ptrs.length, 0);
    assert.equal(main.hooks.length, 1);
    const [hook] = main.hooks;
    assert.deepEqual([hook.address, hook.insn], [0x26330, "jmp"]);

    assert.equal(main.places.length, 1);
    const [place] = main.places;
    assert.deepEqual([place.address, place.size, place.over], [0x48000, 258, "erased"]);

    assert.equal(LOCAL_PATCH_ORDER.includes(name), false);
    for (const stage of BENCH_STAGES) {
      const stagePatches = [...stageMainPatches(stage), ...stage.panelPatches];
      assert.equal(stagePatches.includes(name), false);
    }
    for (const specPath of discoverPatchSpecPaths(join(ROOT, "patches"))) {
      assert.equal(readSpec(specPath).requires.includes(name), false);
    }
  });
});
