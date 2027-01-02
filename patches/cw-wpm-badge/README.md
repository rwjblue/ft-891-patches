# Live CW Keyer Speed (WPM) Badge (`cw-wpm-badge`) · MAIN 01-10

![RadioSim FT-891 LCD showing the live two-row WPM / 20 CW speed badge in CW mode](../../docs/screenshots/cw-wpm-badge.png)

[Issue #391](https://github.com/rwjblue/ft-891-patches/issues/391)
· [Test checklist](bench-card.md)

Displays your active CW keyer speed (`WPM` stacked over the numeric speed,
`4`–`60`) directly on the operating screen whenever the radio is in **CW** or
**CW-R** mode so you can check sending speed at a glance without opening
F-LIST (`WPM`).

> **Simulator tested (`0.1.0`).** Verified in host C, H8SX CPU sim, and
> Dual-MCU RadioSim acceptance. Physical radio bench verification pending; see
> [bench-card.md](bench-card.md).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-33` — `CW WPM BADGE` (CAT `EX1933`)

Show the live CW keyer speed (WPM) side badge in CW and CW-R operating modes.

- **Kind:** `bool` · **Default:** `ON` (`1`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Hide the CW WPM side badge. |
| `1` | `ON` | Show the two-row WPM side badge in CW and CW-R modes (default). |

<!-- menu-settings:end -->

## Operator Behavior & Placement

- **Mode gated:** Shown only in **CW** and **CW-R** modes; automatically
  hidden on SSB, AM, FM, RTTY, and DATA.
- **Two-row plain badge:** Renders `WPM` above the numeric speed (`4`–`60`,
  centered) in non-inverted text matching `swr-hold` and `s-meter-hold`. Never
  collapses to an ambiguous single-row shorthand such as `20W`.
- **Live updates:** Reads `cw_key_speed_wpm` directly, so adjustments from
  F-LIST `WPM` / `MULTI` or CAT `KS;` appear immediately on the next operating
  frame.
- **Clean Badge Bus stacking:** Registered at Badge Bus slot 4 (`0x4D010`).
  Lands in the right-hand badge column (`R2/R3` below the voltmeter and above
  `FST`) when free, and yields cleanly to stock badges (`NAR`, `FST`),
  `swr-hold`, `s-meter-hold`, `us-60m-vfo`, `P1`/`P2`, scope, popups, menus,
  and alignment screens.
- **Optional toggle:** Controlled via **Menu `19-33 CW WPM BADGE`** (CAT
  `EX1933`, default `ON`), persisted in 2 B external SPI FRAM (`0x5EDE..0x5EDF`).

## Allocations

- **Requires:** [`badge-bus`](../badge-bus/README.md) (slot 4 / `0x4D010`),
  [`menu-bus`](../menu-bus/README.md) (`19-33` / `0x51080`)
- **MAIN flash cave:** `0x4E500` (see [`patch.toml`](patch.toml))
- **MAIN scratch RAM:** `0xFF9984..0xFF9987` (4 B: cold-boot magic + enabled + pad)
- **External SPI FRAM:** `0x5EDE..0x5EDF` (2 B: magic `0xA6` + enabled `0|1`)
- **PANEL / DSP flash:** `0 B`
