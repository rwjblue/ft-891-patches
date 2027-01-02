# MAIN Menu Bus (`menu-bus`)

![RadioSim FT-891 LCD showing custom Menu 19-xx MODS rows alongside an interactive 0x40 sub-screen rendered on the native FT-891 Menu screen](../../docs/screenshots/menu-bus.png)

**1.2.0 · MAIN 01-10 · Simulator tested** (v1.0.0: [2026-12-26, Dist 20 `09KJQ1GK3M`](../../docs/bench-2026-12-26.md); v1.2.0 simulator tested). Shared provider (`bus_abi = 1`).
Works with stock PANEL and DSP. Uses 2 B volatile RAM and 12 B FRAM (`0x5ed0..0x5edc`), with no `key-bus` dependency.

## What it does

`menu-bus` extends the FT-891's native numbered Menu with a custom group **`19`
(`MODS`)** appended immediately after stock `18-03 LCD VERSION`, and forwards
CAT **`EX1901`..`EX1996`** reads and writes directly to each registered consumer
patch.

- **Hidden when empty:** If no installed mod registers a slot, group `19` does
  not appear — scrolling clamps at `18-03` and menu rendering takes the stock
  path byte-for-byte.
- **Stable slot-based numbers (`19-(slot+1)`):** Physical slot `k` (`0..95`) at
  `0x51000 + 4*k` permanently owns Menu **`19-(k+1)`** (`19-01`..`19-96`) and
  CAT **`EX19(k+1)`** (`EX1901`..`EX1996`). Unpopulated slots are skipped when
  scrolling so there are never blank rows, while installed items keep permanent
  numbers across all mod combinations, docs, and CAT scripts.
- **Native Menu controls & accept-defaults bitmap (`0x5ed0..0x5edc`):** Turn `MULTI` to scroll, click `MULTI` to edit, turn `MULTI` to adjust, press `CLAR` to reset to the descriptor's default, click `MULTI` to commit, or press `F` to exit. A 12-byte active-high FRAM bitmap tracks all 96 slots (`1` = accept defaults on erased `0xFF` FRAM with zero boot writes; `0` = user-pinned after a committed Menu, `shift-multi`/`menu-favorites`, or CAT `EX19NN` edit). Pressing `CLAR` then `MULTI` restores the item's bit to `1` (`accept defaults`); CAT **`EX1900;`** reads the 24-hex-char bitmap and **`EX1900R<NN>;`** (`01`..`96`) resets a single slot's bit to `1` without altering its stored value.
- **Rollback-safe cursor persistence:** Exiting the Menu while focused on a
  `19-xx` item keeps the live RAM cursor during the current power session while
  clamping the persisted FRAM cursor (`0x0156..0x0157`) to `18-03` (`0x9e, 3`)
  so flashing back to stock firmware never loads an out-of-range index.
- **Zero collisions with existing menu mods:** Runs inside `softkey-pages`'s
  `0x022402` wrapper, forwards stock row formatting through the live `jsr`
  target at `0x0253a2` so `build-version` (`18-01 MAIN`) stays intact right
  above `19-01`, avoids setting stock's sticky `radio_mode_flags` bit 1 dirty
  flag, and leaves `menu-favorites`, `shift-multi`, and stock `EX0101`..`EX1803`
  untouched.

## ABI 1 for consumers

See [`docs/menu-bus.md`](../../docs/menu-bus.md) for the full `[[menu_items]]`
manifest schema, binary verification rules, and CAT `EX19XX` specification.

Include [`include/menu_bus.inc`](../../include/menu_bus.inc) (or
[`include/menu_bus.h`](../../include/menu_bus.h)), declare
`requires = ["menu-bus"]`, place a 32-byte `MENU_BUS_DESC` in `.rodata`
(2-byte aligned inside `[0x40000, 0x60000)`), and point your assigned slot at
`0x51000 + 4 * slot` using `[[target.main.ptr]]` (`over = "erased"`):

- **Kinds (`kind_flags & 0x03`):** `MB_KIND_BOOL` (`0`, built-in `"OFF"`/`"ON"`),
  `MB_KIND_ENUM` (`1`, `options_ptr` → `(max_val + 1) × 10`-byte ASCII labels),
  `MB_KIND_INT` (`2`, decimal `0..255`), `MB_KIND_CALLBACK` (`3`, custom
  `MB_OP_FORMAT`).
