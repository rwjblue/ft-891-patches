# Dynamic TX Power Shortcut (`dynamic-power`)

Adds a single band- and mode-aware TX power shortcut (**`MODS → PWR`**, `TOOL:PWR`, permanent code `0xa5`) that resolves the active transmit VFO's stock power register (`16-01` through `16-06`) at runtime.

**0.1.0 · Simulator tested.** MAIN `01-10` only. Requires [Function Pages](../function-pages/README.md). Zero new scratch RAM, zero new FRAM, and zero stock hooks. See the [bench card](bench-card.md).

## How it works

Stock FT-891 firmware stores TX power in six separate numbered Menu rows depending on band (HF vs. 50 MHz) and operating mode (SSB, AM, or CW/FM/RTTY/DATA). Binding a single fixed row such as `16-01 HF SSB PWR` edits HF SSB power even while operating CW, DATA, AM, or 6 meters.

`TOOL:PWR` reads MAIN's cached TX synthesizer band group (`0xFF23AF`) and TX mode (`0xFF23AB`) at invocation time — matching RF transmit and CAT `PC` even in cross-band or cross-mode Split:

| TX Band Group (`0xFF23AF`) | TX Mode (`0xFF23AB`) | Resolved Menu | Index | Live Box Title |
| --- | --- | --- | --- | --- |
| `< 4` (HF) | `0` or `1` (LSB / USB) | `16-01` | `0x84` | `HF SSB PWR` |
| `< 4` (HF) | `4` (AM) | `16-02` | `0x85` | `HF AM PWR` |
| `< 4` (HF) | `2, 3, 5..9` (CW / FM / RTTY / DATA) | `16-03` | `0x86` | `HF PWR` |
| `>= 4` (50 MHz) | `0` or `1` (LSB / USB) | `16-04` | `0x87` | `50M SSB PWR` |
| `>= 4` (50 MHz) | `4` (AM) | `16-05` | `0x88` | `50M AM PWR` |
| `>= 4` (50 MHz) | `2, 3, 5..9` (CW / FM / RTTY / DATA) | `16-06` | `0x89` | `50M PWR` |

- **With [Menu Favorites](../menu-favorites/README.md) (`FPW1`):** closes any active aux popup and opens the live RX power overlay showing the resolved title and current watts. Turn **MULTI** to step and save; tap **MULTI** or **F**, or wait ~3 seconds, to dismiss. The resolved register stays latched for the open session so the displayed title always matches what MULTI edits.
- **Without Menu Favorites:** falls back cleanly to stock Menu browse on the resolved `16-01`–`16-06` row.

## Assigning `PWR` to shortcuts

From **`MODS → PWR`** (with **Function Pages 0.7+**):

- **Plain soft key (`P1` per-mode or `P2`):** hold **`[A]`**, **`[B]`**, or **`[C]`** for ~1 s (with [Soft-key pages 2.1+](../softkey-pages/README.md)). Shows **`PWR`** on the soft key.
- **Shift favorite (`FAV`):** press **`[F]` + `[A]` / `[B]` / `[C]`** (with [Menu Favorites 1.10+](../menu-favorites/README.md)). Shows inverted **`PWR`** on `[F]` hold (numbered `16-01` uses `HSP`).
- **Shift MULTI (`[F]` + turn MULTI):** press **`[F]` + push `MULTI`** (with [Shift MULTI 0.5+](../shift-multi/README.md), where `TOOL:PWR` is also the default). Shows the resolved bucket on `[F]` hold (`MLT:HF SSB PWR`, `MLT:50M PWR`, etc.).
- **CAT `FK` v1:** supported as `TOOL:PWR` across `FAV`, `MULTI,SHIFT`, `MODEKEYS`, and `PAGES`.

Note: [Menu Favorites 1.10](../menu-favorites/README.md) and [Shift MULTI 0.5](../shift-multi/README.md) also accept `0xa5` / `TOOL:PWR` natively even if `function-pages` and `dynamic-power` are not installed.

## Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN flash cave | `0x4ED00`–`0x4EDF7` (248 B) | Single callback + RX guard + TX-VFO resolver. |
| Function Pages slot | Slot 5 (`0x49014`), descriptor `0x49E28` | Keeps existing tool display order intact. |
| MAIN scratch RAM | 0 B | Stateless. |
| External SPI FRAM | 0 B | No persistent storage. |
| Stock hooks | 0 | Registered purely via Function Pages. |

## Build & verify

Run `mise -E h8 run verify-all dynamic-power` and `mise -E h8 run test-acceptance dynamic-power` (with private stock firmware).
