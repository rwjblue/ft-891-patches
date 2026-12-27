# Bench verification card: `smart-cw-bkin`

## Version 0.2.0 · simulator tested only

No physical FT-891 was used. These are open checks for a separately approved
bench trial, not results. Verify the exact MAIN `01-10` build in
[RadioSim](README.md#reproduce) first. Keep stock PANEL and DSP. Prepare stock
MAIN for rollback and review the
[recovery limits](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/recovery.md).

## Checklist

- [ ] Connect a rated 50 Ω dummy load and RF wattmeter/oscilloscope. Set minimum
  TX power on an authorized band.
- [ ] Confirm cold boot defaults to Menu `07-09 CW BK-IN DELAY = AUTO 8d` with
  live ms readout matching current `SPD` (`480ms` at 20 WPM), and confirm held
  paddle at boot stays in stock interlock until released.
- [ ] Scroll Menu `07-09` from `AUTO 4d` through `AUTO 21d` into `30msec`–`3000msec`
  and back down. Verify `[CLAR]` resets to `AUTO 8d` with the default indicator,
  and verify Menu `07-13 QSK DELAY TIME` stays independent in both directions.
- [ ] In simplex CW and CW-R (`BI1`, `SEMI`, `07-12 PC KEYING = OFF`, `ELEKEY-B`),
  verify live paddle hang timing across presets and speeds: `AUTO 8d` at 15 WPM
  (`640 ms`), 20 WPM (`480 ms`), and 30 WPM (`320 ms`), `AUTO 4d` at 45 WPM
  (`120 ms` floor), and `AUTO 21d` at 15 WPM (`1500 ms` ceiling).
- [ ] Measure keyed RF envelope, TX/RX relay release, and RX audio recovery
  separately: confirm no extra RF between elements, no clipped first dits, no
  relay chatter (especially `AUTO 4d` above 40 WPM), and no TX hang-up.
- [ ] Verify rekey before expiry extends TX cleanly, changing `SPD` mid-hang
  does not resize the active countdown, and the next hang uses the new speed.
- [ ] Retest exclusions: Full QSK (`07-08 FULL`), sidetone-only practice
  (`BI0`), straight key, `BUG`, `07-12 PC KEYING != OFF`, SPLIT, CW memory
  playback (`KY`), external MIC/DATA PTT, MOX, CAT TX, and Quick Tune/SWR Sweep.
- [ ] Test CAT `EX0709` read/write (`0004`..`0021` and `0030`..`3000`), verify
  `SD;` returns valid stock ms, verify `SDxxxx;` switches to `FIXED` and survives
  a power cycle, and verify rollback to stock MAIN lands on a safe fixed delay.
