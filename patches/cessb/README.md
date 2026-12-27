# `cessb` — Controlled-Envelope SSB (CESSB) Speech Processor (`DSP 02-05` / `CS4270` only)

> **HARDWARE WARNING:** Strictly for **`DSP 02-05`** radios (Cirrus Logic **`CS4270`** codec — check **Menu `18-02 DSP VERSION == 02-05`**). Do **not** flash onto `V02-06` or rev-5 `V02-08` (`TLV320AIC3204`) hardware.

## What it does

Replaces the stock FT-891 pre-filter baseband speech compressor with a **Weaver-folded W9GR/WDSP Controlled-Envelope Single-Sideband (CESSB)** speech processor whenever **`PROC` is ON** in **USB or LSB**:

- **Runtime Menu `19-13 CESSB` / CAT `EX1913` A/B toggle (requires `menu-bus`, zero PANEL changes):**
  - **`19-13 CESSB = ON` (default, CAT `EX19131;`) + `PROC ON` (`1..100`)** → runs Weaver-folded CESSB (`+0.12` to `+12.0 dB` drive) and feeds real CESSB gain reduction to the stock **`COMP` meter** (`0xa5`).
  - **`19-13 CESSB = OFF` (CAT `EX19130;`) + `PROC ON` (`1..100`)** → sets bit 14 (`0x4000`) on non-zero `0x56` TX PROC commands so both stock and CESSB DSP run **bit-exact stock `PROC`**, enabling instant live A/B comparison (even mid-TX over CAT) on a dummy load or TinySA without reflashing DSP.
  - **`PROC OFF`** → 100% bit-exact stock `DSP 02-05` transmit path (`0x1000` is never altered).
  - **`DATA-L`, `DATA-U`, `CW`, `RTTY`, `AM`, `FM`** → completely untouched (bit-exact stock behavior).
  - **`TX EQ`, `TX BPF`, and `DVS` voice memories** → continue to work natively upstream of CESSB.
  - **Mixed-flash safe:** Flashing only DSP `cessb` defaults CESSB `ON` (`bit 14 = 0`); flashing only MAIN is completely transparent to stock `DSP 02-05` (which masks `0x56 & 0x0FFF`).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-13` — `CESSB` (CAT `EX1913`)

Use Controlled-Envelope SSB (CESSB) when PROC is ON in USB/LSB; set OFF to run stock PROC for live A/B comparison.

- **Kind:** `bool` · **Default:** `ON` (`1`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Run stock FT-891 speech processor when PROC is ON (sets bit 14 bypass on 0x56). |
| `1` | `ON` | Run Weaver-folded CESSB when PROC is ON in USB/LSB (default). |

<!-- menu-settings:end -->

---

## How CESSB relates to speech compression (`PROC`) and why it works on the FT-891

A 100 W SSB transmitter is limited by **Peak Envelope Power (PEP)** — even a 1-millisecond RF spike trips hardware ALC and forces the whole transmission down so the peak stays at or below 100 W. What the distant station actually hears above the noise floor is **average RF talk power**, governed by the signal's **Peak-to-Average Power Ratio (PAPR)**:

1. **Why stock `PROC` hits a brick wall (~16 W average / ~8.1 dB PAPR):**
   Stock `PROC` (`0x1180a0c4`) compresses real audio at the very beginning of the `12 kHz` baseband chain — *before* the IIR TX EQ, the 16th–22nd-order IIR TX passband filter (`0.89 ms` group-delay spread), the 71-tap Hilbert quadrature split, and the 18th-order IIR `24 kHz` IF bandpass filter (`0.30 ms` group-delay spread). Those downstream filters shift the relative phase of voice harmonics and **regenerate +2.2 to +3.1 dB of sharp RF envelope spikes** that weren't present after compression. Cranking stock `PROC` from `50` to `80` adds only `+0.05 dB` of average RF power while increasing adjacent-channel splatter.
2. **What CESSB changes:**
   CESSB *is* a speech compressor/clipper driven by the same `PROC 1..100` level control, except it operates on the **2D complex SSB envelope (`|I + jQ|`)** *after* the EQ and Hilbert split, removes clipping splatter with **linear-phase Parks-McClellan FIR filters** (zero phase dispersion), and follows up with a **W9GR overshoot compensator** that shaves off the residual filter-ringing peaks without regenerating out-of-band energy. Peak-to-99th-percentile overshoot collapses from `2.4–3.1 dB` down to `~0.33 dB`.
3. **Why the FT-891 analog TX chain preserves the flat envelope:**
   Hardware and firmware verification of the FT-891 transmit path shows that TX SSB **bypasses** the narrow `3.0 kHz` crystal roofing filter (`XF1001`) and routes through the **`15 kHz` 1st-IF MCF (`XF1002`)** and **`~9–11 kHz` 450 kHz ceramic filter (`CF1001`, `LTM450GW3.5-A`)**. Because all narrow SSB selectivity lives inside the `TMS320C6746` DSP, keeping the DSP path linear-phase all the way to the `24 kHz` DAC preserves CESSB's flat RF envelope through the analog upconversion chain and PA/ALC loop.

### Stock `PROC` vs. `cessb` TX architecture

```mermaid
flowchart TD
    subgraph Stock["Stock DSP 02-05 (PROC ON)"]
        direction LR
        S_IN["Mic / DVS (12 kHz)"] --> S_PROC["Pre-filter PROC (real limiter)"]
        S_PROC --> S_EQ["IIR TX EQ + IIR TX BPF"]
        S_EQ --> S_HIL["71-tap Hilbert I/Q + 1:8 Up"]
        S_HIL --> S_IIR["9-biquad IIR 24 kHz IF BPF (+2.4-3.1 dB spikes!)"]
        S_IIR --> S_RF["24 kHz DAC -> CF1001 (~10 kHz) -> XF1002 (15 kHz) -> PA / ALC (~16 W avg)"]
    end

    subgraph CESSB["Patched cessb (USB/LSB + PROC ON)"]
        direction LR
        C_IN["Mic / DVS (12 kHz)"] --> C_BYP["Hook 1: keep PROC drive gain, skip pre-filter limiter"]
        C_BYP --> C_EQ["IIR TX EQ + IIR TX BPF + 71-tap Hilbert I/Q"]
        C_EQ --> C_ENG["Hook 2: Weaver CESSB + Linear-Phase FIRs + 1:8 Polyphase + 24 kHz NCO (~0.33 dB spikes)"]
        C_ENG --> C_RF["24 kHz DAC -> CF1001 (~10 kHz) -> XF1002 (15 kHz) -> PA / ALC (~43 W avg)"]
    end
