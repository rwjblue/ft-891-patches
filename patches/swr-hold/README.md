# SWR Hold (MAIN 01-10)

![RadioSim FT-891 LCD showing plain non-inverted SWR 1.5 in the right badge column on RX after transmit](../../docs/screenshots/swr-hold.png)

See the highest valid indicated SWR for a configurable hold time (`OFF` / `3s` / `5s` / `10s` / `15s` via Menu `19-08 SWR HOLD` / CAT `EX1908`, default `10s`) after returning to receive, regardless of the selected meter. No PANEL changes. `1.1.0` simulator tested (`1.0.0` radio tested, [bench-2026-12-26.md](../../docs/bench-2026-12-26.md)).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-08` — `SWR HOLD` (CAT `EX1908`)

How long the peak TX SWR badge remains visible after returning to receive.

- **Kind:** `enum` · **Default:** `10s` (`3`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Disable the post-TX SWR hold badge. |
| `1` | `3s` | Hold peak SWR badge for 3 seconds. |
| `2` | `5s` | Hold peak SWR badge for 5 seconds. |
| `3` | `10s` | Hold peak SWR badge for 10 seconds (default). |
| `4` | `15s` | Hold peak SWR badge for 15 seconds. |

<!-- menu-settings:end -->

Build with [Badge Bus](../badge-bus/README.md), Display Bus 0.2,
[SWR Meter](../swr-meter/README.md), and [Menu Bus](../menu-bus/README.md). Badge slot 0 requests plain non-inverted `SWR` over `1.5` (`0x80` flags, landing in the right column `R2/R3` by default)
or just `1.5` if only one row fits. Coverage doesn't pause the timer. A new
transmission, a manual retune, mode or VFO change or restart clears it.
No valid reading means no badge. This is not a calibration or protection tool.

The normal TX meter call at 0x2B3F6 follows acquisition of both detector
bytes. Ignore the first 30 ms of a continuous gate, full-scale inputs,
low forward power, missing correction and corrected reverse overflow.
Use the shared Q7 ratio floor, saturating valid high readings at 9.9.
A hardware fault, tuner session or service mode cancels collection.
HI-SWR retains display priority; the warning alone does not erase a peak. The
settling guard is a simulator policy, not evidence of detector settling.
0x15C2 observes the sequencer and the elapsed scheduler delta, not PTT
or frame counts. The RX identity stays unchanged across split TX.

MAIN code: 552 bytes at `0x4D200` + 316 bytes at `0x52400`. Volatile state: 10 bytes at `0xFF8F44` + 4-byte Menu cache at `0xFF9554`. FRAM: 2 bytes at `0x5B70..0x5B71`. Menu slot 7 (`19-08` / `0x5101C`).

Suggested by Sebastián Delmont (KI2D). [Issue #143](https://github.com/rwjblue/ft-891-patches/issues/143) · [Checks](bench-card.md)
