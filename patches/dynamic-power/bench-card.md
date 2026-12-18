# Dynamic TX Power (`dynamic-power`) bench card

Simulator tested only (`0.1.0`). Verify in RadioSim before any hardware check.

## Automated checks

- [ ] `mise -E h8 run verify-all dynamic-power function-pages softkey-pages menu-favorites shift-multi`
- [ ] `mise -E h8 run test-acceptance dynamic-power function-pages softkey-pages menu-favorites shift-multi`

## On-radio verification checklist

1. **MODS grid:** Tap `[F]` through F-LIST to `MODS`. Confirm `PWR` appears in the grid without disturbing existing tool order.
2. **All six band/mode buckets:** On HF SSB, HF AM, HF CW/DATA, 50 MHz SSB, 50 MHz AM, and 50 MHz CW/FM, select `MODS → PWR` (push `MULTI`) and confirm the live box title matches the active bucket (`HF SSB PWR`, `HF AM PWR`, `HF PWR`, `50M SSB PWR`, `50M AM PWR`, `50M PWR`), adjusts that bucket only, and persists across power cycle.
3. **Cross-band / cross-mode Split:** Set VFO-A to 40 m CW and VFO-B to 6 m USB with Split ON. Invoke `PWR` and confirm it edits `50M SSB PWR` (`16-04`), leaving `16-03` unchanged.
4. **On-panel binding from `MODS → PWR`:**
   - [ ] Hold `[A]`/`[B]`/`[C]` to bind to a plain key (`P1` or `P2`), confirm `PWR` label and live recall.
   - [ ] Press `[F]`+`[B]` to bind to `FAV`, confirm inverted `PWR` on `[F]` hold and live recall.
   - [ ] Press `[F]`+push `MULTI` to bind to `shift-multi`, confirm `MLT:<resolved title>` on `[F]` hold and live adjustment on `[F]`+turn `MULTI`.
   - [ ] Confirm `[F]`+`[A]`/`[B]`/`[C]` and `[F]`+`MULTI` on non-eligible tools (`QTUNE`, `SWEEP`, `PROFL`, `PLOT`) stay inert and never bind the hidden stock F-LIST cursor underneath.
5. **TX safety:** Confirm PTT/TX dismisses an open live box and blocks invoking `PWR` while transmitting.
6. **Fallback without `menu-favorites`:** Confirm `MODS → PWR` and a plain `PWR` key open stock Menu browse on the resolved `16-01`–`16-06` row without crashing.
