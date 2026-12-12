# Which patch changes what?

These are [simulator-tested prototypes](../README.md), not a list of
hardware approvals. Each guide describes the intended behavior and its
evidence. Try the [browser simulator](https://ft891.n1rwj.com/simulator.html)
with your own stock update before considering hardware. For patches already
bundled with the updater, see the [891flash catalog](https://github.com/fventuri/891flash/tree/main/patches).

## Hardware status

[2026-12-12 · MAIN build `0CC-000QW3` and exact file hashes](../docs/bench-2026-12-12.md):
stock PANEL and DSP, no TX. **No local bench card is complete.** Results
apply only to those digests, not to every build of the same version.

| Result | Scope |
| --- | --- |
| Partial | `key-bus` Shift preview and shortcuts; `menu-favorites` numbered assignment and recall; `softkey-pages` toggle and labels; `band-filters` CW DNR and WIDTH recall on 20/40 m across band changes and restart. |
| Suspected problem | `idle-multi`: beep and lost preview; no visible WDH response. Value changes unknown ([#70](https://github.com/rwjblue/ft-891-patches/issues/70)). |
| Known regression | Community `bandupdown` `885aa0c5…`: quick stepping worked but a two-second hold stepped up on release instead of opening MODE SELECT ([#73](https://github.com/rwjblue/ft-891-patches/issues/73)). |
| No functional test here | `data-wide-default` not exercised; `dual-tx-meter` and `voltmeter` MAIN only. |
| Not installed | `profiles`, `quick-tune`, `atas-tune`, `build-version`. |

## Get to a control faster

- [Key bus](key-bus/README.md) gives the **F** key a shift layer. Tap for
  F-LIST, hold briefly to preview shortcuts or hold for two seconds for Menu.
  The other shortcuts below use this common handler.
- [Favorites](menu-favorites/README.md) recalls three Menu or F-LIST items
  with **F + A/B/C**. [Soft-key pages](softkey-pages/README.md) uses
  **F + CLAR** to switch between two sets of soft keys. Choose pages **or**
  the community per-mode keys, not both.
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

## Stacking reference

Each ID links to its build spec; **test** links to its hardware checklist.
The byte counts are declared flash **cave** space (not in-place writes,
hooks or shared slots), MAIN scratch RAM and persistent FRAM. Zero cave
bytes doesn't mean zero firmware changes. A dash means no dependency or
conflict is declared, not that every combination has been tested.

<!-- catalog:start -->

| Patch | Board: cave bytes | RAM | FRAM | Requires | Conflicts |
| --- | --- | ---: | ---: | --- | --- |
| [`atas-tune`](atas-tune/patch.toml) · [test](atas-tune/bench-card.md) | MAIN: 1464 | 10 | 2 | key-bus | — |
| [`band-filters`](band-filters/patch.toml) · [test](band-filters/bench-card.md) | MAIN: 0 | 0 | 0 | — | ifshift_preserve |
| [`build-version`](build-version/patch.toml) · [test](build-version/bench-card.md) | MAIN: 376 | 0 | 0 | — | — |
| [`data-wide-default`](data-wide-default/patch.toml) · [test](data-wide-default/bench-card.md) | MAIN: 0 | 0 | 0 | — | — |
| [`dual-tx-meter`](dual-tx-meter/patch.toml) · [test](dual-tx-meter/bench-card.md) | MAIN: 148, PANEL: 200 | 0 | 0 | — | — |
| [`idle-multi`](idle-multi/patch.toml) · [test](idle-multi/bench-card.md) | MAIN: 1628 | 7 | 3 | key-bus | — |
| [`key-bus`](key-bus/patch.toml) · [test](key-bus/bench-card.md) | MAIN: 1012 | 1 | 0 | — | — |
| [`menu-favorites`](menu-favorites/patch.toml) · [test](menu-favorites/bench-card.md) | MAIN: 1444 | 6 | 4 | key-bus | — |
| [`profiles`](profiles/patch.toml) · [test](profiles/bench-card.md) | MAIN: 1660 | 7 | 848 | key-bus | — |
| [`quick-tune`](quick-tune/patch.toml) · [test](quick-tune/bench-card.md) | MAIN: 764 | 6 | 0 | key-bus | — |
| [`softkey-pages`](softkey-pages/patch.toml) · [test](softkey-pages/bench-card.md) | MAIN: 552 | 10 | 8 | key-bus | modekeys |

<!-- catalog:end -->
