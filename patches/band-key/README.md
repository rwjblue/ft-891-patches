# Band Key Mode (`band-key`) · MAIN 01-10 · simulator only

Lets you switch the `[BAND]` key at runtime via **Menu `19-05 BAND KEY`** (or CAT **`EX1905`**) between one-press band stepping (**`UP-DN`**, default) and the stock Band Select picker (**`PICKER`**, automatically enhanced if `mode-select` is also installed) — without reflashing to swap between `bandupdown` and `mode-select`'s picker.

> **Simulator-tested (`cpu`).** Verified in host C, H8SX CPU simulation, and full dual-MCU `RadioSim` (including stacking with `mode-select`). Not yet hardware-qualified on a physical FT-891; see [bench-card.md](bench-card.md).

## Operator Controls & Behavior

- **Menu `19-05 BAND KEY` / CAT `EX1905`:**
  - `0` (`PICKER`): Stock `[BAND]` press opens the Band Select popup (and uses `mode-select`'s per-band picker enhancements when `mode-select` is installed).
  - `1` (`UP-DN`, default):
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
