# True IPO (`true-ipo`)

Makes the FT-891's existing **IPO** control actually turn off the RF
preamplifier (`RFAMP1`) **without** also engaging the 12 dB attenuator relay
(`RL1001`).

On stock MAIN `01-10`, there is no separate `AMP` switch — turning **IPO** ON
(via F-LIST, a soft key/Shift favorite, or CAT `PA00;`) is supposed to be how
you bypass the preamp. In stock firmware, however, `IPO`-only engages the 12 dB
resistive attenuator (`RL1001`) while leaving `RFAMP1` powered on, producing
the **exact same hardware state as `ATT`-only**. As a result, stock firmware
gives you **no way to turn off `RFAMP1` without also enabling the 12 dB
attenuator**.

`true-ipo` changes MAIN `01-10`'s `rf_frontend_gpio_update` (`0x0280dc`) so
`IPO`-only (`ATT` OFF, `IPO` ON) outputs **`(PD6 = 0, PD7 = 0)`** on Port D
(`0xffff5c`) — silently bypassing `RFAMP1` (`Q1029`) through its PIN-diode
switch with `0 dB` attenuation. No new menus, shortcuts, or settings are added;
all four combinations of existing **IPO** and **ATT** controls become distinct.

> **Radio tested (`1.0.0`).** Verified on a physical FT-891 on 2026-12-23
> (Dist 16 `07JGVFACYR`, video-confirmed by Vilen; see
> [bench-2026-12-23.md](../../docs/bench-2026-12-23.md)): all four `(ATT, IPO)`
> states produce distinct S-meter steps on 20 m USB (`AMP` S7 → True `IPO` S3 →
> `ATT` S3 → `IPO+ATT` S1). Qualitative 4-state S-meter/GPIO behavior is
> verified on real hardware; quantitative MDS/noise-floor and strong-signal IMD
> RF bench measurements remain optional follow-up — see the
> [bench card](bench-card.md).

## How to use it (and A/B compare live without reflashing)

There is no Menu `19-xx` toggle to configure — opt in by selecting `true-ipo`
when building/flashing MAIN, then use the radio's normal **IPO** and **ATT**
controls (F-LIST, bound soft key/Shift favorite, or CAT `PA00;`/`PA01;` and
`RA00;`/`RA01;`):

- **Normal RX (`ATT` OFF, `IPO` OFF / CAT `RA00;PA01;`):** Preamp ON, `0 dB`
  attenuator (stock default).
- **True IPO (`ATT` OFF, `IPO` ON / CAT `RA00;PA00;`):** Preamp OFF (silent
  PIN-diode bypass), `0 dB` attenuator — the fourth state stock never emits.
- **ATT-only (`ATT` ON, `IPO` OFF / CAT `RA01;PA01;`):** Preamp ON, `12 dB`
  attenuator (`RL1001` engaged) — identical to stock `ATT`-only **and** to
  stock `IPO`-only.
- **ATT + IPO (`ATT` ON, `IPO` ON / CAT `RA01;PA00;`):** Preamp OFF, `12 dB`
  attenuator (unchanged from stock).

**Built-in live A/B comparison against stock IPO:** Because `ATT`-only still
outputs `(PD6 = 1, PD7 = 1)` — the exact hardware state stock firmware emitted
for `IPO`-only — you can compare **True IPO `(0, 0)`** directly against **stock
IPO `(1, 1)`** on the same flashed radio without reflashing. Program VFO-A and
VFO-B to the same frequency and mode, set VFO-A to **`IPO`-only** (`RA00;PA00;`)
and VFO-B to **`ATT`-only** (`RA01;PA01;`), and tap `[A/B]` (or send `SV;`).

## Why stock IPO differs (and why it went unnoticed)

Across all of stock MAIN `01-10`, `rf_attenuator_flags` (`0xff2074` bit 0) and
`preamp_and_tag_flags` (`0xff2076` bit 1) drive no S-meter compensation, DSP
gain command, RF DAC, or shift-register bit — their only hardware effect is
writing `(PD6, PD7)` inside `rf_frontend_gpio_update` (`0x0280dc`). Stock maps
the four `(ATT, IPO)` states onto only three `(PD6, PD7)` outputs and never
emits `(0, 0)`:

