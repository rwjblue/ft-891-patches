# SWR Audio Tone (`swr-tone`) — Bench Card

> **BLOCKING SAFETY GATE BEFORE ANY ON-AIR USE:**
> Because MAIN's TPU3 tone generator also produces the FM 1750 Hz tone burst, MAIN firmware inspection and simulation alone **cannot** prove complete analog isolation between TPU3 / Audio DAC ch 8 and the TX modulator across every operator VFO mode. **Complete Section 2 (dummy-load + second-receiver / SDR RF modulation isolation check across all 6 modes) before ever using `swr-tone` on a live antenna.**

## 1. Pre-flight (offline & simulator)

- `mise run check`
- `mise -E h8 run verify-all display-bus swr-tone`
- `FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance display-bus swr-tone`

## 2. BLOCKING: Dummy-Load RF Modulation Isolation Check

Equipment: FT-891 into a **50 Ω dummy load** (≥ 10 W rated) + **second receiver or SDR** tuned to the test frequency (monitoring AM/FM/SSB audio and waterfall spectrum for any sidebands at `±480..1040 Hz`).

1. Set Menu **`05-04 GENERAL BEEP LEVEL`** to `50` (and repeat at `100` on at least USB and FM).
2. Enable SWR Tone in normal RX with **`[F]` + `[A>M]`**; confirm the `SWR TONE / ON` toast appears and disappears after ~1.5 s.
3. For **each** operator VFO mode below (with **`MONI = OFF`** and then **`MONI = ON`**):
   - [ ] **CW** (e.g., `14.050 MHz`)
   - [ ] **USB** (e.g., `14.200 MHz`)
   - [ ] **LSB** (e.g., `7.180 MHz`)
   - [ ] **DATA-U** (e.g., `14.074 MHz`)
   - [ ] **FM** (e.g., `29.600 MHz` or `52.525 MHz`)
   - [ ] **AM** (e.g., `29.000 MHz`)
4. Trigger **Quick Tune** (`MODS → QTUNE`) into the 50 Ω dummy load (or through a manual tuner intentionally detuned to ~`2.0:1`–`3.0:1` into the dummy load so the local pitch sweeps `480–804 Hz`).
5. Inspect the transmitted RF signal on the second receiver / SDR waterfall and audio output:
   - [ ] Transmitted signal is a **pure, unmodulated ≤ 5 W CW carrier** with **zero** `480–1040 Hz` modulation sidebands or audio leakage at every tested mode and `05-04` level.
   - [ ] **PASS / FAIL:** If ANY `480–1040 Hz` modulation appears on the transmitted RF carrier in ANY mode, **STOP** — do not use on air and file a hardware report on issue `#130`.

## 3. On-Radio Functional Checks (Dummy Load + Manual Tuner)

1. **Fresh-flash default OFF & toggle UX:**
   - [ ] Immediately after flashing, Quick Tune transmits silently (no SWR tone).
   - [ ] Hold **`[F]`** + tap **`[A>M]`** in normal RX: confirmation beep sounds, `SWR TONE / ON` center toast displays for ~1.5 s, and yields cleanly if a stock warning or Menu Favorites toast is active.
   - [ ] Open **Menu `19-02 SWR TONE`** (and test CAT `EX1902;` / `EX19021;`) and confirm it stays in sync with `[F]` + `[A>M]` and persists across power cycle.
   - [ ] Power-cycle the radio: SWR Tone remains **ON**; toggle **OFF** and power-cycle: remains **OFF**.
2. **Volume & `MONI = OFF` independence:**
   - [ ] In **USB** with **`MONI = OFF`**, run Quick Tune: SWR tone is audible through the speaker/headphones at Menu **`05-04 GENERAL BEEP LEVEL`**.
   - [ ] Change `05-04` from `20` → `80` → `0`: loudness tracks smoothly and `0` silences the tone completely.
3. **Falling-pitch tuning usability (hands-free dip check):**
   - [ ] Connect a manual antenna tuner between the FT-891 and the 50 Ω dummy load (or mismatch transformer).
   - [ ] Run Quick Tune while turning the tuner controls without watching the LCD: verify smooth, click-free falling pitch (`~804 Hz` near `3.0:1` → `~621 Hz` near `2.0:1` → `~546 Hz` near `1.5:1` → `480 Hz` at `1.0:1`).
   - [ ] Confirm smooth pitch glide with no clicks/pops on start, sweep, or stop.
4. **Immediate stop, abort, and warning invariants:**
   - [ ] Pressing **any** front-panel key (including `[F]` or `[A>M]`) during Quick Tune immediately stops both carrier and tone (and does NOT toggle the SWR Tone setting).
   - [ ] 10 s timeout stops both carrier and tone cleanly.
   - [ ] Inducing HI-SWR (high mismatch into dummy-load tuner) silences the tone immediately so HI-SWR alert is never masked.
5. **SWR Sweep chirps (if `swr-sweep` installed):**
   - [ ] Run a live SWR Sweep into a dummy-load tuner: verify brief crisp falling-pitch chirps per valid point, silence between points, immediate silence on `MULTI` pause / key abort, and silence while scrolling the frozen `MULTI` review cursor.
6. **Stock audio non-interference:**
   - [ ] With SWR Tone **ON**, verify normal RX keypad beeps, CW TX sidetone (`BK-IN ON` at normal CW pitch), and TX monitor (`MONI ON`) sound 100% stock.
