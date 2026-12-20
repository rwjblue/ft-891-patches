# FT-891 Smart Quick Dial — Bench Card

RX-only control and display verification (no transmit path touched).

## 1. Pre-flight (offline & simulator)

- `mise run check`
- `mise -E h8 run verify-all smart-quick-dial`
- `FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance smart-quick-dial`

## 2. On-radio checks (RX)

1. **Menu `14-01` display, scroll order, and `[CLAR]` reset:**
   - Open Menu `14-01 QUICK DIAL`. Scroll down to `AUTO` and confirm non-wrapping stop at `AUTO` with the default indicator shown.
   - Scroll up through `1kHz` → `5kHz` → `10kHz` → `50kHz` → `100kHz` → `500kHz` (non-wrapping stop, default indicator clear), press `[CLAR]`, and confirm immediate reset to `AUTO` (default indicator restored).
   - Scroll to `10kHz`, press `[CLAR]`, and confirm reset to `AUTO`.
   - Leave `14-01` on `AUTO`, press `MULTI` to save, and exit Menu.
2. **CW `500 Hz` & SSB `1 kHz` coarse + fine tuning feel:**
   - On 40 m CW (`7.030.70` MHz), press `MULTI` once to enter Quick Dial. Turn `MULTI` down one click → `7.030.50`, next down → `7.030.00`; from `7.030.70` turn up → `7.031.00`, next up → `7.031.50`.
   - Fine-tune off-grid with the Main VFO dial (`+30 Hz`), then turn `MULTI` again: confirm Quick Dial stayed armed and snaps back onto the `500 Hz` grid without pressing `MULTI` again.
   - Switch to 40 m LSB (`7.200.70` MHz): confirm `MULTI` snaps down to `7.200.00` / up to `7.201.00` (`1 kHz` steps) and stays sticky across Main VFO fine tuning.
   - Confirm AM (`14-06`) and FM (`14-07`) still use their own channel steps, and `FAST` does not alter SSB/CW Quick Dial steps.
3. **Soft-key exit, toggle keys, and `MULTI` return:**
   - While Sticky Quick Dial is armed, tap an adjustable soft key (`WDH`, `DNR`, `SPD`, or `[CLAR]`) and confirm `MULTI` adjusts it normally.
   - Tap a toggle-only soft key (`IPO` or `NAR`) while Quick Dial is armed and confirm Quick Dial stays armed.
   - Press `MULTI` once from an adjustable soft key and confirm immediate return to VFO-A Quick Dial.
4. **VFO-A ↔ VFO-B toggle & Memory → `MT` sanity check:**
   - Press `MULTI` a 2nd time to toggle to VFO-B and turn `MULTI` (adjusts VFO-B); press `MULTI` a 3rd time to return to VFO-A Quick Dial.
   - Recall a Memory channel (`[V/M]`), turn the Main VFO dial to enter `MT`, and confirm memory-channel focus clears normally (next `MULTI` turn does not snap back to Memory mode).
5. **Stacked coexistence (`shift-multi`):**
   - With Sticky Quick Dial armed, hold `[F]` and turn `MULTI` to adjust TX power (`TOOL:PWR`). Release `[F]` and turn `MULTI` again: confirm VFO-A Quick Dial stayed armed and frequency did not move while `[F]` was held.
6. **CAT `EX1401` and power-cycle persistence:**
   - Over CAT, verify `EX1401;` returns `EX14016;`, `EX14010;`–`EX14016;` succeed, and `EX14017;` returns `?;`.
   - Leave `EX14016;` (`AUTO`), power-cycle the radio, and verify `EX1401;` still reports `EX14016;` and Menu `14-01` displays `AUTO`.
