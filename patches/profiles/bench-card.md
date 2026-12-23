# Profiles verification

## Radio test · 2026-12-23 (`1.0.0`)

Verified `1.0.0` on a physical FT-891 (Dist 15 `072NWC6KEF`, Nallo_pro; see
[bench-2026-12-23.md](../../docs/bench-2026-12-23.md)): saving and loading
profiles switched Menu `11-09 SSB TX BPF` cleanly while preserving protected
global settings. `1.1.0` moves `02-02 KEY BACKLIT`, `02-03 LCD DIMMER`, and
`02-04 TX/BUSY LED` to profile-local while keeping `02-01 LCD CONTRAST` global
(simulator tested; awaiting `1.1` radio check).

Use MAIN 01-10 and unmodified PANEL 01-01. Install Key Bus 1.1,
Lifecycle Bus, Function Pages 1.0 and Profiles 1.1.

- Run `mise -E h8 run verify-all function-pages profiles`, then
  `mise -E h8 run test-acceptance function-pages profiles key-bus recommended_pack`
  with the stock archive and pinned community fixtures available.
- Tap F to MODS. Hold MULTI on PROFL through the hold threshold and release.
  Check that all four slots appear, the selected cell is inverted, and no slot
  or live setting changed. The old F + QMB chord must not open Profiles.
- Turn both ways through SSB, CW, FT8 and USR. Tap F to return to PROFL.
  Reopen, hold F to exit, and verify that inactivity and loss of RX also
  dismiss the picker. Check that a restart resets the cursor, not the slots.
- Save distinct CW and DATA-U setups (including distinct Day/Night `02-02`
  key backlight, `02-03` LCD dimmer, and `02-04` TX/BUSY LED levels) with fresh
  MULTI holds. Change `02-01` LCD contrast, then recall with fresh taps before
  and after restart. Compare mode, power, keyer enable, speed, meter, mic/data
  routing, processor, and live backlight/LCD/LED brightness. Check CAT
  connectivity and ensure `02-01` LCD contrast, beep level, calibration, SPLIT
  and the other VFO stay untouched.
- Compare FRAM before and after an empty or corrupt recall, a simultaneous
  key edge and an interrupted action. A saved profile on the old bar must
  still load from the new grid if its version 2 checksum is valid.
- Check the full stack for unchanged favorites, Shift preview, MULTI routing,
  soft-key assignments and watchdog timing. Browsing must never request TX.

Profile records still occupy FRAM 0x5810–0x5B5F. Reverting firmware does not
revert the stock settings written by a successful recall. See [rollback](README.md#upgrades-and-rollback).
