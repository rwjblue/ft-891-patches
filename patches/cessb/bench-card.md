# Bench verification card — `cessb`

> **STOP — MANDATORY HARDWARE PRE-FLIGHT (`Menu 18-02 == 02-05` ONLY):**
>
> 1. Power on the FT-891 and open **Menu `18-02` (`DSP VERSION`)**.
> 2. **Confirm it displays `02-05`** (Cirrus Logic **`CS4270`** audio codec).
> 3. **DO NOT PROCEED** if `Menu 18-02` displays **`02-06`**, **`02-08`** (rev-5 `TLV320AIC3204` codec), or anything other than `02-05`.
> 4. Verify your local stock `AH065_V0205.dat` SHA-256 matches `c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600` (`124,260` bytes) and keep a known-good copy ready for rollback.

Use this checklist when verifying `patches/cessb` v0.2.0 (`MAIN 01-10` + `DSP 02-05` / `CS4270` only, with Menu `19-13 CESSB` / CAT `EX1913` runtime A/B toggle) on a physical FT-891.

## Pre-flight & recovery readiness

- [ ] Confirmed **Menu `18-02 DSP VERSION == 02-05`** on the target radio.
- [ ] Verified stock `AH065_V0205.dat` (`124,260` bytes, SHA-256 `c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600`).
- [ ] Built private `.dat` / stackable `"dat-l2"` JSON strictly outside any Git/jj checkout and confirmed composed `.dat` length is `<= 131,072` bytes (`125,900 B` solo; `126,196 B` with `dsp-idle`; `127,292 B` with `dsp-idle` + `cat-dvs-upload`; `131,020 B` with all four including `ft891_scope`).
- [ ] Flashed in **`DSP WRITE MODE`** (`[PWR/LOCK]` + `[F]` + `[C]` while powering on; keep rear `PGM` switch at `RIGHT`) with version and SHA-256 guards.
- [ ] Confirmed stock recovery readiness: `cessb` contains zero EMIFA (`0x60000000`) references, so stock `AH065_V0205.dat` can be reflashed via `DSP WRITE MODE` at any time.

## Quick checks (zero extra RF lab gear required)

1. **Boot, Menu `19-13`, & RX sanity:**
   - [ ] Radio boots cleanly, **Menu `18-02`** shows `02-05`, **Menu `19-13 CESSB`** defaults to **`ON`** (CAT `EX1913;` → `EX19131;`), RX audio / S-meter / DNR / DNF / NB operate identically to stock.
2. **DVS repeatable Stock `PROC` vs. CESSB `PROC` live A/B check (into a 50 Ω dummy load at 25 W or 50 W):**
   - [ ] Record a 5–8 second speech clip once into the FT-891's built-in **DVS** voice memory (DVS playback feeds through CESSB in USB/LSB!).
   - [ ] Play back the same DVS clip with **`PROC OFF`**, **`PROC 50` + `19-13 CESSB = OFF`** (stock `PROC 50`), and **`PROC 50` + `19-13 CESSB = ON`** (CESSB `PROC 50`) — or toggle live via CAT **`EX19130;`** ↔ **`EX19131;`**:
     - [ ] **COMP** meter deflects proportionally with `PROC` level (`~4–12 dB`).
     - [ ] Average **PO** meter reads noticeably higher in CESSB `ON` vs. stock `PROC 50` (`19-13 OFF`) at equal peak **PO** / lower **ALC** deflection.
     - [ ] Toggle **`19-13 CESSB OFF ↔ ON`** and **`PROC OFF ↔ ON`** between keys (and mid-TX via CAT): zero clicks, pops, or carrier bursts.
3. **Mode & pass-through safety checks (into 50 Ω dummy load):**
   - [ ] **USB and LSB:** Both sidebands transmit cleanly with matching power and normal audio pitch.
   - [ ] **`DATA-U` / `DATA-L`:** With `PROC` left ON in USB, switch to `DATA-U` and send a clean FT8/single-tone audio frame: verify completely linear, uncompressed stock behavior.
   - [ ] **CW & FM:** Key CW (check QSK) and FM briefly into dummy load: clean keying/carrier and clean return to RX.
4. **On-air / KiwiSDR A/B listening check (clear frequency, legal ID):**
   - [ ] Tune a nearby public **KiwiSDR / WebSDR** to your test frequency and record a short A/B transmission (`PROC OFF` vs. `CESSB PROC 30` vs. `CESSB PROC 50` vs. `CESSB PROC 80`) using the same DVS clip.
   - [ ] Verify clean, intelligible voice audio, crisp occupied bandwidth (~2.3–2.5 kHz), no opposite-sideband bleed, and no adjacent-channel splatter.

## Optional RF bench measurement (if a friend has a dummy load + HF SDR)

1. Connect the FT-891 at **10–50 W** to a **50 Ω dummy load** (plus a **−50 to −60 dB RF tap/attenuator** into an HF SDR with **AGC OFF**, or listen nearby on a short stub antenna without clipping the SDR).
2. Feed a repeatable WAV containing **`[2 s 1 kHz tone (100% PEP ref)] + [10 s speech]`** into the **front mic jack** (or use DVS playback).
3. Record raw **IQ files** for `PROC OFF`, `CESSB PROC 30`, `CESSB PROC 50`, and `CESSB PROC 80` (USB and LSB) — and optionally a **3-tone odd-harmonic probe** (`500 + 1500/3 + 2500/5 Hz`).
4. Measure offline from the captured IQ:
   - [ ] Speech RF envelope peak vs. 1 kHz reference tone (expect near-flat `<= +1 dB` peak envelope vs. `+3 to +4 dB` overshoot on stock).
   - [ ] Average RF power & PAPR gain at identical PEP (expect ~`+4 to +5 dB` vs. stock `PROC` / `+6 to +7 dB` vs. `PROC OFF` at fixed PEP, or `+2.5 to +4 dB` under active ALC).
   - [ ] Occupied bandwidth (~2.3 kHz), opposite-sideband suppression (`< -50 dB` through PA), and adjacent-channel IMD comparable to or cleaner than stock.
   - [ ] Optional **100 W full-power** thermal and IMD sanity check keeping ALC in the lower/mid zone.
