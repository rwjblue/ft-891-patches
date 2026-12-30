# VFO Dial Steps (`vfo-dial-steps`)

![RadioSim FT-891 LCD showing stock Menu 14-02 SSB DIAL STEP (10Hz/1kHz), 14-03 AM DIAL STEP (50Hz), and 14-05 CW/RTTY/DATA DIAL STEP (10Hz/1kHz)](../../docs/screenshots/vfo-dial-steps.png)

Extends the main VFO tuning step choices in Menu **`14-02`** (`SSB DIAL STEP`), Menu **`14-03`** (`AM DIAL STEP`), and Menu **`14-05`** (`CW/RTTY/DATA DIAL STEP`) with **`50Hz`**, **`100Hz`**, and **`10Hz/1kHz`** options.

With **`[FAST]`** enabled, **`50Hz`** tunes in exact **`500 Hz`** grid-snapped steps and **`100Hz`** or **`10Hz/1kHz`** tunes in exact **`1 kHz`** grid-snapped steps—making it easy to cruise SSB, AM, CW, and DATA calling frequencies without staring at the display.

- **Target:** `MAIN 01-10` only (`PANEL` and `DSP` untouched)
- **Dependencies:** None (standalone; stacks cleanly with `quickdial_fine` and every other mod)
- **Status:** Simulator tested only (requires physical radio bench verification before 1.0)

<!-- menu-settings:start -->

## Menu Settings

### Stock Menu `14-02` — `SSB DIAL STEP` (CAT `EX1402`)

Extends stock SSB main VFO dial steps with 50Hz, 100Hz, and 10Hz/1kHz (500 Hz / 1 kHz grid-snapped with [FAST]; Clarifier capped at <= 10 Hz).

- **Kind:** `enum` · **Default:** `10Hz`

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `2Hz` | 2 Hz normal, 100 Hz with [FAST], 2 Hz Clarifier. |
| `1` | `5Hz` | 5 Hz normal, 100 Hz with [FAST], 5 Hz Clarifier. |
| `2` | `10Hz` | 10 Hz normal, 100 Hz with [FAST], 10 Hz Clarifier (default). |
| `3` | `50Hz` | 50 Hz normal, 500 Hz grid-snapped with [FAST], 10 Hz Clarifier cap. |
| `4` | `100Hz` | 100 Hz normal, 1 kHz grid-snapped with [FAST], 10 Hz Clarifier cap. |
| `5` | `10Hz/1kHz` | 10 Hz normal, 1 kHz grid-snapped with [FAST], 10 Hz Clarifier. |

### Stock Menu `14-03` — `AM DIAL STEP` (CAT `EX1403`)

Extends stock AM main VFO dial steps with 50Hz and 10Hz/1kHz (500 Hz / 1 kHz grid-snapped with [FAST]) while preserving stock CAT EX1403 indices 0 and 1.

- **Kind:** `enum` · **Default:** `10Hz`

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `10Hz` | 10 Hz normal, 100 Hz with [FAST] (default). |
| `2` | `50Hz` | 50 Hz normal, 500 Hz grid-snapped with [FAST] (2nd in menu scroll order). |
| `1` | `100Hz` | 100 Hz normal, 1 kHz grid-snapped with [FAST] (3rd in menu scroll order). |
| `3` | `10Hz/1kHz` | 10 Hz normal, 1 kHz grid-snapped with [FAST] (4th in menu scroll order). |

### Stock Menu `14-05` — `CW/RTTY/DATA DIAL STEP` (CAT `EX1405`)

Extends stock CW/RTTY/DATA main VFO dial steps with 50Hz, 100Hz, and 10Hz/1kHz (500 Hz / 1 kHz grid-snapped with [FAST]; Clarifier capped at <= 10 Hz).

- **Kind:** `enum` · **Default:** `5Hz`

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `2Hz` | 2 Hz normal, 100 Hz with [FAST], 2 Hz Clarifier. |
| `1` | `5Hz` | 5 Hz normal, 100 Hz with [FAST], 5 Hz Clarifier (default). |
| `2` | `10Hz` | 10 Hz normal, 100 Hz with [FAST], 10 Hz Clarifier. |
| `3` | `50Hz` | 50 Hz normal, 500 Hz grid-snapped with [FAST], 10 Hz Clarifier cap. |
| `4` | `100Hz` | 100 Hz normal, 1 kHz grid-snapped with [FAST], 10 Hz Clarifier cap. |
| `5` | `10Hz/1kHz` | 10 Hz normal, 1 kHz grid-snapped with [FAST], 10 Hz Clarifier. |

