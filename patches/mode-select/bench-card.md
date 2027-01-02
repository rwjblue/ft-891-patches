# Mode & Sideband Select 1.2.0 — receive-only checks

## Radio test · 2026-12-23 (`1.0.0`)

Version `1.0.0` was verified on a physical FT-891 (Dist 15 `072NWC6KEF`, Nallo_pro; see
[bench-2026-12-23.md](../../docs/bench-2026-12-23.md)): Mode & Sideband Select,
16-count dial sensitivity, Menu `11-07 SSB BFO` restore to `AUTO` on sideband
pick, and retention across a power cycle without mode change. Version `1.1.0`
added optional `MODS -> MODE` (`TOOL:MODE`, `0xa8`) hotkey binding, and version
`1.2.0` extends `SSB SIDEBAND` (`LSB / AUTO / USB`) to QMB recall, Memory,
Memory Tune (`MT`), and `PMS` / `PMS-MT` (simulator tested; re-verify on
hardware with the checks below).

Keep transmit disabled during deeper checks. Record the build code,
manifest, board versions, starting frequencies and modes for both VFOs,
Menu 11-07 and Menu 07-11. Restore the original settings after the checks.

- [ ] Set 11-07 to AUTO. On 40 m start both VFOs in LSB. On A, hold BAND,
  release and click MULTI on SSB. Check SSB SIDEBAND with LSB / AUTO / USB
  and AUTO highlighted. Turn MULTI right one step and click. Expect USB
  at the same frequency, with 11-07 still AUTO. Check reception, not just the label.
- [ ] Swap to B (LSB), then A (USB). Check 80 m (LSB) and return to 40 m
  (USB). Restart and verify both 40 m choices again.
- [ ] Wait 10 seconds on BAND SELECT, MODE SELECT and SSB SIDEBAND, untouched
  and again after moving the cursor. Expect each to stay open with no change.
- [ ] Move the cursor, then cancel with F. Expect no band or mode change. A PTT cancel needs a separate dummy-load test.
- [ ] Tap BAND, move the cursor and press BAND. Expect the highlighted band and
  no reopened list, also after a long press. Hold BAND, release, pick CW and
  press BAND. Expect CW. On SSB, the first press opens SSB SIDEBAND and the
  second accepts the cell.
- [ ] In each list, turn the VFO dial slowly right, then left. Expect one cell
  per 16 counts and no jump back after a fast left spin. Check that normal
  tuning feels the same as before.
- [ ] Hold MULTI to enter the second screen; release must not accept.
  Turn either knob and tap F to cancel. Reopen and click twice for 40 m LSB.
- [ ] Try CAT MD02; on 40 m and MD01; on 20 m. Compare MD0; with the display
  and received sideband. Check band recall and restart. Choose AUTO on 20 m
  for USB. Tuning across 10 MHz should not flip the sideband.
- [ ] Force USB or LSB in 11-07 or the BFO favorite. Verify both VFOs follow
  the override. Cancel a picker change and check it remains. Confirm a choice
  and check 11-07 returns to AUTO, including after restart.
- [ ] On 40 and 20 m, try both 07-11 CW FREQ DISPLAY settings. Repeat CW →
  SSB → CW for all three cells using both knobs. Expect the exact starting
  CW frequency. Direct LSB ↔ USB changes must not move the dial.
- [ ] Check a non-SSB choice by click. On **QMB recall**, open MODE SELECT
  and pick `SSB → USB` / `LSB` / `AUTO`: expect the sideband to change at the
  exact frequency while staying in QMB, with the stored QMB slot restored after
  a power cycle.
- [ ] On an occupied **Memory channel (`M-CH`)**, pick `SSB → USB` (or `LSB` on
  20 m): expect clean promotion to `MT` at the exact frequency (no 1.4 kHz
  jump), then tap `V/M` and confirm the stored memory channel is unchanged.
  Repeat in **Memory Tune (`MT`)** (including `CW ↔ SSB`) and **`PMS-MT`** near
  a lower PMS edge (no edge wrap). On a read-only **5 MHz (`501`–`513`)**
  channel, confirm choosing `SSB` skips `SSB SIDEBAND` and leaves the channel
  unchanged.
- [ ] With stock BAND, try both knobs in BAND SELECT. With Band Up/Down or Band
  Key check tap, FAST+BAND and hold.
- [ ] With Function Pages 1.2+, open F-LIST → MODS (Page 2 if > 6 tools are
  installed), highlight **MODE**, and click MULTI. Expect MODE SELECT open with
  the current mode highlighted, MULTI/BAND accept (including SSB SIDEBAND), and
  F cancel.
- [ ] Bind **MODE** (`TOOL:MODE`) to a plain soft key (`A`/`B`/`C`), a Shift
  favorite (`F + A/B/C`), and Shift MULTI (`F + MULTI`). Invoke each on RX
  (testing both chord release orders on `F + A/B/C` and `F + MULTI`): expect
  MODE SELECT to stay open after chord release, confirm cleanly, and cancel on
  `F`. Verify `F + turn MULTI` is a safe no-op and hotkeys are ignored while in
  Menu or TX.
