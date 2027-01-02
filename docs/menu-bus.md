# Menu Bus Specification (`menu-bus`, ABI 1)

`menu-bus` extends the FT-891's native numbered Menu with **Group `19` (`MODS`)**
immediately after stock `18-03 LCD VERSION` and forwards **CAT `EX1901`..`EX1996`**
reads and writes directly to each registered consumer patch.

This document specifies:
1. The declarative **`[[menu_items]]`** manifest schema in `patches/<mod>/patch.toml`
2. The compiled H8SX **ABI 1** descriptor and callback contract (`include/menu_bus.inc`)
3. Static and binary verification rules enforced by `mise run check` and `verify-patches`
4. The projection into `ft-891-firmware-study` (`data/configuration/menu-bus-items.json`)

---

## 1. Declarative `[[menu_items]]` Schema (`patch.toml`)

Every patch that registers an erased pointer in `menu-bus`'s slot table
(`0x51000..0x51180`) **must**:
- Include `"menu-bus"` in top-level `requires`
- Declare one matching `[[menu_items]]` table per registered Menu `19-XX` item
- Emit a matching `[[target.main.ptr]]` (`over = "erased"`) at
  `0x51000 + 4 * (int(menu[3:]) - 1)` pointing to `descriptor`

### Fields

| Field | Required | Type / Format | Meaning |
| --- | --- | --- | --- |
| `menu` | Yes | `"19-01"`..`"19-96"` | Stable Menu number (`slot = N - 1`, `ptr = 0x51000 + 4*slot`, CAT `EX19NN`). Globally unique across all patches. |
| `descriptor` | Yes | Symbol name | Placed `.rodata` symbol matching `[[target.main.ptr]]` at the derived slot address. |
| `title` | Yes | 1–15 printable ASCII chars | LCD Menu row title (space-padded to 15 bytes in the compiled descriptor). |
| `kind` | Yes | `"bool"` \| `"enum"` \| `"int"` \| `"callback"` | Value kind and built-in formatter behavior. |
| `default` | Yes | `0..255` | Factory default value restored by `[CLAR]` in edit mode. |
| `min` | `int`/`callback` | `0..255` | Inclusive lower bound. Defaults to `0` for `bool`/`enum`. |
| `max` | `int`/`callback` | `0..255` | Inclusive upper bound. Defaults to `1` (`bool`) or `len(options) - 1` (`enum`). |
| `step` | No | `1..255` (default `1`) | MULTI rotation increment/decrement step. Must be `1` for `bool`/`enum`. |
| `unit` | No | String | Display/manual unit hint (e.g. `"s"`, `"Hz"`, `"ms"`). |
| `read_only` | No | Boolean (default `false`) | Sets `MB_FLAG_READ_ONLY` (`0x10`); MULTI edit, `[CLAR]` reset, and CAT write become no-ops / `?;`. |
| `vfo_refresh` | No | Boolean (default `false`) | Sets `MB_FLAG_VFO_REFRESH` (`0x20`); calls `vfo_mark_full_refresh` (`0x003b90`) after `COMMIT` (or sub-screen exit). |
| `subscreen` | No | Boolean (default `false`) | Sets `MB_FLAG_SUBSCREEN` (`0x40`); pressing `MULTI` in Menu browse opens an interactive 4-row `0x40` sub-screen owned by the consumer via ops `4`–`7` while keeping Menu active (`radio_mode_flags` bit 3 + bit 2 set). |
| `summary` | Yes | Non-empty string | Concise operator description rendered in the Operating Manual. |
| `options` | `enum` (optional for `bool`/`callback`; forbidden for `int`) | Array of `{ value, label, description? }` | Discrete values (`label`: 1–10 printable ASCII chars). For `enum`, values must be contiguous `0..max` and labels must match the compiled 10-byte label table byte-for-byte. For `bool`, if provided, values must be `[0, 1]` with labels `["OFF", "ON"]`. |

### Examples

```toml
# ENUM (Menu 19-01 / CAT EX1901)
[[menu_items]]
menu = "19-01"
descriptor = "atas_menu_desc"
title = "ATAS TARGET"
kind = "enum"
default = 0
summary = "Target SWR threshold where smart ATAS tuning stops."
options = [
  { value = 0, label = "<=1.5",   description = "Stop once SWR reaches 1.5:1 or lower." },
  { value = 1, label = "<=1.8",   description = "Stop once SWR reaches 1.8:1 or lower." },
  { value = 2, label = "<=2.0",   description = "Stop once SWR reaches 2.0:1 or lower." },
  { value = 3, label = "MIN DIP", description = "Search for the lowest achievable SWR dip." },
  { value = 4, label = "<=1.3",   description = "Tight 1.3:1 stop target." },
]

# BOOL (Menu 19-02 / CAT EX1902)
[[menu_items]]
menu = "19-02"
descriptor = "swr_tone_menu_desc"
title = "SWR TONE"
kind = "bool"
default = 0
summary = "Play a falling-pitch local audio cue proportional to SWR during Quick Tune and SWR Sweep."
options = [
  { value = 0, label = "OFF", description = "Silent tuning." },
  { value = 1, label = "ON",  description = "Enable local SWR audio pitch cue." },
]
```

