# `build-version` — Build Version Identity & CAT `VS;`

Reports the installed firmware build identity directly on the FT-891 across three stock read-only surfaces so operators (and the `ft891.n1rwj.com/flash.html` Version Decoder) can always tell **exactly** which mod stack and build date are flashed on their radio without keeping manual notes.

## Surfaces

| Surface | Format | Example | Length |
| --- | --- | --- | --- |
| **Menu `18-01 MAIN`** | `DDD-MMMMMM` | `0CB-000003` | 10 chars (rendered on PANEL `0x40` menu screen) |
| **Power-on `0x71` Version Info** | `MAIN:DDD-MMMMMM+SSSS` | `MAIN:0CB-000003+A7F2` | 20-char Line 1 (DSP & PANEL lines stay stock) |
| **CAT `VS;` (read-only)** | `VS<code+commit>,<mods>;` | `VS0CB-000003,A7F2,voltmeter,bandupdown;` | Up to 127 ASCII bytes |

The `DDD-MMMMMM` encoding is a lossless, self-versioning 10-character Crockford Base32 build code specified in [`ft-891-firmware-study/docs/build-version-spec.md`](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/build-version-spec.md).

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
  - `0x019570` (`ptr _bv_cat_vs`): replaces the unused `cat_cmd_vs` error stub (`0x01D19C`) in `cat_handler_table[111]`. Because it does **not** hook `cat_command_poll` (`0x192DA`), it stacks cleanly alongside `fventuri/891flash`'s `scope` (`ZS;`) patch and every other mod.
- **Safety:** Strictly read-only — `VS` with any parameter (`VS1;`, etc.) or an empty slot tail-jumps to stock `cat_send_error` (`?;`). Never touches TX, VFO, or FRAM state.

## Status

- Host C unit tests (`test_host.c`): passing.
- H8SX CPU simulator tests (`test_sim.s`): passing.
- Dual-MCU full-firmware acceptance tests (`test_acceptance.py`): passing.
- Physical FT-891 bench verification: **not yet bench-tested** (see [`bench-card.md`](bench-card.md)).
