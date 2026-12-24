# Operating Profiles / Mode Presets (`profiles`)

Use **F → MODS → PROFL** (or bind **PROFL** to plain `A`/`B`/`C`, `F + A/B/C`,
or `F + push MULTI` with Function Pages 1.1+) to switch between four user-recorded
setups without changing a dozen menus. Profiles requires [Function Pages](../function-pages/README.md).
There is no separate F-LIST page to skip and no **F + QMB** shortcut.

![RadioSim LCD showing the four stock cells with CW highlighted and PROFILE 2: SAVED above them](../../docs/mockups/profiles.png)

*Stock PANEL layout 9 in RadioSim, enlarged and tinted for readability.
Simulator tested (`1.1.0`); prior `1.0.0` was radio tested on 2026-12-23 ([bench-2026-12-23.md](../../docs/bench-2026-12-23.md)). See the [verification checklist](bench-card.md).*

## How to use it

1. Tap **F** through the function lists to **MODS**. Highlight **PROFL** and
   push **MULTI**. Release it. Even a long opening push only opens the picker.
2. Turn **MULTI** in either direction through **SSB**, **CW**, **FT8**, **USR**.
   All four slots are visible. The heading shows the highlighted slot's number
   and whether it has a saved record. These names are labels, not mode restrictions.
3. Use a **new** press:
   - **Tap MULTI** to load. An empty or damaged slot shows **EMPTY** and
     changes nothing.
   - **Hold MULTI** for about a second to save the current setup, replacing
     that slot. A beep and **SAVED** confirm the write.
   - **Tap F** to go back to **PROFL** on MODS. **Hold F** to exit F-LIST.

Load and save return to the operating screen with a brief status message.
The picker also closes after about six seconds of inactivity or on loss of RX.
It remembers the highlighted slot until restart. Opening and browsing the
picker do not write settings. Existing version 2 records need no conversion.

### What is saved vs. kept global

Profiles are designed for switching **how you operate** (SSB vs. CW vs. FT8,
or Day/POTA vs. Night/Shack) without disturbing **station-wide hardware
configuration, calibration, or active computer connections**.

