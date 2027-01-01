# Bench verification card: `wspr-beacon`

## Version 0.1.3 · simulator prototype (dummy-load bench required)

> **RF & thermal safety reminder:** Always run every initial bench test into a rated **50 Ω dummy load** with an inline wattmeter and a nearby SDR/receiver running WSJT-X in WSPR mode. Keep stock Menu **`05-10 TX TOT`** at **`2 MIN` or `OFF`** during the 110.6-second frame check, and monitor PA heatsink temperature during repeated frames.

## Simulator verification already completed

- [x] Host C99 unit tests (`patches/wspr-beacon/test_host.c`): Type 1 WSPR-2 encoder verified against 4 `wsprd`-decoded vectors (`N1RWJ FN41 37`, `K1JT FN20 30`, `KD2ABC EM73 40`, `2E0ABC IO91 37`), 3-step Bresenham `110,592 ms` frame length, AD9834 `−0/−11/−23/−34` LSB quantization (`<= 0.051 Hz`, high-side 1st TX mixer sign verified), band lookup, and `CW CH5` parser.
- [x] Real WSJT-X `wsprd` WAV decode check: AD9834-quantized 12 kHz audio synthesized from the exact `0/11/23/34` LSB magnitudes and `682/683/683 ms` schedule decoded cleanly at `+40 dB` SNR, `-0.0 s` DT, `0 Hz/min` drift.
- [x] Isolated H8SX CPU unit tests (`patches/wspr-beacon/test_sim.s`): compiled H8SX assembly matches all 41 packed bytes (162 symbols) across all 4 reference vectors, verifies `port_a_select_dds_bus` ordering before `dds_program_2nd_3rd_lo` + inverting `PH3`/`FSELECT` ping-pong (`PH3 = 1 → FREQ0`, `PH3 = 0 → FREQ1`) with downward DDS2 tone words (`DDS2_BASE − delta`), zero live-register mutation, repeated-tone hold, glitch-free base/`PH3` restore, Menu `07-07` CW BFO override/restore, FRAM round-trip, CAT `DT1`/`BM`, and exact `110,592 ms` frame completion.
- [x] Dual-MCU `RadioSim` acceptance tests (`patches/wspr-beacon/test-acceptance.ts`): cold boot, FRAM v3 persistence (Menus `19-20..19-26` + CAT `BMC` incl. 6-char grid truncation + `BMB`), `CW CH5` fallback, forced `USB` RX dial (`7.038.600 USB` on 40 m, `14.095.600 USB` on 20 m) and `CWU` TX display (`07-07 = AUTO/LSB` override without touching `07-10`) with exact prior `LSB` mode + `11-07`/`07-07` BFO + Clarifier (`RIT`/`XIT`/`TRX` bit 7 across VFO-A and VFO-B) suppression and restoration, flat `[A] :00` sync & safe non-cancelling `MULTI` turn while armed, zero `[CLAR]` bleed-through, on-radio `[SET]` cockpit (Mode, 11-Band checkboxes with `60M: OOB` on stock US and live `5.364.700 USB` / `5.366.120 CW-U` TX when stacked with `us-60m-vfo`, Callsign/Grid editors, UTC clock `±1s` nudge), manual `[B] TUN` & quiet-gap (`:52–:58`) ATU (`0x0304` transient Hi-SWR tolerance + `<= 1.5:1` early-stop) & FC-50 auto-tune, `05-10 TX TOT = 1 MIN` + ATAS + honest `5W` clamp + sustained `>= 3.0:1` SWR + sticky fault notices, live downward DDS2 `FREQ0`/`FREQ1` + `PH3` symbols, multi-band sequential hopping with per-band PA cal & zero FRAM pollution, `SEQ SKIP` (`1/2` L4 alert badge), 8-tool `MODS 2/2` pagination, and 8-frame LCD screenshot capture.

## Open physical hardware questions to verify on the bench

