# Momentary Band Badge (`band-badge`) — bench verification checklist

Receive-only verification checklist for physical FT-891 hardware (no TX
required except the optional PTT-clear check into a dummy load).

## Prerequisites

- Flash MAIN with `lifecycle-bus`, `display-bus` (0.2+), `badge-bus` (0.2+),
  `band-badge`, and (for the primary flow) `bandupdown` 1.1.
- Confirm Menu `18-01 MAIN` shows the expected build code and VFO-A starts on a
  normal ham band.

## Checks

- [ ] **Cold boot silent:** Power on the radio; confirm no band badge flashes
      at startup.
- [ ] **One-press `[BAND]` / `[FAST]`+`[BAND]`:** Tap `[BAND]` across all 13
      slots (`160`, `80M`, `60M`, `40M`, `30M`, `20M`, `17M`, `15M`, `12M`,
      `10M`, `6M`, `MW`, `GEN`) and step back down with `[FAST]`+`[BAND]`.
      Confirm each label appears cleanly in a free side-badge slot without
      covering stock badges, `voltmeter`, or `P1/P2`.
- [ ] **Expiry on stationary screen:** Stop tapping and leave the dial still.
      Confirm the badge disappears cleanly after ~2 seconds with no stray
      pixels.
- [ ] **Rapid stepping:** Tap `[BAND]` twice within 1 second; confirm the label
      updates immediately and holds ~2 seconds from the second tap.
- [ ] **VFO boundary crossing:** Tune across `30.000 MHz` from 10 m; confirm
      `GEN` appears briefly, and tuning back below `30.000 MHz` shows `10M`.
- [ ] **TX clear (dummy load):** Trigger a band badge, key PTT briefly; confirm
      the badge disappears immediately on TX and does not return on unkey.
- [ ] **Stock `BAND SELECT` suppression (optional, without `bandupdown`):**
      Tap `[BAND]`, pick another band from the stock grid, and confirm no
      redundant badge appears after the grid closes.
