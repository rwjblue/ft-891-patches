# Bench Card: Eco Backlight Dimming (`eco-dim`)

Target build: MAIN `01-10` + PANEL `01-01` with `key-bus`, `lifecycle-bus`, `function-pages`, `menu-bus`, and `eco-dim` (optionally stacked with `softkey-pages`, `menu-favorites`, `quick-tune`).

## Pre-flight

- Connect a 50 Ω dummy load and an inline DC ammeter on the 13.8 V supply.
- Confirm stock Menu `02-01` (Contrast) is readable (e.g. `8`) and `02-02`/`02-03`/`02-04` are set to mid/high brightness (e.g. `10`–`15`).
- Record baseline RX current at max brightness (`02-02 = 15`, `02-03 = 15`) and at stock level `1` (`02-02 = 1`, `02-03 = 1`).

## Checklist

1. **Fresh boot default (`OFF`)**
   - Power on the radio. Confirm display starts awake at configured `02-02`–`02-04` levels and does not auto-dim after 30 s.
2. **Menu `19-04 ECO DIM` / CAT `EX1904` & `F → MODS → ECO` picker & FRAM persistence**
   - Open `F → MODS → ECO`, verify 5-cell picker (`OFF`, `15S`, `30S`, `60S`, `3M`), turn `MULTI` to `15S`, tap `MULTI` (confirmation beep).
   - Confirm **Menu `19-04 ECO DIM`** and CAT `EX1904;` report `15 SEC` (`1`), and that editing `19-04` or sending `EX19040;` while dimmed wakes the display immediately and persists across reboot.
   - Wait 15 s idle: confirm LCD & Key step smoothly to level `1` (Stage 1) with zero flicker.
   - Wait another 15 s (30 s total): confirm LCD & Key backlights shut off completely (`0%` PWM) while the reflective LCD glass remains readable in room light / sunlight (Stage 2).
   - Record inline RX current in Stage 2 and compare against max and level `1` (expect ~35–50 mA saved vs. max, ~5–15 mA vs. level `1`).
   - Power cycle the radio: confirm it boots awake at original `02-02`–`02-04` levels and still remembers `15S`.
3. **CAT & S-meter immunity**
   - Connect a CAT logger polling `FA;`/`IF;`/`SM0;` continuously on a noisy band.
   - Confirm Stage 1 triggers at 15 s and Stage 2 at 30 s without phantom wakes.
   - Send `DA08101007;` over CAT while dark: confirm immediate wake.
4. **Stage 2 first-press swallow vs. pass-through**
   - Bind `P1 [A]` to `QTUNE` (on dummy load) or `BAND`.
   - Enter Stage 2 Dark via `[F] + [FAST]`.
   - Tap `[A]` once: confirm the screen wakes to Active and **zero TX / zero band change** occurs.
   - Re-enter Stage 2 Dark; spin VFO dial, MULTI knob, and RF/SQL ring: confirm immediate pass-through + wake.
   - Re-enter Stage 2 Dark; key DATA PTT or CW paddle (into dummy load): confirm LCD & Key stay dark while red TX LED lights clearly at configured `02-04` brightness.
   - Re-enter Stage 2 Dark; key Mic PTT in USB (into dummy load): confirm screen wakes immediately.
5. **Quick Dark / Wake toggles**
   - Verify `[F] + [FAST]` toggles Active → Dark → Active cleanly without double-toggling from Stage 1.
   - Bind `TOOL:ECO` (`0xa6`) to a `P1`/`P2` softkey and verify Active → Dark → Active.
6. **Manual `00` support & `02-01` Contrast guard**
   - Open Menu `02-03` (LCD Dimmer) and decrement to `0`: confirm backlight cuts to true `0%`, reflective LCD stays readable, and pressing `[A]`/`[B]`/`[C]` executes immediately (zero key-swallow when awake).
   - Open Menu `02-01` (LCD Contrast) and decrement: confirm it still stops at `1` (never `0`).
7. **Mixed-flash safety (if testing MAIN-only first)**
   - Flash patched MAIN with stock PANEL: enter Stage 2 Dark and confirm LCD/Key hold steady at stock level `1` with zero flicker or lockup.
