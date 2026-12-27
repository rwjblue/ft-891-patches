# FT-891 patches

commit-message-default: auto

## Verification and CI

- Run `mise run check` before committing or opening a PR. Default checks and tests must pass offline without Yaesu firmware or a radio.
- Declare Group `19` (`menu-bus`) settings in `[[menu_items]]` and modified stock FT-891 menus (`01-01`–`18-03`) in `[[stock_menu_items]]` inside `patches/<name>/patch.toml`, place `<!-- menu-settings:start -->` / `<!-- menu-settings:end -->` in the patch's `README.md`, and run `node tools/gen-catalog.ts` so `patches/README.md` and per-patch Menu Settings tables stay in sync (`node tools/gen-catalog.ts --check` enforces this in `mise run check`).
- For visual patches (or changes to LCD rendering), add or update a `testDocScreenshot*` method in `patches/<slug>/test-acceptance.ts` calling `this.captureScreenshot(...)` or `this.captureScreenshotStrip(...)` and regenerate `docs/screenshots/<slug>.png` via `FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run screenshots <slug>` (omit `<slug>` to regenerate all screenshots). Normal acceptance runs validate framebuffers without writing to disk.

## Public-file and non-redistribution rules

- Commit original C/assembly patch source, `patch.toml` specs, tests, bench cards, and docs only. Never commit Yaesu firmware (`.zip`, `.sfl`, `.dat`, `.bin`), manual PDFs or verbatim manual text, disassembly listings, Ghidra projects (`.gpr`/`.rep`), or decompiled C exports.
- `tools/check-public-files.ts` runs inside `mise run check` and rejects `private/`, `work/`, `build/`, any `decomp/` directory, `*.rep`, and binary/vendor extensions.
- Keep patches small and original (hook stock addresses and call stock routines by address rather than lifting/copying stock routines or tables from private decompilation).

## Shared helpers (`include/`)

- Check top-level `include/` before writing RX/TX safety guards, toast or sub-line overlays, live Menu helpers, TX-bus probes, mode/power resolution, or SWR math.
- When non-trivial assembly macros/tables or C99 host-model helpers are needed by two or more patches, hoist them into `include/<name>.inc` and `include/<name>.h` rather than copy-pasting. `tools/patchbuild.ts`, `tools/simrun.ts`, and `mise/tasks/test-c` pass `-I <repo_root>`, so `.include "include/<name>.inc"` and `#include "include/<name>.h"` work out of the box.
- Keep patches independently installable at runtime: use source-level includes instead of adding runtime `requires` solely to share helper code.
- Keep stock ROM/RAM addresses in each patch's `[target.*.symbols]` (never hardcode raw addresses with `.equ` in `include/`), and never place shared folders under `patches/` (`tools/verify-patches.ts` treats every `patches/*` directory as a patch).

## Allocation and upstreaming hygiene

- Coordinate flash caves, scratch RAM, and external FRAM allocations against [`fventuri/891flash`](https://github.com/fventuri/891flash) (`docs/cave_main.tsv`, `docs/cave_panel.tsv`, `docs/ram_main.tsv`, `docs/fram.tsv`) before picking addresses so patches stack cleanly.
- Use [rwjblue/ft-891-firmware-study](https://github.com/rwjblue/ft-891-firmware-study) for firmware maps, H8SX simulation, and `build-patch` (`docs/patch-workflow.md`). Never flash a radio from this repo; apply and flash via `891flash`.

## Getting a mod onto the website

A merge here does not update ft891.n1rwj.com. A patch merge does not require a
corresponding website PR. By default, leave merged changes for an explicitly
requested publication batch in `ft-891-firmware-study` rather than opening a
publication PR for each patch.

Follow the study's
[patch-to-site checklist](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/publishing-mods.md)
when creating a mod, changing its controls or dependencies, or publishing a
bundle. Include the catalog ID in the operator note when the matching web
update will ship. Keep simulator fixtures separate from installable patches.
Verify the deployed bundle, guides and decoder before calling it published.

## Hotkey-binding policy

- Everything from `F-LIST` (including `MODS` pages and tools) and the numbered Menu (including all `19-xx` Menu Bus items) should be bindable to every hotkey surface — plain `A`/`B`/`C` (`softkey-pages`), `F+A`/`F+B`/`F+C` (`menu-favorites`), and `F+MULTI` (`shift-multi`) — unless genuinely technically impossible. Do not add overly conservative UX or safety exclusions at bind time; TX/RX and mode guards belong at invocation time in the owning tool or bus.
- The only genuine technical exclusions are:
  1. Momentary press-and-hold `F-LIST` functions (`MOX` 18, `TXW` 19, `ATAS UP` 41, `ATAS DN` 42) cannot run on Shift chords (`F+A/B/C`, `F+MULTI`) because Shift chords lack a paired key-release event; plain `A`/`B`/`C` supports all 43 stock `F-LIST` functions.
  2. Non-rotary items (`MODS` tools other than `TOOL:PWR`, `PAGE:MODS`, non-adjustable `F-LIST`, stock browse-only Menu `17-01`–`18-03`, and read-only Menu `19-xx`) cannot be stepped by turning `MULTI` (`F+turn MULTI` must stay a safe no-op and never key TX); they remain bindable to `F+MULTI` and invoke via `F+push MULTI` on RX.
  3. Uninstalled providers render `N/A` and stay inert until reinstalled or rebound.
- New `MODS` tools should declare `assignable = true` and handle `SHORTCUT` (`r0l == 8`) by default unless genuinely technically impossible, and `menu-favorites` / `shift-multi` must support `MODS` shortcuts even when `softkey-pages` is not installed.

## Changelog

- Follow [Contributing](CONTRIBUTING.md#changelog). Edit only `changelog/YYYY-MM-DD/descriptive-slug.toml`. Fold same-day fixes into one note per feature and audience, keeping relevant links. Both Markdown logs are generated.
- Use `audience = "operator"` for changes to choosing, installing or using firmware and specify `mods` (catalog IDs, `["*"]` for everyone, `[]` outside the decoder). Use `audience = "developer"` for meaningful research or tooling changes. Skip housekeeping. Both logs are public.
- Run `mise run changelog --all` to validate and review both audiences.
