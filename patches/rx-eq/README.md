# `rx-eq` — Native 3-Band RX Parametric Equalizer (`DSP 02-05` / `CS4270` only)

![RadioSim FT-891 LCD showing the Menu 19-31 interactive 3-band RX Parametric EQ sub-screen alongside the MODS -> EQ 6-preset picker](../../docs/screenshots/rx-eq.png)

> **HARDWARE WARNING:** Strictly for **`DSP 02-05`** radios (Cirrus Logic **`CS4270`** codec — check **Menu `18-02 DSP VERSION == 02-05`**). Do **not** flash onto `V02-06` or rev-5 `V02-08` (`TLV320AIC3204`) hardware.

[Test checklist](bench-card.md) · **0.1.0 · MAIN 01-10 + DSP 02-05 (`CS4270`) · Simulator tested**

## What it does

Adds a native, clean-room **3-band `12 kHz` RX Parametric Equalizer** directly inside the FT-891's post-Low-Cut RX AF pipeline — covering **all 10 RX modes** (`USB`, `LSB`, `CW-U/L`, `RTTY-U/L`, `DATA-U/L`, `AM`, and `FM`) — with **zero `PANEL` patches**, **zero `key-bus` modal slots**, and **zero `BAND`/`FAST` chord conflicts**:

- **Interactive Menu `19-31 RX EQ` (`0x40` sub-screen) + CAT `EX1931`:**
  - Press **`MULTI`** on **Menu `19-31 RX EQ`** to open the native 4-row `0x40` PEQ sub-screen (powered by `menu-bus` 1.2+):
    - **Row 0 (`RX-EQ`):** Preset selector (`OFF`, `VOICE`, `CW`, `DX`, `USR1`, `USR2`) with **live DSP auditioning** as you turn `MULTI`.
    - **Rows 1–3 (`BND-1 LOW`, `BND-2 MID`, `BND-3 HIGH`):** Independent center frequency (`OFF` or `100`–`3200 Hz` in `100 Hz` steps), Q/bandwidth (`0.5`, `1`–`10`), and gain (`-20` to `+10 dB` in `1 dB` steps).
    - Pushing `MULTI` on any band row while on a factory preset (`VOICE`, `CW`, `DX`) automatically copies that curve into **`USR1`** and enters live band editing (`Freq` → `Q` → `Gain` → Save) without overwriting factory presets.
    - Press **`CLAR`** to reset the highlighted band to flat `0 dB` (or reset Row 0 to `OFF`).
    - Press **`F`** to back out of field edit → save to FRAM and return cleanly to the exact **`19-31 RX EQ`** Menu row → press **`F`** again to exit Menu cleanly.
  - CAT **`EX1931;`** reads the active preset (`0`–`5`), and **`EX19310;`**..**`EX19315;`** switches and persists presets live.
- **Fast `[F]` → `MODS` → `EQ` (`TOOL:EQ`) companion + full hotkey binding:**
  - Registers **`EQ`** (`TOOL:EQ`, code `0xab`, `assignable = true`) in `function-pages` extended slot 9 (`0x49e8c`), opening a fast 6-cell preset picker (`OFF`, `VOICE`, `CW`, `DX`, `USR1`, `USR2`).
  - Fully bindable on plain **`A`/`B`/`C`** (`softkey-pages`), **`F + A/B/C`** (`menu-favorites`), and **`F + MULTI`** (`shift-multi`), with RX safety guards enforced at invocation time.
