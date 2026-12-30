# ATAS-120A tuning (`atas-tune`)

On 40 meters the ATAS-120A can move past its best match while the
FT-891 is still deciding whether SWR has started rising. [N8JRD’s
proposal](https://github.com/rwjblue/ft-891-patches/issues/41) describes
a usable 2:1 SWR range only 15–30 kHz wide.
The patch slows the final approach, filters 5 W ADC jitter, avoids
forced 60-second retract recalibrations on fine-tune misses, and lets
you choose a target SWR.

> **Simulator tested (`v0.5.0`).** Simulator verified across 5 W ADC jitter, motor stiction/deadband, 20 m and 40 m narrow dips, bit-6 recalibration preservation, and legacy `0xA7` FRAM migration; awaiting physical FT-891 + ATAS-120A 20 m / 40 m bench re-verification after the Dist 23 `v0.4.0` field failure ([#373](https://github.com/rwjblue/ft-891-patches/issues/373)).

## How the search changes

1. **Coarse search (State 4).** Stock firmware looks for `swr10 < 21`.
   If the installation can only reach 2.2:1, the motor can run for 60 seconds
   in each direction. The patch stops the motor (`0x60`) and starts fine
   tuning at 2.7:1 or lower. It allows 45 seconds per direction.
2. **Fine tuning (State 6).** Stock firmware keeps driving at full speed
   until SWR rises for three consecutive 10 ms ticks. The motor can coast
   past a narrow dip. The patch waits 100 ms for coast-down and bias-T/ADC
   settling (averaging the last two settled 10 ms samples to damp 5 W ADC
   jitter), then drives adaptive band-aware pulses:
   - **Approach pulses (`> 2.2:1`, forward walk):** 60 ms below 10 MHz (40 m)
     or 80 ms on 30 m through 6 m, reliably overcoming coax bias-T capacitance
     and motor stiction.
   - **Fine pulses (`<= 2.2:1` and reverse walk):** 40 ms below 10 MHz or
     50 ms on 30 m through 6 m, up to 60 steps total (2.4–4.8 s cumulative
     motor-on travel) and up to 10 reverse retries across gear backlash.
   - **Reversal hysteresis and recovery:** ignores single-step `+0.1` flicker
     near resonance (`<= 2.0:1`) and always requires two consecutive worsening
     settled steps on the noisier `> 2.0:1` skirt before reversing (near
     resonance, a single `>= +0.2` jump still reverses promptly). Returning to
     `best_swr` when a numeric target or `MIN DIP` ceiling is still unmet
     continues stepping instead of aborting, and a single bounded recovery
     flips back to forward walk if the first reverse step climbs up-slope. A
     30 ms final micro-nudge centers an overshot reverse pass.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-01` — `ATAS TARGET` (CAT `EX1901`)

Target SWR threshold where smart ATAS-120A tuning stops.

- **Kind:** `enum` · **Default:** `<=1.5` (`1`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `<=1.3` | Tight 1.3:1 stop target for resonant setups. |
| `1` | `<=1.5` | Stop once SWR reaches 1.5:1 or lower (default). |
| `2` | `<=1.8` | Stop once SWR reaches 1.8:1 or lower. |
| `3` | `<=2.0` | Stop once SWR reaches 2.0:1 or lower. |
| `4` | `MIN DIP` | Search for the lowest achievable SWR dip. |

<!-- menu-settings:end -->

Persisted in two FRAM bytes (`0x5B60..0x5B61`, magic `0xA8`). Existing `v0.4.0`
records with magic `0xA7` migrate automatically to the new monotonic ordering
on boot (`<=1.5` → `1`, `<=1.8` → `2`, `<=2.0` → `3`, `MIN DIP` → `4`,
`<=1.3` → `0`).

## When a tune counts as a match

After the motor stops, State 6 waits 100 ms for coast and ADC settling. Every
completion path, including reverse retries and the 30 ms final nudge, checks
the **current** reading before beeping, saving the frequency or setting
tuned-valid. Fine-tune SWR rounds **up** to tenths so 1.51:1 cannot pass a
1.5:1 limit.

- Numeric presets require the settled reading to meet the selected limit.
- `MIN DIP` requires an observed minimum and a final reading no more than 0.1
  above that minimum, with a hard ceiling of 2.3:1. This allows one
  measurement step at the dip and covers the simulated 2.2:1 marginal-ground
  case. Coarse capture alone is not a match.

When State 6 finishes without meeting the selected target while RF power is
valid (for example, `<=1.3` on an antenna whose best match is 1.7:1, or 60
pulses exhausted without a hardware fault), the patch takes a **soft-fail**
exit: it stops the motor, drops the TX request, restores the pre-State-6
direction bit (bit 7 of `atas_persisted_flags`), plays the error tone, and
**preserves tuned-valid (bit 6 / `0x40`)**. When bit 6 is set, it also updates
the saved position frequency (`0x017E`) to an unmatchable odd-Hz marker
(`target_freq_hz ^ 1`) so stock State 0 keeps accurate band-direction tracking
without treating either the previously tuned frequency or the failed target
frequency as already tuned. That way returning to the previous frequency,
retrying the current frequency, or changing bands runs a normal search instead
of forcing a 60-second bottom-retract recalibration.

RadioSim exercises both recoveries and failed landings by controlling meter
inputs. It cannot establish actual backlash, motor travel or RF performance on
a physical installation.

## Stock checks and aborts

The hook at `0x01DF50` runs after `atas_overcurrent_check` (`0x01DFA4`)
checks `IO_PORTA` bit 7 for motor overcurrent or a stall at the end stop.
The patch leaves the 10 W ATAS power cap (`0x02BD4C`), State 8 cooldown
and manual UP/DOWN (States 9–15) alone. It requires ATAS in menu 16-15.

True hardware or RF faults—overcurrent, PLL unlock (`swr_display_flags` bit 6),
TX drop (`tx_rx_seq_state != 3`), low forward power (`adc_fwd_power_raw < 10`),
invalid preset index, or State 4 coarse timeout in both directions—still take
the stock `atas_abort_error` path (restoring any speculative State 6 bit-7 flip
and clearing tuned-valid bit 6 so the radio recalibrates when position is
unknown).

## Before a bench trial

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator),
run `mise -E h8 run verify-all atas-tune` from the repo root. The [bench card](bench-card.md)
separates the dummy-load checks from motor operation on a real antenna.

## Allocations

- **Requires:** [`menu-bus`](../menu-bus/README.md) (`19-01` / `0x51000`)
- **MAIN flash cave:** `0x42900` (1,668 B)
- **MAIN hook:** `0x01DF50` (`atas_tuner_task` → `atas_sequencer_step`)
- **MAIN RAM:** `0xFF9036..0xFF903F` (10 B)
- **External FRAM:** `0x5B60..0x5B61` (2 B: magic `0xA8`, migrates `0xA7` + preset index `0..4`)
