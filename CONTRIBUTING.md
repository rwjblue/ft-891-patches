# Contributing

This repository holds original freestanding C and H8SX assembly patch source, automated host and CPU-simulator tests, bench checklists, and the patch wishlist for the Yaesu FT-891. Once a general-interest patch is hardware-verified, the goal is to upstream it as a pull request to [`fventuri/891flash`](https://github.com/fventuri/891flash).

For the full end-to-end lifecycle from reverse engineering to flashing, see [`ft-891-firmware-study/docs/patch-workflow.md`](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/patch-workflow.md).

## Setup

Use Git, [mise](https://mise.jdx.dev/) and a host C compiler. Run commands from the root of this checkout.

```sh
mise trust
mise install
mise run setup
mise run check
```

`mise run check` runs Node TypeScript checks and unit tests (`mise run test-node`), all `patches/*/test_host.c` host C unit tests (`mise run test-c`), patch structure and catalog checks (`tools/verify-patches.ts --structure-only`), cave/RAM/FRAM/hook collision checks against [`data/upstream-allocations.toml`](data/upstream-allocations.toml), and `tools/check-public-files.ts` completely offline with no Yaesu firmware or radio required.

To start a new patch with automatically chosen non-overlapping cave/RAM/FRAM addresses and working host + simulator test templates:

```sh
mise run new-patch my-feature --ram-bytes 4 --fram-bytes 4
```

Add a link to `my-feature/README.md` in the operator section of the [catalog](patches/README.md). If your patch adds a Group `19` (`menu-bus`) setting (`[[menu_items]]`, see [docs/menu-bus.md](docs/menu-bus.md)) or extends/modifies a stock FT-891 menu (`01-01`–`18-03`), declare it in `patch.toml` (`[[menu_items]]` or `[[stock_menu_items]]`) and include `<!-- menu-settings:start -->` / `<!-- menu-settings:end -->` markers in the patch's `README.md`.

After adding a spec or changing its footprint, dependencies, targets, or menu declarations, regenerate the catalog and per-patch menu docs:

```sh
mise exec -- node tools/gen-catalog.ts
mise run check
```

Edit the prose, not the marked generated blocks (`<!-- catalog:start -->` and `<!-- menu-settings:start -->`). `node tools/gen-catalog.ts --check` (run inside `mise run check`) and [the docs tests](tests/docs.test.ts) check relative file links and fail if `patches/README.md` or any menu-declaring patch `README.md` drifts from `patch.toml`. Check the selected ranges against the current [upstream ledgers](https://github.com/fventuri/891flash/blob/main/docs/CAVE_ALLOCATION.md) too: the offline checker only knows the local snapshot.

### Optional H8SX cross-toolchain and CPU simulator

The [study](https://github.com/rwjblue/ft-891-firmware-study) supplies the MIT `h8sx_elf_run` CPU simulator. Clone it next to this repo if needed, or export `FT891_STUDY_DIR` pointing to an existing study root. The runner builds with the host C compiler. You don't need Ghidra, GNU GDB or firmware for these checks:

```sh
git clone https://github.com/rwjblue/ft-891-firmware-study.git ../ft-891-firmware-study
mise -E h8 install
mise -E h8 run verify-all
```

`verify-all` runs the full offline check, links and audits the H8 builds, then runs CPU harnesses. A patch name narrows only the H8 steps. `mise run test-c` always runs **all** host tests. If a spec compiles C and `h8300-linux-gnu-gcc` is missing, build the compiler image once with `docker build -t ft891-h8-cc:16.2.1 - < tools/h8cc.Containerfile` and pass `--gcc-image ft891-h8-cc:16.2.1` to the H8 commands.

## Build one patch

Use a fresh private output directory. The default JSON omits stock bytes. For a local stack supply the [decoded stock images](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/sources.md#decoding-local-main-panel-and-dsp-images), **one per target**. Here `MAIN` and `PANEL` name the two private files.

```sh
OUT=$(mktemp -d)
mise -E h8 run build-patch patches/key-bus/patch.toml --out "$OUT/public.patch.json"
mise -E h8 run build-patch patches/key-bus/patch.toml \
  --image "$MAIN" --stackable --out "$OUT/key-bus.patch.json"
mise -E h8 run build-patch patches/dual-tx-meter/patch.toml \
  --image "$MAIN" --image "$PANEL" --stackable --out "$OUT/dual-tx-meter.patch.json"
```

`--image` checks stock and adds byte preconditions (`expect`). `--stackable` omits the standalone result hash; without images, all preconditions must already be known. Build required patches separately and select them together. For an ordinary single-patch verification build omit `--stackable`, not the stock input.

## Dual-MCU acceptance tests (running locally requires your own stock firmware)

Every patch needs a `test-acceptance.ts` suite. Once a patch passes `verify-all`, you can run full-firmware behavioral acceptance tests (`patches/<name>/test-acceptance.ts` and `tests/acceptance/test-*.ts`) on `ft-891-firmware-study`'s dual-MCU simulator (`RadioSim`) using `tools/acceptance.ts`'s `RadioTestCase` harness (`tap`, `hold`, `chord`, `longHold`, `turnMulti`, `ptt`, `cat`, `powerCycle`, `waitUntil`, plus `assertSoftkeys`, `assertSubLine`, `assertToast`, `assertInMenu`, `assertDualTxMeter`, `assertFram`, `assertLcdChanged`):

```sh
mise -E h8 run test-acceptance --zip /path/to/FT-891_Firmware_Update_2022_12.zip
# Or filter to one patch:
FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance softkey-pages
```

For the Recommended Pack and community-patch tests, [set up the pinned `rwjblue/891flash` checkout](README.md#include-the-community-patches) first. To repin, update `revision` and the `[patches.*]` `version` and `sha256` values in [data/891flash.toml](data/891flash.toml), recheck the upstream allocation ledger, verify the pin with `mise exec -- node tools/acceptance.ts --verify-flash-pin --flash-dir ...`, and run both full acceptance and `bench-kit` against that revision. The tools accept a checkout or its `patches/` directory. An explicit `--flash-dir` takes precedence over `FT891_FLASH_DIR`; neither falls back to another source on failure.

Each patch stack cold-boots once and restores from an in-memory board snapshot before every test method for fast, isolated runs, and multi-suite runs execute across CPU cores in parallel by default (`--jobs auto` / `-j 1` to serialize). Default `mise run check` never requires Yaesu firmware (it runs offline harness tests in `tests/acceptance-harness.test.ts` instead).

### Rendering documentation screenshots for visual patches

Visual patch READMEs embed deterministic monochrome FT-891 LCD PNGs under `docs/screenshots/<slug>.png` rendered directly from real `RadioSim` framebuffers (`@rwjblue/ft891-sim/testing`). Add a `testDocScreenshot*` method to the patch's `test-acceptance.ts` using `this.captureScreenshot("<slug>")` or `this.captureScreenshotStrip("<slug>", frames)`, then regenerate with your local stock firmware archive:

```sh
# Regenerate all visual patch screenshots:
FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run screenshots
# Or regenerate a single patch:
FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run screenshots swr-hold
```

During normal acceptance runs (`test-acceptance` and CI), `captureScreenshot` / `captureScreenshotStrip` validate that every framebuffer is a non-empty 960-byte LCD capture without writing any files to disk.

CI requires Dual-MCU Acceptance on pushes to `main`, manual runs, and same-repository PRs outside the [docs and changelog allowlist](tools/ci-acceptance-scope.ts). If the `FT891_APP_CLIENT_ID` variable or `FT891_APP_PRIVATE_KEY` secret is unavailable, those runs fail. Fork PRs skip acceptance because the stock firmware is private. The offline checks and H8SX simulator still run on all PRs.

### Run acceptance on a reviewed fork PR

From a trusted checkout of this repository, sign in to GitHub CLI with write access and run:

```sh
mise run test-pr 172
```

Check the displayed commit against the revision you reviewed before confirming. **The PR code can read the private firmware and publish it in logs or over the network.** Review the whole change, including test and build code. Never run the task from the contributor’s checkout.

The task dispatches [Test reviewed PR](.github/workflows/test-pr.yml) on `main`. If the PR has closed or moved before validation, the run stops. Otherwise both acceptance shards use the pinned head, not a merge commit. The workflow posts a link on the PR and updates that comment with the result. New pushes need another invocation. The fixture token is confined to the download step, and only separate jobs running trusted code can write PR comments.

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
    test_sim.s      # H8SX CPU simulator harness (study’s h8sx_elf_run)
    test-acceptance.ts  # Required dual-MCU acceptance tests (RadioTestCase)
    bench-card.md   # Step-by-step on-radio verification checklist
```

## Non-redistribution & allocation rules

- Never commit Yaesu firmware (`.zip`, `.sfl`, `.dat`, `.bin`), manuals, disassembly, Ghidra projects, or decompiled C exports.
- Check [`fventuri/891flash`](https://github.com/fventuri/891flash)'s flash-cave, scratch-RAM, and FRAM ledgers before choosing addresses so patches remain stackable.
- Keep `build-patch --image` and `--stackable` outputs outside every Git/jj checkout. Choose a fresh output path or explicitly pass `--overwrite` to replace a previous build.
- Do not publish either private form of JSON here. Submit original sources, specs and tests. The [891flash patch format](https://github.com/fventuri/891flash/blob/main/docs/CREATING_A_PATCH.md) describes the upstream preconditions separately.

## Changelog

See the [reconciliation report](docs/changelog-reconciliation.md) to trace an older entry to its dated note.

The [dated TOML notes](changelog/) are the source of truth. Don’t edit
[CHANGELOG.md](CHANGELOG.md) or [CHANGELOG.development.md](CHANGELOG.development.md)
by hand. Both are public. The project ships from `main` without versioned releases.

Keep **one note per feature, audience and day**. Check both repos first.
If you add a feature and fix it later that day, update the original `Added`
note with the final behavior and keep the relevant links. Use today’s date and
a stable lowercase slug, e.g. `changelog/2026-12-12/softkey-pages.toml`:

```toml
audience = "operator"
section = "Added"
summary = "Check P1 or P2 on receive to see the active soft-key page."
mods = ["softkey-pages"]
```

- **operator**: what to choose, install, change or check. Include upgrade steps
  and simulator-only limits where relevant. Set `mods` to exact [catalog IDs](https://github.com/rwjblue/ft-891-firmware-study/blob/main/sim/web/catalog.js),
  `["*"]` for everyone, or `[]` for operator advice outside the Version Decoder.
- **developer**: meaningful findings, tooling or testing milestones, not routine
  housekeeping. `mods` is optional. Even with mod IDs, these notes never enter
  the decoder. Use a separate slug (e.g. `softkey-pages-tests.toml`) if a change
  has a distinct outcome for each audience.
- Choose `Added`, `Changed` or `Fixed`. Write a one-line summary. Put optional
  HTTPS references in `links = ["https://…"]`. Patches owns radio behavior;
  the study owns the website, simulator and flasher. Don’t repeat a change
  just because the site bundled it.

`mise run changelog` validates both audiences and prints operator notes.
Use `--developer` for development notes, `--all` for both, or `--write` to
regenerate both Markdown files locally. The [nightly workflow](.github/workflows/changelog.yml)
pushes only those two files to `main` when they change. It uses the built-in
Actions token and never force-pushes.

When renaming a mod, list its old IDs in the new `patch.toml` as
`aliases = ["old-name"]`. The patch JSON carries the aliases for consumers and
old changelog entries keep their original IDs. Aliases cannot shadow another ID
or select a second patch. Use only the new ID for dependencies and new notes.

Use the directory name beside `patch.toml` or a pinned community ID from `[patches.*]` in [data/891flash.toml](data/891flash.toml) (without the `ft891_` prefix). The [study](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/build-version-spec.md#changelog-inputs) checks the final list against the shipping catalog. For the first operator-facing change, send the study maintainer the merged revision, mod ID and expected summary to verify with the matching bundle. Don’t generate an index or update a site pin for routine notes.
