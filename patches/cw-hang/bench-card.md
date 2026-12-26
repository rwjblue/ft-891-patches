# Bench verification card: `cw-hang`

## Version 0.1.0 · simulator tested only

No physical FT-891 was used. These are open checks for a separately approved
bench trial, not results. Verify the exact MAIN `01-10` build with `menu-bus`
in [RadioSim](README.md#reproduce) first. Keep stock PANEL and DSP. Prepare
stock MAIN for rollback and review the
[recovery limits](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/recovery.md).

## Checklist

- [ ] Connect a rated 50 Ω dummy load and RF wattmeter/oscilloscope. Set minimum
  TX power on an authorized band.
- [ ] Confirm cold boot defaults to `19-16 CW HANG = FIXED` and matches stock
  `07-09` hang timing exactly. Confirm held paddle at boot stays in stock
  interlock until released.
- [ ] Switch `19-16 CW HANG` to `AUTO` in simplex CW and CW-R (`BI1`, `SEMI`,
  `07-12 PC KEYING = OFF`, `ELEKEY-B`). Compare slow (12 WPM → 800 ms) and fast
  (30 WPM → 320 ms) speeds against stock `FIXED`.
- [ ] Measure keyed RF envelope, TX/RX relay release, and RX audio recovery
  separately: confirm no extra RF between elements, no clipped first dits, no
  relay chatter, and no TX hang-up.
- [ ] Verify rekey before expiry extends TX cleanly, changing `SPD` mid-hang
  does not resize the active countdown, and the next hang uses the new speed.
- [ ] Retest exclusions: Full QSK (`07-08 FULL`), sidetone-only practice
  (`BI0`), straight key, `BUG`, `07-12 PC KEYING != OFF`, SPLIT, CW memory
  playback (`KY`), external MIC/DATA PTT, MOX, CAT TX, and Quick Tune/SWR Sweep.
- [ ] Power-cycle and verify `CW HANG` persists across restarts while stock
  `07-09`, `SD`, `EX0709`, and Profiles remain unaffected.
