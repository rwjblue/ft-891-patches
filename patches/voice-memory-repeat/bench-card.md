# Bench Card — SSB Voice-Memory CQ Repeat (`voice-memory-repeat`)

> **Status:** Simulator tested (`1.4.0`; `1.0.0` radio tested on 2026-12-23 Dist 15 `072NWC6KEF` Nallo_pro — see [bench-2026-12-23.md](../../docs/bench-2026-12-23.md) — and 2026-12-26 Dist 20 `09KJQ1GK3M`). `1.2.0` adds Menu `19-18 VMR DELAY` (`1s`–`5m`) and Menu `19-19 VMR REPEATS` (`INF` default, or `1`–`10`), decouples from `04-04`, and displays a live per-second top-right countdown (`RPT TX` / `RPT 1s`–`RPT59s` / `R 1:00`–`R 5:00`). `1.3.0` changes the default `19-18 VMR DELAY` from `10s` to `5s`. `1.4.0` adds `6s`, `7s`, and `9s` intervals to `19-18 VMR DELAY` (`1s`–`10s` in 1 s steps plus `15s`–`5m`, v2 FRAM with v1 cold-boot migration) and shows a brief ~1.5 s `PB OFF` top-right banner on `PB`-off long-hold refusal. Always verify TX into a rated 50 Ω dummy load or matched antenna.

## Pre-bench checks (50 Ω dummy load, low SSB power)

1. Confirm cold boot and warm restart never arm repeat and produce zero RF. Confirm Menu `19-18 VMR DELAY` defaults to `5s` (`EX1918;` -> `EX191804;`) and Menu `19-19 VMR REPEATS` defaults to `INF` (`EX1919;` -> `EX191900;`), even with stock `04-04` set to `OFF`.
2. Assign `CH1` to soft key `[A]` from F-LIST (`MESSAGE` page via Menu `05-11`). Confirm F-LIST itself stays 100% stock (`A`/`B`/`C` programming and `MULTI` press). Verify short press `[A]` plays once and stops, and verify long hold `[A]` refuses with an error tone, zero RF, and a brief ~1.5 s **`PB OFF`** top-right banner (clearing automatically or on any key / `MULTI` turn) when F-LIST **`PB`** is OFF (local review mode).
3. With Menu `05-11` enabled, F-LIST **`PB`** ON, `19-18 = 5s`, and `19-19 = INF` on 20 m USB simplex, long-hold **`[A]`** (on Page 1 or Page 2 if `softkey-pages` is installed) on a recorded `CH1` slot:
   - Verify confirmation beep, top-right **`RPT TX`** banner (hiding `voltmeter` cleanly if installed, with no `RP1` side badge), clean RF envelope, normal RX recovery, top-right **`RPT 5s`**..**`RPT 1s`** countdown, repeating continuously past 6 plays until cancelled, and clean banner clear / `voltmeter` restore on idle.
   - Verify short-press one-shot still shows stock **` PLAY `** (not `RPT TX`).
4. Set Menu `19-18 = 6s` (`EX191805;`) and `7s` (`EX191806;`), confirm `RPT 6s`..`RPT 1s` and `RPT 7s`..`RPT 1s` countdowns, then set Menu `19-18 = 5m` (`EX191818;`) and Menu `19-19 = 2` (`EX191902;`), power-cycle, and confirm both persist via FRAM (`EX1918;` -> `EX191818;`, `EX1919;` -> `EX191902;`):
   - Long-hold `[A]` and verify the top-right banner counts down every second (`R 5:00` -> `R 4:59` -> ...).
   - Switch `19-18` to `2s` (`EX191801;`) with `19-19 = 2` and verify it stops automatically after 2 repeats (3 total plays).
5. Verify immediate abort during both playback and the RX gap on:
   - Tapping `[A]` (or `MULTI`) again — stops cleanly without re-triggering one-shot; another front-panel key, VFO dial move, `MULTI` turn
   - Mic PTT (confirm manual PTT immediately keys voice cleanly without fighting DVS teardown)
   - Empty voice slot (confirm error tone and immediate disarm)
6. Confirm voice memory NOR contents and stock CW `04-04` beacon behavior remain unchanged.
