# One-Button 5 W CW Quick Tune Carrier (`quick-tune`)

MAIN `01-10` patch (requires [`key-bus`](../key-bus/README.md)) that adds a single-action **`[F]` + `[A/B]`** toggle to transmit a clean **5 W unmodulated CW tuning carrier** from **any** operating mode (`SSB`, `CW`, `DATA-U`/`L`, `AM`, `FM`) while showing live **SWR** (and auto-pairing **SWR + PO** when stacked with [`dual-tx-meter`](../dual-tx-meter/README.md)).

> **Status:** Simulator-tested (`cpu` + dual-MCU real-firmware acceptance); **not yet bench-tested on a physical FT-891**. See [`bench-card.md`](bench-card.md) before transmitting on hardware, and always test into a **50 Ω dummy load** with an external wattmeter first.

## Why

Stock FT-891 firmware has no built-in low-power tune button for manual tuners (Elecraft T1, MFJ, Z-Match), non-Yaesu auto-tuners (LDG, Mat-180H), or field EFHW/whip tuning. Operators normally have to switch mode to CW/AM, drop `16-03 HF PWR` to 5 W, switch the meter to SWR, key the radio, and then undo every single step — with a high risk of forgetting to restore power or mode afterwards.

## How it works on the radio

- **Start / toggle off (`[F]` + `[A/B]`):** On the normal receive operating screen, hold **`[F]`** and tap **`[A/B]`** to start a clean **5 W CW carrier** (`min(5 W, active_power)`) while forcing the meter display to **SWR**. Press **`[F]` + `[A/B]`** (or **any** front-panel key) again to stop immediately. *(Using `[A/B]` rather than `[FAST]` avoids conflicting with upstream `fventuri/891flash` `ft891_bandupdown`, which intercepts `[BAND]` and `[FAST]` at `0xCE82` ahead of `key-bus`.)*
- **Hard 10-second auto-stop:** Automatically drops TX cleanly after **10.0 seconds** (`1000 × 10 ms` pulses) so a bumped or forgotten key can never stay keyed.
- **Instant safety aborts:** Immediately drops Quick Tune on:
  - Any front-panel key press. Prefer `[CLAR]` or MULTI: upstream `bandupdown` can still act on `[FAST]` or `[BAND]` release.
  - Any movement of the main VFO tuning dial
  - Mic PTT, MOX, CW key/paddle, rear-panel TX-REQ/DATA PTT, or CAT `TX1;`
  - High-SWR flag (≥ 5.0:1 for six consecutive 10 ms ticks; requires `adc_fwd_power_raw >= 10`) or hardware SWR/PLL alarm
  - ATAS-120A, FC-50, or Service Alignment activation, or sequencer lockout
- **Out-of-band protection:** Calls stock `tx_band_check_update()` before keying; out-of-band frequencies emit the stock error beep and never enter TX.
- **Zero persistent side effects:** Never writes FRAM and never modifies your active operating mode, TX power menu (`16-01`/`16-03`), or TX meter selection (`MTR`). In SPLIT the band check uses the TX VFO and restores the RX working record.
- **Power during teardown:** An abort cancels only the tune request. Another TX source can keep the radio keyed. The 5 W limit stays in force until the sequencer is idle, RF gate is low and TX indication has cleared.
- **Zero coax DC bias:** Never touches ATAS tuner flags (`atas_active_and_tx_flags` / `atas_manual_ctrl_flags`) or the ATAS motor DAC (`rf_dac_ch10`), so SO-239 coax bias stays strictly **0 V DC** — safe for grounded baluns, transformers, and manual/external tuners.

## Stacking & compatibility

- **Requires:** [`key-bus`](../key-bus/README.md) (`f_chord[10]` at `0x40228`, `modal_key[1]` at `0x402A4`).
- **Synergy with [`dual-tx-meter`](../dual-tx-meter/README.md):** Because `quick-tune` updates `panel_meter_mode_byte` (`0xFF2C2E`) to `SWR` before `dual-tx-meter` runs at `0x022F94`, stacking both mods automatically displays **SWR** on the top meter and live **PO** (5 W) on Page 4 during Quick Tune!
- **Conflicts:** None. Stacks cleanly with all other `ft-891-patches` and published `891flash` mods.

## Technical details

| Resource | Address / Size | Purpose |
| --- | --- | --- |
| MAIN flash cave | `0x42500`–`0x427FB` (764 B) | `_qt_f_chord`, `_qt_modal_key`, `_qt_seq_poll`, `_qt_power_cap`, `_qt_meter_bar`, `_qt_meter_badge` |
| `key-bus` slots | `0x40228` (`f_chord[10]`), `0x402A4` (`modal_key[1]`) | `[F]`+`[A/B]` toggle and any-key instant abort |
| MAIN stock hooks | `0x02E670`, `0x02BC42`, `0x02B3FA`, `0x022F5A` (4 × 4 B `jsr`) | Sequencer poll (`tx_poll_data_ptt`), 5 W cap (`tx_power_cap_10w_for_tuner`), SWR bar (`meter_select_tx_display`), SWR badge (`panel_format_function_label`) |
| MAIN scratch RAM | `0xFF9030`–`0xFF9035` (6 B) | 2 B cold-boot `'QT'` magic (`0x5154`), 2 B 10 ms countdown timer (`1000`), `qt_active`, `qt_enc1_snap` |
| External SPI FRAM | `0 B` | — |

## Build & verify

```sh
mise run test-c quick-tune
mise -E h8 run verify-all quick-tune
mise -E h8 run build-patch patches/quick-tune/patch.toml \
  --image /path/to/AH065_M_V0110.bin --stackable --out /tmp/quick-tune.patch.json
```
