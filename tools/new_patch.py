"""Scaffold a new FT-891 patch directory with free cave/RAM/FRAM allocations."""

import argparse
import re
import sys
from pathlib import Path

from tools.check_allocations import load_upstream
from tools.patchbuild import PTR_SIZE, read_spec

ROOT = Path(__file__).resolve().parents[1]
PATCHES_DIR = ROOT / "patches"
SLUG_RE = re.compile(r"^[a-z][a-z0-9-]{1,39}$")


def align_up(value, alignment):
    return (value + alignment - 1) & ~(alignment - 1)


def next_free_address(arena_lo, arena_hi, existing_spans, *, size, alignment=1):
    ordered = sorted(existing_spans, key=lambda s: (s[0], s[1]))
    candidate = align_up(arena_lo, alignment)
    for start, end in ordered:
        if end <= candidate:
            continue
        if start >= arena_hi:
            break
        if candidate + size <= start:
            return candidate
        candidate = align_up(max(candidate, end), alignment)
    if candidate + size <= arena_hi:
        return candidate
    raise ValueError(
        f"no free {size}-byte span in arena [{arena_lo:#x}, {arena_hi:#x})"
    )


def collect_claimed_spans(patches_dir=PATCHES_DIR, upstream=None):
    if upstream is None:
        upstream = load_upstream()
    spans = {
        "main_cave": [(r["start"], r["end"]) for r in upstream.get("main_cave", [])],
        "panel_cave": [(r["start"], r["end"]) for r in upstream.get("panel_cave", [])],
        "main_ram": [(r["start"], r["end"]) for r in upstream.get("main_ram", [])],
        "fram": [(r["start"], r["end"]) for r in upstream.get("fram", [])],
    }
    if patches_dir.is_dir():
        for spec_path in sorted(patches_dir.glob("*/patch.toml")):
            spec = read_spec(spec_path)
            for board, target in spec.targets.items():
                key = f"{board}_cave"
                for place in target.places:
                    if place.over == "erased":
                        spans[key].append(
                            (place.address, place.address + (place.size or 1))
                        )
                for ptr in target.ptrs:
                    if ptr.over == "erased":
                        spans[key].append((ptr.address, ptr.address + PTR_SIZE))
            for claim in spec.allocations.main_slots:
                spans["main_cave"].append((claim.start, claim.end))
            for claim in spec.allocations.panel_slots:
                spans["panel_cave"].append((claim.start, claim.end))
            for claim in spec.allocations.main_ram:
                spans["main_ram"].append((claim.start, claim.end))
            for claim in spec.allocations.fram:
                spans["fram"].append((claim.start, claim.end))
    return spans