| UI / CAT state (`ATT`, `IPO`) | Stock `(PD6, PD7)` (`& 0xc0`) | `true-ipo` `(PD6, PD7)` (`& 0xc0`) | `true-ipo` cache (`0xff2014` bits 1..0) | Hardware path & approx. net gain (`true-ipo`) |
| --- | --- | --- | ---: | --- |
| `ATT` OFF (`RA00`), `IPO` OFF / `AMP` ON (`PA01`) | `(0, 1)` (`0x80`) | `(0, 1)` (`0x80`) | `0b01` (`1`) | `0 dB` (`RL1001` bypassed) + `RFAMP1` ON (~`+12 dB`) |
| `ATT` OFF (`RA00`), `IPO` ON / `AMP` OFF (`PA00`) | `(1, 1)` (`0xc0`) | **`(0, 0)` (`0x00`)** | **`0b00` (`0`)** | **`0 dB` (`RL1001` bypassed) + `RFAMP1` bypassed (~`0 dB`, True IPO)** |
| `ATT` ON (`RA01`), `IPO` OFF / `AMP` ON (`PA01`) | `(1, 1)` (`0xc0`) | `(1, 1)` (`0xc0`) | `0b11` (`3`) | `−12 dB` ATT (`RL1001` ON) + `RFAMP1` ON (~`0 dB`; exact stock `IPO` state) |
| `ATT` ON (`RA01`), `IPO` ON / `AMP` OFF (`PA00`) | `(1, 0)` (`0x40`) | `(1, 0)` (`0x40`) | `0b10` (`2`) | `−12 dB` ATT (`RL1001` ON) + `RFAMP1` bypassed (~`−12 dB`) |

Because both `(1, 1)` (`−12 dB` pad + `~12 dB` preamp) and `(0, 0)` (`0 dB` pad
+ preamp bypassed) sit near `~0 dB` net front-end gain (~12 dB below normal RX),
stock `IPO` looks like a ~12 dB drop on the S-meter even though it is clicking
`RL1001` into the 12 dB resistive pad ahead of an active preamp (paying a noise
figure penalty, keeping `Q1029` powered, and routing antenna RF through the
attenuator resistors).

Because stock's downstream comparison against `synth_change_flags` (`0xff2014`
bits `1..0`) already tracks both `PD6` and `PD7` independently, all 12
off-diagonal transitions in the 4×4 state matrix — including direct `IPO`-only
↔ `ATT`-only VFO swaps — now update the 2-bit cache, assert `PM2`
(`io_pmdr` bit 2), and reload `band_change_pulse_timer` (`0xff23d3`) to `14`,
while self-transitions remain silent no-ops.

## Safety and electrical notes

- Both individual switch states are already used by stock firmware: `PD6 = 0`
  (`RL1001` bypassed) is normal RX, and `PD7 = 0` (`RFAMP1` bypassed) is `ATT` +
  `IPO`.
- `RL1001` sits ahead of the PIN-diode-switched BPF bank while `RFAMP1` sits
  after it, and TX drops `RX8` independently for fail-safe `RL1001` dropout.
- **Bug vs. deliberate RF compromise (bench check required):** We cannot tell
  from firmware alone whether Yaesu wrote `(1, 1)` for `IPO`-only by mistake or
  as a deliberate front-end workaround (putting `-12 dB` ahead of the BPF PIN
  diodes and keeping `RFAMP1` buffering the 1st mixer). Before recommending this
  mod broadly, bench testing should compare `(0, 0)` (`IPO`-only) against
  `(1, 1)` (`ATT`-only) for MDS/noise floor, S-meter tracking, and strong
  out-of-band signal IMD/blocking.

## Footprint and stacking

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` flash cave | `0 B` | Pure in-place patch |
| MAIN `01-10` in-place edits | `0x028120` (`70 -> 72`), `0x028128` (`70 -> 72`) | Changes `bset #6` / `bset #7` to `bclr #6` / `bclr #7` in the `(ATT=OFF, IPO=ON)` branch of `rf_frontend_gpio_update` |
| MAIN RAM | `0 B` | Reuses stock `synth_change_flags` (`0xff2014` bits `1..0`) cache |
| FRAM | `0 B` | Uses stock VFO `ATT`/`IPO` flags (100% rollback-safe) |
| Requires / Conflicts | None / None | Stacks cleanly with all local and community patches |