| Category | Scope | Settings & why |
| --- | :---: | --- |
| **Power & TX audio menus** (`16-01`–`16-22`, `15-01`–`15-18`) | **Profile-local** | `16-01`–`16-06` RF power (including shared `16-03 HF PWR`), `16-07`–`16-14` mic/data gains, `16-15` tuner select, `16-16`–`16-22` VOX, and `15-01`–`15-18` TX EQ / P-EQ — each operating style needs its own power ceiling, audio routing, and EQ. |
| **Mode-specific & RX DSP menus** (`01-xx`, `03-xx`, `04-xx`, `06-xx`–`14-xx`) | **Profile-local** | AGC timing, DVS levels, keyer type/weight, CW BK-IN/delay/QSK/`07-12 PC KEYING`, DATA mode/shift/in/PTT/BFO, `11-05 SSB MIC` / `11-07 BFO` / `11-08 PTT` / `11-09 TX BPF`, RX DSP contour/notch/APF widths, scope, and tuning steps. |
| **Display illumination dimmers** (`02-02`, `02-03`, `02-04`) | **Profile-local** *(since `1.1.0`)* | `02-02 KEY BACKLIT`, `02-03 LCD DIMMER`, and `02-04 TX/BUSY LED` save and switch live per profile so Day / Bright-Sun POTA and Night / Shack profiles work cleanly (including `00` backlight off when stacked with [`eco-dim`](../eco-dim/README.md)). |
| **Operating mode & toggles** | **Profile-local** | Active RX mode (`DATA-U`/`USB`/`LSB`/`CW`, etc.), `PROC`/`MEQ`/`MONI` flags & monitor levels, `VOX`/`KEYER` on/off, CW speed & pitch, speech processor level, and `MTR` TX meter choice. |
| **Frequency, band & per-band RX filters** (`WDH`, `SFT`, `DNR`, `NB`, `AGC`) | **Stock / `band-filters`** | Profiles do not overwrite VFO frequencies or band stacks. Stock already keeps separate `WDH`/`SFT` per mode (`DATA` vs `CW` vs `SSB`) inside each band record, so switching mode recalls that mode's width without fighting `band-filters`. |
| **Calibration & memory layout** (`05-17`, memory groups) | **Station-global (protected)** | `05-17 REF FREQ ADJ` (master oscillator calibration) and memory group channel counts (`0xff8d66`–`0xff8d6a`) are tied to the physical radio and memory map, never to an operating mode. |
| **CAT port & emergency channel** (`05-06`–`05-08`, `16-23`) | **Station-global (protected)** | `05-06 CAT RATE`, `05-07 CAT TOT`, `05-08 CAT RTS`, and `16-23 EMG` stay untouched so recalling a profile never drops an active logger, WSJT-X, or flrig serial session. |
| **LCD contrast & UI behavior** (`02-01`, `02-05`–`02-07`) | **Station-global (protected)** | `02-01 LCD CONTRAST` sets the LCD glass bias for your viewing angle (and must stay `1`–`15`, never `0`); `02-05` peak hold, `02-06` ZIN LED, and `02-07` pop-up menu stay consistent across all profiles. |
| **Ergonomics, safety timers & VFO state** (`05-04`, `05-05`, `05-19`, `05-20`, SPLIT, VFO A/B) | **Station-global (protected)** | `05-04` beep level, `05-05` RF/SQL ring assignment, `05-19` APO auto power-off, `05-20` cooling fan policy, CW contest serial-number flags, SPLIT state, and active VFO (A/B) stay untouched on recall. |

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`function-pages`](../function-pages/README.md) 0.2 or newer, which requires [`key-bus`](../key-bus/README.md) 1.1 and [`lifecycle-bus`](../lifecycle-bus/README.md). No scratch lease.
- **Conflicts:** None.
- **Stacks cleanly with:** [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`shift-multi`](../shift-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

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

Both actions check for normal RX, idle sequencing and no active TX requests at entry and again before writing. On recall the 12 whole-byte global offsets (0..4, 24, 30, 36, 39, 53, 91 and 144) and the `02-01 LCD CONTRAST` high nibble of offset 38 come from live RAM, not the slot; `02-02 KEY BACKLIT`, `02-03 LCD DIMMER`, and `02-04 TX/BUSY LED` (offset 37 and the low nibble of offset 38) switch live with the profile. Existing v2 slots already contain all 200 menu bytes and load without migration. Levels, pitch, speed and meter selection are bounded. Recall persists the result to stock FRAM, requests a DSP sync and refreshes the display. Both actions select the RX VFO. A mode change enters Memory Tune or keeps the current mode on a fixed channel; other settings still load.

### Upgrades and rollback

Version 1 slots have no checksum and appear empty. Recreate them from known-good live settings; there is no automatic migration. **Restoring stock firmware does not restore settings.** Stock ignores the profile slots but still uses the ordinary settings and VFO records that a valid recall updated. Keep a verified, radio-specific FRAM backup and a record of your settings. Check power, mode and audio/PTT routing before transmitting. Restoring settings is separate from reverting firmware; do not substitute another radio’s alignment data.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MODS tool | Slot 3 at `0x4900C` (4 B) | Function Pages owns key phases, rotation, timeout and grid display. |
| MAIN flash hook | `0x022F80` (4 B) | Operating-screen feedback only. |
| MAIN flash cave | `0x41E00`–`0x4242F` (1584 B) | Includes the four-cell grid template. |
| MAIN scratch RAM | `0xFF9018`–`0xFF901E` (7 B) | 2 B RAM magic, 4 B cursor and feedback state, 1 B tag scratch. Save and load also stage 212 B on the stack. |
| External SPI FRAM | `0x5810`–`0x5B5F` (848 B) | 4 × 212 B user-recorded slots. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all function-pages profiles` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
