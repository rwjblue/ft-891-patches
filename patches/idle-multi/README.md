# `idle-multi` — Two-Dial Idle & Shifted MULTI Knob (MAIN `01-10`)

Addresses [#3](https://github.com/rwjblue/ft-891-patches/issues/3). Gives the **MULTI** rotary encoder two on-radio customizable dials — supporting both adjustable `F-LIST` functions and editable numbered Menu items (such as `16-01 HF SSB PWR`) with live operating-screen toasts — while leaving Quick Dial, VFO-B, Clarifier, menus, popups, and adjustable soft keys 100% stock.

## Status

- **Evidence:** `stock-binary` (MAIN `01-10` symbols and call sites), `cpu` (host C99 unit tests + GNU `h8300-elf-run` H8SX CPU simulation + static disassembly audit passing).
- **Hardware bench status:** **Untested on a physical FT-891.** Follow [`bench-card.md`](bench-card.md) before relying on this patch or proposing it upstream to `fventuri/891flash`.

## Operator behavior

### Two customizable dials

1. **Dial 1 — Plain idle `MULTI` turn (fallback only):**
   - Fires **only** when turning `MULTI` on the normal operating screen would otherwise be a stock no-op (no popup/tuner, not Quick Dial / VFO-B, not Clarifier, and the focused `[A]`/`[B]`/`[C]` soft key is a non-adjustable toggle such as `SPL`, `NAR`, `VOX`, `TNR`, `SCP`, or `ZIN`).
   - **First-boot default:** `WDH` (IF Width, `F-LIST` ID `10`).
   - **Rebind on-radio:** **Long-hold `MULTI` (~1 s)** while highlighting any adjustable `F-LIST` function (`WDH`, `SHF`, `MON`, `NB`, `DNR`, `CNT`, `SPD`, `WGT`, `PIT`, `APF`, etc.) or any editable numbered Menu item (`01-01`–`16-16`) in browse mode until the confirmation beep plays. Short-tapping `MULTI` still works identically to stock (opens Menu Edit or selects the `F-LIST` item).

2. **Dial 2 — `[F]` + turn `MULTI` (always-available shifted dial):**
   - Hold **`[F]`** and turn **`MULTI`** anywhere on the normal operating screen — even when Quick Dial or another adjustable soft key is focused. After holding `[F]` for ~250 ms, Page 4 previews **`MLT:<Dial 2 label>`** (e.g. `MLT:HF SSB PWR` or `MLT:SPD`) right above the soft-key row. Turning `MULTI` sets the key-event suppress bit so releasing `[F]` stays on the operating screen instead of opening `F-LIST` or Menu.
   - **First-boot default:** `16-01 HF SSB PWR` (numbered Menu item `0x84`).
   - **Rebind on-radio:** Press **`[F]` + push `MULTI`** while highlighting any adjustable `F-LIST` function or editable numbered Menu item (`01-01`–`16-16`).

### Live toast feedback

- **Adjustable `F-LIST` items** route through stock `multi_knob_adjust_dispatch` (`0x00bd20`) via `softkey_temp_func_id`, showing the native stock toast overlay without modifying `[A]`/`[B]`/`[C]`.
- **Editable Menu items** (e.g., `16-01 HF SSB PWR`) step through stock `menu_edit_step` (`0x00fe20`) + `menu_save_if_dirty` (`0x004e38`) and render `"<12-char menu name> <live formatted value>"` directly into the 28-character operating-screen toast bar (`panel_build_toast_overlay` `0x0234c8`).
- Non-editable Menu items (`17-01 RESET` and `18-01`–`18-03` firmware version displays) are excluded from binding and remain 100% stock.

## Resource footprint & stackability

- **Requires:** [`key-bus`](../key-bus/README.md).
- **Stacks cleanly with:** [`menu-favorites`](../menu-favorites/README.md) (uses `key-bus` slots `2`/`3`/`5`, while `idle-multi` uses slot `0`) and all published `fventuri/891flash` patches.

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `press`/`short_release`/`long_hold`/`multi_press`/`f_chord` key `0` (`MULTI`) + `f_preview[2]` (`0x40288`) — 6 × 4 B | Erased `0xFFFFFFFF` slots at `0x40000`, `0x40080`, `0x40100`, `0x40180`, `0x40200`, `0x40288`. |
| MAIN flash hooks | `0x00b98c` (`jsr`), `0x022f6c` (`jsr`) — 2 × 4 B | Inside `multi_knob_route_dispatch` and `panel_build_operating_payload`. |
| MAIN flash cave | `0x41200`–`0x4185b` (1628 B) | Clear of `key-bus`, `menu-favorites`, `softkey-pages`, `dual-tx-meter`, and all upstream `891flash` caves. |
| MAIN scratch RAM | `0xFF9006`–`0xFF900b` (6 B) | Immediately follows `menu-favorites` (`0xFF9000`–`0xFF9005`). |
| External SPI FRAM | `0x5804`–`0x5806` (3 B) | Magic `'M'` (`0x4d`) + Dial 1 + Dial 2; follows `menu-favorites` (`0x5800`–`0x5803`). |

## Tests and build

```sh
mise run check
mise -E h8 -E sim run verify-all idle-multi
```
