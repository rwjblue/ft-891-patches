# Mode & Sideband Select (`mode-select`)

![RadioSim FT-891 LCD strip showing the MODE SELECT grid, SSB SIDEBAND (LSB / AUTO / USB) picker, and confirmed Memory Tune USB result](../../docs/screenshots/mode-select.png)

**1.2.0 · MAIN 01-10 · Simulator tested (`1.0.0` radio tested).** Requires [Key Bus](../key-bus/README.md)
1.1 or newer. Works with stock PANEL and DSP. Hold **BAND** works standalone with no favorite, key assignment, or Function Pages dependency; when [Function Pages 1.2+](../function-pages/README.md) is installed, **MODE** (`TOOL:MODE`, code `0xa8`) also appears on **MODS** and can be bound to plain **A/B/C**, **F + A/B/C**, or **F + MULTI**.

## Pick a mode

Hold **BAND** until MODE SELECT appears, then release it. Turn the **main VFO
dial or MULTI**. Click **MULTI** or press **BAND** to choose the highlighted mode.
You can change knobs mid-selection. The VFO dial moves one cell per 16 counts (stock needs 64).
Normal tuning is unchanged.

In VFO, QMB recall, Memory (`001`–`099`), Memory Tune (`MT`), and PMS
(`P1L`–`P9U` / `PMS-MT`), choosing **SSB** opens **SSB SIDEBAND** with **AUTO**
highlighted. Read-only 5 MHz (`501`–`513`) and `EMG` channels keep the stock
SSB path.

| To choose | From the center cell |
| --- | --- |
| LSB | Turn left one step. Click MULTI. |
| AUTO | Click MULTI to use the standard sideband for this frequency. |
| USB | Turn right one step. Click MULTI. |

**Nothing times out.** Both screens, and BAND SELECT, stay open until you click
MULTI, press BAND or cancel. To cancel without a change, press **F** or transmit.
Stock and 0.2 also accept the highlighted cell after half a second. This version
does not.

## What the radio remembers

With **Menu 11-07 SSB BFO = AUTO**, each band on each VFO remembers its own
sideband across band changes, A/B swaps and restarts. For example, choose USB
on 40 m VFO A without changing 40 m VFO B or 80 m. CAT `MD02;` (USB) and
`MD01;` (LSB) make the same per-VFO change. `MD0;` reports the selected mode.

**AUTO in the picker is a one-time choice**: USB from 5 MHz up to but not
including 5.5 MHz, and at 10 MHz or higher; LSB elsewhere. Tuning through a
boundary no longer flips sidebands. Use BAND to recall a band's saved choice.

**A fixed 11-07 setting still overrides all bands and both VFOs**, including
CAT requests. You can set it from the menu or [Favorites](../menu-favorites/README.md).
If upgrading from 0.1.0, check for an existing override. Confirming **any**
sideband in VFO restores 11-07 to AUTO so your VFO choice takes effect.

**Non-VFO operating contexts** follow stock FT-891 storage rules while giving you
direct `LSB / AUTO / USB` control without a CW pitch jump:

- **QMB recall:** applies LSB/USB directly and stays in QMB at the same
  frequency. The stored QMB slot stays untouched (power cycling or re-recalling
  QMB reloads the original slot).
- **Memory (`M-CH` `001`–`099`) and `PMS` (`P1L`–`P9U`):** confirming a
  sideband promotes to Memory Tune (`MT`) and writes only the temporary `MT`
  record, leaving the stored memory channel untouched. Tapping **V/M** returns
  to the original stored channel.
- **Memory Tune (`MT`) and `PMS-MT`:** updates the active `MT` / `PMS-MT`
  record in place at the exact frequency (no `±2 × CW pitch` jump or PMS edge
  wrap).
- **Read-only 5 MHz (`501`–`513`) and `EMG`:** stock blocks mode changes on
  these channels, so **SSB** skips the sideband picker and keeps the stock path.
- **Fixed Menu 11-07 preservation:** stock ignores Menu 11-07 in QMB, Memory,
  `MT`, and `PMS-MT`, so confirming a sideband there does not overwrite a fixed
  VFO 11-07 setting. Other modes keep their own settings.

## Bind Mode Select to a hotkey (optional)

When [Function Pages 1.2+](../function-pages/README.md) is installed alongside `mode-select`, **MODE** (`TOOL:MODE`, `0xa8`) appears automatically on the **MODS** grid (on Page 2 if more than six MODS tools are installed) without making Function Pages a hard requirement for standalone hold-**BAND** use:

- **Launch from MODS:** tap **F** through F-LIST to **MODS**, highlight **MODE**, and click **MULTI**.
- **Plain soft key (`A` / `B` / `C`):** with [Soft-key pages 2.4+](../softkey-pages/README.md), highlight **MODE** on **MODS** and hold **A**, **B**, or **C** (or assign `TOOL:MODE` via CAT `FK01W`).
- **Shift favorite (`F + A/B/C`):** with [Menu Favorites 1.15+](../menu-favorites/README.md), highlight **MODE** on **MODS** and press **F + A/B/C** (works with or without Soft-key pages).
- **Shift MULTI (`F + MULTI`):** with [Shift MULTI 0.8+](../shift-multi/README.md), highlight **MODE** on **MODS** and press **F + MULTI** (works with or without Soft-key pages). Turning **F + MULTI** stays a safe no-op; pushing **F + MULTI** on RX opens **MODE SELECT**.

Releasing **F** and the second key in either order leaves **MODE SELECT** open. Hotkey launches enforce full RX/screen guards (blocked during TX, Menu, scope, or other open popups/lists).

## Pick a band

When BAND SELECT is available, tap BAND, turn either knob, then click MULTI or
press BAND again to accept. With Band Up/Down installed, tapping BAND still steps up and
FAST+BAND still steps down instead of opening that picker.

## Implementation and verification

Key Bus modal slot 5 handles MULTI and BAND down; turn slot 2 shares the stock
direction flag. Optional Function Pages 1.2+ extended slot 6 (`0x49e80`,
descriptor `0x49e38`, permanent code `0xa8` / `TOOL:MODE`) exposes `_select_tool`
(`DRAW`, `SELECT` → `CLOSE`, `RUN_RX` and `SHORTCUT`) while remaining inert if
Function Pages is not installed. The stock popup timer no longer counts down. Four in-place edits
make a VFO dial step 16 counts and drop the leftover count after each step. Stock PANEL draws the grid. One byte at `0xff908f` holds the temporary
picker state. Stock mode handlers update the VFO record, not a new FRAM slot.
Only a confirmed selection with a fixed override saves Menu 11-07.

The effective-mode hook preserves stored SSB IDs whenever Menu 11-07 is AUTO
(or in non-VFO contexts where stock already honors the stored ID) for the
display, synthesizer and DSP. The pitch calculation uses the stock frequency
rule whenever per-record SSB is active, so direct LSB ↔ USB flips in VFO, QMB,
Memory, MT, and PMS-MT do not shift the dial by two CW pitches (or wrap past a
PMS edge). When leaving CW in VFO with a fixed 11-07 override, unwind the pitch
before clearing the override. See [patch.toml](patch.toml) for addresses.

Run `mise -E h8 run verify-all mode-select`, then the [dual-MCU tests](../../CONTRIBUTING.md#dual-mcu-acceptance-tests-running-locally-requires-your-own-stock-firmware)
with filters `mode-select recommended_pack`. Follow the [receive-only bench card](bench-card.md)
for physical confirmation. Tracking: [#38](https://github.com/rwjblue/ft-891-patches/issues/38), [#295](https://github.com/rwjblue/ft-891-patches/issues/295).
