# Phased Morse Code Audio Cues — Bench Verification Card

**Status:** Simulator tested (`0.1.0`) — physical FT-891 audio verification pending.
**Board scope:** MAIN `01-10` only (`0 B` PANEL, `0 B` DSP). Safe with all hardware revisions.
**Dependencies:** `lifecycle-bus` (1.2.0+), `menu-bus`.

## Pre-flight checks

1. Flash MAIN with `lifecycle-bus`, `menu-bus`, and `morse-cues` (optionally stacked with `mode-select` and `band-badge`).
2. Confirm stock boot is completely silent by default (`Menu 19-40 MORSE CUES = OFF`).
3. Confirm Menu `05-04 GENERAL BEEP LEVEL` is non-zero (e.g., `10`) and note current CW pitch (`PTC`).

## Functional bench checks

1. **Menu & CAT persistence:**
   - Open Menu `19-40 MORSE CUES`, cycle `OFF` → `MODE` → `BAND` → `MODE+BAND`, press `MULTI` to save, power cycle, and verify setting persists.
   - Verify CAT `EX1940;` read and `EX19400;`..`EX19403;` writes match Menu `19-40`.
2. **MODE cues (`19-40 = MODE`):**
   - Hold `BAND` to open Mode Select, turn `MULTI` across `SSB`, `CW`, `RTTY`, `DATA`, `AM`, `FM`, and confirm crisp ~20 WPM single-letter cues (`L`/`U`, `C`, `R`, `D`, `A`, `F`) cancel and restart cleanly on rapid turns.
   - Confirm committing the same mode does not double-play, and switching via `mode-select` `LSB / AUTO / USB` or CAT `MD0x;` plays the resolved letter.
3. **BAND cues (`19-40 = BAND`):**
   - Change bands (40 m → 20 m → 15 m → 10 m → 6 m) via `BAND` picker or `band-key` `UP-DN` and confirm clean numeric cues (`40`, `20`, `15`, `10`, `6`) with zero cue on boot or menu exit.
4. **MODE+BAND (`19-40 = MODE+BAND`):**
   - Switch from 40 m LSB to 20 m USB and confirm combined cue (`20 U`) plays cleanly.
5. **Volume & pitch tracking:**
   - Set Menu `05-04 = 0` and verify Morse cues mute completely.
   - Change CW pitch (`PTC`) from 500 Hz to 900 Hz and verify Morse cue pitch tracks it.
6. **TX / CW-keying / Menu lockout (dummy load):**
   - Key PTT or CW paddle while a cue is playing and confirm immediate silence with zero interference to CW sidetone or transmitted audio.
   - Confirm entering Menu or transmitting never emits a cue.
