# Operating Profiles / Mode Presets (`profiles`)

Adds **four on-radio user-recordable operating profiles** (**`P1:SSB`**, **`P2:CW`**, **`P3:FT8`**, **`P4:USR`**) so you can switch between SSB voice, CW, and FT8/digital setups in seconds — restoring your TX power, mic/data audio routing, PTT select, TX EQ, keyer/break-in settings, operating mode, `PROC`/`MEQ`/`VOX`/`KYR`, and TX meter selection together without hunting through a dozen menus.

![FT-891 160x48 LCD mockup showing [F]+[QMB] profile picker, long-hold MULTI saving P3:FT8, and short-tap MULTI loading P2:CW](../../docs/mockups/profiles.png)

*(Mockup highlights the Page 4 profile bar and changed mode badge in red for clarity; everything renders monochrome black on the actual 160×48 LCD.)*

> **Status:** Simulator-tested (`cpu`); **not yet bench-tested on a physical FT-891**. See [`bench-card.md`](bench-card.md) before relying on it on hardware.

## How to use it

Unsaved and version 1 slots appear **empty**. Save each profile again after upgrading.

### Saving a profile (configure your radio once per operating style)

1. Set up your FT-891 the way you like it — for example, for **FT8**: switch to `DATA-U`, set `16-03 HF PWR` = 30 W, `08-01 DATA MODE` = `OTHERS`, `08-03`/`08-04` = `1500 Hz`, `08-09 DATA IN` = `REAR`, `08-12 DATA BFO` = `USB`, `PROC` OFF, `VOX` OFF, and `MTR` = `ALC`.
2. From the normal receive screen, press **`[F]` + `[QMB]`**. Page 4 opens the profile picker (`P1:SSB   EMPTY`) without changing anything on the radio yet.
3. Turn **`MULTI`** to pick **`P3:FT8`**.
4. **Long-hold `MULTI` (~1 second)** until the confirmation beep plays and Page 4 flashes **`SAVED  P3:FT8`**.
5. Repeat for **`P1:SSB`**, **`P2:CW`**, and **`P4:USR`** (e.g., QRP/POTA or Winlink).

### Recalling a profile

1. Press **`[F]` + `[QMB]`** on the normal receive screen.
2. Turn **`MULTI`** to highlight the slot you want (populated slots show **`LD/SV`**; unsaved slots show **`EMPTY`**).
3. **Short-tap `MULTI`** — plays the confirmation beep, applies the saved profile live, and flashes **`LOADED P2:CW`**. (Tapping an `EMPTY` slot flashes `EMPTY` and leaves the radio unchanged.)
4. To back out without making changes, tap **`[F]`** or **`[QMB]`**, key PTT, or wait ~6 seconds for the picker to close automatically.

### What is saved vs. kept global

