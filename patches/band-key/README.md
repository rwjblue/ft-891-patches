# Band Key Mode (`band-key`) · MAIN 01-10

Tap `[BAND]` to open Band Select by default. For one-press band stepping, choose **`UP-DN`** in **Menu `19-05 BAND KEY`** or send `EX19051;` over CAT. Upgrading keeps your saved choice. To restore **`PICKER`**, press `[CLAR]` while editing `19-05` and click `[MULTI]` to save, or send `EX19050;`.

> **Radio tested (`1.0.0`).** Confirmed `Menu 19-05 = UP-DN` on a physical FT-891 on [2026-12-26 (Dist 20 `09KJQ1GK3M`)](../../docs/bench-2026-12-26.md). See [bench-card.md](bench-card.md).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-05` — `BAND KEY` (CAT `EX1905`)

Choose whether tapping [BAND] opens the stock Band Select picker or steps bands Up/Down.

- **Kind:** `enum` · **Default:** `PICKER` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `PICKER` | Stock [BAND] Band Select picker (enhanced if mode-select is installed). |
| `1` | `UP-DN` | Tap [BAND] for band up, [FAST]+[BAND] for band down, hold [BAND] for Mode Select. |

<!-- menu-settings:end -->

## Operator Controls & Behavior

- **Menu `19-05 BAND KEY` / CAT `EX1905`:**
  - `0` (`PICKER`, default): Stock `[BAND]` press opens the Band Select popup (and uses `mode-select`'s per-band picker enhancements when `mode-select` is installed).
  - `1` (`UP-DN`):
    - Short press `[BAND]` steps up one band.
    - `[FAST] + [BAND]` steps down one band (either press/release order, repeatable while `[FAST]` stays held, without toggling `FAST`).
    - Long press `[BAND]` opens stock/enhanced `MODE SELECT`.
    - Pressing `[FAST]` alone toggles `FAST` on release.
    - TX blocks both band steps and `MODE SELECT`, matching upstream `bandupdown`.
- Runs on `key-bus` slots 11 (`[BAND]`) and 12 (`[FAST]`) with normal-screen guards so `eco-dim` Stage 2 dark wake/swallow (`0x00CF10`) and menus/popups cleanly take precedence.
- Persists across power cycles in 2 B external SPI FRAM (`0x5B6A..0x5B6B`).
- **Supersedes and conflicts with upstream `bandupdown`.**

## Allocations

- **Requires:** [`key-bus`](../key-bus/README.md) (`press[12]`, `short_release[11,12]`, `long_hold[12]`, `multi_press[11,12]`), [`menu-bus`](../menu-bus/README.md) (`19-05` / `0x51010`)
- **Conflicts:** `bandupdown`
- **MAIN flash cave:** `0x51900` (496 B; see [`patch.toml`](patch.toml))
- **MAIN scratch RAM:** `0xFF9548..0xFF954B` (4 B: cold-boot magic + mode + spent-FAST flag)
- **External SPI FRAM:** `0x5B6A..0x5B6B` (2 B: magic `0xA8` + mode `0|1`)
