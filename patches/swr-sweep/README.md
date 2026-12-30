# SWR Sweep · experimental bench candidate

![RadioSim FT-891 LCD showing a completed 41-point automatic SWR sweep plot with LOW and CUR markers](../../docs/screenshots/swr-sweep.png)

**SWEEP transmits automatically on 41 frequencies per pass.** This is
not a receive-only analyzer. Version 0.8.1 has been tested only in simulation;
its relay-held, RF-gate-blanked stepping requires physical oscilloscope
RF-envelope, spectrum-analyzer spur, and thermal verification on hardware.
Repeat can accumulate substantial transmit time despite the RX rests. Do
not leave SWEEP unattended or use it on-air. Never adjust or touch an
antenna during a sweep. See the [bench card](bench-card.md) for limits.

## Controls

- Open MODS with F and highlight SWEEP with MULTI. Click once for one
  left-to-right pass (RUN). Hold for about a second and release for repeat
  (RPT). A two-second hold cancels. Each pass returns to the exact starting
  frequency. **RPT with RX means a rest, not a stop.** The next pass
  starts automatically and clears the old trace.
- With [Function Pages 1.1+ hotkeys](../function-pages/README.md#assign-mods-or-a-tool-to-any-hotkey),
  bind **SWEEP** to plain `A`/`B`/`C` (hold a letter on SWEEP), Shift favorite
  `F + A/B/C`, or Shift MULTI `F + push MULTI`. After exiting, press the bound
  hotkey on RX for **one pass** (releasing all keys within about one second;
  `F + turn MULTI` is a safe no-op). Only `MULTI` inside `MODS` can repeat.
- Click MULTI during a pass or its RX rest to stop and freeze the readings.
  Turn MULTI on the frozen graph (AUT for a complete pass, PAU for a
  partial pass) to inspect. Click for a new pass or hold and release for
  repeat. Tap F to return to MODS or hold F to close. Review has no timeout.
- A competing input, loss of RX or PANEL, warning, timeout or reset aborts
  repeat. It does not restart on its own. A separate stock TX source can keep
  the radio transmitting at a temporary frequency. The patch waits for RX
  before restoring and will not undo a separate VFO frequency change.

## Where will it sweep?

Use the active simplex VFO (A or B) in SSB, CW, AM, FM, RTTY or DATA.
SWEEP checks the exact starting frequency against both the radio's own
TX ranges and these bench limits. The lower boundary is included for
starting, the upper boundary is excluded. The radio can narrow a range,
never widen it. No 60 m (channels and special rules), general coverage,
SPLIT or clarifier. These are **not** operating permissions.

| Band | Bench range (MHz) | Band | Bench range (MHz) |
| --- | --- | --- | --- |
| 160 m | 1.800–2.000 | 17 m | 18.068–18.168 |
| 80 m | 3.500–4.000 | 15 m | 21.000–21.450 |
| 40 m | 7.000–7.300 | 12 m | 24.890–24.990 |
| 30 m | 10.100–10.150 | 10 m | 28.000–29.700 |
| 20 m | 14.000–14.350 | 6 m | 50.000–54.000 |

SWEEP keeps 41 points at least 1 kHz inside both boundaries. It centers
on the nearest whole kHz and picks the widest span that fits: 200, 160,
120, 80 or 40 kHz (5, 4, 3, 2 or 1 kHz per step). Only if even 40 kHz
won't center does it move that window inward. CUR starts at the point
nearest the rounded dial frequency. The radio returns to the exact Hz.

For example, on a unit covering the full ranges above, 14.200 MHz keeps
14.100–14.300, 14.050 gets 14.010–14.090 and 7.000 gets 7.001–7.041.
At 10.105 MHz the graph covers 10.101–10.141 with CUR four steps in.

## If it won't start

On a refusal screen press MULTI or tap F to go back, not to transmit.

- **NO SWEEP RANGE**: the starting frequency is outside the supported
  ranges or the continuous segment is too narrow for 41 guarded points.
- **USE SIMPLEX VFO**: select a normal VFO with SPLIT and clarifier off.
  The effective RX and TX frequencies must both match it.
- **CHECK SWR CAL**: the selected detector correction is unavailable or
  invalid. Stop here. Don't substitute simulator values on a radio.
- **SWEEP BUSY**: another tool owns the shared scratch workspace.
  Finish the other operation first.

If a genuine hardware or safety fault aborts a pass in progress, SWEEP
restores RX and the starting frequency, releases its lease, and shows a
centered notice with `[BACK]` (pressing `MULTI` or `F` returns to `MODS`
without restarting TX):

- **DETECTOR CLIP**: the reflected ADC hit full scale (`255`) during a point.
- **PLL UNLOCKED**: raw PLL lock (`io_porti` bit 0) or the hardware PLL alarm
  (`swr_display_flags` bit 6) tripped.
- **CHECK SWR CAL**: the band detector scale became invalid mid-pass.
- **SWEEP ABORTED**: TX Bus or pass/step watchdog stopped the sweep without a
  competing user input.

Stock warnings or competing inputs take priority. A beep or silent return to
RX without a graph can still mean a deliberate cancel, release timeout,
competing PTT/key, or lost PANEL link. Do not assume that no RF was produced.

## Stepping and RF blanking

Within a single RF hardware segment (constant TX LPF, VCO band, PA band group,
and TX power calibration index — true across every supported HF and 6 m band),
SWEEP closes the mechanical TX/RX relay (`io_phdr` bit 1) **once** at pass start
and opens it **once** at pass end instead of cycling the relay 41 times. Between
every frequency step, TX Bus 0.8.1 blanks the RF carrier gate (`io_phdr` bit 2)
via stock's carrier-blanking path (`cw_spot_flags` bit 6 + blanking timer),
waits for confirmed `io_phdr` bit 2 == 0 and PANEL ACK before updating the VFO,
holds RF blanked through `vfo_frequency_synth_task` and a 20 ms settle window,
re-checks RF hardware segment invariance, raw active-low PLL lock (`io_porti`
bit 0), and stock TX band limits, and only then unblanks RF for the next point.
If a segment index ever changes across a step, SWEEP drops to confirmed full RX
rather than unblanking across a boundary. Repeat mode still performs confirmed
full RX teardown (both relay and RF gate clear) during every 150-pulse RX rest.

**Simulator-tested only.** Relay-held RF-gate-blanked stepping has NOT been
measured on physical hardware and requires oscilloscope RF-envelope,
spectrum-analyzer spur, and PA thermal verification before on-air use.

## Reading the graph

Compare only complete passes. LOW is the lowest valid indication, not a
calibrated resonance measurement. After observing the gate, each point skips
three ticks (~30 ms) to settle and samples five ticks (~50 ms, ~80 ms nominal
point dwell). A point is accepted when at least three consecutive settled floor
readings stay within a 1-tenth span (`max - min <= 1`), tolerating normal 5 W
±1 LSB ADC jitter without fabricating unstable points. Wild swings, drifting
ramps, weak forward (`< 10`), clipped forward (`255`) and zero reflected
(`R == 0`, indistinguishable from the detector floor or an open reflected path
so it never fabricates a `LOW = 1.0` minimum) still leave gaps (`---`). If the
reflected detector hits full scale (`255`) during a point, SWEEP stops and
discards the trace even during settling rather than treating it as a gap.

Displayed tenths use floor truncation across the full `1.0`–`9.9` range
(`SWR Plot Display` auto-scales to `1–3`, `1–5`, or `1–11`). Off-resonance
points above `3.0:1` — including `>= 5.0:1` where stock sets `swr_display_flags`
bits 3–4 — are plotted rather than aborting the pass, and valid unclipped
overrange readings (`> 9.9:1`, `SWR_HIGH`) clamp cleanly to `9.9`. Because
SWEEP transmits at a 5 W cap, the directional-coupler diode detectors operate
lower on their transfer curve with coarser ADC quantization than during
higher-power CW or SSB transmit; displayed 5 W sweep tenths can still read a
few tenths higher than the stock CW SWR bar at higher power. On the plot, the
upward triangle (`▲`) below the trace pairs with **`▲LOW`** on the bottom-left
(lowest valid indication), while the downward triangle (`▼`) above the trace,
vertical dotted line, and curve dot pair with the inverted **`[▼CUR]`** readout
on the bottom-right (inspected/dial frequency). The top-right header reflects
live Menu `16-15 TUNER SELECT` and detected FC-50 state: **`ATAS`** when
`16-15 = ATAS`, **`TNR OFF`** when `OFF`/`LAMP`, **`TNR BYP`** or **`TNR IN`**
for a detected FC-50, and **`TNR ?`** only when an external tuner state is
unverified. SWEEP issues no tuner or antenna commands.

Factory checks still apply to each point. The 5 W limit is a setting,
not a measured peak. See [measurement and stopping limits](../../docs/main-buses.md#automatic-swr-sweep-in-radiosim).

A dial turn, band change or CW mode change can leave a VFO save pending.
On the opening press, SWEEP lets stock MAIN flush pending VFO saves at the
original frequency before any pass (saving the inactive VFO first if both
VFOs need a full-record save so neither record is lost). It never asks to
save a sweep point. A new pending save interrupts the pass.

## Build

Pair MAIN 01-10 with PANEL 01-01. Include Key Bus, Lifecycle Bus, Scratch
Bus, Function Pages, TX Bus, SWR Meter and SWR Plot Display 0.5. Quick Tune
is optional. Never combine with a synthetic subscriber or overlay older
provider versions.

MAIN uses 4,592 bytes at 0x4BE00, four dispatch pointers and one display
builder hook at 0x021FFC. It reserves 52 bytes across unused RAM gaps
listed in [the manifest](patch.toml) and leases 64 bytes during acquisition.
The frozen graph uses private RAM, not FRAM. No saved scan or auto-resume.
