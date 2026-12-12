# Bench verification card: `quick-tune`

> **RF & hardware safety warning:** Perform ALL initial tests into a verified **50 Ω dummy load** through an **inline RF wattmeter / SWR meter** and a **DC voltmeter** (or DC block + meter) on the SO-239 center conductor. Keep a verified stock `AH065_M_V0110.SFL` image ready before flashing.

## Pre-flight

- [ ] Check the [separate Quick Tune test gate](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/bench-playbook.md#step-2e--quick-tune-separate-tx-test). Confirm the exact build includes the [abort fix](https://github.com/rwjblue/ft-891-patches/issues/43) and passes its simulator tests. A simulated power target isn't a peak RF measurement. Use a peak-reading meter and stop on overshoot or failure to unkey.
- [ ] Build stackable `key-bus.patch.json` and `quick-tune.patch.json` against verified stock `AH065_M_V0110.bin`.
- [ ] Connect a **50 Ω dummy load** and inline **external RF wattmeter**.
- [ ] Flash MAIN via `891flash`, power-cycle the radio, and verify it boots cleanly into **RX** (no accidental TX on cold boot!).

## Test matrix

### 1. Cold-boot safety & 5 W CW carrier into 50 Ω dummy load
- [ ] Use a permitted test frequency, mode **`USB`** and meter **`PO`**. Record `16-01` and `16-03`. Start at minimum power. Only repeat with higher saved settings after the initial cap and abort checks pass. Size the load and instruments for full output.
- [ ] Press **`[F]` + `[A/B]`**:
  - Confirm red **TX LED** lights and radio transmits a clean CW carrier.
  - Confirm inline external wattmeter reads **~5 W** (NOT 100 W, NOT 10 W!).
  - Confirm DC voltage on SO-239 center pin is **0.0 V DC** (no ATAS +12 V bias!).
  - Confirm the LCD top meter displays **`SWR`** (and if stacked with `dual-tx-meter`, Page 4 simultaneously displays **`PO`** at ~5 W).
- [ ] Tap `[CLAR]`. Check for a power spike as the radio unkeys and returns to RX. Stop if it stays keyed.
- [ ] Confirm the radio is still in USB, `16-01` and `16-03` match the recorded values and `MTR` still shows PO. Avoid `[FAST]` and `[BAND]` here: `bandupdown` can act on release.

### 2. Multi-mode coverage (`DATA-U`, `CW`, `FM`)
- [ ] Repeat `[F]` + `[A/B]` in **`DATA-U`**, **`CW`** and **`FM`** on permitted frequencies into the load: confirm clean ~5 W carrier and zero mode/power/meter mutation on exit.

### 3. Safety aborts & hard 10-second timeout
- [ ] **10-second auto-stop:** Trigger `[F]` + `[A/B]` into dummy load and do not touch any controls. Confirm TX automatically terminates at **~10.0 seconds** and returns cleanly to RX.
- [ ] **VFO dial spin abort:** Trigger `[F]` + `[A/B]`, then nudge the main **VFO dial** one detent. Confirm TX drops immediately.
- [ ] **Any-key abort (no side effect):** Trigger `[F]` + `[A/B]`, then tap **`[F]`**. Confirm TX drops immediately and **`F-LIST` does NOT open**.
- [ ] **Mic PTT abort:** Trigger `[F]` + `[A/B]`, then briefly press and release **Mic PTT**. Confirm Quick Tune disengages cleanly. Confirm power stays capped until RX, even if PTT holds TX.
- [ ] **Out-of-band lockout (simulator only):** Confirm the error beep and no TX request in the [acceptance suite](test_acceptance.py). Do not attempt an out-of-band transmission on hardware.
- [ ] **Non-operating screen guard:** Open the **Menu** (long-hold `[F]`) or **`F-LIST`** and press `[F]` + `[A/B]`. Confirm TX does NOT activate.

### 4. High-SWR abort (simulator or controlled load only)
- [ ] Confirm the stock alarm cancels the tune request at SWR ≥ 5.0:1 for six consecutive 10 ms ticks. Stock skips SWR calculation below `adc_fwd_power_raw = 10`. Do not test into an open port.

## Rollback

See [recovery limits](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/recovery.md). Restore stock MAIN only if programming entry still works. `quick-tune` claims no FRAM, but reinstalling firmware does not undo any settings changes made during testing.