---

## 2. Binary Descriptor & Callback ABI (`include/menu_bus.inc`)

- **Slot table (`0x51000..0x51180`):** 96 erased (`0xFFFFFFFF`) 4-byte big-endian
  descriptor pointers. Unpopulated slots are skipped while scrolling; when all 96
  slots are empty, Group `19` does not appear at all.
- **ABI marker (`0x51180`):** ASCII `"MBB1"`.
- **Optional Helper ABI (`MBH1`, `0x51184..0x5119b`):** Backwards-compatible with `bus_abi = 1`. Shortcut consumers (`menu-favorites`, `softkey-pages`, `shift-multi`) remain independently installable without requiring `menu-bus` and probe both `*(uint32_t *)0x51180 == "MBB1"` and `*(uint32_t *)0x51184 == "MBH1"` before calling any entry. All entries preserve `ER4`–`ER6` and `ER7` (SP) and may clobber `ER0`–`ER3` and `CCR`:
  - `0x51188` (`mb_api_live_to_slot`): `r0l = menu_selected_index` → `er0 = valid desc ptr` (`0`, `Z=1` if `< 159` or invalid), `r1l = slot_k (0..95)`.
  - `0x5118c` (`mb_api_slot_to_live`): `r0l = slot_k (0..95)` → `er0 = valid desc ptr` (`0`, `Z=1` if uninstalled/invalid), `r1l = live index (159..254)`.
  - `0x51190` (`mb_api_get_desc`): `r0l = slot_k (0..95)` → `er0 = valid desc ptr` (`0`, `Z=1` if uninstalled/invalid).
  - `0x51194` (`mb_api_step_and_commit`): `r0l = slot_k (0..95)` (reads direction from `band_step_flags` bit 2) → `r0l = 1` (`Z=0`) if editable & active; `0` (`Z=1`) if uninstalled or `MB_FLAG_READ_ONLY`. Runs `GET` → clamped `±step` → `SET` + `COMMIT` (+ `vfo_mark_full_refresh` when flagged) only when the value changes, skips FRAM commit when already at `min`/`max` (still returning `1`), and never touches `menu_selected_index`.
  - `0x51198` (`mb_api_format_toast`): `r0l = slot_k (0..95)`, `er3 = 28-byte toast buf` → `r0l = 1` (`Z=0`) if formatted + `status_overlay_flags` (`0xff249b`) bit 0 set; `0` (`Z=1`) if uninstalled. Copies `desc->title[0..13]` to `[0..13]`, formats `MB_OP_GET` into a 15-byte stack buffer, and copies `[0..13]` to `[14..27]`.
- **32-byte `.rodata` descriptor (`MENU_BUS_DESC`, even address in `[0x40000, 0x60000)`):**
  - `+0` `abi` (`1`)
  - `+1` `kind_flags` (`bits 1..0`: `0=BOOL, 1=ENUM, 2=INT, 3=CALLBACK`; `0x10=READ_ONLY`; `0x20=VFO_REFRESH`; `0x40=SUBSCREEN`)
  - `+2` `default_val`, `+3` `min_val`, `+4` `max_val`, `+5` `step_val`
  - `+6` `group_id` (`0`), `+7` `reserved` (`0`)
  - `+8` `options_ptr` (`ENUM`: `(max_val+1) × 10`-byte space-padded ASCII labels; `0` otherwise)
  - `+12` `ops_ptr` (even instruction pointer in `[0x40000, 0x60000)`)
  - `+16..+30` `title[15]` (space-padded ASCII)
  - `+31` `pad` (`0`)
- **Callback (`ops_ptr`):** Preserves `ER4`–`ER6` and `ER7`; may clobber `ER0`–`ER3` and `CCR`.
  - `r0l = 0` (`MB_OP_GET`) → returns value (`u8`) in `r0l`
  - `r0l = 1` (`MB_OP_SET`), `r0h = value` → updates live RAM/state, returns accepted value in `r0l`
  - `r0l = 2` (`MB_OP_COMMIT`) → persists FRAM / finalizes edit
  - `r0l = 3` (`MB_OP_FORMAT`), `r0h = value`, `er3 = 15-byte space-filled buffer` (`MB_KIND_CALLBACK` only; first 10 chars visible on LCD)
  - `r0l = 4` (`MB_OP_SUBSCREEN_ENTER`, `MB_FLAG_SUBSCREEN` only), `r0h = 0` → returns `r0l = 1` to enter sub-screen or `0` to refuse and stay in Menu browse
  - `r0l = 5` (`MB_OP_SUBSCREEN_TURN`, `MB_FLAG_SUBSCREEN` only), `r0h = dir` (`0` = CW, `1` = CCW) → handles `MULTI` rotation while sub-screen is active
  - `r0l = 6` (`MB_OP_SUBSCREEN_KEY`, `MB_FLAG_SUBSCREEN` only), `r0h = key` (`0 = MB_KEY_MULTI`, `1 = MB_KEY_F`, `2 = MB_KEY_CLAR`, `3 = MB_KEY_ABORT`) → returns `r0l = 1` to stay in sub-screen or `0` to exit back to the exact `19-xx` Menu row (return ignored on `MB_KEY_ABORT`)
  - `r0l = 7` (`MB_OP_SUBSCREEN_RENDER`, `MB_FLAG_SUBSCREEN` only), `r0h = 0`, `er3 = panel_screen_stage_buf + 0xb7` (`0xff2601`, **odd-aligned — use byte stores `mov.b`**; 202-byte `0x40` payload: `+0` cursor/invert byte `row | (invert ? 8 : 0)`, `+1` default-dot bitmask, `+2..+201` four pre-space-filled 50-byte rows `[5 ID | 10 group | 15 title | 5 pad | 15 value]`)

