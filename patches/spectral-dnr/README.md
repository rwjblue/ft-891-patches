# `spectral-dnr` — Spectral Digital Noise Reduction / NR2 (`DSP 02-05` / `CS4270` only)

> **HARDWARE WARNING:** Strictly for **`DSP 02-05`** radios (Cirrus Logic **`CS4270`** codec — check **Menu `18-02 DSP VERSION == 02-05`**). Do **not** flash onto `V02-06` or rev-5 `V02-08` (`TLV320AIC3204`) hardware.

## What it does

Replaces the stock FT-891 leaky-LMS Digital Noise Reduction (`DNR`) algorithm in **USB and LSB** with a clean-room MIT **Ephraim-Malah MMSE-LSA + Gerkmann-Hendriks MMSE-SPP** spectral noise reducer (`NR2`-class) controlled by the stock front-panel **`DNR` level (`1..15`)** and a live **Menu `19-16 DNR TYPE` / CAT `EX1916`** A/B toggle:

- **Runtime Menu `19-16 DNR TYPE` / CAT `EX1916` A/B toggle (requires `menu-bus`, zero PANEL changes):**
  - **`19-16 DNR TYPE = SPECTRAL` (default, CAT `EX19161;`) + `DNR ON` (`1..15`)** in **USB / LSB** → runs the 128-point STFT MMSE-LSA spectral noise reducer with flat, non-watery noise suppression across levels `1..15`.
  - **`19-16 DNR TYPE = YAESU` (CAT `EX19160;`)** → immediately pushes unused DSP opcode `0x48 = 0` so patched DSP falls back **bit-exact** to stock FT-891 leaky-LMS DNR, enabling instant live A/B comparison (even while spinning `MULTI` inside Menu `19-16` or over CAT) without reflashing DSP.
  - **`DNR OFF` (`0`)** → 100% bit-exact stock `DSP 02-05` RX audio path.
  - **`CW`, `AM`, `FM`, `RTTY`, `DATA-L`, `DATA-U`** → completely untouched (bit-exact stock behavior).
  - **Mixed-flash safe:** Flashing only DSP `spectral-dnr` enables opcode `0x48` at boot and defaults `SPECTRAL ON`; flashing only MAIN is completely transparent to unmodified stock `DSP 02-05` (which ACKs and ignores opcode `0x48`).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-16` — `DNR TYPE` (CAT `EX1916`)

Select Spectral (NR2-class MMSE-LSA) or stock Yaesu leaky-LMS Digital Noise Reduction in USB/LSB.

- **Kind:** `enum` · **Default:** `SPECTRAL` (`1`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `YAESU` | Run stock FT-891 leaky-LMS DNR (pushes DSP opcode 0x48 = 0). |
| `1` | `SPECTRAL` | Run clean-room MMSE-LSA Spectral NR in USB/LSB when DNR is ON (default). |

<!-- menu-settings:end -->

---

## Why stock `DNR` sounds watery and how `spectral-dnr` works

Stock FT-891 `DNR` (`0x1180da0c`) runs a time-domain leaky-LMS adaptive predictor on the `12 kHz` demodulated AF stream. On broadband HF band noise (`QRN`), LMS tracks narrowband speech formants poorly at higher levels and leaves resonant "underwater / bubbling" artifacts.

`spectral-dnr` replaces that stage in USB/LSB with a compact, single-precision float32 **short-time Fourier transform (STFT)** statistical estimator that reuses stock `DSP 02-05` FFT (`dsp_fft_radix2`, `dsp_fft_bitrev`, first 64 entries of `dsp_fft_twiddles_512`) and math primitives (`c6xabi_expf`, `c6xabi_log10f`, `c6xabi_divf`, `dsp_math_cosf`, `dsp_math_sinf`, `dsp_fast_sqrtf`) so the entire engine (including boot-time FFT twiddle reconstruction) fits in **`3,264 B`** of DSP L2 flash with **zero** gain lookup tables:

```mermaid
flowchart LR
    IN["12 kHz AF Block (48 floats)"] --> RING["Split-Push 128-Sample Input Ring (64-sample hop)"]
    RING --> WIN["Symmetric sqrt-Hann Window (64 B half-table)"]
    WIN --> FFT["128-pt Radix-2 FFT (stock dsp_fft_radix2 + bitrev)"]
    FFT --> SPP["Gerkmann-Hendriks MMSE-SPP Noise PSD Tracker (xi_H1 = 15 dB, stagnation guard)"]
    SPP --> LSA["Ephraim-Malah MMSE-LSA Gain (Decision-Directed xi, analytic A&S E1(v), 0 B LUT)"]
    LSA --> SM["3-Bin Freq Smooth (0.18/0.64/0.18) + Asymmetric Time Smooth (0.65 open / 0.25 close)"]
    SM --> IFFT["Conjugate-Symmetric 128-pt IFFT + Symmetric sqrt-Hann OLA"]
    IFFT --> MIX["Wet/Dry Blend (45%..100% across DNR 1..15) + [-0.98f, +0.98f] Clamp"]
