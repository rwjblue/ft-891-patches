# Rolling Average Meter (Ghost Meter, `meter-avg`)

![RadioSim FT-891 USB LCD strip showing the 2x3 pixel rolling average notch inside a surging live S-meter bar, and the shorter 2x3 average tick between a lower live bar and taller 2x5 stock peak-hold marker on a dip](../../docs/screenshots/meter-avg.png)

**Version 0.1.0: simulator tested only. No physical radio evidence.**

Adds a small 1-second rolling average marker directly on the existing primary
meter bar on RX S-meter and optionally TX PO
([#337](https://github.com/rwjblue/ft-891-patches/issues/337)). Leaves the live
bar, stock `02-05 PEAK HOLD`, warnings (`HI-SWR`, `WAIT`), popups/toasts,
Dual TX's second bar, S-Meter/SWR Hold badges, and the voltmeter untouched.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-17` — `METER AVG` (CAT `EX1917`)

Rolling 1-second average marker on the primary meter bar (OFF, RX S-meter, or RX+PO).

- **Kind:** `enum` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Disable the rolling average meter marker (default). |
| `1` | `RX` | Show 1-second rolling average on the RX S-meter. |
| `2` | `RX+PO` | Show 1-second rolling average on RX S-meter and primary TX PO. |

<!-- menu-settings:end -->

## Controls

Choose **Menu 19-17 → METER AVG** (or CAT `EX19170;` = `OFF`, `EX19171;` = `RX`, `EX19172;` = `RX+PO`).

- `CLAR` in edit mode restores `OFF`. Only the setting persists in FRAM, never
  meter history.
- Standard Menu Bus shortcuts (`A`/`B`/`C`, `F + A/B/C`, `F + MULTI`) work
  automatically when installed.
- Shows average indicated bar deflection, not dBm, automatic signal reports,
  average RF watts, or PEP. TX SWR, ALC, COMP, and ID remain stock.

## Display and reset behavior

- **2×3 px marker (`y=27..29`):** XORs `0x38` inside the 5-px (`0x7c`)
  primary bar footprint (`x=41..138`) so it appears as a crisp 2×3 white notch
  inside the black bar and a short 2×3 black tick beyond it, keeping bar edges
  and scale labels readable.
- **Peak and overlay priority:** Hides if it would overlap or touch an active
  stock `02-05 PEAK HOLD` marker, and always draws before `draw_screen_overlays`
  so `HI-SWR`, `WAIT`, DSP/SQL popups, QMB banners, and toasts win.
- **Fresh start on context change:** Clears on RX↔TX, retune, band/mode/VFO/memory/split
  or effective meter change, CW gate gaps, scan, scope, service alignment,
  tuner/ATAS forced-SWR overrides, Quick Tune/SWR Sweep, or invalid TX gate/fault
  states. Discards the first 100 ms of continuously eligible input after a reset,
  begins displaying after 10 fresh valid samples, ages missed buckets by elapsed
  time without duplicating values, and clears after 150 ms without valid updates.

## Technical details

- **MAIN `01-10`:** Wraps `meter_update_task` at `0x02a8ac` (sampling
  `panel_meter_value` `0xff2444` on real `dial_motion_flags` bit 0 ticks),
  maintains a 100-bucket elapsed-time ring in 136 B RAM (`0xff9700..0xff9788`),
  and publishes payload byte `171` (`0` hidden, `1..99` → columns `0..98`) via
  `display-bus` slot 4 (`0x44310`), sending frames only when the visible marker
  moves or clears.
- **PANEL `01-01`:** Wraps `0x0024c2` (`draw_meter_and_scale`), `0x007f7c`
  (`tick_meter_decay`), and `0x0080e8` (`tick_meter_peak_hold`) with 0 B PANEL
  RAM, gated on `operating_message_tag == 0x20`. Safe across mixed MAIN/PANEL
  flashes (stock PANEL ignores byte 171; patched PANEL hides byte `0`).
- **Allocations:** MAIN cave at `0x57000`, PANEL cave at `0x11000`, 136 B MAIN
  RAM (`0xff9700..0xff9788`), 4 B FRAM (`0x5ec8..0x5ecc`), Menu Bus slot 16
  (`0x51040`, Menu `19-17`), Display Bus slot 4 (`0x44310`).

## Reproduce

```sh
mise -E h8 run verify-all display-bus meter-avg
mise -E h8 run test-acceptance --assert-contracts meter-avg
```

See [bench-card.md](bench-card.md) for unperformed physical radio checks.
