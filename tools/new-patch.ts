/** Scaffold a new FT-891 patch directory with free cave/RAM/FRAM allocations. */

import { existsSync, mkdirSync, statSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { hexAddr } from "./c674x/index.ts";
import { loadUpstream, type UpstreamAllocations } from "./check-allocations.ts";
import { PTR_SIZE, discoverPatchSpecPaths, readSpec } from "./patchbuild.ts";

export const ROOT = resolve(import.meta.dirname, "..");
export const PATCHES_DIR = join(ROOT, "patches");
export const SLUG_RE = /^[a-z][a-z0-9-]{1,39}$/;

export function alignUp(value: number, alignment: number): number {
  return (value + alignment - 1) & ~(alignment - 1);
}

export function nextFreeAddress(
  arenaLo: number,
  arenaHi: number,
  existingSpans: Iterable<readonly [number, number]>,
  options: { readonly size: number; readonly alignment?: number },
): number {
  const size = options.size;
  const alignment = options.alignment ?? 1;
  const ordered = [...existingSpans].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  let candidate = alignUp(arenaLo, alignment);
  for (const [start, end] of ordered) {
    if (end <= candidate) continue;
    if (start >= arenaHi) break;
    if (candidate + size <= start) return candidate;
    candidate = alignUp(Math.max(candidate, end), alignment);
  }
  if (candidate + size <= arenaHi) return candidate;
  throw new Error(
    `no free ${size}-byte span in arena [${hexAddr(arenaLo)}, ${hexAddr(arenaHi)})`,
  );
}

export interface ClaimedSpans {
  main_cave: Array<[number, number]>;
  panel_cave: Array<[number, number]>;
  main_ram: Array<[number, number]>;
  fram: Array<[number, number]>;
}

export function collectClaimedSpans(
  patchesDir: string = PATCHES_DIR,
  upstream?: UpstreamAllocations,
): ClaimedSpans {
  const activeUpstream = upstream ?? loadUpstream();
  const spans: ClaimedSpans = {
    main_cave: (activeUpstream.main_cave ?? []).map(r => [r.start, r.end]),
    panel_cave: (activeUpstream.panel_cave ?? []).map(r => [r.start, r.end]),
    main_ram: (activeUpstream.main_ram ?? []).map(r => [r.start, r.end]),
    fram: (activeUpstream.fram ?? []).map(r => [r.start, r.end]),
  };
  if (existsSync(patchesDir) && statSync(patchesDir).isDirectory()) {
    for (const specPath of discoverPatchSpecPaths(patchesDir)) {
      const spec = readSpec(specPath);
      for (const [board, target] of Object.entries(spec.targets)) {
        if (board !== "main" && board !== "panel") continue;
        const key = `${board}_cave` as "main_cave" | "panel_cave";
        for (const place of target.places) {
          if (place.over === "erased") {
            spans[key].push([place.address, place.address + (place.size ?? 1)]);
          }
        }
        for (const ptr of target.ptrs) {
          if (ptr.over === "erased") {
            spans[key].push([ptr.address, ptr.address + PTR_SIZE]);
          }
        }
      }
      for (const claim of spec.allocations.main_slots) {
        spans.main_cave.push([claim.start, claim.end]);
      }
      for (const claim of spec.allocations.panel_slots) {
        spans.panel_cave.push([claim.start, claim.end]);
      }
      for (const claim of spec.allocations.main_ram) {
        spans.main_ram.push([claim.start, claim.end]);
      }
      for (const claim of spec.allocations.fram) {
        spans.fram.push([claim.start, claim.end]);
      }
    }
  }
  return spans;
}

export interface ScaffoldInfo {
  readonly dir: string;
  readonly caveAddr: number;
  readonly ramSpan: readonly [number, number] | null;
  readonly framSpan: readonly [number, number] | null;
}

export function scaffoldPatch(
  slug: string,
  options?: {
    readonly patchesDir?: string;
    readonly upstream?: UpstreamAllocations;
    readonly caveReserve?: number;
    readonly ramBytes?: number;
    readonly framBytes?: number;
    readonly board?: string;
  },
): ScaffoldInfo {
  const patchesDir = options?.patchesDir ?? PATCHES_DIR;
  const caveReserve = options?.caveReserve ?? 256;
  const ramBytes = options?.ramBytes ?? 0;
  const framBytes = options?.framBytes ?? 0;
  const board = options?.board ?? "main";

  if (!SLUG_RE.test(slug)) {
    throw new Error(
      `invalid patch name ${JSON.stringify(slug)}: use lowercase letters, digits, and hyphens`,
    );
  }
  if (board !== "main" && board !== "panel") {
    throw new Error(`unsupported board ${JSON.stringify(board)}: use main or panel`);
  }
  if (!Number.isInteger(caveReserve) || caveReserve <= 0) {
    throw new Error("cave_reserve must be positive");
  }
  if (!Number.isInteger(ramBytes) || !Number.isInteger(framBytes) || ramBytes < 0 || framBytes < 0) {
    throw new Error("ram_bytes and fram_bytes must be non-negative");
  }

  const patchDir = join(patchesDir, slug);
  if (existsSync(patchDir)) {
    throw new Error(`patch directory already exists: ${patchDir}`);
  }

  const upstream = options?.upstream ?? loadUpstream();
  const arenas = upstream.arenas;
  const spans = collectClaimedSpans(patchesDir, upstream);

  // Start experimental patches in the high reserved band (0x40000+ on MAIN,
  // 0x10000+ on PANEL) so published low-cave 891flash patches stay untouched
  // and bus callbacks/descriptors remain eligible for >= 0x40000 dispatchers.
  const caveFloor =
    board === "main"
      ? (arenas.experimental_main_cave?.[0] ?? 0x40000)
      : (arenas.experimental_panel_cave?.[0] ?? 0x10000);
  const caveKey = `${board}_cave` as "main_cave" | "panel_cave";
  const caveAddr = nextFreeAddress(
    Math.max(arenas[caveKey][0], caveFloor),
    arenas[caveKey][1],
    spans[caveKey],
    { size: caveReserve, alignment: 0x10 },
  );

  let ramSpan: [number, number] | null = null;
  if (ramBytes > 0) {
    if (board !== "main") {
      throw new Error("RAM scratch allocation helper currently supports main only");
    }
    const [ramLo, ramHi] = arenas.experimental_main_ram;
    const ramStart = nextFreeAddress(ramLo, ramHi, spans.main_ram, {
      size: ramBytes,
      alignment: 2,
    });
    ramSpan = [ramStart, ramStart + ramBytes];
  }

  let framSpan: [number, number] | null = null;
  if (framBytes > 0) {
    const [framLo, framHi] = arenas.experimental_fram;
    const framStart = nextFreeAddress(framLo, framHi, spans.fram, {
      size: framBytes,
      alignment: 1,
    });
    framSpan = [framStart, framStart + framBytes];
  }

  const cIdent = slug.replaceAll("-", "_");
  const upper = cIdent.toUpperCase();
  const release = board === "main" ? "01-10" : "01-01";

  const allocLines = ["[allocations]"];
  if (!ramSpan) allocLines.push("main_ram = []");
  if (!framSpan) allocLines.push("fram = []");
  if (ramSpan) {
    allocLines.push(
      "",
      "[[allocations.main_ram]]",
      `start = ${hexAddr(ramSpan[0])}`,
      `end = ${hexAddr(ramSpan[1])}`,
      `note = "Scratch RAM for ${slug}"`,
    );
  }
  if (framSpan) {
    allocLines.push(
      "",
      "[[allocations.fram]]",
      `start = ${hexAddr(framSpan[0])}`,
      `end = ${hexAddr(framSpan[1])}`,
      `note = "Persistent FRAM for ${slug}"`,
    );
  }
  const allocBlock = allocLines.join("\n");

  mkdirSync(patchDir, { recursive: true });

  writeFileSync(
    join(patchDir, `${cIdent}.h`),
    `/*
 * Behavioral model for patches/${slug}.
 *
 * Original code (MIT). Keep this pure C99 model in lockstep with entry.s so
 * host C unit tests can exhaustively verify state transitions offline.
 */

#ifndef FT891_${upper}_H
#define FT891_${upper}_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint8_t input_flag;
    uint8_t output_flag;
} ${upper}_State;

static inline bool ${cIdent}_step(${upper}_State *s) {
    if (s->input_flag == 0u) {
        return false;
    }
    s->output_flag = 1u;
    return true;
}

#endif
`,
    "utf8",
  );

  writeFileSync(
    join(patchDir, "test_host.c"),
    `/*
 * Host C99 unit tests for patches/${slug}.
 */

#include <assert.h>
#include <stdio.h>

#include "${cIdent}.h"

int main(void) {
    ${upper}_State s = {0};
    assert(!${cIdent}_step(&s));
    assert(s.output_flag == 0u);

    s.input_flag = 1u;
    assert(${cIdent}_step(&s));
    assert(s.output_flag == 1u);

    puts("${slug} host C tests: passed");
    return 0;
}
`,
    "utf8",
  );

  writeFileSync(
    join(patchDir, "entry.s"),
    `; FT-891 ${board.toUpperCase()} ${release}: ${slug} (skeleton — replace with patch logic).
; Check include/ for shared guards and helpers before duplicating routines.

\t.h8300sx
\t.section .text
\t.align 2
\t.global _${cIdent}_entry

_${cIdent}_entry:
\trts
`,
    "utf8",
  );

  writeFileSync(
    join(patchDir, "test-acceptance.ts"),
    `/** Dual-MCU boot smoke test. Add feature-specific behavior before use. */

import { RadioTestCase } from "../../tools/acceptance.ts";

export class PatchAcceptanceTests extends RadioTestCase {
  static override readonly patches = ["${slug}"] as const;

  test_boot(): void {
    this.assertOnOperatingScreen();
    this.assertWdtHealthy();
  }
}
`,
    "utf8",
  );

  writeFileSync(
    join(patchDir, "test_sim.s"),
    `; H8SX CPU simulator test harness for patches/${slug}/entry.s.

\t.h8300sx
\t.section .text
\t.align 2
\t.global _main

_main:
\tjsr\t@_${cIdent}_entry
\tsub.b\tr0l, r0l
\trts
`,
    "utf8",
  );

  writeFileSync(
    join(patchDir, "patch.toml"),
    `name = "FT-891 ${slug}"
version = "0.1.0"
note = "Skeleton patch for ${slug}. Replace entry.s, hooks, and tests before bench-testing on a physical FT-891."

[testing]
status = "cpu"

${allocBlock}

[target.${board}]
release = "${release}"

[[target.${board}.place]]
address = ${hexAddr(caveAddr)}
sources = ["entry.s"]
over = "erased"
size = 2

[target.${board}.symbols]
`,
    "utf8",
  );

  const ramSummary = ramSpan
    ? `\`${hexAddr(ramSpan[0])}\`–\`${hexAddr(ramSpan[1] - 1)}\` (${ramBytes} B)`
    : "**0 bytes**";
  const framSummary = framSpan
    ? `\`${hexAddr(framSpan[0])}\`–\`${hexAddr(framSpan[1] - 1)}\` (${framBytes} B)`
    : "**0 bytes**";

  writeFileSync(
    join(patchDir, "README.md"),
    `# \`${slug}\`

## Status

- **Evidence:** skeleton only. Replace the smoke test and record what you verified.
- **Hardware bench status:** **Untested on a physical FT-891.**

## Resource footprint

| Resource | Usage |
| --- | --- |
| ${board.toUpperCase()} flash cave | \`${hexAddr(caveAddr)}\` (2 B placeholder; update \`size\` after linking) |
| MAIN scratch RAM | ${ramSummary} |
| External SPI FRAM | ${framSummary} |

## Tests and build

See [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), [private builds](../../CONTRIBUTING.md#build-one-patch) and the [bench card](bench-card.md).

\`\`\`sh
mise -E h8 run verify-all ${slug}
\`\`\`
`,
    "utf8",
  );

  writeFileSync(
    join(patchDir, "bench-card.md"),
    `# Bench verification card — \`${slug}\`

## Pre-flight

- [ ] Replace this template with specific checks and stop conditions before testing.
- [ ] Follow the [bench prerequisites](../../README.md#before-a-bench-trial), including two verified settings backups.
- [ ] Check board selection, stock and candidate hashes, region preconditions and conflicts for the exact [private build](../../CONTRIBUTING.md#build-one-patch).
- [ ] Record the simulator results separately from physical observations.

## Functional checks

- [ ] *(Add step-by-step on-radio verification items here.)*

## Non-regression checks

- [ ] *(Add stock behavior non-regression checks here.)*
`,
    "utf8",
  );

  return { dir: patchDir, caveAddr, ramSpan, framSpan };
}

function parseIntArg(raw: string, flag: string): number {
  if (!/^-?\d+$/.test(raw.trim())) {
    throw new Error(`${flag}: expected an integer, got ${JSON.stringify(raw)}`);
  }
  return Number.parseInt(raw.trim(), 10);
}

export function main(argv: readonly string[] = process.argv.slice(2)): number {
  let parsed;
  try {
    parsed = parseArgs({
      args: [...argv],
      allowPositionals: true,
      options: {
        board: { type: "string", default: "main" },
        "cave-reserve": { type: "string", default: "256" },
        "ram-bytes": { type: "string", default: "0" },
        "fram-bytes": { type: "string", default: "0" },
        help: { type: "boolean", short: "h", default: false },
      },
    });
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`new-patch: ${msg}\n`);
    return 2;
  }

  if (parsed.values.help) {
    process.stdout.write(
      [
        "usage: mise run new-patch [-h] [--board {main,panel}] [--cave-reserve N] [--ram-bytes N] [--fram-bytes N] slug",
        "",
        "Scaffold a new patch directory with free cave/RAM/FRAM allocations.",
      ].join("\n") + "\n",
    );
    return 0;
  }

  if (parsed.positionals.length !== 1) {
    process.stderr.write("new-patch: expected a single <slug> argument\n");
    return 2;
  }

  const slug = parsed.positionals[0];
  try {
    const info = scaffoldPatch(slug, {
      board: parsed.values.board,
      caveReserve: parseIntArg(parsed.values["cave-reserve"], "--cave-reserve"),
      ramBytes: parseIntArg(parsed.values["ram-bytes"], "--ram-bytes"),
      framBytes: parseIntArg(parsed.values["fram-bytes"], "--fram-bytes"),
    });
    process.stdout.write(`Scaffolded patches/${slug}/\n`);
    process.stdout.write(`  ${parsed.values.board.toUpperCase()} cave base: ${hexAddr(info.caveAddr)}\n`);
    if (info.ramSpan) {
      const [lo, hi] = info.ramSpan;
      process.stdout.write(`  MAIN scratch RAM: ${hexAddr(lo)}..${hexAddr(hi - 1)} (${hi - lo} B)\n`);
    }
    if (info.framSpan) {
      const [lo, hi] = info.framSpan;
      process.stdout.write(`  External FRAM: ${hexAddr(lo)}..${hexAddr(hi - 1)} (${hi - lo} B)\n`);
    }
    process.stdout.write(
      `Next: check include/ for shared helpers, link ${slug}/README.md in patches/README.md, run \`mise exec -- node tools/gen-catalog.ts\`, then \`mise run check\`.\n`,
    );
    return 0;
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`new-patch: ${msg}\n`);
    return 1;
  }
}

if (import.meta.main) {
  process.exitCode = main();
}
