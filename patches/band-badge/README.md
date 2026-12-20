# Momentary Band Badge (`band-badge`, MAIN 01-10)

Briefly displays the active meter band (`160`, `80M`, `60M`, `40M`, `30M`,
`20M`, `17M`, `15M`, `12M`, `10M`, `6M`, `MW`, or `GEN`) in an unoccupied
side-badge slot for ~2 seconds after changing bands on receive, then clears
automatically.

Primarily designed as a companion to one-press `bandupdown` (`[BAND]` /
`[FAST]`+`[BAND]`), which bypasses the stock `BAND SELECT` grid. When the stock
`BAND SELECT` popup is used without `bandupdown`, its commit transition is
automatically suppressed so you don't see a redundant badge after the grid
closes. No new controls, stock hooks, PANEL changes, or FRAM. Simulator tested
only.

## Dependencies and bus slots

Build with [Lifecycle Bus](../lifecycle-bus/README.md) (slot 7 at `0x4821C`),
[Badge Bus 0.2](../badge-bus/README.md) (slot 4 at `0x4D010`), and
[Display Bus 0.2+](../display-bus/README.md).

## Behavior

- **Band labels (all 13 stock VFO band indices at `0xFF8CDA`):**
  `0` → `160`, `1` → `80M`, `2` → `60M`, `3` → `40M`, `4` → `30M`, `5` → `20M`,
  `6` → `17M`, `7` → `15M`, `8` → `12M`, `9` → `10M`, `10` → `6M`,
  `11` → `MW` (`< 1.8 MHz`), `12` → `GEN` (`2–56 MHz` general coverage).
- **Duration:** 200 nominal 10 ms lifecycle ticks (~2.0 s) on plain VFO receive.
  A second band change resets the timer and updates the label immediately.
- **Clearing and guards:** Silent at cold boot (`INIT` snapshots the starting
  band). Clears immediately on TX, global lifecycle `CANCEL`/`CLEANUP`, or when
  entering Menu, Alignment, Scan, Spectrum Scope, Memory, HOME, or QMB. Still
  ages out while hidden behind F-LIST so it never lingers on return.
- **Placement:** Single-row request on Badge Bus — automatically placed in an
  unoccupied `L0–L4` / `R0–R4` slot without displacing stock indicators,
  `voltmeter`, `P1/P2`, or higher-priority Badge Bus clients.

## Footprint

- MAIN code + label table: 348 bytes at `0x50600` (zero stock hooks).
- Volatile RAM: 4 bytes at `0xFF9086`–`0xFF9089` (no FRAM, no PANEL changes).

Requested by Thomas (DO5EX) in [Issue #186](https://github.com/rwjblue/ft-891-patches/issues/186) ·
Tracked in [Issue #218](https://github.com/rwjblue/ft-891-patches/issues/218) ·
[Bench checks](bench-card.md)
