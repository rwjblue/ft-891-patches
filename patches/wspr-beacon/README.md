# Standalone WSPR Beacon (`wspr-beacon`)

![RadioSim FT-891 LCD strip showing WSPR Beacon armed on 40m USB dial with EVEN :00 prompt, [SET] menu, on-radio 11-band editor, Maidenhead grid editor, UTC clock sync/nudge, live 40m RX countdown, active 5 W 4-FSK TX with time remaining, and auto-hopped 20m USB dial](../../docs/screenshots/wspr-beacon.png)

> **Experimental MAIN-only simulator prototype (`0.2.0`, Ref #367).** Verified in host C99 unit tests (including real WSJT-X `wsprd` decoding of AD9834-quantized audio), isolated H8SX CPU simulation, and dual-MCU `RadioSim` acceptance tests. **Not yet verified on physical FT-891 hardware** — complete the [bench verification card](bench-card.md) into a rated 50 Ω dummy load + SDR before on-air use.

Standalone WSPR-2 beacon mode for the FT-891 that runs **100% on the MAIN MCU (`01-10`)** with **0 bytes of DSP or PANEL flash**, so it works across **every FT-891 hardware revision** (including late-production `DSP 02-06` / `02-08+` radios) and shares its UTC clock, AD9834 DDS2 engine, VFO/BFO/Clarifier snapshot, and bus hooks cleanly with `sotamat` via [`beacon-bus`](../beacon-bus/README.md) (syncing UTC once keeps both beacons synchronized).

## How modulation works (AD9834 DDS2)

Instead of generating SSB audio inside the DSP, `wspr-beacon` drives the radio's existing 28-bit **AD9834 3rd-LO DDS (DDS2)** directly from MAIN during a calibrated `tx-bus` CW-USB carrier (`5 W` default / `10 W` max):

- **Why the LCD shows `CWU` while transmitting (intentional):** During RX wait, `wspr-beacon` sits on the standard WSPR `USB` dial (`7.038.600 USB`, `14.095.600 USB`, etc.) so live WSPR audio is audible. During a 110.6-second TX frame, it intentionally switches to a standalone **`CWU`** carrier at `TX_FREQ` (no microphone/USB audio path is used) and FSK-modulates DDS2 directly in hardware. Both RAM Menu `11-07` (`SSB BFO`) and RAM Menu `07-07` (`CW BFO`) are temporarily forced to `USB` (`0`) so `< 10 MHz` bands stay in `USB` on RX and `CWU` (never `CWL`) during TX, and both are restored verbatim on exit.
- **High-side 1st TX mixer polarity:** DDS2 is clocked from the radio's `34.5 MHz` TCXO (`0.1285225 Hz/LSB`), nominal `426,000 Hz` (`0x003293A2`) in TX across all bands (`160 m`–`6 m`). Because the FT-891's 1st TX mixer uses high-side injection (`f_RF = f_1stLO − (69.000 MHz + 24 kHz + f_DDS2)`), increasing DDS2 lowers RF (`Δf_RF = −Δf_DDS2`, matching stock RTTY-L where `FREQ1 = +170 Hz` on DDS2 shifts RF `−170 Hz` for SPACE). The four upright WSPR-2 tones (`+0 / +1.4648 / +2.9297 / +4.3945 Hz` RF) therefore subtract **`0 / 11 / 23 / 34` LSBs** from `DDS2_BASE` (`<= 0.051 Hz` error, `< 3.5%` of a tone bin).
- On each symbol change, MAIN writes the next tuning word into the **inactive** `FREQ0`/`FREQ1` register via `port_a_select_dds_bus` + `dds_program_2nd_3rd_lo` and atomically flips hardware `FSK`/`FSELECT` (`io_phdr` bit 3, `PH3`) for glitch-free, phase-continuous 4-FSK. Because the hardware `FSK` → `FSELECT` stage is inverting (`PH3 = 1 → FSELECT = 0 → FREQ0` active; `PH3 = 0 → FSELECT = 1 → FREQ1` active), `PH3 = 0` writes `FREQ0` and sets `PH3 = 1`, while `PH3 = 1` writes `FREQ1` and clears `PH3 = 0`; consecutive identical symbols keep `PH3` unchanged on the already-active tone. On frame completion or abort, both `FREQ0` and `FREQ1` are restored glitch-free to `DDS2_BASE` and `PH3` is returned to its pre-TX state.
- Symbol duration uses MAIN's `1.000 ms` `TPU0` tick with a 3-step Bresenham schedule (`682, 683, 683 ms` = exact `2048/3 ms = 8192/12000 s`, `110.592 s` total for 162 symbols).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-20` — `WSPR PWR` (CAT `EX1920`)

WSPR beacon transmit power ceiling and matching WSPR-2 reported dBm level.

- **Kind:** `enum` · **Default:** `5W 37dBm` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `5W 37dBm` | Calibrated 5 W ceiling, reported as 37 dBm in the WSPR-2 message (default). |
| `1` | `10W 40dBm` | Calibrated 10 W ceiling, reported as 40 dBm (honestly clamped to 5 W / 37 dBm if 16-03/16-06 < 10 W or duty is 100%). |

### Menu `19-21` — `WSPR DUTY` (CAT `EX1921`)

WSPR beacon transmit duty cycle (1 two-minute frame every N even-minute slots).

- **Kind:** `enum` · **Default:** `25%` (`1`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `20%` | Transmit 1 of every 5 even-minute windows (every 10 minutes). |
| `1` | `25%` | Transmit 1 of every 4 even-minute windows (every 8 minutes, default). |
| `2` | `33%` | Transmit 1 of every 3 even-minute windows (every 6 minutes). |
| `3` | `50%` | Transmit 1 of every 2 even-minute windows (every 4 minutes). |
| `4` | `100%` | Transmit every even-minute window (bench/testing only; capped at 5 W). |
| `5` | `10%` | Transmit 1 of every 10 even-minute windows (every 20 minutes; portable battery saver). |

### Menu `19-22` — `WSPR FREQ` (CAT `EX1922`)

Frequency offset inside the 200 Hz WSPR sub-band relative to the +1500 Hz center.

- **Kind:** `enum` · **Default:** `CENTER` (`4`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `-80Hz` | 80 Hz below WSPR sub-band center (+1420 Hz USB equivalent). |
| `1` | `-60Hz` | 60 Hz below WSPR sub-band center (+1440 Hz USB equivalent). |
| `2` | `-40Hz` | 40 Hz below WSPR sub-band center (+1460 Hz USB equivalent). |
| `3` | `-20Hz` | 20 Hz below WSPR sub-band center (+1480 Hz USB equivalent). |
| `4` | `CENTER` | Exact WSPR sub-band center (+1500 Hz USB equivalent, default). |
| `5` | `+20Hz` | 20 Hz above WSPR sub-band center (+1520 Hz USB equivalent). |
| `6` | `+40Hz` | 40 Hz above WSPR sub-band center (+1540 Hz USB equivalent). |
| `7` | `+60Hz` | 60 Hz above WSPR sub-band center (+1560 Hz USB equivalent). |
| `8` | `+80Hz` | 80 Hz above WSPR sub-band center (+1580 Hz USB equivalent). |
| `9` | `RANDOM` | Pick a fresh pseudo-random offset (-80..+80 Hz in 20 Hz steps) on each TX frame. |

### Menu `19-23` — `WSPR ID` (CAT `EX1923`)

Source of callsign and 4-character Maidenhead grid locator.

- **Kind:** `enum` · **Default:** `AUTO` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `AUTO` | Use FRAM callsign+grid (front-panel [SET] or CAT BMC) if set, else parse CW CH5 (default). |
| `1` | `FRAM ONLY` | Use only callsign and grid persisted in WSPR FRAM (front-panel [SET] or CAT BMC). |
| `2` | `CW CH5` | Read and parse CALL GRID directly from stock CW text memory slot CH5. |

### Menu `19-24` — `WSPR BANDS` (CAT `EX1924`)

Active WSPR band or automatic multi-band hopping preset.

- **Kind:** `enum` · **Default:** `CURRENT` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `CURRENT` | Single-band beacon on the active VFO band (default). |
| `1` | `40-10 EFHW` | Auto-hop across 40m, 20m, 15m, and 10m (resonant 4-band EFHW). |
| `2` | `40-10 ALL` | Auto-hop across 40m, 30m, 20m, 17m, 15m, 12m, and 10m. |
| `3` | `80-10 EFHW` | Auto-hop across 80m, 40m, 20m, 15m, and 10m (resonant 5-band EFHW). |
| `4` | `80-10 ALL` | Auto-hop across 80m, 40m, 30m, 20m, 17m, 15m, 12m, and 10m. |
| `5` | `DAY HF` | Auto-hop across daytime DX bands: 20m, 17m, 15m, 12m, and 10m. |
| `6` | `NIGHT HF` | Auto-hop across nighttime bands: 80m, 40m, 30m, and 20m. |
| `7` | `CUSTOM` | Auto-hop across custom 11-band checkboxes (front-panel [SET] or CAT BMB). |

### Menu `19-25` — `WSPR HOP` (CAT `EX1925`)

Band-hopping order and per-band HI-SWR / tune-failure fault policy.

- **Kind:** `enum` · **Default:** `SEQ STOP` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `SEQ STOP` | Hop bands in ascending order; any HI-SWR or tune failure aborts (default). |
| `1` | `RAND STOP` | Hop bands in pseudo-random order (no back-to-back repeat); any fault aborts. |
| `2` | `SEQ SKIP` | Hop bands in ascending order; skip any band that fails SWR/tune and continue. |
| `3` | `RAND SKIP` | Hop bands in pseudo-random order; skip any band that fails SWR/tune and continue. |

### Menu `19-26` — `WSPR TUNE` (CAT `EX1926`)

Optional quiet-gap (:52-:58) pre-TX antenna tuning policy before WSPR frames.

- **Kind:** `enum` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | No automatic pre-TX tuning (manual [TUNE] pre-flight check still works; default). |
| `1` | `FC-50` | Auto-run stock FC-50 tune once per band per session (subsequent hops recall FC-50 memory). |
| `2` | `ATU 5W` | Fire a brief 5 W Hi-SWR-tolerant ATU tune carrier at :52-:58 on every band change (early-stops at <=1.5:1). |
| `3` | `ATU 8W` | Fire a brief 8 W Hi-SWR-tolerant ATU tune carrier at :52-:58 on every band change (recommended for ATU-100/LDG). |
| `4` | `ATU 10W` | Fire a brief 10 W Hi-SWR-tolerant ATU tune carrier at :52-:58 on every band change (for higher-threshold ATUs). |

<!-- menu-settings:end -->

## Quick start (100% standalone from the front panel — or via CAT)

### 1. Launch & guided first-time setup (no laptop or CW memory required!)

1. Open **`MODS → WSPR`** (assignable to plain `A`/`B`/`C`, `F+A/B/C`, or `F+MULTI`) or send CAT **`BM1;`**.
2. **First time with no callsign set:** Launching from the front panel automatically opens the on-radio **Callsign (`CALL:`)** editor, then advances directly to the **Maidenhead Grid (`GRID:`)** editor (`A–R` / `0–9` constrained so invalid grids are impossible), saves both to WSPR FRAM (`0x6000`), and lands in the live armed cockpit!
   - **Optional shortcuts:** You can also set/update callsign & grid via CAT **`BMC N1RWJ FN41;`** (6-character grids like `FN41ab` are accepted and cleanly truncated to `FN41`) or stock CW memory **`CH5`** (with Menu `19-23 WSPR ID` on `AUTO` or `CW CH5`).

### 2. Armed RX cockpit, single-band vs. multi-band, and pre-flight `[TUN]`

- **Listen to live WSPR while waiting:** While armed on RX, `wspr-beacon` temporarily sets RAM VFO mode and Menu `11-07` / `07-07` to **`USB`** and sits on the **standard WSPR USB dial** (e.g., `7.038.600 USB` on 40 m, `14.095.600 USB` on 20 m) so you can hear live WSPR signals in the speaker, shifting internally to the RF carrier (`7.040.100` ± offset) in `CWU` only during TX and restoring your exact original frequency, mode (e.g. `LSB`/`CW`), Clarifier, and `11-07`/`07-07` BFO on exit — with zero FRAM pollution.
- **Left status column (`L0..L4`):** `[WSP]` · state (`SYN`/`RX`/`TUN`/`SET`/`[TX]`) · honest effective power (`5W`/`10W`, clamped by `16-03`/`16-06` and `100%` duty 5 W cap) · duty (`20%`/`25%`/`33%`/`50%`/`ALL`/`10%`) · band count (`1BD`, `4B`, or inverted `3/4` alert if any band was skipped for HI-SWR).
- **Active bottom softkeys while ARMED (RX wait):**
  - **`[A]` (`[:00]`):** Flat push-button **EVEN `:00` UTC sync** (inverted when unsynced — zero rotary `MULTI` bump risk!). Short-tapping `MULTI` also syncs `:00`, and turning `MULTI` while ARMED safely steps bands in multi-band mode (no-op in `1BD` — never aborts accidentally!).
  - **`[B]` (`TUN`):** One-shot **pre-flight antenna tune / SWR check** on the active WSPR band (triggers attached **FC-50** if in-circuit, else a brief Hi-SWR-tolerant ATU carrier with live `TUNING 40M 1.3` readout, automatic `<= 1.5:1` early-stop, and `40M SWR 1.3 OK / READY FOR WSPR` confirmation).
  - **`[C]` (`SET`):** Opens the timeout-free on-radio **Setup cockpit** without stopping WSPR (`PRV`/`NXT`/`SEL`/`ESC`):
    1. **`MODE`**: toggle `THIS BAND` (`1BD`) vs. presets (`40-10 EFHW`, `40-10 ALL`, `80-10 EFHW`, `80-10 ALL`, `DAY HF`, `NIGHT HF`, `CUSTOM`).
    2. **`BANDS`**: on-radio **11-band checkbox editor (`160m..6m`)** — turn `MULTI` to scroll bands (giant LCD previews each band's WSPR USB dial; bands outside the radio's TX limits show `OOB`), `[A]` `PRE` loads starter presets, `[B]` `TGL` toggles `ON`/`OFF`, `[C]` `[SAV]` persists to FRAM.
    3. **`CALL`** / 4. **`GRID`**: direct on-radio Callsign & Maidenhead Grid editors (change grid at a new POTA park in 5 seconds!).
    5. **`TIME`**: live `UTC HH:MM:SS` + `EVEN MIN (TX)` / `ODD MIN (WAIT)` check with **`-1S`** / **`+1S`** nudge, `MULTI` `+1m` even/odd flip, and **`[:00]`** snap.
    6. **`TUNE`** (`OFF`, `FC-50 AUTO`, `ATU 5W/8W/10W`), 7. **`POWER`**, 8. **`DUTY`**, 9. **`HOP`** (`SEQ`/`RAND`, `STOP`/`SKIP`).
  - **`[CLAR]` (`[OFF]`):** Consumed cleanly via `key-bus 1.2+` (zero Clarifier bleed-through!) to stop WSPR and restore VFO/mode.
- **Quiet-gap (`:52`–`:58`) pre-TX auto-tuning (`19-26 WSPR TUNE`):**
  - `FC-50`: auto-tunes once per band per session (remembered in `TUNED_MASK`), then lets stock FC-50 silently recall its memory on future hops.
  - `ATU 5W/8W/10W`: fires a brief Hi-SWR-tolerant carrier (`tx-bus 0.11` op `0x0304`) in the quiet `:52–:58` gap on every band change, early-stops via `swr-meter` once SWR stays `<= 1.5:1` for `500 ms`, and skips/aborts before `:01` if final SWR remains `> 2.5:1`.

### 3. Instant stop, safety guards, and sticky fault notices

- **During active TX (`[TX]` badge, `TX 1:47 004/162`):** Press **any key** (`[CLAR]`/`[OFF]`, `[MULTI]`, `[F]`, etc.), turn **`MULTI`** or the **main VFO dial**, key PTT/CW, or send **`BM0;`**.
- **Built-in safety interlocks:**
  - **Stock `05-10 TX TOT = 1 MIN` check:** Refuses arming with a sticky **`TX TOT = 1 MIN / SET 05-10 >=2M`** notice (persists until any key is pressed).
  - **ATAS-120A guard:** Refuses multi-band hopping when `16-15 = ATAS` (`ATAS: 1-BAND! / SET 19-24 CUR`), while allowing single-band operation.
  - **Dual SWR protection:** Instant abort/skip on stock `Hi-SWR` (`>= 5.0:1`, bit 4) **plus** a calibrated **`>= 3.0:1` sustained 500 ms** guard (`swr-meter` + bit 3) after 500 ms TX settle so the radio never runs 110.6 s continuously into a `3.5:1–4.9:1` mismatch.
  - **Honest dBm encoding:** Clamps effective power & encoded WSPR dBm honestly to `5 W / 37 dBm` if stock `16-03`/`16-06` is `< 10 W` or duty is `100%`.
  - **Per-band `HI-SWR` skip:** In `SEQ SKIP` / `RAND SKIP`, removes the tripping band (`40M HI-SWR! / SKIP TO NEXT`), updates L4 to an inverted **`3/4`** alert badge, and continues hopping on remaining bands (aborting with sticky `WSPR HI-SWR! / TX ABORTED` if none remain).

## Standard WSPR TX frequencies (11-bit `BMB` mask)

| Bit | Mask | Band | VFO range | Standard USB dial | WSPR RF center (`CENTER`) |
| :---: | :---: | --- | --- | ---: | ---: |
| `0` | `0x001` | `160m` | `1.800–2.000 MHz` | `1.836600 MHz` | `1.838100 MHz` |
| `1` | `0x002` | `80m` | `3.500–4.000 MHz` | `3.568600 MHz` | `3.570100 MHz` |
| `2` | `0x004` | `60m` | `5.250–5.410 MHz` | `5.364700 MHz` | `5.366200 MHz` *(WRC-15 / US 60m; works with `us-60m-vfo`, positive offsets folded ≤ `5.366200 MHz`, else `OOB`)* |
| `3` | `0x008` | `40m` | `7.000–7.300 MHz` | `7.038600 MHz` | `7.040100 MHz` |
| `4` | `0x010` | `30m` | `10.100–10.150 MHz` | `10.138700 MHz` | `10.140200 MHz` |
| `5` | `0x020` | `20m` | `14.000–14.350 MHz` | `14.095600 MHz` | `14.097100 MHz` |
| `6` | `0x040` | `17m` | `18.068–18.168 MHz` | `18.104600 MHz` | `18.106100 MHz` |
| `7` | `0x080` | `15m` | `21.000–21.450 MHz` | `21.094600 MHz` | `21.096100 MHz` |
| `8` | `0x100` | `12m` | `24.890–24.990 MHz` | `24.924600 MHz` | `24.926100 MHz` |
| `9` | `0x200` | `10m` | `28.000–29.700 MHz` | `28.124600 MHz` | `28.126100 MHz` |
| `10` | `0x400` | `6m` | `50.000–54.000 MHz` | `50.293000 MHz` | `50.294500 MHz` |

## Extended CAT commands (`DT` and `BM`)

| Command | Format | Behavior |
| --- | --- | --- |
| `DT1` read | `DT1;` | Returns `DT1HHMMSS;` (live MAIN `TPU0` UTC clock). |
| `DT1` set | `DT1HHMMSS;` | Sets UTC time (`00..23`, `00..59`, `00..59`), zeroes ms, marks clock synced. |
| `BM` status | `BM;` | Returns `BM<state><synced><rem3><sym3>;` (`state` `0..4`, `synced` `0..1`, seconds to next TX `000..999`, symbol `000..162`). |
| `BM1` / `BM0` | `BM1;` / `BM0;` | Arm beacon per Menu `19-24` (or `?;` if invalid/busy/OOB) / stop immediately. |
| `BMS` | `BMS;` | Snap UTC clock to `:00` of even minute (same as manual `[MULTI]` tap). |
| `BMC` read/set | `BMC;` / `BMC <CALL> <GRID>;` | Read (`BMC<call6><grid4>;`) or validate & persist callsign + 4-char Maidenhead grid to FRAM. |
| `BMB` read/set | `BMB;` / `BMB<HHH>;` | Read (`BMB<3-hex>;`, default `BMB2A8;`) or save custom 11-bit band mask (`001`..`7FF`) to FRAM and select Menu `19-24 = CUSTOM`. |

## Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN flash cave | `0x59050`–`0x5C147` (`12,536 B`) | High erased arena; 0 B PANEL/DSP flash. |
| MAIN hooks / ptrs | `0x0193E0` (`BM`), `0x01941C` (`DT`), `0x59000`/`0x59010`/`0x59020`/`0x59030` (`beacon-bus` slot 0), `0x49E84` (`TOOL:WSPR`), `0x5104C`–`0x51064` | Shares `main_task_loop`, `display-bus`, `key-bus` modal/turn, and UTC clock with `sotamat` via `beacon-bus` (`0.1.0`); also requires `function-pages` and `menu-bus`. |
| MAIN scratch RAM | `0xFF9868`–`0xFF98AB` (68 B) | Private FSM, band-hop masks, config cache, and UI cursor state (shared UTC clock, DDS2/VFO/BFO/Clarifier snapshot, 42 B tone buffer, and 10 B edit scratch live in `beacon-bus` RAM `0xFF9800`–`0xFF9867`). |
| External SPI FRAM | `0x6000`–`0x6019` (26 B) | Versioned (`v3`), 16-bit checksummed WSPR config + callsign/grid + custom 11-bit band mask + tune policy. |

See [the bench verification card](bench-card.md) before testing on physical hardware.

## Demo walkthrough video

To render the 1080p RadioSim walkthrough video locally (requires H8SX binutils, `magick`, `ffmpeg`, and a local stock firmware archive):

```sh
FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip \
  mise -E h8 exec -- node patches/wspr-beacon/demo-video.ts \
  --out /tmp/ft891-wspr-beacon-demo.mp4
```
