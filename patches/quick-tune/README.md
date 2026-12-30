# Quick Tune (`quick-tune`)

![RadioSim FT-891 LCD strip showing active 5W CW tune (AUTO 30s with SWR meter) and auto-stop STABLE centered toast](../../docs/screenshots/quick-tune.png)

**Quick Tune 2.6 is simulator-only.** Menu 19 now controls the carrier for
**MODS → QTUNE** (which replaced **F + A/B**). The [2026-12-13 radio
check](../../docs/bench-2026-12-13.md) covered 1.0 only. It does not qualify
this version or the new display.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-11` — `QTUNE PWR (W)` (CAT `EX1911`)

Quick Tune power ceiling in watts. Never raises a lower operating power.

- **Kind:** `int` · **Range:** `5–10 W` · **Default:** `5 W`

### Menu `19-12` — `QTUNE TIME` (CAT `EX1912`)

AUTO stops on steady low indicated SWR or after 30 seconds. Fixed times ignore low readings. Press again to cancel.

- **Kind:** `enum` · **Default:** `AUTO` (`8`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `2s` | Fixed 2-second CW carrier (ignores low SWR). |
| `1` | `3s` | Fixed 3-second CW carrier (ignores low SWR). |
| `2` | `5s` | Fixed 5-second CW carrier (ignores low SWR). |
| `3` | `10s` | Fixed 10-second CW carrier (ignores low SWR). |
| `4` | `15s` | Fixed 15-second CW carrier (ignores low SWR). |
| `5` | `20s` | Fixed 20-second CW carrier (ignores low SWR). |
| `6` | `25s` | Fixed 25-second CW carrier (ignores low SWR). |
| `7` | `30s` | Fixed 30-second CW carrier (ignores low SWR). |
| `8` | `AUTO` | Stop early on steady low SWR (<= 1.5:1) or time out after 30 seconds (default). |

<!-- menu-settings:end -->

## Set the power ceiling and time

Hold F for Menu, select a row with MULTI, press to edit, turn to choose and
press again to save. CLAR while editing resets that row. Editing never starts
TX. Settings are global and apply to the next request, including assigned keys
(for example, CAT `EX191108;` sets 8 W and `EX19128;` selects `AUTO`).

The power setting is a ceiling, not measured output. A lower operating or
band limit still wins. Check the tuner's input limits before increasing it.
Some external tuners (such as `ATU-100`, `CG-3000`, `KAT500`, and `AH-4`)
often need `8–10 W` in `19-11` to trigger and settle reliably.

### AUTO or fixed time?

**AUTO** gives an external tuner up to 30 seconds. It ignores the first half
second of indicated TX, then looks for at least half a second of steady low
SWR (no higher than 1.5:1, spread at most 0.1). `AUTO 27s` shows the time
left before timeout, not an estimate of when the tuner will finish.
`STABLE` means Quick Tune withdrew its request early. It does not mean the
tuner finished, the match is verified or the radio is back in RX.

Use a **fixed time** to tune by hand through a dip, or if your tuner can
pause at a good reading before finishing. A saved fixed time from 2.4 stays
fixed after upgrading. Select AUTO or reset 19-12 with CLAR to change it.

## Requesting a carrier

**Pressing MULTI on QTUNE requests transmission immediately.** There is no
confirmation screen. Check the frequency and mode before opening F-LIST.
In SPLIT, check the transmit VFO separately. Always use a rated 50 Ω dummy
load or matched antenna.

Tap **F** through F-LIST to **MODS**. Turn MULTI to highlight **QTUNE**.
Highlighting alone does nothing, and MODS remembers the cursor until restart.
Press MULTI once. The grid closes and Quick Tune checks for idle RX and an
allowed transmit frequency. A rejected request is not queued for later.

With [Function Pages 1.1+ hotkeys](../function-pages/README.md#assign-mods-or-a-tool-to-any-hotkey),
bind QTUNE to a plain key (hold `A`/`B`/`C` on QTUNE with Soft-key pages), a
Shift favorite (`F + A/B/C` with Menu Favorites 1.14+, no Soft-key pages
required), or Shift MULTI (`F + push MULTI` with Shift MULTI 0.8+; `F + turn
MULTI` stays a safe no-op). **Pressing the assigned hotkey on idle RX requests
transmission immediately**, just like pushing MULTI on the tool. Don't press it
to preview the assignment (hold `F` alone to preview Shift bindings).

Quick Tune requests a CW carrier at the lower of the ceiling and the active power
setting and leaves the operating mode alone. `TUNE 7s`, for example, shows
whole seconds remaining, rounded up from the existing carrier timeout. The
banner temporarily covers part of the main frequency readout, not the SWR bar.
Holding or releasing the opening press does not restart the timer. Press
MULTI again to stop. Fixed times ignore low SWR.

## How to cancel a tune

Tap **CLAR** to stop. The request timer counts 10 ms pulses from the start
request, not from the first RF output. These inputs also cancel it:

- Any front-panel key press. Prefer `[CLAR]` or MULTI: upstream `bandupdown` can still act on `[FAST]` or `[BAND]` release.
- Any movement of the main VFO tuning dial
- Mic PTT, MOX, CW key/paddle, rear-panel TX-REQ/DATA PTT, or CAT `TX1;`
- Hardware SWR/PLL fault alarm (`swr_display_flags` bit 6). Transient stock `Hi-SWR` (≥ 5.0:1, bit 4) does not abort Quick Tune so external ATUs can finish a cold hunt while stock ALC protects the finals; stock `Hi-SWR` still takes display priority and blocks `AUTO` `STABLE` until SWR drops.
- ATAS-120A, FC-50, or Service Alignment activation, or sequencer lockout

When the screen is free, `TIMEOUT` means the request expired, `CANCEL` means
it was stopped by a control, and `INTERRUPT` means another TX source took
priority. `STOPPED` is the fallback for other stops, such as a protective
interlock. Stock overlays (including `Hi-SWR` and `WAIT`) take priority. These
messages last at most about 1.5 seconds and describe **only the Quick Tune
request**. They do not tell you the radio is receiving, that the load is
matched, or how much power is coming out.

## What the patch checks

- **Band check:** Calls stock `tx_band_check_update()` before keying. The simulated out-of-band case rejects the request. This is not a check of your operating privileges.
- **Settings:** The [acceptance tests](test-acceptance.ts) check that tuning preserves FRAM, operating mode, power and meter selection. Stock F-LIST navigation can save the last real page before you select QTUNE. In SPLIT the band check uses the TX VFO and restores the RX working record.
- **Power during teardown:** An abort cancels only the tune request. Another TX source can keep the radio keyed. The patch keeps requesting the power cap until the sequencer is idle, RF gate is low and TX indication has cleared.
- **Coax bias:** The patch does not command the ATAS motor DAC. That does not establish the voltage at the connector. Verify it independently before connecting other equipment.

## Stacking & compatibility

- **Requires:** MAIN 01-10, [Function Pages](../function-pages/README.md) 0.5, [Key Bus](../key-bus/README.md) 1.1, [Menu Bus](../menu-bus/README.md), [SWR Meter](../swr-meter/README.md), [TX Bus](../tx-bus/README.md) 0.9, [Display Bus](../display-bus/README.md) 0.1 and [Lifecycle Bus](../lifecycle-bus/README.md). The countdown and stop feedback use the stock PANEL. No PANEL patch or scratch lease. Build together from stock, never over an earlier Quick Tune.
- With [`dual-tx-meter`](../dual-tx-meter/README.md), Quick Tune sets `panel_meter_mode_byte` (`0xFF2C2E`) to SWR before the meter routine runs at `0x022F94`. The top meter shows SWR and Page 4 shows PO. Check actual power with an external meter.
- `bandupdown` 1.1 intercepts FAST and short BAND releases at `0xCE82` but lets the stock dispatcher time a BAND hold. Quick Tune checks both keys in the debounced matrix. Test the exact combination separately.

## Technical details

| Resource | Address / Size | Purpose |
| --- | --- | --- |
| MAIN code and labels | 1,412 B at `0x4A000` + 8 B descriptor at `0x49E08` | [Modal key and meter hooks](entry.s), [MODS selection](tool.s), [operating text](display.s), [menu settings](menu.s). |
| Function Pages | `0x49004` (tool 1) | SELECT closes F-LIST before RUN_RX checks whether to start. |
| Key Bus | `0x402A4` (modal 1) | Cancel on a new press or chord. Soft-key pages handles assigned keys. |
| MAIN stock hooks | `0x02B3FA`, `0x022F5A` | SWR bar and badge. Display Bus slot 1 (`0x44304`) adds the top-center banner after stock and Favorites overlays. |
| MAIN scratch RAM | 16 B at `0xFF957C` | Settings cache and AUTO window. [TX Bus](../tx-bus/README.md) owns the request and notice state, sequencer and power hooks. |
| External SPI FRAM | 4 B at `0x5B78` | Signature, watts, time index and check byte. Invalid records use defaults without writeback. |

### Which readings count?

[The observer](auto.s) runs at the TX meter hook, not on CAT reads. On MAIN
01-10 the scheduler samples reflected then forward power before that hook.
Use the raw pair and band correction: [a zero bar can be misleading](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/studies/tx-meters.md#when-a-zero-is-not-a-match).
Each half second requires 50 consecutive intervals and at least 500 scheduler
milliseconds. Missed pulses or gaps over 15 ms restart qualification. Weak,
clipped, uncalibrated, high or warning readings cannot complete a window.
The spread uses the lowest floor and highest ceiling in tenths. A drop below
80% of peak valid forward counts after startup also blocks completion. That
is a conservative check for falling power, not a calibrated foldback detector.
Without a qualifying window the normal timeout and interlocks still apply.

## Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all function-pages menu-bus swr-meter tx-bus quick-tune` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
