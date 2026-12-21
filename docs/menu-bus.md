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
| `vfo_refresh` | No | Boolean (default `false`) | Sets `MB_FLAG_VFO_REFRESH` (`0x20`); calls `vfo_mark_full_refresh` (`0x003b90`) after `COMMIT`. |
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
- **32-byte `.rodata` descriptor (`MENU_BUS_DESC`, even address in `[0x40000, 0x60000)`):**
  - `+0` `abi` (`1`)
  - `+1` `kind_flags` (`bits 1..0`: `0=BOOL, 1=ENUM, 2=INT, 3=CALLBACK`; `0x10=READ_ONLY`; `0x20=VFO_REFRESH`)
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

---

## 3. CAT `EX19XX` Protocol

- **Read (`EX19NN;`):** Returns `EX19NN<val>;` where `<val>` is zero-padded decimal
  with width `1` (`max <= 9`), `2` (`max <= 99`), or `3` (`max <= 255`).
- **Write (`EX19NN<val>;`):** Validates exact width, `min <= val <= max`, and not
  `read_only`, then invokes `SET(val)` followed immediately by `COMMIT()` (and
  `vfo_mark_full_refresh` if `vfo_refresh = true`). Succeeds silently (standard
  Yaesu CAT set).
- **Errors:** Uninstalled slots, `19-00`, `19-97..19-99`, wrong width, out-of-range,
  or `read_only` writes return `?;`. Non-`19` `EX` commands pass directly to stock
  `cat_cmd_ex` (`0x01a558`).

---

## 4. Verification & Study Projection

- **`tools/check_allocations.py`:** Enforces globally unique `menu` numbers,
  `"menu-bus"` in `requires`, and 1:1 parity between `[[menu_items]]` and erased
  `[[target.main.ptr]]` entries in `0x51000..0x51180`.
- **`tools/verify_patches.py`:** Cross-checks the linked 32-byte `MENU_BUS_DESC`
  (and compiled `ENUM` 10-byte label table) in `linked.elf` byte-for-byte against
  `[[menu_items]]`, preventing firmware/manual drift.
- **`tools/gen_catalog.py`:** Regenerates the `### Menu bus items` table in
  `patches/README.md`.
- **`ft-891-firmware-study` projection:** Reads `patches/*/patch.toml` directly
  (mirroring `[[actions]]` → `data/configuration/mods-actions.json`) into
  `data/configuration/menu-bus-items.json` so the Operating Manual, printable PDF,
  and cheat sheet render only the `19-XX` entries owned by mods in the active
  build code or edition.
