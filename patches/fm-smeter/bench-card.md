# Bench Verification Card — `fm-smeter` (`0.1.0`)

## Prerequisites

- Back up FRAM before flashing.
- Stack `menu-bus` + `fm-smeter` on MAIN `01-10` (no PANEL or DSP patch needed).
- RF signal generator (or calibrated reference transmitter / stable FM beacon)
  and USB CAT connection for `SM0;` / `RM1;` comparison.

## Hardware Checks

1. **Default `STOCK` parity:**
   - Confirm Menu `19-32 FM SMETER` defaults to `STOCK` (`EX1932;` -> `EX19320;`).
   - Tune a known FM / FM-N signal and verify LCD S-meter matches stock
     behavior.
2. **Switch to `DSP` (Menu & CAT):**
   - Set Menu `19-32 FM SMETER` to `DSP` (or send `EX19321;`).
   - Compare FM and FM-N front-panel LCD S-meter vs. CAT `SM0;` / `RM1;` and
     vs. SSB at the same RF level across empty-band noise floor, S1, S5, S9,
     S9+20, S9+40, and S9+60.
   - Verify with FM squelch both open and closed (`dsp_rx_smeter_avg` stays
     live while squelched).
   - Note any small offset from the wider 15 kHz roofing filter / AM-FM IF AGC
     gain calibration.
3. **Persistence & `[CLAR]` reset:**
   - Power cycle the radio; confirm `EX1932;` still returns `EX19321;`.
   - Open Menu `19-32`, press `[CLAR]` + `[MULTI]`, confirm reset to `STOCK`.
4. **Squelch, scan, TX PO, and Service Alignment safety:**
   - Verify FM squelch threshold and memory/VFO scan stop behave identically in
     `STOCK` and `DSP`.
   - Key TX into a dummy load in FM; verify TX PO meter reads normally.
   - Enter Service Alignment Mode (read-only check; do not alter calibration)
     and confirm alignment behaves normally.
5. **Stacking:**
   - Verify stock `02-05 PEAK HOLD`, `s-meter-hold`, and `meter-avg` (if
     installed) follow the DSP FM reading cleanly.
