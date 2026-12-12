# Simultaneous Dual TX Meters (`dual-tx-meter`)

Displays **two live transmit meters at once** on the FT-891 operating screen whenever you transmit (for example, **`PO` + `SWR`** for portable/mobile antenna tuning, or **`ALC` + `PO`** for SSB and digital audio drive) and automatically restores your stock sub-VFO / Clarifier / memory-tag line the instant you return to receive.

![FT-891 160x48 LCD mockup showing RX (stock + voltmeter in blue) vs TX (simultaneous PO + SWR meters in red + voltmeter)](../../docs/mockups/dual-tx-meter.png)

*(Mockup highlights `voltmeter` in blue and the TX-only secondary meter in red for clarity; both render monochrome black on the actual 160×48 LCD.)*

> **Simulator-tested (`cpu`). No functional radio test** on [2026-12-12, MAIN build `0CC-000QW3`](../../docs/bench-2026-12-12.md) (v0.1, `b2491b803a16…` only). Only MAIN was programmed. No PANEL or transmit test. See the [open bench checks](bench-card.md).

## How to use it

There are **no new menus or button gestures to learn**. Pick your primary TX meter through stock **`F-LIST` → `MTR`** as usual, and `dual-tx-meter` automatically pairs it with the most useful complementary live meter on Page 4 (directly below the primary bar) while PTT is keyed:

| Primary TX meter (stock Pages 2–3) | Secondary TX meter (Page 4) | Everyday use case |
| --- | --- | --- |
| `PO` | **`SWR`** | Mobile/portable tuning and power check |
| `SWR` | **`PO`** | Tuning with SWR on top, power output below |
| `ALC` | **`PO`** | SSB / FT8 / digital audio drive |
| `COMP` | **`ALC`** | Speech processor compression vs ALC |
| `ID` | **`PO`** | PA drain current vs RF output |

### What stays stock

- **On RX (and in Service/Alignment mode):** Page 4 stays 100% stock — sub-VFO (`VFO-B`), Clarifier (`CLAR RX/TX`), and memory alpha tags are completely unaffected.
- **Safety overlays:** `HI-SWR`, `WAIT`, and pop-up toasts render after the sub-display area, so warnings always appear cleanly on top of the secondary meter.
- **Safe flashing order:** You can flash MAIN and PANEL in either order; if only PANEL is flashed, stock MAIN leaves the two wire bytes zeroed and PANEL falls straight through to stock rendering.

## Stacking & compatibility

- **Targets:** MAIN `01-10` **and** PANEL `01-01` (both images are patched).
- **Requires:** None (standalone).
- **Conflicts:** None.
- **Stacks cleanly with:** Upstream [`voltmeter`](https://github.com/fventuri/891flash/tree/main/patch-src/voltmeter) (disjoint hooks on both boards, disjoint wire offsets `168..169` vs `180..181`, disjoint LCD regions Page 4 vs Page 0), [`key-bus`](../key-bus/README.md), [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`idle-multi`](../idle-multi/README.md), [`band-filters`](../band-filters/README.md), and all other published `891flash` mods.

## Technical details

### Cross-board data path (`MAIN` → `PANEL`)

- **MAIN (`0x022F94` hook → `0x41100`, 148 B):** Runs at the tail of `panel_build_operating_payload` (wrapping `jsr panel_format_status_badge`). When transmitting (and not in alignment/tuner-wait), reads stock's already-updated live meter bar bytes (`tx_meter_po_bar` `0xFF2402`, `tx_meter_alc` `0xFF2447`, `tx_meter_swr_bar` `0xFF2448` — avoiding `meter_update_swr` so `swr_high_debounce_cnt` is never perturbed) and writes `[secondary_mode, bar_value]` into two unused padding bytes at `0x20` payload offsets `168..169` (`0xFF253C`–`0xFF253D`). On RX or alignment mode, writes `0x00, 0x00`.
- **PANEL (`0x0024C6` hook → `0x10000`, 200 B):** Wraps `jsr draw_sub_display_area` inside `draw_operating_screen`. Reads the forwarded wire bytes at `0xFF2A03`–`0xFF2A04`. If mode is `0`, tail-jumps straight to stock `draw_sub_display_area`; otherwise blits the stock 19×7 meter badge (`meter_badge_desc_ptrs` `0x001D10` via `load_sprite_descriptor` + `blit_sprite_7px`) at Page 4 `x=21..39` and draws a 98-column framed bar graph (`x=41..138`, `y=32..38`) with quarter-scale ticks (`24`/`48`/`72`) and a 1-column SWR floor.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` hook | `0x022F94` (`jsr` `panel_format_status_badge`) | Tail of `panel_build_operating_payload`; clear of `voltmeter` (`0x022280`) and `idle-multi` (`0x022F6C`). |
| MAIN `01-10` cave | `0x41100`–`0x41193` (148 B) | High erased arena. |
| PANEL `01-01` hook | `0x0024C6` (`jsr` `draw_sub_display_area`) | Inside `draw_operating_screen`; clear of `voltmeter` (`0x005A72`). |
| PANEL `01-01` cave | `0x10000`–`0x100C7` (200 B) | High erased arena; clear of `voltmeter` (`0x0C640`–`0x0C73E`). |
| `0x20` wire bytes | Offsets `168..169` (`MAIN 0xFF253C..3D` → `PANEL 0xFF2A03..04`) | Unused stock padding; clear of `voltmeter` (`180..181`). |
| RAM / FRAM | `0 B` MAIN RAM, `0 B` PANEL RAM, `0 B` FRAM | Stateless auto-pairing. |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all dual-tx-meter` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
