# FT-891 patches

Original freestanding C and H8SX assembly firmware patches — and an open patch wishlist — for the **Yaesu FT-891** amateur radio transceiver (December 2022 stock firmware: **MAIN `01-10`**, **PANEL/LCD `01-01`**, and **DSP `02-05`**), built to target [`fventuri/891flash`](https://github.com/fventuri/891flash).

*Public/private boundary:* No Yaesu firmware, manuals, graphics, disassembly, or decompiled C are distributed here, and this repo never flashes a radio. Want ready-to-flash mods today (voltmeter, per-mode soft keys, band up/down, IF-SHIFT preserve, DSP-FFT scope, etc.)? Go straight to **[fventuri/891flash](https://github.com/fventuri/891flash)**.

## How the three repos connect

1. **Map & study stock firmware:** [rwjblue/ft-891-firmware-study](https://github.com/rwjblue/ft-891-firmware-study) — checked-in address maps (`data/map/`), Ghidra tooling, H8SX CPU simulator, and the `patch.toml` → `891flash` JSON compiler.
2. **Author, test & track patches (this repo):** `rwjblue/ft-891-patches` — checked-in original C/assembly patch source, host unit tests, H8SX CPU simulator tests, bench checklists, and the community [patch wishlist](https://github.com/rwjblue/ft-891-patches/issues?q=is%3Aissue+is%3Aopen+label%3Awishlist).
3. **Upstream ready patches for flashing:** [fventuri/891flash](https://github.com/fventuri/891flash) — once a general-interest patch is verified on real hardware, the intention is to submit it upstream as a pull request to `fventuri/891flash` (along with its flash-cave, scratch-RAM, and FRAM ledger rows) so FT-891 owners can flash and stack mods from one place.

See [Patch development workflow](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/patch-workflow.md) for the full 7-step lifecycle from firmware mapping to bench testing.

## Propose a patch idea

Have an FT-891 quirk you want fixed or a quality-of-life feature you wish existed?

- Browse the current **[wishlist issues](https://github.com/rwjblue/ft-891-patches/issues?q=is%3Aissue+is%3Aopen+label%3Awishlist)** to see what is already tracked.
- Open a **[new patch idea issue](https://github.com/rwjblue/ft-891-patches/issues/new?template=patch-idea.md)** describing what feels painful on stock firmware and how you'd like it to behave.

## Local checks and toolchain

Install [mise](https://mise.jdx.dev/) and run the offline checks (no Yaesu firmware or radio needed):

```sh
mise trust
mise install
mise run check                       # Python tests, host C tests, structure & allocation checks, ruff, public-file check
mise run new-patch my-feature        # Scaffold patches/my-feature/ with free cave/RAM/FRAM allocations
```

To assemble/link H8SX patches, run static disassembly safety audits, and run CPU simulator tests locally (shares the same `mise` cache as `891flash` and `ft-891-firmware-study`):

```sh
mise -E h8 -E sim install
mise -E h8 -E sim run verify-all     # Full check + H8SX link/disassembly audit + CPU simulator tests
mise -E h8 run build-patch patches/<name>/patch.toml --stackable --out /tmp/<name>.patch.json
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the per-patch directory layout, H8 GCC container setup, simulator testing, and cave/RAM/FRAM allocation hygiene.

## Changelog & license

- [Changelog](CHANGELOG.md)
- [MIT license](LICENSE) for original code and documentation. Not affiliated with Yaesu.
