# `menu-favorites` — 3 customizable Menu & F-LIST shortcuts (`[F]` + `[A]`/`[B]`/`[C]`)

Addresses [#2](https://github.com/rwjblue/ft-891-patches/issues/2) and [#4](https://github.com/rwjblue/ft-891-patches/issues/4) (superseding the single-item `ssb-bfo-shortcut` patch) while leaving **`[CLAR]`** and **`[F]` + `[CLAR]`** completely untouched for RIT/XIT and future soft-key paging ([#1](https://github.com/rwjblue/ft-891-patches/issues/1)).

## Status

- **Evidence:** `stock-binary` (MAIN `01-10` symbols, FRAM helpers, F-LIST dispatchers, and key-dispatch hook sites), `cpu` (H8SX simulator pass on `entry.s` + host C unit tests on `menu_favorites.h`).
- **Hardware bench status:** **Untested on a physical FT-891.** Follow [`bench-card.md`](bench-card.md) before relying on this patch or proposing it upstream to `fventuri/891flash`.

## Operator behavior

### Recalling a favorite (from the normal operating screen)

Hold **`[F]`** and tap **`[A]`**, **`[B]`**, or **`[C]`** (before `[F]`'s 2-second menu long-press timer expires). After holding `[F]` for ~250 ms, `key-bus` activates the live Shift preview and `[A]`/`[B]`/`[C]` switch to inverted labels showing each bound favorite — either the exact stock label (`WDH`, `MTR`, `NAR`, etc.) for `F-LIST` items, or a globally unique 3-character mnemonic (`KEY`, `PWR`, `BFO`, etc.) for numbered menu items. See [`menu-abbreviations.md`](menu-abbreviations.md) (auto-generated from [`shift-labels.toml`](shift-labels.toml) via `mise run gen-menu-labels`) for the complete 159-item menu + `F-LIST` lookup table:

- **If the slot holds a numbered Menu item (`01-01`–`18-03`):** plays the confirmation beep and jumps directly into the numbered menu with that item highlighted on row 0 (browse mode). Push **MULTI** to edit, rotate, push **MULTI** to save, and tap **`[F]`** to return.
- **If the slot holds an F-LIST function (`TNR`, `VOX`, `MON`, `SPL`, `NAR`, `WDH`, `MTR`, `SCP`, `SHF`, `DNR`, `NB`, `SPD`, `WGT`, `ZIN`, etc.):** invokes that function directly without disturbing your `[A]`/`[B]`/`[C]` soft keys. Toggle functions (`VOX`, `NAR`, `SPL`, `TNR`, `ZIN`, etc.) act immediately; adjustable functions (`MON`, `WDH`, `SHF`, `DNR`, `NB`, `SPD`, `WGT`, etc.) pop up their live toast overlay and focus the **MULTI** knob via stock `softkey_temp_func_id`.

Default first-boot bindings (seeded automatically if FRAM `0x5800` is uninitialized):

| Chord | Slot | First-boot default | Stored byte |
| --- | :---: | --- | :---: |
| **`[F]` + `[A]`** | 0 | `04-01 KEYER TYPE` | `0x0c` (12) |
| **`[F]` + `[B]`** | 1 | `16-01 HF SSB PWR` | `0x84` (132) |
| **`[F]` + `[C]`** | 2 | `11-07 SSB BFO` | `0x62` (98) |

### Rebinding any slot on the radio (no PC or reflashing)

- **Bind a numbered Menu item:** Open the numbered menu (long-hold **`[F]`**), scroll to **any** item (`01-01`–`18-03`) in browse mode (edit box off), and **hold `[A]` / `[B]` / `[C]` for ~1 second** until the confirmation beep plays. A brief accidental tap does nothing.
- **Bind an F-LIST function:** Open **`F-LIST`** (short-tap **`[F]`**), scroll to **any** function, and press **`[F]` + `[A]` / `[B]` / `[C]`** until the confirmation beep plays (and F-LIST closes cleanly). Stock long-hold `[A]`/`[B]`/`[C]` inside F-LIST still binds normal soft keys as usual.
- All bindings are stored in external SPI FRAM (`0x5800`–`0x5803`) as 1 byte per slot (`0x00`–`0x9e` = menu item, `0xc0`–`0xea` = F-LIST function `0`–`42`) and survive power cycles.

## Resource footprint & stackability

- **Requires:** [`key-bus`](../key-bus/README.md) (shared 32-key dispatch bus).

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `press`/`short_release`/`long_hold`/`multi_press`/`f_chord` keys `2` (`[A]`), `3` (`[B]`), `5` (`[C]`) + `f_preview[0]` (`0x40280`) — 16 × 4 B | Erased `0xFFFFFFFF` slots inside `0x40000`–`0x4029f`; never touches stock key-dispatch ROM, `[CLAR]` (slot `4`), or `MULTI` (slot `0`). |
| MAIN flash cave | `0x40600`–`0x40ba3` (1444 B, includes 478 B 159-entry 3-char menu mnemonic table) | Inside the reserved experimental arena `[0x40000, 0x60000)`, clear of `key-bus` and all published `891flash` patches. |
| MAIN scratch RAM | `0xFF9000`–`0xFF9005` (6 B) | `0xFF9000`–`0xFF9001` cache magic (`0xFA55`), `0xFF9002` FRAM magic (`'F'`), `0xFF9003`–`0xFF9005` slots A/B/C. Inside `[0xFF9000, 0xFF9400)`. |
| External SPI FRAM | `0x5800`–`0x5803` (4 B) | `0x5800` magic `'F'` (`0x46`), `0x5801`–`0x5803` persistent slots A/B/C. Inside `[0x5800, 0x6000)`. |
| PANEL / DSP | **Untouched** | MAIN-only patch. |

## Tests and build

```sh
# Offline checks (host C unit tests + allocation check + lint)
mise run check

# H8SX CPU simulator test of entry.s
mise -E h8 -E sim run test-sim menu-favorites

# Build an 891flash JSON against your local decoded MAIN 01-10 image
mise -E h8 run build-patch patches/menu-favorites/patch.toml \
  --image /path/to/AH065_M_V0110.bin \
  --out /tmp/ft891_menu_favorites.patch.json
```
