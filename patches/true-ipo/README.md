# True IPO (`true-ipo`)

Changes MAIN `01-10`'s `rf_frontend_gpio_update` (`0x0280dc`) so turning on
**IPO** by itself (`ATT` OFF, `IPO` ON) outputs **`(PD6 = 0, PD7 = 0)`** on
Port D (`0xffff5c`) — bypassing `RFAMP1` (`Q1029`) silently through its
PIN-diode switch without dropping mechanical relay `RL1001` into the 12 dB
resistive attenuator (`R1002`/`R1003`).

> **Simulator tested only (`cpu`).** Verified in host C unit tests, the H8SX
> CPU simulator, and full dual-MCU `RadioSim` acceptance tests (F-LIST, CAT,
> VFO A/B swaps, power-cycle persistence, TX/RX round-trip, and Recommended
> stack coexistence). **Physical bench RF verification of MDS/noise floor,
> S-meter behavior, and strong out-of-band signal IMD is still pending** — see
> the [bench card](bench-card.md).

## Why stock IPO differs

In stock MAIN `01-10`, `rf_frontend_gpio_update` (`0x0280dc`) maps the four
`(ATT, IPO)` UI/CAT states onto only three `(PD6, PD7)` Port D states and
never emits `(0, 0)`. Both single-button states (`IPO`-only and `ATT`-only)
write `(PD6 = 1, PD7 = 1)` (`0xc0`), so turning on `IPO` alone engages the
12 dB attenuator relay (`RL1001`) while leaving `RFAMP1` on; `RFAMP1` is only
bypassed when both `ATT` and `IPO` are enabled together.

## Truth table (`io_pddr` bits 7..6)

| UI / CAT state (`ATT`, `IPO`) | Stock `(PD6, PD7)` (`& 0xc0`) | `true-ipo` `(PD6, PD7)` (`& 0xc0`) | `true-ipo` cache (`0xff2014` bits 1..0) | Hardware intent |
| --- | --- | --- | ---: | --- |
| `ATT` OFF (`RA00`), `IPO` OFF / `AMP` ON (`PA01`) | `(0, 1)` (`0x80`) | `(0, 1)` (`0x80`) | `0b01` (`1`) | 0 dB (`RL1001` bypassed), `RFAMP1` ON |
| `ATT` OFF (`RA00`), `IPO` ON / `AMP` OFF (`PA00`) | `(1, 1)` (`0xc0`) | **`(0, 0)` (`0x00`)** | **`0b00` (`0`)** | **0 dB (`RL1001` bypassed), `RFAMP1` bypassed (True IPO)** |
| `ATT` ON (`RA01`), `IPO` OFF / `AMP` ON (`PA01`) | `(1, 1)` (`0xc0`) | `(1, 1)` (`0xc0`) | `0b11` (`3`) | 12 dB ATT (`RL1001` ON), `RFAMP1` ON |
| `ATT` ON (`RA01`), `IPO` ON / `AMP` OFF (`PA00`) | `(1, 0)` (`0x40`) | `(1, 0)` (`0x40`) | `0b10` (`2`) | 12 dB ATT (`RL1001` ON), `RFAMP1` bypassed |

Because stock's downstream comparison against `synth_change_flags` (`0xff2014`
bits `1..0`) already tracks both `PD6` and `PD7` independently, all 12
off-diagonal transitions in the 4×4 state matrix — including direct `IPO`-only
↔ `ATT`-only transitions — now update the 2-bit cache, assert `PM2`
(`io_pmdr` bit 2), and reload `band_change_pulse_timer` (`0xff23d3`) to `14`,
while self-transitions remain silent no-ops.

## Safety and electrical notes

- Both individual switch states are already used by stock firmware: `PD6 = 0`
  (`RL1001` bypassed) is normal RX, and `PD7 = 0` (`RFAMP1` bypassed) is `ATT` +
  `IPO`.
- `RL1001` and `RFAMP1` sit on opposite sides of the BPF bank, and TX drops
  `RX8` independently for fail-safe `RL1001` dropout.
- Before recommending this mod broadly, bench testing should measure MDS / noise
  floor, S-meter readings, and strong out-of-band signal IMD comparing `(0, 0)`
  against stock `(1, 1)` to confirm whether Yaesu avoided `(0, 0)` due to BPF
  PIN-diode IMD or simply a firmware table choice.

## Footprint and stacking

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` flash cave | `0 B` | Pure in-place patch |
| MAIN `01-10` in-place edits | `0x028120` (`70 -> 72`), `0x028128` (`70 -> 72`) | Changes `bset #6` / `bset #7` to `bclr #6` / `bclr #7` in the `(ATT=OFF, IPO=ON)` branch of `rf_frontend_gpio_update` |
| MAIN RAM | `0 B` | Reuses stock `synth_change_flags` (`0xff2014` bits `1..0`) cache |
| FRAM | `0 B` | Uses stock VFO `ATT`/`IPO` flags (100% rollback-safe) |
| Requires / Conflicts | None / None | Stacks cleanly with all local and community patches |