1. **AD9834 DDS2 CW-USB TX RF mixing path & polarity:** Confirm that subtracting `0 / 11 / 23 / 34` LSBs on DDS2 (`FREQ0`/`FREQ1` + inverting `PH3`/`FSK` → `FSELECT` ping-pong where `PH3 = 1` selects `FREQ0` and `PH3 = 0` selects `FREQ1`) during a `tx-bus` CW-USB carrier shifts the transmitted RF carrier cleanly by `+0 / +1.41 / +2.96 / +4.37 Hz` **upright** across the high-side 1st TX mixer and decodes in WSJT-X without phase clicks or spurs.
2. **Exact carrier RF frequency accuracy:** Measure transmitted tone-0 RF frequency on a GPSDO-referenced SDR (e.g., `14.097100 MHz` on 20 m) to confirm zero CW-pitch offset leak during `tx-bus` CW-USB TX.
3. **2-minute TCXO thermal drift at 5 W continuous key-down:** Verify WSJT-X reports `|drift| <= 1–2 Hz/min` across a full 110.6-second 5 W frame into a 50 Ω dummy load (and measure heatsink temperature after 3 consecutive frames at 25% and 50% duty cycle).
4. **Uncalibrated MAIN MCU `11.100 MHz` clock drift:** Measure UTC `DT` drift over 1 hour (`DT1;` vs NTP) to quantify real-world re-sync interval (expected ~0.07–0.18 s/hour -> ~5–12 hours inside WSPR's ±1–2 s decode window).
5. **Phase-continuous `PH3` switching transients:** Inspect close-in TX spectrum (±500 Hz around carrier on SDR waterfall) across `FREQ0 ↔ FREQ1` transitions to confirm zero key clicks or broadband splatter when `dds_program_2nd_3rd_lo` rewrites the inactive register.
6. **Hardware Hi-SWR & PLL-unlock abort:** Verify controlled mismatch / `BM0;` / `[CLAR]` / dial nudge drops RF cleanly with zero power overshoot and restores original VFO, mode, Clarifier, and TX power.

## Physical bench checklist

### 1. Pre-flight (50 Ω dummy load + SDR)
- [ ] Flash MAIN (`key-bus` 1.2, `lifecycle-bus`, `function-pages`, `menu-bus`, `tx-bus` 0.11, `display-bus` 0.7, `swr-meter`, `wspr-beacon` 0.1) via `891flash` and keep a verified stock `AH065_M_V0110.SFL` backup ready.
- [ ] Connect a rated **50 Ω dummy load**, inline **RF wattmeter**, and a decoupled **SDR receiver running WSJT-X (WSPR mode)** tuned to `14.095600 MHz USB`.
- [ ] Confirm cold boot lands cleanly in RX (no unintended TX). Verify Menu `05-10 TX TOT` is `>= 2 MIN` or `OFF`.

### 2. Configuration & standalone `CH5` check
- [ ] Set callsign and grid via CAT `BMC <YOURCALL> <GRID>;` (or clear `BMC`, set Menu `19-23` to `CW CH5`, and enter `<YOURCALL> <GRID>` in stock CW memory `CH5`).
- [ ] Confirm Menu `19-20` (`5W 37dBm`), `19-21` (`25%`), `19-22` (`CENTER`), and `19-23` (`AUTO`) survive a power cycle.

### 3. Live 20 m dummy-load WSPR-2 decode test
- [ ] Tune VFO-A to `14.074 MHz USB`, `PC050;` (50 W normal power).
- [ ] Launch **`MODS → WSPR`** (verify giant frequency tunes unobstructed to `14.097.10`, left badges show `[WSP]`/`20M`/`5W`, `[CLAR]` shows `[STP]`, and lower dialog shows `<YOURCALL> <GRID>  5W` / `TAP MULTI :00`).
- [ ] Tap **`[MULTI]`** at `:00` of an even UTC minute (or send `DT1HHMMSS;` synced to NTP) and verify `UTC SYNCED :00`.
- [ ] At `:01`, confirm:
  - [ ] Wattmeter reads calibrated **~5 W** (NOT 50 W) with zero overshoot at onset or teardown.
  - [ ] Left badge flips to inverted **`[TX]`**, live PO meter tracks output, and Page 4 increments **`WSPR 000/162 F0` → `WSPR 161/162 F?`**.
  - [ ] SDR waterfall shows clean 6 Hz wide 4-FSK signal at `14.097100 MHz` (`~1500 Hz` audio in WSJT-X) with no clicks or sidebands.
  - [ ] **WSJT-X decodes `<YOURCALL> <GRID> 37`** with `|DT| <= 0.5 s` and `|drift| <= 2 Hz/min`.
  - [ ] At `110.6 s`, radio returns cleanly to RX and shows `<YOURCALL> <GRID> M:SS` countdown with live S-meter.

### 4. Instant cancel & restoration checks
- [ ] Start a second frame and press **`[CLAR]`** (`[STP]`) mid-TX: confirm immediate RF drop, `WSPR STOPPED / VFO RESTORED`, and exact restoration of `14.074000 MHz USB`, `50 W`, and prior Clarifier state.
- [ ] Repeat cancel test with main VFO dial nudge, `[MULTI]` press, and CAT `BM0;`.
- [ ] Test a second band (e.g., 40 m `7.040100 MHz`) and 10 W (`19-20` = `10W 40dBm`, verifying WSJT-X decodes `40` dBm and wattmeter reads ~10 W).

### 5. Automatic band hopping & `HI-SWR` skip checks (50 Ω dummy load)
- [ ] Set Menu `19-24 WSPR BANDS` to `40-10 EFHW`, `19-25 WSPR HOP` to `SEQ STOP`, `19-21` to `100%`, and `19-22` to `RANDOM`.
- [ ] Arm from 40 m (`7.074 MHz`) and verify automatic hop `40m -> 20m -> 15m -> 10m -> 40m` across consecutive even-minute windows:
  - [ ] Audible LPF/BPF relay click on band change during RX rest (never hot-switched during TX).
  - [ ] Wattmeter reads calibrated ~5 W on every hopped band; SDR decodes each band inside `[center - 80 Hz, center + 80 Hz]`.
  - [ ] LCD updates giant frequency (`7.040.10` → `14.097.10`), left band badge (`40M` → `20M`), and Page 4 countdown/TX bar cleanly.
- [ ] Switch `19-25` to `SEQ SKIP`, introduce a controlled high-SWR mismatch on one band into a dummy-load/tuner mismatch test, and confirm immediate TX drop (`W40M HI-SWR! / SKIP TO NEXT`) followed by clean hop to the next band (and full abort `WSPR HI-SWR! / TX ABORTED` if all enabled bands trip).
- [ ] Cancel (`[CLAR]`) and power-cycle: confirm VFO-A returns to `7.074000 MHz` and no temporary WSPR frequency was persisted to FRAM.