---

## 3. CAT `EX19XX` Protocol

- **Read (`EX19NN;`):** Returns `EX19NN<val>;` where `<val>` is zero-padded decimal
  with width `1` (`max <= 9`), `2` (`max <= 99`), or `3` (`max <= 255`).
- **Write (`EX19NN<val>;`):** Validates exact width, `min <= val <= max`, and not
  `read_only`, then invokes `SET(val)` followed immediately by `COMMIT()`,
  clears slot `NN - 1`'s bit in the FRAM accept-defaults bitmap (`0x5ed0..0x5edc`)
  to `0` (`user-pinned`), and invokes `vfo_mark_full_refresh` if `vfo_refresh = true`.
  Succeeds silently (standard Yaesu CAT set).
- **Accept-defaults bitmap query (`EX1900;`):** Reads the 12-byte FRAM bitmap
  (`0x5ed0..0x5edb`, 96 bits = `19-01`..`19-96`, active-high on erased `0xFF`
  FRAM: bit `1` = accept defaults, bit `0` = user-pinned; byte offset `slot >> 3`,
  bit mask `1 << (slot & 7)`) and replies `EX1900<24 uppercase hex chars>;`
  (byte 0..11 in order, MSB nibble first per byte; e.g.,
  `EX1900FFFFFFFFFFFFFFFFFFFFFFFF;` on fresh FRAM, or
  `EX1900F7FFFFFFFFFFFFFFFFFFFFFF;` when `19-04` / slot 3 is user-pinned).
- **Accept-defaults single-slot reset (`EX1900R<NN>;`):** Validates exact 3-byte
  payload `'R'` + 2 ASCII digits `01`..`96`, sets slot `NN - 1`'s bitmap bit back
  to `1` (`accept defaults`) via single-byte `fram_write_byte` (skipping the write
  if already `1`) while leaving the consumer's current stored value untouched, and
  returns silently. Allows tools such as `flash.html` to apply a Recommended default
  via `EX19NN<val>;` and then clear the user-pinned mark via `EX1900R<NN>;`.
- **Menu & shortcut bitmap transitions:** Scrolling or entering/exiting Menu edit
  mode without changing a value (or abandoning an edit via `[F]`) never modifies
  the bitmap. Committing a Menu `19-xx` edit (`MULTI`) or stepping via `MBH1`
  `mb_api_step_and_commit` (`shift-multi` / `menu-favorites`) clears that slot's
  bit to `0`. Pressing `[CLAR]` while editing resets to `default_val` and marks
  volatile RAM so committing via `MULTI` restores the bit to `1` (`accept defaults`)
  unless `MULTI` was turned again after `[CLAR]` to change the value.
- **Errors:** Uninstalled slots, `19-97..19-99`, wrong width, out-of-range,
  `read_only` writes, or malformed `EX1900` payloads (`EX1900R00;`, `EX1900R97;`,
  wrong prefix/width) return `?;` without modifying FRAM. Non-`19` `EX` commands
  pass directly to stock `cat_cmd_ex` (`0x01a558`).

---

## 4. Verification & Study Projection

- **`tools/check-allocations.ts`:** Enforces globally unique `menu` numbers,
  `"menu-bus"` in `requires`, and 1:1 parity between `[[menu_items]]` and erased
  `[[target.main.ptr]]` entries in `0x51000..0x51180`.
- **`tools/verify-patches.ts`:** Cross-checks the linked 32-byte `MENU_BUS_DESC`
  (and compiled `ENUM` 10-byte label table) in `linked.elf` byte-for-byte against
  `[[menu_items]]`, preventing firmware/manual drift.
- **`tools/gen-catalog.ts`:** Regenerates the `### Menu bus items` table in
  `patches/README.md`.
- **`ft-891-firmware-study` projection:** Reads `patches/*/patch.toml` directly
  (mirroring `[[actions]]` → `data/configuration/mods-actions.json`) into
  `data/configuration/menu-bus-items.json` so the Operating Manual, printable PDF,
  and cheat sheet render only the `19-XX` entries owned by mods in the active
  build code or edition.
