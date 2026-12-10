# Patches

Original C and H8SX assembly patch sources live under `patches/<name>/`. Each patch carries its own `patch.toml`, host C unit tests (`test_host.c`), H8SX CPU simulator tests (`test_sim.s`), `README.md`, and hardware verification checklist (`bench-card.md`).

| Patch | Target | Cave / RAM / FRAM | Status | Issue |
| --- | --- | --- | --- | --- |
| [`ssb-bfo-shortcut`](ssb-bfo-shortcut/README.md) — `[F]` + `[CLAR]` jump to menu `11-07 SSB BFO` | MAIN `01-10` | `0x40000` (184 B) / 0 B / 0 B | `cpu` simulated (bench untested) | [#2](https://github.com/rwjblue/ft-891-patches/issues/2) |

- Looking for **ready-to-flash mods today**? Go to [`fventuri/891flash`](https://github.com/fventuri/891flash).
- Want to **browse or propose patch ideas**? Check the [wishlist issues](https://github.com/rwjblue/ft-891-patches/issues?q=is%3Aissue+is%3Aopen+label%3Awishlist).
- Want to understand how patches are built, simulated, and upstreamed? See [`ft-891-firmware-study/docs/patch-workflow.md`](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/patch-workflow.md).
