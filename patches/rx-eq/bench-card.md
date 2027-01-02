# Bench verification card — `rx-eq`

> **STOP — MANDATORY HARDWARE PRE-FLIGHT (`Menu 18-02 == 02-05` ONLY):**
>
> 1. Power on the FT-891 and open **Menu `18-02` (`DSP VERSION`)**.
> 2. **Confirm it displays `02-05`** (Cirrus Logic **`CS4270`** audio codec).
> 3. **DO NOT PROCEED** if `Menu 18-02` displays **`02-06`**, **`02-08`** (`TLV320AIC3204` codec), or anything other than `02-05`.
> 4. Keep a known-good copy of stock `AH065_V0205.dat` (`124,260` bytes) ready for rollback.

Use this checklist when verifying `patches/rx-eq` v0.1.0 (`MAIN 01-10` + `DSP 02-05` / `CS4270` only) on a physical FT-891.

## Pre-flight & recovery readiness

- [ ] Confirmed **Menu `18-02 DSP VERSION == 02-05`** on the target radio.
- [ ] Confirmed composed `.dat` length is `<= 131,072` bytes (both solo and stacked with `ft891_scope`, `dsp-idle`, `cat-dvs-upload`, `cessb`, and `spectral-dnr`).
- [ ] Flashed DSP in `DSP WRITE MODE` and MAIN via `891flash` with SHA-256 verification.

## RX listening & UI checks

1. **Boot & bit-exact `OFF` bypass:**
   - [ ] Radio boots cleanly with **Menu `19-31 RX EQ`** defaulting to **`OFF`** (`EX1931;` → `EX19310;`).
   - [ ] Verify normal stock RX audio, S-meter, Contour, APF, DNR, and NB across USB, LSB, CW, AM, and FM.
2. **Menu `19-31` interactive `0x40` sub-screen:**
   - [ ] Open Menu `19-31 RX EQ` and press `MULTI` to enter the 4-row `0x40` PEQ sub-screen.
   - [ ] Select `VOICE`, `CW`, and `DX` on Row 0 while listening to live SSB/CW signals and verify immediate audible tone shaping without clicks or dropouts.
   - [ ] Select Row 1 (`BND-1`), press `MULTI` (auto-copies active factory preset to `USR1`), sweep `Freq`, `Q`, and `Gain` (`-20`..`+10 dB`) while listening, and verify extreme `+10 dB` boost remains clean without clipping/wrap.
   - [ ] Press `[CLAR]` on a band row to reset it flat; press `[F]` to leave field edit, `[F]` again to return to exact Menu row `19-31`, and `[F]` a third time to exit Menu.
   - [ ] Power-cycle the radio and verify `USR1` and its custom band settings persist (`EX1931;` → `EX19314;`) and take effect immediately on boot.
3. **`[F]` → `MODS` → `EQ` & hotkeys:**
   - [ ] Open `[F]` → `MODS` → `EQ` and switch presets (`OFF`, `VOICE`, `CW`, `DX`, `USR1`, `USR2`).
   - [ ] Bind `EQ` to plain `A`/`B`/`C`, `F + A/B/C`, and `F + MULTI` and verify direct preset picker launch on RX (and safe rejection during TX).
4. **All-mode & TX→RX check:**
   - [ ] Verify RX EQ works across USB, LSB, CW, DATA-U, AM, and FM with clean mode-change transitions.
   - [ ] Key brief PTT TX into a 50 Ω dummy load and release back to RX with RX EQ ON; verify clean TX→RX audio return.
