# Bench Verification Card — `atas-tune`

> **Before testing:** Read the [bench playbook](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/bench-playbook.md#step-2f--atas-separate-live-antenna-test). Use only `menu-bus` + `atas-tune` on MAIN `01-10` with stock PANEL `01-01`. Start with ATAS off and a rated dummy load. Do not run a motor tune into the load.

These are proposed physical checks, not measured results. RadioSim tests use a virtual antenna and injected meter samples.

## Checks

1. **Non-ATAS inertness (dummy load first):**
   - Set Menu `16-15 TUNER SELECT = OFF` (or `EXTERNAL` with FC-50).
   - Confirm normal operation and confirm Menu `19-01 ATAS TARGET` can be viewed/adjusted without starting any ATAS activity. Do not add Quick Tune.
   - Power down before changing connections. For the remaining checks, use a properly grounded ATAS-120A with a suitable direct DC path instead of the dummy load. Select `16-15 TUNER SELECT = ATAS`. Monitor RF and motor current and confirm abort before testing convergence. Use only frequencies and modes permitted at your station; the examples below are not operating authorizations.
2. **Configurable SWR target (`Menu 19-01` / CAT `EX1901`) & FRAM migration:**
   - Open **Menu `19-01 ATAS TARGET`** and confirm the monotonic order `<=1.3` → `<=1.5` (default) → `<=1.8` → `<=2.0` → `MIN DIP`, confirming `CLAR` resets to `<=1.5` (`1`).
   - Send CAT `EX1901;` and `EX19014;` (`MIN DIP`) and confirm Menu `19-01` and CAT stay in sync and persist across reboot.
   - If upgrading from `v0.4.0` (`0xA7` FRAM record), verify the previous target migrated cleanly to the matching option in the new order.
3. **20 m tune (broad null):**
   - Set target to `<=1.5` (`EX19011;`), tune `14.200 MHz`, tap `[F]`, select `TNR` and press `MULTI` (or use a soft key assigned to `TNR`).
   - Confirm smooth coarse sweep, crisp 80 ms approach / 50 ms fine pulses without stalling at ~2.7:1, completion beep at `<= 1.5:1`, and clean return to RX (0 V coax bias).
4. **40 m tune (sharp null — false-reversal & overshoot test):**
   - QSY from 20 m to `7.100 MHz` and invoke `TNR` as above.
   - Confirm no premature error-tone abort near ~2.7–3.0:1 under 5 W ATAS tune power (previous Dist 23 `v0.4.0` failure mode, `#373`).
   - Compare final settled SWR against stock baseline on both `<=1.5` and `MIN DIP` (`EX19014;`).
   - Verify 60 ms approach (`> 2.2:1`) and 40 ms fine (`<= 2.2:1`) pulses with 100 ms settle move the physical motor reliably without blowing past the 40 m dip or tripping `IO_PORTA` bit 7 overcurrent.
   - Record actual settled SWR, pulse count, and elapsed time before adjusting `AT_APPROACH_*_TICKS` (60/80 ms), `AT_PULSE_*_TICKS` (40/50 ms), `AT_SETTLE_TICKS` (100 ms), or `AT_MAX_REV_STEPS` (10 retries).
5. **Back-to-back band changes & no forced 60 s recalibration:**
   - Run `20 m → 40 m → 20 m` tunes and confirm none triggers a 60-second full bottom-retract recalibration.
   - Temporarily select a tight target that the antenna cannot reach (e.g. `<=1.3` on a band whose minimum is ~1.7:1), run `TNR`, confirm clean error beep and return to RX, then switch back to `<=1.5` (or QSY to 20 m) and tap `TNR` — confirm it tunes directly without a 60-second bottom-retract recalibration.
6. **Manual UP/DOWN & safety abort:**
   - Test manual ATAS UP/DOWN jogs (States 9–15) — confirm identical stock feel.
   - Start an auto-tune and tap `TNR` mid-cycle — confirm immediate clean abort and cooldown to RX.
