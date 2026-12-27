# Bench verification card — `true-ipo`

> **Before testing:** Review the [bench prerequisites](../../README.md#before-a-bench-trial)
> and keep two verified FRAM/settings backups. `true-ipo` is a 2-byte MAIN
> `01-10` patch (`0x028120` and `0x028128`) with zero PANEL or DSP changes.

## Radio tests · 2026-12-23 & 2026-12-26

- **2026-12-23 (Dist 16 `07JGVFACYR`, Vilen; [bench-2026-12-23.md](../../docs/bench-2026-12-23.md)):** Video-confirmed all four `(ATT, IPO)` states produced distinct S-meter steps on 20 m USB (`AMP` S7 → True `IPO` S3 → `ATT` S3 → `IPO+ATT` S1).
- **2026-12-26 (Dist 20 `09KJQ1GK3M`, N1RWJ; [bench-2026-12-26.md](../../docs/bench-2026-12-26.md)):** Acoustic `RL1001` relay check confirmed — silent PIN-diode switching on `IPO` toggle, mechanical relay click only on `ATT` toggle.

Qualitative 4-state S-meter/GPIO and acoustic relay behavior are verified on real hardware; quantitative MDS/noise-floor and strong-signal IMD RF bench measurements below remain optional follow-up.

> **Tip — live A/B comparison without reflashing:** With `true-ipo` installed,
> `ATT`-only (`RA01;PA01;`) still emits `(PD6 = 1, PD7 = 1)`, which is the
> **exact** hardware state stock firmware uses for `IPO`-only. Putting
> `IPO`-only (`RA00;PA00;`, True IPO `(0, 0)`) on VFO-A and `ATT`-only
> (`RA01;PA01;`, stock IPO `(1, 1)`) on VFO-B at the same frequency and mode
> lets you tap `[A/B]` to A/B compare True IPO against stock IPO live.

## Pre-flight

- [ ] Confirm `891flash` (`ft891patch`) reports clean `base_sha256`, matching
      `expect = 70` preconditions at `0x028120` and `0x028128`, and zero
      allocation conflicts.
- [ ] Record the exact flashed build ID / patch SHA-256 and stock PANEL / DSP
      versions.

## Functional switching checks (dummy load or signal generator)

1. **Normal RX (`ATT` OFF, `IPO` OFF / `AMP` ON):**
   - [ ] Send `RA00;PA01;` (or clear both via F-LIST). Confirm `RA0;` →
         `RA00;` and `PA0;` → `PA01;`.
   - [ ] Baseline S-meter reading and noise floor on 40 m and 20 m match stock.
2. **True IPO (`ATT` OFF, `IPO` ON / `AMP` OFF):**
   - [ ] Toggle **IPO** ON via F-LIST (and verify via CAT `PA00;`).
   - [ ] **Acoustic relay check:** Confirm **no** mechanical `RL1001` relay
         click when toggling `IPO` ON ↔ OFF while `ATT` is OFF (PIN-diode
         switching only).
   - [ ] Compare noise floor and S-meter drop vs. `ATT`-only (`(1, 1)`, stock
         `IPO` hardware state): verify the expected preamp-bypass gain drop
         without the extra 12 dB resistive pad noise-figure penalty.
3. **ATT-only (`ATT` ON, `IPO` OFF / `AMP` ON — exact stock `IPO` hardware state):**
   - [ ] Toggle **IPO** OFF and **ATT** ON (`RA01;PA01;`).
   - [ ] **Acoustic relay check:** Confirm audible `RL1001` mechanical relay
         click when toggling `ATT` ON ↔ OFF.
   - [ ] Confirm ~12 dB attenuation relative to Normal RX.
4. **ATT + IPO (`ATT` ON, `IPO` ON / `AMP` OFF):**
   - [ ] Enable both `ATT` and `IPO` (`RA01;PA00;`).
   - [ ] Confirm combined 12 dB attenuator + `RFAMP1` bypass attenuation
         matches stock `ATT` + `IPO`.
5. **Direct VFO A/B swap (`IPO`-only `(0, 0)` ↔ `ATT`-only `(1, 1)`):**
   - [ ] Program VFO-A to 14.200 MHz USB with `IPO`-only (`RA00;PA00;`) and
         VFO-B to 14.200 MHz USB with `ATT`-only (`RA01;PA01;`).
   - [ ] Swap VFO A/B (`SV;` or `[A/B]`) repeatedly: confirm `RL1001` clicks
         into place on `ATT`-only and drops out on `IPO`-only with clean audio
         blanking (`PM2`), and note audible noise-floor / signal difference
         between True IPO `(0, 0)` and stock IPO `(1, 1)`.
6. **Persistence and TX/RX non-regression:**
   - [ ] Power cycle with `IPO`-only active: confirm `IPO` remains active on
         boot without engaging `RL1001`.
   - [ ] Key PTT into a dummy load in each of the four `(ATT, IPO)` states and
         return to RX: confirm normal TX power/metering and clean RX recovery.

## RF characterization required before recommending

Use the VFO A/B setup above (`VFO-A = (0, 0)` True IPO vs. `VFO-B = (1, 1)`
stock IPO) alongside `(0, 1)` Normal RX and `(1, 0)` ATT + IPO:

- [ ] **MDS / noise figure:** Measure MDS on 80 m, 40 m, 20 m, 10 m, and 6 m
      across all four states (`(0, 1)`, `(0, 0)`, `(1, 1)`, `(1, 0)`), noting
      the exact MDS advantage of `(0, 0)` over `(1, 1)`.
- [ ] **S-meter tracking:** Record S-meter readings at −73 dBm (S9) and
      −53 dBm (S9+20) across all four states.
- [ ] **Strong out-of-band IMD / blocking / LO leakage:** Compare two-tone and
      strong adjacent out-of-band signal behavior in `(0, 0)` (True IPO) vs.
      `(1, 1)` (stock `ATT` + `RFAMP1`) to confirm whether Yaesu avoided
      `(0, 0)` due to BPF PIN-diode IMD or 1st-mixer termination/LO behavior,
      or simply a firmware table bug.
- [ ] **RX current draw:** Optionally measure idle RX supply current in
      `(0, 1)` vs. `(0, 0)` to confirm `Q1029` bias current reduction.
