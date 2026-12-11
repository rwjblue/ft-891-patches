# Patches

Original C and H8SX assembly patch sources live under `patches/<name>/`. Each patch carries its own `patch.toml`, host C unit tests (`test_host.c`), H8SX CPU simulator tests (`test_sim.s`), `README.md`, and hardware verification checklist (`bench-card.md`).

| Patch | Target | Cave / RAM / FRAM | Status | Issues |
| --- | --- | --- | --- | --- |
| [`key-bus`](key-bus/README.md) — Shared 32-key dispatch bus, 2 s `[F]` Menu hold, and live 250 ms `[F]`-Shift preview | MAIN `01-10` | `0x40000`–`0x4029f` slots + `0x402a0` (828 B) / 1 B / 0 B | `cpu` simulated (bench untested) | — |
| [`menu-favorites`](menu-favorites/README.md) — 3 customizable Menu & F-LIST shortcuts (`[F]` + `[A]`/`[B]`/`[C]`, live inverted Shift labels, requires `key-bus`) | MAIN `01-10` | `0x40600` (1444 B) / 6 B / 4 B | `cpu` simulated (bench untested) | [#2](https://github.com/rwjblue/ft-891-patches/issues/2), [#4](https://github.com/rwjblue/ft-891-patches/issues/4) |
| [`softkey-pages`](softkey-pages/README.md) — Two-page `[A]`/`[B]`/`[C]` soft-key toggle on `[F]` + `[CLAR]` (`PG1`/`PG2` Shift preview, requires `key-bus`, conflicts `modekeys`) | MAIN `01-10` | `0x40d00` (536 B) / 10 B / 8 B | `cpu` simulated (bench untested) | [#1](https://github.com/rwjblue/ft-891-patches/issues/1) |
| [`dual-tx-meter`](dual-tx-meter/README.md) — Simultaneous dual TX meters on Page 4 (`PO`+`SWR`, `ALC`+`PO`, `COMP`+`ALC`, `ID`+`PO`; stacks with `voltmeter`) | MAIN `01-10` + PANEL `01-01` | MAIN `0x41100` (148 B), PANEL `0x10000` (200 B) / 0 B / 0 B | `cpu` simulated (bench untested) | [#5](https://github.com/rwjblue/ft-891-patches/issues/5) |
| [`idle-multi`](idle-multi/README.md) — Two-dial idle & shifted (`[F]` + turn) MULTI knob (`MLT:` Shift preview, requires `key-bus`) | MAIN `01-10` | `0x41200` (1628 B) / 6 B / 3 B | `cpu` simulated (bench untested) | [#3](https://github.com/rwjblue/ft-891-patches/issues/3) |
| [`band-filters`](band-filters/README.md) — Preserve all 6 modes' filters, DNR, APF & Clarifier per band & VFO across band changes and `[A/B]` swaps (conflicts `ifshift-preserve`) | MAIN `01-10` | 2 B in-place (`0x324a`) / 0 B / 0 B | `cpu` simulated (bench untested) | [#6](https://github.com/rwjblue/ft-891-patches/issues/6) |

- Looking for **ready-to-flash mods today**? Go to [`fventuri/891flash`](https://github.com/fventuri/891flash).
- Want to **browse or propose patch ideas**? Check the [wishlist issues](https://github.com/rwjblue/ft-891-patches/issues?q=is%3Aissue+is%3Aopen+label%3Awishlist).
- Want to understand how patches are built, simulated, and upstreamed? See [`ft-891-firmware-study/docs/patch-workflow.md`](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/patch-workflow.md).
