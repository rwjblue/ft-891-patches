# Quick Tune (`quick-tune`)

For a manual tuner, you might switch to CW, lower the power, select the
SWR meter and then have to put everything back. On MAIN `01-10` with
[`key-bus`](../key-bus/README.md), hold **F** and tap **A/B** on the normal
receive screen to request a CW tuning carrier from SSB, CW, DATA-U/L, AM
or FM. Quick Tune shows SWR and requests the lower of 5 W and your
current power setting.

> **Radio tested (`1.0.0`).** Tested on a physical FT-891 on 2026-12-13;
> output stayed at or below 5 W on an external wattmeter and returned cleanly
> to receive. Always transmit into a rated 50 Ω dummy load or matched antenna.

## How to cancel a tune

Press **F + A/B** again to cancel. In the simulator, the request times
out after 1,000 pulses of 10 ms each. These inputs also cancel it:

- Any front-panel key press. Prefer `[CLAR]` or MULTI: upstream `bandupdown` can still act on `[FAST]` or `[BAND]` release.
- Any movement of the main VFO tuning dial
- Mic PTT, MOX, CW key/paddle, rear-panel TX-REQ/DATA PTT, or CAT `TX1;`
- High-SWR flag (≥ 5.0:1 for six consecutive 10 ms ticks; requires `adc_fwd_power_raw >= 10`) or hardware SWR/PLL alarm
- ATAS-120A, FC-50, or Service Alignment activation, or sequencer lockout

## What the patch checks

- **Band check:** Calls stock `tx_band_check_update()` before keying. The simulated out-of-band case rejects the request. This is not a check of your operating privileges.
- **Settings:** The [acceptance tests](test_acceptance.py) check for unchanged FRAM, operating mode, power and meter selection after tuning. In SPLIT the band check uses the TX VFO and restores the RX working record.
- **Power during teardown:** An abort cancels only the tune request. Another TX source can keep the radio keyed. The patch keeps requesting the power cap until the sequencer is idle, RF gate is low and TX indication has cleared.
- **Coax bias:** The patch does not command the ATAS motor DAC. That does not establish the voltage at the connector. Verify it independently before connecting other equipment.

## Stacking & compatibility

- **Requires:** [`key-bus`](../key-bus/README.md) (`f_chord[10]` at `0x40228`, `modal_key[1]` at `0x402A4`).
- With [`dual-tx-meter`](../dual-tx-meter/README.md), Quick Tune sets `panel_meter_mode_byte` (`0xFF2C2E`) to SWR before the meter routine runs at `0x022F94`. The top meter shows SWR and Page 4 shows PO. Check actual power with an external meter.
- `bandupdown` 1.1 intercepts FAST and short BAND releases at `0xCE82` but lets the stock dispatcher time a BAND hold. Quick Tune uses A/B to avoid this hook. Test the exact combination separately.

## Technical details

| Resource | Address / Size | Purpose |
| --- | --- | --- |
| MAIN flash cave | `0x42500`–`0x427FB` (764 B) | `_qt_f_chord`, `_qt_modal_key`, `_qt_seq_poll`, `_qt_power_cap`, `_qt_meter_bar`, `_qt_meter_badge` |
| `key-bus` slots | `0x40228` (`f_chord[10]`), `0x402A4` (`modal_key[1]`) | `[F]`+`[A/B]` toggle and any-key cancellation |
| MAIN stock hooks | `0x02E670`, `0x02BC42`, `0x02B3FA`, `0x022F5A` (4 × 4 B `jsr`) | Sequencer poll (`tx_poll_data_ptt`), 5 W cap (`tx_power_cap_10w_for_tuner`), SWR bar (`meter_select_tx_display`), SWR badge (`panel_format_function_label`) |
| MAIN scratch RAM | `0xFF9030`–`0xFF9035` (6 B) | 2 B cold-boot `'QT'` magic (`0x5154`), 2 B 10 ms countdown timer (`1000`), `qt_active`, `qt_enc1_snap` |
| External SPI FRAM | `0 B` | — |

## Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator), run `mise -E h8 run verify-all quick-tune` from the repo root. See [private builds](../../CONTRIBUTING.md#build-one-patch) and [the bench card](bench-card.md).
