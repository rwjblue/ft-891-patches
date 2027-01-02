# Bench verification card — `beacon-bus`

## Pre-flight

- [ ] Follow the [bench prerequisites](../../README.md#before-a-bench-trial), including two verified settings backups.
- [ ] Connect a 50-ohm dummy load (never radiate unverified beacon firmware into an antenna).
- [ ] Confirm `beacon-bus` is flashed together with its dependencies (`key-bus`, `tx-bus`, `display-bus`, `swr-meter`) and at least one client (`wspr-beacon` and/or `sotamat`).

## Functional checks

- [ ] Sync UTC once via WSPR (`DT1HHMMSS;` or front-panel `[A] :00`) and confirm SOTAmāt (`SFT;` / `SF;`) immediately reports the same synced UTC time.
- [ ] Sync UTC once via SOTAmāt (`SFTHHMMSS;` or front-panel `[A] :15`) and confirm WSPR (`DT1;` / `BM;`) immediately reports the same synced UTC time.
- [ ] While WSPR is armed on RX, confirm launching SOTAmāt (`SF1;` or `MODS -> SMAT`) refuses cleanly without disrupting WSPR.
- [ ] Verify AD9834 DDS2 FSK tone direction, glitch-free RX restore, and exact QSO VFO / mode / 11-07 / 07-07 BFO / Clarifier restoration on both VFO-A and VFO-B via the `wspr-beacon` and `sotamat` bench cards.

## Non-regression checks

- [ ] On idle RX with neither beacon armed, confirm normal operating screen, VFO tuning, MULTI encoder, and CAT commands behave identically to stock.
