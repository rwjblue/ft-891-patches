# Contributing

This repository holds original freestanding C and H8SX assembly patch source, automated host and CPU-simulator tests, bench checklists, and the patch wishlist for the Yaesu FT-891. Once a general-interest patch is hardware-verified, the goal is to upstream it as a pull request to [`fventuri/891flash`](https://github.com/fventuri/891flash).

For the full end-to-end lifecycle from reverse engineering to flashing, see [`ft-891-firmware-study/docs/patch-workflow.md`](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/patch-workflow.md).

## Setup

```sh
mise trust
mise install
mise run check
```

`mise run check` runs Python lint/format checks (`ruff`), unit tests, and `tools/check_public_files.py` completely offline with no Yaesu firmware or radio required.

## Patch directory layout

Place each patch in its own directory under `patches/<name>/`:

```text
patches/
  <name>/
    README.md       # What it does, cave/RAM/FRAM footprint, bench status
    patch.toml      # Target board/release, cave places, hooks, stock symbols
    entry.s         # Minimal H8SX trampoline preserving caller registers and CCR
    feature.c       # Original freestanding C99 logic (no .data/.bss/libgcc)
    feature.h
    test_host.c     # Fast host C unit tests for pure logic
    test_sim.s      # H8SX CPU simulator harness (h8300-elf-run)
    bench-card.md   # Step-by-step on-radio verification checklist
```

## Non-redistribution & allocation rules

- Never commit Yaesu firmware (`.zip`, `.sfl`, `.dat`, `.bin`), manuals, disassembly, Ghidra projects, or decompiled C exports.
- Check [`fventuri/891flash`](https://github.com/fventuri/891flash)'s flash-cave, scratch-RAM, and FRAM ledgers before choosing addresses so patches remain stackable.
- When publishing stackable `891flash` `.patch.json` artifacts, include short `expect` byte preconditions on hooks (matching `891flash`'s stacking convention) and omit `result_sha256` if the patch is meant to be stacked.
