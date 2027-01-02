# Which patch changes what?

Each patch declares its SemVer version and test status in its `patch.toml`
(summarized in the [table below](#stacking-reference)). Try the
[browser simulator](https://ft891.n1rwj.com/simulator.html) with your own stock
update before flashing hardware. For patches already bundled with the updater,
see the [891flash catalog](https://github.com/fventuri/891flash/tree/main/patches).

## Versioning and hardware status

Local patches use SemVer (`MAJOR.MINOR.PATCH`) and key hardware test status to
`MAJOR.MINOR`:

- **Radio tested (`1.0.0`+):** flashed to a physical FT-891 and confirmed working
  in real use (TX patches require a dummy load / wattmeter or antenna check).
  Patch bumps (`1.0.0` → `1.0.1`) keep `Radio tested`; minor or major bumps
  reset to `Simulator tested` until re-verified on hardware.
- **Simulator tested:** passes dual-MCU `RadioSim` acceptance tests;
  this version has not been verified on a physical radio.
- **Known issue:** broken or flaky on hardware.

Session notes live in [2026-12-23](../docs/bench-2026-12-23.md) (`true-ipo`,
`mode-select`, `profiles`, `s-meter-hold`, `voice-memory-repeat`, and
`function-pages`), [2026-12-13](../docs/bench-2026-12-13.md) (`quick-tune`
and `menu-favorites` power rows), and [2026-12-12](../docs/bench-2026-12-12.md)
(MAIN-only `0CC-000QW3` and paired `0CC-000QC7`). Each patch's `bench-card.md`
is a thorough QA checklist for deeper verification and upstreaming.

## Shared MAIN services

- [Lifecycle bus](lifecycle-bus/README.md) calls registered clients after
  the normal scheduler. It does not replace time-sensitive feature hooks.
- [Menu bus](menu-bus/README.md) appends a custom numbered Menu group
  (`19-01`..`19-96`, header `MODS`) with 96 erased descriptor slots, native
  CAT `EX1901`..`EX1996` forwarding, and a 12-byte FRAM accept-defaults bitmap
  (`EX1900;` / `EX1900R<NN>;`) with `[CLAR]` reset-to-accept-defaults. Hidden
  when no consumer registers a slot. Zero PANEL changes or `key-bus` dependency.
- [Badge bus](badge-bus/README.md) fits temporary readings into free side
  slots. It runs after the existing Display Bus clients.
- [Display bus](display-bus/README.md) is included in MAIN firmware builds
  for Menu Favorites and Quick Tune. It shares the final operating frame and
  adds no display or control on its own. Tested only in simulation.
- [TX bus](tx-bus/README.md) manages requests, timeouts and the power lock for
  Quick Tune and SWR Sweep. Installing the service alone adds no TX control.
- [Scratch bus](scratch-bus/README.md) uses lifecycle slot zero to supervise
  one 96-byte temporary workspace. It does not borrow stock scope data.
- [Function pages](function-pages/README.md) adds a virtual MODS grid after
  the last enabled F-LIST page. Hidden unless a tool such as Profiles or Quick Tune is
  installed. Requires key-bus 1.1 and lifecycle-bus, not scratch-bus.

See the [consumer registry](#main-bus-consumers) below. Add logical claims
in the client manifest, not as overlapping physical RAM allocations. The
[migration audit](../docs/main-buses.md) covers existing patches.

## Get to a control faster

- [Key bus](key-bus/README.md) gives the **F** key a shift layer. Tap for
  F-LIST, hold briefly to preview shortcuts or hold for two seconds for Menu.
  The other shortcuts below use this common handler.
- [Clarifier Long-Press XIT Toggle](clar-xit/README.md) adds a 1-second
  **`[CLAR]`** long-press on RX: from OFF it enables temporary **`TX` (XIT)**
  in RAM without modifying saved Menu `05-18 CLAR SELECT`; while ON it toggles
  **`RX` ↔ `TX`** while preserving the offset. Short-press acts on release to
  turn Clarifier ON in saved `05-18` mode or OFF and restore `05-18` without
  zeroing the offset. Requires `key-bus`.
- [Band Key Mode](band-key/README.md) lets you switch the `[BAND]` key at
  runtime via Menu `19-05 BAND KEY` / CAT `EX1905` between the stock `PICKER`
  (default, enhanced when `mode-select` is installed) and one-press `UP-DN`
  band stepping. Replaces upstream `bandupdown`.
- [Mode & Sideband Select](mode-select/README.md) lets either dial choose a
  mode, band or SSB sideband. With Menu 11-07 on AUTO, each VFO remembers
  its own sideband on each band, including changes made over CAT.
- [VFO Dial Steps](vfo-dial-steps/README.md) extends Menu `14-02` (SSB),
  `14-03` (AM), and `14-05` (CW/RTTY/DATA) with `50Hz`, `100Hz`, and
  `10Hz/1kHz` options (`500 Hz` and `1 kHz` grid-snapped steps with `[FAST]`),
  caps Clarifier (RIT/XIT) at `≤ 10 Hz`, and keeps CAT `EX1403` and stock
  rollback compatible.
- [Progressive Main VFO Dial Acceleration](vfo-accel/README.md) adds opt-in
  Menu `19-15 VFO ACCEL` (`OFF` default / `ON`, CAT `EX1915`) for progressive
  `1×` / `2×` / `4×` physical main-dial acceleration with hysteresis (`+16`
  extra cap, `127` total cap) on the normal unlocked simplex plain-VFO RX
  screen in SSB or CW with `[FAST]` off and Clarifier inactive. Requires
  `menu-bus`.
- [Favorites](menu-favorites/README.md) recalls three Menu or F-LIST items
  with **F + A/B/C**. Use `FK` v1 over CAT for Shift favorites and,
  without pages or per-mode keys, the plain A/B/C functions.
  Edit KEYER TYPE, global SSB BFO and all six HF and 50 MHz
  power settings (`16-01`–`16-06`) directly on RX.
  Turn MULTI to adjust and save. [Soft-key pages](softkey-pages/README.md) uses
  **F + CLAR** to switch between two sets of soft keys. **P1/P2** on the left
  shows the current page; **PG1/PG2** over CLAR previews the destination.
  With Favorites, [configure per-mode P1 and universal P2 over CAT](softkey-pages/README.md#configure-per-mode-p1-and-universal-p2-over-cat)
  without switching pages or running a key. With Function Pages and installed
  tools, [browse and assign MODS shortcuts](softkey-pages/README.md#assign-mods-and-tools-over-cat)
  on either page.
  In Menu browse, tap A/B/C, check the page and tap the same key again to
  assign a numbered item. A long hold still assigns the Shift favorite.
  On [MODS](function-pages/README.md#assign-mods-or-a-tool-to-any-hotkey), hold a letter on any tool (**QTUNE**, **SWEEP**, **PROFL**, **PLOT**, **PWR**, **CWDEC**, **MODE**) to assign a plain key, or press **F + A/B/C** / **F + MULTI** (even without Soft-key pages) to bind a Shift shortcut. Tap CLAR first to assign the grid instead. **QTUNE and SWEEP shortcuts can transmit.**
  Choose pages **or** community per-mode keys, not both. With compatible
  modekeys 1.0 and Favorites, [configure all four sets over CAT](menu-favorites/README.md#changing-a-per-mode-key-over-cat)
  without changing mode.
- [Shift MULTI](shift-multi/README.md) adjusts a programmable setting with
  **F + turn MULTI** (default `TOOL:PWR`, band- and mode-aware TX power). Plain
  MULTI stays stock. With Menu Favorites 1.10,
  [configure the shortcut over CAT](shift-multi/README.md#configure-over-cat)
  without changing its value. [Dynamic TX power](dynamic-power/README.md) adds
  **MODS → PWR** (`TOOL:PWR`, `0xa5`), a single band- and mode-aware TX power
  shortcut assignable to plain soft keys, Shift favorites, and Shift MULTI.
  [Profiles](profiles/README.md) opens four settings
  slots from **MODS → PROFL**. A profile is not a full settings backup.
- [Smart Quick Dial](smart-quick-dial/README.md) adds a mode-aware `AUTO`
  option (`500 Hz` CW/RTTY/DATA, `1 kHz` LSB/USB) alongside `1/5/10/50/100/500 kHz`
  fixed steps in Menu `14-01 QUICK DIAL` (CAT `EX14010;`–`EX14016;`), aligns
  `[CLAR]` reset and the Menu default indicator on `AUTO`, and keeps VFO-A Quick Dial sticky across
  Main VFO fine tuning in plain VFO. Standalone MAIN mod (0 B RAM, 0 B FRAM);
  choose this **or** upstream `quickdial_fine`, not both.

## Change what the radio remembers or shows

- [Band Badge](band-badge/README.md) briefly shows the active meter band
  (`160M`, `80M`…`10M`, `6M`, `MW`, `GEN`) as a centered top-center toast for
  ~2 seconds on every band change on RX (`PICKER`, `UP-DN`, `bandupdown`, VFO
  crossing, or CAT), freeing side-badge slots. Requires `lifecycle-bus` and
  `display-bus` 0.6.
- [Band Scope Auto Level](scope-auto-level/README.md) adds automatic noise-floor
  tracking and contrast scaling (**`AUT`**, inverted) as a 4th `[C]` softkey
  mode on the built-in LCD band scope (`LV1 → LV2 → LV3 → AUT → LV1`). Defaults
  ON, persists in 2 B FRAM, keeps stock rollback flags in `0..2`, and rescales
  outgoing frames non-destructively for instant A/B comparison on a frozen
  trace. Standalone MAIN mod (`0 B` PANEL flash, disjoint from `ft891_scope`).
- [Spectrum Scope Band Switch Fix](scope-band-switch/README.md) fixes stock
  MAIN `01-10`'s spectrum scope sweep omitting `rf_shift_reg_update`
  (`0x027e1c`) so sweeps crossing RX BPF (`1.7`, `9.9`, `20.9`, `33.0 MHz`) or
  1st-LO VCO (`13.9`, `33.0 MHz`) boundaries actually latch the new filter and
  VCO bank over Port A latch 6 and restore the operating VFO cleanly on
  completion. Standalone MAIN mod (`8 B` cave, `0 B` RAM, `0 B` FRAM).
  **Simulator tested only.**
- [Band filters](band-filters/README.md) keeps filter and Clarifier settings
  across band changes and VFO swaps. Check XIT before transmitting and
  restore stock before service alignment. Don't combine with IF-SHIFT Preserve.
- [Per-Memory Repeater Offsets & Odd-Split TX](mem-repeater-offset/README.md)
  stores independent per-channel FM repeater offsets and arbitrary odd-split TX
  frequencies for standard memory channels `01`–`99` in a rollback-safe FRAM
  sidecar (`0x6C00`–`0x6F27`), supporting both Kenwood-style `SPL` + `A→M`
  odd-split capture and Menu `09-05` (6 m) / `09-04` (10 m) snapshots with
  native `REV` listening, TX band-edge checks, and `M→A` round-trip. Standalone
  MAIN mod (`0 B` PANEL, `0 B` DSP, `0` bus slots). **Simulator tested only.**
- [DATA wide default](data-wide-default/README.md) changes the normal DATA
  default from 500 to 3000 Hz without changing the 300 Hz narrow default.
- [True IPO](true-ipo/README.md) makes the existing **IPO** control (`PA00;`)
  actually turn off the RF preamp (`RFAMP1`) silently via PIN diodes without
  also engaging the 12 dB attenuator relay (`RL1001`). Stock MAIN `01-10` maps
  `IPO`-only and `ATT`-only to the exact same `(PD6=1, PD7=1)` relay+preamp
  state, leaving no way to bypass `RFAMP1` without `ATT`. Pure 2-byte in-place
  edit (`0 B` cave, `0 B` RAM, `0 B` FRAM, no new menus); `ATT`-only still
  reproduces stock's `(1, 1)` state for live VFO A/B comparison. **Radio
  tested (`1.0.0`)** on 20 m USB for all four `(ATT, IPO)` S-meter states;
  quantitative MDS/IMD RF bench measurements remain optional follow-up.
- [CTCSS/DCS RX LPF Select Sync](ctcss-lpf-sync/README.md) fixes stock MAIN
  `01-10` leaving Port D bit 2 (`PD2`) out of sync with `ctcss_isr_flags` bit 4
  on cold boot in FM TSQL (`67.0–127.3 Hz`) / DCS and when scrolling CTCSS/DCS
  tones with the `MULTI` knob across `127.3 ↔ 131.8 Hz`. Standalone MAIN mod
  (`40 B` cave, `0 B` RAM, `0 B` FRAM). **Simulator tested only.**
- [CAT RX Queue Interrupt-Race Fix](cat-queue-sync/README.md) fixes stock MAIN
  `01-10`'s unmasked `cat_command_poll` vs `vector_rxi4` ring-buffer race that
  corrupts back-to-back `;`-terminated CAT commands with `?;?;`. Copies the head
  slot first while `count >= 1`, then masks only `SCI4` (`io_iprl` bits 6..4)
  for the atomic `head++` / `count--` update (keeping `ft891_scope`'s hook
  untouched). Standalone MAIN mod (`104 B` cave, `0 B` RAM, `0 B` FRAM).
  **Simulator tested only.**
- [SWR Hold](swr-hold/README.md) shows the last transmission’s peak
  indicated SWR for ten seconds after returning to RX.
- [Live CW Keyer Speed (WPM) Badge](cw-wpm-badge/README.md) shows your live CW
  keyer speed (`WPM` stacked over `4`–`60`) on the operating screen in CW and
  CW-R modes via Badge Bus slot 4 (`19-33 CW WPM BADGE` / `EX1933`, default
  `ON`). Requires `badge-bus` and `menu-bus`. **Simulator tested only.**
- [S-Meter Hold](s-meter-hold/README.md) shows the last five seconds’
  peak RX indication as a TX reminder badge (`19-09 TX SMETER HOLD`, default
  `5s`; separate from stock RX `02-05 PEAK HOLD`).
- [FM DSP S-Meter Path](fm-smeter/README.md) adds opt-in Menu `19-32 FM SMETER`
  (CAT `EX1932`, default `STOCK`); selecting `DSP` routes FM and FM-N LCD
  S-meter readings through the 11-point `05-01..05-11` DSP S-meter curve so the
  LCD bar agrees with CAT `SM0;` / `RM1;`, bypassing cleanly in `STOCK` and
  Service Alignment Mode. Requires `menu-bus`. **Simulator tested only.**
- [Rolling Average Meter (Ghost Meter)](meter-avg/README.md) draws a 2×3 px
  rolling 1-second average notch/tick directly on the primary RX S-meter and
  optionally TX PO bar (`19-17 METER AVG` / `EX1917`: `OFF` default, `RX`,
  `RX+PO`). Changes **both MAIN and PANEL** with mixed-flash safety; requires
  `menu-bus` and `display-bus` 0.4+. **Simulator tested only.**
- [Dual TX meters](dual-tx-meter/README.md) puts two readings on the display
  when transmitting. It changes **both MAIN and PANEL**.
- [Runtime CPU Idle Sleep](idle-sleep/README.md) puts both MAIN (`01-10`) and
  PANEL (`01-01`) MCUs into CPU Sleep mode (`SBYCR.SSBY = 0`, `SLEEP`) between
  idle main-loop passes instead of busy-spinning, keeping all peripherals and
  1 ms ticks awake while restoring `SSBY = 1` on power-off. Standalone
  (`0 B` RAM, `0 B` FRAM); safe to flash MAIN or PANEL independently.
  **Simulator tested only.**
- [DSP Idle Sleep & SPI1 Throttle](dsp-idle/README.md) throttles `SPI1`/`INT7`
  S-meter ADC polling from ~48 kHz to 250 Hz (with continuous AGC/S-meter
  averaging and stock 208 ms `LED1` blink) and puts the `TMS320C6746` DSP into
  megamodule `IDLE` (`PDCCMD.MEGPD = 1`) between idle main-loop passes.
  **DSP `02-05` (`CS4270` codec) only — incompatible with `V02-06` and rev-5
  `V02-08` (`TLV320AIC3204`) radios; untested offline prototype.**
- [Spectral Digital Noise Reduction / NR2](spectral-dnr/README.md) replaces the
  stock FT-891 leaky-LMS `DNR` in USB and LSB with a clean-room Ephraim-Malah
  MMSE-LSA + Gerkmann-Hendriks MMSE-SPP 128-point STFT spectral noise reducer
  controlled by stock `DNR 1..15`, with a live runtime Menu `19-16 DNR TYPE` /
  CAT `EX1916` A/B toggle (`SPECTRAL` [default] vs. `YAESU` bit-exact stock
  leaky-LMS over mixed-flash-safe DSP opcode `0x48`; requires `menu-bus`;
  `DNR OFF` and non-SSB modes remain bit-exact stock). **MAIN `01-10` +
  DSP `02-05` (`CS4270` codec) only — incompatible with `V02-06` and rev-5
  `V02-08` (`TLV320AIC3204`) radios; simulator tested only.**
- [Native 3-Band RX Parametric Equalizer](rx-eq/README.md) adds a clean-room
  3-band `12 kHz` peaking RX EQ across all 10 RX modes (USB, LSB, CW-U/L,
  RTTY-U/L, DATA-U/L, AM, FM) with an interactive Menu `19-31 RX EQ` `0x40`
  sub-screen editor (CAT `EX1931`, FRAM-persisted `USR1`/`USR2`, live DSP
  auditioning) and a fast `[F]` → `MODS` → `EQ` (`TOOL:EQ`) 6-preset picker
  bindable to plain `A`/`B`/`C`, `F + A/B/C`, and `F + MULTI`. Zero `PANEL`
  changes, zero `key-bus` modal slots, mixed-flash safe over unused DSP opcodes
  `0x26..0x2f`, and stacks simultaneously with all five other DSP `02-05` mods
  under the 128 KiB 2-sector NOR ceiling. **MAIN `01-10` + DSP `02-05`
  (`CS4270` codec) only — incompatible with `V02-06` and rev-5 `V02-08`
  (`TLV320AIC3204`) radios; simulator tested only.**
- [USB CAT DVS Voice-Memory Upload & Readback](cat-dvs-upload/README.md) uploads
  standard `.wav` clips to DVS voice memories `CH1`–`CH5` and reads channels back
  over the existing single-cable USB CAT port (`DS01` protocol, 4-bit IMA-ADPCM
  over uppercase hex). Defaults to Processed mode (`P`) through the stock TX
  Speech Processor, 3-band TX Parametric EQ, and TX Passband filter identically
  to hand-mic recording, with optional Raw mode (`R`) for bit-exact uploads and
  clamped read-only flash readback (`[0x60180000, 0x60400000)`). **MAIN `01-10` +
  DSP `02-05` (`CS4270` codec) only — incompatible with `V02-06` and rev-5
  `V02-08` (`TLV320AIC3204`) radios; simulator tested only.**
- [Eco backlight dimming](eco-dim/README.md) adds two-stage inactivity
  auto-dim and true `0%` PWM backlight off (configured via Menu `19-04 ECO DIM`
  or CAT `EX1904`: `OFF`, `15 SEC`, `30 SEC`, `60 SEC`, `3 MIN`), a smart wake
  matrix with Stage 2 first-key swallow, and manual `00` support in Menus
  `02-02`–`02-04` and CAT `DA`/`EX` while keeping `02-01` Contrast at `1..15`.
  Changes **both MAIN and PANEL** with mixed-flash safety; requires `key-bus`,
  `lifecycle-bus`, and `menu-bus`.
- [Manual SWR Plot](swr-plot/README.md) records indicated SWR from your
  own transmissions. Open **MODS → PLOT** to start or review the graph.
  Requires MAIN and the [shared PANEL display](swr-replay/README.md).
- [Build version](build-version/README.md) lets a builder identify a mod
  selection on MAIN. Keep the manifest; a short code isn't a backup.

## Transmit and antenna experiments

- [Smart CW Break-In Delay](smart-cw-bkin/README.md) unifies speed-tracking CW
  semi-break-in delay directly into stock **Menu `07-09 CW BK-IN DELAY`** (CAT
  `EX0709`) with six dit-length `AUTO` presets (`AUTO 4d`, `7d`, `8d` default,
  `10d`, `14d`, `21d`, clamped `120–1500 ms` and showing live ms at your
  current WPM) ahead of stock `30msec–3000msec` fixed delays. Standalone
  `MAIN 01-10` mod (`0 B` extra FRAM, `3 B` RAM, zero dependencies); replaces
  `cw-hang`. Straight keys, bugs, CW memories, PC keying, PTT/MOX/CAT/tuner
  overlaps, Full QSK, and CAT `SD;` reads remain safe. Simulator tested only.
- [CW Send Decoder](cw-decode/README.md) shows your last 15 sent characters
  in CW or CW-R. Menu `19-10 CW DECODE` defaults to OFF. No receive decoding
  or PANEL/DSP changes; stock break-in still controls TX. Opt-in, simulator tested only.
- [SWR Sweep](swr-sweep/README.md) **automatically transmits** across
  41 frequencies. Experimental MAIN + PANEL bench candidate. Review
  [limits and checks](swr-sweep/bench-card.md) first.
- [SWR meter](swr-meter/README.md) checks detector pairs for SWR Sweep
  and Manual SWR Plot. It has no stock entry point and doesn’t request TX.
- [Quick Tune](quick-tune/README.md) replaces **F + A/B** with **MODS → QTUNE**.
  Pressing MULTI once requests a timed CW carrier immediately. There is no
  confirmation screen. Set the power ceiling and duration in Menu 19-11 and
  19-12. AUTO stops early on steady low SWR or times out after 30 seconds.
  Press MULTI again to cancel.
- [SWR Audio Tone](swr-tone/README.md) adds an optional local falling-pitch SWR
  audio cue (`480 Hz` at `1.0:1` up to `1040 Hz` at `4.0:1+`) shared across
  Quick Tune and SWR Sweep. Defaults OFF; configure via Menu `19-02 SWR TONE`
  or CAT `EX1902` (persisted in 2 B FRAM, volume follows Menu
  `05-04 GENERAL BEEP LEVEL` even with `MONI = OFF`).
  **Simulator tested only; dummy-load RF isolation bench check required before on-air use.**
- [ATAS tuning](atas-tune/README.md) changes motor control and lets you
  select a stop target via Menu `19-01 ATAS TARGET` or CAT `EX1901`. A virtual
  antenna cannot validate your installation. Follow the [separate bench prerequisites](../README.md#before-a-bench-trial).
- [CAT ATAS tune](cat-atas-tune/README.md) lets stock FT-891 CAT `AC` start,
  stop and report an ATAS-120A tune like TNR (`AC002;` / `AC012;` from Hamlib
  and flrig, `AC000;` to stop, `AC;` reports `AC002;` / `AC000;`).
  **A CAT start transmits.** Other tuner selections keep stock `AC`.
- [ATAS-120A Park Mode](atas-park/README.md) adds one-tap, RF-free DC-only
  timed retract (`MODS → PARK`, `TOOL:PARK`, code `0xac`, bindable to plain
  `A`/`B`/`C`, `F+A/B/C`, and `F+MULTI`) with stock overcurrent supervision,
  live `PARK 60s`..`1s` countdown, instant abort on any front-panel key or PTT
  through the stock 100 ms brake-to-off sequence, and clean post-park position
  persistence so the next `TNR` tune extends directly. Coexists with
  `atas-tune` and `cat-atas-tune`. **Simulator tested; physical FT-891 +
  ATAS-120A bench verification required.**
- [SSB Voice-Memory CQ Repeat](voice-memory-repeat/README.md) lets a short press
  of `[A]`/`[B]`/`[C]` (assigned to `CH1`–`CH5`, on Page 1 or Page 2) play once
  (stock) and a long hold (~1 s) repeat on USB/LSB simplex using F-LIST **`PB`**,
  Menu `19-18 VMR DELAY` (`EX1918`: `1s`–`5m`, default `5s`), and Menu `19-19 VMR REPEATS`
  (`EX1919`: `INF` default, or `1`–`10`) while leaving F-LIST and stock CW `04-04`
  100% stock (live per-second top-right `PLAY` banner countdown `RPT TX` / `RPT 1s`–`RPT59s` /
  `R 1:00`–`R 5:00`; instant cancel on keys/MULTI/PTT/dial/fault). **Simulator tested (`1.3.0`; `1.0.0` radio tested); transmits.**
- [US 60 m VFO Operation](us-60m-vfo/README.md) enables simplex VFO transmit on
  unmodified US units across the 2026 US 60 m contiguous sub-band and four
  discrete 100 W channels in CW, USB, and DATA-U, with non-destructive runtime
  and CAT-reported 9 W clamping inside `5351.5–5366.5 kHz` (including
  `M-503`/`M-508`) and Badge Bus status (`60M` / `CH1`–`CH5` or `9W`).
  **Simulator-only prototype; transmits.**
- [Controlled-Envelope SSB (CESSB)](cessb/README.md) replaces the stock voice
  SSB `PROC` + IIR IF filter path with Weaver-folded 12 kHz complex clipping,
  linear-phase Parks-McClellan filtering, W9GR overshoot compensation, and a
  linear-phase 1:8 polyphase interpolator whenever `PROC` is enabled on voice
  `LSB`/`USB`, with a live runtime Menu `19-13 CESSB` / CAT `EX1913` A/B toggle
  (`ON` = CESSB [default], `OFF` = Stock `PROC`; requires `menu-bus`; `PROC OFF`
  and `DATA-L`/`DATA-U` remain bit-exact stock).
  **MAIN `01-10` + DSP `02-05` (`CS4270` codec) only — incompatible with `V02-06`
  and rev-5 `V02-08` (`TLV320AIC3204`) radios; simulator-tested prototype; transmits.**
- [Standalone WSPR Beacon](wspr-beacon/README.md) adds a MAIN-only (`0 B` DSP/PANEL
  flash, works on all FT-891 hardware revisions) standalone WSPR-2 beacon using the
  28-bit AD9834 DDS2 (`FREQ0`/`FREQ1` + `PH3` `FSELECT` ping-pong, `+0/+11/+23/+34` LSBs)
  and `1 ms` `TPU0` 3-step Bresenham symbol timing (`682/683/683 ms`, `110.592 s` frame).
  Covers 160 m–6 m single-band standard WSPR frequencies, manual `[MULTI]` `:00` sync
  plus CAT `DT1` UTC sync, CAT `BMC` / stock CW `CH5` callsign+grid config, calibrated
  `5 W` (`37 dBm`) / `10 W` (`40 dBm`) power ceiling via `tx-bus` 0.10 Owner 3,
  Menus `19-20`–`19-23`, live top-center countdown/symbol display, instant cancel, and
  clean VFO restoration. **Simulator-only prototype; transmits — dummy-load SDR bench check required.**
- [SOTAmāt FT8 Self-Spotter](sotamat/README.md) adds a MAIN-only (`0 B` DSP/PANEL
  flash, coexists cleanly with `wspr-beacon`) off-grid SOTA/POTA FT8 self-spotter using
  the 28-bit AD9834 DDS2 (`+0/+49/+97/+146/+195/+243/+292/+340` LSBs, `6.25 Hz` 8-FSK,
  exact `160 ms` `TPU0` symbols, `12.64 s` burst). Formats SOTAmāt 13-char FT8 Free Text
  (`STM`/`SM`/`S <CALL>/<4-char code>`), fires 1–4 bursts on 15 s UTC slots across
  80 m–6 m (including 60 m `5.357 MHz` with `us-60m-vfo`), supports optional FC-50 /
  inline ATU tuning and `>= 3.0:1` SWR protection, and auto-restores your exact QSO
  VFO/mode/BFO on completion. **Simulator-only prototype; transmits — dummy-load SDR bench check required.**

## Separate MAIN experiment

[Buffered PANEL relay](panel-relay/README.md) changes only MAIN's PANEL
update-mode forwarding. Separate source here, outside the bench kit and
recommended stacks. [Study #244](https://github.com/rwjblue/ft-891-firmware-study/issues/244)
covers automatic inclusion in otherwise modified web MAIN builds. Simulator
evidence only, not qualification for full PANEL readback.

## Stacking reference

Each ID links to its build spec; **test** links to its hardware checklist.
The byte counts are declared flash **cave** space (not in-place writes,
hooks or shared slots), MAIN scratch RAM and persistent FRAM. Zero cave
bytes doesn't mean zero firmware changes. A dash means no dependency or
conflict is declared, not that every combination has been tested.

<!-- catalog:start -->

| Patch | Version | Status | Board: cave bytes | RAM | FRAM | Requires | Conflicts |
| --- | --- | --- | --- | ---: | ---: | --- | --- |
| [`atas-park`](atas-park/patch.toml) · [test](atas-park/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 1288 | 8 | 0 | key-bus, lifecycle-bus, function-pages, display-bus | — |
| [`atas-tune`](atas-tune/patch.toml) · [test](atas-tune/bench-card.md) | `0.5.0` | Simulator tested | MAIN: 1668 | 10 | 2 | menu-bus | — |
| [`badge-bus`](badge-bus/patch.toml) · [test](badge-bus/bench-card.md) | `1.1.0` | Simulator tested | MAIN: 340 | 8 | 0 | display-bus | — |
| [`band-badge`](band-badge/patch.toml) · [test](band-badge/bench-card.md) | `1.1.0` | Simulator tested | MAIN: 428 | 4 | 0 | lifecycle-bus, display-bus | — |
| [`band-filters`](band-filters/patch.toml) · [test](band-filters/bench-card.md) | `1.1.0` | Radio tested | MAIN: 424 | 4 | 2 | menu-bus | ifshift_preserve |
| [`band-key`](band-key/patch.toml) · [test](band-key/bench-card.md) | `1.0.0` | Radio tested | MAIN: 512 | 4 | 2 | key-bus, menu-bus | bandupdown |
| [`build-version`](build-version/patch.toml) · [test](build-version/bench-card.md) | `1.0.0` | Radio tested | MAIN: 376 | 0 | 0 | — | — |
| [`cat-atas-tune`](cat-atas-tune/patch.toml) · [test](cat-atas-tune/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 180 | 0 | 0 | — | — |
| [`cat-dvs-upload`](cat-dvs-upload/patch.toml) · [test](cat-dvs-upload/bench-card.md) | `0.1.3` | Simulator tested | MAIN: 1588, DSP (02-05 CS4270): 1088 | 1176 | 0 | — | — |
| [`cat-queue-sync`](cat-queue-sync/patch.toml) · [test](cat-queue-sync/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 104 | 0 | 0 | — | — |
| [`cessb`](cessb/patch.toml) · [test](cessb/bench-card.md) | `0.2.3` | Simulator tested | MAIN: 280, DSP (02-05 CS4270): 1632 | 3332 | 2 | menu-bus | — |
| [`clar-xit`](clar-xit/patch.toml) · [test](clar-xit/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 616 | 1 | 0 | key-bus | — |
| [`ctcss-lpf-sync`](ctcss-lpf-sync/patch.toml) · [test](ctcss-lpf-sync/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 40 | 0 | 0 | — | — |
| [`cw-decode`](cw-decode/patch.toml) · [test](cw-decode/bench-card.md) | `1.1.0` | Simulator tested | MAIN: 1232 | 28 | 2 | menu-bus, display-bus, function-pages, lifecycle-bus | — |
| [`cw-wpm-badge`](cw-wpm-badge/patch.toml) · [test](cw-wpm-badge/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 304 | 4 | 2 | badge-bus, menu-bus | — |
| [`data-wide-default`](data-wide-default/patch.toml) · [test](data-wide-default/bench-card.md) | `1.0.0` | Radio tested | MAIN: 428 | 4 | 2 | menu-bus | — |
| [`display-bus`](display-bus/patch.toml) · [test](display-bus/bench-card.md) | `0.8.0` | Simulator tested | MAIN: 98 | 0 | 0 | — | — |
| [`dsp-idle`](dsp-idle/patch.toml) · [test](dsp-idle/bench-card.md) | `0.2.2` | Simulator tested | DSP (02-05 CS4270): 288 | 0 | 0 | — | — |
| [`dual-tx-meter`](dual-tx-meter/patch.toml) · [test](dual-tx-meter/bench-card.md) | `1.2.0` | Simulator tested | MAIN: 488, PANEL: 232 | 4 | 2 | menu-bus | — |
| [`dynamic-power`](dynamic-power/patch.toml) · [test](dynamic-power/bench-card.md) | `0.2.2` | Simulator tested | MAIN: 276 | 0 | 0 | function-pages | — |
| [`eco-dim`](eco-dim/patch.toml) · [test](eco-dim/bench-card.md) | `1.0.0` | Radio tested | MAIN: 1092, PANEL: 152 | 9 | 4 | key-bus, lifecycle-bus, menu-bus | — |
| [`fm-smeter`](fm-smeter/patch.toml) · [test](fm-smeter/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 284 | 4 | 2 | menu-bus | — |
| [`function-pages`](function-pages/patch.toml) · [test](function-pages/bench-card.md) | `1.3.0` | Simulator tested | MAIN: 2896 | 9 | 0 | key-bus, lifecycle-bus | — |
| [`idle-sleep`](idle-sleep/patch.toml) · [test](idle-sleep/bench-card.md) | `0.2.0` | Simulator tested | MAIN: 244, PANEL: 156 | 0 | 0 | — | — |
| [`key-bus`](key-bus/patch.toml) · [test](key-bus/bench-card.md) | `1.2.0` | Simulator tested | MAIN: 1212 | 1 | 0 | — | — |
| [`lifecycle-bus`](lifecycle-bus/patch.toml) · [test](lifecycle-bus/bench-card.md) | `1.2.0` | Simulator tested | MAIN: 206 | 2 | 0 | — | — |
| [`mem-repeater-offset`](mem-repeater-offset/patch.toml) · [test](mem-repeater-offset/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 1556 | 20 | 808 | — | — |
| [`menu-bus`](menu-bus/patch.toml) · [test](menu-bus/bench-card.md) | `1.2.0` | Simulator tested | MAIN: 3408 | 2 | 12 | — | — |
| [`menu-favorites`](menu-favorites/patch.toml) · [test](menu-favorites/bench-card.md) | `1.15.0` | Simulator tested | MAIN: 7740 | 14 | 8 | key-bus, display-bus | — |
| [`meter-avg`](meter-avg/patch.toml) · [test](meter-avg/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 1436, PANEL: 204 | 136 | 4 | menu-bus, display-bus | — |
| [`mode-select`](mode-select/patch.toml) · [test](mode-select/bench-card.md) | `1.2.0` | Simulator tested | MAIN: 964 | 1 | 0 | key-bus | — |
| [`panel-relay`](panel-relay/patch.toml) · [test](panel-relay/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 258 | 0 | 0 | — | — |
| [`profiles`](profiles/patch.toml) · [test](profiles/bench-card.md) | `1.2.0` | Simulator tested | MAIN: 1588 | 7 | 848 | function-pages | — |
| [`quick-tune`](quick-tune/patch.toml) · [test](quick-tune/bench-card.md) | `2.6.0` | Simulator tested | MAIN: 1412 | 16 | 4 | key-bus, function-pages, tx-bus, display-bus, menu-bus, swr-meter | — |
| [`rx-eq`](rx-eq/patch.toml) · [test](rx-eq/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 2532, DSP (02-05 CS4270): 992 | 304 | 32 | menu-bus, function-pages | — |
| [`s-meter-hold`](s-meter-hold/patch.toml) · [test](s-meter-hold/bench-card.md) | `1.1.1` | Simulator tested | MAIN: 1208 | 68 | 2 | badge-bus, menu-bus | — |
| [`scope-auto-level`](scope-auto-level/patch.toml) · [test](scope-auto-level/bench-card.md) | `1.0.0` | Radio tested | MAIN: 720 | 4 | 2 | menu-bus | — |
| [`scope-band-switch`](scope-band-switch/patch.toml) · [test](scope-band-switch/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 8 | 0 | 0 | — | — |
| [`scratch-bus`](scratch-bus/patch.toml) · [test](scratch-bus/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 322 | 104 | 0 | lifecycle-bus | — |
| [`shift-multi`](shift-multi/patch.toml) · [test](shift-multi/bench-card.md) | `0.8.0` | Simulator tested | MAIN: 3583 | 7 | 3 | key-bus | — |
| [`smart-cw-bkin`](smart-cw-bkin/patch.toml) · [test](smart-cw-bkin/bench-card.md) | `0.2.0` | Simulator tested | MAIN: 1664 | 3 | 0 | — | — |
| [`smart-quick-dial`](smart-quick-dial/patch.toml) · [test](smart-quick-dial/bench-card.md) | `0.2.0` | Simulator tested | MAIN: 496 | 0 | 0 | — | quickdial_fine |
| [`softkey-pages`](softkey-pages/patch.toml) · [test](softkey-pages/bench-card.md) | `2.4.0` | Simulator tested | MAIN: 5812 | 92 | 112 | key-bus | modekeys |
| [`sotamat`](sotamat/patch.toml) · [test](sotamat/bench-card.md) | `0.1.3` | Simulator tested | MAIN: 12783 | 192 | 40 | key-bus, function-pages, tx-bus, display-bus, menu-bus, swr-meter | — |
| [`spectral-dnr`](spectral-dnr/patch.toml) · [test](spectral-dnr/bench-card.md) | `1.0.0` | Radio tested | MAIN: 360, DSP (02-05 CS4270): 3264 | 2916 | 2 | menu-bus | — |
| [`swr-hold`](swr-hold/patch.toml) · [test](swr-hold/bench-card.md) | `1.1.0` | Simulator tested | MAIN: 912 | 14 | 2 | badge-bus, swr-meter, menu-bus | — |
| [`swr-meter`](swr-meter/patch.toml) · [test](swr-meter/bench-card.md) | `1.0.0` | Radio tested | MAIN: 104 | 0 | 0 | — | — |
| [`swr-plot`](swr-plot/patch.toml) · [test](swr-plot/bench-card.md) | `0.2.1` | Simulator tested | MAIN: 854 | 4 | 0 | key-bus, function-pages, lifecycle-bus, scratch-bus, swr-meter, swr-replay | — |
| [`swr-replay`](swr-replay/patch.toml) · [test](swr-replay/bench-card.md) | `0.5.0` | Simulator tested | PANEL: 1945 | 0 | 0 | — | — |
| [`swr-sweep`](swr-sweep/patch.toml) · [test](swr-sweep/bench-card.md) | `0.8.1` | Simulator tested | MAIN: 4592 | 52 | 0 | key-bus, function-pages, lifecycle-bus, scratch-bus, swr-meter, swr-replay, tx-bus | — |
| [`swr-tone`](swr-tone/patch.toml) · [test](swr-tone/bench-card.md) | `0.3.0` | Simulator tested | MAIN: 1236 | 8 | 2 | tx-bus, swr-meter, menu-bus | — |
| [`true-ipo`](true-ipo/patch.toml) · [test](true-ipo/bench-card.md) | `1.0.0` | Radio tested | MAIN: 0 | 0 | 0 | — | — |
| [`tx-bus`](tx-bus/patch.toml) · [test](tx-bus/bench-card.md) | `0.11.0` | Simulator tested | MAIN: 2100 | 10 | 0 | — | — |
| [`us-60m-vfo`](us-60m-vfo/patch.toml) · [test](us-60m-vfo/bench-card.md) | `0.1.1` | Simulator tested | MAIN: 592 | 0 | 0 | badge-bus | — |
| [`vfo-accel`](vfo-accel/patch.toml) · [test](vfo-accel/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 1560 | 24 | 4 | menu-bus | — |
| [`vfo-dial-steps`](vfo-dial-steps/patch.toml) · [test](vfo-dial-steps/bench-card.md) | `0.1.0` | Simulator tested | MAIN: 720 | 0 | 0 | — | — |
| [`voice-memory-repeat`](voice-memory-repeat/patch.toml) · [test](voice-memory-repeat/bench-card.md) | `1.5.0` | Simulator tested | MAIN: 3220 | 26 | 4 | key-bus, lifecycle-bus, display-bus, menu-bus | — |
| [`wspr-beacon`](wspr-beacon/patch.toml) · [test](wspr-beacon/bench-card.md) | `0.1.3` | Simulator tested | MAIN: 15852 | 192 | 26 | key-bus, function-pages, tx-bus, display-bus, menu-bus, swr-meter | — |

### MAIN bus consumers

| Consumer | Lifecycle ABI | Slot | Workspace ABI | Owner ID | Max bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| [`atas-park`](atas-park/patch.toml) | 1 | 9 | — | — | — |
| [`band-badge`](band-badge/patch.toml) | 1 | 7 | — | — | — |
| [`cw-decode`](cw-decode/patch.toml) | 1 | 4 | — | — | — |
| [`eco-dim`](eco-dim/patch.toml) | 1 | 3 | — | — | — |
| [`function-pages`](function-pages/patch.toml) | 1 | 2 | — | — | — |
| [`scratch-bus`](scratch-bus/patch.toml) | 1 | 0 | — | — | — |
| [`swr-plot`](swr-plot/patch.toml) | 1 | 5 | 1 | 4 | 52 |
| [`swr-sweep`](swr-sweep/patch.toml) | 1 | 6 | 1 | 5 | 64 |
| [`voice-memory-repeat`](voice-memory-repeat/patch.toml) | 1 | 1 | — | — | — |

### Menu bus items

Stable Group `19` (`MODS`) entries and CAT `EX19XX` bindings ([spec](../docs/menu-bus.md)).

| Menu | CAT | Consumer | Title | Kind | Default | Values |
| --- | --- | --- | --- | --- | --- | --- |
| `19-01` | `EX1901` | [`atas-tune`](atas-tune/patch.toml) | `ATAS TARGET` | `enum` | `<=1.5` | <=1.3, <=1.5, <=1.8, <=2.0, MIN DIP |
| `19-02` | `EX1902` | [`swr-tone`](swr-tone/patch.toml) | `SWR TONE` | `bool` | `OFF` | OFF, ON |
| `19-03` | `EX1903` | [`scope-auto-level`](scope-auto-level/patch.toml) | `SCOPE AUTO LVL` | `bool` | `ON` | OFF, ON |
| `19-04` | `EX1904` | [`eco-dim`](eco-dim/patch.toml) | `ECO DIM` | `enum` | `OFF` | OFF, 15 SEC, 30 SEC, 60 SEC, 3 MIN |
| `19-05` | `EX1905` | [`band-key`](band-key/patch.toml) | `BAND KEY` | `enum` | `PICKER` | PICKER, UP-DN |
| `19-06` | `EX1906` | [`band-filters`](band-filters/patch.toml) | `BAND FILTERS` | `enum` | `ALL` | OFF, SFT+WDH, ALL |
| `19-07` | `EX1907` | [`data-wide-default`](data-wide-default/patch.toml) | `DATA WIDTH` | `enum` | `3000Hz` | 500Hz, 800Hz, 1200Hz, 1400Hz, 1700Hz, 2000Hz, 2400Hz, 3000Hz |
| `19-08` | `EX1908` | [`swr-hold`](swr-hold/patch.toml) | `SWR HOLD` | `enum` | `10s` | OFF, 3s, 5s, 10s, 15s |
| `19-09` | `EX1909` | [`s-meter-hold`](s-meter-hold/patch.toml) | `TX SMETER HOLD` | `enum` | `5s` | OFF, 3s, 5s, 10s |
| `19-10` | `EX1910` | [`cw-decode`](cw-decode/patch.toml) | `CW DECODE` | `enum` | `OFF` | OFF, SEND, RECEIVE, BOTH |
| `19-11` | `EX1911` | [`quick-tune`](quick-tune/patch.toml) | `QTUNE PWR (W)` | `int` | `5 W` | 5–10 W |
| `19-12` | `EX1912` | [`quick-tune`](quick-tune/patch.toml) | `QTUNE TIME` | `enum` | `AUTO` | 2s, 3s, 5s, 10s, 15s, 20s, 25s, 30s, AUTO |
| `19-13` | `EX1913` | [`cessb`](cessb/patch.toml) | `CESSB` | `bool` | `ON` | OFF, ON |
| `19-14` | `EX1914` | [`dual-tx-meter`](dual-tx-meter/patch.toml) | `DUAL TX MTR` | `enum` | `AUTO` | AUTO, PO, ALC, SWR, COMP, ID |
| `19-15` | `EX1915` | [`vfo-accel`](vfo-accel/patch.toml) | `VFO ACCEL` | `bool` | `OFF` | OFF, ON |
| `19-16` | `EX1916` | [`spectral-dnr`](spectral-dnr/patch.toml) | `DNR TYPE` | `enum` | `SPECTRAL` | YAESU, SPECTRAL |
| `19-17` | `EX1917` | [`meter-avg`](meter-avg/patch.toml) | `METER AVG` | `enum` | `OFF` | OFF, RX, RX+PO |
| `19-18` | `EX1918` | [`voice-memory-repeat`](voice-memory-repeat/patch.toml) | `VMR DELAY` | `enum` | `5s` | 1s, 2s, 3s, 4s, 5s, 6s, 7s, 8s, 9s, 10s, 15s, 20s, 30s, 45s, 60s, 90s, 2m, 3m, 5m |
| `19-19` | `EX1919` | [`voice-memory-repeat`](voice-memory-repeat/patch.toml) | `VMR REPEATS` | `enum` | `INF` | INF, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 |
| `19-20` | `EX1920` | [`wspr-beacon`](wspr-beacon/patch.toml) | `WSPR PWR` | `enum` | `5W 37dBm` | 5W 37dBm, 10W 40dBm |
| `19-21` | `EX1921` | [`wspr-beacon`](wspr-beacon/patch.toml) | `WSPR DUTY` | `enum` | `25%` | 20%, 25%, 33%, 50%, 100%, 10% |
| `19-22` | `EX1922` | [`wspr-beacon`](wspr-beacon/patch.toml) | `WSPR FREQ` | `enum` | `CENTER` | -80Hz, -60Hz, -40Hz, -20Hz, CENTER, +20Hz, +40Hz, +60Hz, +80Hz, RANDOM |
| `19-23` | `EX1923` | [`wspr-beacon`](wspr-beacon/patch.toml) | `WSPR ID` | `enum` | `AUTO` | AUTO, FRAM ONLY, CW CH5 |
| `19-24` | `EX1924` | [`wspr-beacon`](wspr-beacon/patch.toml) | `WSPR BANDS` | `enum` | `CURRENT` | CURRENT, 40-10 EFHW, 40-10 ALL, 80-10 EFHW, 80-10 ALL, DAY HF, NIGHT HF, CUSTOM |
| `19-25` | `EX1925` | [`wspr-beacon`](wspr-beacon/patch.toml) | `WSPR HOP` | `enum` | `SEQ STOP` | SEQ STOP, RAND STOP, SEQ SKIP, RAND SKIP |
| `19-26` | `EX1926` | [`wspr-beacon`](wspr-beacon/patch.toml) | `WSPR TUNE` | `enum` | `OFF` | OFF, FC-50, ATU 5W, ATU 8W, ATU 10W |
| `19-27` | `EX1927` | [`sotamat`](sotamat/patch.toml) | `SMAT PWR` | `enum` | `5W` | 5W, 10W |
| `19-28` | `EX1928` | [`sotamat`](sotamat/patch.toml) | `SMAT RPTS` | `enum` | `3 BURSTS` | 3 BURSTS, 2 BURSTS, 4 BURSTS, 1 BURST |
| `19-29` | `EX1929` | [`sotamat`](sotamat/patch.toml) | `SMAT FREQ` | `enum` | `RANDOM` | RANDOM, 1000Hz, 1500Hz, 2000Hz, 2500Hz |
| `19-30` | `EX1930` | [`sotamat`](sotamat/patch.toml) | `SMAT TUNE` | `enum` | `OFF` | OFF, FC-50, ATU 5W, ATU 8W, ATU 10W |
| `19-31` | `EX1931` | [`rx-eq`](rx-eq/patch.toml) | `RX EQ` | `enum` | `OFF` | OFF, VOICE, CW, DX, USR1, USR2 |
| `19-32` | `EX1932` | [`fm-smeter`](fm-smeter/patch.toml) | `FM SMETER` | `enum` | `STOCK` | STOCK, DSP |
| `19-33` | `EX1933` | [`cw-wpm-badge`](cw-wpm-badge/patch.toml) | `CW WPM BADGE` | `bool` | `ON` | OFF, ON |

### Modified stock menu items

Stock FT-891 menus (`01-01`–`18-03`) whose options, ranges, or readouts are extended by a patch.

| Menu | CAT | Patch | Title | Default | Values / Change |
| --- | --- | --- | --- | --- | --- |
| `02-02` | `EX0202 / DA` | [`eco-dim`](eco-dim/patch.toml) | `KEY BACKLIGHT` | — | `00..15` — Extends lower bound from 01 to 00 in Menu and CAT EX0202/DA for manual true 0% key backlight off. |
| `02-03` | `EX0203 / DA` | [`eco-dim`](eco-dim/patch.toml) | `LCD BACKLIGHT` | — | `00..15` — Extends lower bound from 01 to 00 in Menu and CAT EX0203/DA for manual true 0% LCD backlight off (zero key-swallow when awake). |
| `02-04` | `EX0204 / DA` | [`eco-dim`](eco-dim/patch.toml) | `TX/BUSY LED` | — | `00..15` — Extends lower bound from 01 to 00 in Menu and CAT EX0204/DA for manual true 0% TX/BUSY LED off (02-01 LCD Contrast stays 01..15). |
| `07-09` | `EX0709` | [`smart-cw-bkin`](smart-cw-bkin/patch.toml) | `CW BK-IN DELAY` | `AUTO 8d` | AUTO 4d, AUTO 7d, AUTO 8d, AUTO 10d, AUTO 14d, AUTO 21d, 30msec..3000msec |
| `14-01` | `EX1401` | [`smart-quick-dial`](smart-quick-dial/patch.toml) | `QUICK DIAL` | `AUTO` | AUTO, 1kHz, 5kHz, 10kHz, 50kHz, 100kHz, 500kHz |
| `14-02` | `EX1402` | [`vfo-dial-steps`](vfo-dial-steps/patch.toml) | `SSB DIAL STEP` | `10Hz` | 2Hz, 5Hz, 10Hz, 50Hz, 100Hz, 10Hz/1kHz |
| `14-03` | `EX1403` | [`vfo-dial-steps`](vfo-dial-steps/patch.toml) | `AM DIAL STEP` | `10Hz` | 10Hz, 50Hz, 100Hz, 10Hz/1kHz |
| `14-05` | `EX1405` | [`vfo-dial-steps`](vfo-dial-steps/patch.toml) | `CW/RTTY/DATA DIAL STEP` | `5Hz` | 2Hz, 5Hz, 10Hz, 50Hz, 100Hz, 10Hz/1kHz |
| `18-01` | — | [`build-version`](build-version/patch.toml) | `MAIN` | — | Replaces stock MAIN firmware version readout with a read-only 10-character build identity code (DDD-MMMMMM); also exposed via read-only CAT VS;. |

### Key bus consumers

Zero-based indexes in each [key table](key-bus/README.md).

| Consumer | `press` | `short_release` | `long_hold` | `multi_press` | `f_chord` | `f_preview` | `modal_key` | `turn` | `modal_key_ext` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [`atas-park`](atas-park/patch.toml) | — | — | — | — | — | — | — | — | 2 |
| [`band-key`](band-key/patch.toml) | 12 | 11, 12 | 12 | 11, 12 | — | — | — | — | — |
| [`clar-xit`](clar-xit/patch.toml) | 4 | 4 | 4 | — | — | — | — | — | — |
| [`eco-dim`](eco-dim/patch.toml) | — | — | — | — | — | — | 7 | — | — |
| [`function-pages`](function-pages/patch.toml) | — | — | — | — | — | — | 4 | 0 | — |
| [`menu-favorites`](menu-favorites/patch.toml) | 2, 3, 5 | 2, 3, 5 | 2, 3, 5 | 2, 3, 5 | 2, 3, 5 | 0 | 2 | — | — |
| [`mode-select`](mode-select/patch.toml) | — | — | — | — | — | — | 5 | 2 | — |
| [`quick-tune`](quick-tune/patch.toml) | — | — | — | — | — | — | 1 | — | — |
| [`shift-multi`](shift-multi/patch.toml) | 1 | 1 | 1 | — | 0 | 2 | — | — | — |
| [`softkey-pages`](softkey-pages/patch.toml) | — | — | — | — | 4 | 1 | 3 | — | — |
| [`sotamat`](sotamat/patch.toml) | — | — | — | — | — | — | — | 5 | 1 |
| [`swr-plot`](swr-plot/patch.toml) | — | — | — | — | — | — | — | — | — |
| [`swr-sweep`](swr-sweep/patch.toml) | — | — | — | — | — | — | 0 | 1 | — |
| [`voice-memory-repeat`](voice-memory-repeat/patch.toml) | — | — | — | — | — | — | 6 | 3 | — |
| [`wspr-beacon`](wspr-beacon/patch.toml) | — | — | — | — | — | — | — | 4 | 0 |

<!-- catalog:end -->
