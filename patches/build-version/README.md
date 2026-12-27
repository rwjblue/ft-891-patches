# `build-version` — Build Version Identity & CAT `VS;`

![RadioSim FT-891 LCD showing Menu 18-01 MAIN VERSION displaying the stamped build code alongside stock DSP and LCD versions](../../docs/screenshots/build-version.png)

The [web builder](https://ft891.n1rwj.com/flash.html) can stamp the selected catalog mods and build date into MAIN. The [assembly template](slots.s) alone contains placeholders; building the patch is **not** the same as filling those slots. The simulator checks the template, while the study tests the builder's formatting. Keep the manifest and image hashes to distinguish custom uploads and exact builds. This code does not read back or verify PANEL or DSP.

## Surfaces

| Surface | Format | Example | Length |
| --- | --- | --- | --- |
| **Menu `18-01 MAIN`** | `DDD-MMMMMM` | `0CB-000003` | 10 chars (rendered on PANEL `0x40` menu screen) |
| **Power-on `0x71` Version Info** | `MAIN:DDD-MMMMMM` with optional `+SSSS` | `MAIN:0CB-000003+F3CA` | 20-char Line 1 (DSP & PANEL lines stay stock) |
| **CAT `VS;` (read-only)** | `VS<date>,<commit>,<code>,<mods>;` | `VS2026-12-11,f3ca8bd,0CB-000003,voltmeter,bandupdown;` | Up to 127 ASCII bytes |

The commit field defaults to `0000000` if not supplied. Long replies can abbreviate the list with `...`; the code recovers catalog IDs, not custom file contents. See [`ft-891-firmware-study/docs/build-version-spec.md`](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/build-version-spec.md).

<!-- menu-settings:start -->

## Menu Settings

### Stock Menu `18-01` — `MAIN`

Replaces stock MAIN firmware version readout with a read-only 10-character build identity code (DDD-MMMMMM); also exposed via read-only CAT VS;.

- **Kind:** `display`

<!-- menu-settings:end -->

## Fixed ROM Slot Table (`0x43000`–`0x4309F`)

The patch places a pure-`.rodata` 160-byte slot table at `0x43000` ahead of the executable code at `0x430A0`, so external build tools (`ft891.n1rwj.com/flash.html` or CLI patchers) can splice build-specific ASCII strings at permanent addresses without reassembling H8SX code:

| Address | Size | Pad byte | Symbol | Contents |
| --- | --- | --- | --- | --- |
| `0x43000` | `10 B` | `0x20` (`' '`) | `_bv_menu_slot` | Menu `18-01 MAIN` 10-char code (`DDD-MMMMMM`) |
| `0x4300A` | `2 B` | `0x00` | *(alignment pad)* | Reserved (`0x00, 0x00`) |
| `0x4300C` | `5 B` | — | `_bv_ver_line1_slot` | Fixed `"MAIN:"` prefix |
| `0x43011` | `15 B` | `0x20` (`' '`) | `_bv_ver_code_slot` | `0x71` Version Info code (`DDD-MMMMMM+SSSS`) |
| `0x43020` | `128 B` | `0x00` | `_bv_cat_vs_slot` | NUL-terminated CAT `VS;` reply (max 127 ASCII bytes + NUL) |

## Hook & Allocation Summary

- **Target:** MAIN `01-10` only (no PANEL or DSP changes).
- **Flash cave:** `0x43000` (160 B `.rodata` slots) + `0x430A0` (216 B `.text` hooks) = 376 B total.
- **Scratch RAM:** `0 B`.
- **External FRAM:** `0 B`.
- **Hooks:**
  - `0x0253A2` (`jsr _bv_menu_hook`): replaces `jsr menu_item_format_value` inside `panel_build_menu_screen`; intercepts only item `0x9C` (`18-01 MAIN`) and tail-jumps straight to stock for all other 158 menu items.
  - `0x02246A` (`jsr _bv_ver_info_hook`): replaces `jsr panel_build_version_info_screen` inside `panel_tx_build_frame`; runs stock formatter first, then overwrites Line 1 (`0xFF255F`–`0xFF2572`, 20 bytes) while leaving header, Line 2 (`DSP`), and Line 3 (`PANEL`) untouched.
  - `0x019570` (`ptr _bv_cat_vs`): replaces the unused `cat_cmd_vs` error stub (`0x01D19C`) in `cat_handler_table[111]`. This avoids the `scope` parser hook at `0x192DA`. Distinct hook sites alone do not prove compatibility.
- **Safety:** Strictly read-only — `VS` with any parameter (`VS1;`, etc.) or an empty slot tail-jumps to stock `cat_send_error` (`?;`). Never touches TX, VFO, or FRAM state.

## Status

- [Host](test_host.c) and [H8SX](test_sim.s) checks: run `mise -E h8 run verify-all build-version` from the repo root after [setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator).
- [Dual-MCU tests](test-acceptance.ts) require [your own stock ZIP](../../CONTRIBUTING.md#dual-mcu-acceptance-tests-running-locally-requires-your-own-stock-firmware).
- On [one MAIN + PANEL build](../../docs/bench-2026-12-12.md#paired-main-and-panel), Menu 18-01 MAIN showed exactly `0CC-000QC7`, no suffix. This identifies a recipe, not the installed files. Power-on identity and CAT remain untested on hardware. See the [open bench checks](bench-card.md).
