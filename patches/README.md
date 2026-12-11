# Patches

Original C and H8SX assembly patch sources live under `patches/<name>/`. Each patch carries its own `patch.toml`, host C unit tests (`test_host.c`), H8SX CPU simulator tests (`test_sim.s`), `README.md`, and hardware verification checklist (`bench-card.md`).

| Patch | Target | Cave / RAM / FRAM | Status | Issues |
| --- | --- | --- | --- | --- |
| [`key-bus`](key-bus/README.md) — Shared 32-key dispatch bus (base patch for composable key/chord features) | MAIN `01-10` | `0x40000`–`0x4027f` slots + `0x40280` (432 B) / 0 B / 0 B | `cpu` simulated (bench untested) | — |
| [`menu-favorites`](menu-favorites/README.md) — 3 customizable Menu & F-LIST shortcuts (`[F]` + `[A]`/`[B]`/`[C]`, requires `key-bus`) | MAIN `01-10` | `0x40500` (804 B) / 6 B / 4 B | `cpu` simulated (bench untested) | [#2](https://github.com/rwjblue/ft-891-patches/issues/2), [#4](https://github.com/rwjblue/ft-891-patches/issues/4) |
| [`idle-multi`](idle-multi/README.md) — Two-dial idle & shifted (`[F]` + turn) MULTI knob (requires `key-bus`) | MAIN `01-10` | `0x40900` (1476 B) / 6 B / 3 B | `cpu` simulated (bench untested) | [#3](https://github.com/rwjblue/ft-891-patches/issues/3) |
| [`softkey-pages`](softkey-pages/README.md) — Two-page `[A]`/`[B]`/`[C]` soft-key toggle on `[F]` + `[CLAR]` (requires `key-bus`, conflicts `modekeys`) | MAIN `01-10` | `0x40f00` (476 B) / 10 B / 8 B | `cpu` simulated (bench untested) | [#1](https://github.com/rwjblue/ft-891-patches/issues/1) |
| [`dual-tx-meter`](dual-tx-meter/README.md) — Simultaneous dual TX meters on Page 4 (`PO`+`SWR`, `ALC`+`PO`, `COMP`+`ALC`, `ID`+`PO`; stacks with `voltmeter`) | MAIN `01-10` + PANEL `01-01` | MAIN `0x41100` (148 B), PANEL `0x10000` (200 B) / 0 B / 0 B | `cpu` simulated (bench untested) | [#5](https://github.com/rwjblue/ft-891-patches/issues/5) |

- Looking for **ready-to-flash mods today**? Go to [`fventuri/891flash`](https://github.com/fventuri/891flash).
- Want to **browse or propose patch ideas**? Check the [wishlist issues](https://github.com/rwjblue/ft-891-patches/issues?q=is%3Aissue+is%3Aopen+label%3Awishlist).
- Want to understand how patches are built, simulated, and upstreamed? See [`ft-891-firmware-study/docs/patch-workflow.md`](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/patch-workflow.md).