- **Mixed-flash safe & bit-exact bypass:**
  - Uses 10 contiguous unused 3-byte DSP UART0 opcodes (`0x26` enable, `0x27..0x2f` three bands × `{freq, level, bw}`).
  - **DSP-only:** boots with `0x26 = 0` (`OFF` = zero-overhead, bit-exact stock RX audio).
  - **MAIN-only against stock DSP (`02-05`, `02-06`, or `02-08`):** unmodified stock DSP ACKs and ignores `0x26..0x2f` cleanly.
  - Flushes all three biquad delay histories cleanly on `ON ↔ OFF`, mode switches, or per-band bypass, and applies a NaN-preserving `[-0.95f, +0.95f]` output safety limiter so extreme multi-band boosts cannot clip the codec DAC.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-31` — `RX EQ` (CAT `EX1931`)

Select or interactively edit the 3-band RX Parametric Equalizer curve (OFF, VOICE, CW, DX, USR1, USR2).

- **Kind:** `enum` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Bypass RX Parametric EQ (bit-exact stock RX audio, default). |
| `1` | `VOICE` | Warm SSB voice preset (300 Hz -3 dB, 1400 Hz +3 dB, 2600 Hz -3 dB). |
| `2` | `CW` | CW focus preset (300 Hz -6 dB, 700 Hz Q4 +4 dB, 1800 Hz -6 dB). |
| `3` | `DX` | DX/POTA intelligibility preset (300 Hz -8 dB, 1200 Hz +2 dB, 2200 Hz +6 dB). |
| `4` | `USR1` | User-editable 3-band curve slot 1 (persisted in FRAM). |
| `5` | `USR2` | User-editable 3-band curve slot 2 (persisted in FRAM). |

<!-- menu-settings:end -->

## Built-in & user presets

| Preset | Band 1 (Low) | Band 2 (Mid) | Band 3 (High) | Intended use |
| :---: | --- | --- | --- | --- |
| `0` · **`OFF`** | Bypass | Bypass | Bypass | Bit-exact stock FT-891 RX audio (default) |
| `1` · **`VOICE`** | `300 Hz`, `Q2`, `-3 dB` | `1400 Hz`, `Q2`, `+3 dB` | `2600 Hz`, `Q2`, `-3 dB` | Warm everyday SSB ragchew & clarity |
| `2` · **`CW`** | `300 Hz`, `Q1`, `-6 dB` | `700 Hz`, `Q4`, `+4 dB` | `1800 Hz`, `Q1`, `-6 dB` | Gentle CW pitch focus with reduced hiss |
| `3` · **`DX`** | `300 Hz`, `Q2`, `-8 dB` | `1200 Hz`, `Q2`, `+2 dB` | `2200 Hz`, `Q2`, `+6 dB` | POTA / DX vocal punch & low-end mud cut |
| `4` · **`USR1`** | Editable (default `300 Hz 0 dB`) | Editable (default `1000 Hz +3 dB`) | Editable (default `2400 Hz +2 dB`) | Persisted user curve 1 (`FRAM 0x6050`) |
| `5` · **`USR2`** | Editable (default `300 Hz 0 dB`) | Editable (default `1200 Hz 0 dB`) | Editable (default `2400 Hz 0 dB`) | Persisted user curve 2 (`FRAM 0x6050`) |

## Resource budget & stacking

- **MAIN 01-10 (`requires = ["menu-bus", "function-pages"]`):** cave at `0x4B400`, `48 B` volatile RAM (`0xFF9A10..0xFF9A40`), `32 B` CRC-16/CCITT-FALSE FRAM (`0x6050..0x6070`, zero boot writes on blank FRAM), `1` hook (`0x01EF4E` inside `dsp_link_task`), `menu-bus` slot 30 (`19-31` at `0x51078`), `function-pages` extended slot 9 (`TOOL:EQ` at `0x49E8C`). Zero PANEL changes.
- **DSP 02-05 (`CS4270` only):**
  - L2 cave at `0x11837B00` (32-byte aligned, non-compact), `256 B` persistent L2 RAM (`0x11839D00..0x11839E00`), `0 B` of `B15` stack, zero EMIFA (`0x60000000`) references.
  - Hooks `0x11815120` (`dsp_main` boot init, after `spectral-dnr` at `0x11815114`) and `0x118092B8` (`dsp_af_filter_chain_run`, wrapping `dsp_rx_lcut_run` across all 10 RX modes).
  - Trims the `2,048 B` stock `dsp_fft_twiddles_512` table (`0x1181E090..0x1181E890`, disjoint from `spectral-dnr`'s `4,096 B` `dsp_fft_twiddles_1024` trim) and copies it bit-exact at boot from the identical first `2,048 B` of `dsp_fft_twiddles_1024` (`0x1181D090`).
  - **6-way DSP stacking:** Stacks simultaneously with `ft891_scope`, `dsp-idle`, `cat-dvs-upload`, `cessb`, and `spectral-dnr` under the `131,072 B` 2-sector NOR flash ceiling (and any 5-way subset without `spectral-dnr` also fits cleanly).

## Verification

- `mise run check`
- `mise -E h8 run verify-all rx-eq`
- `FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance rx-eq`
