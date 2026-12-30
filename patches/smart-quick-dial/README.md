# FT-891 Smart Quick Dial (MAIN 01-10)

Turns `MULTI` into a sticky, mode-aware coarse VFO tuning knob without breaking soft-key controls or taking extra RAM or FRAM. Standalone `MAIN 01-10` mod (`PANEL` and `DSP` untouched); supersedes upstream `quickdial_fine` (`conflicts = ["quickdial_fine"]`). Simulator tested only.

![RadioSim FT-891 LCD showing stock Menu 14-01 QUICK DIAL displaying the mode-aware AUTO default](../../docs/screenshots/smart-quick-dial.png)

<!-- menu-settings:start -->

## Menu Settings

### Stock Menu `14-01` — `QUICK DIAL` (CAT `EX1401`)

Adds mode-aware AUTO step (500 Hz in CW/RTTY/DATA, 1 kHz in LSB/USB) alongside 1/5/10/50/100/500 kHz fixed steps, with [CLAR] reset and default indicator on AUTO (6).

- **Kind:** `enum` · **Default:** `AUTO`

| Value | Label | Description |
| :---: | --- | --- |
| `6` | `AUTO` | 500 Hz in CW/RTTY/DATA, 1 kHz in LSB/USB; 1st in menu scroll order (default). |
| `0` | `1kHz` | 1 kHz fixed Quick Dial step. |
| `1` | `5kHz` | 5 kHz fixed Quick Dial step. |
| `2` | `10kHz` | 10 kHz fixed Quick Dial step. |
| `3` | `50kHz` | 50 kHz fixed Quick Dial step. |
| `4` | `100kHz` | 100 kHz fixed Quick Dial step. |
| `5` | `500kHz` | 500 kHz fixed Quick Dial step. |

<!-- menu-settings:end -->

## Two-knob tuning at a glance

Press **`MULTI`** once on the VFO screen to enter Quick Dial, then leave **`MULTI`** for coarse grid jumps and the **Main VFO** knob for fine tuning — just like Elecraft KX2 `OFS/B` or IC-705 coarse `MULTI` tuning.

On stock firmware, turning the Main VFO dial immediately cancels Quick Dial and drops `MULTI` back onto whichever soft key last had focus. Smart Quick Dial keeps VFO-A Quick Dial armed across Main VFO fine tuning in plain VFO, so you can jump to a signal on the grid with `MULTI` and zero-beat with the Main VFO dial without re-arming every time.

### Which display digits move per click?

Examples at **`7.200.00` MHz** (40 m SSB) and **`7.030.00` MHz** (40 m CW) with stock Main VFO fine steps (`14-02 = 10 Hz` SSB, `14-03 = 10 Hz` CW):

| Band / Mode | Starting Display | Control & Setting | Step / Click | Display After +1 Click | Digit That Moves |
| --- | --- | --- | ---: | --- | --- |
| **40 m SSB** | `7.200.00` | Main VFO (normal) | `10 Hz` | `7.200.01` | 10 Hz (rightmost) |
| **40 m SSB** | `7.200.00` | Main VFO (`FAST`) | `100 Hz` | `7.200.10` | 100 Hz |
| **40 m SSB** | `7.200.00` | `MULTI` Quick Dial (`14-01 = AUTO`, default) | `1 kHz` | `7.201.00` | **1 kHz** |
| **40 m SSB** | `7.200.00` | `MULTI` Quick Dial (`14-01 = 5kHz`) | `5 kHz` | `7.205.00` | **1 kHz** (by 5) |
| **40 m SSB** | `7.200.00` | `MULTI` Quick Dial (`14-01 = 10kHz`) | `10 kHz` | `7.210.00` | **10 kHz** |
| **40 m CW** | `7.030.00` | Main VFO (normal) | `10 Hz` | `7.030.01` | 10 Hz (rightmost) |
| **40 m CW** | `7.030.00` | Main VFO (`FAST`) | `100 Hz` | `7.030.10` | 100 Hz |
| **40 m CW** | `7.030.00` | `MULTI` Quick Dial (`14-01 = AUTO`, default) | `500 Hz` | `7.030.50` | **100 Hz** (`.00` ↔ `.50`) |
| **40 m CW** | `7.030.00` | `MULTI` Quick Dial (`14-01 = 1kHz`) | `1 kHz` | `7.031.00` | **1 kHz** |
| **40 m CW** | `7.030.00` | `MULTI` Quick Dial (`14-01 = 10kHz`) | `10 kHz` | `7.040.00` | **10 kHz** |

Grid snapping works automatically on off-grid frequencies: in CW `AUTO` (`500 Hz`), tuning from `14.045.70` down snaps to `14.045.50` (next click `14.045.00`), and turning up snaps to `14.046.00` (next click `14.046.50`). In SSB `AUTO` (`1 kHz`), `14.234.70` snaps down to `14.234.00` or up to `14.235.00`. Matching stock and `quickdial_fine`, `FAST` does not scale SSB/CW/RTTY/DATA Quick Dial steps.

