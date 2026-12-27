# Progressive Main VFO Dial Acceleration (`vfo-accel`)

MAIN `01-10` mod on top of [`menu-bus`](../menu-bus/README.md) that adds opt-in
progressive main-dial tuning acceleration (**Menu `19-15 VFO ACCEL`** / CAT
**`EX1915`**, default **`OFF`**) so a quick spin of the physical VFO dial sweeps
faster across SSB and CW bands while slow turns keep the exact fine step.

> **Simulator-tested (`cpu`).** Verified on host C tests, the `h8sx_elf_run` CPU
> simulator, and dual-MCU `RadioSim` acceptance tests. Not yet verified on a
> physical FT-891; see the [bench card](bench-card.md).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-15` — `VFO ACCEL` (CAT `EX1915`)

Progressive physical main-dial speed acceleration (1x/2x/4x) in simplex plain-VFO SSB/CW RX.

- **Kind:** `bool` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Stock 1x physical main-dial tuning (default). |
| `1` | `ON` | Enable progressive 1x/2x/4x physical main-dial acceleration in simplex plain-VFO SSB/CW RX. |

<!-- menu-settings:end -->

## What it does

- **Opt-in (`OFF` by default):** Controlled by Menu **`19-15 VFO ACCEL`**
  (`OFF` / `ON`, CAT `EX19150;` / `EX19151;`). Persists only the setting in 4 B
  of versioned, complemented FRAM (`0x5EC0..0x5EC3`); never saves motion history.
  Erased or corrupt FRAM and `[CLAR]` reset on `19-15` return `OFF`. Operating
  Profiles leave the setting alone.
- **No screen changes:** Keeps the stock 160×48 operating screen untouched (no
  new badge, soft-key label, or popup).
- **Physical main dial in simplex plain-VFO SSB/CW RX only:** Accelerates only
  physical main-dial turns on the normal, unlocked, simplex, plain-VFO RX screen
  in LSB, USB, CW-U, or CW-L (on either VFO-A or VFO-B) with `[FAST]` off and
  Clarifier inactive.
- **Hysteresis curve (starting v1 parameters, pending bench tuning):**
  - Tiers: **`1×` / `2×` / `4×`** of the accepted report's step count.
  - Enter `2×` / `4×` after **two consecutive same-direction intervals** at or
    above **`160` / `360` counts/s** (exact integer cross-multiplication).
  - Drop `4× → 2×` below **`270` counts/s** and return to `1×` below
    **`120` counts/s**.
  - Add at most **`+16`** extra normal steps per report and cap boosted total
    at **`127`** without truncating unboosted stock counts.
  - First movement, direction reversal, zero/invalid interval, `≥ 80 ms` idle,
    ambiguous `0x80` encoder delta, PANEL resync, exclusion entry, VFO/band/mode
    changes, or unrelated retunes immediately use stock `1×` and clear history.
- **Stock paths untouched:** `[FAST]`, VFO Lock, SPLIT/TXW, Clarifier RIT/XIT,
  `MULTI` / Quick Dial, Memory/MT/HOME/QMB/PMS transitions, scan, Scope,
  numbered Menu, popups/pickers, AM/FM/RTTY/DATA, CAT `ED`/`EU`, mic `UP`/`DN`,
  direct CAT tuning, and TX remain 100% stock.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL, DSP, timer ISR, or Lifecycle Bus
  changes).
- **Requires:** [`menu-bus`](../menu-bus/README.md).
- **Conflicts:** None.
- **Stacks cleanly with:** [`vfo-dial-steps`](../vfo-dial-steps/README.md),
  [`smart-quick-dial`](../smart-quick-dial/README.md), upstream
  `ft891_quickdial_fine` (separately from `smart-quick-dial`),
  [`mode-select`](../mode-select/README.md),
  [`clar-xit`](../clar-xit/README.md),
  [`softkey-pages`](../softkey-pages/README.md),
  [`function-pages`](../function-pages/README.md),
  [`profiles`](../profiles/README.md), and published `891flash` mods.

## Footprint

| Resource | Usage |
| --- | --- |
| Menu Bus slot | Slot 14 (`0x51038`) → Menu `19-15 VFO ACCEL` / CAT `EX1915` |
| MAIN flash cave | `0x55000` (erased high flash) |
| MAIN hooks | `0x0015CE` (`scope_sweep_task`), `0x00B528` (`main_dial_handler`), `0x00B6A4` (`vfo_rx_step_by_dial`), `0x026222` (`panel_encoders_sync_baseline`, ISR-safe) |
| MAIN scratch RAM | `0xFF9620`–`0xFF9637` (24 B) |
| External SPI FRAM | `0x5EC0`–`0x5EC3` (4 B: `'V'`, `0x01`, `enabled`, `~enabled`) |

## Verification

```sh
mise -E h8 run verify-all vfo-accel
mise -E h8 run test-acceptance --assert-contracts vfo-accel
```
