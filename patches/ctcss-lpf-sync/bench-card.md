# Bench verification card — `ctcss-lpf-sync`

> **Safety reminder:** This is a receive-only CTCSS/DCS LPF pin-sync fix (zero
> TX path changes, zero PANEL or DSP changes). Keep a verified stock
> `AH065_M_V0110.SFL` image and settings backup ready before flashing.

These are proposed physical bench checks, not measured results. Current
verification is `cpu` (host C, H8SX simulator, and dual-MCU `RadioSim`).

## Pre-flight

- [ ] Verify stock MAIN `01-10` image SHA-256 (`ce63d753…`), confirm
      `expect = 5e02cd12` at `0x02c918` and `expect = 5e02d354` at `0x02c92e`,
      and build `ctcss-lpf-sync.patch.json`.
- [ ] Flash MAIN via `891flash`, power-cycle the radio, and confirm normal
      operating receive and CAT (`ID;`).

## Test matrix (FM signal generator or local FM repeater / handheld)

### 1. Cold boot in FM TSQL (`67.0–127.3 Hz`)
- [ ] Tune to an FM frequency (e.g., 10 m FM `29.600 MHz` or 6 m FM
      `52.525 MHz`), enable **TSQL** (`CT01;`), and select **`127.3 Hz`**
      (`CN00019;`, or `67.0 Hz` `CN00000;`).
- [ ] Power the radio completely off and back on without touching the VFO dial,
      mode, or PTT.
- [ ] Transmit a weak FM carrier with matching `127.3 Hz` (or `67.0 Hz`) tone
      and voice modulation (or probe `PD2` if on an open bench): confirm TSQL
      opens cleanly and reliably immediately after boot (no stale high-cutoff
      LPF).

### 2. Cold boot in FM DCS
- [ ] Switch to **DCS** (`CT03;`), select a DCS code (e.g., `023` `CN01000;`),
      and power-cycle the radio without touching VFO/mode/PTT.
- [ ] Transmit a matching DCS FM signal: confirm DCS squelch opens cleanly
      immediately after boot.

### 3. `MULTI`-knob scroll across `127.3 Hz` ↔ `131.8 Hz`
- [ ] In FM TSQL (`CT01;`), enable Menu `05-10 FM SETTING` (`EX05101;`), open
      F-LIST **`FM SETTING → TONE`**, and select **`127.3 Hz`** using `MULTI`.
- [ ] Scroll `MULTI` one step up to **`131.8 Hz`** (without tuning VFO,
      changing mode, or keying PTT): confirm `131.8 Hz` TSQL decodes cleanly
      immediately (and `PD2` transitions `1 → 0` if probed).
- [ ] Scroll `MULTI` one step back down to **`127.3 Hz`**: confirm `127.3 Hz`
      TSQL decodes cleanly immediately (and `PD2` transitions `0 → 1`).

### 4. Non-regression
- [ ] Key PTT into a dummy load in FM TSQL and FM DCS and release: confirm
      normal TX tone/DCS encode and clean RX TSQL/DCS return.
- [ ] Switch to USB/LSB/CW/AM and back to FM: confirm normal receive audio and
      Port D AM/FM mode switching.

## Rollback

Reflash stock `AH065_M_V0110.SFL` via `891flash`. `ctcss-lpf-sync` writes no
FRAM slots, so stock firmware resumes cleanly without a factory reset.
