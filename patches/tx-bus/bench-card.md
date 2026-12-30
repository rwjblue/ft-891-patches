# TX Bus 0.9.0 · simulator only

No independent hardware trial. The Quick Tune 1.0 evidence does not cover
these hooks. Don't flash the provider by itself or overlay it on an old build.

- Run `mise -E h8 run verify-all tx-bus quick-tune swr-sweep`. Check unknown owners,
  busy rejection, cancellation, timeout (including relay-held Sweep pass,
  per-point RF burst, and blanked step caps plus raw `io_porti` bit 0 PLL-lock
  abort) and the power lock through teardown (requiring both `io_phdr` bit 1
  relay and bit 2 RF gate clear). Check that only Quick Tune reads live ticks
  and recent stops, that power cycling clears feedback, and that a Sweep
  request exposes none.
- With [local fixtures](../../CONTRIBUTING.md), run
  `mise -E h8 run test-acceptance tx-bus quick-tune swr-sweep test_swr_stop test_recommended_pack`.
  Compare idle RX and stock PTT without a client, then exercise the
  [Quick Tune checks](../quick-tune/bench-card.md) with the client.
- Held PTT may keep the radio in TX after cancellation. Check the power
  configured ceiling survives. Check that Sweep still uses 5 W after a 10 W tune. Never infer RX from an expired request. Don't ship the
  interrupt test fixture. Sweep must wait for RX, not just cancellation.
