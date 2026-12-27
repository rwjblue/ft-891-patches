# Simultaneous Dual TX Meters (`dual-tx-meter`)

Displays **two live transmit meters at once** on the FT-891 operating screen whenever you transmit (for example, **`PO` + `SWR`** for portable/mobile antenna tuning, **`SWR` + `ALC`** when using an external wattmeter, or **`ALC` + `PO`** for SSB and digital audio drive) and automatically restores your stock sub-VFO / Clarifier / memory-tag line the instant you return to receive.

![FT-891 160x48 LCD mockup showing RX (stock + voltmeter in blue) vs TX (simultaneous PO + SWR meters in red + voltmeter)](../../docs/mockups/dual-tx-meter.png)

*(Mockup highlights `voltmeter` in blue and the TX-only secondary meter in red for clarity; both render monochrome black on the actual 160×48 LCD.)*

> **Simulator-tested (`cpu`) for v1.1.0.** Menu `19-14` (`DUAL TX MTR`), CAT `EX1914`, FRAM persistence, explicit secondary meters (`PO`, `ALC`, `SWR`, `COMP`, `ID`), and hotkey binding are verified in host C, H8SX CPU sim, and dual-MCU RadioSim acceptance.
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

- **On RX (and in Service/Alignment mode):** Page 4 stays 100% stock — sub-VFO (`VFO-B`), Clarifier (`CLAR RX/TX`), and memory alpha tags are completely unaffected.
- **Safety overlays:** `HI-SWR`, `WAIT`, and pop-up toasts render after the sub-display area, so warnings always appear cleanly on top of the secondary meter.
- **Safe flashing & PANEL compatibility:** PANEL `01-01` is unchanged from v1.0.0 (`panel_entry.s` already supports all five stock badges `0..4`). You can flash MAIN and PANEL in either order; if only PANEL is flashed, stock MAIN leaves the two wire bytes zeroed and PANEL falls straight through to stock rendering. Fresh/erased FRAM (`0xFF`) defaults cleanly to `AUTO`.

## Stacking & compatibility

- **Targets:** MAIN `01-10` **and** PANEL `01-01` (both images are patched).
- **Requires:** [`menu-bus`](../menu-bus/README.md) (MAIN only; PANEL has no dependencies).
- **Conflicts:** None.
- **Stacks cleanly with:** Upstream [`voltmeter`](https://github.com/fventuri/891flash/tree/main/patch-src/voltmeter) (disjoint hooks on both boards, disjoint wire offsets `168..169` vs `180..181`, disjoint LCD regions Page 4 vs Page 0), [`key-bus`](../key-bus/README.md), [`menu-favorites`](../menu-favorites/README.md), [`softkey-pages`](../softkey-pages/README.md), [`shift-multi`](../shift-multi/README.md), [`band-filters`](../band-filters/README.md), and all other published `891flash` mods.

## Technical details

### Cross-board data path (`MAIN` → `PANEL`)

- **MAIN (`0x022F94` hook → `0x54900`):** Runs at the tail of `panel_build_operating_payload` (wrapping `jsr panel_format_status_badge`). When transmitting (and not in alignment mode), lazily loads the persisted Menu `19-14` setting from FRAM `0x5B7E..0x5B7F` into the 4-byte RAM cache (`0xFF9594..0xFF9597`) once per cold boot (defaulting to `0 = AUTO` on erased/invalid FRAM). Resolves either the smart auto-pair or the explicit scale (`0=PO`, `1=ALC`, `2=SWR`, `3=COMP`, `4=ID`), gates bar reads on `tuner_active_flags` bit 1 and hardware PTT (`io_phdr` bit 2), reads the live stock source (`tx_meter_po_bar` `0xFF2402`, `tx_meter_alc` `0xFF2447`, `tx_meter_swr_bar` `0xFF2448`, `meter_calc_comp` `0x02B79A`, or `tx_meter_id` `0xFF244A` — avoiding `meter_update_swr` so `swr_high_debounce_cnt` is never perturbed), and writes `[0x80 | scale, bar_value]` into `0x20` payload offsets `168..169` (`0xFF253C`–`0xFF253D`). On RX or alignment mode, writes `0x00, 0x00` without touching FRAM.
- **PANEL (`0x0024C6` hook → `0x10000`, 200 B):** Unchanged from v1.0.0. Wraps `jsr draw_sub_display_area` inside `draw_operating_screen`. Reads the forwarded wire bytes at `0xFF2A03`–`0xFF2A04`. If mode is `0` or scale `>= 5`, tail-jumps straight to stock `draw_sub_display_area`; otherwise blits the stock 19×7 meter badge (`meter_badge_desc_ptrs` `0x001D10` via `load_sprite_descriptor` + `blit_sprite_7px`) at Page 4 `x=21..39` and draws a 98-column framed bar graph (`x=41..138`, `y=32..38`) with quarter-scale ticks (`24`/`48`/`72`) and a 1-column SWR floor.

### Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` hook | `0x022F94` (`jsr` `panel_format_status_badge`) | Tail of `panel_build_operating_payload`; clear of `voltmeter` (`0x022280`) and `shift-multi` (`0x022F6C`). |
| MAIN `01-10` slot | `0x51034` (`menu-bus` slot 13) | Menu `19-14` (`DUAL TX MTR`) / CAT `EX1914`. |
| MAIN `01-10` cave | `0x54900`–`0x54AE7` (488 B) | Code, Menu Bus ABI 1 descriptor, and 6 × 10 B enum labels. |
| PANEL `01-01` hook | `0x0024C6` (`jsr` `draw_sub_display_area`) | Inside `draw_operating_screen`; clear of `voltmeter` (`0x005A72`). |
| PANEL `01-01` cave | `0x10000`–`0x100C7` (200 B) | High erased arena; unchanged from v1.0.0. |
| `0x20` wire bytes | Offsets `168..169` (`MAIN 0xFF253C..3D` → `PANEL 0xFF2A03..04`) | Unused stock padding; clear of `voltmeter` (`180..181`). |
| RAM / FRAM | `4 B` MAIN RAM (`0xFF9594`–`0xFF9597`), `0 B` PANEL RAM, `2 B` FRAM (`0x5B7E`–`0x5B7F`) | Cold-boot magic `'DT'` + persisted Menu `19-14` byte (magic `0xAB`). |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all dual-tx-meter` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
