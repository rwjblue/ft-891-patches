# `atas-tune` — Smart ATAS-120A Tuning (Configurable SWR Target & 40 m Soft-Landing)

> **Status:** `cpu` simulated (dual-MCU `RadioSim` against real MAIN `01-10` + PANEL `01-01` firmware with a virtual antenna model and injected meter samples); **NOT yet bench-tested on a physical FT-891 / ATAS-120A**.

Fixes the two linked **ATAS-120A** pain points in stock FT-891 firmware — especially on **40 meters**, where the electrically short whip has a razor-sharp ~15–30 kHz SWR null (proposed by N8JRD in [#41](https://github.com/rwjblue/ft-891-patches/issues/41)):

1. **40 m overshoot:** Stock State 6 keeps driving the motor at 100% full speed past the bottom of the valley waiting for 3 consecutive 10 ms rising ticks; combined with mechanical coast-down inertia, the whip overshoots up the far wall and declares `TUNE COMPLETE` at high SWR.
2. **2-minute runaway cycles:** Stock State 4 only captures below `2.0:1` (`swr10 < 21`); if the whip zooms past the narrow 40 m null or a mobile/portable ground plane only reaches `2.2:1`, stock drives into the end-stop for 60 s, reverses, and drives another 60 s.

## What It Changes

- **Wider coarse capture (State 4):** Captures into fine tuning at **`< 2.8:1`** (`<= 2.7:1`) instead of `< 2.1:1`, immediately braking the motor (`0x60` stop voltage) on capture and capping per-direction coarse search timeout at 45 s (down from 60 s).
- **Band-aware pulsed fine-tune + 1-tap reverse step-back (State 6):** After an 80 ms coast+ADC settle, crawls in **`20 ms`** micro-pulses on `< 10 MHz` (40 m) or **`40 ms`** pulses on 30 m–6 m, settling 80 ms after every burst. If a burst steps past the minimum, flips direction and steps back cleanly into the null.
- **Configurable SWR stop target (`[F]` + `[V/M]`):** Cycles 5 presets persisted in 2 B FRAM (`0x5B60..0x5B61`) with a live 1.5 s operating-screen banner:
  - `0` (default): `<= 1.5:1` (`ATAS SWR<=1.5`)
  - `1`: `<= 1.8:1` (`ATAS SWR<=1.8`)
  - `2`: `<= 2.0:1` (`ATAS SWR<=2.0`)
  - `3`: `MIN` dip-seek (`ATAS: MIN DIP`) — seek the lowest observed SWR, then check the settled reading after stepping back
  - `4`: `<= 1.3:1` (`ATAS SWR<=1.3`)

## When a tune counts as a match

After the motor stops, State 6 waits 80 ms for coast and ADC settling. Every completion path, including the reverse retry limit and the last 10 ms nudge, checks the **current** reading before beeping, saving the frequency or setting tuned-valid. Fine-tune SWR rounds **up** to tenths so 1.51:1 cannot pass a 1.5:1 limit.

- Numeric presets require the settled reading to meet the selected limit.
- MIN DIP requires an observed minimum and a final reading no more than 0.1 above that minimum, with a hard ceiling of 2.3:1. This allows one measurement step at the dip and covers the simulated 2.2:1 marginal-ground case. Coarse capture alone is not a match.

A failed check follows the stock abort path: stop the motor, drop the TX request, clear tuned-valid, and leave the previous frequency unchanged. After cooldown you can retry on the same frequency. RadioSim exercises both recoveries and failed landings by controlling meter inputs. It cannot establish actual backlash, motor travel or RF performance on a physical installation.

## Safety Invariants

- **`atas_overcurrent_check` (`0x01DFA4`) is 100% untouched:** Our hook sits at `0x01DF50` (`jsr atas_sequencer_step`), which runs strictly *after* stock checks `IO_PORTA` bit 7 for motor overcurrent / end-stop stall.
- **10 W ATAS TX power cap (`0x02BD4C`), State 8 cooldown (`0x60` -> `0x00`), and manual UP/DOWN (States 9–15) remain 100% stock.**
- Below 10 raw forward-power counts the SWR reading is invalid. A low-power settle or 40 pulses without a target match or confirmed MIN dip takes the stock error cooldown without saving the frequency. Retry TNR on the same frequency.
- **Completely inert when Menu `16-15 TUNER SELECT != ATAS`.**

## Allocations

- **Requires:** [`key-bus`](../key-bus/README.md) (`f_chord[9]` at `0x40224`)
- **MAIN flash cave:** `0x42900` (1,464 B)
- **MAIN hooks:** `0x01DF50` (`atas_tuner_task` → `atas_sequencer_step`), `0x022F4E` (`panel_build_operating_payload` banner overlay)
- **MAIN RAM:** `0xFF9036..0xFF903F` (10 B)
- **External FRAM:** `0x5B60..0x5B61` (2 B: magic `0xA7` + preset index `0..4`)
