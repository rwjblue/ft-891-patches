# Function pages verification

## Radio test · 2026-12-23

Verified on a physical FT-891 (Dist 15 `072NWC6KEF`, Nallo_pro; see
[bench-2026-12-23.md](../../docs/bench-2026-12-23.md)): `MODS` grid and tool
dispatch (`PROFL`, `SWEEP`, `QTUNE`) exercised on real radio.

Do not install the synthetic test fixtures on a radio.

- Run `mise -E h8 run verify-all key-bus function-pages` with the study available.
- Supply your own verified stock archive via `FT891_STOCK_ZIP` and run
  `mise -E h8 run test-acceptance function-pages key-bus`. Check empty,
  sparse and full grids; compare cursor positions and FRAM writes. The
  fixtures are linked only into the in-memory image.
- Include the `test_swr_session` acceptance filter to exercise the SWEEP
  preview alongside PROFL. Back must release scratch before the next tool.
- Verify the [Profiles child grid](../profiles/bench-card.md) and the
  [Quick Tune RX handoff](../quick-tune/bench-card.md), cancellation and busy states.
  Cover simultaneous key edges, timeout in a held gesture, loss of RX and
  all stock popups. Recheck against community builds and physical allocation
  ledgers. No hardware or RF procedure is part of this prototype.

## 0.7 · panel assignments including Shift favorites & Shift MULTI (RadioSim only)

Use [the operator steps](README.md#assign-mods-or-a-tool-to-a-plain-key).
Run `mise -E h8 run test-acceptance function-pages -k InertShortcut` first,
then `mise -E h8 run test-acceptance dynamic-power function-pages softkey-pages menu-favorites shift-multi quick-tune swr-sweep`.

- Check `MODS -> PWR` binds to plain P1/P2 keys (long-hold A/B/C), Shift favorites (`F + A/B/C`), and Shift MULTI (`F + MULTI`), while non-eligible tools (`QTUNE`, `SWEEP`, `PROFL`, `PLOT`) ignore Shift chords on the grid and `BIND MODS: A B C` cancels cleanly on `F + A/B/C`.

- Check the inert last-slot probe, a hole, an unregistered or revoked code,
  a shifted registration and a renamed label. With no binding owner, verify
  the original grid. With no grid, verify N/A and stock replacement.
- Bind on P1 and P2. Check the visible destination, reboot, flip and replace
  with the original stock ID and a Menu row. PROFL and PLOT must be denied.
  Preserve Shift favorites and every unrelated record.
- Sample the sequencer, CW request, TX Bus and sweep arm during presses,
  chords, holds, cancellation, loss of RX and late release. Opening MODS on
  QTUNE must be inert. No selection on bind, redraw, boot or preview.
- Only then test a fresh QTUNE press, cancellation during the hold, denial,
  timeout and power lock. Check a single SWEEP pass, long-hold cancellation,
  abort and an occupied scratch lease, individually and stacked. No repeat
  unless explicitly requested with MULTI. No flashing or RF trial.