<!-- menu-settings:end -->

## Menu Options & Display Digits Per Click

The FT-891 main frequency display shows `XX.XXX.XX` (down to the `10 Hz` digit; `1 Hz` is tracked internally). Starting from **`7.200.00` MHz** (SSB/AM) or **`7.030.00` MHz** (CW/RTTY/DATA), here is exactly which screen digits move per click:

### Menu `14-02` (`SSB DIAL STEP` — LSB / USB)

| Menu option | CAT `EX1402` | Normal (`[FAST]` OFF) | `7.200.00` +1 click (normal) | `[FAST]` ON | `7.200.00` +1 click (`[FAST]`) | Clarifier (RIT/XIT) |
| --- | :---: | ---: | --- | ---: | --- | ---: |
| `2Hz` | `0` | `2 Hz` | `7.200.00` (`.01` every 5 clicks) | `100 Hz` *(stock)* | `7.200.10` (`100 Hz` digit) | `2 Hz` |
| `5Hz` | `1` | `5 Hz` | `7.200.00` (`.01` every 2 clicks) | `100 Hz` *(stock)* | `7.200.10` (`100 Hz` digit) | `5 Hz` |
| `10Hz` *(default)* | `2` | `10 Hz` | `7.200.01` (`10 Hz` digit) | `100 Hz` | `7.200.10` (`100 Hz` digit) | `10 Hz` |
| `50Hz` | `3` | `50 Hz` | `7.200.05` (`.05` steps) | **`500 Hz`** *(grid-snapped)* | `7.200.50` (`.50` steps) | `10 Hz` *(cap)* |
| `100Hz` | `4` | `100 Hz` | `7.200.10` (`100 Hz` digit) | **`1 kHz`** *(grid-snapped)* | `7.201.00` (`1 kHz` digit) | `10 Hz` *(cap)* |
| `10Hz/1kHz` | `5` | `10 Hz` | `7.200.01` (`10 Hz` digit) | **`1 kHz`** *(grid-snapped)* | `7.201.00` (`1 kHz` digit) | `10 Hz` |

### Menu `14-03` (`AM DIAL STEP` — AM)

Front-panel scroll runs in ascending order (`10Hz → 50Hz → 100Hz → 10Hz/1kHz`), while CAT `EX1403` keeps stock index compatibility (`0 = 10Hz`, `1 = 100Hz`) so existing scripts and backups continue to work unchanged.

| Menu option (UI order) | CAT `EX1403` | Normal (`[FAST]` OFF) | `7.200.00` +1 click (normal) | `[FAST]` ON | `7.200.00` +1 click (`[FAST]`) |
| --- | :---: | ---: | --- | ---: | --- |
| `10Hz` *(default)* | `0` | `10 Hz` | `7.200.01` (`10 Hz` digit) | `100 Hz` | `7.200.10` (`100 Hz` digit) |
| `50Hz` | `2` | `50 Hz` | `7.200.05` (`.05` steps) | **`500 Hz`** *(grid-snapped)* | `7.200.50` (`.50` steps) |
| `100Hz` | `1` | `100 Hz` | `7.200.10` (`100 Hz` digit) | **`1 kHz`** *(grid-snapped)* | `7.201.00` (`1 kHz` digit) |
| `10Hz/1kHz` | `3` | `10 Hz` | `7.200.01` (`10 Hz` digit) | **`1 kHz`** *(grid-snapped)* | `7.201.00` (`1 kHz` digit) |

### Menu `14-05` (`CW/RTTY/DATA DIAL STEP` — CW / RTTY / DATA)

