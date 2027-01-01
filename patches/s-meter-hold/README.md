# S-Meter Hold (MAIN 01-10)

![RadioSim FT-891 LCD strip showing single-row plain +10 peak S-meter badge in the right column between NAR and FST during TX alongside Menu 19-09 TX SMETER HOLD](../../docs/screenshots/s-meter-hold.png)

When you transmit, see a peak S-meter reminder badge from the last five seconds of receive for a configurable hold time (`OFF` / `3s` / `5s` / `10s` via Menu `19-09 TX SMETER HOLD` / CAT `EX1909`, default `5s`; RX rolling lookback stays 5 s). This setting controls only the TX reminder badge and does not change the stock RX S-meter bar peak-hold tick (Menu `02-05 PEAK HOLD`). No PANEL changes. `1.1.1` simulator tested (`1.0.0` radio tested, [bench-2026-12-23.md](../../docs/bench-2026-12-23.md)).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-09` — `TX SMETER HOLD` (CAT `EX1909`)

How long the pre-TX peak S-meter reminder badge remains visible while transmitting (RX lookback stays 5 s; does not change stock RX 02-05 PEAK HOLD).

- **Kind:** `enum` · **Default:** `5s` (`2`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Disable the TX peak S-meter badge. |
| `1` | `3s` | Hold peak S-meter badge for 3 seconds during TX. |
| `2` | `5s` | Hold peak S-meter badge for 5 seconds during TX (default). |
| `3` | `10s` | Hold peak S-meter badge for 10 seconds during TX. |

<!-- menu-settings:end -->

Build with [Badge Bus](../badge-bus/README.md), Display Bus 0.2, and [Menu Bus](../menu-bus/README.md).
Client slot 1 requests a single plain non-inverted row (`S0`–`S9` with `0xA0`,
or `+10`–`+60` with `0x80`, no `PK` header row), landing in the right column
(`R2`, or `R3` below `NAR` when narrow is active) by default. If there is no
space or no sample, nothing is shown. This is a reminder of the indicated peak,
not a signal report.

The normal RX meter call at 0x2B3DA supplies the same byte as the live
bar, including FM. Round it to 98 columns, then the nearest indicated
unit or 10 dB step (S0 at zero, +60 maximum). Use 50 maxima of 100 ms
each; the oldest sample can age out up to one bucket early. Wait 100 ms
for RX recovery. Reset on retune, mode or VFO change or leaving the
operating screen. The 0x15C6 observer uses the stock elapsed delta and
freezes the peak on display TX, including split. A hidden badge still
expires. Returning to RX starts a new history.

MAIN code: 1208 bytes at `0x4D500`. Volatile state: 64 bytes at `0xFF8F50` + 4-byte Menu cache at `0xFF9558`. FRAM: 2 bytes at `0x5B72..0x5B73`. Menu slot 8 (`19-09` / `0x51020`).

Suggested by Sebastián Delmont (KI2D). [Issue #144](https://github.com/rwjblue/ft-891-patches/issues/144) · [Checks](bench-card.md)
