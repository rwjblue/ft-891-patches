/** Acceptance tests for DSP 02-05 `.dat` solo and ft891_scope-stacked composition. */

import assert from "node:assert/strict";
import { readdirSync, statSync } from "node:fs";
import { join } from "node:path";
import {
  AcceptanceConfigError,
  AcceptanceTestCase,
  getActiveSession,
  verifyDspPatchComposition,
} from "../../tools/acceptance.ts";
import { DSP_TWO_SECTOR_CEILING } from "../../tools/c674x/index.ts";
import { ROOT, readSpec } from "../../tools/patchbuild.ts";

function isDir(path: string): boolean {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

function localDspPatches(): string[] {
  const patchesDir = join(ROOT, "patches");
  if (!isDir(patchesDir)) return [];
  const found: string[] = [];
  const names = readdirSync(patchesDir).sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  for (const name of names) {
    const pdir = join(patchesDir, name);
    const specPath = join(pdir, "patch.toml");
    if (isDir(pdir) && isFile(specPath)) {
      if (Object.hasOwn(readSpec(specPath).targets, "dsp")) {
        found.push(name);
      }
    }
  }
  return found;
}

export class DspCompositionAcceptanceTests extends AcceptanceTestCase {
  test_solo_and_scope_stacked_dsp_dat_composition(): void {
    let session;
    try {
      session = getActiveSession();
    } catch (err) {
      if (err instanceof AcceptanceConfigError) {
        this.skip(err.message);
      }
      throw err;
    }

    if (session.stockDsp === null) {
      this.skip("stock AH065_V0205.dat not supplied (pass --zip or --dsp)");
    }
    const dspPatches = localDspPatches();
    if (dspPatches.length === 0) {
      this.skip("no local [target.dsp] patches present yet");
    }

    let scopePath: string | null = null;
    if (session.flashPatchesDir !== null) {
      const cand = join(session.flashPatchesDir, "ft891_scope.patch.json");
      if (isFile(cand)) {
        scopePath = cand;
      }
    }

    for (const name of dspPatches) {
      const summary = verifyDspPatchComposition(name, session.stockDsp, {
        scopePatchPath: scopePath,
      });
      assert.ok(
        Number(summary.solo_bytes) <= DSP_TWO_SECTOR_CEILING,
        `${name}: solo_bytes=${summary.solo_bytes} > 0x20000`,
      );
      if (scopePath !== null && !summary.conflicts_with_scope) {
        assert.ok(
          Number(summary.stacked_scope_first_bytes) <= DSP_TWO_SECTOR_CEILING,
          `${name}: stacked_scope_first_bytes=${summary.stacked_scope_first_bytes} > 0x20000`,
        );
        assert.ok(
          Number(summary.stacked_patch_first_bytes) <= DSP_TWO_SECTOR_CEILING,
          `${name}: stacked_patch_first_bytes=${summary.stacked_patch_first_bytes} > 0x20000`,
        );
        assert.ok(
          Object.hasOwn(summary, "stacked_l2_sha256"),
          `${name}: missing stacked_l2_sha256`,
        );
      }
    }
  }
}
