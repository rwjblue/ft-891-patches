# SWR Sweep · verification

**Version 0.8.0 has no hardware results.** Do not use it on-air. SWEEP
changes frequency and requests TX automatically on release of MULTI, holding
the TX/RX relay closed across in-band points while blanking the RF carrier
gate (`io_phdr` bit 2) during every frequency step. Repeat does not stop
after three passes: the RX rests do not establish a safe duty cycle or
guarantee cooling. Never leave a sweep unattended or adjust an antenna while
active. Synthetic detector inputs are for simulator tests only.

## Reproducible simulator checks

With the [local prerequisites](../../CONTRIBUTING.md), run:

- `mise -E h8 run verify-all tx-bus quick-tune swr-sweep swr-meter swr-replay`
- `mise -E h8 run test-acceptance swr-sweep tx-bus quick-tune test_swr_stop`

Check all ten [supported bands](README.md#where-will-it-sweep), all five
spacings, the 41 actual gate frequencies, single TX/RX relay cycle per pass
(`io_phdr` bit 1 rises once and falls once while `io_phdr` bit 2 drops to 0
before every frequency step), segment-boundary full-RX fallback, raw `io_porti`
bit 0 PLL-unlock abort, dual TX Bus watchdogs (25-pulse per-point burst +
750-pulse pass ceiling), LOW/CUR labels and exact VFO restoration. Compare 7.150 MHz on full and narrower regional tables.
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
full-scale reflected input (`255`) stops and discards the trace in single-pass
and repeat, even if it clears before the settled sample window, and surfaces the
centered `DETECTOR CLIP` notice (and `PLL UNLOCKED` / `SWEEP ABORTED` for
PLL-unlock and watchdog stops) rather than silently vanishing. Check that
high-SWR off-resonance points (`3.0`–`9.9:1`, including `>= 5.0:1` with stock
`swr_display_flags` bits 3–4 set, and unclipped `> 9.9:1` clamped to `9.9`) plot
cleanly on the auto-scaled graph without aborting, while ±1 LSB 5 W ADC jitter
toggling adjacent tenths completes without spurious gaps and wild swings,
drifting ramps, weak forward and zero reflected still leave gaps. Verify
ordinary PTT and Quick Tune after the sweep. Never infer continuous RF
timing from sampled simulator flags.

## Separate physical qualification

- Require a correctly matched MAIN/PANEL build, backup and recovery plan,
  an isolated shielded RF setup, a suitably rated 50 Ω dummy load and
  time-resolved power measurement. No antenna, accessory, amplifier,
  external key or CAT controller. Confirm a clear, legal test setup first.
- Establish RX controls, displays and ordinary behavior before any TX test.
  Qualify each band and regional profile separately. Start with one pass:
  verify actual frequency at both ends and every step, peak power, dwell,
  RF-gate blanking between points, stop response, return to the exact initial
  frequency and absence of unexpected restart. Stop on any unexplained result.
  Specifically verify on physical test equipment before any on-air use:
  - **Oscilloscope RF-envelope check:** measure PA RF decay time after
    `io_phdr` bit 2 clears while `io_phdr` bit 1 remains held, confirming
    clean CW-shaped key-off/key-on and negligible residual carrier/LO leak
    while blanked across every step.
  - **Spectrum-analyzer spur check:** verify no out-of-band spurs or phase
    transients across all 41 steps, especially across 14-bit AD9834 rollovers
    and 10 m / 6 m 1st-LO PLL divider `N` steps.
  - **SWR accuracy & raw PLL-lock check:** verify 20 ms blanked settle + 30 ms
    post-key-up settle matches an independent analyzer without gaps or ALC
    hysteresis, and confirm `io_porti` bit 0 polarity/noise margin during DDS
    writes.
  - **PA thermal check:** measure PA heatsink temperature across single-pass
    and supervised multi-pass `RPT` sweeps into a ~2.5:1 mismatched dummy load
    (do not test repeat until single-pass behavior and thermal limits are
    verified; RX rests do not establish a safe thermal duty cycle).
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
