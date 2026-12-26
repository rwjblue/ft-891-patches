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
   - Send CAT `EU005;` / `ED002;` — confirm exact `+50 Hz` / `-20 Hz` at 10 Hz
     step.
6. **Threshold Feel Notes:**
   - Record physical counts-per-revolution feel, whether `160/360` entry and
     `120/270` drop thresholds feel natural on the physical encoder, and whether
     any report bunching or tuning feel adjustments are needed for `v0.2.0`.