| Menu option | CAT `EX1405` | Normal (`[FAST]` OFF) | `7.030.00` +1 click (normal) | `[FAST]` ON | `7.030.00` +1 click (`[FAST]`) | Clarifier (RIT/XIT) |
| --- | :---: | ---: | --- | ---: | --- | ---: |
| `2Hz` | `0` | `2 Hz` | `7.030.00` (`.01` every 5 clicks) | `100 Hz` *(stock)* | `7.030.10` (`100 Hz` digit) | `2 Hz` |
| `5Hz` *(default)* | `1` | `5 Hz` | `7.030.00` (`.01` every 2 clicks) | `100 Hz` *(stock)* | `7.030.10` (`100 Hz` digit) | `5 Hz` |
| `10Hz` | `2` | `10 Hz` | `7.030.01` (`10 Hz` digit) | `100 Hz` | `7.030.10` (`100 Hz` digit) | `10 Hz` |
| `50Hz` | `3` | `50 Hz` | `7.030.05` (`.05` steps) | **`500 Hz`** *(grid-snapped)* | `7.030.50` (`.50` steps) | `10 Hz` *(cap)* |
| `100Hz` | `4` | `100 Hz` | `7.030.10` (`100 Hz` digit) | **`1 kHz`** *(grid-snapped)* | `7.031.00` (`1 kHz` digit) | `10 Hz` *(cap)* |
| `10Hz/1kHz` | `5` | `10 Hz` | `7.030.01` (`10 Hz` digit) | **`1 kHz`** *(grid-snapped)* | `7.031.00` (`1 kHz` digit) | `10 Hz` |

Menu `14-04` (`FM DIAL STEP`) and Menu `14-01` (`QUICK DIAL STEP`) remain completely untouched.

## Grid Snapping, Clarifier & Controls

- **Off-grid snapping:** Tuning from an off-grid frequency such as `7.200.34` with a `1 kHz` step snaps UP to `7.201.00` and DOWN to `7.200.00` (the same stock rounding path used by FM `1 kHz` steps). With a `500 Hz` step, `7.200.34` snaps UP to `7.200.50` and DOWN to `7.200.00`.
- **Clarifier (RIT/XIT) cap:** Turning MULTI to adjust RIT/XIT is capped at **`≤ 10 Hz`** in both SSB and CW/RTTY/DATA, so fine receiver/transmitter clarifier control remains usable even when `14-02` or `14-05` is set to `50Hz`, `100Hz`, or `10Hz/1kHz`.
- **`[CLAR]` menu reset:** Pressing `[CLAR]` while editing `14-02`, `14-03`, or `14-05` restores the stock default (`10Hz` for `14-02`/`14-03`, `5Hz` for `14-05`) and updates the default indicator.
- **CAT commands:**
  - `EX14020;`–`EX14025;` (read `EX1402;`); digits `6`–`9` return `?;`.
  - `EX14030;`–`EX14033;` (read `EX1403;`); digits `4`–`9` return `?;`.
  - `EX14050;`–`EX14055;` (read `EX1405;`); digits `6`–`9` return `?;`.

## Storage, Factory Reset & Stock Rollback

All extended bits live inside the stock 200-byte FRAM menu block (`0xFF8D66..0xFF8E2D`, **0 B** extra scratch RAM, **0 B** extra external FRAM):

- **`14-02` and `14-03`:** Stored in `menu_dial_step_flags` (`0xFF8DAB`, FRAM `0x022B`) using stock bits `7..6` + unused bit `1` (`14-02`) and stock bit `3` + unused bit `0` (`14-03`).
- **`14-05`:** Stock bits `5..4` of `0xFF8DAB` stay strictly in `{0, 1, 2}` while the extended-mode flag uses unused bit `7` of adjacent `menu_am_fm_ch_step_flags` (`0xFF8DAC`, FRAM `0x022C`; stock `14-06` and `14-07` use only bits `5..0` and preserve/ignore bits `7..6`).
- **Atomic persistence, profiles & factory reset:** All three menus persist automatically via stock menu saves, reset cleanly on both `ALL` and `MENU` factory resets, and save/recall completely inside Operating Profiles (`profiles`).
- **Clean stock rollback:** Stock bits `7..6` (`14-02`) and `5..4` (`14-05`) never take the invalid stock value `3`, and stock ignores `0xFF8DAC` bit `7`. Rolling back to unmodified Yaesu firmware leaves every menu on a valid in-range stock setting (`10Hz/1kHz` rolls back directly to stock `10Hz`).

## Allocations

- **MAIN flash cave:** `0x4F800` (see `patch.toml` for exact byte size; strictly within `0x4F800..0x4FE00`)
- **MAIN scratch RAM:** `0 B`
- **External FRAM:** `0 B`
