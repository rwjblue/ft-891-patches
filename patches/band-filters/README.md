# `band-filters` — Per-Band / Per-VFO Filter, DSP & Clarifier Preserve

> **Status:** `cpu` simulated (not yet bench-tested on a physical FT-891). Addresses [#6](https://github.com/rwjblue/ft-891-patches/issues/6).

Keeps your per-band and per-VFO receive filter, DSP, and clarifier settings from being wiped back to factory defaults every time you change bands, press `[A/B]`, or recall a memory/QMB channel.

## Why stock FT-891 loses these settings

Stock MAIN `01-10` already saves every band's and VFO's 90-byte (`0x5a`) record (`0xFF2070`–`0xFF20C9`) to SPI FRAM (`0x089E + band * 90` for VFO-A, `0x1654 + band * 90` for VFO-B) as soon as you tweak a filter or DSP setting. On band change or `[A/B]` swap, `vfo_apply_band_record` (`0x0031FA`) and `vfo_reset_inactive_filters` (`0x003220`) load that saved 90-byte record back from FRAM — and then immediately call `filter_reset` (`0x00324A`), which overwrites the loaded filters with factory defaults (unless `vfo_synth_flags` bit 0 is set, as during cold boot).

Replacing `filter_reset` (`0x00324A`) with a 2-byte `rts` (`0x54 0x70`) matches stock firmware's own cold-boot early-return path on every recall.

## What is preserved per band & per VFO

| Setting | Modes | Stock band change / `[A/B]` | With `band-filters` |
| --- | --- | --- | --- |
| **IF WIDTH** (`WDH` on/off + normal & narrow codes) | SSB, CW, RTTY, DATA | Wiped to factory defaults | Preserved per band & VFO |
| **IF SHIFT** (`SFT` on/off + Hz offset) | SSB, CW, RTTY, DATA | Zeroed / turned off | Preserved per band & VFO |
| **DNR** (on/off + level `1..15`) | All non-FM | Reset to OFF + level `1` | Preserved per band & VFO |
| **CONTOUR** (on/off + frequency) | SSB, CW, RTTY, DATA, AM, FM | Turned off + reset to 300 Hz | Preserved per band & VFO |
| **MANUAL NOTCH & DNF** (on/off + frequency) | SSB, CW, RTTY, DATA, AM, FM | Turned off + reset to 1500 Hz | Preserved per band & VFO |
| **CW APF** (on/off) | CW, CW-R | Turned off | Preserved per band & VFO |
| **Clarifier (RIT/XIT)** (on/off bit + offset Hz) | All | Turned off (offset kept) | Preserved per band & VFO |

Stock already preserved frequency, mode, `NB`, `IPO/AMP`, `ATT`, `NAR`, `AGC`, and `CW BK-IN` inside the same 90-byte FRAM record; those continue working identically.

> **Clarifier note:** Because `clarifier_flags` (`0xFF2072` bit 7) is stored inside each band's 90-byte FRAM record, leaving Clarifier ON on 40 m will **not** bleed onto 20 m (20 m loads its own Clarifier state). Returning to 40 m restores 40 m's Clarifier ON state — the same behavior stock firmware already has across a power cycle.

### What stays global (unchanged)

Settings outside the 90-byte VFO record remain global as stock: RF power (`16-01`–`16-06`), CW speed/pitch/keyer type (`04-01`), VOX/PROC/MONI/mic gain/TX EQ, meter selection, and soft-key assignments (see `softkey-pages` or upstream `modekeys`).

## Resources & stacking

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **In-place edit:** 2 bytes at `0x00324A` (`rts`).
- **Code cave:** `0 B`.
- **MAIN RAM:** `0 B`.
- **SPI FRAM:** `0 B` (uses stock per-band/per-VFO FRAM records).
- **Conflicts:** `ifshift-preserve` (`ft891_ifshift_preserve.patch.json`). `band-filters` is a strict superset covering all 6 modes, DNR, Contour, Notch/DNF, APF, and Clarifier instead of SSB width/shift alone.
- **Stacks cleanly with:** `voltmeter`, `bandupdown`, `quickdial_fine`, `waitdefer`, `key-bus`, `menu-favorites`, `softkey-pages`, `idle-multi`, and `dual-tx-meter`.
- **Factory reset:** Unaffected — full factory reset initializes all FRAM band/QMB/memory records directly via `factory_reset_init_vfo_bands` (`0x001AC2`) without calling `filter_reset`.

## Build & verify

```sh
mise run test-c band-filters
mise -E h8 -E sim run verify-all band-filters
mise -E h8 run build-patch patches/band-filters/patch.toml \
  --image /path/to/AH065_M_V0110.bin --stackable --out /tmp/band-filters.patch.json
```
