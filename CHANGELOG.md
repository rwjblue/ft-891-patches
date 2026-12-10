# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Initial repository scaffold, offline CI (`mise run check`), public-file guard, and patch-idea issue template.
- Self-contained `patch.toml` → `891flash` JSON compiler (`mise run build-patch`), upstream flash-cave/RAM/FRAM collision checker (`tools/check_allocations.py`), host C unit test runner (`mise run test-c`), and H8SX CPU simulator harness (`mise -E h8 -E sim run test-sim`) ([#7](https://github.com/rwjblue/ft-891-patches/pull/7)).
- First firmware patch `patches/ssb-bfo-shortcut` (`[F]` + `[CLAR]` shortcut to menu `11-07 SSB BFO`, MAIN `01-10`, 184 B cave at `0x40000`, 0 B RAM, 0 B FRAM) with host C unit tests, H8SX CPU simulator tests, and hardware bench card ([#8](https://github.com/rwjblue/ft-891-patches/pull/8), addresses [#2](https://github.com/rwjblue/ft-891-patches/issues/2)).
- Patch completeness verifier & H8SX static disassembly auditor (`tools/verify_patches.py`, `mise -E h8 run verify-patches`, `mise -E h8 -E sim run verify-all`) checking required companion files, catalog sync, cave branch-range bounds, declared call targets, hook encodings, and known simulator hazard opcodes, plus `mise run new-patch` (`tools/new_patch.py`) scaffolder for free cave/RAM/FRAM allocations ([#11](https://github.com/rwjblue/ft-891-patches/pull/11)).
- Cached `H8SX Build & Sim (ubuntu-latest)` GitHub Actions CI job running H8SX linking, static disassembly audits, the simulator gate, and every `patches/*/test_sim.s` suite on every push and pull request ([#12](https://github.com/rwjblue/ft-891-patches/pull/12)).

### Changed

- Evolved `patches/ssb-bfo-shortcut` into `patches/menu-favorites`: 3 on-radio customizable shortcuts (`[F]` + `[A]`/`[B]`/`[C]`) supporting both numbered menu items (`01-01`–`18-03`) and F-LIST functions (`0`–`42`), persisted in 4 B of external FRAM (`0x5800`–`0x5803`) and 6 B of MAIN RAM (`0xFF9000`–`0xFF9005`), leaving `[CLAR]` and `[F]` + `[CLAR]` untouched for RIT/XIT and future soft-key paging ([#10](https://github.com/rwjblue/ft-891-patches/pull/10), addresses [#2](https://github.com/rwjblue/ft-891-patches/issues/2), [#4](https://github.com/rwjblue/ft-891-patches/issues/4)).

### Fixed

- Require explicit `size` on `[[target.*.place]]` entries during allocation overlap checks (instead of silently falling back to 1 byte) and detect cross-patch flash hook/edit overlaps ([#9](https://github.com/rwjblue/ft-891-patches/pull/9)).
