# Changelog

This repository tracks FT-891 firmware patches and tooling directly on `main` without versioned releases. Entries are grouped under reverse-chronological `YYYY-MM-DD` headings rather than an `Unreleased` section.

## 2026-12-11

### Added

- Add `patches/band-filters`: preserves per-band and per-VFO IF WIDTH (normal & narrow), IF SHIFT, DNR on/off and level, CONTOUR, MANUAL NOTCH/DNF, CW APF, and Clarifier on/off across all 6 modes (SSB, CW, RTTY, DATA, AM, FM) on band changes, `[A/B]` swaps, and memory/QMB recalls by replacing MAIN `filter_reset` (`0x00324a`) with a 2-byte `rts` (0 B cave, 0 B RAM, 0 B FRAM, `conflicts = ["ifshift-preserve"]`, addresses [#6](https://github.com/rwjblue/ft-891-patches/issues/6)).

### Changed

- Audit and refresh all patch READMEs (`key-bus`, `menu-favorites`, `softkey-pages`, `idle-multi`, `dual-tx-meter`, `band-filters`), `patches/README.md`, and root `README.md` to be standalone and operator-first (removing `#X` issue references from patch docs), add pixel-accurate 160×48 LCD mockups for all visual patches (`docs/mockups/{key-bus,menu-favorites,softkey-pages,idle-multi}.png`), and upgrade `docs/mockups/dual-tx-meter.png` to the same crisp 2×-subgrid renderer.
- Extend `patches/key-bus` with a 2.0 s normal-screen `[F]` Menu long-hold (`0xFF9016`, 1 B RAM), 250 ms peek-and-cancel release suppression (keeping quick-tap `< 250 ms` `F-LIST` stock), and an 8-slot erased `f_preview` callback table (`0x40280`–`0x4029f`, hooked at `0x022f62`); wire live Shift-layer previews into `menu-favorites` (159 globally unique, `F-LIST`-disjoint 3-char menu mnemonics + full `F-LIST` reference auto-generated from `patches/menu-favorites/shift-labels.toml` via `tools/gen_menu_labels.py` into `menu_abbr_table.s`, `menu_abbr_table.h`, and `menu-abbreviations.md`, verified in CI), `softkey-pages` (inverted `PG1`/`PG2` above `[CLAR]`), and `idle-multi` (`MLT:<Dial 2>` on Page 4), plus `.rodata` boundary isolation in `tools/patchbuild.py` and `tools/verify_patches.py` ([#21](https://github.com/rwjblue/ft-891-patches/pull/21), [#22](https://github.com/rwjblue/ft-891-patches/pull/22)).

### Fixed

- Fix `patches/idle-multi` menu-dial toast label offset (`menu_labels + 15` instead of `+ 6`) so live menu toasts display the 20-char item title rather than the group prefix.

## 2026-12-10

### Added

- Add `patches/dual-tx-meter`: simultaneous dual TX meters on the operating screen for MAIN `01-10` + PANEL `01-01` (MAIN `0x41100` 148 B + `0x022f94` hook, PANEL `0x10000` 200 B + `0x0024c6` hook, 0 B RAM, 0 B FRAM), carrying 2 bytes in unused `0x20` payload offsets `168..169` (`0xff253c`–`0xff253d` → `0xff2a03`–`0xff2a04`) with smart auto-pairing (`PO`↔`SWR`, `ALC`→`PO`, `COMP`→`ALC`, `ID`→`PO`) and Page 4 framed rendering that stacks cleanly with `voltmeter` and all `key-bus` patches (addresses [#5](https://github.com/rwjblue/ft-891-patches/issues/5)).
- Add `patches/softkey-pages`: two-page `[A]`/`[B]`/`[C]` soft-key toggle on `[F]` + `[CLAR]` for MAIN `01-10` (`requires = ["key-bus"]`, `conflicts = ["modekeys"]`, `0x40f00`, 476 B cave, 10 B RAM at `0xFF900c`–`0xFF9015`, 8 B FRAM at `0x5807`–`0x580e`), leaving plain `[CLAR]` untouched for RIT/XIT ([#18](https://github.com/rwjblue/ft-891-patches/pull/18), addresses [#1](https://github.com/rwjblue/ft-891-patches/issues/1)).
- Add `patches/idle-multi`: two-dial idle and shifted (`[F]` + turn) MULTI knob patch for MAIN `01-10` (`requires = ["key-bus"]`, `0x40900`, 1476 B cave, 6 B RAM at `0xFF9006`–`0xFF900b`, 3 B FRAM at `0x5804`–`0x5806`) supporting both adjustable `F-LIST` functions and editable numbered Menu items (e.g., `16-01 HF SSB PWR`) with live operating-screen toasts and on-radio binding via long-hold `MULTI` (Dial 1) and `[F]` + push `MULTI` (Dial 2) ([#16](https://github.com/rwjblue/ft-891-patches/pull/16), addresses [#3](https://github.com/rwjblue/ft-891-patches/issues/3)).
- Add `patches/key-bus`: shared 32-key dispatch bus for MAIN `01-10` (0 B RAM, 0 B FRAM, 432 B cave at `0x40280`, 640 B reserved erased pointer tables at `0x40000`–`0x4027f` for `press`, `short_release`, `long_hold`, `multi_press`, and `[F]`-chord) so composable feature patches stack cleanly without touching stock key-dispatch ROM, and migrate `patches/menu-favorites` onto `key-bus` slots `2`/`3`/`5` (`0x40500`, 804 B) ([#15](https://github.com/rwjblue/ft-891-patches/pull/15)).
- Pointer-table (`[[target.*.ptr]]`), reserved erased slot-table (`[[allocations.main_slots]]` / `[[allocations.panel_slots]]`), and patch dependency (`id` / `requires` / `conflicts`) support across `tools/patchbuild.py`, `tools/check_allocations.py`, `tools/verify_patches.py`, and `tools/new_patch.py` so composable patches can attach to shared erased vector buses without touching stock key-dispatch ROM ([#14](https://github.com/rwjblue/ft-891-patches/pull/14), [#17](https://github.com/rwjblue/ft-891-patches/pull/17)).
- Cached `H8SX Build & Sim (ubuntu-latest)` GitHub Actions CI job running H8SX linking, static disassembly audits, the simulator gate, and every `patches/*/test_sim.s` suite on every push and pull request ([#12](https://github.com/rwjblue/ft-891-patches/pull/12)).
- Patch completeness verifier & H8SX static disassembly auditor (`tools/verify_patches.py`, `mise -E h8 run verify-patches`, `mise -E h8 -E sim run verify-all`) checking required companion files, catalog sync, cave branch-range bounds, declared call targets, hook encodings, and known simulator hazard opcodes, plus `mise run new-patch` (`tools/new_patch.py`) scaffolder for free cave/RAM/FRAM allocations ([#11](https://github.com/rwjblue/ft-891-patches/pull/11)).
- Add `patches/menu-favorites`: 3 on-radio customizable shortcuts (`[F]` + `[A]`/`[B]`/`[C]`) for MAIN `01-10` supporting both numbered menu items (`01-01`–`18-03`) and F-LIST functions (`0`–`42`), persisted in 4 B of external FRAM (`0x5800`–`0x5803`) and 6 B of MAIN RAM (`0xFF9000`–`0xFF9005`), with host C unit tests, H8SX CPU simulator tests, and hardware bench card, leaving `[CLAR]` and `[F]` + `[CLAR]` untouched for RIT/XIT and future soft-key paging ([#8](https://github.com/rwjblue/ft-891-patches/pull/8), [#10](https://github.com/rwjblue/ft-891-patches/pull/10), addresses [#2](https://github.com/rwjblue/ft-891-patches/issues/2), [#4](https://github.com/rwjblue/ft-891-patches/issues/4)).
- Self-contained `patch.toml` → `891flash` JSON compiler (`mise run build-patch`), upstream flash-cave/RAM/FRAM collision checker (`tools/check_allocations.py`), host C unit test runner (`mise run test-c`), and H8SX CPU simulator harness (`mise -E h8 -E sim run test-sim`) ([#7](https://github.com/rwjblue/ft-891-patches/pull/7)).
- Initial repository scaffold, offline CI (`mise run check`), public-file guard, and patch-idea issue template.

### Fixed

- Require explicit `size` on `[[target.*.place]]` entries during allocation overlap checks (instead of silently falling back to 1 byte) and detect cross-patch flash hook/edit overlaps ([#9](https://github.com/rwjblue/ft-891-patches/pull/9)).
