# ATAS-120A tuning (`atas-tune`)

On 40 meters the ATAS-120A can move past its best match while the
FT-891 is still deciding whether SWR has started rising. [N8JRD’s
proposal](https://github.com/rwjblue/ft-891-patches/issues/41) describes
a usable 2:1 SWR range only 15–30 kHz wide.
The patch slows the final approach and lets you choose a target SWR.

> **Partial physical radio run.** Converged cleanly across all bands above 40 m (30 m `MIN DIP` → `1.5:1`) with confirmed pulsed fine-tuning on a physical FT-891 + ATAS-120A on [2026-12-26 (Dist 20 `09KJQ1GK3M`)](../../docs/bench-2026-12-26.md); 40 m sharp-dip comparison against stock remains open.

## How the search changes

1. **Coarse search (State 4).** Stock firmware looks for `swr10 < 21`.
   If the installation can only reach 2.2:1, the motor can run for 60 seconds
   in each direction. The patch stops the motor (`0x60`) and starts fine
   tuning at 2.7:1 or lower. It allows 45 seconds per direction.
2. **Fine tuning (State 6).** Stock firmware keeps driving at full speed
   until SWR rises for three consecutive 10 ms ticks. The motor can coast
   past a narrow dip. The patch waits 80 ms, then moves in 20 ms pulses
   below 10 MHz or 40 ms pulses on 30 m through 6 m. It waits 80 ms after
   each pulse and can reverse one step after passing the minimum.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-01` — `ATAS TARGET` (CAT `EX1901`)

Target SWR threshold where smart ATAS-120A tuning stops.

- **Kind:** `enum` · **Default:** `<=1.5` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `<=1.5` | Stop once SWR reaches 1.5:1 or lower (default). |
| `1` | `<=1.8` | Stop once SWR reaches 1.8:1 or lower. |
| `2` | `<=2.0` | Stop once SWR reaches 2.0:1 or lower. |
| `3` | `MIN DIP` | Search for the lowest achievable SWR dip. |
| `4` | `<=1.3` | Tight 1.3:1 stop target for resonant setups. |

<!-- menu-settings:end -->

Persisted in two FRAM bytes (`0x5B60..0x5B61`).

## When a tune counts as a match

After the motor stops, State 6 waits 80 ms for coast and ADC settling. Every completion path, including the reverse retry limit and the last 10 ms nudge, checks the **current** reading before beeping, saving the frequency or setting tuned-valid. Fine-tune SWR rounds **up** to tenths so 1.51:1 cannot pass a 1.5:1 limit.

- Numeric presets require the settled reading to meet the selected limit.
- MIN DIP requires an observed minimum and a final reading no more than 0.1 above that minimum, with a hard ceiling of 2.3:1. This allows one measurement step at the dip and covers the simulated 2.2:1 marginal-ground case. Coarse capture alone is not a match.

A failed check follows the stock abort path: stop the motor, drop the TX request, clear tuned-valid, and leave the previous frequency unchanged. After cooldown you can retry on the same frequency. RadioSim exercises both recoveries and failed landings by controlling meter inputs. It cannot establish actual backlash, motor travel or RF performance on a physical installation.

## Stock checks and aborts

The hook at `0x01DF50` runs after `atas_overcurrent_check` (`0x01DFA4`)
checks `IO_PORTA` bit 7 for motor overcurrent or a stall at the end stop.
The patch leaves the 10 W ATAS power cap (`0x02BD4C`), State 8 cooldown
and manual UP/DOWN (States 9–15) alone. It requires ATAS in menu 16-15.

Below 10 raw forward-power counts, the SWR reading is invalid. Low power
at the final check or 40 pulses without a match sends the radio into the
stock error cooldown without saving a frequency.

## Before a bench trial

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator),
run `mise -E h8 run verify-all atas-tune` from the repo root. The [bench card](bench-card.md)
separates the dummy-load checks from motor operation on a real antenna.

## Allocations

- **Requires:** [`menu-bus`](../menu-bus/README.md) (`19-01` / `0x51000`)
- **MAIN flash cave:** `0x42900` (1,296 B)
- **MAIN hook:** `0x01DF50` (`atas_tuner_task` → `atas_sequencer_step`)
- **MAIN RAM:** `0xFF9036..0xFF903F` (10 B)
- **External FRAM:** `0x5B60..0x5B61` (2 B: magic `0xA7` + preset index `0..4`)
