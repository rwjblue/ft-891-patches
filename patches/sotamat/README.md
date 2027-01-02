# SOTAmāt FT8 Self-Spotter (`sotamat`)

![RadioSim FT-891 LCD strip showing SOTAmāt FT8 cockpit, first-time Callsign and 4-char Suffix editors, [SET] menu, UTC clock sync, active 5 W 8-FSK FT8 burst, and automatic QSO VFO restoration](../../docs/screenshots/sotamat.png)

> **Experimental MAIN-only simulator prototype (`0.2.0`).** Verified in host C99 unit tests (including bit-exact WSJT-X `ft8code` 79-tone vectors and real WSJT-X `jt9 -8` decoding of AD9834-quantized audio), isolated H8SX CPU simulation, and dual-MCU `RadioSim` acceptance tests. **Not yet verified on physical FT-891 hardware** — complete the [bench verification card](bench-card.md) into a rated 50 Ω dummy load + SDR before on-air use.

Standalone off-grid **SOTAmāt** ([sotamat.com](https://sotamat.com)) **FT8 self-spotter** for **SOTA** and **POTA** activations that runs **100% on the MAIN MCU (`01-10`)** with **0 bytes of DSP or PANEL flash**, so it works across **every FT-891 hardware revision** (including late-production `DSP 02-06` / `02-08+` radios) and shares its UTC clock, AD9834 DDS2 engine, VFO/BFO/Clarifier snapshot, and bus hooks cleanly with `wspr-beacon` via [`beacon-bus`](../beacon-bus/README.md) (syncing UTC once keeps both beacons synchronized).

## How modulation works (AD9834 DDS2)

Instead of holding a phone speaker up to the microphone or carrying a Digirig, `sotamat` drives the radio's existing 28-bit **AD9834 3rd-LO DDS (DDS2)** directly from MAIN during a calibrated `tx-bus` CW-U carrier (`5 W` default / `10 W` max):

- **Why the LCD shows `CWU` while transmitting (intentional):** During RX standby, `sotamat` parks on the standard FT8 `USB` dial (`14.074 MHz`, `7.074 MHz`, etc.) so you can hear band activity. When a burst fires, it intentionally switches to a standalone **`CWU`** carrier at `USB dial + audio offset` (no microphone/USB audio path is used) and FSK-modulates DDS2 directly in hardware. Both RAM Menu `11-07` (`SSB BFO`) and RAM Menu `07-07` (`CW BFO`) are temporarily forced to `USB` (`0`) so `< 10 MHz` bands (40 m/80 m) stay in `USB` on RX and `CWU` (never `CWL`) during TX, and both are restored verbatim when spotting completes or aborts.
- **High-side 1st TX mixer polarity:** DDS2 is clocked from the radio's `34.5 MHz` TCXO (`0.1285225 Hz/LSB`), nominal `426,000 Hz` (`0x003293A2`). Because the FT-891's 1st TX mixer uses high-side injection (`f_RF = f_1stLO − (69.000 MHz + 24 kHz + f_DDS2)`), increasing DDS2 shifts RF downward and decreasing DDS2 shifts RF upward (`Δf_RF = −Δf_DDS2`). The eight upright FT8 tones (`+0` to `+43.75 Hz`, `6.25 Hz` spacing) therefore subtract **`0 / 49 / 97 / 146 / 195 / 243 / 292 / 340` LSBs** from `DDS2_BASE` (`<= 0.062 Hz` error, `< 1.0%` of a tone bin).
- On each symbol boundary, MAIN writes the next tuning word into the **inactive** `FREQ0`/`FREQ1` register via `port_a_select_dds_bus` + `dds_program_2nd_3rd_lo` and atomically flips hardware `FSK`/`FSELECT` (`io_phdr` bit 3, `PH3`) for glitch-free, phase-continuous 8-FSK. Because the hardware `FSK` → `FSELECT` stage is inverting (`PH3 = 1 → FSELECT = 0 → FREQ0` active; `PH3 = 0 → FSELECT = 1 → FREQ1` active), `PH3 = 0` writes `FREQ0` and sets `PH3 = 1`, while `PH3 = 1` writes `FREQ1` and clears `PH3 = 0`. On burst completion or abort, both `FREQ0` and `FREQ1` are restored glitch-free to `DDS2_BASE` and `PH3` is returned to its pre-TX state.
- Symbol duration is **`160.000 ms` exact** on MAIN's `1.000 ms` `TPU0` tick (`79 × 160 ms = 12.640 s` inside each 15-second UTC slot `:00 / :15 / :30 / :45`).
- Encodes standard 13-character **FT8 Type 0.0 Free Text** (`STM <CALL>/<SUF>`, `SM <CALL>/<SUF>`, or `S <CALL>/<SUF>` dynamically padded by callsign length, plus custom 13-char Free Text via CAT `SFX`): base-42 71-bit packing, `CRC-14` (`0x2757`), `LDPC(174,91)` generator matrix, Gray mapping, and three 7-symbol Costas sync arrays (`3, 1, 4, 0, 6, 5, 2`).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-27` — `SMAT PWR` (CAT `EX1927`)

SOTAmāt FT8 self-spot transmit power ceiling.

- **Kind:** `enum` · **Default:** `5W` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `5W` | Calibrated 5 W transmit ceiling (default). |
| `1` | `10W` | Calibrated 10 W ceiling (clamped to 5 W if stock 16-03/16-06 < 10 W). |

### Menu `19-28` — `SMAT RPTS` (CAT `EX1928`)

Number of 12.64 s FT8 bursts sent per SOTAmāt self-spot before auto-restoring your QSO VFO.

- **Kind:** `enum` · **Default:** `3 BURSTS` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `3 BURSTS` | Send 3 consecutive 15 s FT8 bursts (~45 s total, default). |
| `1` | `2 BURSTS` | Send 2 consecutive 15 s FT8 bursts (~30 s total). |
| `2` | `4 BURSTS` | Send 4 consecutive 15 s FT8 bursts (~60 s total). |
| `3` | `1 BURST` | Send 1 single 15 s FT8 burst (quick/bench testing). |

### Menu `19-29` — `SMAT FREQ` (CAT `EX1929`)

Audio frequency offset inside the FT8 passband above the standard USB dial.

- **Kind:** `enum` · **Default:** `RANDOM` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `RANDOM` | Pick a fresh pseudo-random offset (1000-2200 Hz in 100 Hz steps) per burst (default). |
| `1` | `1000Hz` | Fixed +1000 Hz offset above FT8 USB dial. |
| `2` | `1500Hz` | Fixed +1500 Hz offset above FT8 USB dial. |
| `3` | `2000Hz` | Fixed +2000 Hz offset above FT8 USB dial. |
| `4` | `2500Hz` | Fixed +2500 Hz offset above FT8 USB dial. |

### Menu `19-30` — `SMAT TUNE` (CAT `EX1930`)

Optional pre-spot antenna tuning policy before the first FT8 burst on a band.

- **Kind:** `enum` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | No automatic pre-spot tuning (default). |
| `1` | `FC-50` | Auto-run stock FC-50 tune once before spotting on a new band. |
| `2` | `ATU 5W` | Brief 5 W Hi-SWR-tolerant inline ATU tune carrier before burst 1 (early-stops <=1.5:1). |
| `3` | `ATU 8W` | Brief 8 W Hi-SWR-tolerant inline ATU tune carrier before burst 1. |
| `4` | `ATU 10W` | Brief 10 W Hi-SWR-tolerant inline ATU tune carrier before burst 1. |

<!-- menu-settings:end -->

## Quick start (100% standalone on a summit or in a park)

1. **Pre-trip (on-grid):** Configure your SOTA regions or POTA parks on [sotamat.com](https://sotamat.com) and sync to the offline SOTAmāt mobile app.
2. **In the field (off-grid):** Sit on your desired SSB/CW activation frequency (e.g. `14.285.000 USB` or `7.032.000 CW`) and open **`MODS → SMAT`** (assignable to plain `A`/`B`/`C`, `F+A/B/C`, or `F+MULTI`).
   - **First launch:** Automatically opens the on-radio **Callsign (`CALL:`)** editor, saves to FRAM (`0x6020`), and advances directly into the **4-character Suffix (`CODE:`)** editor.
   - **Normal launch:** Opens on the live FT8 USB dial for your current band (e.g. `14.074.000 USB`) so you can hear band propagation. Turn `MULTI` anytime on RX to switch FT8 spot band (`80m`–`6m`; `60m` `5.357 MHz` shows `OOB` on stock US TX limits and unlocks with `us-60m-vfo`).
3. **Enter your 4-character SOTAmāt code:** Tap **`[B] MSG`**, dial the 4-char suffix from the SOTAmāt app (or tap **`[A] FAV`** to cycle up to 4 saved favorite codes in FRAM), and tap **`[C] SAV`**.
4. **Sync & spot in one tap:** Glance at your watch or phone — when any 15-second UTC boundary (`:00`, `:15`, `:30`, or `:45`) arrives, tap **`[A] :15`** (or **`[A] GO!`** once already synced).
   - The radio fires **3× 12.64 s FT8 bursts** (configurable `1..4` bursts via Menu `19-28` or `[SET]`), with live `TX 1/3  42/79` progress, calibrated `>= 3.0:1` sustained 500 ms SWR protection, and instant abort on any key or dial turn.
   - When the final burst completes, `sotamat` displays **`SPOT SENT! / SM N1RWJ/1FDG`** and **automatically restores your exact QSO frequency, mode, `11-07` SSB BFO, `07-07` CW BFO, and Clarifier** (`14.285.000 USB` / `7.032.000 CW`) with zero FRAM pollution!

## Standard FT8 band table (`80m`–`6m`)

| Index | Band | VFO range | FT8 USB dial | Notes |
| :---: | :---: | --- | ---: | --- |
| `0` | `80m` | `3.500–4.000 MHz` | `3.573000 MHz` | Standard 80m FT8 |
| `1` | `60m` | `5.250–5.410 MHz` | `5.357000 MHz` | WRC-15 / US 60m (`CW-U` TX at `5.358–5.3595 MHz` composes with `us-60m-vfo`, else `OOB`) |
| `2` | `40m` | `7.000–7.300 MHz` | `7.074000 MHz` | Standard 40m FT8 |
| `3` | `30m` | `10.100–10.150 MHz` | `10.136000 MHz` | Standard 30m FT8 |
| `4` | `20m` | `14.000–14.350 MHz` | `14.074000 MHz` | Primary SOTAmāt band (default fallback) |
| `5` | `17m` | `18.068–18.168 MHz` | `18.100000 MHz` | Standard 17m FT8 |
| `6` | `15m` | `21.000–21.450 MHz` | `21.074000 MHz` | Standard 15m FT8 |
| `7` | `12m` | `24.890–24.990 MHz` | `24.915000 MHz` | Standard 12m FT8 |
| `8` | `10m` | `28.000–29.700 MHz` | `28.074000 MHz` | Standard 10m FT8 |
| `9` | `6m` | `50.000–54.000 MHz` | `50.313000 MHz` | Standard 6m FT8 |

## Extended CAT command (`SF`)

| Command | Format | Behavior |
| --- | --- | --- |
| `SF` status | `SF;` | Returns `SF<state><synced><rem2><done><tot><sym2>;` |
| `SF1` / `SF0` | `SF1;` / `SF0;` | Start spot burst sequence (or `?;` if invalid/busy/OOB) / abort & restore |
| `SFS` | `SFS;` | Snap UTC clock to `:00` of current 15 s slot |
| `SFT` read/set | `SFT;` / `SFTHHMMSS;` | Read (`SFTHHMMSS;`) or set UTC clock (marks synced) |
| `SFC` read/set | `SFC;` / `SFC <CALL>;` | Read (`SFC<call6>;`) or persist 3–6 char callsign in FRAM |
| `SFM` read/set | `SFM;` / `SFM <SUF>;` | Read (`SFM<suf4>;`) or persist 1–4 char SOTAmāt suffix in FRAM |
| `SFX` read/set | `SFX;` / `SFX <1..13>;` | Read or set custom 1–13 char FT8 Free Text override in RAM |
| `SFP` read/set | `SFP<0..3>;` / `SFP<0..3> <SUF>;` | Read or persist favorite 4-char suffix slot `0..3` in FRAM |

## Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN flash cave | `0x5C800`–`0x5EE4A` (`9,803 B`, `4,533 B` headroom before `0x60000`) | High erased arena disjoint from `wspr-beacon` (`0x59050`); 0 B PANEL/DSP flash. |
| MAIN hooks / ptrs | `0x019538` (`SF`), `0x59004`/`0x59014`/`0x59024`/`0x59034` (`beacon-bus` slot 1), `0x49E88` (`TOOL:SMAT`), `0x51068`–`0x51074` | Shares `main_task_loop`, `display-bus`, `key-bus` modal/turn, and UTC clock with `wspr-beacon` via `beacon-bus` (`0.1.0`); also requires `function-pages` and `menu-bus`. |
| MAIN scratch RAM | `0xFF98AC`–`0xFF98EF` (68 B) | Private FSM, 13 B FT8 message, FRAM config/presets cache, and UI cursor state (shared UTC clock, DDS2/VFO/BFO/Clarifier snapshot, 42 B tone buffer, and 10 B edit scratch live in `beacon-bus` RAM `0xFF9800`–`0xFF9867`). |
| External SPI FRAM | `0x6020`–`0x6047` (40 B) | Versioned (`v1`), 16-bit checksummed SOTAmāt config + callsign + active suffix + 4 favorite suffixes. |

See [the bench verification card](bench-card.md) before testing on physical hardware.
