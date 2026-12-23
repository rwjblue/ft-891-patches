# SWR Sweep · verification

**Version 0.5.2 has no hardware results.** Do not use it on-air. SWEEP
changes frequency and requests TX automatically on release of MULTI.
Repeat does not stop after three passes: the RX rests do not establish a
safe duty cycle or guarantee cooling. Never leave a sweep unattended or
adjust an antenna while active. Synthetic detector inputs are for
simulator tests only.

## Reproducible simulator checks

With the [local prerequisites](../../CONTRIBUTING.md), run:

- `mise -E h8 run verify-all tx-bus quick-tune swr-sweep swr-meter swr-replay`
- `mise -E h8 run test-acceptance swr-sweep tx-bus quick-tune test_swr_stop`

Check all ten [supported bands](README.md#where-will-it-sweep), all five
spacings, the 41 actual gate frequencies, LOW/CUR labels and exact VFO
restoration. Compare 7.150 MHz on full and narrower regional tables.
Include both edge shifts, a non-kHz start, a narrow repeat and a pause
interrupted by PTT. Check that denied starts show the right reason with
`[BACK]` centered in the 3-cell notice row and BACK never starts a pass,
including 60 m with broad stock limits. Include ordinary dial steps, a
front-panel CW → LSB change, both simplex VFOs, dual full-record dirty VFO
saves (both VFOs persisted cleanly without `SWEEP BUSY`), consecutive passes
(exit via `F`, direct `MULTI` restart, pause, and abort), and the supported
mode families. Check that a pending save records only the
starting frequency and a simulated mid-pass reset returns to it. Repeat
past three passes and past the former whole-session lease, verifying
new tokens only after RX rest at the original frequency. Check pause,
cursor, explicit restart, F exit, busy scratch, release timeout, competing
keys and PTT, lost PANEL ready, lease expiry, generation exhaustion,
reset, power targets, accessory state and FRAM write count. Check that
full-scale reflected input stops and discards the trace in single-pass
and repeat, even if it clears before the settled sample window. Check that
±1 LSB 5 W ADC jitter toggling adjacent tenths completes without spurious
gaps, while wild swings, drifting ramps, weak forward and zero reflected
still leave gaps, displayed readings use floor truncation, and ceiling
`>= 3.0` (including 2.92:1) still aborts conservatively. Verify
ordinary PTT and Quick Tune after the sweep. Never infer continuous RF
timing from sampled simulator flags.

## Separate physical qualification

- Require a correctly matched MAIN/PANEL build, backup and recovery plan,
  an isolated shielded RF setup, a suitably rated 50 Ω dummy load and
  time-resolved power measurement. No antenna, accessory, amplifier,
  external key or CAT controller. Confirm a clear, legal test setup first.
- Establish RX controls, displays and ordinary behavior before any TX test.
  Qualify each band and regional profile separately. Start with one pass:
  verify actual frequency at both ends and every step, peak power, dwell, RX
  between points, stop response, return to the exact initial frequency and
  absence of unexpected restart. Stop on any unexplained result. Do not
  test repeat until single-pass behavior and thermal limits are verified.
  During any separately authorized repeat test, supervise every pass and
  verify actual cumulative TX duty and stock thermal behavior; neither is
  qualified by the simulator.
- Compare known loads against an independent analyzer at the same reference
  plane and frequencies, and compare 5 W SWEEP readings against the stock CW
  SWR bar at both 5 W and normal operating power (diode-detector low-power
  curvature and coarse 5 W ADC quantization can still leave a small positive
  offset vs higher-power transmit). Disconnect the analyzer before applying TX
  power. Check for detector floor, settling, spurious gaps on ~1.3 and ~2.1
  loads, missing points and repeated minima. Never connect the transmitter
  output to a RigExpert analyzer.
- Document versions, setup and measurements separately from simulation.
  Do not infer authorization to radiate from an accepted stock band check.
