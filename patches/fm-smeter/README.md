# FM DSP S-Meter Path (`fm-smeter`) · MAIN 01-10

![RadioSim FT-891 LCD showing Menu 19-32 FM SMETER set to DSP](../../docs/screenshots/fm-smeter.png)

[Issue #383](https://github.com/rwjblue/ft-891-patches/issues/383)
· [Test checklist](bench-card.md)

On stock MAIN `01-10`, FM and FM-N receive use two different S-meter sources:
the front-panel LCD reads analog `AN2` through the coarse 3-point
`07-01..07-03` alignment curve (which can read several S-units optimistic
compared to SSB), while CAT `SM0;` / `RM1;` and all other modes interpolate the
DSP S-meter average (`dsp_rx_smeter_avg`) through the 11-point `05-01..05-11`
calibration curve.

`fm-smeter` adds opt-in **Menu `19-32 FM SMETER`** (CAT `EX1932`, default
**`STOCK`**). Choosing **`DSP`** routes FM and FM-N LCD S-meter readings
through the same stock DSP S-meter interpolation path used by SSB and CAT
`SM0;` so the LCD bar and CAT readout agree.

> **Simulator tested (`0.1.0`).** Verified in host C, H8SX CPU sim, and
> Dual-MCU RadioSim acceptance. Physical radio bench verification pending; see
> [bench-card.md](bench-card.md).

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-32` — `FM SMETER` (CAT `EX1932`)

Choose whether FM and FM-N LCD S-meter uses stock analog AN2 or the 11-point DSP S-meter path matching CAT SM0;.

- **Kind:** `enum` · **Default:** `STOCK` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `STOCK` | Stock FM LCD S-meter via analog AN2 and 07-01..07-03 alignment (default). |
| `1` | `DSP` | Route FM and FM-N LCD S-meter through dsp_rx_smeter_avg and 05-01..05-11 calibration to match CAT SM0;. |

<!-- menu-settings:end -->

## Operator Behavior & Safety

- **Opt-in default (`STOCK`):** Fresh installs keep stock analog `AN2` FM LCD
  S-meter behavior until you select `DSP` in Menu `19-32` or send `EX19321;`.
- **Service Alignment bypass:** Automatically falls back to the stock FM path
  whenever Service Alignment Mode (`radio_mode_flags` bit 7) is active so
  factory `07-01..07-03` FM alignment remains untouched.
- **Zero squelch, scan, or TX side effects:** Wraps only the single
  `synth_rx_mode_is_fm` call inside `meter_calc_rx_smeter` (`0x02B678`). FM
  squelch (`AN0`), scan threshold (`AN1`), and TX forward power (`AN2` during
  TX) are untouched.
- **Automatic composition:** Because `meter_calc_rx_smeter` feeds
  `rx_smeter_bar` upstream of display formatting, stock RX peak hold (`02-05`),
  [`s-meter-hold`](../s-meter-hold/README.md), and
  [`meter-avg`](../meter-avg/README.md) pick up the DSP FM S-meter reading
  automatically.
- **Persistence:** Saves in 2 B external SPI FRAM (`0x5EDC..0x5EDD`). Press
  `[CLAR]` while editing `19-32` and click `[MULTI]` (or send `EX19320;`) to
  return to `STOCK`.

## Allocations

- **Requires:** [`menu-bus`](../menu-bus/README.md) (`19-32` / `0x5107C`)
- **MAIN flash cave:** `0x4E300` (see [`patch.toml`](patch.toml))
- **MAIN scratch RAM:** `0xFF9980..0xFF9983` (4 B: cold-boot magic + mode + pad)
- **External SPI FRAM:** `0x5EDC..0x5EDD` (2 B: magic `0xA5` + mode `0|1`)
- **PANEL / DSP flash:** `0 B`
