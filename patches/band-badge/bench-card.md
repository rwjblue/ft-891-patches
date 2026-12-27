# Momentary Band Badge (`band-badge`) — bench verification checklist

Receive-only verification checklist for physical FT-891 hardware (no TX
required except the optional PTT-clear check into a dummy load).

## Prerequisites

- Flash MAIN with `lifecycle-bus`, `display-bus` (0.6+), `band-badge`, and
  optionally `band-key` (or `bandupdown`).
- Confirm Menu `18-01 MAIN` shows the expected build code and VFO-A starts on a
  normal ham band.

## Checks

- [ ] **Cold boot silent:** Power on the radio; confirm no band toast flashes
      at startup.
- [ ] **Stock `BAND SELECT` (`PICKER`):** Tap `[BAND]`, pick a different band
      from the grid, and confirm the centered toast (e.g. `40M`, `20M`, `160M`)
      appears briefly after the grid closes and clears cleanly after ~2 seconds.
      Re-open `[BAND]` and exit without changing bands; confirm no toast flashes.
- [ ] **One-press `UP-DN` / `bandupdown`:** Step across all 13 slots (`160M`,
      `80M`, `60M`, `40M`, `30M`, `20M`, `17M`, `15M`, `12M`, `10M`, `6M`,
      `MW`, `GEN`) and step back down. Confirm each centered toast reads crisply
      in the top-center box and leaves all side-badge slots untouched.
- [ ] **Expiry on stationary screen:** Stop stepping and leave the dial still.
      Confirm the toast disappears cleanly after ~2 seconds with no stray pixels.
- [ ] **Rapid stepping:** Step twice within 1 second; confirm the toast updates
      immediately and holds ~2 seconds from the second step.
- [ ] **VFO boundary crossing:** Tune across `30.000 MHz` from 10 m; confirm
      `GEN` appears briefly, and tuning back below `30.000 MHz` shows `10M`.
- [ ] **TX, Menu, and popup clear (dummy load for TX):** Trigger a band toast,
      then key PTT briefly, open `F-LIST`, or hold `[F]` for Menu; confirm the
      toast disappears immediately and does not return afterward.
