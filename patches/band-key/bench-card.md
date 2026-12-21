# Band Key Mode (`band-key`) — Bench Card

Receive/UI key-dispatch mod (`MAIN 01-10` only; `0 B` PANEL flash; no TX path changes).

## Pre-flight

- `mise run check`
- `mise -E h8 run verify-all key-bus menu-bus band-key`
- `FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip mise -E h8 run test-acceptance key-bus menu-bus band-key`

## On-Radio Checks

1. **Default `PICKER` mode and saved choices:**
   - [ ] With no saved choice, confirm CAT `EX1905;` returns `EX19050;` and tapping `[BAND]` opens Band Select. If upgrading with a saved choice, confirm it is unchanged instead.
   - [ ] Select `UP-DN` in Menu `19-05 BAND KEY`, save and power-cycle. Confirm `EX1905;` returns `EX19051;`.
2. **`UP-DN` mode:**
   - [ ] Tap `[BAND]` → steps up one band.
   - [ ] Hold `[FAST]` and tap `[BAND]` twice → steps down two bands; release `[FAST]` and confirm `FAST` did not toggle.
   - [ ] Tap `[FAST]` alone → toggles `FAST` on release.
   - [ ] Long-hold `[BAND]` → opens `MODE SELECT` (enhanced if `mode-select` is installed).
   - [ ] In Menu or F-LIST, confirm `[BAND]` and `[FAST]` stay stock and do not trigger `band-key` band stepping.
   - [ ] With `eco-dim` installed, wait for Stage 2 Dark and tap `[FAST]` or `[FAST]+[BAND]` → confirm screen wakes cleanly and swallows the blind press without toggling `FAST` or stepping bands.
   - [ ] Key PTT into a dummy load and verify `[BAND]` and `[FAST]+[BAND]` do not change bands while transmitting.
3. **Reset to `PICKER`:**
   - [ ] While editing `19-05 BAND KEY`, tap `[CLAR]` → `PICKER`, click `[MULTI]` to save, and exit.
   - [ ] Tap `[BAND]` → opens the Band Select picker cleanly.
   - [ ] Power-cycle and confirm `PICKER` persists (and CAT `EX1905;` returns `EX19050;`).
   - [ ] Send `EX19051;` over CAT → confirm `[BAND]` immediately resumes `UP-DN` stepping.
