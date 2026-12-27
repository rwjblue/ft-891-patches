# Development changelog

Generated from [dated notes](changelog/). [How to contribute](CONTRIBUTING.md#changelog).

## 2026-12-26

### Added

- Bump `@rwjblue/ft891-sim` to `0.4.0`, add `RadioTestCase.captureScreenshot()` / `captureScreenshotStrip()` and `mise -E h8 run screenshots`, and replace hand-drawn `docs/mockups/` with real monochrome RadioSim LCD captures in `docs/screenshots/` across 25 visual patches.
- Added optional `[[stock_menu_items]]` schema in `patch.toml` (with stock menu range validation, derived `EX<GG><II>` CAT codes, and cross-patch conflict checks), extended `tools/gen-catalog.ts` to render the Modified stock menu items table and per-patch `<!-- menu-settings:start -->` README sections, and enforced menu-doc sync via `node tools/gen-catalog.ts --check` in `mise run check`. [#355](https://github.com/rwjblue/ft-891-patches/pull/355)

## 2026-12-25

### Added

- Added C674x functional-unit write-port structural hazard checking across CFG paths in `tools/c674x/audit.ts` (modeling `.L`/`.S`/`.M`/`.D` and `T1`/`T2` load write ports per TI SPRUFE8B) with unit tests covering both the `cessb` `0.2.2` and `cat-dvs-upload` `0.1.2` `INTSP` write-port collisions. [#328](https://github.com/rwjblue/ft-891-patches/issues/328)

## 2026-12-24

### Changed

- Ported the TMS320C674x micro-assembler, DSP `.dat`/`dat-l2` composer, static CFG/hazard auditor, and DSP patch test suites (`tests/c674x.test.ts` and `patches/*/test-dsp.test.ts`) to modular native Node 24 TypeScript under `tools/c674x/` while keeping `tools/c674x.py` intact for remaining Python callers.
- Ported the core offline build, static verification, allocation check, patch scaffolding, bench-kit, and sweep-fixture pipeline (`tools/patchbuild.ts`, `tools/verify-patches.ts`, `tools/check-allocations.ts`, `tools/new-patch.ts`, `tools/bench-kit.ts`, `tools/sweep-fixture.ts`) and their offline unit tests to native Node 24 TypeScript, retired `tools/new_patch.py`, and wired `mise` tasks and CI to invoke the TypeScript tools while retaining the remaining Python modules for unmigrated `simrun`/`acceptance` callers.
- Ported the `cat-dvs-upload` host CLI (`patches/cat-dvs-upload/dvs-upload.ts`) and the remaining standalone offline test suites (`tests/cat-dvs-upload.test.ts`, `tests/fk.test.ts`, `tests/mods-actions.test.ts`, `tests/panel-relay.test.ts`) to native Node 24 TypeScript, retired their Python test files, and retained `patches/cat-dvs-upload/dvs_upload.py` for unmigrated acceptance callers.
- Bootstrapped pinned Node 24.24.0 native TypeScript tooling (`mise run setup` and `mise run test-node`) and ported eight self-contained leaf and CI tools (`check-public-files`, `changelog`, `patch-changelog`, `gen-catalog`, `gen-menu-labels`, `ci-acceptance-scope`, `pr-acceptance`, and `nightly-contracts-issue`) and their unit tests from Python to TypeScript. [#310](https://github.com/rwjblue/ft-891-patches/pull/310)
- Ported the H8SX CPU simulation runner and stock-free contract verifier (`tools/simrun.ts`, `tools/sim-contracts.ts`, and `tests/sim-contracts.test.ts`) to native Node 24 TypeScript, invoking `cargo build` directly for Rust `h8sx-elf-run` and wiring `mise/tasks/test-sim`, `mise/tasks/verify-all`, and the H8SX Build & Sim CI job to Node.
- Built the native Node 24 TypeScript Dual-MCU Acceptance Harness (`tools/radiosim.ts`, `tools/acceptance.ts`, `tools/acceptance-contracts.ts`) powered by `ft891-sim-napi`, ported offline harness and contract unit tests (`tests/acceptance-harness.test.ts`, `tests/acceptance-contracts.test.ts`), wired dual-mode TypeScript + Python execution in `mise/tasks/test-acceptance` and CI, updated `verify-patches`/`new-patch` to support `test-acceptance.ts`, and migrated `patches/eco-dim` and `patches/idle-sleep` as pilot suites.
- Retired Python and Ruff completely from `ft-891-patches` (0 `.py` files remaining), porting `tools/cat-pty.ts` to a zero-Python POSIX C99 bridge, adding `tools/ci-helpers.ts` for GitHub Actions workflows, requiring `test-acceptance.ts` in `tools/verify-patches.ts`, and removing Python and Ruff from `mise.toml`, `mise.lock`, tasks, and CI.
- Switched `tools/simrun.py` to delegate `h8sx-elf-run` builds to `ft891study.elfsim`, replaced the inline C99 Phase 2 DSP probe in `tests/acceptance/test_dsp_idle_emu.py` with Rust `c674x-call` commands, ported `patches/panel-relay/wire.c` to Rust `wire.rs`, and added pinned `ft891-sim` provisioning and Cargo caching to CI workflows so `ft-891-patches` no longer depends on C99 sources under `sim/core/`. <https://github.com/rwjblue/ft891-sim>
- Ported dual-MCU acceptance suites (batch 1: `menu-favorites`, `build-version`, `s-meter-hold`, `key-bus`, `lifecycle-bus`, `tx-bus`, `display-bus`, and `swr-meter`) from Python `test_acceptance.py` to native Node 24 TypeScript `test-acceptance.ts`.
- Migrated Acceptance Batch 2 (`swr-sweep`, `swr-tone`, `swr-plot`, `swr-hold`, `swr-replay`, `data-wide-default`, `scratch-bus`, and `band-filters`) from Python `test_acceptance.py` to native TypeScript `test-acceptance.ts` suites on the `ft891-sim-napi` harness.
- Ported dual-MCU acceptance suites for `softkey-pages`, `function-pages`, `menu-bus`, `badge-bus`, and `cessb` from Python (`test_acceptance.py`) to native Node 24 TypeScript (`test-acceptance.ts`).
- Ported dual-MCU acceptance suites for `shift-multi`, `mode-select`, `profiles`, `band-badge`, `ctcss-lpf-sync`, and `band-key` from Python (`test_acceptance.py`) to native Node TypeScript (`test-acceptance.ts`), replacing the private ctypes dial call in `mode-select` with `sim.turnMainDial`.
- Ported dual-MCU acceptance test suites for `voice-memory-repeat`, `quick-tune`, `smart-quick-dial`, `vfo-dial-steps`, and `dual-tx-meter` from Python (`test_acceptance.py`) to native Node 24 TypeScript (`test-acceptance.ts`) on top of the TypeScript acceptance harness.
- Ported 7 per-patch dual-MCU acceptance suites (`cat-atas-tune`, `dynamic-power`, `us-60m-vfo`, `scope-auto-level`, `scope-band-switch`, `atas-tune`, `true-ipo`) from Python `test_acceptance.py` to native Node 24 TypeScript `test-acceptance.ts`.
- Ported 4 special-integration acceptance suites (`panel-relay`, `cw-decode`, `clar-xit`, `cat-dvs-upload`) from Python `test_acceptance.py` to native Node 24 TypeScript `test-acceptance.ts`, converting `patches/panel-relay/wire.rs` to a standalone Rust CLI RPC binary with zero Python/`ctypes` dependencies.
- Ported all 10 cross-patch and integration acceptance suites under `tests/acceptance/` (`test-dsp-idle-emu.ts`, `test-swr-session.ts`, `test-recommended-pack.ts`, `test-operator-controls.ts`, `test-swr-stop.ts`, `test-tx-and-display-coexistence.ts`, `test-pota-and-digital.ts`, `test-bandupdown.ts`, `test-bench-kit.ts`, `test-dsp-composition.ts`) to native Node 24 TypeScript and removed their Python counterparts, making `test-dsp-idle-emu.ts` 100% Python-free by invoking `check-dsp-sys-emu.ts` and `c674x-call` directly.

## 2026-12-23

### Added

- Exported the optional MBH1 helper ABI (0x51184..0x5119b) from menu-bus so shortcut patches can look up, step, commit, and format Menu 19-xx items by stable slot index. [#272](https://github.com/rwjblue/ft-891-patches/issues/272)
- Run PR-scoped --assert-contracts checks on modified patches (plus representative bus consumers) in Check CI, and promote all four acceptance shards to --assert-contracts when contract-harness files change. [#284](https://github.com/rwjblue/ft-891-patches/issues/284)

### Fixed

- Fix nightly dual-MCU contract verification in acceptance_contracts.py: transfer FRAM ownership across primary-actor tail-jumps inside kb_handler_ext without function-pages.dismiss_tool_* shadowing _fp_action -> quick-tune, allow read-only menu-bus MBH1 mb_api_get_desc (0x051190) lookups during kb_f_preview, and stop observer feeding after a contract failure so teardown steps do not emit cascading unmatched-return errors. [#271](https://github.com/rwjblue/ft-891-patches/issues/271) [#284](https://github.com/rwjblue/ft-891-patches/issues/284)

## 2026-12-21

### Added

- Extend `tools/c674x.py` and `tools/patchbuild.py` with `LDH`, `AND`, `SHL`/`SHR`/`SHRU`, `CMPGT`/`CMPGTU`/`CMPLT`/`CMPLTU`, `INTSP`, and `MPYSP` assembly + 3-cycle float pipeline hazard checks, sound interval tracking (`_AddrRange`) for bounded DSP ring-buffer stores, and opt-in `allow_dvs_nor_reads` (clamped `[0x60180000, 0x60400000)` read-only loads while keeping SBL `< 0x60180000`, all EMIFA stores, and all DVS NOR writer calls unconditionally forbidden). [#241](https://github.com/rwjblue/ft-891-patches/issues/241)
- Decode live paddle and straight-key sending on emulated MAIN 01-10. The RadioSim prototype displays the last 15 characters on stock PANEL, including sidetone practice with break-in off. [#252](https://github.com/rwjblue/ft-891-patches/issues/252)
- Add STH, CMPGTSP, CMPLTSP, and per-hook writable_args buffer-pointer contract support in tools/c674x.py and tools/patchbuild.py, enforce non-DSP Hook.parallel/writable_args rejection, and extend tests/acceptance/test_dsp_idle_emu.py with active-RX MEGPD sleep, UART0 0x45/0x46 DNR/DNF toggle reset, and direct C674x clamp/dispatch unit tests. [#228](https://github.com/rwjblue/ft-891-patches/issues/228)
- Add shared MAIN Menu Bus provider (menu-bus, bus_abi = 1) with 96 erased descriptor slots (0x51000..0x51180 -> Menus 19-01..19-96, header MODS), native CAT EX1901..EX1996 forwarding, rollback-safe FRAM 0x0156 cursor clamping, shared include/menu_bus.{h,inc} ABI headers, and full host/H8SX/RadioSim acceptance tests. [#242](https://github.com/rwjblue/ft-891-patches/issues/242)
- Add declarative [[menu_items]] manifest schema and docs/menu-bus.md specification using explicit 19-01..19-96 menu numbers, with parity validation in check_allocations.py, linked binary MENU_BUS_DESC / enum-label cross-checking in verify_patches.py, and an auto-generated Menu bus items table in patches/README.md. [#242](https://github.com/rwjblue/ft-891-patches/issues/242) [ft-891-firmware-study#714](https://github.com/rwjblue/ft-891-firmware-study/issues/714)

## 2026-12-20

### Added

- Add zero-Java native C674x behavioral acceptance tests (tests/acceptance/test_dsp_idle_emu.py) verifying stock AH065_V0205, solo dsp-idle, and ft891_scope + dsp-idle audio fidelity, MEGPD sleep savings, SPI1 throttling, S-meter readiness, UART0 latency, TX/RX toggling, and EMIFA safety. [#228](https://github.com/rwjblue/ft-891-patches/issues/228)
- Add first-class [target.dsp] (DSP-02-05 / dat-l2) tooling, pure-Python C674x micro-assembler, L2 allocation checks, static auditor, mandatory hardware_guard metadata, and opt-in bench-kit DSP 02-05 support. [#228](https://github.com/rwjblue/ft-891-patches/issues/228)

### Changed

- Declare shared/stock FRAM reads and writes via [[allocations.fram_access]] in patch.toml (with static overlap/arena validation in check_allocations.py and runtime enforcement in acceptance_contracts.py), eliminate step_ms(1) harmonic phase-locking during contract finalization quiesce, and wait for Distribution 10's momentary band-badge to clear in the WSJT-X CAT polling acceptance test. [#222](https://github.com/rwjblue/ft-891-patches/issues/222)

### Fixed

- Emit per-target requires arrays in multi-target .patch.json builds (filtered to dependencies targeting each board, e.g. eco-dim targets.panel.requires = []) and advance the data/891flash.toml pin to rwjblue/891flash combined-fixes with per-target requires support so standalone PANEL stacking succeeds. [#238](https://github.com/rwjblue/ft-891-patches/issues/238) [891flash#23](https://github.com/fventuri/891flash/pull/23)

## 2026-12-19

### Added

- Enforce Key Bus 1.0/1.1 acceptance contracts in dual-MCU RadioSim runs (`--assert-contracts --contract key-bus`), covering version-derived routing, modal priority, consumption vs. stock fallback, short-release suppression, ER2-relative preview bounds (including transient restored writes), extended phases 4–5 in modal slots 4–7, consumed-turn APO reset, and KBT1 data protection. [ft-891-firmware-study#476](https://github.com/rwjblue/ft-891-firmware-study/issues/476)
- Add a daily scheduled GitHub Actions workflow (.github/workflows/nightly-contracts.yml) that runs the full 4-shard dual-MCU acceptance suite with --assert-contracts and idempotently opens, updates in place, or auto-closes a single tracking issue via tools/nightly_contracts_issue.py. [#209](https://github.com/rwjblue/ft-891-patches/issues/209)

### Changed

- Expand Badge Bus (badge-bus 0.2.0, ABI 1 backwards-compatible) from 4 to 8 ordered client slots (0x4D000..0x4D020), move its 8 placement-hint bytes to 0xFF8FF4..0xFF8FFC and code to 0x4D020, and update the pointer audit table in tools/verify_patches.py. [#218](https://github.com/rwjblue/ft-891-patches/issues/218)

### Fixed

- Make the full dual-MCU acceptance suite pass under --assert-contracts: wire in-session observed checkpoint restore and RAM-poke header sync, suppress tearDown cascade masking, tighten workspace tail-jump/stack/FRAM attribution, add probe contract overlays and compatibility byte-span ignores, and switch baseline checks to restore_baseline(). [#209](https://github.com/rwjblue/ft-891-patches/issues/209)
- Preserve callee-saved ER4-ER6 in swr-sweep across stock load_rx/flush_vfo and beep_error calls during sweep arming so key-bus modal handlers keep their dispatch register state. [#209](https://github.com/rwjblue/ft-891-patches/issues/209)
- Preserve callee-saved ER4-ER6 across stock tx_band_check_update in TX Bus start requests. [#209](https://github.com/rwjblue/ft-891-patches/issues/209)

## 2026-12-18

### Added

- Add dual-MCU runtime contract verification (`tools/acceptance_contracts.py` and `tools/acceptance.py --assert-contracts`) for `lifecycle-bus` and `scratch-bus` on composed images including test-only overlays (`SyntheticLease`), enforcing cold-boot native observation, RAM-clear epoch `INIT` rules, pulse gating, slot ordering, deferred cancellation, register/stack/foreground budgets, scratch lease state/inspection/bounds/revocation/teardown, and explicit named exceptions with offline passing and counterexample unit tests (`tests/test_acceptance_contracts.py`) and CI coverage. [ft-891-firmware-study#476](https://github.com/rwjblue/ft-891-firmware-study/issues/476)
- Add stock-free H8SX patch contract verification (`tools/sim_contracts.py` and `tools/simrun.py --assert-contracts`) running unmodified linked `lifecycle-bus` and `scratch-bus` provider bytes against a test-only slot-1 borrower and negative fixtures (discarded OOB read, restored transient OOB write, post-confirm use, missing callback, image-hash mismatch, and truncated stream), wired into the H8SX Build & Sim CI job. [ft-891-firmware-study#476](https://github.com/rwjblue/ft-891-firmware-study/issues/476)

### Changed

- Speed up Dual-MCU acceptance CI by sharding across four runners with recalibrated chunk limits and weights, sharing booted snapshots and precompiled local patches across sibling workers, caching panel-relay's compiled wire driver, moving constant FRAM setup power cycles into cached snapshots, and splitting test_bench_kit.py into per-stage test methods. [#195](https://github.com/rwjblue/ft-891-patches/pull/195)
- Resolve RecommendedDistStack, RecommendedModeKeysStack, and layered Recommended acceptance stacks dynamically from the latest ft-891-firmware-study/data/firmware-distributions/<N>.json snapshot at acceptance runtime instead of hardcoding per-distribution patch lists, update operator control journeys for Smart Quick Dial AUTO and sticky Quick Dial, and drop superseded quickdial_fine from data/891flash.toml's recommended list. [ft-891-firmware-study#673](https://github.com/rwjblue/ft-891-firmware-study/pull/673)
- Consolidate cross-patch H8SX assembly (.inc) and host C99 (.h) helpers into top-level include/ (rx_guards, menu_abbr_table, menu_live, tx_bus_probe, swr_math, menu_recall, mode_class, meter_observer, sub_text_line, scratch_lease) with zero new runtime cross-patch requires, updating tools/gen_menu_labels.py to emit a single shared table and reclaiming flash cave headroom across tight MAIN caves. [#189](https://github.com/rwjblue/ft-891-patches/issues/189)
- Expand data/891flash.toml to pin all seven community patches with version and SHA-256 checks, make read_upstream_patch fail closed, and verify the full pin in CI with python -m tools.acceptance --verify-flash-pin. [ft-891-firmware-study#655](https://github.com/rwjblue/ft-891-firmware-study/issues/655) [#182](https://github.com/rwjblue/ft-891-patches/pull/182)

## 2026-12-16

### Added

- Badge Bus assigns temporary readouts to free operating-screen slots. Display Bus 0.2 calls it after the other overlays and before stock change detection. No PANEL change is needed. [#146](https://github.com/rwjblue/ft-891-patches/issues/146)
- Maintainers can run both RadioSim acceptance shards on a reviewed fork PR with `mise run test-pr <number>`. A PR comment links the result to the exact revision tested.

## 2026-12-15

### Added

- Check synthetic SWR detector pairs in the MAIN CPU simulator. The ATAS and sweep replay host models now share the ratio calculation without changing either radio image.
- Exercise the installable SWR Sweep and TX Bus manifests in RadioSim. Repeat eight forward 41-point passes past the old lease lifetime. Check each new token after exact frequency restoration and RX rest, interrupted handoffs, stalled progress and zero new FRAM writes during passes. Exercise a pending stock VFO save before moving, CW to LSB from the front panel and a simulated reset during a pass. Verify reflected detector clipping aborts instead of continuing with gaps.
- Check the stock 5 W CW setting floor in RadioSim and show why foreground cancellation cannot enforce a 100 ms SWR Sweep carrier limit. Even after an interrupt clears the simulated gate, held PTT can key it again.

### Changed

- TX Bus owns Quick Tune’s guarded request, timeout and power lock. Its Quick Tune-only feedback query exposes live ticks and recent stops without changing ABI 1 or Sweep timing. Cancellation still withdraws only the mod request; stock PTT and ATAS keep their own controls.

## 2026-12-14

### Added

- Test an optional MODS page after the last enabled F-LIST page in the simulator. Key Bus 1.1 handles MULTI turns, repeats and releases. Profiles registers PROFL. [#112](https://github.com/rwjblue/ft-891-patches/pull/112) [#118](https://github.com/rwjblue/ft-891-patches/pull/118)
- Test shared MAIN lifecycle callbacks and an exclusive 96-byte workspace in simulation. The link audit rejects callbacks outside the dispatcher’s range.
- Replay synthetic SWR traces on MAIN and PANEL through the shared MODS grid in RadioSim. Turn MULTI to inspect readings. The browser fixture shares Key Bus and can show SWEEP alongside PROFL. Dismissal releases the workspace and interruptions discard the trace. There’s no radio entry point or transmission. [#110](https://github.com/rwjblue/ft-891-patches/pull/110) [#114](https://github.com/rwjblue/ft-891-patches/pull/114) [#115](https://github.com/rwjblue/ft-891-patches/pull/115) [#116](https://github.com/rwjblue/ft-891-patches/pull/116) [#119](https://github.com/rwjblue/ft-891-patches/pull/119)

### Changed

- Write dated TOML notes for operators or developers. The nightly workflow pushes both generated Markdown views to main when they change.

## 2026-12-13

### Changed

- Shard dual-MCU acceptance across two runners and skip the stock suite for documentation-only changes.
- Track radio results by major and minor version. The 1.0.0 observations include a Quick Tune wattmeter check and live editing of all six power settings with Menu Favorites. <https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-13.md>

## 2026-12-12

### Added

- Pin Band Up/Down 1.1 for RadioSim and Stage 2D. In simulation with stock PANEL, holding BAND opened MODE SELECT without a step on release. This did not verify the file on a radio. [#73](https://github.com/rwjblue/ft-891-patches/issues/73)
- The MAIN-only trial recorded file hashes and partial checks of Shift, favorites, page changes and filter recall. MULTI was inconclusive, and holding BAND stepped on release. <https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-12.md> [#70](https://github.com/rwjblue/ft-891-patches/issues/70) [#73](https://github.com/rwjblue/ft-891-patches/issues/73)
- On one FT-891, 0CC-000QC7 showed MODE SELECT on a BAND hold, CW width changes, Quick Dial choices, filter recall, Shift favorites, page changes and meter displays. No manifest was saved, so the observations cannot identify exact patch files or establish meter accuracy. <https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-12.md#paired-main-and-panel>
- The buffered PANEL relay changes forwarding in MAIN only. Simulator checks show why even a valid erase map cannot identify the active relay or predict long replies. [#83](https://github.com/rwjblue/ft-891-patches/issues/83) [ft-891-firmware-study#215](https://github.com/rwjblue/ft-891-firmware-study/issues/215) <https://github.com/rwjblue/ft-891-patches/blob/main/patches/panel-relay/README.md> <https://github.com/rwjblue/ft-891-patches/blob/main/patches/panel-relay/identification.md>
- Validate dated notes and mod IDs offline. Keep kit and test reports out of the Version Decoder.

### Changed

- Generate the stacking reference from patch specifications so reported flash, RAM and FRAM use follows the actual allocations.

## 2026-12-11

### Added

- Check the 40-pulse limit on the fine ATAS search in simulation. Check the settled reading after retries and nudges, reject low power and keep failed searches out of memory. [#52](https://github.com/rwjblue/ft-891-patches/issues/52)
- Build separate stock, UI, profile, Quick Tune and ATAS candidates outside the checkout, with checksums, rollback instructions and simulated mixed-board boots. [#53](https://github.com/rwjblue/ft-891-patches/issues/53) [#50](https://github.com/rwjblue/ft-891-patches/issues/50)
- Store four profiles in 848 bytes of FRAM. Check the full v2 slot before recall and preserve 14 protected Menu bytes. Reject damaged and legacy records without overwriting memories or the SPLIT transmit VFO. [#51](https://github.com/rwjblue/ft-891-patches/issues/51)
- Check that a key press, dial movement, high SWR or another transmit request interrupts Quick Tune. Verify the power limit during overlap, the SPLIT receive VFO restore and unchanged FRAM and ATAS bias. [#43](https://github.com/rwjblue/ft-891-patches/issues/43)
- Run individual patches and the Recommended Pack on simulated MAIN and PANEL in CI. Restore isolated boot snapshots and check both watchdogs, the LCD, CAT replies and FRAM. <https://github.com/rwjblue/891flash/tree/rwjblue/combined-fixes>
- Generate 159 distinct three-character Menu labels without collisions with F-LIST. Check the eight shared Shift preview slots and label tables in CI.

### Changed

- Run patch ELF tests on the study’s MIT H8SX simulator without maintaining a separate patched simulator build.
- Export allocation claims in stackable builds and check upstream hook collisions. Keep image-backed output outside version control, even when overwriting.

## 2026-12-10

### Added

- Build and run patch ELF tests in CI with a cached H8SX toolchain. [#12](https://github.com/rwjblue/ft-891-patches/pull/12)
- Compile patch specs to 891flash JSON and scaffold new patches. Offline checks reject private files, incomplete patches, bad hooks, out-of-range branches, missing placement sizes and overlapping allocations. [#7](https://github.com/rwjblue/ft-891-patches/pull/7) [#9](https://github.com/rwjblue/ft-891-patches/pull/9) [#11](https://github.com/rwjblue/ft-891-patches/pull/11) [#12](https://github.com/rwjblue/ft-891-patches/pull/12)
- Key Bus lets patches share key dispatch through reserved pointer slots. The compiler and allocation checker now track those slots, dependencies and conflicts. [#14](https://github.com/rwjblue/ft-891-patches/pull/14) [#15](https://github.com/rwjblue/ft-891-patches/pull/15) [#17](https://github.com/rwjblue/ft-891-patches/pull/17)
