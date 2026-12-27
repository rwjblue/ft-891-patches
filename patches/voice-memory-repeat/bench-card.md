# Bench Card — SSB Voice-Memory CQ Repeat (`voice-memory-repeat`)

> **Status:** Simulator tested (`1.1.0`; `1.0.0` radio tested on 2026-12-23 Dist 15 `072NWC6KEF` Nallo_pro — see [bench-2026-12-23.md](../../docs/bench-2026-12-23.md) — and 2026-12-26 Dist 20 `09KJQ1GK3M`). `1.1.0` moves the repeat/countdown readout into the top-right `PLAY` status banner (`RPT TX` / `RPT 5s`) and drops the channel number. Always verify TX into a rated 50 Ω dummy load or matched antenna.

## Pre-bench checks (50 Ω dummy load, low SSB power)

1. Confirm cold boot and warm restart never arm repeat and produce zero RF.
2. Assign `CH1` to soft key `[A]` from F-LIST (`MESSAGE` page via Menu `05-11`). Confirm F-LIST itself stays 100% stock (`A`/`B`/`C` programming and `MULTI` press). Verify short press `[A]` plays once and stops (both with `04-04` OFF and `04-04 = 5 s`), and verify long hold `[A]` refuses with an error tone and zero RF when F-LIST **`PB`** is OFF (local review mode).
3. With Menu `05-11` enabled, F-LIST **`PB`** ON, and `04-04 = 5 s` on 20 m USB simplex, long-hold **`[A]`** (on Page 1 or Page 2 if `softkey-pages` is installed) on a recorded `CH1` slot:
   - Verify confirmation beep, top-right **`RPT TX`** banner (hiding `voltmeter` cleanly if installed, with no `RP1` side badge), clean RF envelope, normal RX recovery, top-right **`RPT 5s`**..**`RPT 1s`** countdown, repeat after 5 s of RX, stopping automatically after 5 repeats (6 total plays), and clean banner clear / `voltmeter` restore on idle.
   - Verify short-press one-shot still shows stock **` PLAY `** (not `RPT TX`).
4. Verify immediate abort during both playback and the RX gap on:
   - Tapping `[A]` (or `MULTI`) again — stops cleanly without re-triggering one-shot; another front-panel key, VFO dial move, `MULTI` turn
   - Mic PTT (confirm manual PTT immediately keys voice cleanly without fighting DVS teardown)
   - Empty voice slot (confirm error tone and immediate disarm)
5. Confirm voice memory NOR contents and stock CW `04-04` beacon behavior remain unchanged.
