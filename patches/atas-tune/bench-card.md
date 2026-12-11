# Bench Verification Card — `atas-tune`

> **Prerequisites:** Physical FT-891 with MAIN `01-10` + PANEL `01-01`, an **ATAS-120A** connected to the SO-239 with a known-good counterpoise/ground plane, Menu `16-15 TUNER SELECT = ATAS`, and `key-bus` + `atas-tune` flashed via `891flash`.

## Checks

1. **Non-ATAS inertness (dummy load first):**
   - Set Menu `16-15 TUNER SELECT = OFF` (or `EXT` with FC-50).
   - Confirm RX/TX, quick-tune, and FC-50 operation are 100% unchanged.
2. **Configurable SWR target (`[F]` + `[V/M]`):**
   - On the normal RX operating screen, hold `[F]` and tap `[V/M]`.
   - Confirm a single confirmation beep and 1.5 s banner cycling `ATAS SWR<=1.8` → `ATAS SWR<=2.0` → `ATAS: MIN DIP` → `ATAS SWR<=1.3` → `ATAS SWR<=1.5`.
   - Power-cycle the radio and confirm the chosen preset persists across reboot.
3. **20 m tune (broad null):**
   - Set target to `1.5:1` (`ATAS SWR<=1.5`), tune `14.200 MHz`, tap `[F]` → `TNR`.
   - Confirm smooth coarse sweep, clean pulsed landing at `<= 1.5:1`, completion beep, and clean return to RX (0 V coax bias).
4. **40 m tune (sharp null — overshoot test):**
   - QSY from 20 m to `7.100 MHz` and tap `[F]` → `TNR`.
   - Compare final settled SWR against stock baseline (both `ATAS SWR<=1.5` and `ATAS: MIN DIP`).
   - Verify crisp `20 ms` pulsed micro-steps without blowing past the 40 m dip or entering a 2-minute runaway cycle.
5. **Manual UP/DOWN & safety abort:**
   - Test manual ATAS UP/DOWN jogs (States 9–15) — confirm identical stock feel.
   - Start an auto-tune and tap `TNR` mid-cycle — confirm immediate clean abort and cooldown to RX.
