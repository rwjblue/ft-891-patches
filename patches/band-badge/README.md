# Momentary Band Badge (`band-badge`, MAIN 01-10)

![RadioSim FT-891 LCD showing centered top-center 20M momentary band toast on receive](../../docs/screenshots/band-badge.png)

Briefly displays the active meter band (`160M`, `80M`, `60M`, `40M`, `30M`,
`20M`, `17M`, `15M`, `12M`, `10M`, `6M`, `MW`, or `GEN`) in the stock
10-character centered top-center toast box (the same banner style as Quick Tune's
`STABLE` toast) for ~2 seconds after every band change on receive, then clears
automatically.

Shows on **all** VFO receive band changes — whether from stock `BAND SELECT`
(`PICKER`), `band-key` `UP-DN`, `bandupdown`, VFO boundary tuning, or CAT —
without occupying any side-badge slot. No new controls, stock hooks, PANEL
changes, or FRAM.

## Dependencies and bus slots

Build with [Lifecycle Bus](../lifecycle-bus/README.md) (slot 7 at `0x4821C`)
and [Display Bus 0.6+](../display-bus/README.md) (slot 6 at `0x44318`). Does
not require Badge Bus.

## Behavior

- **Band labels (all 13 stock VFO band indices at `0xFF8CDA`, centered in the
  10-character top-center toast):**
  `0` → `160M`, `1` → `80M`, `2` → `60M`, `3` → `40M`, `4` → `30M`, `5` → `20M`,
  `6` → `17M`, `7` → `15M`, `8` → `12M`, `9` → `10M`, `10` → `6M`,
  `11` → `MW` (`< 1.8 MHz`), `12` → `GEN` (`2–56 MHz` general coverage).
- **Duration:** 200 nominal 10 ms lifecycle ticks (~2.0 s) on plain VFO receive.
  A second band change resets the timer and updates the toast immediately.
- **Stock `BAND SELECT` picker:** While the `BAND SELECT` grid is open, any
  prior toast clears and the pre-picker band baseline is preserved so committing
  a new band displays the centered toast as soon as the grid closes. Cancelling
  on the same band stays quiet.
- **Clearing and non-destructive yielding:** Silent at cold boot (`INIT`
  snapshots the starting band). Clears immediately on TX, global lifecycle
  `CANCEL`/`CLEANUP`, or when entering Menu, Alignment, F-LIST, Mode Select,
  Quick List, DSP/SQL popup, Scan, Spectrum Scope, Memory, HOME, or QMB. Yields
  without writing if any stock overlay (`op_overlay_flags & 0x67`), Menu
  Favorites toast, Quick Tune notice, HI-SWR/PLL alarm, or TX frame is active.

## Footprint

- MAIN code + label table: 428 bytes at `0x50600` (zero stock hooks).
- Volatile RAM: 4 bytes at `0xFF9086`–`0xFF9089` (no FRAM, no PANEL changes).

Requested by Thomas (DO5EX) in [Issue #186](https://github.com/rwjblue/ft-891-patches/issues/186) ·
Tracked in [Issue #218](https://github.com/rwjblue/ft-891-patches/issues/218) and
[Issue #348](https://github.com/rwjblue/ft-891-patches/issues/348) ·
[Bench checks](bench-card.md)
