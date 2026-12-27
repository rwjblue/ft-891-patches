# Eco Backlight Dimming (`eco-dim`) · MAIN 01-10 + PANEL 01-01

![RadioSim FT-891 LCD strip showing active full backlight, Stage 1 dim after 15 s, and Stage 2 backlight off after 30 s](../../docs/screenshots/eco-dim.png)

> **Radio tested (`1.0.0`).** Verified on a physical FT-891 on 2026-12-26 (Dist 20 `09KJQ1GK3M`, `19-04 = 15 SEC`, IPO ON): `0.96 A` active → `0.90 A` Stage 1 → `0.87 A` Stage 2 (−90 mA total), readable in full sun and shade. See [bench-2026-12-26.md](../../docs/bench-2026-12-26.md).

[Issue #226](https://github.com/rwjblue/ft-891-patches/issues/226) ·
[Parent #223](https://github.com/rwjblue/ft-891-patches/issues/223) ·
[Bench card](bench-card.md)

Adds two-stage inactivity auto-dim and true `0%` backlight off, a smart wake matrix with Stage 2 first-key swallow, and manual `00` support for Menus `02-02`–`02-04` and CAT `DA`/`EX` — saving ~35–50 mA versus max brightness (~5–15 mA versus stock level `1`) while keeping the reflective LCD glass active (`0xaf`) for bright-sun POTA readability and instant wake.

> **Simulator-tested (`cpu`).** Verified in host C, H8SX CPU simulation, and full dual-MCU `RadioSim` (including mixed-flash MAIN/PANEL combinations and `--assert-contracts`). Not yet hardware-qualified on a physical FT-891; see [bench-card.md](bench-card.md).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-04` — `ECO DIM` (CAT `EX1904`)

Two-stage inactivity backlight auto-dim and true 0% off timeout.

- **Kind:** `enum` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Disable automatic inactivity dimming (default). |
| `1` | `15 SEC` | Dim after 15 s, turn backlight off after 30 s. |
| `2` | `30 SEC` | Dim after 30 s, turn backlight off after 60 s. |
| `3` | `60 SEC` | Dim after 60 s, turn backlight off after 2 min. |
| `4` | `3 MIN` | Dim after 3 min, turn backlight off after 6 min. |

### Stock Menu `02-02` — `KEY BACKLIGHT` (CAT `EX0202 / DA`)

Extends lower bound from 01 to 00 in Menu and CAT EX0202/DA for manual true 0% key backlight off.

- **Kind:** `int` · **Range:** `00..15`

| Value | Label | Description |
| :---: | --- | --- |
| `00` | `00` | True 0% PWM off with eco-dim PANEL (safely renders level 1 on stock PANEL). |
| `01..15` | `01-15` | Stock key backlight dimmer levels 1-15. |

### Stock Menu `02-03` — `LCD BACKLIGHT` (CAT `EX0203 / DA`)

Extends lower bound from 01 to 00 in Menu and CAT EX0203/DA for manual true 0% LCD backlight off (zero key-swallow when awake).

- **Kind:** `int` · **Range:** `00..15`

| Value | Label | Description |
| :---: | --- | --- |
| `00` | `00` | True 0% PWM off with eco-dim PANEL (safely renders level 1 on stock PANEL). |
| `01..15` | `01-15` | Stock LCD backlight dimmer levels 1-15. |

### Stock Menu `02-04` — `TX/BUSY LED` (CAT `EX0204 / DA`)

Extends lower bound from 01 to 00 in Menu and CAT EX0204/DA for manual true 0% TX/BUSY LED off (02-01 LCD Contrast stays 01..15).

- **Kind:** `int` · **Range:** `00..15`

| Value | Label | Description |
| :---: | --- | --- |
| `00` | `00` | True 0% PWM off with eco-dim PANEL (safely renders level 1 on stock PANEL). |
| `01..15` | `01-15` | Stock TX/BUSY LED dimmer levels 1-15. |

<!-- menu-settings:end -->

## How it works on the radio

- **Configure timeout via Menu `19-04 ECO DIM` (CAT `EX1904`):** Selects from 5 presets (`OFF`, `15 SEC`, `30 SEC`, `60 SEC`, `3 MIN`). Fresh boot defaults to `OFF`; saving wakes the display and writes 4 bytes to FRAM `0x5B66..0x5B69` (outside `profiles` snapshots).
- **Two-stage inactivity curve:**
  - After **`T`** idle → **Stage 1 (Dim):** LCD (`02-03`) and Key (`02-02`) step to `min(user_level, 1)`. Zero key-swallow; still readable.
  - After **`2×T`** idle → **Stage 2 (Off):** LCD and Key step to **true `0%` off** (with PANEL companion; safely stays at level `1` on stock PANEL). TX/BUSY LED (`02-04`) stays at your full configured level during TX and gently dims to `min(user_level, 1)` during RX idle.
  - Your saved stock Menu `02-01`–`02-04` settings (`0xFF8D8B`/`0xFF8D8C`) are never mutated; rebooting always starts awake at your configured levels, and `02-01` LCD Contrast is never modified or allowed to reach `00`.
- **Smart wake matrix:**
  - **Wakes & resets idle:** Front-panel buttons, VFO dial, MULTI knob, RF/SQL ring, `[PWR/LOCK]`, mic keys, non-DATA physical Mic PTT, explicit CAT `DA` writes, and `HI-SWR` / `TOT` / `APO` (1-min) safety alarms.
  - **Ignored (never wakes):** AF GAIN pot, S-meter movement / squelch `BUSY`, CAT read/poll (`FA;`, `IF;`, `SM0;`, `RM;`, `AI`), DATA/CAT PTT (TX red LED still shines at full configured level), and CW paddle/straight key when dark (resets idle timer only when already awake).
- **First-press safety when dark:**
  - **Stage 1 Dim:** All keys wake and execute normally.
  - **Stage 2 Dark:** First press of a front-panel action key (`A`/`B`/`C`, `F`, `BAND`, etc.) wakes the screen and swallows press + release so bound shortcuts like `QTUNE` or `BAND` cannot blindly misfire. PTT, CW key, VOX, `[PWR/LOCK]`, mic keys, VFO, MULTI, and RF/SQL always pass through immediately.
  - **Manual `02-03 = 00`:** When awake with user-set `00` (bright-sun POTA), button presses are never swallowed.

## Safe mixed-flash wire protocol

Stock PANEL's PWM updaters (`0x83D6`, `0x844E`, `0x84C2`) index `table[(byte)(nibble - 1)]`, so sending nibble `0` to stock PANEL would underflow ROM. `eco-dim` never sends nibble `0`:

- Whenever an effective channel is `0`, MAIN writes nibble `1` into base payload bytes `4..5` and sets the matching true-off bit in unused base-payload byte `170` (MAIN `0xFF253E` → PANEL `0xFF2A05`, disjoint from `dual-tx-meter` `168..169` and `voltmeter` `180..181`):
  - Bit `0`: LCD Backlight (`pwm_ch3`) true-off
  - Bit `1`: Key Backlight (`TMR1`) true-off
  - Bit `2`: TX/BUSY LED (`TMR0`) true-off
- **Patched MAIN + Stock PANEL:** Stock PANEL ignores byte `170` and safely renders level `1` (minimum dim, zero underflow).
- **Stock MAIN + Patched PANEL:** Stock MAIN sends `0x00` in byte `170` → 100% stock behavior.
- **Patched MAIN + Patched PANEL:** PANEL stops the corresponding PWM timer cleanly to `0%` while keeping `io_dadr0 = 0xFF` and zeroing the channel's stock cache byte (`0xFF2D22`–`0xFF2D24`) so waking restores PWM automatically.

## Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN flash cave | `0x50A00`–`0x50E43` (1092 B) | High erased arena; clear of `idle-sleep` (`0x50800`) and `menu-bus` (`0x51000`). |
| PANEL flash cave | `0x10B00`–`0x10B97` (152 B) | Clear of `idle-sleep` (`0x10A00`), `voltmeter`, and `dual-tx-meter`. |
| MAIN scratch RAM | `0xFF9058`–`0xFF905C` (5 B) + `0xFF908A`–`0xFF908D` (4 B) | 9 B total in free gaps inside `experimental_main_ram`. |
| PANEL RAM | `0 B` | — |
| External SPI FRAM | `0x5B66`–`0x5B69` (4 B) | `'E'`, preset (`0..4`), flags (`0`), `~preset`; outside `profiles`. |
| Bus slots | `lifecycle-bus` Slot 3 (`0x4820C`), `key-bus` `modal_key[7]` (`0x402BC`), `menu-bus` Slot 3 (`0x5100C` / `19-04`) | All conflict-free on `main`. |
| MAIN hooks / edits | `0x022F00`, `0x00CF10`, `0x01A3C0`, `0x010D44`, `0x015EE4` + 5 lower-bound clamp edits (`02-02`–`02-04`) | `02-01` LCD Contrast remains strictly `1..15`. |
| PANEL hooks | `0x005AB0`, `0x005AB4`, `0x005AB8` (inside `lcd_flush`) | Disjoint from `voltmeter` (`0x005A72`) and `dual-tx-meter` (`0x0024C6`). |

## Build & verify

```sh
mise run check
mise -E h8 run verify-all eco-dim
FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip \
  mise -E h8 run test-acceptance --assert-contracts eco-dim function-pages softkey-pages menu-favorites key-bus
```
