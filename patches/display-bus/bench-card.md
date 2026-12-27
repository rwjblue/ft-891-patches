# Display Bus 0.6 · simulator-tested MAIN provider

- Run `mise -E h8 run verify-all display-bus badge-bus menu-favorites` for placement,
  pointer range/alignment, callback order, and single stock-call checks.
- With the [local stock fixtures](../../CONTRIBUTING.md#dual-mcu-acceptance-tests-running-locally-requires-your-own-stock-firmware), run
  `mise -E h8 run test-acceptance display-bus badge-bus menu-favorites recommended_pack`.
  The provider alone should produce stock LCD and FRAM behavior. Check the
  Favorites center toast, threshold and expiry on stock PANEL, then alongside
  Profiles, Shift MULTI, Dual TX Meter and the pinned community stack.
- Check the installed displays against their own checklists. The empty bus has
  no control or hardware bench claim of its own.
