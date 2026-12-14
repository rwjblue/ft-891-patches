# Which patch changes what?

Each patch declares its SemVer version and test status in its `patch.toml`
(summarized in the [table below](#stacking-reference)). Try the
[browser simulator](https://ft891.n1rwj.com/simulator.html) with your own stock
update before flashing hardware. For patches already bundled with the updater,
see the [891flash catalog](https://github.com/fventuri/891flash/tree/main/patches).

## Versioning and hardware status

Local patches use SemVer (`MAJOR.MINOR.PATCH`) and key hardware test status to
`MAJOR.MINOR`:

- **Radio tested (`1.0.0`+):** flashed to a physical FT-891 and confirmed working
  in real use (TX patches require a dummy load / wattmeter or antenna check).
  Patch bumps (`1.0.0` → `1.0.1`) keep `Radio tested`; minor or major bumps
  reset to `Simulator tested` until re-verified on hardware.
- **Simulator tested (`0.Y.Z`):** passes dual-MCU `RadioSim` acceptance tests;
  not yet verified on a physical radio.
- **Known issue:** broken or flaky on hardware (for example `idle-multi`,
  [#70](https://github.com/rwjblue/ft-891-patches/issues/70)).

Session notes live in [2026-12-13](../docs/bench-2026-12-13.md) (`quick-tune`
and `menu-favorites` power rows) and [2026-12-12](../docs/bench-2026-12-12.md)
(MAIN-only `0CC-000QW3` and paired `0CC-000QC7`). Each patch's `bench-card.md`
is a thorough QA checklist for deeper verification and upstreaming.

## Get to a control faster

- [Key bus](key-bus/README.md) gives the **F** key a shift layer. Tap for
  F-LIST, hold briefly to preview shortcuts or hold for two seconds for Menu.
  The other shortcuts below use this common handler.
- [Favorites](menu-favorites/README.md) recalls three Menu or F-LIST items
  with **F + A/B/C**. Edit KEYER TYPE, global SSB BFO and all six HF and 50 MHz
  power settings (`16-01`–`16-06`) directly on RX.
  Turn MULTI to adjust and save. [Soft-key pages](softkey-pages/README.md) uses
  **F + CLAR** to switch between two sets of soft keys. **P1/P2** on the left
  shows the current page; **PG1/PG2** over CLAR previews the destination.
  In Menu browse, tap A/B/C, check the page and tap the same key again to
  assign a numbered item. A long hold still assigns the Shift favorite.
  Choose pages **or** the community per-mode keys, not both.
- [Idle MULTI](idle-multi/README.md) gives the knob two assignments, plain
  and with **F** held. [Profiles](profiles/README.md) opens four settings
  slots with **F + QMB**. A profile is not a full settings backup.

## Change what the radio remembers or shows

- [Band filters](band-filters/README.md) keeps filter and Clarifier settings
  across band changes and VFO swaps. Check XIT before transmitting and
  restore stock before service alignment. Don't combine with IF-SHIFT Preserve.
- [DATA wide default](data-wide-default/README.md) changes the normal DATA
  default from 500 to 3000 Hz without changing the 300 Hz narrow default.
- [Dual TX meters](dual-tx-meter/README.md) puts two readings on the display
  when transmitting. It changes **both MAIN and PANEL**.
- [Build version](build-version/README.md) lets a builder identify a mod
  selection on MAIN. Keep the manifest; a short code isn't a backup.

## Transmit and antenna experiments

- [Quick Tune](quick-tune/README.md) requests a timed CW tuning carrier with
  **F + A/B**. Test peak power and cancellation separately into a rated load.
- [ATAS tuning](atas-tune/README.md) changes motor control and lets you
  select a stop target with **F + V/M**. A virtual antenna cannot validate
  your installation. Follow the [separate bench prerequisites](../README.md#before-a-bench-trial).

## Separate MAIN experiment

[Buffered PANEL relay](panel-relay/README.md) changes only MAIN's PANEL
update-mode forwarding. Separate source here, outside the bench kit and
recommended stacks. [Study #244](https://github.com/rwjblue/ft-891-firmware-study/issues/244)
covers automatic inclusion in otherwise modified web MAIN builds. Simulator
evidence only, not qualification for full PANEL readback.

## Stacking reference

Each ID links to its build spec; **test** links to its hardware checklist.
The byte counts are declared flash **cave** space (not in-place writes,
hooks or shared slots), MAIN scratch RAM and persistent FRAM. Zero cave
bytes doesn't mean zero firmware changes. A dash means no dependency or
conflict is declared, not that every combination has been tested.

<!-- catalog:start -->

| Patch | Version | Status | Board: cave bytes | RAM | FRAM | Requires | Conflicts |
| --- | --- | --- | --- | ---: | ---: | --- | --- |
| [`atas-tune`](atas-tune/patch.toml) · [test](atas-tune/bench-card.md) | `0.2.0` | Simulator tested | MAIN: 1464 | 10 | 2 | key-bus | — |
| [`band-filters`](band-filters/patch.toml) · [test](band-filters/bench-card.md) | `1.0.0` | Radio tested | MAIN: 0 | 0 | 0 | — | ifshift_preserve |
| [`build-version`](build-version/patch.toml) · [test](build-version/bench-card.md) | `1.0.0` | Radio tested | MAIN: 376 | 0 | 0 | — | — |
| [`data-wide-default`](data-wide-default/patch.toml) · [test](data-wide-default/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 0 | 0 | 0 | — | — |
| [`dual-tx-meter`](dual-tx-meter/patch.toml) · [test](dual-tx-meter/bench-card.md) | `1.0.0` | Radio tested | MAIN: 148, PANEL: 200 | 0 | 0 | — | — |
| [`idle-multi`](idle-multi/patch.toml) · [test](idle-multi/bench-card.md) | `0.2.0` | Known issue | MAIN: 1628 | 7 | 3 | key-bus | — |
| [`key-bus`](key-bus/patch.toml) · [test](key-bus/bench-card.md) | `1.0.0` | Radio tested | MAIN: 1012 | 1 | 0 | — | — |
| [`menu-favorites`](menu-favorites/patch.toml) · [test](menu-favorites/bench-card.md) | `1.0.0` | Radio tested | MAIN: 2036 | 10 | 4 | key-bus | — |
| [`panel-relay`](panel-relay/patch.toml) · [test](panel-relay/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 258 | 0 | 0 | — | — |
| [`profiles`](profiles/patch.toml) · [test](profiles/bench-card.md) | `0.2.0` | Simulator tested | MAIN: 1660 | 7 | 848 | key-bus | — |
| [`quick-tune`](quick-tune/patch.toml) · [test](quick-tune/bench-card.md) | `1.0.0` | Radio tested | MAIN: 764 | 6 | 0 | key-bus | — |
| [`softkey-pages`](softkey-pages/patch.toml) · [test](softkey-pages/bench-card.md) | `1.0.0` | Radio tested | MAIN: 2304 | 41 | 32 | key-bus | modekeys |

<!-- catalog:end -->