- **Flags:** `MB_FLAG_READ_ONLY` (`0x10`), `MB_FLAG_VFO_REFRESH` (`0x20`,
  calls `vfo_mark_full_refresh` after `COMMIT` or sub-screen exit),
  `MB_FLAG_SUBSCREEN` (`0x40`, opens an interactive 4-row `0x40` sub-screen on
  `MULTI` push while keeping Menu active so `[F]` returns to the exact `19-xx`
  row with zero `key-bus` slots and zero PANEL patches).
- **Callback (`ops_ptr`, even address in `[0x40000, 0x60000)`):**
  - `r0l = 0` (`MB_OP_GET`) → returns current value (`u8`) in `r0l`.
  - `r0l = 1` (`MB_OP_SET`), `r0h = value` → updates live state, returns accepted value in `r0l`.
  - `r0l = 2` (`MB_OP_COMMIT`) → persists to FRAM / finalizes edit.
  - `r0l = 3` (`MB_OP_FORMAT`), `r0h = value`, `er3 = 15-byte space-filled buffer` (`MB_KIND_CALLBACK` only; first 10 chars visible on LCD).
  - `r0l = 4..7` (`MB_OP_SUBSCREEN_ENTER`, `MB_OP_SUBSCREEN_TURN`, `MB_OP_SUBSCREEN_KEY`, `MB_OP_SUBSCREEN_RENDER`, `MB_FLAG_SUBSCREEN` only) → interactive 4-row `0x40` sub-screen lifecycle.
  - Must preserve `ER4`–`ER6` and `ER7` (may clobber `ER0`–`ER3` and `CCR`).
- **ABI markers:** `"MBB1"` at `0x51180` and optional `"MBH1"` helper ABI at `0x51184` followed by 5 fixed `jmp :24` entries (`0x51188..0x5119b`: `mb_api_live_to_slot`, `mb_api_slot_to_live`, `mb_api_get_desc`, `mb_api_step_and_commit`, `mb_api_format_toast`) for shortcut consumers.

## Planned slot registry

| Slot | Menu / CAT | Planned consumer |
| ---: | --- | --- |
| 0 | `19-01` / `EX1901` | `atas-tune` (`ATAS TARGET`) |
| 1 | `19-02` / `EX1902` | `swr-tone` (`SWR TONE`) |
| 2 | `19-03` / `EX1903` | `scope-auto-level` (`SCOPE AUTO LVL`) |
| 3 | `19-04` / `EX1904` | `eco-dim` (`ECO DIM`) |
| 4 | `19-05` / `EX1905` | `BAND KEY` (`PICKER` / `UP-DN`) |
| 5 | `19-06` / `EX1906` | `band-filters` (`BAND FILTERS`) |
| 6 | `19-07` / `EX1907` | `data-wide-default` (`DATA WIDTH`) |
| 7 | `19-08` / `EX1908` | `swr-hold` (`SWR HOLD`) |
| 8 | `19-09` / `EX1909` | `s-meter-hold` (`TX SMETER HOLD`) |
| 10 | `19-11` / `EX1911` | `quick-tune` (`QTUNE PWR (W)`) |
| 11 | `19-12` / `EX1912` | `quick-tune` (`QTUNE TIME`) |

## Footprint

- **MAIN slots:** `0x51000..0x51180` (384 B erased, 96 × 4 B)
- **MAIN cave:** `0x51180..0x51188` (8 B `"MBB1"` + `"MBH1"`), `0x51188..0x5119c` (20 B `MBH1` jump table), `0x53700` (core), and `0x54c00` (interactive `0x40` sub-screen extension)
- **MAIN hooks / ptrs:** `0x00b9ae`, `0x00b9b4`, `0x0252f8`, `0x005da8`,
  `0x0043a2`, `0x0043a6`, `0x004146`, `0x004d6a`, `0x004e1a`, and `0x019434` (`cat_handler_table[32]`)
- **MAIN RAM / FRAM / PANEL:** 2 B (`0xff959c..0xff959e`) / 12 B (`0x5ed0..0x5edc`) / 0 B

## Verification

- `mise run check`
- `mise -E h8 run verify-all menu-bus`
- `mise -E h8 run test-acceptance menu-bus`
