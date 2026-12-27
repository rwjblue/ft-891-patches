# DATA Mode Default IF Width (`data-wide-default`)

Fixes the FT-891's **500 Hz `DATA-U` / `DATA-L` default filter width** and makes it runtime-configurable via **Menu `19-07 DATA WIDTH`** (or CAT **`EX1907`**) across all 8 stock normal DATA steps (`500Hz`, `800Hz`, `1200Hz`, `1400Hz`, `1700Hz`, `2000Hz`, `2400Hz`, `3000Hz` — defaulting to **3000 Hz** out of the box for FT8, FT4, JS8Call, Winlink, and VARA HF). Committing `19-07` or writing `EX1907x;` refreshes the live DSP passband immediately.

> **Radio tested (`1.0.0`).** Confirmed on a physical FT-891 on [2026-12-26 (Dist 20 `09KJQ1GK3M`)](../../docs/bench-2026-12-26.md). See [bench-card.md](bench-card.md).

## How it works on the radio

| Condition in `DATA-U` / `DATA-L` | Stock FT-891 | With `data-wide-default` |
| --- | --- | --- |
| **`WDH` OFF, `NAR` OFF** (normal DATA receive) | **500 Hz** (index `9`) | **3000 Hz** (index `16`) |
| **`WDH` OFF, `NAR` ON** (narrow toggle) | **300 Hz** (index `5`) | **300 Hz** (index `5`, unchanged) |
| **`WDH` ON, `NAR` OFF** | 500–3000 Hz | 500–3000 Hz (indices 9–16) |
| **`WDH` ON, `NAR` ON** | 50–500 Hz | 50–500 Hz (indices 0–9) |
| **CAT `SH0000;`, `NAR` OFF** | Resets saved width to 500 Hz | Resets to 3000 Hz, including when you turn `WDH` back on |
| **Long-press `WDH` reset** / band change (without `band-filters`) | Resets to **500 Hz** | Resets to **3000 Hz** |
| **Factory reset** (`data_normal_width_code`) | Seeds **500 Hz** | Seeds **3000 Hz** |

All other modes (`SSB`, `CW`, `RTTY`, `AM`, `FM`) are completely untouched.

> **Digital audio passband tip:** This patch widens the IF filter bottleneck from 500 Hz to 3000 Hz. For full 0–3000 Hz FT8/VARA audio alignment, still set Menu `08-01 DATA MODE` = `OTHERS`, `08-03`/`08-04` = `1500 Hz`, and `08-05`/`08-07` (`LCUT`/`HCUT`) = `100 Hz` / `3000 Hz` (all of which can be saved together in [`profiles`](../profiles/README.md) slot `P3:FT8`).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-07` — `DATA WIDTH` (CAT `EX1907`)

Default normal IF filter width in DATA-U and DATA-L when WDH is off (NAR remains 300 Hz).

- **Kind:** `enum` · **Default:** `3000Hz` (`7`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `500Hz` | Stock 500 Hz DATA default width. |
| `1` | `800Hz` | 800 Hz DATA default width. |
| `2` | `1200Hz` | 1200 Hz DATA default width. |
| `3` | `1400Hz` | 1400 Hz DATA default width. |
| `4` | `1700Hz` | 1700 Hz DATA default width. |
| `5` | `2000Hz` | 2000 Hz DATA default width. |
| `6` | `2400Hz` | 2400 Hz DATA default width. |
| `7` | `3000Hz` | Full 3000 Hz passband for FT8/JS8/Winlink (default). |

<!-- menu-settings:end -->

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`menu-bus`](../menu-bus/README.md) (`19-07` / `0x51018`).
- **Conflicts:** None.
- **Stacks cleanly with:** [`band-filters`](../band-filters/README.md) (disjoint offsets: `band-filters` writes `0x00324A`–`0x00324B`, while `data-wide-default` writes `0x0033F9`), [`profiles`](../profiles/README.md), [`key-bus`](../key-bus/README.md), [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`shift-multi`](../shift-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), and all published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### Why stock DATA mode gets stuck at 500 Hz

In stock MAIN `01-10`, `data_width_selector` (`0x01F5FE`) returns a hard-coded fallback table index whenever `WDH` (`data_filter_flags` bit 1) is OFF — ignoring `data_normal_width_code` (`0xFF209F`) even if CAT software sends `SH0017;`. Stock uses index `9` (`500 Hz`) for the non-narrow fallback (unlike SSB's `2400 Hz`), and also initializes/resets `data_normal_width_code` to `9` in `filter_reset`, `function_reset_to_default`, the CAT `SH0000;` handler, and the factory-reset VFO template.

Changing those five 1-byte immediate constants from `0x09` (`500 Hz`) to `0x10` (`3000 Hz`) brings `DATA` mode's default width in line with modern 3 kHz digital waterfalls while keeping `NAR` (`0x05` = `300 Hz`) and full manual `WDH` control intact.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN hooks / edits | `0x01F62C`, `0x0033F6`, `0x004864`, `0x01CCCE` + `0x001E75 = 0x10` | Dynamic selector/reset/CAT `SH0000;` hooks; factory template stays `3000 Hz` (matching default `19-07`). |
| MAIN flash cave | `0x51D00` (428 B) | Dynamic DATA width helper and `19-07` descriptor (`MB_FLAG_VFO_REFRESH`). |
| Bus slot | `0x51018` (`menu-bus` slot 6 / `19-07`) | — |
| MAIN scratch RAM | `0xFF9550..0xFF9553` (4 B) | Cold-boot magic + cached preset `0..7`. |
| External SPI FRAM | `0x5B6E..0x5B6F` (2 B) | Magic `0xA6` + preset `0..7` (`500Hz`..`3000Hz`). |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all data-wide-default` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
