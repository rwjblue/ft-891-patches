# Bench verification card: `band-filters`

> **Never enter Service Alignment Mode with `band-filters` installed. Restore stock MAIN first.** Alignment relies on `filter_reset` to clear filters and Clarifier settings. Keeping them active can invalidate measurements.

> **Safety reminder:** Never transmit without a dummy load or matched antenna. Keep a verified stock `AH065_M_V0110.SFL` image ready before flashing any experimental patch.

## Partial radio check · 2026-12-12

[MAIN-only build `0CC-000QW3`, stock PANEL and DSP](../../docs/bench-2026-12-12.md) · v0.1, patch SHA-256 `ba90458a75b6f377815e90c12e6038431c5a243ab106663884dc663ca963e53f` only.

- [x] Cycle between 20 m and 40 m in CW. Each recalled its own DNR and WIDTH settings.
- [x] Confirm independent recall of those settings again after a restart.

DNR was initially enabled at 9 on 20 m. Exact repeat values and off time weren't recorded. No audio or passband measurement. The original `bandupdown` digest blocked a same-band mode change ([#73](https://github.com/rwjblue/ft-891-patches/issues/73)). The wider matrix below remains open.

## Pre-flight

- [ ] Verify stock MAIN `01-10` image SHA-256 (`ce63d753…`) and build `band-filters.patch.json` (do **not** stack alongside upstream `ft891_ifshift_preserve.patch.json`).
- [ ] Flash MAIN only via `891flash`, power-cycle the radio, and verify normal boot and receive audio.

## Test matrix

### 1. Per-band CW + DNR + APF + Contour preservation (`[BAND]` & CAT)
- [ ] Tune **40 m CW** (e.g., `7.030 MHz`): enable `WDH` = **300 Hz**, `SFT` = **+100 Hz**, `DNR` = **ON, level 6**, `APF` = **ON, +50 Hz**, `CONTOUR` = **ON, 700 Hz**.
- [ ] Step to **20 m USB** (e.g., `14.250 MHz`): enable `WDH` = **2800 Hz**, `SFT` = **-200 Hz**, `DNR` = **OFF**, `NOTCH` = **ON, 1200 Hz**.
- [ ] Return to **40 m** via front-panel `[BAND]`: confirm CW `WDH` = 300 Hz (`WDH` box lit), `SFT` = +100 Hz (`SFT` lit), `DNR` = ON level 6, `APF` = ON at +50 Hz, `CONTOUR` = ON 700 Hz, and passband audio matches.
- [ ] Return to **20 m** via CAT `BU`/`BD` or `BS`: confirm USB `WDH` = 2800 Hz, `SFT` = -200 Hz, `DNR` = OFF, `NOTCH` = ON 1200 Hz.

### 2. DATA / RTTY narrow & normal widths
- [ ] On **20 m DATA-U**, set `WDH` = **3000 Hz** (normal) and toggle `NAR` to set narrow `WDH` = **500 Hz**.
- [ ] Switch to **40 m** and back to **20 m**: confirm both normal and narrow DATA widths and `WDH` highlight survive.

### 3. `[A/B]` VFO swap independence
- [ ] Set **VFO-A** on 40 m CW (300 Hz, `DNR` ON level 6) and **VFO-B** on 20 m USB (2800 Hz, `DNR` OFF).
- [ ] Press `[A/B]` twice: confirm neither VFO-A nor VFO-B loses its filter/DSP settings during active or inactive recall.

### 4. Per-band Clarifier (RIT/XIT) isolation
- [ ] With TX inhibited, check that a band return and `[A/B]` swap restore an armed TX Clarifier (XIT) and its offset. Disarm XIT before transmitting.
- [ ] On **40 m**, turn `[CLAR]` **ON** with a `+200 Hz` offset.
- [ ] Switch to **20 m** (where Clarifier was OFF): confirm `CLAR` stays **OFF** on 20 m (no bleed-through).
- [ ] Return to **40 m**: confirm `CLAR` is **ON** again at `+200 Hz` and the LCD `CLAR` indicator is lit. Turn `[CLAR]` OFF before normal operating.

### 5. Power cycle & memory recall
- [ ] Power off the FT-891, wait 5 s, power back on: confirm current band and off-band settings remain intact.
- [ ] Recall a QMB or memory channel and return to VFO: confirm VFO filters are not wiped.

## Rollback

Reflash stock `AH065_M_V0110.SFL` via `891flash`. No extra FRAM slots are written by `band-filters`, so stock firmware resumes cleanly without requiring a factory reset.
