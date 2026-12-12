# Shared Key Dispatch Bus & `[F]`-Shift Preview (`key-bus`)

Base patch for MAIN `01-10` that adds a comfortable **`[F]`-Shift layer with live on-screen previews** and lets multiple front-panel mods (`menu-favorites`, `softkey-pages`, `idle-multi`, and future key/mic shortcuts) stack together cleanly without colliding on stock key-dispatch code.

![FT-891 160x48 LCD mockup showing normal RX screen vs holding [F] for at least 250 ms to reveal live Shift-layer labels](../../docs/mockups/key-bus.png)

*(Mockup highlights active Shift-layer plugin previews in red for clarity; everything renders monochrome black on the actual 160×48 LCD. With `key-bus` installed alone, all plugin slots stay empty and the screen remains stock.)*

> **Simulator-tested (`cpu`). Partial radio check** on [2026-12-12, MAIN build `0CC-000QW3`](../../docs/bench-2026-12-12.md) (v0.3, `a2835f34e5a8…` only). Holding F showed the Shift preview and shortcuts worked. Timing and the full key matrix remain open. See the [open bench checks](bench-card.md).

## How it works on the radio

On the normal receive operating screen (no menu, pop-up, list, or TX active), `key-bus` turns **`[F]`** into a clean shift key while keeping quick-tap `F-LIST` and long-hold Menu intact:

- **Quick tap `[F]` (`< 250 ms`):** 100% stock — immediately opens **`F-LIST`**, and rapid-tapping `[F]` continues cycling through `F-LIST` pages as usual.
- **Hold `[F]` (`250 ms` – `2.0 s`):** Switches the operating screen into **live Shift preview** (for example, showing your `menu-favorites` codes on `[A]`/`[B]`/`[C]`, `PG1`/`PG2` above `[CLAR]`, and `MLT:<Dial 2>` on Page 4). While holding `[F]`, tap any chord key or turn **MULTI** to run its shifted action.
- **Peek and cancel (release between `250 ms` and `2.0 s`):** If you hold `[F]` just to check what is bound and let go without pressing another key, the radio quietly returns to the normal screen **without** popping open `F-LIST`.
- **Hold `[F]` for `2.0 s`:** Opens the numbered **Menu** as usual (extended from stock's 1.0 s so you have a relaxed 1.75 s window to read the preview and tap a chord key).

Installed by itself (with no plugins), `key-bus` only applies the `[F]` hold/preview timing and passes every other front-panel and microphone button straight through to stock firmware.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch required — even for the live Shift preview).
- **Required by:** [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`idle-multi`](../idle-multi/README.md), [`profiles`](../profiles/README.md).
- **Conflicts:** None.
- **Stacks cleanly with:** [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### Hook points & erased slot tables (`0x40000`–`0x402AF`)

`key-bus` hooks the four `key_dispatch_hook` (`0x00CE82`) phase sites plus the tail soft-key formatter (`0x022F62` in `panel_build_operating_payload`) once, then dispatches through seven erased (`0xFF`) big-endian 4-byte function-pointer tables. Because `key-bus` reserves those tables without emitting bytes into them, dependent patches can write individual 4-byte `ptr` regions without overlapping `key-bus` or each other in `891flash`.

| Table | Base address | Size | Index | Stock fallback |
| --- | --- | ---: | --- | --- |
| `press` | `0x40000` | 128 B | `active_key_code` (`0..31`) | `key_press_dispatch` (`0x00D23C`) |
| `short_release` | `0x40080` | 128 B | `active_key_code` (`0..31`) | `key_short_release_dispatch` (`0x00D2C8`) |
| `long_hold` | `0x40100` | 128 B | `active_key_code` (`0..31`) | `key_long_hold_dispatch` (`0x00D354`) |
| `multi_press` | `0x40180` | 128 B | `active_key_code` (`0..31`) | `key_multi_press_dispatch` (`0x00D46C`) |
| `f_chord` | `0x40200` | 128 B | Second key (`0..31`) while `[F]` (`1`) is held | Falls back to `multi_press[1]`, then stock |
| `f_preview` | `0x40280` | 32 B | Plugin slot (`0..7`) called while `[F]` held ≥ 250 ms | Invokes all populated slots in order (`er2` = payload base `0xFF2494`) |
| `modal_key` | `0x402A0` | 16 B | Modal interceptor slot (`0..3`) checked before per-key tables | Called with `r0l` = key code, `r0h` = phase (`0..3`); return `1` to consume |

Common front-panel key codes (`byte 0` of `debounced_key_matrix`): `0` = `MULTI` push, `1` = `[F]`, `2` = `[A]`, `3` = `[B]`, `4` = `[CLAR]`, `5` = `[C]`, `6` = `[QMB]`, `7` = `[M>A]` (`8..15` = `BAND`/`MODE`/`FAST`/`V/M`, `16..31` = microphone keypad).

### Plugin ABI

Dependent patches declare `requires = ["key-bus"]` and populate their slots via `[[target.main.ptr]]` with `over = "erased"`:

- **Key handlers:** `r0l` holds the key index (`0..31`; for `f_chord`, the second key held with `[F]`). `key-bus` preserves `er0`–`er3` across calls; plugins may use `er0`–`er3` as scratch and must preserve `er4`–`er6`. Return `r0l != 0` (`1`) if handled, or `0` to fall through cleanly to stock. On a consumed short release (including a modal handler), the bus also suppresses stock final release dispatch. Shift previews and chords skip Version Info, Memory Temp, panel test and startup screens.
- **Preview callbacks (`f_preview[0..7]`):** Called on every operating-screen frame while `[F]` is held ≥ 250 ms with `er2 = 0xFF2494` (start of the `0x20` PANEL payload). Callbacks may rewrite soft-key boxes (`er2 + 100..123`) or the Page 4 sub-display line (flags at `er2 + 36`, text at `er2 + 41..55`; `+69..99` holds status badges) before the packet is sent to PANEL.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN reserved erased slots | `0x40000`–`0x402AF` (688 B) | Left erased (`0xFF`) for dependent plugins. |
| MAIN flash cave | `0x41900`–`0x41CF3` (1012 B) | High erased arena; clear of all published `891flash` caves. |
| MAIN flash hooks | `0x00CF28`, `0x00CF72`, `0x00CF8C`, `0x00CFA2`, `0x022F62` (5 × 4 B) | Four `key_dispatch_hook` phase sites + tail soft-key formatter. |
| MAIN scratch RAM | `0xFF9016` (1 B) | `[F]` 2-second hold extension state (`0` = first 1 s, `1` = second 1 s). |
| External SPI FRAM | `0 B` | — |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all key-bus` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
