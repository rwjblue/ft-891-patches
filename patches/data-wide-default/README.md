# DATA Mode 3000 Hz Default Width (`data-wide-default`)

Fixes the FT-891's **500 Hz `DATA-U` / `DATA-L` default filter width**, making `DATA` mode open at a full **3000 Hz** waterfall passband out of the box for FT8, FT4, JS8Call, Winlink, and VARA HF — without needing to manually enable `WDH` and crank it to 3000 Hz on every band.

> **Simulator-tested (`cpu`). No functional radio test** on [2026-12-12, MAIN build `0CC-000QW3`](../../docs/bench-2026-12-12.md) (v0.1, `cc31a1bc1333…` only). Installed but DATA width was not exercised. See the [open bench checks](bench-card.md).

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

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** None (standalone).
- **Conflicts:** None.
- **Stacks cleanly with:** [`band-filters`](../band-filters/README.md) (disjoint offsets: `band-filters` writes `0x00324A`–`0x00324B`, while `data-wide-default` writes `0x0033F9`), [`profiles`](../profiles/README.md), [`key-bus`](../key-bus/README.md), [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`idle-multi`](../idle-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), and all published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### Why stock DATA mode gets stuck at 500 Hz

In stock MAIN `01-10`, `data_width_selector` (`0x01F5FE`) returns a hard-coded fallback table index whenever `WDH` (`data_filter_flags` bit 1) is OFF — ignoring `data_normal_width_code` (`0xFF209F`) even if CAT software sends `SH0017;`. Stock uses index `9` (`500 Hz`) for the non-narrow fallback (unlike SSB's `2400 Hz`), and also initializes/resets `data_normal_width_code` to `9` in `filter_reset`, `function_reset_to_default`, the CAT `SH0000;` handler, and the factory-reset VFO template.

Changing those five 1-byte immediate constants from `0x09` (`500 Hz`) to `0x10` (`3000 Hz`) brings `DATA` mode's default width in line with modern 3 kHz digital waterfalls while keeping `NAR` (`0x05` = `300 Hz`) and full manual `WDH` control intact.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN in-place edits | 5 × 1 B (`0x001E75`, `0x0033F9`, `0x004867`, `0x01CCB7`, `0x01F62D`) | Single-byte immediate updates (`0x09` → `0x10`). |
| MAIN flash cave | `0 B` | No cave needed. |
| MAIN scratch RAM | `0 B` | — |
| External SPI FRAM | `0 B` | — |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all data-wide-default` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
