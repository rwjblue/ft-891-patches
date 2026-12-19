# Mode & Sideband Select (`mode-select`)

**0.3.0 · MAIN 01-10 · Simulator tested only.** Requires [Key Bus](../key-bus/README.md)
1.1 or newer. Works with stock PANEL and DSP. No favorite or key assignment needed.

## Pick a mode

Hold **BAND** until MODE SELECT appears, then release it. Turn the **main VFO
dial or MULTI**. Click **MULTI** or press **BAND** to choose the highlighted mode.
You can change knobs mid-selection. The VFO dial moves one cell per 16 counts (stock needs 64).
Normal tuning is unchanged.

In VFO mode, choosing **SSB** opens **SSB SIDEBAND** with **AUTO** highlighted.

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
sideband in the picker restores 11-07 to AUTO so your VFO choice takes effect.
Memory and QMB recall keep the stock SSB path. Other modes keep their own
settings.

## Pick a band

When BAND SELECT is available, tap BAND, turn either knob, then click MULTI or
press BAND again to accept. With Band Up/Down installed, tapping BAND still steps up and
FAST+BAND still steps down instead of opening that picker.

## Implementation and verification

Key Bus modal slot 5 handles MULTI and BAND down; turn slot 2 shares the stock
direction flag. The stock popup timer no longer counts down. Four in-place edits
make a VFO dial step 16 counts and drop the leftover count after each step. Stock PANEL draws the grid. One byte at `0xff908f` holds the temporary
picker state. Stock mode handlers update the VFO record, not a new FRAM slot.
Only a confirmed selection with a fixed override saves Menu 11-07.

The effective-mode hook preserves eligible AUTO SSB IDs for the display,
synthesizer and DSP. The pitch calculation still uses the stock frequency rule
in AUTO, so a direct flip does not move the dial by two CW pitches. When
leaving CW with a fixed override, unwind the pitch before clearing the override.
See [patch.toml](patch.toml) for addresses.

Run `mise -E h8 run verify-all mode-select`, then the [dual-MCU tests](../../CONTRIBUTING.md#dual-mcu-acceptance-tests-running-locally-requires-your-own-stock-firmware)
with filters `mode-select recommended_pack`. Follow the [receive-only bench card](bench-card.md)
for physical confirmation. Tracking: [#38](https://github.com/rwjblue/ft-891-patches/issues/38).
