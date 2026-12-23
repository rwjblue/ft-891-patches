# Profiles verification

## Radio test · 2026-12-23

Verified on a physical FT-891 (Dist 15 `072NWC6KEF`, Nallo_pro; see
[bench-2026-12-23.md](../../docs/bench-2026-12-23.md)): saving and loading
profiles switched Menu `11-09 SSB TX BPF` cleanly while preserving protected
global settings (`02-03 LCD DIMMER`, CAT settings).

Use MAIN 01-10 and unmodified PANEL 01-01. Install Key Bus 1.1,
Lifecycle Bus, Function Pages 1.0 and Profiles 1.0.

- Run `mise -E h8 run verify-all function-pages profiles`, then
  `mise -E h8 run test-acceptance function-pages profiles key-bus recommended_pack`
  with the stock archive and pinned community fixtures available.
- Tap F to MODS. Hold MULTI on PROFL through the hold threshold and release.
  Check that all four slots appear, the selected cell is inverted, and no slot
  or live setting changed. The old F + QMB chord must not open Profiles.
- Turn both ways through SSB, CW, FT8 and USR. Tap F to return to PROFL.
  Reopen, hold F to exit, and verify that inactivity and loss of RX also
  dismiss the picker. Check that a restart resets the cursor, not the slots.
- Save distinct CW and DATA-U setups with fresh MULTI holds. Recall with
  fresh taps after restart. Compare mode, power, keyer enable, speed, meter,
  mic/data routing and processor. Check CAT connectivity and ensure LCD contrast,
  beep level, calibration, SPLIT and the other VFO stay untouched.
- Compare FRAM before and after an empty or corrupt recall, a simultaneous
  key edge and an interrupted action. A saved profile on the old bar must
  still load from the new grid if its version 2 checksum is valid.
- Check the full stack for unchanged favorites, Shift preview, MULTI routing,
  soft-key assignments and watchdog timing. Browsing must never request TX.

Profile records still occupy FRAM 0x5810–0x5B5F. Reverting firmware does not
revert the stock settings written by a successful recall. See [rollback](README.md#upgrades-and-rollback).
