# Operating Profiles / Mode Presets (`profiles`)

Adds **four on-radio user-recordable operating profiles** (**`P1:SSB`**, **`P2:CW`**, **`P3:FT8`**, **`P4:USR`**) so you can switch between SSB voice, CW, and FT8/digital setups in seconds — restoring your TX power, mic/data audio routing, PTT select, TX EQ, keyer/break-in settings, operating mode, `PROC`/`MEQ`/`VOX`/`KYR`, and TX meter selection together without hunting through a dozen menus.

![FT-891 160x48 LCD mockup showing [F]+[QMB] profile picker, long-hold MULTI saving P3:FT8, and short-tap MULTI loading P2:CW](../../docs/mockups/profiles.png)

*(Mockup highlights the Page 4 profile bar and changed mode badge in red for clarity; everything renders monochrome black on the actual 160×48 LCD.)*

> **Status:** Simulator-tested (`cpu`); **not yet bench-tested on a physical FT-891**. See [`bench-card.md`](bench-card.md) before relying on it on hardware.

## How to use it

All four slots start **empty** on first boot so you can never accidentally load guessed TX power or PTT settings you did not save yourself.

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

- `+0` (`1 B`): magic `'P'` (`0x50`)
- `+1` (`1 B`): format version (`0x01`)
- `+2` (`1 B`): operating mode (`0..10`, including DATA-FM, applied via stock `vfo_set_operating_mode` `0x006C1C` when changed)
- `+3` (`1 B`): `proc_eq_and_split_flags & 0x05` (`0xFF8CD3` bits 0 & 2; SPLIT bit 4 and VFO-B bit 7 preserved)
- `+4` (`1 B`): `vox_and_keyer_flags & 0xC0` (`0xFF8CD4` bits 7 & 6)
- `+5..+9` (`5 B`): `monitor_level_voice` (`0xFF8CE6`), `monitor_level_cw` (`0xFF8CE7`), `cw_pitch_setting` (`0xFF8CE8`), `cw_key_speed_wpm` (`0xFF8D18`), `speech_proc_level` (`0xFF8D1A`)
- `+10` (`1 B`): `tx_meter_select & 0x0F` (`0xFF8D1F` low nibble)
- `+11` (`1 B`): reserved (`0x00`)
- `+12..+211` (`200 B`): numbered menu block (`0xFF8D66`–`0xFF8E2D`)

On load, 14 protected offsets inside `0xFF8D66`–`0xFF8E2D` (`0..4`, `24`, `30`, `36..39`, `53`, `91`, `144`) are snapshotted onto the stack before `fram_read_block` and restored immediately afterward, then the updated runtime fields and 200-byte menu block are persisted to stock FRAM (`0x0153`, `0x0166`, `0x0198`, `0x01E6`) followed by a forced DSP parameter sync and full refresh. Both save and recall select the RX VFO first. On a mode change the stock selector enters Memory Tune or refuses the change on a fixed channel; the stored channel stays intact. Other settings still load. Version 1 has no payload checksum: monitor and processor levels, pitch, key speed and meter selection are bounded on recall, but the menu snapshot is trusted.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `f_chord[6]` (`0x40218`) + `modal_key[0]` (`0x402A0`) — 2 × 4 B | Zero conflict with `menu-favorites`, `softkey-pages`, or `idle-multi`. |
| MAIN flash hooks | `0x00B52C` (`jsr` `multi_knob_handler` in `display_task`), `0x022F80` (`jsr` `status_overlay_builder` in `panel_build_operating_payload`) — 2 × 4 B | Clear of `idle-multi` (`0x00B98C`, `0x022F6C`), `dual-tx-meter` (`0x022F94`), and `voltmeter` (`0x022280`). |
| MAIN flash cave | `0x41E00`–`0x424B7` (1720 B) | High erased arena. |
| MAIN scratch RAM | `0xFF9018`–`0xFF9029` (18 B) | 2 B RAM magic (`'PR'`) + 4 B picker state + 12 B FRAM header scratch. |
| External SPI FRAM | `0x5810`–`0x5B5F` (848 B) | 4 × 212 B user-recorded slots. |

### Build & verify

```sh
mise run test-c profiles
mise -E h8 run verify-all profiles
mise -E h8 run build-patch patches/profiles/patch.toml \
  --image /path/to/AH065_M_V0110.bin --stackable --out /tmp/profiles.patch.json
```
