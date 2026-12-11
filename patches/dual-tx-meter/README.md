# `dual-tx-meter` — Dual TX Meters on the Operating Screen (MAIN `01-10` + PANEL `01-01`)

Addresses [#5](https://github.com/rwjblue/ft-891-patches/issues/5). Displays **two live transmit meters simultaneously** on the FT-891 operating screen while transmitting (for example, `PO` + `SWR` for mobile/portable tuning or `ALC` + `PO` for SSB/digital drive), and automatically restores the stock sub-VFO / Clarifier / memory-tag line the instant you return to RX.

![FT-891 160x48 LCD mockup showing RX (stock + voltmeter) vs TX (dual PO + SWR meters + voltmeter)](../../docs/mockups/dual-tx-meter.png)

*(Mockup highlights `voltmeter` in blue and the TX-only secondary meter in red for clarity; both render monochrome black on the actual 160×48 LCD.)*

## Status

- **Evidence:** `stock-binary` (MAIN `01-10` `panel_build_operating_payload` / `panel_format_status_badge` `0x024328` / live TX meter RAM bytes; PANEL `01-01` `draw_operating_screen` `0x002496` / `draw_sub_display_area` `0x004e18` / `meter_badge_desc_ptrs` `0x001d10` / `load_sprite_descriptor` `0x005084` / `blit_sprite_7px` `0x0058e2`), `cpu` (host C99 unit tests + GNU `h8300-elf-run` cross-board H8SX CPU simulation + static disassembly audit passing; cross-board stock meter pipeline verified in `ft-891-firmware-study/docs/studies/tx-meters.md`).
- **Hardware bench status:** **Untested on a physical FT-891.** Follow [`bench-card.md`](bench-card.md) before relying on this patch or proposing it upstream to `fventuri/891flash`.

## Operator behavior

- **Smart automatic pairing (0 B FRAM, zero new gestures):** Uses your stock `F-LIST` → `MTR` primary meter selection on Pages 2–3 and automatically renders its complementary live meter on Page 4 (`y=32..38`, `x=21..138`) while transmitting:

  | Primary TX meter (stock Pages 2–3) | Secondary TX meter (Page 4) | Use case |
  | --- | --- | --- |
  | `PO` | **`SWR`** | Mobile/portable tuning and power check |
  | `SWR` | **`PO`** | Tuning with SWR on top, power below |
  | `ALC` | **`PO`** | SSB / digital audio drive |
  | `COMP` | **`ALC`** | Speech processor level vs ALC |
  | `ID` | **`PO`** | PA drain current vs RF output |

- **RX, alignment mode, and overlays stay 100% stock:**
  - On **RX** (or in Service/Alignment mode), MAIN writes `0x00, 0x00` and PANEL tail-jumps directly to stock `draw_sub_display_area`, keeping sub-VFO, Clarifier (`CLAR RX/TX`), and memory alpha tags unchanged.
  - Because `draw_screen_overlays` runs after `draw_sub_display_area`, `HI-SWR`, `WAIT`, and toast overlays still render cleanly on top of the secondary meter.
  - Safe to flash PANEL before MAIN (or vice versa): if only PANEL is flashed, stock MAIN leaves offsets `168..169` zeroed and PANEL stays 100% stock.

## Resource footprint & stackability

- **Standalone:** zero `requires`, zero `conflicts`.
- **Stacks cleanly with:** [`voltmeter`](https://github.com/fventuri/891flash/tree/main/patch-src/voltmeter) (disjoint hooks on both MAIN and PANEL, disjoint `0x20` wire bytes `168..169` vs `180..181`, disjoint LCD pages Page 4 vs Page 0), [`key-bus`](../key-bus/README.md), [`menu-favorites`](../menu-favorites/README.md), [`idle-multi`](../idle-multi/README.md), [`softkey-pages`](../softkey-pages/README.md), and all other published `fventuri/891flash` patches.

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` hook | `0x022f94` (`jsr` `panel_format_status_badge`) | Tail of `panel_build_operating_payload`; clear of `voltmeter` (`0x022280`) and `idle-multi` (`0x022f6c`). |
| MAIN `01-10` cave | `0x41100`–`0x41193` (148 B) | Clear of `key-bus`, `menu-favorites`, `idle-multi`, `softkey-pages`, and all upstream `891flash` caves. |
| PANEL `01-01` hook | `0x0024c6` (`jsr` `draw_sub_display_area`) | Inside `draw_operating_screen`; clear of `voltmeter` (`0x005a72` `lcd_flush`). |
| PANEL `01-01` cave | `0x10000`–`0x100c7` (200 B) | Experimental PANEL arena; clear of `voltmeter` (`0x0C640`–`0x0C73E`). |
| `0x20` wire bytes | Offsets `168..169` (`MAIN 0xff253c`–`0xff253d` → `PANEL 0xff2a03`–`0xff2a04`) | Unused stock padding; clear of `voltmeter` (`180..181`). |
| RAM / FRAM | `0 B` MAIN RAM, `0 B` PANEL RAM, `0 B` FRAM | Stateless v1 auto-pairing. |

## Tests and build

```sh
mise run check
mise -E h8 -E sim run verify-all dual-tx-meter
```