def scaffold_patch(
    slug,
    *,
    patches_dir=PATCHES_DIR,
    upstream=None,
    cave_reserve=256,
    ram_bytes=0,
    fram_bytes=0,
    board="main",
):
    if not SLUG_RE.fullmatch(slug):
        raise ValueError(
            f"invalid patch name {slug!r}: use lowercase letters, digits, and hyphens"
        )
    if board not in ("main", "panel"):
        raise ValueError(f"unsupported board {board!r}: use main or panel")
    if cave_reserve <= 0:
        raise ValueError("cave_reserve must be positive")
    if ram_bytes < 0 or fram_bytes < 0:
        raise ValueError("ram_bytes and fram_bytes must be non-negative")

    patch_dir = patches_dir / slug
    if patch_dir.exists():
        raise ValueError(f"patch directory already exists: {patch_dir}")

    if upstream is None:
        upstream = load_upstream()
    arenas = upstream["arenas"]
    spans = collect_claimed_spans(patches_dir, upstream)

    # Start experimental patches in the high reserved band (0x40000+ on MAIN,
    # 0x10000+ on PANEL) so published low-cave 891flash patches stay untouched.
    cave_floor = 0x40000 if board == "main" else 0x10000
    cave_key = f"{board}_cave"
    cave_addr = next_free_address(
        max(arenas[cave_key][0], cave_floor),
        arenas[cave_key][1],
        spans[cave_key],
        size=cave_reserve,
        alignment=0x10,
    )

    ram_span = None
    if ram_bytes > 0:
        if board != "main":
            raise ValueError(
                "RAM scratch allocation helper currently supports main only"
            )
        ram_start = next_free_address(
            *arenas["experimental_main_ram"],
            spans["main_ram"],
            size=ram_bytes,
            alignment=2,
        )
        ram_span = (ram_start, ram_start + ram_bytes)

    fram_span = None
    if fram_bytes > 0:
        fram_start = next_free_address(
            *arenas["experimental_fram"],
            spans["fram"],
            size=fram_bytes,
            alignment=1,
        )
        fram_span = (fram_start, fram_start + fram_bytes)

    c_ident = slug.replace("-", "_")
    upper = c_ident.upper()
    release = "01-10" if board == "main" else "01-01"

    alloc_lines = ["[allocations]"]
    if not ram_span:
        alloc_lines.append("main_ram = []")
    if not fram_span:
        alloc_lines.append("fram = []")
    if ram_span:
        alloc_lines.extend(
            [
                "",
                "[[allocations.main_ram]]",
                f"start = {ram_span[0]:#x}",
                f"end = {ram_span[1]:#x}",
                f'note = "Scratch RAM for {slug}"',
            ]
        )
    if fram_span:
        alloc_lines.extend(
            [
                "",
                "[[allocations.fram]]",
                f"start = {fram_span[0]:#x}",
                f"end = {fram_span[1]:#x}",
                f'note = "Persistent FRAM for {slug}"',
            ]
        )
    alloc_block = "\n".join(alloc_lines)

    patch_dir.mkdir(parents=True)

    (patch_dir / f"{c_ident}.h").write_text(
        f"""/*
 * Behavioral model for patches/{slug}.
 *
 * Original code (MIT). Keep this pure C99 model in lockstep with entry.s so
 * host C unit tests can exhaustively verify state transitions offline.
 */

#ifndef FT891_{upper}_H
#define FT891_{upper}_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {{
    uint8_t input_flag;
    uint8_t output_flag;
}} {upper}_State;

static inline bool {c_ident}_step({upper}_State *s) {{
    if (s->input_flag == 0u) {{
        return false;
    }}
    s->output_flag = 1u;
    return true;
}}

#endif
""",
        encoding="utf-8",
    )

    (patch_dir / "test_host.c").write_text(
        f"""/*
 * Host C99 unit tests for patches/{slug}.
 */

#include <assert.h>
#include <stdio.h>

#include "{c_ident}.h"

int main(void) {{
    {upper}_State s = {{0}};
    assert(!{c_ident}_step(&s));
    assert(s.output_flag == 0u);

    s.input_flag = 1u;
    assert({c_ident}_step(&s));
    assert(s.output_flag == 1u);

    puts("{slug} host C tests: passed");
    return 0;
}}
""",
        encoding="utf-8",
    )

    (patch_dir / "entry.s").write_text(
        f"""; FT-891 {board.upper()} {release}: {slug} (skeleton — replace with patch logic).
; Check include/ for shared guards and helpers before duplicating routines.

\t.h8300sx
\t.section .text
\t.align 2
\t.global _{c_ident}_entry

_{c_ident}_entry:
\trts
""",
        encoding="utf-8",
    )

    (patch_dir / "test_acceptance.py").write_text(
        f'''"""Dual-MCU boot smoke test. Add feature-specific behavior before use."""

from tools.acceptance import RadioTestCase


class PatchAcceptanceTests(RadioTestCase):
    patches = ("{slug}",)

    def test_boot(self) -> None:
        self.assert_on_operating_screen()
        self.assert_wdt_healthy()
''',
        encoding="utf-8",
    )

    (patch_dir / "test_sim.s").write_text(
        f"""; H8SX CPU simulator test harness for patches/{slug}/entry.s.

\t.h8300sx
\t.section .text
\t.align 2
\t.global _main

_main:
\tjsr\t@_{c_ident}_entry
\tsub.b\tr0l, r0l
\trts
""",
        encoding="utf-8",
    )

    (patch_dir / "patch.toml").write_text(
        f"""name = "FT-891 {slug}"
version = "0.1.0"
note = "Skeleton patch for {slug}. Replace entry.s, hooks, and tests before bench-testing on a physical FT-891."

[testing]
status = "cpu"

{alloc_block}

[target.{board}]
release = "{release}"

[[target.{board}.place]]
address = {cave_addr:#x}
sources = ["entry.s"]
over = "erased"
size = 2

[target.{board}.symbols]
""",
        encoding="utf-8",
    )

    ram_summary = (
        f"`{ram_span[0]:#x}`–`{ram_span[1] - 1:#x}` ({ram_bytes} B)"
        if ram_span
        else "**0 bytes**"
    )
    fram_summary = (
        f"`{fram_span[0]:#x}`–`{fram_span[1] - 1:#x}` ({fram_bytes} B)"
        if fram_span
        else "**0 bytes**"
    )

    (patch_dir / "README.md").write_text(
        f"""# `{slug}`

## Status

- **Evidence:** skeleton only. Replace the smoke test and record what you verified.
- **Hardware bench status:** **Untested on a physical FT-891.**

## Resource footprint

| Resource | Usage |
| --- | --- |
| {board.upper()} flash cave | `{cave_addr:#x}` (2 B placeholder; update `size` after linking) |
| MAIN scratch RAM | {ram_summary} |
| External SPI FRAM | {fram_summary} |

## Tests and build

See [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), [private builds](../../CONTRIBUTING.md#build-one-patch) and the [bench card](bench-card.md).

```sh
mise -E h8 run verify-all {slug}
```
""",
        encoding="utf-8",
    )

    (patch_dir / "bench-card.md").write_text(
        f"""# Bench verification card — `{slug}`

## Pre-flight

- [ ] Replace this template with specific checks and stop conditions before testing.
- [ ] Follow the [bench prerequisites](../../README.md#before-a-bench-trial), including two verified settings backups.
- [ ] Check board selection, stock and candidate hashes, region preconditions and conflicts for the exact [private build](../../CONTRIBUTING.md#build-one-patch).
- [ ] Record the simulator results separately from physical observations.

## Functional checks

- [ ] *(Add step-by-step on-radio verification items here.)*

## Non-regression checks

- [ ] *(Add stock behavior non-regression checks here.)*
""",
        encoding="utf-8",
    )

    return {
        "dir": patch_dir,
        "cave_addr": cave_addr,
        "ram_span": ram_span,
        "fram_span": fram_span,
    }


