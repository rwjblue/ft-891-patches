# US 60 m VFO Operation (MAIN 01-10)

![RadioSim FT-891 LCD strip showing the 60M / 9W contiguous sub-band badge at 5.35850 MHz and 60M / CH1 channel badge at 5.33200 MHz](../../docs/screenshots/us-60m-vfo.png)

Enables simplex VFO transmit on an unmodified US FT-891 across the 2026 US 60 m allocation (47 CFR §§97.303, 97.307, 97.313, effective February 13, 2026), without a hardware modification or general-coverage TX unlock. No new controls, PANEL changes, scratch RAM, or FRAM. Simulator tested only; **transmits**.

Build with [Badge Bus](../badge-bus/README.md) and [Display Bus 0.2](../display-bus/README.md).

## Operating behavior

Applies **only** on positively identified unmodified US units (`(jumper_config_lo & 0x67) == 0x00 && (region_band_config_flags & 0xE0) == 0xA0`), outside Service Alignment and LCD/LED test modes. Non-US, MARS-unlocked, and expanded-band radios fall straight through to stock.

### VFO transmit eligibility (plain VFO, simplex only)

Requires plain VFO (`(vfo_memory_mode_flags & 0x7E) == 0`), `SPLIT` off, `XIT`/`TRX` clarifier inactive (`RIT` allowed), and `CW AUTO MODE` (`07-12`) inactive. VFO keeps standard suppressed-carrier display for smooth tuning and CAT/WSJT-X compatibility; factory presets `M-501..M-510` and menu `11-09` remain stock.

| Mode | 4 Discrete 100 W Channels | Contiguous 9.15 W ERP Sub-band (`5351.5–5366.5 kHz`) |
| --- | --- | --- |
| **CW-U / CW-L** | Exact centers: `5332.0`, `5348.0`, `5373.0`, `5405.0 kHz` | `5351.8–5366.2 kHz` (±300 Hz edge guard) |
| **USB / DATA-U** | Exact suppressed carriers: `5330.5`, `5346.5`, `5371.5`, `5403.5 kHz` | `5351.5–5363.5 kHz` (keeps upper sideband inside `5366.5 kHz`) |
| **LSB, AM, FM, DATA-L, RTTY** | Inhibited (stock) | Inhibited (stock) |

Gaps, guard edges, `SPLIT`, `XIT`/`TRX` clarifier, ordinary memories, and disallowed modes stay stock-inhibited. Live-TX VFO dial stepping stops at the guarded edges, and mid-TX mode/frequency changes drop the RF carrier gate immediately.

### Runtime + CAT-reported 9 W power cap

Whenever `synth_tx_effective_hz` (`0xFF23A6`) lies in `5351.5–5366.5 kHz` on an unmodified US unit (outside Service Alignment Mode) — covering both VFO and obsolete 100 W presets **`M-503` / `M-508`** (`5358.5 kHz`) — `tx_power_get_effective` (`0x02BBDA`) clamps to `min(configured_power, 9 W)`:

- Clamps actual RF power DAC/ALC output without mutating FRAM `16-01`/`16-03`.
- CAT `PC;` reports `PC009;` (or `PC005;`–`PC008;` if set lower), and CAT Auto-Info (`AI1;`) emits `PC009;` on entry and restores your HF setting (`PC050;`/`PC100;`) on exit.
- Composes cleanly upstream of [TX Bus](../tx-bus/README.md) (`0x02BC42`): Quick Tune uses the lower of its configured ceiling and 9 W, SWR Sweep keeps its 5 W cap, and stock ATAS / FC-50 tuning drops from 10 W to 9 W inside the sub-band.

> **Operator responsibility:** A 9 W transmitter cap does not guarantee legal 9.15 W ERP (15 W EIRP). Account for antenna gain, feedline loss, emission bandwidth (≤ 2.8 kHz; menu `11-09` ≥ `1`), license class, and secondary-status sharing requirements.

### Badge Bus status (slot 3, `0x4D00C`)

Driven by the same eligibility classifier as TX:

- Eligible VFO discrete channels: **`60M` / `CH1`**, **`CH2`**, **`CH4`**, **`CH5`** (compact `CH1`–`CH5`).
- Eligible VFO sub-band or **`M-503` / `M-508`**: **`60M` / `9W `** (compact `9W `).
- All other frequencies, modes, `SPLIT`/`XIT`, gaps, guard edges, and `M-501/502/504/505/506/507/509/510`: withdrawn.

## Footprint and hooks

- MAIN code: 592 bytes at `0x4F000`. Scratch RAM: 0 B. FRAM: 0 B.
- MAIN hooks: `0x026BA0`, `0x027594` (`vfo_check_tx_freq_allowed`), `0x02BBEC` (`tx_power_get_effective`).
- Badge Bus slot 3: `0x4D00C`.

[Issue #99](https://github.com/rwjblue/ft-891-patches/issues/99) · [Checks](bench-card.md)
