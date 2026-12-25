/** Boot complete files from the kit. This does not model an interrupted write. */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { RadioTestCase, type AcceptanceSession } from "../../tools/acceptance.ts";
import { BENCH_STAGES, buildBenchKit, ensureOutsideVcs } from "../../tools/bench-kit.ts";
import { bytesEqual } from "../../tools/c674x/index.ts";

function sha256Hex(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

export class BenchKitAcceptanceTests extends RadioTestCase {
  static _mains: Record<string, Uint8Array> = {};
  static _panels: Record<string, Uint8Array> = {};

  static override stackImages(_session: AcceptanceSession): readonly [Uint8Array, Uint8Array] {
    // Bench-kit pairs boot emitted board images directly; skip the unused stock build.
    return [new Uint8Array(0), new Uint8Array(0)];
  }

  static override stackSnapshot(_session: AcceptanceSession): Uint8Array {
    // Bench-kit pairs boot emitted board images directly; skip the unused stock boot.
    return new Uint8Array(0);
  }

  static override setUpClass(): void {
    super.setUpClass();
    const session = this._session;
    assert.ok(session !== null, "AcceptanceSession not initialized");

    const tmp = mkdtempSync(join(tmpdir(), "ft891-pairs-"));
    try {
      const root = ensureOutsideVcs(tmp);
      const mainPath = join(root, "main.bin");
      const panelPath = join(root, "panel.bin");
      writeFileSync(mainPath, session.stockMain);
      writeFileSync(panelPath, session.stockPanel);
      const kit = join(root, "kit");
      buildBenchKit({
        outDir: kit,
        mainPath,
        panelPath,
        flashDir: session.flashPatchesDir,
        gccImage: session.gccImage,
      });

      const mainFile = "AH065_M_V0110.bin";
      const panelFile = "AH065_P_V0101.bin";
      const commands = readFileSync(join(kit, "BENCH_COMMANDS.md"), "utf8");
      const checksums = readFileSync(join(kit, "SHA256SUMS.txt"), "utf8");
      const stockChecks: readonly (readonly [string, string])[] = [
        [mainFile, "0x060165E8"],
        [panelFile, "0x076605CC"],
      ];
      for (const [name, expected] of stockChecks) {
        if (!commands.includes(`| \`stock/${name}\` | \`${expected}\` |`)) {
          assert.fail(`missing ${name} checksum in BENCH_COMMANDS.md`);
        }
        if (!checksums.includes(`# Expected 0x4B User MAT ${expected}  stock/${name}`)) {
          assert.fail(`missing ${name} User MAT in SHA256SUMS.txt`);
        }
      }

      const mains: Record<string, Uint8Array> = {
        stock: new Uint8Array(readFileSync(join(kit, "stock", mainFile))),
      };
      const panels: Record<string, Uint8Array> = {
        stock: new Uint8Array(readFileSync(join(kit, "stock", panelFile))),
      };
      if (sha256Hex(mains.stock) !== sha256Hex(session.stockMain)) {
        assert.fail("stock MAIN SHA-256 mismatch");
      }
      if (sha256Hex(panels.stock) !== sha256Hex(session.stockPanel)) {
        assert.fail("stock PANEL SHA-256 mismatch");
      }

      for (const stage of BENCH_STAGES) {
        if (stage.upstreamPatches.length > 0 && session.flashPatchesDir === null) {
          continue;
        }
        const folder = join(kit, "stages", stage.slug);
        // Independently linked acceptance stack catches swapped or stale files.
        const [expectedMain, expectedPanel] = session.buildStack(
          stage.localPatches,
          stage.upstreamPatches,
        );
        mains[stage.slug] = new Uint8Array(readFileSync(join(folder, mainFile)));
        if (sha256Hex(mains[stage.slug]) !== sha256Hex(expectedMain)) {
          assert.fail(`${stage.slug}: MAIN SHA-256 mismatch`);
        }
        if (bytesEqual(mains[stage.slug], session.stockMain)) {
          assert.fail(`${stage.slug}: MAIN unchanged from stock`);
        }
        if (stage.panelPatches.length > 0) {
          panels[stage.slug] = new Uint8Array(readFileSync(join(folder, panelFile)));
          if (sha256Hex(panels[stage.slug]) !== sha256Hex(expectedPanel)) {
            assert.fail(`${stage.slug}: PANEL SHA-256 mismatch`);
          }
          if (bytesEqual(panels[stage.slug], session.stockPanel)) {
            assert.fail(`${stage.slug}: PANEL unchanged from stock`);
          }
        } else if (existsSync(join(folder, panelFile))) {
          assert.fail(`${stage.slug}: unexpected PANEL file`);
        }
      }

      this._mains = mains;
      this._panels = panels;
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  }

  override setUp(): void {
    // Skip RadioTestCase.setUp()'s restore; each subtest boots an emitted pair.
  }

  verifyMainWithAllPanels(mainSlug: string): void {
    const cls = this.constructor as typeof BenchKitAcceptanceTests;
    if (!Object.hasOwn(cls._mains, mainSlug)) {
      this.skip(`${mainSlug} skipped without optional 891flash patches`);
    }
    const session = this.session;
    const mainImage = cls._mains[mainSlug];
    for (const [panelSlug, panelImage] of Object.entries(cls._panels)) {
      const [snap] = session.snapshotImages(mainImage, panelImage);
      this.sim = session.sharedSim();
      this.sim.restore(snap);
      session.armWdt(this.sim);
      this.assertOnOperatingScreen();
      this.assertCat("FA014200000;", "", { waitMs: 150 });
      this.assertCat("FA;", "FA014200000;");
      assert.equal(this.dsp().linkReady, true, `main=${mainSlug} panel=${panelSlug}`);
      assert.equal(this.dsp().txActive, false, `main=${mainSlug} panel=${panelSlug}`);
      this.assertWdtHealthy();
    }
  }
}

for (const slug of ["stock", ...BENCH_STAGES.map(stage => stage.slug)]) {
  const methodName = `test_emitted_pair_${slug.replaceAll("-", "_")}`;
  (BenchKitAcceptanceTests.prototype as unknown as Record<string, () => void>)[methodName] =
    function (this: BenchKitAcceptanceTests): void {
      this.verifyMainWithAllPanels(slug);
    };
}
