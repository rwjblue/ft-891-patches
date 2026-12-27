# SWR Audio Tone (`swr-tone`)

Optional local falling-pitch SWR audio cue shared across [**Quick Tune**](../quick-tune/README.md) and [**SWR Sweep**](../swr-sweep/README.md), designed for hands-free manual antenna tuning without staring at the LCD.

> **Simulator tested (`cpu`) — physical RF-isolation bench check required before on-air use.**
> Verify zero TX modulation leakage on a dummy load with a second receiver / SDR across CW, USB, LSB, FM, AM, and DATA-U before transmitting on an antenna (see [`bench-card.md`](bench-card.md)).

- **Target:** `MAIN 01-10` only (`0 B` PANEL flash, `DSP` untouched)
- **Requires:** [`tx-bus`](../tx-bus/README.md), [`swr-meter`](../swr-meter/README.md), [`menu-bus`](../menu-bus/README.md) (`19-02` / `0x51004`)
- **Zero stock audio DAC or speaker-mute hooks:** leaves `monitor_sync_ph4_mute_gpio` (`0x008B10`) and `io_phdr` bit 4 completely untouched, driving stock TPU3 (`sidetone_pwm_enable` `0x01EA30`, `sidetone_stop` `0x01EA62`) and stock `audio_dac_ch8_beep_moni_vol` (`0x02C06E`) directly.

<!-- menu-settings:start -->

## Menu Settings

### Menu `19-02` — `SWR TONE` (CAT `EX1902`)

Play a falling-pitch local audio cue proportional to SWR during Quick Tune and SWR Sweep.

- **Kind:** `bool` · **Default:** `OFF` (`0`)

| Value | Label | Description |
| :---: | --- | --- |
| `0` | `OFF` | Silent tuning (default). |
| `1` | `ON` | Enable local SWR audio pitch cue. |

<!-- menu-settings:end -->

## Operator Controls & Behavior

- **Opt-in toggle (default OFF):** Configure via **Menu `19-02 SWR TONE`** (or CAT **`EX1902`**) to toggle SWR Tone **ON** / **OFF**.
  - Persists across power cycles in 2 B FRAM (`0x5B64..0x5B65`; defaults OFF on erased or corrupt FRAM).
- **Volume:** Follows stock **Menu `05-04 GENERAL BEEP LEVEL`** (`0..100`) across all VFO modes (USB, LSB, DATA, FM, AM, CW), even when **`MONI = OFF`**. Setting `05-04` to `0` silences the cue cleanly.
- **Falling-pitch curve (`480 Hz` – `1040 Hz`):**
  - 31-entry ROM phase-step lookup table (`swr10 = 10..40`, `f(SWR) = 480 * (1040/480)^clamp((SWR - 1) / 3, 0, 1)`):
    - `1.0:1` → `480 Hz`
    - `1.5:1` → `546 Hz`
    - `2.0:1` → `621 Hz`
    - `2.5:1` → `707 Hz`
    - `3.0:1` → `804 Hz`
    - `4.0:1+` → `1040 Hz`
  - Fresh starts from silence load the exact target pitch immediately (no upward glide from 0 Hz); live updates slew smoothly (~14.4 ms time constant on 10 ms pulses) via atomic 16-bit writes to `sidetone_phase_step`.
- **Shared across Quick Tune and SWR Sweep (zero private-RAM coupling):**
  - **Quick Tune (`tx_call(0x0100) == 3`):** Silent during the initial 30 ms carrier settle, then continuous falling pitch tracking live qualified SWR (`reflected == 0` with `forward >= 10` and valid band scale sounds `480 Hz` for a genuine `1.0:1` match).
  - **SWR Sweep (`tx_call(0x0200) == 3`):** Crisp falling-pitch chirp per valid settled frequency point during a live pass (`reflected == 0` gaps and `swr10 >= 30` stay silent, matching `swr-sweep`'s exact rules). Frozen `MULTI` review scroll stays silent in v0.1.

## Strict Silence & Safety Invariants

Silence is never allowed to sound like a good match, and invalid data never leaves the previous tone playing. The cue stops immediately (`sidetone_stop` `0x01EA62`) on the same `main_task_loop` pass whenever any of the following hold:

- Feature disabled (`st_enabled == 0`) or neither Quick Tune nor SWR Sweep is actively requesting TX (`status != 3`)
- TX sequencer not in active state (`tx_rx_seq_state != 3`), TX display bit clear (`wait_display_flags` bit 7 == `0`), or carrier gate low (`io_phdr` bit 2 == `0`)
- Warnings or faults: HI-SWR / PLL unlock (`swr_display_flags & 0x58`), TOT / PLL abort (`rx_busy_flags & 0x1C`)
- Competing TX (`mox_flags & 0xF8`, `cat_control_flags & 0x80`), ATAS (`0xFF2054 & 0xB0`), FC-50 (`0xFF2027 & 0x80`), or Service Alignment (`0xFF2023 & 0x80`)
- Stalled/stale foreground (`tick_elapsed_delta >= 150 ms`, which also resets the 30 ms settle timer)
- Weak forward (`forward < 10`), clipped ADC (`forward == 255` or `reflected == 255`), invalid/erased band scale (`0` or `255`), invalid power group (`> 4`), corrected overflow (`reflected * scale >= 32768`), or overrange (`_swr_sample == 0xFEFE`)
- Stock TPU3 preemption (key beep, alert, CW/RTTY sidetone, 1750 Hz tone): yields immediately to `IDLE` without calling `sidetone_stop()`.

## Allocations

- **MAIN flash cave:** `0x50000` (1,188 B; see [`patch.toml`](patch.toml))
- **MAIN scratch RAM:** `0xFF900C..0xFF9013` (`8 B`: cold-boot magic, enabled, pad, FSM state, ms timer, slewed phase step)
- **External SPI FRAM:** `0x5B64..0x5B65` (`2 B`: magic `0x53` + enabled `0|1`)
- **MAIN hook (1 × 4 B):** `0x0015CA` (`main_task_loop` → `af_rf_sql_control_task` `0x0295E0`)
- **Bus pointer slot (1 × 4 B):** `0x51004` (`menu-bus` Slot 1 / `19-02`)

See the [verification and RF-isolation bench card](bench-card.md).
