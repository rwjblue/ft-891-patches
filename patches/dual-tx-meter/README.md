# Simultaneous Dual TX Meters (`dual-tx-meter`)

Displays **two live transmit meters at once** on the FT-891 operating screen whenever you transmit (for example, **`PO` + `SWR`** for portable/mobile antenna tuning, **`SWR` + `ALC`** when using an external wattmeter, or **`ALC` + `PO`** for SSB and digital audio drive) and automatically restores your stock sub-VFO / Clarifier / memory-tag line the instant you return to receive.

![RadioSim FT-891 LCD strip comparing normal RX screen vs TX with simultaneous PO and SWR meters](../../docs/screenshots/dual-tx-meter.png)

> **Simulator-tested (`cpu`) for v1.2.0.** Menu `19-14` (`DUAL TX MTR`), CAT `EX1914`, FRAM persistence, explicit secondary meters (`PO`, `ALC`, `SWR`, `COMP`, `ID`), hotkey binding, and Page-4 horizontal split coexistence with [`cw-decode`](../cw-decode/README.md) `1.1.0+` during CW TX are verified in host C, H8SX CPU sim, and dual-MCU RadioSim acceptance.
>
> **Prior v1.0 radio check.** On [one MAIN + PANEL build, `0CC-000QC7`](../../docs/bench-2026-12-12.md#paired-main-and-panel), the operator configured both TX meters and reported that they worked (v1.0 auto-pairing only; neither every pairing nor meter accuracy/RF output was measured). See the [open bench checks](bench-card.md).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-14` — `DUAL TX MTR` (CAT `EX1914`)

Secondary TX meter shown on Page 4 while transmitting (AUTO pairs automatically with F-LIST MTR; explicit choices stay fixed).

- **Kind:** `enum` · **Default:** `AUTO` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `AUTO` | Smart auto-pairing based on primary TX meter: PO+SWR, SWR+PO, ALC+PO, COMP+ALC, ID+PO (default). |
| `1` | `PO` | Always show RF Power Output (PO) on Page 4 during transmit. |
| `2` | `ALC` | Always show Automatic Level Control (ALC) on Page 4 during transmit. |
| `3` | `SWR` | Always show Standing Wave Ratio (SWR) on Page 4 during transmit. |
| `4` | `COMP` | Always show Speech Processor Compression (COMP) on Page 4 during transmit. |
| `5` | `ID` | Always show PA Drain Current (ID) on Page 4 during transmit. |

<!-- menu-settings:end -->

## How to use it

Pick your primary TX meter through stock **`F-LIST` → `MTR`** as usual, and choose what appears on Page 4 (directly below the primary bar) via **Menu `19-14` (`DUAL TX MTR`)** or CAT **`EX1914`** (`EX19140;`–`EX19145;`).

*Note:* The FT-891 exposes five transmit meter scales (`PO`, `ALC`, `SWR`, `COMP`, `ID`) in stock `F-LIST` → `MTR`, CAT `MS`, and PANEL badge ROM (`0x001D10`); supply voltage (`VDD`) is displayed numerically on Page 0 by stacking [`voltmeter`](https://github.com/fventuri/891flash/tree/main/patch-src/voltmeter).

### Hotkey binding

Menu `19-14` (`DUAL TX MTR`) is a standard editable `menu-bus` item and can be bound to every hotkey surface:

- **Plain `[A]`/`[B]`/`[C]`** (`softkey-pages`): double-tap in Menu `19-14` or via CAT `FK01W,MODEKEYS,<slot>,MENU:1914;`.
- **`[F]+[A]`/`[B]`/`[C]`** (`menu-favorites`): long-hold while on Menu `19-14` or via CAT `FK01W,FAV,<A|B|C>,MENU:1914;`.
- **`[F]+MULTI`** (`shift-multi`): `[F]+push MULTI` while on Menu `19-14` or via CAT `FK01W,MULTI,SHIFT,MENU:1914;` — holding `[F]` previews `MLT:DUAL TX MTR`, and **`[F]+turn MULTI`** steps and saves the secondary meter live from RX without opening the Menu.

### What stays stock

- **On RX (and in Service/Alignment mode):** Page 4 stays 100% stock — sub-VFO (`VFO-B`), Clarifier (`CLAR RX/TX`), memory alpha tags, and full 15-character `cw-decode` tickers are completely unaffected.
- **CW TX coexistence with `cw-decode` `1.1.0+`:** When [`cw-decode`](../cw-decode/README.md) `1.1.0+` is actively showing sent CW text (`0x20` payload byte `172` bit `0` set), Page 4 automatically splits horizontally on TX: stock 19×7 meter badge (`x=21..39`) + compact 34-column framed bar (`x=41..74`, 32 inner columns with quarter-scale ticks at `8`/`16`/`24`) + 2-px blank gap (`x=75..76`) + the last 10 CW characters in PANEL's `small_6px` font (`x=77..136`, `y=33..37`). Page 5 softkeys and `LOCK` remain completely untouched; returning to RX expands smoothly back to the full 15-character ticker. Non-CW TX and CW TX with `cw-decode` OFF/idle/yielding keep the full 96-column bar.
- **Safety overlays:** `HI-SWR`, `WAIT`, and pop-up toasts render after the sub-display area, so warnings always appear cleanly on top of the secondary meter.
- **Safe flashing & mixed-flash compatibility:** You can flash MAIN and PANEL in either order. Stock MAIN leaves bytes `168..169` and `172` zeroed so patched PANEL falls straight through to stock rendering; older `cw-decode` `1.0.0` (or builds without `cw-decode`) leave byte `172` zeroed so PANEL draws the full-width bar; older `dual-tx-meter` PANEL `1.0`/`1.1` ignores byte `172` safely. Fresh/erased FRAM (`0xFF`) defaults cleanly to `AUTO`.

## Stacking & compatibility

- **Targets:** MAIN `01-10` **and** PANEL `01-01` (both images are patched).
- **Requires:** [`menu-bus`](../menu-bus/README.md) (MAIN only; PANEL has no dependencies).
- **Conflicts:** None.
- **Stacks cleanly with:** [`cw-decode`](../cw-decode/README.md) `1.1.0+` (automatic Page-4 horizontal split during CW TX via byte `172` bit `0`), upstream [`voltmeter`](https://github.com/fventuri/891flash/tree/main/patch-src/voltmeter) (disjoint hooks on both boards, disjoint wire offsets `168..169` vs `180..181`, disjoint LCD regions Page 4 vs Page 0), [`key-bus`](../key-bus/README.md), [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`shift-multi`](../shift-multi/README.md), [`band-filters`](../band-filters/README.md), and all other published `891flash` mods.

## Technical details

### Cross-board data path (`MAIN` → `PANEL`)

- **MAIN (`0x022F94` hook → `0x54900`):** Runs at the tail of `panel_build_operating_payload` (wrapping `jsr panel_format_status_badge`). When transmitting (and not in alignment mode), lazily loads the persisted Menu `19-14` setting from FRAM `0x5B7E..0x5B7F` into the 4-byte RAM cache (`0xFF9594..0xFF9597`) once per cold boot (defaulting to `0 = AUTO` on erased/invalid FRAM). Resolves either the smart auto-pair or the explicit scale (`0=PO`, `1=ALC`, `2=SWR`, `3=COMP`, `4=ID`), gates bar reads on `tuner_active_flags` bit 1 and hardware PTT (`io_phdr` bit 2), reads the live stock source (`tx_meter_po_bar` `0xFF2402`, `tx_meter_alc` `0xFF2447`, `tx_meter_swr_bar` `0xFF2448`, `meter_calc_comp` `0x02B79A`, or `tx_meter_id` `0xFF244A` — avoiding `meter_update_swr` so `swr_high_debounce_cnt` is never perturbed), and writes `[0x80 | scale, bar_value]` into `0x20` payload offsets `168..169` (`0xFF253C`–`0xFF253D`). On RX or alignment mode, writes `0x00, 0x00` without touching FRAM.
- **PANEL (`0x0024C6` hook → `0x10000`, 232 B):** Wraps `jsr draw_sub_display_area` inside `draw_operating_screen` (zero new PANEL hooks). Reads the forwarded wire bytes at `0xFF2A03`–`0xFF2A04` and `cw-decode`'s flag bit at `0xFF2A07` bit `0`. If mode is `0` or scale `>= 5`, tail-jumps straight to stock `draw_sub_display_area`; otherwise blits the stock 19×7 meter badge (`meter_badge_desc_ptrs` `0x001D10` via `load_sprite_descriptor` + `blit_sprite_7px`) at Page 4 `x=21..39`. When `0xFF2A07` bit `0` is `0`, draws the 98-column framed bar (`x=41..138`, `y=32..38`) with quarter-scale ticks (`24`/`48`/`72`) and a 1-column SWR floor. When `0xFF2A07` bit `0` is `1`, draws a compact 34-column framed bar (`x=41..74`, 32 inner columns, ticks `8`/`16`/`24`, SWR 1-column floor), leaves a 2-px gap (`x=75..76`), and renders the last 10 characters of `op_sub_text_line` (`0xFF2989`) using `load_text_descriptor` (`0x005062`) + `render_text_small_6px` (`0x005814`) at `x=77..136`, `y=33..37`.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` hook | `0x022F94` (`jsr` `panel_format_status_badge`) | Tail of `panel_build_operating_payload`; clear of `voltmeter` (`0x022280`) and `shift-multi` (`0x022F6C`). |
| MAIN `01-10` slot | `0x51034` (`menu-bus` slot 13) | Menu `19-14` (`DUAL TX MTR`) / CAT `EX1914`. |
| MAIN `01-10` cave | `0x54900`–`0x54AE7` (488 B) | Code, Menu Bus ABI 1 descriptor, and 6 × 10 B enum labels. |
| PANEL `01-01` hook | `0x0024C6` (`jsr` `draw_sub_display_area`) | Inside `draw_operating_screen`; clear of `voltmeter` (`0x005A72`). |
| PANEL `01-01` cave | `0x10000`–`0x100E7` (232 B) | High erased arena; 280 B free before `swr-replay` (`0x10200`). |
| `0x20` wire bytes | Writes `168..169` (`MAIN 0xFF253C..3D` → `PANEL 0xFF2A03..04`); reads `172` bit `0` (`PANEL 0xFF2A07`) | Unused stock padding; clear of `eco-dim` (`170`), `meter-avg` (`171`), and `voltmeter` (`180..181`). |
| RAM / FRAM | `4 B` MAIN RAM (`0xFF9594`–`0xFF9597`), `0 B` PANEL RAM, `2 B` FRAM (`0x5B7E`–`0x5B7F`) | Cold-boot magic `'DT'` + persisted Menu `19-14` byte (magic `0xAB`). |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all dual-tx-meter` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
