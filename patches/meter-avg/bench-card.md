# Bench verification card: `meter-avg`

## Version 0.1.0 · simulator tested only

No physical FT-891 was used. These are open checks for a separately approved
bench trial, not results. Verify the exact MAIN `01-10` + PANEL `01-01` build
with `menu-bus` and `display-bus` 0.4+ in [RadioSim](README.md#reproduce) first.
Prepare stock MAIN and PANEL for rollback and review the
[recovery limits](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/recovery.md).

## Checklist

- [ ] Verify cold boot defaults to `19-17 METER AVG = OFF` with stock meter
  rendering on RX and TX.
- [ ] Enable `RX` and view stepped RX signals (SSB and FM) at normal viewing
  distance under both dim and bright backlight settings. Confirm the 2×3 white
  notch inside the bar and black tick beyond it are readable without flicker,
  leftover pixels, or clipped scale labels.
- [ ] Enable stock `02-05 PEAK HOLD` (0.5 s / 1 s / 2 s) and verify the average
  marker hides cleanly when touching the peak and reappears without ghost pixels
  after peak expiry and local bar decay.
- [ ] Connect a rated 50 Ω dummy load and external wattmeter at low power.
  Switch `19-17 METER AVG` to `RX+PO`, select primary TX `PO`, and test steady
  carrier and SSB speech. Confirm SWR, ALC, COMP, and ID remain stock, CW key
  gaps clear cleanly, and `HI-SWR` / `WAIT` / popups always draw on top.
- [ ] Verify retuning, band/mode/VFO switching, scope, menus, and ATAS/tuner
  activity clear the marker cleanly and resume smoothly after settling.
- [ ] Check mixed-flash fallback (patched MAIN + stock PANEL, stock MAIN +
  patched PANEL) leaves stock meter pixels intact.
