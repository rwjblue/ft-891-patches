# Customizable Menu & F-LIST Favorites (`menu-favorites`)

Adds **three on-radio programmable shortcut slots** on **`[F]` + `[A]`**, **`[F]` + `[B]`**, and **`[F]` + `[C]`** that can jump directly to **any numbered Menu item (`01-01`–`18-03`)** or trigger **non-momentary `F-LIST` functions** — without sacrificing your normal `[A]`/`[B]`/`[C]` soft keys or touching `[CLAR]`.

![FT-891 160x48 LCD mockup showing normal RX screen vs holding [F] for at least 250 ms to reveal inverted KEY, PWR, BFO favorite labels on [A], [B], [C]](../../docs/mockups/menu-favorites.png)

*(Mockup highlights the Shift-layer favorite boxes in red for clarity; they render as inverted monochrome black boxes on the actual 160×48 LCD.)*

> **Simulator-tested (`cpu`). Partial radio check** on [2026-12-12, MAIN build `0CC-000QW3`](../../docs/bench-2026-12-12.md) (v0.2, `8b090ed69976…` only). The operator assigned and recalled one numbered item. Recall highlights the row; push MULTI to edit as designed ([#71](https://github.com/rwjblue/ft-891-patches/issues/71), [#72](https://github.com/rwjblue/ft-891-patches/issues/72)). See the [open bench checks](bench-card.md).

## How to use it

### Recalling a favorite (from the normal operating screen)

1. **Hold `[F]`** — after ~250 ms, `[A]`, `[B]`, and `[C]` flip to **inverted 3-character labels** showing what each slot is bound to (for example, `KEY`, `PWR`, `BFO`, or stock `F-LIST` names like `WDH`, `MTR`, `NAR`).
2. **Tap `[A]`, `[B]`, or `[C]`** while still holding `[F]` (before the 2-second Menu hold expires):
   - **Numbered Menu item (`01-01`–`18-03`):** Plays the confirmation beep and jumps straight into the numbered Menu with that item highlighted at the top. Push **MULTI** to edit, rotate to change, push **MULTI** to save, and tap **`[F]`** to return to the operating screen.
   - **`F-LIST` function (`TNR`, `VOX`, `MON`, `SPL`, `NAR`, `WDH`, `MTR`, `SCP`, `SFT`, `DNR`, `NB`, `SPD`, `ZIN`, etc.):** Runs the function directly without disturbing your `[A]`/`[B]`/`[C]` soft keys. Toggle items act immediately; adjustable items pop up their live overlay and focus the **MULTI** knob.
3. Want to peek without running anything? Just release **`[F]`** before 2.0 s and the screen quietly returns to normal.

### First-boot defaults

If external FRAM (`0x5800`) has not been initialized yet, the three slots are automatically seeded with commonly needed settings:

| Shortcut | Slot | Default binding | Shift preview label |
| --- | :---: | --- | :---: |
| **`[F]` + `[A]`** | 0 | `04-01 KEYER TYPE` | `KEY` |
| **`[F]` + `[B]`** | 1 | `16-01 HF SSB PWR` | `PWR` |
| **`[F]` + `[C]`** | 2 | `11-07 SSB BFO` | `BFO` |

### Rebinding any slot on the radio (no PC needed)

- **Bind any numbered Menu item:** Long-hold **`[F]`** (2 s) to open the numbered Menu, scroll to any item (`01-01`–`18-03`) in browse mode (edit box off), and **hold `[A]`, `[B]`, or `[C]` for ~1 second** until the confirmation beep plays. A brief tap does nothing.
- **Bind an `F-LIST` function:** Short-tap **`[F]`** to open **`F-LIST`**, highlight a supported function, and promptly press **`[F]` + `[A]` / `[B]` / `[C]`** until the confirmation beep plays (`F-LIST` closes automatically). Inside `F-LIST`, `[F]` still has the stock 1.0 s long-hold threshold. Stock long-hold `[A]`/`[B]`/`[C]` inside `F-LIST` still assigns normal soft keys as usual.
- All three bindings persist in external SPI FRAM across power cycles.

### Shift-layer label reference

Favorites ignore Shift chords during TX. `MOX`, `TXW` and manual ATAS up/down need a matching key release, so binding or recalling them gives an error beep. Rebind any old slots for these functions. MULTI follows the recalled function’s toast or DSP bar (`WDH`, `SFT`, `NCH`, `CNT`).

Every one of the 159 numbered Menu items has a **globally unique 3-character mnemonic** that never collides with any `F-LIST` label or `softkey-pages` (`PG1`/`PG2`). See [`menu-abbreviations.md`](menu-abbreviations.md) for the complete lookup table.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`key-bus`](../key-bus/README.md).
- **Conflicts:** None.
- **Stacks cleanly with:** [`softkey-pages`](../softkey-pages/README.md), [`idle-multi`](../idle-multi/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### FRAM encoding & label codegen

- **FRAM (`0x5800`–`0x5803`, 4 B):** `0x5800` = magic `'F'` (`0x46`), `0x5801`–`0x5803` = slots A/B/C. Byte values `0x00`–`0x9E` select numbered Menu indices `0..158`; `0xC0`–`0xEA` select `F-LIST` function IDs `0..42`.
- **Single-source-of-truth labels:** [`shift-labels.toml`](shift-labels.toml) defines all 159 menu mnemonics and 44 `F-LIST` labels; `mise run gen-menu-labels` (`tools/gen_menu_labels.py`) generates `menu_abbr_table.s` (478 B `.rodata` linked directly into the cave), `menu_abbr_table.h`, and [`menu-abbreviations.md`](menu-abbreviations.md), and CI verifies uniqueness and exact file sync.
- **Preview hook:** Registers in `key-bus` `f_preview[0]` (`0x40280`), writing inverted stock 6-byte soft-key labels (`length | 0x80` + ASCII) into `op_softkey_0..2` (`payload + 100..117`) while `[F]` is held ≥ 250 ms.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `press`/`short_release`/`long_hold`/`multi_press`/`f_chord` keys `2` (`[A]`), `3` (`[B]`), `5` (`[C]`) + `f_preview[0]` (`0x40280`) — 16 × 4 B | Zero stock ROM hooks; leaves `[CLAR]` (slot `4`) and `MULTI` (slot `0`) untouched. |
| MAIN flash cave | `0x40600`–`0x40BA3` (1444 B, including 478 B mnemonic table) | High erased arena. |
| MAIN scratch RAM | `0xFF9000`–`0xFF9005` (6 B) | 2 B cache magic (`0xFA55`) + 4 B FRAM mirror. |
| External SPI FRAM | `0x5800`–`0x5803` (4 B) | Magic `'F'` + 3 slot bytes. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all menu-favorites` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
