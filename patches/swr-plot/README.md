# Manual SWR Plot · simulator tested only

![RadioSim FT-891 LCD showing manual SWR plot with MAN header, recorded points, LOW and CUR readouts](../../docs/screenshots/swr-plot.png)

**PLOT never keys the radio or changes frequency.** It records indicated SWR
from transmissions you make independently. It isn't an analyzer, an automatic
scan or a check of where you may transmit. No hardware measurements yet.

1. Choose a center frequency. Open **F → MODS → PLOT** and press MULTI — or
   bind **PLOT** to plain `A`/`B`/`C`, `F + A/B/C`, or `F + push MULTI` with
   Function Pages 1.1+ to open the plot preview directly.
   This starts a five-minute recording window. The empty plot shows the
   cursor frequency. The center is the RX display frequency rounded to the
   nearest 1 kHz. There are 41 slots, 5 kHz apart, from −100 to +100 kHz.
2. Tap MULTI to return to normal operation. Recording continues. Only a
   stable transmission at an **exact slot frequency** can fill a point.
   The radio's effective TX frequency counts, not the RX dial. The displayed
   span is not a transmit band. No particular transmit method is required.
   Quick Tune is optional and still requests TX immediately when selected.
3. Reopen PLOT to review. **MAN** distinguishes it from synthetic SWEEP.
   **▲LOW** (paired with the upward triangle below the trace) is the lowest
   recorded indication, not a final minimum or a claim of resonance. Turn MULTI
   to inspect **[▼CUR]** (paired with the downward triangle above the trace and
   dotted cursor line) without tuning. Dashes and gaps mean missing or rejected
   readings. The top-right header reflects live Menu `16-15 TUNER SELECT` and
   detected FC-50 state (**ATAS**, **TNR OFF**, **TNR BYP**, **TNR IN**, or
   **TNR ?** when external state is unverified).
4. **Hold MULTI inside the plot** to clear and stop. Reopen to recenter.
   Leaving the page normally doesn't reset the recording window. It expires
   after 30,000 foreground 10 ms pulses. Restart or global cleanup discards
   the record. PLOT and the simulator SWEEP preview share one workspace;
   clear PLOT first if SWEEP is busy.

## Limits

MAIN samples the stock forward and reflected detector bytes after the normal
scheduler. At a stable on-grid TX gate, skip three full slow ticks after
entry, then require three consecutive equal rounded-up tenths. Keep the
first such indication until the gate drops or the frequency changes. A new
attempt reaching the sampling window replaces the old point, including with
a gap. There is no smoothing across frequencies. Very brief signals may
leave no point. Changing antenna or tuner settings? Clear the plot first.

The [ratio helper](../swr-meter/README.md) uses the stock band's Q7 scale.
Reject missing/erased scale, weak or full-scale input, zero reflection
(which can also mean detector floor), over-range results, SWR/PLL warnings,
active tuners and alignment. Repetition is only a stability filter. It cannot
prove detector accuracy, independent conversion timing or absence of foldback.
Don't use LOW to make protection or power decisions. See [#101](https://github.com/rwjblue/ft-891-patches/issues/101).

## Stack

MAIN 01-10 and PANEL 01-01 are both required. Use the matched set built
from stock. MAIN uses 854 bytes at 0x4B000, Function Pages tool 2, Lifecycle
slot 5, a four-byte token at 0xFF9054 and 52 leased bytes (owner 4). No FRAM,
accessory commands or TX hooks. [PANEL](../swr-replay/README.md) uses a
PLT1 frame with a lower-edge kHz word and the 44-byte trace. No synthetic
samples are in the installable patches. See [verification](bench-card.md).
