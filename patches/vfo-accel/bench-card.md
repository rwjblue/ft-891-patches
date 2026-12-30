# Bench Verification Card — Progressive Main VFO Dial Acceleration (`vfo-accel`)

- **Patch:** `patches/vfo-accel` (`v0.1.0`, MAIN `01-10`, requires `menu-bus`)
- **Menu / CAT:** `19-15 VFO ACCEL` / `EX1915` (`0 = OFF` default, `1 = ON`)
- **Safety:** RX-only bench check. No RF transmission required (except optional
  dummy-load check that TX/MOX/SPLIT stay unboosted).

## Hardware Setup

1. FT-891 flashed with `menu-bus` + `vfo-accel` (and optionally your normal
   Recommended stack).
2. Dummy load or receive antenna on HF (20 m USB at `14.200.00 MHz`, 40 m CW at
   `7.030.00 MHz`, 10 Hz SSB / 5–10 Hz CW step).
3. Small tape mark on the main VFO knob bezel to repeat the same physical arc.

## Checklist

1. **Default OFF & Menu UI:**
   - Fresh boot: open Menu **`19-15 VFO ACCEL`**. Confirm it reads **`OFF`**
     with the default indicator dot.
   - Compare slow and quick spins across the marked arc with `19-15 OFF` against
     stock firmware — travel must match.
2. **Enable ON & Persistence:**
   - Set `19-15 VFO ACCEL` to **`ON`** and commit. Power-cycle the radio and
     verify `19-15` stays **`ON`** (or query `EX1915;` → `EX19151;`).
   - Edit `19-15` and tap **`[CLAR]`** — confirm it resets to **`OFF`**.
     Re-enable **`ON`** for the dial tests below.
3. **Slow Fine Tuning (20 m USB & 40 m CW, both directions):**
   - Slowly turn the main dial across the marked arc up and down.
   - Verify exact fine-step travel (identical to `OFF`) with no jumps,
     overshoot, or extra motion after stopping.
4. **Fast Spin & Immediate Fine Reversal:**
   - Spin briskly across the same marked arc up and down. Confirm measurably
     greater frequency travel than `OFF`.
   - Reverse direction immediately after a fast spin — confirm instant fine `1×`
     correction with zero coast or catch-up.
   - Listen for any added synthesizer muting/clicks or LCD lag.
5. **Excluded Paths (all must stay stock `1×`):**
   - Press **`[FAST]`** — confirm fixed FAST step (never multiplied).
   - Enable **SPLIT**, **Clarifier**, **VFO Lock**, **AM / FM / DATA**, **Band
     Scope**, or **Memory** (turning dial enters Memory Tune unboosted).
   - Open **Band Select** (`[BAND]` when stock/picker mode is active) and **Mode
     Select** (long-hold `[BAND]`, or `MODS → MODE` + `SSB SIDEBAND` when
     `mode-select` is installed). Spin the main dial briskly inside each popup
     with `EX19150;` vs `EX19151;` and confirm identical `1:1` cursor stepping
     plus a clean `1×` first VFO turn immediately after selecting or cancelling
     (no carry-over burst).
   - Send CAT `EU005;` / `ED002;` — confirm exact `+50 Hz` / `-20 Hz` at 10 Hz
     step.

## Physical Dial Feel Calibration Targets (`v0.1.0` → `v0.2.0`)

Current `v0.1.0` curve parameters (`patches/vfo-accel/vfo_accel.h` / `entry.s`):
- **`2×` engage / drop:** `≥ 160` counts/s (2 consecutive same-direction
  intervals) / `< 120` counts/s
- **`4×` engage / drop:** `≥ 360` counts/s (2 consecutive same-direction
  intervals) / `< 270` counts/s
- **Caps & reset:** `+16` extra normal steps per report, `127` boosted total
  cap, `80 ms` idle reset

During the next physical FT-891 bench session (20 m USB, 10 Hz step, marked
bezel arc), capture objective encoder turn rates (counts/s) and feel notes so
any `v0.2.0` threshold tuning is grounded in real-hardware measurements:

| Gesture | Target Behavior | Current `v0.1.0` Threshold | Measured Counts/s & Travel (`OFF` vs `ON`) | Feel / Adjustment Notes |
| --- | --- | --- | --- | --- |
| **Slow fine-tuning** (zero-beating SSB/CW) | Strictly `1×` — zero accidental `2×` engagement | `< 160` counts/s | _record_ | _record_ |
| **Deliberate brisk spin** (scanning across a band segment) | Smooth `2×` engagement without jumpiness | `≥ 160` enter / `< 120` drop | _record_ | _record_ |
| **Rapid full-wrist spin** (QSY across 50–150 kHz) | Controlled `4×` engagement, instant `1×` on reversal | `≥ 360` enter / `< 270` drop (`+16` cap) | _record_ | _record_ |
| **Band Select & Mode Select popups** (`EX19150;` vs `EX19151;`) | Identical `1:1` cursor speed inside popup and clean `1×` first VFO turn after exit | Excluded via `panel_popup_screen_flags` (`0xF8`) + immediate history reset | _record_ | _record_ |

Also note physical counts-per-revolution feel, any PANEL encoder report bunching
at fast wrist speeds, and whether the `160/360` entry or `120/270` drop
thresholds should shift before moving `vfo-accel` out of `cpu` status.
