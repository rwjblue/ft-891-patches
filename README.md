# FT-891 patches

Original freestanding C and H8SX assembly firmware patches — and an open patch wishlist — for the **Yaesu FT-891** amateur radio transceiver (December 2022 stock firmware: **MAIN `01-10`**, **PANEL/LCD `01-01`**, and **DSP `02-05`**), built to target [`fventuri/891flash`](https://github.com/fventuri/891flash).

*Public/private boundary:* No Yaesu firmware, manuals, graphics, disassembly, or decompiled C are distributed here, and this repo never flashes a radio. Want ready-to-flash mods today (voltmeter, per-mode soft keys, band up/down, IF-SHIFT preserve, DSP-FFT scope, etc.)? Go straight to **[fventuri/891flash](https://github.com/fventuri/891flash)**.

## How the three repos connect

1. **Map & study stock firmware:** [rwjblue/ft-891-firmware-study](https://github.com/rwjblue/ft-891-firmware-study) — checked-in address maps (`data/map/`), Ghidra tooling, H8SX CPU simulator, and the `patch.toml` → `891flash` JSON compiler.
2. **Author, test & track patches (this repo):** `rwjblue/ft-891-patches` — checked-in original C/assembly patch source, host unit tests, H8SX CPU simulator tests, bench checklists, and the community [patch wishlist](https://github.com/rwjblue/ft-891-patches/issues?q=is%3Aissue+is%3Aopen+label%3Awishlist).
3. **Upstream ready patches for flashing:** [fventuri/891flash](https://github.com/fventuri/891flash) — once a general-interest patch is verified on real hardware, the intention is to submit it upstream as a pull request to `fventuri/891flash` (along with its flash-cave, scratch-RAM, and FRAM ledger rows) so FT-891 owners can flash and stack mods from one place.

See [Patch development workflow](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/patch-workflow.md) for the full 7-step lifecycle from firmware mapping to bench testing.

## Available patches

See **[`patches/README.md`](patches/README.md)** for the full catalog, resource footprints, and stacking compatibility. Each patch folder includes an operator guide, LCD mockups where applicable, host & H8SX CPU simulator tests, and a hardware bench checklist:

- **[`key-bus`](patches/key-bus/README.md)** — Shared 32-key dispatch bus, 2 s `[F]` Menu hold, and live 250 ms `[F]`-Shift previews.
- **[`menu-favorites`](patches/menu-favorites/README.md)** — 3 on-radio customizable Menu & `F-LIST` shortcuts on `[F]` + `[A]`/`[B]`/`[C]` with live inverted Shift labels.
- **[`softkey-pages`](patches/softkey-pages/README.md)** — Two independent pages of `[A]`/`[B]`/`[C]` soft keys toggled on `[F]` + `[CLAR]` (leaving plain `[CLAR]` untouched).
- **[`idle-multi`](patches/idle-multi/README.md)** — Two customizable **MULTI** knob dials (idle fallback + shifted `[F]` + turn) supporting `F-LIST` and Menu items with live toasts.
- **[`dual-tx-meter`](patches/dual-tx-meter/README.md)** — Simultaneous dual TX meters on Page 4 (`PO`+`SWR`, `ALC`+`PO`, `COMP`+`ALC`, `ID`+`PO`), stacking cleanly with `voltmeter`.
- **[`band-filters`](patches/band-filters/README.md)** — Preserves all 6 modes' filters, DNR, CW APF, and per-band Clarifier across band changes and `[A/B]` swaps (`0 B` cave/RAM/FRAM).
- **[`data-wide-default`](patches/data-wide-default/README.md)** — Defaults `DATA-U` / `DATA-L` IF filter width to **3000 Hz** instead of 500 Hz for full FT8/JS8/VARA waterfalls while keeping `NAR` at 300 Hz (`0 B` cave/RAM/FRAM).
- **[`profiles`](patches/profiles/README.md)** — 4 on-radio user-recordable operating profiles (`P1:SSB`, `P2:CW`, `P3:FT8`, `P4:USR`) on `[F]` + `[QMB]` with a live Page 4 picker.
- **[`quick-tune`](patches/quick-tune/README.md)** — One-button **`[F]` + `[A/B]`** 5 W CW tune carrier from any mode with live SWR (auto-paired SWR+PO with `dual-tx-meter`), 10 s auto-stop, instant safety aborts, and 0 V DC coax bias.
- **[`atas-tune`](patches/atas-tune/README.md)** — Smart **ATAS-120A** tuning eliminating 40 m overshoot and 2-minute runaway cycles: `< 2.8:1` coarse capture, band-aware pulsed fine-tune (`20 ms` on 40 m / `40 ms` on 30 m–6 m) with 1-tap reverse step-back, and configurable FRAM-persisted SWR stop target on **`[F]` + `[V/M]`** (`1.5`/`1.8`/`2.0`/`MIN`/`1.3:1`).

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
mise -E h8 install
mise -E h8 run verify-all     # Full check + H8SX link/disassembly audit + MIT CPU simulator tests
mise -E h8 run build-patch patches/<name>/patch.toml --stackable --out /tmp/<name>.patch.json
```

Dual-MCU acceptance tests use your copy of Yaesu's December 2022 firmware `.ZIP` and a local [`ft-891-firmware-study`](https://github.com/rwjblue/ft-891-firmware-study) checkout for `RadioSim`.

For the full suite and Stage 2D, use [rwjblue/891flash at 4bde83403409](https://github.com/rwjblue/891flash/commit/4bde83403409bdc8af3edb7eaaded95ce8b5afbc), not the moving branch tip. CI fetches this commit. Both tools verify the three recommended files against [data/891flash.toml](data/891flash.toml), including when given a patches-only export. Set `FT891_FLASH_DIR` or pass `--flash-dir` to either command; without a configured or sibling checkout, the Recommended Pack tests and Stage 2D are omitted.

```sh
# In a fresh directory for the companion checkout:
export FT891_FLASH_DIR=/path/to/891flash
git init "$FT891_FLASH_DIR"
git -C "$FT891_FLASH_DIR" fetch --depth 1 https://github.com/rwjblue/891flash.git 4bde83403409bdc8af3edb7eaaded95ce8b5afbc
git -C "$FT891_FLASH_DIR" checkout --detach FETCH_HEAD

mise -E h8 run test-acceptance --zip /path/to/FT-891_Firmware_Update_2022_12.zip
mise -E h8 run test-acceptance --zip /path/to/FT-891_Firmware_Update_2022_12.zip menu-favorites

# Assemble a checksum-verified staged bench kit (outside any Git/jj repo) for 891flash
mise -E h8 run bench-kit --zip /path/to/FT-891_Firmware_Update_2022_12.zip --out-dir /tmp/ft891-bench-kit
```

Each kit candidate starts from stock, not the previous stage. Stage 2A offers separate two-byte `band-filters` and DATA width trials. Stage 2B separates the UI suite, Profiles, Quick Tune and ATAS; each of the last three includes only `key-bus` and the plugin under test. These are MAIN-only: leave PANEL untouched even on rollback. Stage 2C tests `dual-tx-meter` alone on both boards.

RadioSim boots every combination of complete MAIN and PANEL binaries emitted by the kit, including stock, and checks CAT, RX and both watchdogs. This does not test recovery from an interrupted write. Track physical trials in [#25](https://github.com/rwjblue/ft-891-patches/issues/25).

Stage 2D combines ten local patches with `voltmeter`, `bandupdown` and `quickdial_fine`. The pin includes fixes for [waitdefer](https://github.com/fventuri/891flash/issues/6) and [scope](https://github.com/fventuri/891flash/issues/7), but neither is in the pack. Before adding them, verify FC-50 WAIT handling at `0xFF241F` and test the relocated scope workspace with the full stack. The kit checks raw and decoded stock images from the ZIP, rejects incompatible stacks and lists per-image User MAT sums and board-specific recovery steps in `BENCH_COMMANDS.md`.

See [CONTRIBUTING.md](CONTRIBUTING.md) for the per-patch directory layout, H8 GCC container setup, simulator testing, and cave/RAM/FRAM allocation hygiene.

## Changelog & license

- [Changelog](CHANGELOG.md)
- [MIT license](LICENSE) for original code and documentation. Not affiliated with Yaesu.