```

---

## Inside the `cessb` DSP pipeline

Two C-ABI hooks intercept only voice SSB when `PROC` is enabled (`PROC OFF` and `DATA-L`/`DATA-U`/CW/RTTY/AM/FM tail-branch directly to unmodified stock code):

1. **Hook 1 (`0x1180a6cc` in `dsp_tx_proc_run_main`):** Lets stock firmware compute the logarithmic `PROC` drive gain (`10^(0.12 * level / 20)` at `0x11832b5c`), then skips pre-filter `dsp_tx_proc_compress` (`0x1180a0c4`).
2. **Hook 2 (`0x11815c70` in `dsp_tx_mod_run`):** Consumes the post-EQ, post-BPF, Hilbert-split `96 kHz` complex `I/Q` stream and runs the full Weaver-folded CESSB engine before writing `24 kHz` IF samples directly to the TX DAC buffer:

```mermaid
flowchart LR
    IN["Post-Hilbert I/Q (96 kHz)"] --> DEC["8:1 Decimate (12 kHz, >72 dB AA)"]
    DEC --> FOLD["Weaver Fold (-1500 Hz, 8-pt LUT)"]
    FOLD --> PRE["Pre-FIR1 (79-tap Q17 Kaiser LP, fc=1380 Hz)"]
    PRE --> CLIP["Complex Clipper (PROC drive, limit 0.106f)"]
    CLIP -. "min gain" .-> COMP["Stock COMP Meter (0x11832b74)"]
    CLIP --> FIR1["FIR1 Cleanup (79-tap Q17 Kaiser LP, strips clipping IMD)"]
    FIR1 --> OSC["W9GR Overshoot Compensator (3-sample stretcher, g=1.95)"]
    OSC --> FIR2["FIR2 Cleanup (shared 79-tap Q17 Kaiser LP)"]
    FIR2 --> UNFOLD["Weaver Unfold (+1500 Hz)"]
    UNFOLD --> POLY["64-tap (8x8) Symmetric Q15 Linear-Phase 1:8 Polyphase Interp (96 kHz)"]
    POLY --> NCO["24 kHz Quadrature NCO (tracks 0x59 shift) + [-0.30f, +0.30f] Clamp"]
