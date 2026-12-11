# `key-bus` — Shared 32-Key Dispatch Bus & `[F]`-Shift Preview (MAIN `01-10`)

A compact base patch that hooks the four `key_dispatch_hook` (`0x00ce82`) phase call sites plus the tail soft-key formatter (`0x022f62`) once, exposing erased (`0xFF`) handler pointer tables so independent feature patches (`menu-favorites`, `idle-multi`, `softkey-pages`, mic-key shortcuts, etc.) can stack cleanly without touching stock key-dispatch ROM.

## `[F]`-Shift ergonomics (built into `key-bus`)

On the normal RX operating screen (no menu, popup, list, or TX active):
- **Quick tap `[F]` (`< 250 ms`):** 100% stock — immediately opens `F-LIST` (and rapid-tapping `[F]` still pages through `F-LIST` as stock).
- **Hold `[F]` (`250 ms` .. `2.0 s`):** Calls every registered `f_preview` plugin callback so the operating screen switches to live Shift-layer labels (inverted `[A]`/`[B]`/`[C]`/`[CLAR]` boxes + Page 4 `MLT:` line) with zero PANEL patch required.
- **Peek-and-cancel release (`250 ms` .. `2.0 s`, no second key):** Quietly returns to the normal operating screen without opening `F-LIST`.
- **Hold `[F]` to `2.0 s`:** Extends stock's 1.0 s Menu hold once (reloading `key_hold_timer = 200` on the first 1.0 s tick) so Menu opens at **2.0 s**, giving you a full 1.75 s comfortable window to read the preview and press a chord key.

## Status

- **Evidence:** `cpu` (host C99 unit tests + GNU `h8300-elf-run` H8SX CPU simulation + static disassembly audit passing).
- **Hardware bench status:** **Untested on a physical FT-891.**
- **Standalone behavior:** Extends normal-screen `[F]` Menu long-hold to 2.0 s and cancels `[F]` release after 250 ms; all other slots in `0x40000`–`0x4029f` remain erased (`0xFFFFFFFF`) so all other keys pass straight through to stock dispatchers.

## Slot table layout (`0x40000`–`0x4029f`, 672 B erased flash)

Each key table holds 32 big-endian 4-byte function pointers (`table_base + key_code * 4`), covering all 32 `active_key_code` IDs (`0..7` front panel, `8..15` `BAND`/`MODE`/`FAST`/`V/M`, `16..31` mic keypad), followed by an 8-slot `f_preview` callback table:

| Table | Base address | Size | Index | Stock fallback |
| --- | --- | --- | --- | --- |
| `press` | `0x40000` | 128 B | `active_key_code` (`0..31`) | `key_press_dispatch` (`0x00d23c`) |
| `short_release` | `0x40080` | 128 B | `active_key_code` (`0..31`) | `key_short_release_dispatch` (`0x00d2c8`) |
| `long_hold` | `0x40100` | 128 B | `active_key_code` (`0..31`) | `key_long_hold_dispatch` (`0x00d354`) |
| `multi_press` | `0x40180` | 128 B | `active_key_code` (`0..31`) | `key_multi_press_dispatch` (`0x00d46c`) |
| `f_chord` | `0x40200` | 128 B | Second key (`0..31`) while `[F]` (`1`) is held | Falls back to `multi_press[1]`, then stock |
| `f_preview` | `0x40280` | 32 B | Plugin slot (`0..7`) called while `[F]` held ≥ 250 ms | Invokes all populated slots in order (`er2` = payload base `0xff2494`) |

Common front-panel key codes (`byte 0` of `debounced_key_matrix`):

| Key code | Button |
| --- | --- |
| `0` | `MULTI` push |
| `1` | `[F]` |
| `2` | `[A]` |
| `3` | `[B]` |
| `4` | `[CLAR]` |
| `5` | `[C]` |
| `6` | `[QMB]` |
| `7` | `[M>A]` |

## Handler ABI for dependent patches

Dependent patches declare `requires = ["key-bus"]` and populate their slots via `[[target.main.ptr]]` with `over = "erased"`:

- **Entry:** `r0l` holds the key index (`0..31`; for `f_chord`, this is the second key held with `[F]`).
- **Registers:** `key-bus` saves and restores `er0`–`er3` across handler calls; handlers may freely use `er0`–`er3` as scratch and must preserve `er4`–`er6`.
- **Return:** Return `r0l != 0` (`1`) if the event was handled, or `r0l == 0` to fall through cleanly to stock.

## Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN flash slots (reserved erased) | `0x40000`–`0x4029f` (672 B) | Not emitted by `key-bus`; stays `0xFF` so dependent patches can write individual 4-byte `ptr` regions without overlapping `key-bus` in `891flash`. |
| MAIN flash cave | `0x402a0`–`0x405db` (828 B) | High erased arena; clear of all published `891flash` patches. |
| MAIN flash hooks | `0x00cf28` (`jmp`), `0x00cf72` (`jmp`), `0x00cf8c` (`jmp`), `0x00cfa2` (`jsr`), `0x022f62` (`jsr`) — 5 × 4 B | Four `key_dispatch_hook` call sites plus tail soft-key formatter in `panel_build_operating_payload`; clear of `bandupdown`, `modekeys`, `voltmeter`, `idle-multi`, and `dual-tx-meter`. |
| MAIN scratch RAM | `0xFF9016` (1 B) | `[F]` 2-second hold extension state (`0` = first 1 s, `1` = second 1 s). |
| External SPI FRAM | **0 bytes** | — |

## Tests and build

```sh
mise run check
mise -E h8 -E sim run verify-all key-bus
```
