# CW 600 Hz & 700 Hz Receive Filter Widths (`cw-filter-600-700`)

![RadioSim FT-891 LCD strip showing CW Normal WIDTH stepping across 500 Hz (stock), 600 Hz (new), and 700 Hz (new)](../../docs/screenshots/cw-filter-600-700.png)

Adds true **600 Hz** and **700 Hz** CW Normal (`NAR` off) receive filter width steps between stock **500 Hz** and **800 Hz** across MAIN `01-10` and DSP `02-05`, with **0 B PANEL changes**, **0 B MAIN RAM**, and **0 B FRAM**.

> [!WARNING]
> **DSP `02-05` (CS4270 codec hardware) only.** Do **not** flash the DSP target onto late-production FT-891 radios running `DSP 02-06` or `DSP 02-08` (TLV320AIC3204 codec hardware).

## Operator behavior

- **MULTI knob in CW Normal (`NAR` off, `WDH` active):** steps smoothly through `500 → 600 → 700 → 800 → 1200 → 1500 → 1800 → 2100 → 2400 → 3000 Hz` (and in reverse).
- **Front-panel display (0 B PANEL patch):** PANEL dynamically renders `600Hz` and `700Hz` and scales the on-screen passband bar automatically from MAIN's integer Hz lookup.
- **CW Narrow (`NAR` on), RTTY, DATA, SSB, AM, FM:** 100% unchanged stock behavior. Toggling `NAR` on and off preserves the saved `600 Hz` or `700 Hz` normal width.
- **Persistence & compatibility:** appends unused 5-bit internal width codes `17` (`600 Hz`) and `18` (`700 Hz`) without renumbering stock codes `0..16`, so stock VFO FRAM, `band-filters`, and `profiles` persist `600 Hz` / `700 Hz` automatically.
- **CAT `SH0`:** all stock indices `SH0100;`..`SH0117;` remain 100% backward-compatible. Extended indices `SH0118;` (`600 Hz`) and `SH0119;` (`700 Hz`) round-trip on both read (`SH0;`) and write (`SH0118;` / `SH0119;`) in CW Normal (`NAR` off), while `SH0120;`+ and wrong-bank writes still return `?;`.
- **Runtime IF-SHIFT & CW pitch:** DSP runtime IF-SHIFT (`dsp_rx_if_filter_apply`) and MAIN LO/BFO pitch compensation (`synth_calc_lo_offsets_by_mode`) both track `600 Hz` and `700 Hz` accurately.

## Prototype bank evaluation (24-biquad vs 12-biquad)

Measured directly on the native C674x DSP emulator running stock `dsp_rx_if_filter_run` (`0x118037ec`) at `96 kHz` IF sample rate:

| Width & prototype bank | -3 dB BW | -6 dB BW | -60 dB BW | Shape factor (-60/-6) | Impulse ring (-30 / -40 dB) | Cycles / 32-sample block |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 Hz stock (24-biquad) | 470 Hz | 500 Hz | 770 Hz | 1.54 | 9.88 / 13.96 ms | 223k |
| **600 Hz chosen (24-biquad)** | **570 Hz** | **600 Hz** | **870 Hz** | **1.45** | **9.96 / 13.46 ms** | **223k** |
| 600 Hz alt (12-biquad) | 480 Hz | 610 Hz | 1,670 Hz | 2.74 | 3.00 / 3.40 ms | 173k |
| **700 Hz chosen (24-biquad)** | **670 Hz** | **700 Hz** | **970 Hz** | **1.39** | **10.02 / 14.23 ms** | **223k** |
| 700 Hz alt (12-biquad) | 580 Hz | 710 Hz | 1,770 Hz | 2.49 | 2.67 / 3.98 ms | 173k |
| 800 Hz stock (12-biquad) | 670 Hz | 810 Hz | 1,870 Hz | 2.31 | 2.35 / 3.67 ms | 173k |

The 12-biquad SSB prototype's ~530 Hz per-side skirt leaves 600 Hz at only `480 Hz` (`-3 dB`) while widening `-60 dB` by +900 Hz (`1,670 Hz`, SF `2.74`). Using the **24-biquad CW prototype bank** gives monotonic +100 Hz steps at both `-3 dB` (`470 → 570 → 670 Hz`) and `-6 dB` (`500 → 600 → 700 Hz`) with crisp CW selectivity (`SF 1.45 / 1.39`) and ringing identical to stock 500 Hz (`~10 ms` to -30 dB, well below a 30 WPM dit) at zero CPU increase over stock CW narrow widths.

## Footprint & stacking

- **MAIN `01-10`:** `0x4e800` (`206 B` cave), 4 hooks (`0x00c34e`, `0x01f66c`, `0x028db0`, `0x028e44`), 1-byte CAT upper-bound edit (`0x01cc0d`), **0 B RAM**, **0 B FRAM**.
- **PANEL `01-01`:** **0 B** (no panel patch required).
- **DSP `02-05`:** `0x1183C400..0x1183C620` (`544 B` cave) and `0x1183C700..0x1183C710` (`16 B` scratch RAM) in the `ft891_eq`-reclaimed L2 arena (`conflicts = ["eq"]`), 2 hooks (`0x11816f28`, `0x118038cc`), and 3 mathematically redundant `.cinit` trims (`544 B` trimmed, `520 B` conservative savings -> `+32 B` net `.dat` overhead).
- **Stacking:** 100% compatible with `ft891_scope`, `dsp-idle`, `cat-dvs-upload`, `cessb`, `spectral-dnr`, and `rx-eq` simultaneously under the `131,072 B` (2-sector NOR) ceiling (`131,052 B` 5-way without `spectral-dnr`/`rx-eq`; `< 129,200 B` full 7-way). Conflicts only with upstream `ft891_eq` (`conflicts = ["eq"]`).

## Status

- **Evidence:** `cpu` (H8SX + C674x unit/sim tests, static C674x audit, Dual-MCU RadioSim acceptance, and native C674x DSP passband/IF-SHIFT/stepping tests passing). Physical radio bench verification pending ([bench-card.md](bench-card.md)).
