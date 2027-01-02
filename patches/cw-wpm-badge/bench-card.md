# Bench Verification Card — `cw-wpm-badge` (`0.1.0`)

## Prerequisites

- Back up FRAM before flashing.
- Stack `display-bus` + `badge-bus` + `menu-bus` + `cw-wpm-badge` on MAIN
  `01-10` (no PANEL or DSP patch needed).

## Hardware Checks

1. **CW / CW-R mode gating:**
   - Switch to CW (`MD03;`) and CW-R (`MD07;`); confirm two-row `WPM` / `<nn>`
     appears in the right badge column below the voltmeter.
   - Switch through USB, LSB, AM, FM, RTTY, and DATA; confirm the badge hides
     immediately on every non-CW mode.
2. **Live WPM updates:**
   - Change CW speed via F-LIST `WPM` + `MULTI` and via CAT `KS008;`, `KS020;`,
     `KS060;`. Confirm both single-digit (`4`–`9`) and two-digit (`10`–`60`)
     readouts update immediately and stay centered under `WPM`.
3. **Stacking & overlays:**
   - Toggle `NAR` and `FST` in CW mode; confirm zero badge overlap or clipping.
   - If `swr-hold` and voltmeter are installed, key a short CW transmission
     into a dummy load and confirm `SWR` / `WPM` / `FST` / voltmeter coexist
     cleanly.
   - Open Spectrum Scope, F-LIST, and Menu; confirm the badge yields cleanly.
4. **Menu `19-33 CW WPM BADGE` & persistence:**
   - Set Menu `19-33` to `OFF` (or send `EX19330;`); confirm badge hides in CW.
   - Power cycle; confirm `OFF` persists.
   - Press `[CLAR]` + `[MULTI]` on `19-33` (or send `EX19331;`); confirm reset
     to `ON`.