## Part 1 — Mode-aware Quick Dial (`Menu 14-01 QUICK DIAL`)

Uses the stock 3-bit field (bits `2..0`) of Menu `14-01` (`0xFF8DAA`, persisted in stock FRAM `0x022A`), preserving bits `7..3` untouched. Front-panel scrolling runs in ascending non-wrapping order (`AUTO → 1kHz → 5kHz → 10kHz → 50kHz → 100kHz → 500kHz`), so turning one click below `1kHz` selects `AUTO`.

| Stored (`EX1401`) | Menu Order | LCD Label | Quick Dial Step | Stock Rollback (`& 3`) |
| :---: | :---: | :---: | --- | --- |
| `6` | 1st (bottom, **default**) | `AUTO` | `500 Hz` CW/RTTY/DATA, `1 kHz` LSB/USB | `2` (`500 kHz`, valid stock) |
| `0` | 2nd | `1kHz` | `1 kHz` | `0` (`50 kHz`) |
| `1` | 3rd | `5kHz` | `5 kHz` | `1` (`100 kHz`) |
| `2` | 4th | `10kHz` | `10 kHz` | `2` (`500 kHz`) |
| `3` | 5th | `50kHz` | `50 kHz` | `3` (safe stock) |
| `4` | 6th | `100kHz` | `100 kHz` | `0` (`50 kHz`) |
| `5` | 7th (top) | `500kHz` | `500 kHz` | `1` (`100 kHz`) |

- **CAT `EX1401`:** accepts `EX14010;` through `EX14016;` (`EX14016;` = `AUTO`) and rejects `EX14017;`–`EX14019;` with `?;`. Any corrupt value `7` is clamped safely to `AUTO` (`6`) everywhere.
- **`[CLAR]` reset parity:** both `[CLAR]` reset and the Menu default indicator agree on `6` (`AUTO`), matching the Web Flasher’s post-flash settings upgrade default while keeping stock rollback safe (`6 & 3 = 2` = `500 kHz`).
- **`AUTO` per-mode steps:**
  - `LSB` (`0`), `USB` (`1`): **`1 kHz`**
  - `CW-U` (`2`), `CW-L` (`3`), `RTTY-L` (`6`), `RTTY-U` (`7`), `DATA-L` (`8`), `DATA-U` (`9`): **`500 Hz`**
  - `AM` (`4`) and `FM` / `FM-N` (`5`, `10`): untouched stock `14-06` and `14-07` channel steps.
- **Persistence:** saves and recalls automatically with stock FRAM menu persistence, factory reset (`MENU` / `ALL`), and [Profiles](../profiles/README.md).

## Part 2 — Sticky Quick Dial & coexistence

- **Arm Quick Dial:** short-press `MULTI` once on the VFO screen. Turning the Main VFO knob in plain VFO (including Spectrum Scope) keeps VFO-A Quick Dial armed instead of clearing focus.
- **VFO-B toggle (stock preserved):** a 2nd `MULTI` press switches to VFO-B (`100 Hz` / `1 kHz` `FAST`, already sticky); a 3rd `MULTI` press returns to VFO-A Quick Dial.
- **Exit to soft keys:** tapping any adjustable soft key (`WDH`, `SHF`, `DNR`, `NB`, `SPD`, `MON`, `PRC`, `MTR`, `AGC`, or `[CLAR]`) moves `MULTI` straight to that control. Toggle-only soft keys (`IPO`, `ATT`, `NAR`, `BK-IN`) toggle without cancelling Quick Dial. One press of `MULTI` returns to Quick Dial.
- **Memory → `MT` safety:** in Memory, `MT`, `HOME`, `QMB`, or `PMS` (`vfo_memory_mode_flags & 0x7E != 0`), turning the Main VFO dial still calls stock `softkey_clear_focus_flags` (`0x003F3C`) so turning out of Memory into `MT` clears memory-channel focus just like stock.
- **Stacked mods:** coexists cleanly with [Shift MULTI](../shift-multi/README.md) (`[F]` + turn `MULTI`), [Menu Favorites](../menu-favorites/README.md) live overlays, [Soft-key pages](../softkey-pages/README.md) (`[F]` + `[CLAR]`), [Mode & Sideband Select](../mode-select/README.md), [Profiles](../profiles/README.md), and `bandupdown`. Do not combine with upstream `quickdial_fine`.

## Footprint and hooks

- MAIN code: 496 bytes at `0x4F400`. Scratch RAM: 0 B. FRAM: 0 B.
- MAIN Menu `14-01` jump-table pointers: `0x01000A`, `0x010BF4`, `0x01174A`, `0x01219E`, `0x012BB0`, `0x015C50`, `0x0171E8`.
- MAIN hooks: `0x027734` (`vfo_get_tuning_step_hz` SSB/CW/RTTY/DATA Quick Dial branch), `0x00B6BC` (`main_dial_step_dispatch` focus-clear call).

[Issue #178](https://github.com/rwjblue/ft-891-patches/issues/178) · [Checks](bench-card.md)
