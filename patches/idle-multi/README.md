# Two-Dial Idle & Shifted MULTI Knob (`idle-multi`)

Gives the **MULTI** knob **two on-radio programmable functions** — one when you turn **MULTI** idle, and a second always-available shifted dial on **`[F]` + turn MULTI** — supporting both adjustable `F-LIST` controls (like `WDH`, `SFT`, `DNR`, `SPD`) and editable numbered Menu items (like `16-01 HF SSB PWR`) with live operating-screen toasts, without disturbing Quick Dial, VFO-B, Clarifier, menus, or pop-ups.

![FT-891 160x48 LCD mockup showing Dial 1 idle MULTI WDH toast, holding [F] to preview MLT:HF SSB PWR on Page 4, and Dial 2 [F]+turn MULTI live HF SSB PWR 50W toast](../../docs/mockups/idle-multi.png)

*(Mockup highlights the live toast bars and Shift preview in red for clarity; they render monochrome black on the actual 160×48 LCD.)*

> **Status:** Simulator-tested (`cpu`); **not yet bench-tested on a physical FT-891**. See [`bench-card.md`](bench-card.md) before relying on it on hardware.

## How to use it

### Dial 1 — Turn `MULTI` when idle (fallback only)

- **When it fires:** **Only** when turning **MULTI** on the normal operating screen would otherwise do nothing on stock firmware — no menu, list, pop-up, Quick Dial, VFO-B, or Clarifier active, and the currently focused `[A]`/`[B]`/`[C]` soft key is a non-adjustable toggle (such as `SPL`, `NAR`, `VOX`, `TNR`, `SCP`, or `ZIN`). Whenever MULTI already has a stock job, stock behavior wins 100%.
- **First-boot default:** **`WDH`** (IF Width).
- **Rebind on the radio:** Open **`F-LIST`** (highlight any adjustable function like `WDH`, `SFT`, `MON`, `NB`, `DNR`, `CNT`, `SPD`, `WGT`, `PTC`, `APF`) or open the numbered **Menu** (highlight any editable item `01-01`–`16-16` in browse mode) and **long-hold `MULTI` (~1 s)** until the confirmation beep plays. Short-tapping `MULTI` still works identically to stock.

### Dial 2 — Hold `[F]` + turn `MULTI` (always available)

- **When it fires:** Hold **`[F]`** and turn **`MULTI`** anywhere on the normal operating screen — even while Quick Dial or another adjustable soft key is focused.
  - After holding **`[F]`** for ~250 ms, Page 4 displays **`MLT:<Dial 2 label>`** (for example, `MLT:HF SSB PWR` or `MLT:SPD`) so you know what turning MULTI will adjust.
  - Turning **MULTI** suppresses `[F]` release so letting go of `[F]` keeps you on the operating screen instead of opening `F-LIST` or Menu.
- **First-boot default:** **`16-01 HF SSB PWR`** (live HF SSB transmit power!).
- **Rebind on the radio:** In **`F-LIST`** or numbered **Menu** browse mode, press **`[F]` + push `MULTI`** on any adjustable `F-LIST` item or editable Menu item (`01-01`–`16-16`) until the confirmation beep plays.

### Live toast feedback

- **Adjustable `F-LIST` items** open the radio's native toast overlay and adjust smoothly without modifying your `[A]`/`[B]`/`[C]` soft keys.
- **Editable Menu items** step through the radio's own Menu value editor, persist automatically to FRAM, and display `"<menu name> <live value>"` (for example, `HF SSB PWR   50W`) directly on the operating-screen toast bar.
- Non-editable Menu entries (`17-01 RESET` and `18-01`–`18-03` firmware version displays) are excluded from binding and stay 100% stock.

## Stacking & compatibility

- **Target:** MAIN `01-10` only (no PANEL or DSP patch).
- **Requires:** [`key-bus`](../key-bus/README.md).
- **Conflicts:** None.
- **Stacks cleanly with:** [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`dual-tx-meter`](../dual-tx-meter/README.md), [`band-filters`](../band-filters/README.md), and published `891flash` mods (`voltmeter`, `bandupdown`, `modekeys`, `quickdial_fine`, `waitdefer`, `ifshift_preserve`, `scope`).

## Technical details

### How it works

- **Rotary interception (`0x00B98C`):** Hooks `multi_knob_route_dispatch` right before `multi_knob_adjust_dispatch` (`0x00BD20`). If `[F]` is held on the normal operating screen, dispatches Dial 2 and sets `key_event_flags` bit 0 (suppress release). Otherwise, checks every stock MULTI gate (pop-up/tuner, Quick Dial, VFO-B, Clarifier, and whether the focused soft key is adjustable) before falling back to Dial 1.
- **Menu stepping & toast overlay (`0x022F6C`):** For Menu bindings (`0x00`–`0x99`), temporarily selects `menu_item_index`, invokes stock `menu_edit_step` (`0x00FE20`) + `menu_save_if_dirty` (`0x004E38`), restores the user's prior menu cursor, and renders the 20-char item title (`menu_labels + 15`) + live stock value formatter into the 28-character operating-screen toast bar (`panel_build_toast_overlay` `0x0234C8`).
- **Shift preview (`f_preview[2]`):** While `[F]` is held ≥ 250 ms, renders `MLT:` + Dial 2's stock title into `op_sub_text_line` (`payload + 69`) on Page 4.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| `key-bus` pointer slots | `press`/`short_release`/`long_hold`/`multi_press`/`f_chord` key `0` (`MULTI`) + `f_preview[2]` (`0x40288`) — 6 × 4 B | Erased slots at `0x40000`, `0x40080`, `0x40100`, `0x40180`, `0x40200`, `0x40288`. |
| MAIN flash hooks | `0x00B98C` (`jsr`), `0x022F6C` (`jsr`) — 2 × 4 B | `multi_knob_route_dispatch` + `panel_build_operating_payload`. |
| MAIN flash cave | `0x41200`–`0x4185B` (1628 B) | High erased arena. |
| MAIN scratch RAM | `0xFF9006`–`0xFF900B` (6 B) | Cache magic, FRAM mirror, active toast state. |
| External SPI FRAM | `0x5804`–`0x5806` (3 B) | Magic `'M'` (`0x4D`) + Dial 1 + Dial 2. |

### Build & verify

```sh
mise run test-c idle-multi
mise -E h8 -E sim run verify-all idle-multi
mise -E h8 run build-patch patches/idle-multi/patch.toml \
  --image /path/to/AH065_M_V0110.bin --stackable --out /tmp/idle-multi.patch.json
```
