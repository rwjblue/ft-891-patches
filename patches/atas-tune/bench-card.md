# Bench Verification Card — `atas-tune`

> **Before testing:** Read the [bench playbook](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/bench-playbook.md#step-2f--atas-separate-live-antenna-test). Use only `key-bus` + `menu-bus` + `atas-tune` on MAIN `01-10` with stock PANEL `01-01`. Start with ATAS off and a rated dummy load. Do not run a motor tune into the load.

These are proposed physical checks, not measured results. RadioSim tests use a virtual antenna and injected meter samples.

## Checks

1. **Non-ATAS inertness (dummy load first):**
   - Set Menu `16-15 TUNER SELECT = OFF` (or `EXTERNAL` with FC-50).
   - Check `[F]` + `[V/M]` gives no preset beep or banner and confirm normal operation. Do not add Quick Tune.
   - Power down before changing connections. For the remaining checks, use a properly grounded ATAS-120A with a suitable direct DC path instead of the dummy load. Select `16-15 TUNER SELECT = ATAS`. Monitor RF and motor current and confirm abort before testing convergence. Use only frequencies and modes permitted at your station; the examples below are not operating authorizations.
2. **Configurable SWR target (`Menu 19-01` / CAT `EX1901` / `[F]` + `[V/M]`):**
   - On the normal RX operating screen, hold `[F]` and tap `[V/M]`.
   - Confirm a single confirmation beep and 1.5 s banner cycling `ATAS SWR<=1.8` → `ATAS SWR<=2.0` → `ATAS: MIN DIP` → `ATAS SWR<=1.3` → `ATAS SWR<=1.5`.
   - Open **Menu `19-01 ATAS TARGET`** (and send CAT `EX1901;` / `EX19013;`) and confirm both stay in sync with `[F]` + `[V/M]` and persist across reboot.
3. **20 m tune (broad null):**
   - Set target to `1.5:1` (`ATAS SWR<=1.5`), tune `14.200 MHz`, tap `[F]`, select `TNR` and press `MULTI` (or use a soft key assigned to `TNR`).
   - Confirm smooth coarse sweep, clean pulsed landing at `<= 1.5:1`, completion beep, and clean return to RX (0 V coax bias).
4. **40 m tune (sharp null — overshoot test):**
   - QSY from 20 m to `7.100 MHz` and invoke `TNR` as above.
   - Compare final settled SWR against stock baseline (both `ATAS SWR<=1.5` and `ATAS: MIN DIP`).
   - Verify crisp `20 ms` pulsed micro-steps without blowing past the 40 m dip or entering a 2-minute runaway cycle.
   - Watch for motor-start inrush trips (`IO_PORTA` bit 7) and backlash. Record actual motion for `AT_PULSE_LOW_BAND_TICKS` / `AT_PULSE_HIGH_BAND_TICKS` (20/40 ms), `AT_SETTLE_TICKS` (80 ms) and `AT_MAX_REV_STEPS` (6 retries) before adjusting these constants in `entry.s` and the host model.
   - Record the final settled reading after reverse steps or a last nudge. Numeric targets must be met; MIN DIP must be within 0.1 of the observed minimum and at most 2.3:1. A failed landing or 40 steps without a match should stop motion and TX without a completion beep. Confirm TNR can retry after cooldown without changing frequency.
5. **Manual UP/DOWN & safety abort:**
   - Test manual ATAS UP/DOWN jogs (States 9–15) — confirm identical stock feel.
   - Start an auto-tune and tap `TNR` mid-cycle — confirm immediate clean abort and cooldown to RX.