```

Key design details:

- **Split-push 64-sample hop (`187.5 Hz`) with 128-sample (`10.67 ms`) latency:** Aligns the `48`-sample `4 ms` DSP audio cadence to `64`-sample STFT hops without ring wraparound overwrite.
- **Unbiased MMSE-SPP noise PSD tracking (Gerkmann & Hendriks 2012):** Tracks changing HF band noise smoothly during speech pauses while freezing noise updates during active speech, with a `0.99` smoothed-SPP stagnation guard so sudden step increases in noise floor recover cleanly.
- **Ephraim-Malah MMSE-LSA gain with analytic `E1(v)`:** Evaluates the exponential integral `E1(v)` via Abramowitz & Stegun 5.1.53 / 5.1.54 (`< 5e-5` max error across all `v > 0`) with zero lookup table overhead, feeding unsmoothed `rawGain[k]` back into the Decision-Directed a-priori SNR estimate to avoid positive-feedback gain ratcheting.
- **Natural level curve (`DNR 1..15`):** Maps `DNR 1..15` monotonically across gain floor (`-8 dB` to `-26 dB`), Decision-Directed smoothing (`0.960` to `0.985`), and wet/dry mix (`45%` to `100%`):
  - **`DNR 3–6`:** Light, transparent band-noise polish for strong-to-moderate signals.
  - **`DNR 8–11`:** Balanced everyday / POTA SSB noise reduction (`~7–9 dB` pause reduction with natural voice timbre).
  - **`DNR 12–15`:** Maximum HF noise floor suppression (`~12–15 dB` pause reduction) with flat, non-watery background noise.
- **Clean `dsp-idle` coexistence:** Syncs `dsp_dnr_prev_level` (`0x1182f5c6`) when active and performs a click-free ring/estimator reset whenever toggling `DNR OFF ↔ ON`, `YAESU ↔ SPECTRAL`, or switching RX mode.

---

## Emulator verification summary

Verified on the native `TMS320C6746` system emulator (`c674x-run` and `c674x-call`) using composed `AH065_V0205.dat` images (solo and 4-way stacked with `dsp-idle`, `cat-dvs-upload`, and `cessb`) and on the Dual-MCU `RadioSim` (`MAIN 01-10` + `PANEL 01-01` + `menu-bus`):

- **100% bit-exact stock fallback (`c674x-run`, identical 96 kHz WAV SHA-256 vs. pristine stock `DSP 02-05`):**
  - USB `DNR = 6` with `19-16 DNR TYPE = YAESU` (`0x48 = 0`)
  - USB `DNR = 0` (`OFF`) with `19-16 DNR TYPE = SPECTRAL` (`0x48 = 1`)
  - CW (`0x31 = 2`) and AM (`0x31 = 5`) with `DNR = 6` and `0x48 = 1`
- **Lower real-time DSP CPU load than stock leaky-LMS DNR (stacked with `dsp-idle`, `122,880` cycles per `3 kHz` `INT5`):**
  - `dsp-idle + DNR OFF`: `35,512` active cycles/`INT5` (`28.9%` CPU, `71.1%` idle, `0` overruns)
  - `dsp-idle + Stock LMS DNR`: `47,229` active cycles/`INT5` (`38.4%` CPU, `61.6%` idle, `0` overruns)
  - **`dsp-idle + Spectral NR`: `40,839` active cycles/`INT5` (`33.2%` CPU, `66.8%` idle, `0` overruns — `5.2%` lower CPU load than stock `DNR`)**
- **Direct C674x `dsp_dnr_update` speech+noise benchmark (`12 kHz` filtered SSB speech + pink-tilted HF band noise, 199 speech frames / 153 pause frames, aligned at exact `128`-sample / `10.67 ms` pipeline lag):**

| Input SNR | Mode | Pause NR | Speech SNR Gain | Speech LSD (lower = cleaner) | Noise Flux (lower = less watery) |
| --- | --- | ---: | ---: | ---: | ---: |
| `+6 dB` (`6.59 dB` meas.) | `DNR OFF` (noisy) | `0.0 dB` | `+0.0 dB` | `18.82 dB` | `8.00 dB` |
| `+6 dB` | **Spectral `DNR 3`** | **`3.0 dB`** | **`+1.2 dB`** | **`17.91 dB`** | **`7.86 dB`** |
| `+6 dB` | **Spectral `DNR 6`** | **`5.0 dB`** | **`+2.4 dB`** | **`17.07 dB`** | **`7.80 dB`** |
| `+6 dB` | **Spectral `DNR 10`** | **`8.4 dB`** | **`+4.8 dB`** | **`15.42 dB`** | **`7.71 dB`** |
| `+6 dB` | **Spectral `DNR 15`** | **`14.6 dB`** | **`+9.8 dB`** | **`12.89 dB`** | **`7.56 dB`** |
| `0 dB` (`2.79 dB` meas.) | `DNR OFF` (noisy) | `0.0 dB` | `+0.0 dB` | `21.74 dB` | `8.00 dB` |
| `0 dB` | **Spectral `DNR 10`** | **`8.4 dB`** | **`+1.5 dB`** | **`20.35 dB`** | **`7.70 dB`** |
| `0 dB` | **Spectral `DNR 15`** | **`14.6 dB`** | **`+4.2 dB`** | **`17.69 dB`** | **`7.54 dB`** |

- **Live mid-stream toggling (`c674x-run`, 4-way stacked with `dsp-idle`, `cat-dvs-upload`, and `cessb`):** Toggling `0x48 = 1 → 0 → 1` and `0x45 = 10 → 0 → 10` mid-audio produced `0` overruns, `0` EMIFA writes, `0` unexpected DVS state writes, and immediate clean recovery after re-enabling.

---

## Resource budget & stacking

- **MAIN 01-10 (`requires = ["menu-bus"]`):** `360 B` cave (`0x58800..0x58968`), `4 B` RAM (`0xFF9640..0xFF9644`), `2 B` FRAM (`0x5EC4..0x5EC6`), `1` hook (`0x01F784`), `menu-bus` slot 15 (`19-16 DNR TYPE` / `EX1916` at `0x5103C`). Zero PANEL changes.
- **DSP L2 cave:** `0x11836E00..0x11837AC0` (`3,264 B`, 32-byte aligned, non-compact, including `192 B` boot-time FFT twiddle reconstruction).
- **DSP boot-table trim (`trim_sections`):** Trims the `4,096 B` stock `dsp_fft_twiddles_1024` prefix of `dsp_boot_sec2` (`0x1181D090..0x1181E090`, leaving the adjacent `2,048 B` `dsp_fft_twiddles_512` table disjoint for `rx-eq`) and reconstructs both tables at boot in `0.42 ms` (`153k` cycles) via stock `dsp_math_cosf`/`dsp_math_sinf` before `GIE` is enabled (`maxErr = 7.3e-7` vs. stock). Net solo `.dat` size is **`123,436 B`** (`824 B` smaller than stock `124,260 B`).
- **DSP L2 persistent RAM:** `0x11838480..0x11838FE0` (`2,912 B`, strictly inside `experimental_dsp_l2_ram`, disjoint from `cat-dvs-upload` `0x11838000..0x11838480` and `cessb` `0x11839000..0x11839D00`). Per-hop FFT/power/gain scratch reuses stock CW/FM-only `dsp_fft_work_buf` (`0x118288A0`, idle in SSB).
- **Stack & flash safety:** `0 B` of `B15` stack; zero EMIFA (`0x60000000`) references; zero DVS state writes; passes `tools/c674x/` static load/FP4-latency/write-port/CFG audit.
- **Stacking:** Stacks simultaneously with **all five** other DSP `02-05` mods — `ft891_scope`, `dsp-idle`, `cat-dvs-upload`, `cessb`, and `rx-eq` — under the `131,072 B` 2-sector NOR flash ceiling with zero conflicts, and stays L2-disjoint from `ft891_eq` (`0x1183A000..0x1183FE60`).

---

## References

- **Y. Ephraim & D. Malah**, *"Speech Enhancement Using a Minimum Mean-Square Error Log-Spectral Amplitude Estimator"*, *IEEE Trans. ASSP*, vol. 33, no. 2, pp. 443–445, Apr. 1985.
- **T. Gerkmann & R. C. Hendriks**, *"Unbiased MMSE-Based Noise Power Estimation With Low Complexity and Low Tracking Delay"*, *IEEE Trans. ASLP*, vol. 20, no. 4, pp. 1383–1393, May 2012.
- **M. Abramowitz & I. A. Stegun**, *Handbook of Mathematical Functions*, §§ 5.1.53–5.1.54 (analytic rational/polynomial approximation of exponential integral `E1(v)`).
