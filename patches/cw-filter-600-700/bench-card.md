# Bench Verification Card — `cw-filter-600-700`

> **Hardware guard:** Strictly **DSP `02-05` (CS4270 codec hardware)** only. Confirm `18-01 MAIN = 01-10` and `18-02 DSP = 02-05` before flashing. Never flash DSP `02-05` onto `02-06` or `02-08` radios.

## Pre-flash checks

- [ ] Saved a fresh FRAM backup before flashing.
- [ ] Built private stackable MAIN + DSP images outside any Git/jj checkout and confirmed composed DSP `.dat` is `<= 131,072 B` (`124,292 B` solo; `131,052 B` 5-way with `ft891_scope` + `dsp-idle` + `cat-dvs-upload` + `cessb`; `< 129,200 B` with `spectral-dnr` / `rx-eq`).

## On-radio receive-only checks (no TX required)

1. **Cold boot & stock audio sanity**
   - [ ] Radio boots normally in USB/LSB/CW/AM/FM with normal receiver audio and clean S-meter/spectrum scope (verifies `.cinit` table reconstruction on real cold SRAM).
2. **CW Normal MULTI stepping & LCD display**
   - [ ] Switch to **CW-U**, confirm **NAR** is OFF, activate **WDH**, and turn **MULTI** across `500 → 600 → 700 → 800 → 1200 Hz` and back `800 → 700 → 600 → 500 Hz`.
   - [ ] Verify LCD toast and filter bar read `600Hz` and `700Hz` cleanly with proportional passband graphic and zero audio pops/glitches.
3. **CW Narrow (`NAR`) & mode-switch preservation**
   - [ ] Set `600 Hz`, toggle **NAR** ON (confirm narrow steps stay `50..500 Hz`), toggle **NAR** OFF (confirm `600 Hz` returns).
   - [ ] Switch `CW-U → USB → CW-U` and `CW-U → CW-L → CW-U` and confirm `600 Hz` / `700 Hz` remains active and audible.
4. **Measured passband & IF-SHIFT**
   - [ ] Using band noise or a weak swept CW carrier/TinySA audio sweep, confirm `-6 dB` passband widens cleanly across `500 → 600 → 700 → 800 Hz` with sharp CW skirts on `600` and `700 Hz`.
   - [ ] Adjust **SHIFT** (`+200 Hz` / `-200 Hz`) while on `600 Hz` and `700 Hz` and confirm the passband shifts smoothly without audio dropouts.
5. **CAT `SH0` & reboot persistence**
   - [ ] Send `SH0118;` (expect `SH0;` -> `SH0118;`, LCD `600Hz`), `SH0119;` (expect `SH0;` -> `SH0119;`, LCD `700Hz`), and `SH0120;` (expect `?;`).
   - [ ] Power-cycle the radio on `600 Hz` and confirm `600 Hz` persists across reboot.