def main():
    cli = argparse.ArgumentParser(
        prog="mise run new-patch",
        description="Scaffold a new patch directory with free cave/RAM/FRAM allocations.",
    )
    cli.add_argument("slug", help="Lowercase patch directory slug (e.g. softkey-pages)")
    cli.add_argument(
        "--board",
        choices=("main", "panel"),
        default="main",
        help="Target board (default: main)",
    )
    cli.add_argument(
        "--cave-reserve",
        type=int,
        default=256,
        help="Minimum free cave span in bytes to search for (default: 256)",
    )
    cli.add_argument(
        "--ram-bytes",
        type=int,
        default=0,
        help="Optional MAIN scratch RAM bytes to reserve (default: 0)",
    )
    cli.add_argument(
        "--fram-bytes",
        type=int,
        default=0,
        help="Optional external FRAM bytes to reserve (default: 0)",
    )
    args = cli.parse_args()

    try:
        info = scaffold_patch(
            args.slug,
            board=args.board,
            cave_reserve=args.cave_reserve,
            ram_bytes=args.ram_bytes,
            fram_bytes=args.fram_bytes,
        )
    except ValueError as exc:
        print(f"new-patch: {exc}", file=sys.stderr)
        return 1

    print(f"Scaffolded patches/{args.slug}/")
    print(f"  {args.board.upper()} cave base: {info['cave_addr']:#x}")
    if info["ram_span"]:
        lo, hi = info["ram_span"]
        print(f"  MAIN scratch RAM: {lo:#x}..{hi - 1:#x} ({hi - lo} B)")
    if info["fram_span"]:
        lo, hi = info["fram_span"]
        print(f"  External FRAM: {lo:#x}..{hi - 1:#x} ({hi - lo} B)")
    print(
        f"Next: check include/ for shared helpers, link {args.slug}/README.md in patches/README.md, run `mise exec -- node tools/gen-catalog.ts`, then `mise run check`."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
