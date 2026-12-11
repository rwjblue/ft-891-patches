# Bench verification card: `quick-tune`

> **RF & hardware safety warning:** Perform ALL initial tests into a verified **50 Ω dummy load** through an **inline RF wattmeter / SWR meter** and a **DC voltmeter** (or DC block + meter) on the SO-239 center conductor. Keep a verified stock `AH065_M_V0110.SFL` image ready before flashing.

## Pre-flight

- [ ] Build stackable `key-bus.patch.json` and `quick-tune.patch.json` against verified stock `AH065_M_V0110.bin`.
- [ ] Connect a **50 Ω dummy load** and inline **external RF wattmeter**.
- [ ] Flash MAIN via `891flash`, power-cycle the radio, and verify it boots cleanly into **RX** (no accidental TX on cold boot!).

## Test matrix

### 1. Cold-boot safety & 5 W CW carrier into 50 Ω dummy load
- [ ] Tune to `14.200 MHz`, mode **`USB`**, `16-01 HF SSB PWR` and `16-03 HF PWR` = **`100 W`**, meter = **`PO`**.
- [ ] Press **`[F]` + `[A/B]`**:
  - Confirm red **TX LED** lights and radio transmits a clean CW carrier.
  - Confirm inline external wattmeter reads **~5 W** (NOT 100 W, NOT 10 W!).
  - Confirm DC voltage on SO-239 center pin is **0.0 V DC** (no ATAS +12 V bias!).
  - Confirm the LCD top meter displays **`SWR`** (and if stacked with `dual-tx-meter`, Page 4 simultaneously displays **`PO`** at ~5 W).
- [ ] Tap **`[CLAR]`**: confirm TX drops **immediately**, LCD returns to RX, mode is still **`USB`**, `16-01 HF SSB PWR` and `16-03 HF PWR` are still **`100 W`**, and meter is still **`PO`** (check via normal brief mic PTT or `MTR`). Check for power spikes throughout teardown. Avoid `[FAST]` and `[BAND]`: `bandupdown` can still act on release.

### 2. Multi-mode coverage (`DATA-U`, `CW`, `FM`, `AM`)
- [ ] Repeat `[F]` + `[A/B]` in **`DATA-U`** (`14.074 MHz`, `50 W`), **`CW`** (`7.030 MHz`, `50 W`), and **`FM`** (`29.600 MHz`, `50 W`): confirm clean ~5 W carrier and zero mode/power/meter mutation on exit.

### 3. Safety aborts & hard 10-second timeout
- [ ] **10-second auto-stop:** Trigger `[F]` + `[A/B]` into dummy load and do not touch any controls. Confirm TX automatically terminates at **~10.0 seconds** and returns cleanly to RX.
- [ ] **VFO dial spin abort:** Trigger `[F]` + `[A/B]`, then nudge the main **VFO dial** one detent. Confirm TX drops immediately.
- [ ] **Any-key abort (no side effect):** Trigger `[F]` + `[A/B]`, then tap **`[F]`**. Confirm TX drops immediately and **`F-LIST` does NOT open**.
- [ ] **Mic PTT abort:** Trigger `[F]` + `[A/B]`, then briefly press and release **Mic PTT**. Confirm Quick Tune disengages cleanly. Confirm power stays capped until RX, even if PTT holds TX.
- [ ] **Out-of-band lockout:** Tune to **`15.000 MHz`** (WWV, outside amateur TX bands) and press **`[F]` + `[A/B]`**. Confirm stock **error beep**, red TX LED stays **OFF**, and external wattmeter reads **0 W**.
- [ ] **Non-operating screen guard:** Open the **Menu** (long-hold `[F]`) or **`F-LIST`** and press `[F]` + `[A/B]`. Confirm TX does NOT activate.

### 4. High-SWR abort (simulator or controlled load only)
- [ ] Confirm the stock alarm cancels the tune request at SWR ≥ 5.0:1 for six consecutive 10 ms ticks. Stock skips SWR calculation below `adc_fwd_power_raw = 10`. Do not test into an open port.

## Rollback

Reflash stock `AH065_M_V0110.SFL` via `891flash`. `quick-tune` uses `0 B` FRAM and leaves all stock settings untouched.
