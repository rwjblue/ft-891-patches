# Bench Card — SSB Voice-Memory CQ Repeat (`voice-memory-repeat`)

> **Status:** Radio tested (`1.0.0`, 2026-12-23, Dist 15 `072NWC6KEF`, Nallo_pro — see [bench-2026-12-23.md](../../docs/bench-2026-12-23.md)): DVS voice memory playback and repeat confirmed on a physical FT-891. Always verify TX into a rated 50 Ω dummy load or matched antenna.

## Pre-bench checks (50 Ω dummy load, low SSB power)

1. Confirm cold boot and warm restart never arm repeat and produce zero RF.
2. Assign `CH1` to soft key `[A]` from F-LIST (`MESSAGE` page via Menu `05-11`). Confirm F-LIST itself stays 100% stock (`A`/`B`/`C` programming and `MULTI` press). Verify short press `[A]` plays once and stops (both with `04-04` OFF and `04-04 = 5 s`), and verify long hold `[A]` refuses with an error tone and zero RF when F-LIST **`PB`** is OFF (local review mode).
3. With Menu `05-11` enabled, F-LIST **`PB`** ON, and `04-04 = 5 s` on 20 m USB simplex, long-hold **`[A]`** (on Page 1 or Page 2 if `softkey-pages` is installed) on a recorded `CH1` slot:
   - Verify confirmation beep, `RP1 / TX` badge, clean RF envelope, normal RX recovery, `RP1 / 05s` countdown, and repeat after 5 s of RX, stopping automatically after 5 repeats (6 total plays).
4. Verify immediate abort during both playback and the RX gap on:
   - Tapping `[A]` (or `MULTI`) again — stops cleanly without re-triggering one-shot; another front-panel key, VFO dial move, `MULTI` turn
   - Mic PTT (confirm manual PTT immediately keys voice cleanly without fighting DVS teardown)
   - Empty voice slot (confirm error tone and immediate disarm)
5. Confirm voice memory NOR contents and stock CW `04-04` beacon behavior remain unchanged.
