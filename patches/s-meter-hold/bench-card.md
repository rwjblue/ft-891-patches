# S-Meter Hold verification

## Radio test · 2026-12-23

Verified on a physical FT-891 (Dist 15 `072NWC6KEF`, Nallo_pro; see
[bench-2026-12-23.md](../../docs/bench-2026-12-23.md)): live peak-hold LCD
rendering (`PK` / `S9`) confirmed on real radio with photo.

- [ ] Verify the stock release, patch versions and dependencies. Compare the live meters and CAT indications with stock.
- [ ] Open Menu `19-09 TX SMETER HOLD` and confirm the LCD title (`TX SMETER HOLD`) and `OFF` / `3s` / `5s` / `10s` presets persist across power cycle without altering stock RX `02-05 PEAK HOLD`.
- [ ] Confirm single-row plain non-inverted rendering (`S7`, `+10`, etc., with no `PK` row) in the right column (`R2`, or `R3` below `NAR` when narrow is active).
- [ ] Compare a strong peak 4.8 seconds before TX to one 5.2 seconds before. Check FM and SSB, S0 and S9 + 10, and the compact single-row format in the [guide](README.md).
- [ ] Check the five-second TX limit without moving the dial, early RX, split and immediate re-key. A previous caller should not survive a retune or mode change.
- [ ] Check a crowded screen, warnings, scope, both hold clients, dual meters, voltage and P1/P2. No lost stock labels or stale reading after expiry or restart.
