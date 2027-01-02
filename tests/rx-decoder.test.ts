/** Offline checks for the simulator-only RX decoder fixture. */

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { auditDspTarget, linkDspTarget } from "../tools/c674x/index.ts";
import { validateAllocations } from "../tools/check-allocations.ts";
import { ROOT, readSpec, toDspTargetSpec } from "../tools/patchbuild.ts";

const FIXTURE = join(import.meta.dirname, "acceptance", "rx-decoder");

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

test("rx-decoder detector allocations, C674x audit, and Goertzel pitch table", () => {
  const fixturePath = join(FIXTURE, "fixture.toml");
  const patchesDir = join(ROOT, "patches");
  const patchTomls = readdirSync(patchesDir)
    .map(name => join(patchesDir, name, "patch.toml"))
    .filter(isFile);
  // cessb + cat-dvs-upload + dsp-idle + ft891_scope already fills 131,020 / 131,072 B
  // of the 2-sector NOR budget; verify the simulator-only fixture stays disjoint from
  // cessb in L2 SRAM while fitting the full 2-sector stacked budget alongside
  // dsp-idle, cat-dvs-upload, and ft891_scope.
  const withoutCessb = patchTomls.filter(p => !p.endsWith("/cessb/patch.toml"));
  validateAllocations([...withoutCessb, fixturePath]);
  const cessbToml = join(patchesDir, "cessb", "patch.toml");
  if (isFile(cessbToml)) {
    const cessbSpec = readSpec(cessbToml);
    const rxSpec = readSpec(fixturePath);
    for (const c of cessbSpec.allocations.dsp_l2_cave) {
      for (const r of rxSpec.allocations.dsp_l2_cave) {
        assert.ok(r.end <= c.start || c.end <= r.start, "rx-decoder cave overlaps cessb cave");
      }
    }
  }

  const spec = readSpec(fixturePath);
  const dspTarget = toDspTargetSpec(spec.targets.dsp);
  auditDspTarget(dspTarget, FIXTURE);
  const { regions, placedSymbols } = linkDspTarget(dspTarget, FIXTURE);

  const start = placedSymbols.pitches - regions[0].address;
  const expected = Buffer.alloc(76 * 4);
  for (let i = 0; i < 76; i++) {
    const hz = 300 + i * 10;
    expected.writeFloatLE(2 * Math.cos((2 * Math.PI * hz) / 12000), i * 4);
  }
  assert.deepEqual(Buffer.from(regions[0].data.subarray(start, start + 304)), expected);
});

test("rx-decoder host C poll consumer unit suite", () => {
  const tmp = mkdtempSync(join(tmpdir(), "ft891-rx-decoder-host-"));
  try {
    const exe = join(tmp, "host");
    const cc = spawnSync(
      process.env.CC || "cc",
      ["-std=c99", "-Wall", "-Wextra", "-Werror", join(FIXTURE, "test_host.c"), "-o", exe],
      { cwd: tmp, encoding: "utf8" },
    );
    assert.equal(cc.status, 0, `cc failed:\n${cc.stderr}`);
    const run = spawnSync(exe, { cwd: tmp, encoding: "utf8" });
    assert.equal(run.status, 0, `host test failed:\n${run.stderr}\n${run.stdout}`);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
