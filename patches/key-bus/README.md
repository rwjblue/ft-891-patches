# `key-bus` — Shared 32-Key Dispatch Bus (MAIN `01-10`)

A tiny base patch that hooks the four `key_dispatch_hook` (`0x00ce82`) phase call sites once and exposes five erased (`0xFF`) 32-entry handler pointer tables so independent feature patches (`menu-favorites`, `idle-multi`, future `softkey-pages`, mic-key shortcuts, etc.) can stack cleanly without touching stock key-dispatch ROM.

## Status

- **Evidence:** `cpu` (host C99 unit tests + GNU `h8300-elf-run` H8SX CPU simulation + static disassembly audit passing).
- **Hardware bench status:** **Untested on a physical FT-891.**
- **Standalone behavior:** Identical to stock firmware — every slot in `0x40000`–`0x4027f` remains erased (`0xFFFFFFFF`), so all key events pass straight through to stock dispatchers.

## Slot table layout (`0x40000`–`0x4027f`, 640 B erased flash)

Each table holds 32 big-endian 4-byte function pointers (`table_base + key_code * 4`), covering all 32 `active_key_code` IDs (`0..7` front panel, `8..15` `BAND`/`MODE`/`FAST`/`V/M`, `16..31` mic keypad):

| Table | Base address | Size | Index | Stock fallback |
| --- | --- | --- | --- | --- |
| `press` | `0x40000` | 128 B | `active_key_code` (`0..31`) | `key_press_dispatch` (`0x00d23c`) |
| `short_release` | `0x40080` | 128 B | `active_key_code` (`0..31`) | `key_short_release_dispatch` (`0x00d2c8`) |
| `long_hold` | `0x40100` | 128 B | `active_key_code` (`0..31`) | `key_long_hold_dispatch` (`0x00d354`) |
| `multi_press` | `0x40180` | 128 B | `active_key_code` (`0..31`) | `key_multi_press_dispatch` (`0x00d46c`) |
| `f_chord` | `0x40200` | 128 B | Second key (`0..31`) while `[F]` (`1`) is held | Falls back to `multi_press[1]`, then stock |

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
| MAIN flash slots (reserved erased) | `0x40000`–`0x4027f` (640 B) | Not emitted by `key-bus`; stays `0xFF` so dependent patches can write individual 4-byte `ptr` regions without overlapping `key-bus` in `891flash`. |
| MAIN flash cave | `0x40280`–`0x4042f` (432 B) | High erased arena; clear of all published `891flash` patches. |
| MAIN flash hooks | `0x00cf28` (`jmp`), `0x00cf72` (`jmp`), `0x00cf8c` (`jmp`), `0x00cfa2` (`jsr`) — 4 × 4 B | Inside `key_dispatch_hook` (`0x00ce82`); clear of `bandupdown`, `modekeys`, and all other published `891flash` hooks. |
| MAIN scratch RAM | **0 bytes** | — |
| External SPI FRAM | **0 bytes** | — |

## Tests and build

```sh
mise run check
mise -E h8 -E sim run verify-all key-bus
```