```

Key design details:

- **Weaver `-1500 Hz` / `+1500 Hz` folding:** Centers the `300–2700 Hz` SSB passband at DC (`±1200 Hz`) at `12 kHz` using an exact 8-point LUT so 3rd- and 5th-order clipping IMD stays below the `6 kHz` Nyquist limit with zero aliasing.
- **Shared 79-tap symmetric linear-phase Q17 Kaiser(5.0) FIR:** Exploits coefficient symmetry (40 halfwords, `80 B`, with pre-halved center tap for a single unified loop) with `0.08 dB` passband ripple, monotonic sidelobes (`−53.5 dB` single-stage / `−107.1 dB` cascaded), and `−97 dB` opposite-sideband suppression.
- **W9GR overshoot compensator:** 3-sample centered peak stretcher (`max(e[n-1], e[n], e[n+1])`) with over-compensating complex scaling `1 / ((1.95/limit) * e_st - 0.95)`, evaluated via stock ROM `dsp_fast_sqrtf` and `dsp_math_divf` for full 24-bit float32 accuracy with minimal cave size.
- **Symmetric 64-tap Q15 linear-phase 1:8 polyphase interpolator:** Stores only phases `0..3` (`64 B`) and mirrors `4..7` in reverse, replacing the stock 9-biquad IIR IF filter with a zero-dispersion `−71 dB` image-rejecting FIR interpolator feeding a quadrature `24 kHz` NCO that tracks live `0x59` TX IF shift.
- **Click-free state reset:** Re-keying PTT or toggling `PROC OFF ↔ ON` zeroes all delay rings cleanly on the first active frame.

---

## Operator guide & recommended settings

- **Initial setup:** Set **`MIC GAIN`** as usual with **`PROC OFF`** so normal speech peaks kiss the bottom-to-mid zone of the **ALC** meter.
- **Everyday / POTA voice:** Turn **`PROC ON`** at **`30–50`** (`+3.7` to `+4.3 dB` over stock `PROC 50` with clean, natural voice quality and reduced ALC pumping).
- **DX / contest pileups:** Dial **`PROC`** to **`60–80`** (`+4.5` to `+4.7 dB` over stock `PROC 50`, keeping ALC in the lower-to-mid zone to preserve PA linearity).
- **Digital modes (FT8, JS8Call, Winlink, SSTV):** Use **`DATA-U`/`DATA-L`** (automatically bit-exact stock regardless of `PROC`) or leave **`PROC OFF`**.
- **Zero-gear bench verification:** See [bench-card.md](bench-card.md) for the **DVS voice-memory repeatable A/B meter check** into a 50 Ω dummy load and **KiwiSDR/WebSDR A/B recording** steps.

---

## Emulator verification summary

Verified on the native C99 `TMS320C6746` emulator (`AH065_V0205.dat` composed image → nominal `CF1001`+`XF1002` analog TX cascade → Class-AB PA and verified FT-891 hardware ALC) across a **9-voice `96 kHz` speech corpus** (4 Kokoro TTS voices + 5 real human recordings, 63 full emulator runs, zero overruns):

- **Bit-exact pass-through:** `PROC OFF` (`0x1000`) and `DATA-U` (mode 9) produce `0.0` sample difference and identical TX audio checksums vs. pristine stock `DSP 02-05`.
- **3-tone odd-harmonic probe (`500 + 1500/3 + 2500/5 Hz` vs. `1 kHz` ref, per W9GR / QMX):** peak ratio drops from `1.514` (`+3.60 dB`, stock) to `0.940` (`−0.54 dB`, CESSB), with `−80.0 dBc` opposite-sideband and `−103.3 dBc` out-of-band rejection.
- **9-voice speech aggregate (USB; LSB verified matching):**

| Mode | Fixed 100 W PEP Avg | PAPR | Peak / P99 Overshoot | Gain vs Stock `PROC 50` | FT-891 ALC Avg | 99% OBW | Opp-SB | Post-PA ACPR |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Stock `PROC OFF` | 8.0 W | 11.15 dB | 3.11 dB | −3.01 dB | 14.2 W | 2264 Hz | −59.0 dB | −37.9 dB |
| Stock `PROC 30` | 14.3 W | 8.71 dB | 2.76 dB | −0.49 dB | 23.8 W | 2408 Hz | −56.5 dB | −36.3 dB |
| Stock `PROC 50` | 16.0 W | 8.15 dB | 2.42 dB | baseline | 24.9 W | 2437 Hz | −56.7 dB | −36.2 dB |
| Stock `PROC 80` | 16.2 W | 8.07 dB | 2.24 dB | +0.05 dB | 24.3 W | 2464 Hz | −56.6 dB | −35.9 dB |
| **CESSB `PROC 30`** | **35.4 W** | **4.66 dB** | **0.55 dB** | **+3.45 dB** | **34.9 W** | **2266 Hz** | **−97.5 dB** | **−38.4 dB** |
| **CESSB `PROC 50`** | **39.5 W** | **4.16 dB** | **0.61 dB** | **+3.93 dB** | **39.4 W** | **2286 Hz** | **−97.0 dB** | **−38.7 dB** |
| **CESSB `PROC 80`** | **42.2 W** | **3.87 dB** | **0.73 dB** | **+4.22 dB** | **43.0 W** | **2315 Hz** | **−96.5 dB** | **−39.2 dB** |

Every individual voice (4/4 Kokoro TTS and 5/5 real human speakers) gained `+2.69` to `+5.06 dB` at fixed 100 W PEP over Stock `PROC 50`, with the 5 real human voices averaging `45.9 W` (`PAPR 3.44 dB`, `0.43 dB` peak/P99 overshoot, `−96.2 dB` Opp-SB, `−38.2 dB` Post-PA ACPR) at `CESSB PROC 50`.

---

## Resource budget & stacking

- **MAIN 01-10 (`requires = ["menu-bus"]`):** `280 B` cave (`0x52600..0x52718`), `4 B` RAM (`0xFF958C..0xFF9590`), `2 B` FRAM (`0x5B7C..0x5B7E`), `1` hook (`0x01FBE2`), `menu-bus` slot 12 (`19-13 CESSB` / `EX1913` at `0x51030`). Zero PANEL changes.
- **DSP L2 cave:** `0x11836000..0x11836660` (`1,632 B`, 32-byte aligned, non-compact).
- **DSP L2 scratch RAM:** `0x11839000..0x11839D00` (`3,328 B`: 6 × 512 B FIR rings + 2 × 32 B polyphase rings + 192 B state/save block).
- **Stack & flash safety:** `0 B` of `B15` stack; zero EMIFA (`0x60000000`) references; zero DVS state writes; passes `tools/c674x/` static load/FP4-latency/write-port/CFG audit.
- **Stacking:** Stacks simultaneously with **all three** other DSP `02-05` mods — `dsp-idle` (`0x11836700`, `288 B`), `cat-dvs-upload` (`0x11836900`, `1,088 B`), and `ft891_scope` (`0x1183F000`) — at **`131,020 B <= 131,072 B`** (`52 B` headroom under the 2-sector NOR flash ceiling) with zero conflicts, and stays L2-disjoint from `ft891_eq` (`0x1183A000..0x1183FE60`).
- **Real-time CPU:** `~51.5k` avg / `~55.5k` max cycles per `122,880`-cycle `3 kHz` `INT5` frame (`~54.9%` headroom, zero overruns).

---

## Papers, talks, and reference implementations

- **David L. Hershberger, W9GR** — [*Controlled Envelope Single Sideband*](https://www.arrl.org/files/file/QEX_Next_Issue/2014/Nov-Dec_2014/Hershberger_QEX_11_14.pdf) (*QEX*, Nov/Dec 2014, pp. 3–13): the foundational paper explaining Hilbert/filter envelope overshoot and introducing CESSB.
- **David L. Hershberger, W9GR** — [*Controlled Envelope Single Sideband — Part 2 / Improvements*](https://www.arrl.org/files/file/QEX_Next_Issue/2016/January_February_2016/Hershberger_QEX_1_16.pdf) (*QEX*, Jan/Feb 2016): practical DSP overshoot-compensation refinements and measurement techniques.
- **Hans Summers, G0UPL (QRP Labs)** — [*Bringing SSB to QMX* (FDIM 2025 seminar page)](https://qrp-labs.com/qmx/fdim2025.html), [33-page FDIM 2025 paper (PDF)](https://qrp-labs.com/images/qmx/fdim/G0UPL.pdf), [FDIM 2025 seminar video (YouTube)](https://www.youtube.com/watch?v=bsDBcFXgHbY), and [QRP Labs QMX overview](https://qrp-labs.com/qmx.html): practical embedded CESSB design, odd-harmonic 3-tone diagnostics, and real-world SSB talk-power measurements on QMX/QMX+.
- **Ron Economos, W6RZ** — [`drmpeg/gr-cessb`](https://github.com/drmpeg/gr-cessb): open-source GNU Radio Weaver-folded CESSB reference implementation (magnitude clipper, peak stretcher, and linear-phase FIR filtering).
- **Warren Pratt, NR0V** — [`TAPR/OpenHPSDR-wdsp`](https://github.com/TAPR/OpenHPSDR-wdsp): WDSP open-source SDR DSP library featuring production CESSB overshoot control (`osctrl`).
- **Bob Larkin, W7PUA** — [`radioCESSB_Z_transmit_F32.cpp`](https://github.com/chipaudette/OpenAudio_ArduinoLibrary/blob/master/radioCESSB_Z_transmit_F32.cpp) (`OpenAudio_ArduinoLibrary`): embedded single-precision float32 Weaver-folded CESSB implementation for microcontrollers.
- **Overview** — [Controlled-envelope single-sideband modulation (Wikipedia)](https://en.wikipedia.org/wiki/Controlled-envelope_single-sideband_modulation).