| Category | Saved in each profile? | Details |
| --- | :---: | --- |
| **Power & TX audio menus** (`16-xx`, `15-xx`) | **Yes** | `16-01`–`16-06` power (including shared `16-03 HF PWR`!), `16-07`–`16-14` mic/data gains, `16-15` tuner, `16-16`–`16-22` VOX, and all `15-01`–`15-18` TX EQ / P-EQ settings. |
| **Mode-specific menus** (`04-xx`, `07-xx`, `08-xx`, `11-xx`, `12-xx`) | **Yes** | Keyer type/weight, CW BK-IN type/delay/QSK/`07-12 PC KEYING`, DATA mode/shift/in/PTT/BFO, `11-05 SSB MIC` / `11-07 BFO` / `11-08 PTT` / `11-09 TX BPF`, RX DSP contour/notch/APF widths. |
| **Operating mode & toggles** | **Yes** | Active mode (`DATA-U`/`USB`/`LSB`/`CW`, etc.), `PROC`/`MEQ`/`MONI` flags & monitor levels, `VOX`/`KEYER` on/off, CW speed & pitch, speech processor level, and `MTR` TX meter choice. |
| **Per-band RX filters** (`WDH`, `SFT`, `DNR`, `NB`, `AGC`) | **Stock / `band-filters`** | Stock already keeps separate `WDH`/`SFT` per mode (`DATA` vs `CW` vs `SSB`) inside each band's record, so switching mode automatically recalls that mode's width without fighting `band-filters`. |
| **Station-global & calibration settings** | **Protected (never overwritten)** | `05-17 REF FREQ ADJ` oscillator calibration, memory group counts, `02-01`–`02-07` display/contrast/dimmers/peak/pop-up, `05-04` beep, `05-05` RF/SQL VR, `05-06`–`05-08` CAT rate/TOT/RTS (keeps active CAT links alive), `05-19` APO, `05-20` fan, `16-23` EMG, contest serial number, SPLIT state, and active VFO (A/B). |

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`key-bus`](../key-bus/README.md) (v0.3 with `modal_key` support).
- **Conflicts:** None.
- **Stacks cleanly with:** [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`idle-multi`](../idle-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### FRAM slot format (`0x5810`–`0x5B5F`, 848 B)

Four 212-byte slots (`0x5810 + slot * 212`, `slot = 0..3`):

- `+0`: commit and format tag (0xA2 for v2, zero while saving)
- `+1`: RX operating mode (0..10, including DATA-FM)
- `+2..3`: MEQ/PROC/MONI (mask 0x05) and VOX/KEYER (mask 0xC0)
- `+4..9`: voice and CW monitor levels, CW pitch and speed, speech processor level and TX meter selection
- `+10..209`: all 200 numbered menu bytes
- `+210..211`: big-endian CRC-16/CCITT-FALSE over bytes 0..209 (polynomial 0x1021, initial 0xFFFF, no reflection or final XOR)

Save stages one snapshot, clears the old tag, writes the body and CRC, then publishes the tag last. An interrupted replacement can lose the old slot. The picker checks only the tag. MULTI reads the entire slot again into a 212-byte stack buffer, checks the tag, CRC and mode, then applies that same snapshot. A failed check shows **EMPTY** without changing live settings or FRAM. The CRC detects accidental damage, not intentional edits or every possible multi-bit error.

Both actions check for normal RX, idle sequencing and no active TX requests at entry and again before writing. On recall the 14 global offsets (0..4, 24, 30, 36..39, 53, 91 and 144) come from live RAM, not the slot. Levels, pitch, speed and meter selection are bounded. Recall persists the result to stock FRAM, requests a DSP sync and refreshes the display. Both actions select the RX VFO. A mode change enters Memory Tune or keeps the current mode on a fixed channel; other settings still load.

### Upgrades and rollback

Version 1 slots have no checksum and appear empty. Recreate them from known-good live settings; there is no automatic migration. **Restoring stock firmware does not restore settings.** Stock ignores the profile slots but still uses the ordinary settings and VFO records that a valid recall updated. Keep a verified, radio-specific FRAM backup and a record of your settings. Check power, mode and audio/PTT routing before transmitting. Restoring settings is separate from reverting firmware; do not substitute another radio’s alignment data.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `f_chord[6]` (`0x40218`) + `modal_key[0]` (`0x402A0`) — 2 × 4 B | Zero conflict with `menu-favorites`, `softkey-pages`, or `idle-multi`. |
| MAIN flash hooks | `0x00B52C` (`jsr` `multi_knob_handler` in `display_task`), `0x022F80` (`jsr` `status_overlay_builder` in `panel_build_operating_payload`) — 2 × 4 B | Clear of `idle-multi` (`0x00B98C`, `0x022F6C`), `dual-tx-meter` (`0x022F94`), and `voltmeter` (`0x022280`). |
| MAIN flash cave | `0x41E00`–`0x4247B` (1660 B) | High erased arena. |
| MAIN scratch RAM | `0xFF9018`–`0xFF901E` (7 B) | 2 B RAM magic, 4 B picker state, 1 B tag scratch. Save and load also stage 212 B on the stack. |
| External SPI FRAM | `0x5810`–`0x5B5F` (848 B) | 4 × 212 B user-recorded slots. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all profiles` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
