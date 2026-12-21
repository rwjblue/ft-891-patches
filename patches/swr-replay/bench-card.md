# SWR replay · simulator only

The synthetic session stays in RadioSim. The renderer is also shared by
[Manual SWR Plot](../swr-plot/README.md). Neither starts TX.

From the checkout root, run `mise -E h8 run verify-all swr-replay`.

- [Host test](test_host.c): record layout, rejected samples, invalid ranges,
  cursor bounds and discard at every sample count. Late samples and cursor
  changes are rejected until a fresh start. This is a host fixture, not firmware.
- [H8SX test](test_sim.s): call the renderer on synthetic records and check
  LCD bytes for PLT1 and PLT2, span and frequency digits, invalid-step
  fallback, RX rest and PAU labels, markers, gaps, tie order, unfinished and
  empty frames, edge cursors, register/stack balance and buffer guards.
- With the [local simulator prerequisites](../../CONTRIBUTING.md), run
  `mise -E h8 run test-acceptance --zip "$ZIP" swr-replay`. The
  [dual-MCU tests](test_acceptance.py) compare MAIN and PANEL images,
  boot, F-LIST navigation and restart against stock. At each checkpoint
  they check the LCD, FRAM contents and write count, TX LED and DSP TX state.
  This checks stock fallback when no tagged grid is present.
- Run [swr-sweep](../swr-sweep/test_acceptance.py) separately
  to check the AUT label, graph, cursor and return to MODS after an
  [automatic simulation](../../docs/main-buses.md#automatic-swr-sweep-in-radiosim).
  Never combine that subscriber with the synthetic replay session.
- Add the filter `test_swr_session` to run the interactive in-memory fixture.
  Check the progressing and completed PANEL record, LCD marker bytes,
  cursor motion, cancellation, dismissal and lease cleanup. Compare the
  scope span, frequencies and softkeys with stock, not the noise samples.
- The [session tests](../../tests/acceptance/test_swr_session.py) include
  separate images with a short lease, missing PANEL acknowledgements,
  a simulated lifecycle fault and a one-frame warning toast. Interrupt a
  partial trace and check that it stays discarded after recovery. In a
  normal replay sample the TX request bits, sequencer, both VFOs, offset
  and active frequency every simulated millisecond through dismissal.

- `mise -E h8 exec -- python -m tools.sweep_fixture` emits the linked
  simulator module for the study site. It needs no stock image and emits
  no patch JSON. Only the synthetic MAIN session is in the fixture. Check
  that the site supplies Key Bus, Lifecycle Bus, Scratch Bus and Function
  Pages and the PANEL renderer once from its bundle. Test SWEEP alone and with the catalog
  versions of Profiles and Quick Tune. Verify all selected entries appear
  once and F returns from the preview to MODS. Never include the synthetic
  replay in a radio image or build code.

For the separate [carrier stop and power floor experiment](../../docs/main-buses.md#swr-sweep-stop-experiment),
run the `test_swr_stop` filter with the pinned community patches. It uses
Quick Tune, not a transmitting version of SWEEP. The interrupt cases inject
a one-shot stop in memory and check for rekey. Never install the test probe.

The fault is a software cancellation request. The link test withholds
acknowledgements, not power or the forward display path. Neither models a
hardware fault detector or guarantees what a disconnected LCD would show.
No live acquisition, measurements or physical LCD timing tests.
