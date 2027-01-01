# SSB Voice-Memory CQ Repeat (`voice-memory-repeat`)

![RadioSim FT-891 LCD strip showing PB OFF refusal hint, RPT TX during DVS transmit, and RPT 5s listen countdown in the top-right status banner](../../docs/screenshots/voice-memory-repeat.png)

> **Simulator tested (`1.5.0`; `1.0.0` radio tested).** Core DVS voice memory playback and repeat were confirmed on physical FT-891 radios on 2026-12-23 (Dist 15 `072NWC6KEF`; see [bench-2026-12-23.md](../../docs/bench-2026-12-23.md)) and 2026-12-26 (Dist 20 `09KJQ1GK3M`). `1.1.0` moved the repeat/countdown display from Badge Bus into the top-right `PLAY` status banner and dropped the channel number ([issue #349](https://github.com/rwjblue/ft-891-patches/issues/349)). `1.2.0` adds standalone Menu **`19-18 VMR DELAY`** (`EX1918`: `1s`–`5m`) and Menu **`19-19 VMR REPEATS`** (`EX1919`: `INF` default, or `1`–`10`), decouples voice repeat from stock CW `04-04 BEACON INTERVAL`, and displays a live per-second countdown (`RPT 1s`–`RPT59s` and `R 1:00`–`R 5:00`) in the top-right `PLAY` banner. `1.3.0` changes the default **`19-18 VMR DELAY`** from `10s` to `5s`. `1.4.0` expands **`19-18 VMR DELAY`** to 19 presets (`1s`–`10s` in 1 s steps including `6s`, `7s`, and `9s`, plus `15s`–`5m`) with backward-compatible v1 → v2 FRAM migration and adds a brief ~1.5 s **`PB OFF`** top-right banner hint when long-holding `CH1`–`CH5` with F-LIST `PB` OFF ([issue #372](https://github.com/rwjblue/ft-891-patches/issues/372)). `1.5.0` adds press-and-hold repeat on **FH-2 remote keypad buttons `1`–`5`** without needing `CH1`–`CH5` assigned to `[A]`/`[B]`/`[C]`, with full 32-key hold masking, cross-surface cancel between FH-2 and `[A]`/`[B]`/`[C]`, and stock pass-through for `MEM` recording, direct frequency entry, and CW memory keyer ([issue #388](https://github.com/rwjblue/ft-891-patches/issues/388)); verified in host C, H8SX CPU sim, and dual-MCU RadioSim with real `AN5` (`REM` jack) ADC ladder simulation (physical FH-2 bench test pending). Always verify TX into a rated 50 Ω dummy load or matched antenna. See the [bench card](bench-card.md) and [tracking issue #103](https://github.com/rwjblue/ft-891-patches/issues/103).

Operator-attended SSB (USB/LSB, simplex) CQ repeat using stock DVS voice memories (`CH1`–`CH5`), stock TX/RX sequencing, and dedicated Menu `19-18 VMR DELAY` / `19-19 VMR REPEATS` settings.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-18` — `VMR DELAY` (CAT `EX1918`)

RX listening-gap delay between SSB voice-memory CQ repeats.

- **Kind:** `enum` · **Default:** `5s` (`4`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `1s` | Wait 1 second on RX between voice-memory repeats. |
| `1` | `2s` | Wait 2 seconds on RX between voice-memory repeats. |
| `2` | `3s` | Wait 3 seconds on RX between voice-memory repeats. |
| `3` | `4s` | Wait 4 seconds on RX between voice-memory repeats. |
| `4` | `5s` | Wait 5 seconds on RX between voice-memory repeats (default). |
| `5` | `6s` | Wait 6 seconds on RX between voice-memory repeats. |
| `6` | `7s` | Wait 7 seconds on RX between voice-memory repeats. |
| `7` | `8s` | Wait 8 seconds on RX between voice-memory repeats. |
| `8` | `9s` | Wait 9 seconds on RX between voice-memory repeats. |
| `9` | `10s` | Wait 10 seconds on RX between voice-memory repeats. |
| `10` | `15s` | Wait 15 seconds on RX between voice-memory repeats. |
| `11` | `20s` | Wait 20 seconds on RX between voice-memory repeats. |
| `12` | `30s` | Wait 30 seconds on RX between voice-memory repeats. |
| `13` | `45s` | Wait 45 seconds on RX between voice-memory repeats. |
| `14` | `60s` | Wait 60 seconds on RX between voice-memory repeats. |
| `15` | `90s` | Wait 90 seconds on RX between voice-memory repeats. |
| `16` | `2m` | Wait 2 minutes (120 s) on RX between voice-memory repeats. |
| `17` | `3m` | Wait 3 minutes (180 s) on RX between voice-memory repeats. |
| `18` | `5m` | Wait 5 minutes (300 s) on RX between voice-memory repeats. |

### Menu `19-19` — `VMR REPEATS` (CAT `EX1919`)

Number of SSB voice-memory CQ repeats after the initial play (INF repeats indefinitely until cancelled).

- **Kind:** `enum` · **Default:** `INF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `INF` | Repeat indefinitely until cancelled (default). |
| `1` | `1` | Repeat 1 time after initial play (2 plays total). |
| `2` | `2` | Repeat 2 times after initial play (3 plays total). |
| `3` | `3` | Repeat 3 times after initial play (4 plays total). |
| `4` | `4` | Repeat 4 times after initial play (5 plays total). |
| `5` | `5` | Repeat 5 times after initial play (6 plays total). |
| `6` | `6` | Repeat 6 times after initial play (7 plays total). |
| `7` | `7` | Repeat 7 times after initial play (8 plays total). |
| `8` | `8` | Repeat 8 times after initial play (9 plays total). |
| `9` | `9` | Repeat 9 times after initial play (10 plays total). |
| `10` | `10` | Repeat 10 times after initial play (11 plays total). |

<!-- menu-settings:end -->

Stock CW Menu `04-04 BEACON INTERVAL` is completely unaffected and no longer needs to be configured for SSB voice repeat.

## How it works

- **Front-panel soft keys (`[A]`/`[B]`/`[C]`) and FH-2 remote keypad (`1`–`5`):**
  - Assign `CH1`–`CH5` to any front-panel soft key (`[A]`, `[B]`, or `[C]` — works with stock soft keys, `softkey-pages` Page 1 and Page 2, and `modekeys`) via the normal stock F-LIST assignment (`MESSAGE` page via Menu `05-11`), **or** use **FH-2 remote keypad buttons `1`–`5`** directly on the clean SSB operating screen without assigning `CH1`–`CH5` to `[A]`/`[B]`/`[C]`.
  - **Stock pass-throughs preserved:** F-LIST itself (`A`/`B`/`C` programming and `MULTI` press), FH-2 **`MEM` + `1`–`5`** voice recording, **direct frequency entry** (`ENT` + digits `1`–`5`), CW/CW-R/AM/FM/RTTY/DATA modes (including the stock CW memory keyer on FH-2 `1`–`5`), and all other FH-2 keys (`MEM`, `DEC`, `UP`, `DN`, `<`, `>`, `ENT`) stay 100% stock.
  - **Short press `[A]`/`[B]`/`[C]` or FH-2 `1`–`5`** on the operating screen plays the selected voice memory **once** via stock `memory_keyer_or_dvs_play_action` (local speaker review if F-LIST **`PB`** is OFF; single on-air TX if **`PB`** is ON). Pressing again while a stock one-shot is playing stops it immediately.
  - **Long hold `[A]`/`[B]`/`[C]` or FH-2 `1`–`5` (~1 s)** on idle USB/LSB simplex RX with F-LIST **`PB`** ON plays a confirmation beep, immediately keys the first transmission, and repeats according to Menu `19-18 VMR DELAY` (default `5s`) and Menu `19-19 VMR REPEATS` (default `INF`), displaying **`RPT TX`** during repeat transmission/teardown and a live per-second countdown (**`RPT 1s`**–**`RPT59s`** and **`R 1:00`**–**`R 5:00`**) during the RX listening gap in the stock top-right `PLAY` status box (via Display Bus slot 5). Stock `voltmeter` (`1.1+`) hides automatically while the top-right box is active and restores once repeat ends, and the banner yields cleanly to stock `TOT`/`APO`/`REC`/alignment overlays. If `PB` is OFF on idle SSB simplex RX, long-hold refuses cleanly with an error tone, zero RF, and a brief ~1.5 s **`PB OFF`** hint in the top-right banner (staying visible while the key is still held, clearing immediately on any key, `MULTI` turn, mode/TX/`PB` change, or timer expiry, and yielding to stock overlays).
  - **Shift favorites (`[F]` + `[A]`/`[B]`/`[C]` via `menu-favorites`):** binding `CH1`–`CH5` to a Shift favorite stays one-shot only (no repeat mode).
- **Full listening gap after RX recovery:** Each interval countdown starts only after DSP reports normal playback completion (`0xC7 <ch|0x20>`) **and** MAIN's TX/RX sequencer returns to idle RX with the RF gate off.
- **Immediate & cross-surface cancellation & safety:**
  - Repeats indefinitely when `19-19 VMR REPEATS` is `INF` (default), or automatically disarms cleanly after final RX recovery when set to `1`–`10`, with a 25 s per-play DSP watchdog so TX can never hang. Repeat arm state is volatile RAM only — never armed on boot or restart.
  - Cancels immediately on any key press (front panel or FH-2), `MULTI` rotation, Mic/DATA PTT, TX-REQ, CW key/paddle, CAT TX, MOX, VFO dial movement, frequency/mode/split/`PB` change, menu/list/popup/direct-frequency entry, ATAS/FC-50/TX-Bus/scan activation, SWR/PLL/TOT fault, empty slot (`0xC7 <ch|0x40>`), or DSP/PANEL link drop.
  - **Clean stop without re-triggering:** tapping `MULTI`, the arming key, or another surface mapped to the same active channel (for example, arming `CH1` on FH-2 `1` and tapping front-panel `[A]` bound to `CH1`, or vice versa) stops repeat with a key click without triggering a fresh one-shot playback.
  - On cancellation, stops DVS only if currently owned by this feature; never clears manual Mic/DATA PTT, MOX, or CAT TX.

## Stacking & resources

- **Target:** MAIN `01-10` only (no PANEL or DSP changes).
- **Requires:** `key-bus`, `lifecycle-bus`, `display-bus` (`0.5+`, no `badge-bus` needed), `menu-bus`.
- **Allocations:** MAIN flash caves `0x57600` (`entry.s`) and `0x58000` (`menu.s`), volatile RAM `0xFF9070`–`0xFF9086` (22 B) + config cache `0xFF9598`–`0xFF959C` (4 B), FRAM `0x5ECC`–`0x5ED0` (4 B versioned v2 record for `19-18` + `19-19`, migrating legacy v1 records on cold boot), Lifecycle Bus slot 1 (`0x48204`), Display Bus slot 5 (`0x44314`), Menu Bus slots 17–18 (`0x51044`, `0x51048`), Key Bus `modal_key[6]` (`0x402B8`) and `turn[3]` (`0x402CC`), and a 4-byte `jsr` wrapper at `0x0203FE` around `dsp_rx_dvs_reply_handler`.
