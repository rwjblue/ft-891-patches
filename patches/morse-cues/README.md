# Phased Audio / Morse Code Cues · MAIN 01-10

[Issue #267](https://github.com/rwjblue/ft-891-patches/issues/267) ·
[Bench verification card](bench-card.md)

Optional MAIN-only (`0 B` PANEL, `0 B` DSP) Morse code audio cues for
eyes-free / mobile and low-vision operation. Reuses the FT-891's built-in
TPU3 sine-wave beep generator routed to the speaker and headphone output —
no DSP or PANEL firmware changes required.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-40` — `MORSE CUES` (CAT `EX1940`)

Play crisp ~20 WPM Morse audio cues through the speaker/headphones on mode and/or band changes (volume follows Menu 05-04; pitch follows CW pitch).

- **Kind:** `enum` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Silent — no Morse audio cues (default). |
| `1` | `MODE` | Play a single-letter Morse cue (L/U/C/A/F/R/D) on mode changes and Mode Select scrolling. |
| `2` | `BAND` | Play a short Morse band cue (160/80/60/40/30/20/17/15/12/10/6/MW/G) on RX band changes. |
| `3` | `MODE+BAND` | Play Morse cues on both mode and band changes. |

<!-- menu-settings:end -->

## How it works

- **Phased opt-in levels (`Menu 19-40 MORSE CUES` / CAT `EX1940`):**
  - **`OFF` (`0`, default):** completely silent with zero TPU3 activity.
  - **`MODE` (`1`):** plays a crisp single-letter Morse cue (`L` LSB, `U` USB,
    `C` CW/CW-R, `A` AM, `F` FM/FM-N, `R` RTTY-L/U, `D` DATA-L/U) both while
    scrolling Mode Select and when committing or switching operating modes
    (including `mode-select`'s `LSB / AUTO / USB` sub-picker and CAT `MD`
    changes).
  - **`BAND` (`2`):** plays a short Morse band cue (`160`, `80`, `60`, `40`,
    `30`, `20`, `17`, `15`, `12`, `10`, `6`, `MW`, `G`) on every RX VFO band
    change.
  - **`MODE+BAND` (`3`):** plays both mode and band cues (e.g. `20 U` when
    switching from 40 m LSB to 20 m USB).
- **Non-blocking & cancel-on-turn:** driven on `lifecycle-bus` 1.2+ extended
  slot `8` (`0x58e40`) at ~20 WPM (`60 ms` dit, `180 ms` dah). Any new mode
  or band change immediately cancels and replaces the active cue so cues
  never queue up behind fast knob turns.
- **Volume & pitch:** volume follows stock Menu `05-04 GENERAL BEEP LEVEL`
  (setting `05-04 = 0` cleanly mutes cues). Pitch follows the operator's live
  CW pitch (`active_cw_pitch_code`, 300–1050 Hz, default 700 Hz).
- **TX / CW-keying & menu lockouts:** never plays during TX, PTT, MOX, CAT
  TX, ATAS/FC-50 tuning, CW keying/spot, menus, service alignment, scan, or
  spectrum scope, and yields cleanly to any active stock TPU3 tone or alert
  without stopping it.
- **Extensible design:** Menu `19-40` maps through a bitmask trigger table
  (`mc_event_mask_lut`) backed by a 4-byte versioned FRAM record
  (`0x6080..0x6083`, `['M', 0x01, setting, 0x00]`) so future announcement
  phases can be added without breaking saved settings.

## Footprint

- **MAIN 01-10:** code cave at `0x55700` (zero stock hooks), `24 B` scratch
  RAM (`0xFF9A40..0xFF9A57`), `4 B` FRAM (`0x6080..0x6083`).
- **Requires:** `lifecycle-bus` (1.2.0+, extended slot `8` at `0x58e40`) and
  `menu-bus` (slot `39`, Menu `19-40`).
- **PANEL / DSP:** `0 B` (MAIN-only, compatible with all hardware revisions).
