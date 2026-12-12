# FT-891 patches

commit-message-default: auto

## Verification and CI

- Run `mise run check` before committing or opening a PR. Default checks and tests must pass offline without Yaesu firmware or a radio.

## Public-file and non-redistribution rules

- Commit original C/assembly patch source, `patch.toml` specs, tests, bench cards, and docs only. Never commit Yaesu firmware (`.zip`, `.sfl`, `.dat`, `.bin`), manual PDFs or verbatim manual text, disassembly listings, Ghidra projects (`.gpr`/`.rep`), or decompiled C exports.
- `tools/check_public_files.py` runs inside `mise run check` and rejects `private/`, `work/`, `build/`, any `decomp/` directory, `*.rep`, and binary/vendor extensions.
- Keep patches small and original (hook stock addresses and call stock routines by address rather than lifting/copying stock routines or tables from private decompilation).

## Allocation and upstreaming hygiene

- Coordinate flash caves, scratch RAM, and external FRAM allocations against [`fventuri/891flash`](https://github.com/fventuri/891flash) (`docs/cave_main.tsv`, `docs/cave_panel.tsv`, `docs/ram_main.tsv`, `docs/fram.tsv`) before picking addresses so patches stack cleanly.
- Use [rwjblue/ft-891-firmware-study](https://github.com/rwjblue/ft-891-firmware-study) for firmware maps, H8SX simulation, and `build-patch` (`docs/patch-workflow.md`). Never flash a radio from this repo; apply and flash via `891flash`.

## Changelog

- This repository does not cut versioned releases and does **not** use an `[Unreleased]` section in [`CHANGELOG.md`](CHANGELOG.md).
- Add entries directly under today's `## YYYY-MM-DD` heading (`### Added`, `### Changed`, `### Fixed`), creating the date heading at the top of `CHANGELOG.md` if it does not exist yet. Keep entries concise and scoped to meaningful patch additions/changes, tooling updates, or docs updates.
- Always backtick the exact patch ID (for example `` `atas-tune` `` or `` `patches/atas-tune` ``) in `CHANGELOG.md` bullets so the `ft891.n1rwj.com/flash.html` Version Decoder (`build_changelog_index.py` in `ft-891-firmware-study`) can attribute changes accurately for "What's new for me?".
- If a follow-up change supersedes or replaces an earlier entry from the same day, coalesce them into a single entry describing the resulting state (linking both PRs if helpful).
