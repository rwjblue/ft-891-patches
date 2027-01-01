# Bench verification card — `spectral-dnr`

> **STOP — MANDATORY HARDWARE PRE-FLIGHT (`Menu 18-02 == 02-05` ONLY):**
>
> 1. Power on the FT-891 and open **Menu `18-02` (`DSP VERSION`)**.
> 2. **Confirm it displays `02-05`** (Cirrus Logic **`CS4270`** audio codec).
> 3. **DO NOT PROCEED** if `Menu 18-02` displays **`02-06`**, **`02-08`** (rev-5 `TLV320AIC3204` codec), or anything other than `02-05`.
> 4. Verify your local stock `AH065_V0205.dat` SHA-256 matches `c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600` (`124,260` bytes) and keep a known-good copy ready for rollback.

Use this checklist when verifying `patches/spectral-dnr` v0.1.0 (`MAIN 01-10` + `DSP 02-05` / `CS4270` only, with Menu `19-16 DNR TYPE` / CAT `EX1916` runtime A/B toggle) on a physical FT-891.

## Pre-flight & recovery readiness

- [ ] Confirmed **Menu `18-02 DSP VERSION == 02-05`** on the target radio.
- [ ] Verified stock `AH065_V0205.dat` (`124,260` bytes, SHA-256 `c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600`).
- [ ] Built private `.dat` / stackable `"dat-l2"` JSON strictly outside any Git/jj checkout and confirmed composed `.dat` length is `<= 131,072` bytes (`121,388 B` solo — `2,872 B` smaller than stock via boot-reconstructed FFT twiddles; `128,148 B` 5-way stacked with `ft891_scope` + `dsp-idle` + `cat-dvs-upload` + `cessb`).
- [ ] Flashed in **`DSP WRITE MODE`** (`[PWR/LOCK]` + `[F]` + `[C]` while powering on; keep rear `PGM` switch at `RIGHT`) with version and SHA-256 guards.
- [ ] Confirmed stock recovery readiness: `spectral-dnr` contains zero EMIFA (`0x60000000`) references, so stock `AH065_V0205.dat` can be reflashed via `DSP WRITE MODE` at any time.

## Quick RX listening & A/B checks (no RF lab gear required)

1. **Boot, Menu `19-16`, & CAT sanity:**
   - [ ] Radio boots cleanly, **Menu `18-02`** shows `02-05`, **Menu `19-16 DNR TYPE`** defaults to **`SPECTRAL`** (CAT `EX1916;` → `EX19161;`).
   - [ ] With **`DNR OFF`**, verify normal RX audio, S-meter, NB, DNF, and Contour across USB, LSB, CW, AM, and FM.
2. **Live `SPECTRAL` vs. `YAESU` A/B comparison on noisy 40 m / 20 m SSB:**
   - [ ] Tune a moderate-to-weak SSB QSO or net over S5–S9 band noise (`USB` on 20 m or `LSB` on 40 m).
   - [ ] Enable **`DNR`** and step levels **`3 → 6 → 10 → 15`** with **`19-16 DNR TYPE = SPECTRAL`**:
     - [ ] Band noise drops smoothly and monotonically as `DNR` increases, without the "underwater / bubbling" artifacts of stock leaky-LMS.
     - [ ] Voice remains natural and intelligible during syllables and returns cleanly after pauses.
   - [ ] Open **Menu `19-16 DNR TYPE`** while listening (or send CAT **`EX19160;`** ↔ **`EX19161;`**) and toggle **`SPECTRAL` ↔ `YAESU`** live:
     - [ ] Audio switches cleanly between Spectral NR and stock leaky-LMS DNR with zero clicks, pops, or hangs.
   - [ ] Toggle **`DNR OFF ↔ ON`** repeatedly (especially if stacked with `dsp-idle`): verify clean silence-to-NR transitions and zero stale state.
3. **Persistence & non-SSB pass-through checks:**
   - [ ] Set **Menu `19-16 DNR TYPE = YAESU`**, press `MULTI` to save, power-cycle the radio, and confirm **Menu `19-16`** still shows **`YAESU`** (`EX1916;` → `EX19160;`); switch back to **`SPECTRAL`** and save.
   - [ ] Switch to **CW**, **AM**, **FM**, and **DATA-U**: verify stock RX/DNR behavior (and CW zero-beat / APF if used) is completely unchanged.
   - [ ] Key brief **PTT TX** in USB/LSB (into a 50 Ω dummy load) and release back to RX with `DNR ON`: verify clean TX→RX return with no burst or distortion.
