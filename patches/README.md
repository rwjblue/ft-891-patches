# Patches

Original C and H8SX assembly patch sources live under `patches/<name>/`. Each patch directory is self-contained with its own `patch.toml`, standalone `README.md`, host C unit tests (`test_host.c`), H8SX CPU simulator tests (`test_sim.s`), and hardware verification checklist (`bench-card.md`).

| Patch | Target | Cave / RAM / FRAM | Requires / Conflicts | Status |
| --- | --- | --- | --- | --- |
| [`key-bus`](key-bus/README.md) — Shared 32-key dispatch bus, 2 s `[F]` Menu hold, live 250 ms `[F]`-Shift preview, and modal key hooks | MAIN `01-10` | `0x40000`–`0x402AF` slots + `0x41900` (1012 B) / 1 B / 0 B | — | `cpu` simulated (bench untested) |
| [`menu-favorites`](menu-favorites/README.md) — 3 customizable Menu & F-LIST shortcuts (`[F]` + `[A]`/`[B]`/`[C]`) with live inverted Shift labels | MAIN `01-10` | `0x40600` (1444 B) / 6 B / 4 B | Requires `key-bus` | `cpu` simulated (bench untested) |
| [`softkey-pages`](softkey-pages/README.md) — Two-page `[A]`/`[B]`/`[C]` soft-key toggle on `[F]` + `[CLAR]` (`PG1`/`PG2` Shift preview) | MAIN `01-10` | `0x40D00` (552 B) / 10 B / 8 B | Requires `key-bus`; conflicts `modekeys` | `cpu` simulated (bench untested) |
| [`dual-tx-meter`](dual-tx-meter/README.md) — Simultaneous dual TX meters on Page 4 (`PO`+`SWR`, `ALC`+`PO`, `COMP`+`ALC`, `ID`+`PO`; stacks with `voltmeter`) | MAIN `01-10` + PANEL `01-01` | MAIN `0x41100` (148 B), PANEL `0x10000` (200 B) / 0 B / 0 B | — | `cpu` simulated (bench untested) |
| [`idle-multi`](idle-multi/README.md) — Two-dial idle & shifted (`[F]` + turn) MULTI knob with live toasts and `MLT:` Shift preview | MAIN `01-10` | `0x41200` (1628 B) / 6 B / 3 B | Requires `key-bus` | `cpu` simulated (bench untested) |
| [`band-filters`](band-filters/README.md) — Preserve all 6 modes' filters, DNR, APF & Clarifier per band & VFO across band changes and `[A/B]` swaps | MAIN `01-10` | 2 B in-place (`0x324A`) / 0 B / 0 B | Conflicts `ifshift_preserve`; restore stock before Service Alignment | `cpu` simulated (bench untested) |
| [`data-wide-default`](data-wide-default/README.md) — Default `DATA-U` / `DATA-L` IF filter width to 3000 Hz instead of 500 Hz (keeps `NAR` at 300 Hz) | MAIN `01-10` | 5 × 1 B in-place / 0 B / 0 B | — | `cpu` simulated (bench untested) |
| [`profiles`](profiles/README.md) — 4 user-recordable operating profiles (`P1:SSB`, `P2:CW`, `P3:FT8`, `P4:USR`) on `[F]` + `[QMB]` | MAIN `01-10` | `0x41E00` (1720 B) / 18 B / 848 B | Requires `key-bus` | `cpu` simulated (bench untested) |
| [`quick-tune`](quick-tune/README.md) — One-button `[F]` + `[A/B]` 5 W CW tune carrier with live SWR, 10 s auto-stop, and instant safety aborts | MAIN `01-10` | `0x42500` (764 B) / 6 B / 0 B | Requires `key-bus` | `cpu` simulated (bench untested) |
| [`atas-tune`](atas-tune/README.md) — Smart ATAS-120A tuning: `< 2.8:1` coarse capture, pulsed 40 m soft-landing + 1-tap reverse step-back, and `[F]` + `[V/M]` SWR target (`1.5`/`1.8`/`2.0`/`MIN`/`1.3:1`) | MAIN `01-10` | `0x42900` (1464 B) / 10 B / 2 B | Requires `key-bus` | `cpu` simulated (bench untested) |
| [`build-version`](build-version/README.md) — On-radio build identity in Menu `18-01 MAIN` (`DDD-MMMMMM`), power-on `0x71` Version Info (`MAIN:DDD-MMMMMM+SSSS`), and read-only CAT `VS;` | MAIN `01-10` | `0x43000` (160 B slots) + `0x430A0` (216 B code) / 0 B / 0 B | — | `cpu` simulated (bench untested) |

- Looking for **ready-to-flash mods today**? Go to [`fventuri/891flash`](https://github.com/fventuri/891flash).
- Want to **browse or propose patch ideas**? Check the [wishlist issues](https://github.com/rwjblue/ft-891-patches/issues?q=is%3Aissue+is%3Aopen+label%3Awishlist).
- Want to understand how patches are built, simulated, and upstreamed? See [`ft-891-firmware-study/docs/patch-workflow.md`](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/patch-workflow.md).
