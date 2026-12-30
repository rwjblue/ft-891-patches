# Bench verification card: `quick-tune`

## Version 2.6 · simulator only

The [December 13 wattmeter check](../../docs/bench-2026-12-13.md) was for
**1.0**, not this version. The steps below are unverified hardware checks
for a future, separately authorized trial. Start with RadioSim:

- [ ] Run `mise -E h8 run test-acceptance tx-bus quick-tune function-pages swr-sweep recommended_pack test_swr_stop`.
- [ ] Verify the old F + A/B gesture behaves like the stack without Quick Tune.
- [ ] Highlight MODS → QTUNE. Check for idle RX until the press. Press MULTI
  once and verify that the request starts before release. A hold must not
  restart the timer. A new MULTI press must abort.
- [ ] While holding the opening press, move the VFO or press a second key.
  Verify the abort and check that neither hold nor release restarts the tune.
- [ ] With stock PANEL and with Dual TX Meter, check `TUNE 10s` down to
  `TUNE 1s` without covering the SWR bar. Check `TIMEOUT`, `CANCEL`, and
  `INTERRUPT` (held virtual PTT can keep TX active). Check that `Hi-SWR`
  beats the tune notice, the normal screen returns, and Sweep draws and
  dismisses its own review without Quick Tune text.

> **RF & hardware safety reminder:** Always test TX changes into a rated **50 Ω dummy load** or matched antenna. Keep a verified stock `AH065_M_V0110.SFL` image ready before flashing.

## Pre-flight

- [ ] Build Key Bus 1.1, Lifecycle Bus, Function Pages 0.5, Menu Bus, SWR Meter, TX Bus 0.9, Display Bus 0.1 and Quick Tune 2.6 together against verified stock MAIN. Check the provisional allocations first.
- [ ] Connect a **50 Ω dummy load** and inline **external RF wattmeter**.
- [ ] Flash MAIN via `891flash`, power-cycle the radio, and verify it boots cleanly into **RX** (no accidental TX on cold boot!).

## Test matrix

### 1. Cold-boot safety & 5 W CW carrier into 50 Ω dummy load
- [ ] Set 19-11 to 5 W and 19-12 to 10s. Verify both after power cycling.
- [ ] Use a permitted test frequency, mode **`USB`** and meter **`PO`**. Record `16-01` and `16-03`. Start at minimum power. Only repeat with higher saved settings after the initial cap and abort checks pass. Size the load and instruments for full output.
- [ ] Check the transmit frequency **before** selecting **MODS → QTUNE**. Press MULTI once. There is no confirmation:
  - Confirm red **TX LED** lights and radio transmits a clean CW carrier.
  - Confirm inline external wattmeter reads **~5 W** (NOT 100 W, NOT 10 W!).
  - Confirm DC voltage on SO-239 center pin is **0.0 V DC** (no ATAS +12 V bias!).
  - Confirm the LCD top meter displays **`SWR`** (and if stacked with `dual-tx-meter`, Page 4 simultaneously displays **`PO`** at ~5 W).
- [ ] Tap `[CLAR]`. Check for a power spike as the radio unkeys and returns to RX. Stop if it stays keyed.
- [ ] Confirm the radio is still in USB, `16-01` and `16-03` match the recorded values and `MTR` still shows PO. Avoid `[FAST]` and `[BAND]` here: `bandupdown` can act on release.

### 2. Multi-mode coverage (`DATA-U`, `CW`, `FM`)
- [ ] Repeat the single QTUNE press in **`DATA-U`**, **`CW`** and **`FM`** on permitted frequencies into the load: confirm clean ~5 W carrier and zero mode/power/meter mutation on exit.

### 3. Safety aborts and configured timeout
- [ ] After 5 W passes, repeat into the rated load at 10 W with both lower and higher operating power. Measure peaks through start, cancel and PTT takeover. Stop on overshoot. Check 2s and 30s, then restore 5 W and 10s.
- [ ] **10-second auto-stop:** Start QTUNE into the dummy load and do not touch any controls. Confirm TX automatically terminates at **~10.0 seconds** and returns cleanly to RX.
- [ ] **VFO dial spin abort:** Start QTUNE, then nudge the main **VFO dial** one detent. Confirm TX drops immediately.
- [ ] **Any-key abort (no side effect):** Start QTUNE, then tap **`[F]`**. Confirm TX drops immediately and **`F-LIST` does NOT open**.
- [ ] **Mic PTT abort:** Start QTUNE, then briefly press and release **Mic PTT**. Confirm Quick Tune disengages cleanly. Confirm power stays capped until RX, even if PTT holds TX.
- [ ] **Out-of-band lockout (simulator only):** Confirm the error beep and no TX request in the [acceptance suite](test-acceptance.ts). Do not attempt an out-of-band transmission on hardware.
- [ ] **Non-operating screen guard:** Open the **Menu** (long-hold `[F]`) or **`F-LIST`** and press `[F]` + `[A/B]`. Confirm the old shortcut cannot activate TX.

### 4. High-SWR handling and hardware fault alarm (simulator or controlled load only)
- [ ] Confirm transient stock `Hi-SWR` (≥ 5.0:1 for six consecutive 10 ms ticks, `swr_display_flags` bit 4) displays stock `Hi-SWR` over the countdown and blocks `AUTO` `STABLE` without aborting TX, while hardware SWR/PLL fault alarm (`swr_display_flags` bit 6) aborts immediately with `STOPPED`. Stock skips SWR calculation below `adc_fwd_power_raw = 10`. Do not test into an open port.

### 5. AUTO (only after fixed-time and abort checks pass)
- [ ] Reset 19-12 with CLAR. Confirm AUTO returns after power cycling and displays `AUTO 30s` at start. On the rated load, measure the time from RF onset to stop and the peak through teardown. Expect STABLE no earlier than about one second with a qualified low reading, and a hard `TIMEOUT` at 30 seconds if the match never settles.
- [ ] Check a controlled changing load with an external tuner rated for the selected drive. Compare the external SWR trace and relay activity to the stop. Record premature stops, invalid readings and timeouts. Do not infer a finished match from STABLE.
- [ ] Verify a second request starts a fresh window. Restore the original test settings.

## Rollback

See [recovery limits](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/recovery.md). Restore stock MAIN only if programming entry still works. Reinstalling firmware leaves the four settings bytes at `0x5B78` intact.
