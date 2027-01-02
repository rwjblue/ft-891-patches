# Changelog

Generated from [dated notes](changelog/). [How to contribute](CONTRIBUTING.md#changelog).

## 2027-01-02

### Changed

- Extend `mode-select` (`1.2.0`) `SSB SIDEBAND` (`LSB` / `AUTO` / `USB`) picker to QMB recall, Memory (`001`–`099`), Memory Tune (`MT`), and `PMS` / `PMS-MT` on both hold-`BAND` and `TOOL:MODE` hotkeys, with zero `±2 × CW pitch` frequency jump or PMS edge wrap, untouched stored memory/QMB FRAM slots, preserved fixed Menu `11-07` overrides outside VFO, and stock fallback on read-only 5 MHz (`501`–`513`) and `EMG` channels. Simulator tested; awaiting physical radio bench verification.

## 2027-01-01

### Added

- Add `spectral-dnr` (`0.1.0`, `DSP 02-05` / `CS4270` only, requires `menu-bus`): a clean-room Ephraim-Malah MMSE-LSA + Gerkmann-Hendriks MMSE-SPP spectral noise reduction engine (`NR2`-class) for USB/LSB controlled by the stock `DNR 1..15` level with a live Menu `19-16 DNR TYPE` (`EX1916`) `SPECTRAL` / `YAESU` A/B toggle over mixed-flash-safe DSP opcode `0x48`. Uses 5.2% less DSP CPU than stock leaky-LMS DNR in emulation, falls back bit-exact to stock DNR when set to `YAESU`, `DNR OFF`, or non-SSB modes, and reconstructs the 6,144 B stock FFT twiddle tables at boot (`trim_sections`) so all five DSP mods (`ft891_scope`, `dsp-idle`, `cat-dvs-upload`, `cessb`, and `spectral-dnr`) stack simultaneously under the 128 KiB 2-sector NOR ceiling with 2,924 B to spare. Simulator tested; awaiting physical radio bench verification. [#333](https://github.com/rwjblue/ft-891-patches/issues/333)

### Changed

- Rename `s-meter-hold` (`1.1.1`) Menu `19-09` (`EX1909`) from `SMETER HOLD` to `TX SMETER HOLD` so it clearly identifies the pre-TX peak S-meter reminder badge rather than stock RX Menu `02-05 PEAK HOLD`. Simulator tested only. <https://www.youtube.com/watch?v=fiRJge2XL5c>

### Fixed

- Fix AD9834 DDS2 FSK modulation, CW BFO, Clarifier suppression, and SOTAmāt FC-50 detection (`sotamat` `0.1.3`, `wspr-beacon` `0.1.3`): invert DDS2 tone deltas (`DDS2_BASE - delta`) so FT8 and WSPR-2 tones step upward in RF across the high-side 1st TX mixer, flip `PH3` (`FSK`) → AD9834 `FSELECT` ping-pong polarity for the hardware inverter (`PH3 = 1 → FREQ0`, `PH3 = 0 → FREQ1`) with glitch-free base/`PH3` restore, save/force/restore RAM Menu `07-07` (`CW BFO`) to `USB` alongside `11-07` (`SSB BFO`) so the LCD stays on `CWU` during standalone carrier TX, suppress Clarifier (`RIT`/`XIT`/`TRX`) while armed/transmitting on both VFO-A and VFO-B without touching FC-50 tuner-in state and restore it on every exit path, and require an attached, in-circuit FC-50 (`16-15 = EXTERNAL`, detected, and IN) before running `sotamat` FC-50 pre-spot tuning. [#393](https://github.com/rwjblue/ft-891-patches/issues/393) [#392](https://github.com/rwjblue/ft-891-patches/issues/392) [#398](https://github.com/rwjblue/ft-891-patches/issues/398)

## 2026-12-31

### Added

- Add standalone SOTAmāt FT8 self-spotter (`sotamat` 0.1.0, MAIN-only via 28-bit AD9834 DDS2 8-FSK and exact 160 ms TPU0 symbols) for off-grid SOTA and POTA activations without a phone audio cable or Digirig: automatically formats 13-character FT8 Free Text messages (`STM`/`SM`/`S <CALL>/<1..4-char suffix>`), transmits 1–4 bursts on 15-second UTC slots across 80 m–6 m FT8 calling frequencies (with optional FC-50 or inline ATU pre-spot tuning and sustained `>= 3.0:1` SWR guard), and restores your exact QSO frequency, mode, BFO, and clarifier automatically when spotting completes. Includes guided first-time Callsign and Suffix editors, 4 FRAM-backed favorite suffixes, 7-item `[SET]` menu, Menus `19-27`..`19-30`, CAT `SF` command family, permanent `TOOL:SMAT` (`0xaa`), and `display-bus` `0.8.0` extended slot table (`0x58e20..0x58e40`) so `sotamat` coexists cleanly with `wspr-beacon` and `us-60m-vfo`. Simulator tested only — hardware dummy-load + SDR bench verification pending.

### Changed

- Support press-and-hold SSB voice-memory CQ repeat directly from Yaesu FH-2 remote keypad buttons `1`–`5` in `voice-memory-repeat` `1.5.0` (without needing `CH1`–`CH5` assigned to front-panel `[A]`/`[B]`/`[C]`), with short tap playing once, ~1 s hold repeating per Menu `19-18 VMR DELAY` / `19-19 VMR REPEATS` (or showing the ~1.5 s `PB OFF` banner while held if `PB` is OFF), full 32-key hold masking, clean cross-surface stop between FH-2 `1`–`5` and `[A]`/`[B]`/`[C]` bound to the same channel, and full stock pass-through for FH-2 `MEM` recording, direct frequency entry, and CW memory keyer playback. Simulator tested with real `AN5` (`REM` jack) ADC ladder input — physical FH-2 bench verification pending. [#388](https://github.com/rwjblue/ft-891-patches/issues/388)

## 2026-12-30

### Added

- Add standalone WSPR-2 beacon with automatic band hopping (`wspr-beacon` 0.1.0, MAIN-only via 28-bit AD9834 DDS2 4-FSK and 1 ms TPU0 timing): sits on standard WSPR USB dial (e.g. `7.038.600 USB`) during RX wait so live signals stay audible, shifting internally to the RF carrier during TX; interactive front-panel cockpit (`[:00]` EVEN sync, `[TUN]` pre-flight FC-50/ATU SWR check, `[SET]` on-radio Mode/11-Band checkboxes/Callsign/Grid/UTC clock/Tune/Power/Duty/Hop editor, `[OFF]`); optional quiet-gap (`:52–:58`) FC-50 and inline ATU auto-tuning with calibrated SWR early-stop (`19-26`); sustained `>= 3.0:1` SWR + `05-10` TOT + ATAS guards; Menus `19-20`..`19-26`; CAT `BM`/`BMC`/`BMB`/`DT1`; `key-bus` `1.2.0` extended `modal_key_ext`; `tx-bus` `0.11.0` Owner 3 + `0x0304` pre-tune burst; and `display-bus` `0.7.0` slot 7. Simulator tested only — hardware bench verification pending. [#367](https://github.com/rwjblue/ft-891-patches/issues/367)

### Changed

- Raise Quick Tune (`2.6.0`) Menu `19-12` `AUTO` timeout ceiling from 10 s to 30 s, add fixed `25s` and `30s` options (widening TX Bus `0.9.0` to `2–30 s` while migrating saved `0xa6` settings), and stop aborting Quick Tune on transient stock `Hi-SWR` (`swr_display_flags` bit 4) so external ATUs can finish cold hunts while stock ALC limits PA stress; hardware SWR/PLL fault alarms (bit 6), front-panel/dial/PTT cancels, stock `Hi-SWR` display priority, and `AUTO` `STABLE` gating all stay enforced. Simulator tested only. [#369](https://github.com/rwjblue/ft-891-patches/issues/369)
- Pair bottom-row SWR plot readouts with matching triangle glyphs (`▲LOW` / `▲MIN` matching the lower upward marker and inverted `[▼CUR]` matching the upper downward cursor marker) in `swr-replay` (`0.5.0`), and populate live tuner path status in `swr-sweep` (`0.8.1`) and `swr-plot` (`0.2.1`) so the header shows `ATAS` when Menu `16-15 = ATAS`, `TNR OFF` for `OFF`/`LAMP`, `TNR BYP`/`TNR IN` for a detected FC-50, and `TNR ?` only when external tuner state is unverified. Simulator tested only. [#375](https://github.com/rwjblue/ft-891-patches/issues/375) <https://www.youtube.com/watch?v=Ql-PccvRrgU>
- Expand Voice-Memory CQ Repeat (`1.4.0`) Menu `19-18 VMR DELAY` (`EX1918`) to cover `1s`–`10s` in 1-second steps (adding `6s`, `7s`, and `9s` while keeping `5s` default and migrating saved FRAM settings on cold boot), and show a brief ~1.5 s `PB OFF` top-right banner alongside the error tone when long-holding `CH1`–`CH5` with F-LIST `PB` off so it is immediately clear why repeat did not key TX. Simulator tested only. [#372](https://github.com/rwjblue/ft-891-patches/issues/372) <https://www.youtube.com/watch?v=Ql-PccvRrgU>

### Fixed

- Fix `atas-tune` (`0.5.0`) premature false-reversal aborts near ~2.7–3.0:1 and forced 60-second ATAS-120A retract recalibrations: lengthen settle to 100 ms with 2-tick 5 W ADC jitter smoothing, raise pulses to adaptive 60/80 ms approach (>2.2:1) and 40/50 ms fine steps (up to 60 steps / 10 reverse retries) with reversal hysteresis and deadband/up-slope recovery, preserve tuned-valid bit 6 (0x40) and restore direction bit 7 on fine-tune non-convergence (keeping hard-fault aborts on overcurrent, PLL unlock, TX drop, low power, and coarse exhaustion), and reorder Menu `19-01 ATAS TARGET` monotonically (`<=1.3`, `<=1.5` default, `<=1.8`, `<=2.0`, `MIN DIP`) with automatic `0xA7`→`0xA8` FRAM migration. Simulator tested; awaiting physical 20 m / 40 m ATAS-120A bench re-verification. [#373](https://github.com/rwjblue/ft-891-patches/issues/373) <https://www.youtube.com/watch?v=Ql-PccvRrgU>
- Add quiet-RX main-loop fast paths to `s-meter-hold`, `tx-bus`, `swr-hold`, `lifecycle-bus`, and `idle-sleep` so the Distribution 25 Recommended Pack + `eco-dim` + `idle-sleep` stack enters MAIN CPU `SLEEP` reliably at 22.12 MHz with sustained headroom.
- Preserve stock 1.0 s `[F]` Menu long-hold and `< 1.0 s` `F-LIST` release timing in `key-bus` (`1.1.2`) when no `[F]`-Shift mod (`menu-favorites`, `softkey-pages`, `shift-multi`, or another `f_chord`/`f_preview` consumer) is installed; the 2.0 s `[F]` hold, 250 ms peek-and-cancel, and live Shift preview remain active whenever any `[F]`-Shift mod is present. Simulator tested only. [#376](https://github.com/rwjblue/ft-891-patches/issues/376) <https://www.youtube.com/watch?v=Ql-PccvRrgU>

## 2026-12-29

### Changed

- Updated upstream `891flash` patch pins (`rwjblue/891flash@9498fd8`): upgraded `eq` to `2.0` (on-radio 3-band parametric EQ + unified presets), `bandupdown` to `3.0` (silent-band rewrite with chord window), and `keyhook-chain` to `1.2` (3-slot head relocated to `0x2F480`, clear of `modekeys` `1.1`). [891flash#20](https://github.com/fventuri/891flash/pull/20) [891flash#26](https://github.com/fventuri/891flash/pull/26) [891flash#27](https://github.com/fventuri/891flash/pull/27)

### Fixed

- Add quiet-RX fast paths to `smart-cw-bkin`, `softkey-pages`, and `swr-tone` to cut idle MAIN loop overhead by ~610 instructions/pass so `idle-sleep` (`22.12 MHz`) enters CPU `SLEEP` cleanly on the full Recommended Pack.

## 2026-12-27

### Changed

- Add automatic Page-4 horizontal split coexistence between CW Send Decoder (`cw-decode` 1.1.0, MAIN-only) and Dual TX Meters (`dual-tx-meter` 1.2.0, MAIN + PANEL): `cw-decode` advertises an active CW sub-line in `0x20` payload byte `172` bit `0` (`MAIN 0xFF2540` → `PANEL 0xFF2A07`), and `dual-tx-meter` PANEL renders a compact 34-column secondary meter (`x=41..74`, 32 inner columns with quarter-scale ticks) beside the last 10 CW characters in `small_6px` (`x=77..136`, `y=33..37`) during CW TX while keeping Page 5 softkeys untouched, smoothly expanding back to the full 15-character ticker on RX and keeping the full 96-column secondary meter on non-CW TX or when `cw-decode` is OFF/idle. Mixed-flash compatible with stock PANEL and earlier builds. Simulator tested. [#346](https://github.com/rwjblue/ft-891-patches/issues/346)
- Updated `menu-bus` (`1.1.0`, simulator tested; `1.0.0` radio tested) to add a 12-byte FRAM accept-defaults bitmap (`0x5ed0..0x5edc`, active-high on erased `0xFF` FRAM with zero boot writes) tracking whether each Menu `19-01`–`19-96` setting accepts future recommended defaults (`1`) or has been user-pinned (`0`), restoring `[CLAR]` + `MULTI` resets back to accept-defaults (`1`), and adding live CAT `EX1900;` bitmap read (`EX1900<24 hex>;`) and `EX1900R<NN>;` single-slot reset.
- Rename `cw-hang` to Smart CW Break-In Delay (`smart-cw-bkin` v0.2.0, `aliases = ["cw-hang"]`) and unify it directly into stock Menu `07-09 CW BK-IN DELAY` (CAT `EX0709`) with six speed-tracking `AUTO` dit-length presets (`4d`, `7d`, `8d` default, `10d`, `14d`, `21d`; clamped `120–1500 ms` with live ms display) ahead of stock `30msec–3000msec` fixed delays, dropping the `menu-bus` dependency and extra FRAM allocation while preserving CAT `SD` compatibility, `07-13` QSK delay isolation, Operating Profiles persistence, and stock rollback safety. Simulator tested only. [#336](https://github.com/rwjblue/ft-891-patches/issues/336)
- Changed the default `voice-memory-repeat` (`1.3.0`, simulator tested; `1.0.0` radio tested) Menu `19-18 VMR DELAY` (`EX1918`) listening gap from `10s` to `5s` (preset `4`). Existing saved FRAM values are preserved. [#103](https://github.com/rwjblue/ft-891-patches/issues/103)

## 2026-12-26

### Added

- Added standalone MAIN `01-10` patch `cat-queue-sync` (`0.1.0`), fixing stock `cat_command_poll`'s unmasked interrupt race against `vector_rxi4` on the 30-slot CAT RX ring buffer that could corrupt and reject back-to-back `;`-terminated CAT commands with `?;?;` (simulator tested, physical bench verification pending).
- Add CW Auto Hang Delay (`cw-hang`, Menu `19-16 CW HANG` / CAT `EX1916`: `FIXED` default, `AUTO`) so CW semi-break-in hang delay follows live electronic-keyer paddle speed as `min(1500, 8 * floor(1200 / WPM))` ms in simplex CW/CW-R with `07-12 PC KEYING` OFF, while keeping straight keys, bugs, memories, PC keying, PTT/MOX/CAT/tuner overlaps, Full QSK, and stock `07-09`/`SD` unchanged. Simulator tested only. [#336](https://github.com/rwjblue/ft-891-patches/issues/336)
- Add Rolling Average Meter (`meter-avg`, Ghost Meter, MAIN + PANEL, Menu `19-17 METER AVG` / CAT `EX1917`: `OFF` default, `RX`, `RX+PO`) drawing a 2×3 px 1-second rolling average notch/tick on the primary RX S-meter and primary TX PO bar while hiding on `02-05 PEAK HOLD` overlap, rejecting ATAS/tuner forced-SWR overrides, and leaving warnings/popups and other meters stock; extends `display-bus` 0.4.0 to dispatch slot 4 (`0x44310`, payload byte `171`). Simulator tested only. [#337](https://github.com/rwjblue/ft-891-patches/issues/337)
- Add opt-in Progressive Main VFO Dial Acceleration (`vfo-accel`, Menu `19-15 VFO ACCEL` / CAT `EX1915`, default `OFF`) for progressive 1x/2x/4x physical main-dial acceleration with hysteresis (+16 extra cap, 127 total cap) on the normal unlocked simplex plain-VFO RX screen in SSB or CW with `[FAST]` off and Clarifier inactive. Simulator tested only. [#335](https://github.com/rwjblue/ft-891-patches/issues/335)

### Changed

- Prefer the right side-badge column (`R2/R3` above `FST` and below voltmeter) in `badge-bus` 1.1.0, switch `swr-hold` 1.1.0 and `s-meter-hold` 1.1.0 to plain non-inverted text (`0x80`/`0xA0`) instead of solid black boxes, and simplify `s-meter-hold` to a single row (`S0`–`S9` or `+10`–`+60`, dropping `PK`) so it fits cleanly beside `NAR`. [#347](https://github.com/rwjblue/ft-891-patches/issues/347)
- Render Momentary Band Badge (`band-badge` 1.1.0) as a centered 10-character top-center toast (`160M`, `80M`…`10M`, `6M`, `MW`, `GEN`, matching Quick Tune's `STABLE` banner) on **all** RX band changes — including stock `BAND SELECT` (`PICKER`), `band-key` `UP-DN`, `bandupdown`, VFO boundary crossings, and CAT — freeing side-badge slots and removing the `badge-bus` dependency; extends `display-bus` 0.6.0 to dispatch slot 6 (`0x44318`). [#348](https://github.com/rwjblue/ft-891-patches/issues/348)
- Promoted `eco-dim`, `scope-auto-level`, `band-filters` (`1.1.0`), `data-wide-default`, `band-key`, `band-badge`, `swr-hold`, `cw-decode`, and shared buses (`menu-bus`, `badge-bus`, `lifecycle-bus`, `swr-meter`) to `Radio tested` (`1.0.0` / `1.1.0`) after physical FT-891 field verification on 2026-12-26 (Dist 20 `09KJQ1GK3M`). [#25](https://github.com/rwjblue/ft-891-patches/issues/25) <https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-26.md>
- Updated `voice-memory-repeat` (`1.2.0`, simulator tested; `1.0.0` radio tested) to add standalone Menu `19-18 VMR DELAY` (`EX1918`: `1s`, `2s`, `3s`, `4s`, `5s`, `8s`, `10s` default, `15s`, `20s`, `30s`, `45s`, `60s`, `90s`, `2m`, `3m`, `5m`) and Menu `19-19 VMR REPEATS` (`EX1919`: `INF` default, or `1`–`10`) persisted in 4 B FRAM, decoupling SSB voice repeat from stock CW `04-04 BEACON INTERVAL`, defaulting to indefinite repeat until cancelled (keeping the 25 s per-play DSP watchdog and all safety cancellation triggers), and displaying a live per-second countdown (`RPT 1s`–`RPT59s`, `R 1:00`–`R 5:00`) in the top-right `PLAY` banner; now requires `menu-bus`. [#103](https://github.com/rwjblue/ft-891-patches/issues/103)
- Updated `voice-memory-repeat` (`1.1.0`, simulator tested; `1.0.0` radio tested) to move repeat and listening-gap countdown display off Badge Bus into the stock top-right `PLAY` status banner (`RPT TX` during repeat transmission/teardown and `RPT 5s` / `RPT15s` / `RPT>99` during the RX gap via Display Bus slot 5, `0x44314`), drop the ambiguous channel number, remove the `badge-bus` dependency, yield to stock `TOT`/`APO`/`REC`/alignment overlays, and cleanly hide/restore `voltmeter` (`1.1+`); extends `display-bus` to `0.5.0` (6 dispatched slots). [#349](https://github.com/rwjblue/ft-891-patches/issues/349)

### Fixed

- Plot high-SWR off-resonance points (`3.0`–`9.9:1`, clamping `> 9.9:1` to `9.9`) in SWR Sweep (`0.8.0`) + TX Bus (`0.8.1`) instead of hard-aborting at `3.0:1` or stock `>= 5.0:1` `HI-SWR` display flags, while keeping real safety stops (reflected detector clip `255`, PLL unlock, invalid cal, watchdogs) and surfacing a centered on-screen fault notice (`DETECTOR CLIP`, `PLL UNLOCKED`, `CHECK SWR CAL`, `SWEEP ABORTED`) after restoring RX. Simulator tested only. [#345](https://github.com/rwjblue/ft-891-patches/issues/345)

## 2026-12-25

### Changed

- Updated upstream `891flash` patch pins (`rwjblue/891flash@46e21b6`): pinned relocated `keyhook-chain` (`1.1`, clear of `modekeys` `1.1`), upgraded `bandupdown` to `2.0` (on `keyhook-chain`, keeping `ft-891-patches` tools on `key-bus`), and pinned upstream 16-band RX audio equalizer `eq` (`1.0`, MAIN + PANEL + DSP `02-05` only; conflicts with `scope`). [891flash#26](https://github.com/fventuri/891flash/pull/26) [891flash#27](https://github.com/fventuri/891flash/pull/27)

### Fixed

- Fixed a latent C6746 `.L1` functional-unit write-port collision in `cat-dvs-upload` `0.1.3` (`int5_pop_loop`) introduced by the Distribution 17 cave compaction that could prevent the 4-sample DVS recording loop from exiting on physical hardware (`DSP 02-05` / `CS4270` only; simulator tested, hardware verification pending). [#328](https://github.com/rwjblue/ft-891-patches/issues/328)
- Fixed a C6746 `.L2` functional-unit write-port collision in `cessb` `0.2.3` (`cessb_poly_tap_loop`) introduced by the Distribution 17 cave compaction that stalled TX audio and froze transmit when `PROC` and Menu `19-13` (`CESSB`) were enabled on physical hardware (`DSP 02-05` / `CS4270` only; simulator tested, hardware re-verification pending). [#328](https://github.com/rwjblue/ft-891-patches/issues/328)

## 2026-12-24

### Changed

- Relocated the DSP 02-05 caves for `cessb` (`0x11836000`), `dsp-idle` (`0x11836700`), and `cat-dvs-upload` (`0x11836900`) into the free `[0x11836000, 0x11838000)` L2 window so all three stay L2-disjoint from both upstream `ft891_scope` and `ft891_eq` while preserving 4-way stacking under the 131,072 B 2-sector NOR ceiling.
- Hold the TX/RX relay closed across each in-band SWR Sweep pass while blanking the RF carrier gate between every frequency step, cutting relay cycling from 41 to 1 per pass (simulator-tested only; requires hardware RF-envelope, spur, and thermal verification). [#292](https://github.com/rwjblue/ft-891-patches/issues/292)

### Fixed

- Updated upstream `voltmeter` (`1.1`, simulator tested) so the top-right `NN.NV` supply-voltage readout hides while the stock top-right status box (DVS `PLAY`/`REC`, `TOT`, `APO`) is active and restores automatically once it clears. [#296](https://github.com/rwjblue/ft-891-patches/issues/296) [891flash#25](https://github.com/fventuri/891flash/pull/25)

## 2026-12-23

### Added

- Add CTCSS/DCS RX LPF Select (PD2) Sync Fix (ctcss-lpf-sync) for MAIN 01-10 (40 B cave, 0 B RAM, 0 B FRAM) so Port D bit 2 (PD2) stays synchronized with ctcss_isr_flags bit 4 immediately on cold boot in FM TSQL/DCS and when scrolling MULTI across 127.3 <-> 131.8 Hz or DCS codes. Simulator tested only. [#283](https://github.com/rwjblue/ft-891-patches/issues/283)
- Add Menu 19-14 (DUAL TX MTR) and CAT EX1914 to dual-tx-meter 1.1.0 so operators can pick AUTO smart pairing (default) or any fixed secondary TX meter (PO, ALC, SWR, COMP, ID) independently of F-LIST MTR (for example SWR + ALC), persisted in FRAM and bindable to A/B/C, F+A/B/C, and F+MULTI hotkeys. Now requires menu-bus on MAIN; PANEL is unchanged from 1.0.0. Simulator tested only for 1.1.0. [#293](https://github.com/rwjblue/ft-891-patches/issues/293)
- Allow launching Mode & Sideband Select from `MODS -> MODE` (`TOOL:MODE`, code `0xa8`) or binding it to plain `A`/`B`/`C` (`softkey-pages`), `F+A/B/C` (`menu-favorites`), or `F+MULTI` (`shift-multi`, push on RX) when `function-pages` 1.2+ is installed, while keeping standalone hold-`[BAND]` working without `function-pages`. `function-pages` 1.2 expands MODS capacity to 12 tools across two wide-box pages (`MODS1`/`MODS2`). [#295](https://github.com/rwjblue/ft-891-patches/issues/295)
- Add Spectrum Scope RX BPF & VCO Band Switch Fix (scope-band-switch) for MAIN 01-10 (8 B cave, 0 B RAM, 0 B FRAM) so scope sweeps crossing 1.7, 9.9, 13.9, 20.9, or 33.0 MHz latch updated RX BPF and 1st-LO VCO bits via rf_shift_reg_update and restore the operating VFO on completion. Simulator tested only. [#282](https://github.com/rwjblue/ft-891-patches/issues/282)

### Changed

- Compacted the DSP 02-05 caves for `cessb` (`2,688 → 1,632 B`), `cat-dvs-upload` (`1,376 → 1,088 B`), and `dsp-idle` (`352 → 288 B`) so all four DSP mods (`ft891_scope`, `dsp-idle`, `cat-dvs-upload`, and `cessb`) now install simultaneously under the 131,072 B 2-sector NOR ceiling (`131,020 B`, `52 B` headroom), removing the mutual exclusion between `cessb` and `cat-dvs-upload`.
- Allow binding any F-LIST function, MODS page/tool (`PAGE:MODS`, `QTUNE`, `SWEEP`, `PROFL`, `PLOT`, `PWR`, `CWDEC`), or numbered Menu item (including all `19-xx` items) to plain `A`/`B`/`C`, `F+A/B/C` (Menu Favorites), and `F+MULTI` (Shift MULTI) — including without `softkey-pages` installed — excluding only momentary press-and-hold functions (`MOX`, `TXW`, `ATAS UP/DN`) on Shift chords. Non-rotary Shift MULTI bindings safely no-op on `F+turn` and invoke on `F+push MULTI`. [#290](https://github.com/rwjblue/ft-891-patches/issues/290)
- Updated `profiles` (`1.1.0`, simulator tested) so display illumination dimmers (`02-02 KEY BACKLIT`, `02-03 LCD DIMMER`, `02-04 TX/BUSY LED`) save and switch per profile for Day/Night setups while `02-01 LCD CONTRAST`, oscillator calibration (`05-17`), and CAT port settings (`05-06`–`05-08`) remain station-global. [#294](https://github.com/rwjblue/ft-891-patches/issues/294)
- Promoted `true-ipo`, `mode-select`, `profiles`, `s-meter-hold`, `voice-memory-repeat`, and `function-pages` to `1.0.0` (`Radio tested`) after community physical FT-891 verifications on 2026-12-23 (quantitative MDS/IMD RF bench measurements for `true-ipo` remain optional follow-up). [#25](https://github.com/rwjblue/ft-891-patches/issues/25) <https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-23.md>

### Fixed

- Menu Favorites now binds, previews (`19-XX`), live-edits on receive, and configures over CAT `FK` v1 any installed Menu `19-xx` mod setting (with `menu-bus` 0.2+). [#272](https://github.com/rwjblue/ft-891-patches/issues/272)
- Shift MULTI now binds, previews, and configures over CAT `FK` v1 any installed Menu `19-xx` mod setting (with `menu-bus` 0.2+): editable items step live on `F + turn MULTI`, and read-only items open Menu browse on `F + push MULTI`. [#272](https://github.com/rwjblue/ft-891-patches/issues/272) [#290](https://github.com/rwjblue/ft-891-patches/issues/290)
- Soft-key pages now binds Menu `19-xx` mod settings via double-tap or CAT `FK` v1 (`FKB1`), displays plain `19-XX` labels, recalls via `menu-favorites` live overlay or Menu browse fallback, and passes long-holds on `19-xx` rows through to `menu-favorites`. [#272](https://github.com/rwjblue/ft-891-patches/issues/272)
- SWR Sweep v0.5.2 tolerates ±1 LSB 5 W ADC jitter across a 5-sample settled window to stop spurious `---` (`GAP`) dropouts, switches displayed tenths from ceiling to floor while keeping the conservative `>= 3.0` ceiling abort and `R == 0` gap guard, flushes both pending full-record VFO saves cleanly at start instead of latching on `SWEEP BUSY`, and centers the `[BACK]` button on refusal notice screens (simulator-tested; hardware re-test pending). [#287](https://github.com/rwjblue/ft-891-patches/issues/287) [#291](https://github.com/rwjblue/ft-891-patches/issues/291)

## 2026-12-22

### Added

- Add Controlled-Envelope SSB (CESSB) speech processor (`cessb` 0.2.0, MAIN 01-10 + DSP 02-05 / CS4270 only, simulator tested) with live Menu 19-13 / CAT EX1913 runtime A/B toggle (`ON` = CESSB, `OFF` = Stock PROC) while keeping PROC OFF and DATA modes bit-exact stock. [#102](https://github.com/rwjblue/ft-891-patches/issues/102)
- Add optional True IPO (true-ipo) MAIN 01-10 mod (0 B cave, 0 B RAM, 0 B FRAM) so IPO-only outputs (PD6=0, PD7=0) to bypass RFAMP1 silently without engaging the 12 dB RL1001 attenuator relay. Simulator tested only; bench RF verification of MDS, S-meter, and IMD is pending. [#269](https://github.com/rwjblue/ft-891-patches/issues/269)

## 2026-12-21

### Added

- Add `cat-dvs-upload` v0.1.0 (`MAIN 01-10` + `DSP 02-05` / `CS4270` only): upload standard `.wav` audio clips to DVS voice memories CH1–CH5 and read channels back over the existing single-cable USB CAT port (`DS01` protocol, 4-bit IMA-ADPCM over uppercase hex). Defaults to Processed mode (`P`) so uploads run through the stock TX Speech Processor, 3-band TX Parametric EQ, and TX Passband filter identically to hand-mic recording, with optional Raw mode (`R`) for bit-exact pre-mastered clips and clamped read-only flash readback for backup and SHA-256 verification. All NOR flash erases and writes execute solely through unmodified stock DSP DVS routines; stacks cleanly with `ft891_scope`, `dsp-idle`, and `voice-memory-repeat` (`129,732 B` <= 128 KiB NOR ceiling). Simulator tested only; physical bench verification pending. [#241](https://github.com/rwjblue/ft-891-patches/issues/241)
- Add the opt-in CW Send Decoder 0.1.0 for MAIN 01-10. Choose SEND in Menu 19-10 CW DECODE to see the last 15 characters you key; the default is OFF. The decoder does not change stock break-in or sidetone. RECEIVE is unavailable and BOTH decodes sending only. Use CWDEC on the MODS grid; Soft-key Pages lists it as non-assignable over CAT. Simulator tested, not tested on a radio. [#252](https://github.com/rwjblue/ft-891-patches/issues/252)
- Add Menu Bus Group 19 (`MODS`) settings and CAT `EX19XX` control for Wave 1 patches: `19-01 ATAS TARGET` (`atas-tune` `0.3.0`), `19-02 SWR TONE` (`swr-tone` `0.2.0`), `19-03 SCOPE AUTO LVL` (`scope-auto-level` `0.2.0`), and `19-04 ECO DIM` (`eco-dim` `0.2.0`), staying in sync with existing shortcuts and persisted FRAM storage. [#242](https://github.com/rwjblue/ft-891-patches/issues/242)
- Add Wave 2 Menu Bus Group 19 (`MODS`) settings and CAT `EX19XX` control: new `band-key` (`19-05 BAND KEY`, runtime `PICKER` / `UP-DN` toggle replacing `bandupdown`), `band-filters` `1.1.0` (`19-06 BAND FILTERS`: `OFF` / `SFT+WDH` / `ALL`), `data-wide-default` `0.2.0` (`19-07 DATA WIDTH`: `500Hz`..`3000Hz` with live VFO refresh), `swr-hold` `0.2.0` (`19-08 SWR HOLD`: `OFF` / `3s`..`15s`), and `s-meter-hold` `0.2.0` (`19-09 SMETER HOLD`: `OFF` / `3s`..`10s`), plus widen `experimental_main_ram` to `0xFFB000` (4 KiB stack headroom). [#242](https://github.com/rwjblue/ft-891-patches/issues/242)
- Set Quick Tune’s power ceiling (5–10 W) and duration (AUTO or 2–20 seconds) in Menu 19-11 and 19-12 or by CAT EX1911 and EX1912. Defaults are 5 W and AUTO. AUTO stops on steady low indicated SWR or after 10 seconds. Saved fixed times stay fixed. A lower operating limit still wins. Simulator tested only.

### Changed

- Tap [BAND] to open Band Select by default. For one-press band stepping, choose UP-DN in Menu 19-05 BAND KEY or send EX19051; over CAT. Choose PICKER or send EX19050; to switch back without reflashing. Upgrading keeps saved choices. Simulator tested only.
- Upgrade dsp-idle to v0.2.0 (DSP 02-05 / CS4270 only): gate DNR (dsp_dnr_update) and DNF (dsp_auto_notch_run) off when disabled with click-free state resets on disable and an in-place [-0.9f, +0.9f] audio limiter, boosting active-RX MEGPD sleep from 53.1% to 70.9% while keeping stacked ft891_scope images at 128,348 B under the 128 KiB NOR ceiling; simulator-verified, hardware bench test pending. [#228](https://github.com/rwjblue/ft-891-patches/issues/228)
- Remove redundant legacy front-panel chords and tool toggles now covered by Menu Bus Group 19 (`atas-tune` `0.4.0` drops `[F]+[V/M]` and `key-bus`, `swr-tone` `0.3.0` drops `[F]+[A>M]` / `key-bus` / `display-bus`, `eco-dim` `0.3.0` drops `[F]+[FAST]`, `MODS -> ECO` / `TOOL:ECO` and `function-pages` while retiring `0xA6`), and migrate `band-key` `0.2.0` onto `key-bus` slots 11/12 with normal-screen guards so `[FAST]` and `[BAND]` cleanly respect `eco-dim` Stage 2 dark wake/swallow and menus. [#242](https://github.com/rwjblue/ft-891-patches/issues/242)
- SWR Sweep now fits 41 points into 40–200 kHz on ten HF and 6 m bands, explains common refusals and clears stale readings on repeat. Update MAIN and PANEL together. Automatic TX, simulator tested only; shielded bench use only.

## 2026-12-20

### Added

- Add DSP Idle Sleep & SPI1 Throttle (dsp-idle) offline prototype for DSP 02-05 (CS4270 codec only — incompatible with V02-06 and rev-5 V02-08 radios); not yet simulator- or hardware-verified. [#228](https://github.com/rwjblue/ft-891-patches/issues/228)
- Add eco-dim (MAIN + PANEL) for two-stage backlight auto-dim, true 0% PWM backlight off, quick Dark/Wake toggle ([F]+[FAST] and TOOL:ECO), smart wake with Stage 2 first-key swallow, and manual 00 support in Menus 02-02..02-04 and CAT DA/EX (simulator tested only). [#226](https://github.com/rwjblue/ft-891-patches/issues/226)
- Runtime CPU Idle Sleep (idle-sleep v0.2.0): puts both MAIN (01-10) and PANEL (01-01) MCUs into CPU Sleep mode (SBYCR.SSBY = 0, SLEEP) at the bottom of idle main-loop passes, switches post-boot system clocks to SCKCR = 0x0112 (Iphi = Pphi = 22.12 MHz, Bphi = 11.06 MHz; peripheral baud rates, 1 ms ticks, PWMs, and WDT unchanged), and stops MAIN's unused 8-bit timers (TMR0..7) plus idle SCI6 (external FC-50 tuner, cleanly re-enabled in tuner_sci6_init). Skips sleep during active TX, scope sweeps, queued CAT commands, pending ACKs, or pending UART/tick work, and restores PANEL SSBY = 1 on power-loss IRQ0 for clean Software Standby. Standalone MAIN + PANEL mod (0 B RAM, 0 B FRAM). Simulator tested only. [#225](https://github.com/rwjblue/ft-891-patches/issues/225) [#236](https://github.com/rwjblue/ft-891-patches/issues/236)

### Changed

- Smart Quick Dial 0.2.0 aligns front-panel [CLAR] default reset and the Menu 14-01 default indicator on AUTO (EX14016;) instead of 10kHz, matching the Web Flasher’s post-flash settings upgrade default while keeping stock rollback safe (6 & 3 = 2 = 500 kHz). Simulator tested only. [ft-891-firmware-study#702](https://github.com/rwjblue/ft-891-firmware-study/issues/702)

### Fixed

- Keep Hybrid Soft-Key Pages plain A/B/C Menu-pin recalls and MODS launches working after exiting Menu edit directly without MULTI, mask out sticky FC-50 tuner bit 6 in Menu Favorites FK, SSB Voice-Memory Repeat, and SWR Audio Tone RX guards, and bind US 60 m VFO's band_step_flags symbol to 0xFF2016. Simulator tested only.
- Keep BAND SELECT, MODE SELECT, Momentary Band Badge, live RX Menu Favorites overlays, Operating Profiles, Dynamic TX Power, and SWR Audio Tone working after editing any numbered Menu setting without needing a power cycle, while continuing to guard active Menu, Menu edit, Service Alignment, and Factory Reset screens. Simulator tested only. [#229](https://github.com/rwjblue/ft-891-patches/issues/229)

## 2026-12-19

### Added

- Momentary Band Badge (band-badge): briefly displays the active meter band (160, 80M..10M, 6M, MW, GEN) in an unoccupied side badge for ~2 seconds after changing bands on RX, then clears automatically (suppressing redundant badges when using stock BAND SELECT). Companion to bandupdown; MAIN 01-10 only (0 B PANEL, 0 B FRAM, 0 stock hooks), requires Lifecycle Bus and Badge Bus 0.2. Simulator tested only. [#218](https://github.com/rwjblue/ft-891-patches/issues/218)
- Band Scope Auto Level (scope-auto-level): adds automatic noise-floor tracking and contrast scaling (AUT) as a 4th [C] softkey mode on the built-in LCD band scope (LV1 -> LV2 -> LV3 -> AUT -> LV1). Defaults ON on fresh flash, persists across power cycles in 2 B FRAM, keeps stock scope level flags within 0..2 (LV3 fallback) for clean rollback, and rescales outgoing scope frames non-destructively so tapping [C] A/B compares instantly on a frozen trace. Standalone MAIN 01-10 mod (0 B PANEL flash, disjoint from ft891_scope). Simulator tested only. [#172](https://github.com/rwjblue/ft-891-patches/issues/172)
- SWR Audio Tone (swr-tone): optional local falling-pitch SWR audio cue (480 Hz at 1.0:1 up to 1040 Hz at 4.0:1+) shared across Quick Tune and SWR Sweep, toggled with [F]+[A>M] in normal RX (default OFF, persisted in 2 B FRAM, 1.5 s Display Bus 0.3 toast, volume follows Menu 05-04 GENERAL BEEP LEVEL even with MONI = OFF). Stops immediately on invalid/stale readings, warnings, cancel, timeout, pause, or competing PTT. MAIN 01-10 only; simulator tested only — dummy-load RF isolation bench check required before on-air use. [#130](https://github.com/rwjblue/ft-891-patches/issues/130)

### Changed

- Align fresh-boot button defaults across Hybrid Soft-Key Pages 2.2 (SSB: WDH/SFT/DNF, CW: SPD/ZIN/APF, DATA/RTTY: ATT/MTR/SFT, FM/AM: RPT/T/D/TNE, Page 2: SPL/SCP/MODS with NAR fallback without Function Pages) and Menu Favorites 1.12 (Hold F: DNR/IPO/WDH) to pair with Shift MULTI's band- and mode-aware PWR default. Existing saved FRAM records and legacy 1.x / modekeys migrations stay untouched. Simulator tested only. [#220](https://github.com/rwjblue/ft-891-patches/issues/220)
- Mode & Sideband Select 0.3: BAND, MODE and SSB SIDEBAND lists stay open until you click MULTI or press BAND to choose. Press F to cancel. The VFO dial moves through lists four times faster. Waiting no longer accepts a choice. Simulator tested only.

## 2026-12-18

### Added

- Clarifier Long-Press XIT Toggle (clar-xit): adds a 1-second [CLAR] long-press on the normal RX screen via key-bus—from OFF it turns Clarifier ON directly in temporary TX (XIT) mode in RAM without altering saved Menu 05-18 CLAR SELECT, and while ON it toggles RX/TX while keeping the offset intact. Short-press acts on release to turn Clarifier ON in saved 05-18 mode or turn it OFF and restore 05-18 without zeroing the offset; menus, popups, scope, and scan stop stay instant and stock, and TX blocks changes. MAIN 01-10 mod (1 B RAM, 0 B FRAM). Simulator tested only. [#187](https://github.com/rwjblue/ft-891-patches/issues/187)
- Dynamic TX Power Shortcut (TOOL:PWR, code 0xa5): new dynamic-power MODS tool resolves the active TX VFO's band and mode power register (16-01 through 16-06) at runtime and opens live RX editing via Menu Favorites (or stock Menu browse fallback). Live auto-power toasts across MODS -> PWR, plain soft keys, Shift favorites, and Shift MULTI display AUTO:HF SSB, AUTO:HF AM, AUTO:HF OTHER, AUTO:50M SSB, AUTO:50M AM, or AUTO:50M OTHER on line 1 with a consistent W suffix on line 2 (direct 16-01 through 16-06 bindings keep stock titles and also show the W suffix). Shift MULTI 0.6 defaults to TOOL:PWR with lazy RAM seeding and non-destructive upgrade from legacy 0.4 defaults while preserving custom bindings and explicit 16-01 selections. Menu Favorites 1.11, Function Pages 0.7, and Soft-key pages 2.1 support TOOL:PWR across plain soft keys, Shift favorites, Shift MULTI, on-panel MODS chords, and CAT FK v1, and rename numbered 16-01 preview from PWR to HSP. Simulator tested only. [#183](https://github.com/rwjblue/ft-891-patches/issues/183)
- Smart Quick Dial: adds a mode-aware AUTO option (500 Hz in CW/RTTY/DATA, 1 kHz in LSB/USB) alongside 1/5/10/50/100/500 kHz fixed steps in Menu 14-01 QUICK DIAL (CAT EX14010;-EX14016;) with consistent [CLAR] reset on 10kHz, and makes VFO-A Quick Dial sticky across Main VFO fine tuning in plain VFO while preserving stock Memory->MT focus clearing. Standalone MAIN 01-10 mod (0 B RAM, 0 B FRAM); supersedes upstream quickdial_fine. Simulator only. [#178](https://github.com/rwjblue/ft-891-patches/issues/178)
- US 60 m VFO Operation: enables simplex VFO transmit on unmodified US FT-891 units in CW-U/CW-L, USB, and DATA-U across the 2026 contiguous sub-band (5351.8-5366.2 kHz CW, 5351.5-5363.5 kHz USB/DATA-U) and four remaining 100 W discrete channels (5332/5348/5373/5405 kHz CW; 5330.5/5346.5/5371.5/5403.5 kHz USB/DATA-U), with non-destructive runtime and CAT-reported 9 W clamping (PC;/AI1;) inside 5351.5-5366.5 kHz including M-503/M-508, and Badge Bus status (60M / CH1-CH5 or 9W). Simulator only; transmits. [#99](https://github.com/rwjblue/ft-891-patches/issues/99)
- VFO Dial Steps (vfo-dial-steps): extends Menu 14-02 (SSB), 14-03 (AM), and 14-05 (CW/RTTY/DATA) with 50Hz, 100Hz, and 10Hz/1kHz options (500 Hz / 1 kHz grid-snapped steps with [FAST]), caps Clarifier (RIT/XIT) at <= 10 Hz, preserves stock-compatible CAT EX1403 numbering (0=10Hz, 1=100Hz, 2=50Hz, 3=10Hz/1kHz) with ascending front-panel scroll, and stores all extended bits inside the stock 200-byte menu block (0 B extra RAM, 0 B extra FRAM) for atomic persistence across power cycles, factory resets, Operating Profiles, and stock rollback. Standalone MAIN 01-10 mod. Simulator tested only. [#175](https://github.com/rwjblue/ft-891-patches/issues/175)
- SSB Voice-Memory CQ Repeat: assign CH1–CH5 to [A], [B], or [C] (on stock soft keys, Soft-key pages P1/P2, or modekeys) and short-press to play once (stock) or long-hold (~1 s) on USB/LSB simplex with F-LIST PB on and Menu 04-04 BEACON INTERVAL non-zero to repeat up to 5 times with Badge Bus readout (RP1–RP5 / TX or countdown). F-LIST stays stock, Shift favorites stay one-shot, and any key press, MULTI turn, PTT, dial/frequency/mode/split/PB change, fault, or empty slot cancels immediately. Simulator only; transmits. [#103](https://github.com/rwjblue/ft-891-patches/issues/103)

### Fixed

- Menu Favorites 1.9.3 keeps MULTI focused on recalled adjustable F-LIST favorites (SPD, PRC, MON, NB, PTC, T/D, TNE, DCS, RPT) across repeated turns instead of jumping to the active plain soft key after one click, and clears temporary focus when a recalled DSP bar (SFT, WDH, NCH, DNR, CNT, APF) is dismissed with a toggle key. Simulator tested. [ft-891-firmware-study#658](https://github.com/rwjblue/ft-891-firmware-study/issues/658)
- Menu Favorites 1.9.2 adds CAT FK v1 support for community modekeys 1.1 (which fixes in-mode soft-key edits lost across power-off without a mode change) alongside modekeys 1.0, keeping modekeys 1.1 shadow RAM in sync on active-class FK writes. [891flash#21](https://github.com/fventuri/891flash/pull/21)
- Fix cross-patch guard and save-order drift: Shift MULTI now restores the operator's Menu cursor before saving live Menu edits to FRAM; Operating Profiles blocks opening and actions on Scope, Memory Temp list, and pending Menu edit screens; Soft-key pages clears Menu edit bit 2 on FPW1-absent Menu recall fallback; [F]-chord handlers in ATAS Tune, Menu Favorites, Shift MULTI, and Soft-key pages block on Version Info; and Voice-Memory CQ Repeat restores SPLIT RX after an out-of-band reject. Simulator tested. [#189](https://github.com/rwjblue/ft-891-patches/issues/189)
- Shift MULTI 0.6.1 immediately dismisses its own value box, DSP bar, or Meter/AGC popup as soon as you release [F] (so the screen clears cleanly and plain MULTI returns immediately), fixes DSP-bar and AGC handback (WDH, SFT, NCH, DNR, CNT, APF, AGC), and lets [F] + turn MULTI fire directly while a plain DSP bar or value box is open. Simulator tested.

## 2026-12-17

### Added

- CAT ATAS Tune: with Menu 16-15 set to ATAS, start an ATAS-120A tune over stock FT-891 CAT AC like the TNR key. Use the Tune button in Hamlib or flrig (which send AC002; or AC012;); AC000; stops the tune and AC; reports AC002; while tuning or AC000; when idle. A CAT start transmits. Other tuner selections keep stock AC. Simulator only. [Hamlib#2079](https://github.com/Hamlib/Hamlib/issues/2079)

### Fixed

- With Menu 16-15 set to ATAS, CAT FK configuration (Menu Favorites 1.9.1), Quick Tune / SWR Sweep (TX Bus 0.4.1, SWR Sweep 0.4.1), SWR Hold 0.1.1, and Manual SWR Plot 0.1.2 no longer treat an idle ATAS selection as an active ATAS tune. Active, queued, or transmitting ATAS cycles still block them. Simulator tested.

## 2026-12-16

### Added

- Menu Favorites 1.8 lets a CAT client read and replace Shift favorites and, without pages or per-mode keys, global A/B/C functions. With Soft-key pages 1.3, configure a function or numbered Menu shortcut on either page instead, without switching pages. With community modekeys 1.0 instead of pages, configure A/B/C for SSB, CW, DATA (including RTTY) or FM (including AM) without changing mode. With Shift MULTI 0.4, configure F + turn on any layout without adjusting the value. With a populated MODS grid, browse installed choices and assign the grid, Quick Tune or SWR Sweep to either page from the panel or over CAT. A fresh tool press can transmit. FK v1 changes one binding on idle receive without running it or changing power. Build from stock MAIN with Key Bus and Display Bus. Simulator tested only. [ft-891-firmware-study#551](https://github.com/rwjblue/ft-891-firmware-study/issues/551) [#147](https://github.com/rwjblue/ft-891-patches/issues/147) [#145](https://github.com/rwjblue/ft-891-patches/issues/145) <https://github.com/rwjblue/ft-891-firmware-study/blob/0f6151ddead0fea2de11650362de6c0d0751f483/docs/configuration-protocol.md>
- With Soft-key pages, hold A, B or C on QTUNE or SWEEP to assign it on P1 or P2. Tap CLAR first to assign the MODS grid instead. A fresh tool press can transmit immediately for Quick Tune or request one SWR Sweep pass. Simulator only. [#145](https://github.com/rwjblue/ft-891-patches/issues/145)
- S-Meter Hold: When you transmit, see the peak S-meter reading from the last five seconds of receive for up to five seconds. Simulator only. [#144](https://github.com/rwjblue/ft-891-patches/issues/144)
- SWR Hold: See the highest valid indicated SWR for ten seconds after returning to receive, regardless of the selected meter. Simulator only. [#143](https://github.com/rwjblue/ft-891-patches/issues/143)

### Changed

- Mode & Sideband Select 0.2 remembers LSB or USB per band and VFO with Menu 11-07 on AUTO. CAT MD01/MD02 now select the sideband you hear. Hold BAND, choose SSB and click AUTO for the standard sideband. Confirming any choice clears a fixed 11-07 override. Tuning across 5, 5.5 or 10 MHz no longer flips sidebands. Simulator tested only. [#38](https://github.com/rwjblue/ft-891-patches/issues/38)
- Shift MULTI 0.4 keeps your F + turn assignment and returns plain MULTI to stock, including long holds. The former idle assignment no longer runs. Hold F and push MULTI on an adjustable F-LIST function or editable Menu row to bind it. Check the preview before turning: the default changes HF SSB power. Menu Favorites 1.8 exposes only SHIFT over CAT. Simulator tested. [#70](https://github.com/rwjblue/ft-891-patches/issues/70)
- Soft-key pages 2.0 combines per-mode Page 1 soft keys (SSB, CW, DATA/RTTY, and FM/AM switching automatically with operating mode) with a universal Page 2 toggled by F + CLAR, giving 15 plain soft-key slots that each support F-LIST functions, numbered Menu items, and eligible MODS shortcuts. First boot migrates existing Soft-key pages 1.x or upstream modekeys 1.0 FRAM non-destructively. Function Pages 0.6 displays per-mode and P2 bind banners (SKA2), and Menu Favorites 1.9 exposes the hybrid layout over CAT FK v1 as MODEKEYS,FFF plus PAGES,038. Conflicts with upstream ft891_modekeys. Simulator tested only. [#133](https://github.com/rwjblue/ft-891-patches/issues/133)

### Fixed

- A short F press now plays the usual key click when leaving MODS. Simulator verified. [#161](https://github.com/rwjblue/ft-891-patches/issues/161)

## 2026-12-15

### Added

- SWR Sweep is an optional MAIN + PANEL bench candidate. Version 0.3 handles pending dial saves and supports either simplex VFO in SSB, CW, AM, FM, RTTY and DATA. SWEEP automatically transmits on 41 frequencies per pass. Click MULTI for one pass or hold and release to repeat until stopped, with an RX rest between passes. Click to freeze the graph and tap F to exit. Simulator tested only, not for on-air or unattended use. [#101](https://github.com/rwjblue/ft-891-patches/issues/101)
- Hold BAND and choose SSB to select LSB, AUTO or USB without a favorite. Use the VFO dial or MULTI in the mode, sideband and band pickers. Click MULTI or wait to accept. The sideband picker always starts at AUTO. Accepting it changes Menu 11-07 for both VFOs on all bands. Simulator tested only. [#141](https://github.com/rwjblue/ft-891-patches/issues/141)
- Open MODS → PLOT to record indicated SWR at 41 frequencies spaced 5 kHz apart. You control tuning and transmission. Turn MULTI to inspect readings or hold it in the plot to clear. Requires MAIN and PANEL. Simulator tested only.

### Changed

- Menu Favorites 1.1 uses Display Bus 0.1 for its live editor. The shortcuts and saved settings are unchanged. Build with Key Bus and Display Bus from stock MAIN. Tested in the simulator only. [#129](https://github.com/rwjblue/ft-891-patches/issues/129)
- Quick Tune 2.2 shows seconds remaining beside live SWR and briefly explains why its request stopped, without covering stock warnings. The first MULTI press, 5 W request cap and 10 s limit are unchanged. Build with TX Bus 0.3 and Display Bus 0.1 from stock MAIN, not over an earlier install. Tested in the simulator only. [#129](https://github.com/rwjblue/ft-891-patches/issues/129)

## 2026-12-14

### Changed

- In the simulator, open Profiles 0.3 from MODS → PROFL instead of F + QMB. See all four slots together, turn MULTI to choose, then tap to load or hold to save. Existing version 2 profiles still work. Profiles now requires Function Pages. [#118](https://github.com/rwjblue/ft-891-patches/pull/118)
- Quick Tune 2 replaces F + A/B with MODS → QTUNE. Press MULTI once to request a carrier immediately, without confirmation. Press it again to stop. Requires Function Pages 0.4, Key Bus 1.1 and Lifecycle Bus. Simulator tested only. [#120](https://github.com/rwjblue/ft-891-patches/pull/120)

## 2026-12-13

### Changed

- Web Flasher now allows Quick Tune 1.0.0 on a radio. Use a rated 50 Ω dummy load or matched antenna. In one FT-891 test, output stayed at or below 5 W on an external wattmeter and the radio returned to receive. <https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-13.md>

## 2026-12-12

### Added

- Check P1 or P2 on receive, or hold F to preview the other page. To assign a Menu item, highlight it, tap A, B or C, check the page and key on the prompt, then tap the same key again. Shift favorites stay separate. [#71](https://github.com/rwjblue/ft-891-patches/issues/71) [#69](https://github.com/rwjblue/ft-891-patches/issues/69) [#80](https://github.com/rwjblue/ft-891-patches/pull/80)

### Changed

- With Menu Favorites 0.5 or later, recall KEYER TYPE, SSB BFO or power (16-01 to 16-06) on receive and turn MULTI. Check the label: you’re editing the named setting, not necessarily the active one. BFO is global. KEYER TYPE is simulator-tested only. [#92](https://github.com/rwjblue/ft-891-patches/issues/92) [#72](https://github.com/rwjblue/ft-891-patches/issues/72) [#82](https://github.com/rwjblue/ft-891-patches/pull/82) [#96](https://github.com/rwjblue/ft-891-patches/pull/96) [#91](https://github.com/rwjblue/ft-891-patches/issues/91) [#93](https://github.com/rwjblue/ft-891-patches/pull/93)

### Fixed

- Programmable MULTI 0.2 shows the setting and its value on separate lines. On 0.1, power could change without showing the new value. The display fix has only been checked in the simulator. [#70](https://github.com/rwjblue/ft-891-patches/issues/70) [#78](https://github.com/rwjblue/ft-891-patches/pull/78)
- The bench kit requires full MAIN readback and blocks PANEL writes, including stock rollback. Keep both halves of stages 2C and 2D offline. Don’t install just the MAIN half. [ft-891-firmware-study#190](https://github.com/rwjblue/ft-891-firmware-study/issues/190) [ft-891-firmware-study#215](https://github.com/rwjblue/ft-891-firmware-study/issues/215) <https://github.com/rwjblue/891flash/commit/553a81a8b29e37edca0042b5fefcda8c69a3e509> <https://github.com/rwjblue/891flash/commit/76b91eb7dc97c2391c0c1ac120dbb166cedeeb1a>

## 2026-12-11

### Added

- ATAS Tune 0.2 slows near a match, waits for SWR to settle and won’t save a failed search. With Menu 16-15 set to ATAS, press F + V/M to cycle through five SWR targets. Simulator only. [#41](https://github.com/rwjblue/ft-891-patches/issues/41) [#47](https://github.com/rwjblue/ft-891-patches/issues/47) [#64](https://github.com/rwjblue/ft-891-patches/pull/64)
- Per-Band Filters recalls filter and Clarifier settings per band and VFO, including after A/B swaps and memory or QMB recall. Check XIT before transmitting. Don’t combine it with IF-SHIFT / WIDTH Preserve. Restore stock MAIN before Service Alignment. [#6](https://github.com/rwjblue/ft-891-patches/issues/6)
- DATA-U and DATA-L default to 3000 Hz instead of 500 Hz, including after filter, function and factory resets and the CAT width reset. NAR stays at 300 Hz. Simulator only. [#36](https://github.com/rwjblue/ft-891-patches/issues/36)
- On receive, press F + QMB and turn MULTI to choose a profile. Hold to save or tap to load. Recall leaves memory channels and the SPLIT transmit VFO alone. Recreate empty v1 or damaged slots from known-good settings. Simulator only. [#27](https://github.com/rwjblue/ft-891-patches/issues/27) [#46](https://github.com/rwjblue/ft-891-patches/issues/46) [#51](https://github.com/rwjblue/ft-891-patches/issues/51)
- Compare the LCD mockups in the patch guides with the Shift, Menu Favorites, soft-key page, MULTI and dual meter displays.
- Hold F and tap A/B for up to 10 seconds of CW with live SWR. Tap CLAR to cancel. Another source can keep TX active, so Quick Tune requests the lower of 5 W and your setting until RX. Before 1.0.0, use the simulator only. [#37](https://github.com/rwjblue/ft-891-patches/issues/37) [#43](https://github.com/rwjblue/ft-891-patches/issues/43)
- In the simulator, combine Quick Tune with Dual TX Meter to display power alongside SWR during tuning. This display check did not measure RF output.
- Read the build code in Menu 18-01 MAIN or on the power-on Version Info screen. For a read-only CAT check, send VS; to the radio. The code identifies a selection, not the exact firmware files.

### Changed

- On receive, tap F for less than 250 ms for F-LIST or hold for two seconds for Menu. A shorter hold previews favorites, the destination soft-key page and the MULTI assignment. Release to cancel. Shift stays off secondary screens and handled releases no longer fire twice. [#21](https://github.com/rwjblue/ft-891-patches/pull/21) [#22](https://github.com/rwjblue/ft-891-patches/pull/22) [#48](https://github.com/rwjblue/ft-891-patches/issues/48)

### Fixed

- Programmable MULTI shows the Menu item name and no longer gets stuck on WIDTH when it’s off or unavailable. During transmit, the knob keeps its stock function. <https://github.com/rwjblue/ft-891-patches/blob/9c421d7ae74b1458e897183f296652c3ddfb85e9/patches/idle-multi/README.md> [#45](https://github.com/rwjblue/ft-891-patches/issues/45)
- Menu Favorites no longer leaves MOX, TXW or manual ATAS drive active. Shift shortcuts are ignored during transmit. <https://github.com/rwjblue/ft-891-patches/blob/main/patches/menu-favorites/README.md> [#44](https://github.com/rwjblue/ft-891-patches/issues/44)
- Two-Page Soft Keys now defaults to WDH, DNR and MON on page 2. Switching pages closes the DSP bar and is disabled during transmit. <https://github.com/rwjblue/ft-891-patches/blob/main/patches/softkey-pages/README.md> [#48](https://github.com/rwjblue/ft-891-patches/issues/48)

## 2026-12-10

### Added

- Dual TX Meter needs both MAIN and PANEL. Choose the primary meter in F-LIST → MTR. Select PO to see SWR below it, or SWR to see power below it. <https://github.com/rwjblue/ft-891-patches/blob/main/patches/dual-tx-meter/README.md> [#5](https://github.com/rwjblue/ft-891-patches/issues/5)
- Programmable MULTI gives the idle knob and F + MULTI separate assignments. Highlight a setting in F-LIST or Menu. Hold MULTI to assign the idle knob or hold F and push MULTI to assign the shifted knob. <https://github.com/rwjblue/ft-891-patches/blob/9c421d7ae74b1458e897183f296652c3ddfb85e9/patches/idle-multi/README.md> [#16](https://github.com/rwjblue/ft-891-patches/pull/16) [#3](https://github.com/rwjblue/ft-891-patches/issues/3)
- When combining patches manually, include Key Bus once for Menu Favorites, Two-Page Soft Keys and Programmable MULTI. <https://github.com/rwjblue/ft-891-patches/blob/main/patches/key-bus/README.md> [#15](https://github.com/rwjblue/ft-891-patches/pull/15)
- Menu Favorites gives you three shortcuts. Highlight a Menu item and hold A, B or C to save it. Hold F and tap that key to recall it. You can also assign F-LIST functions. <https://github.com/rwjblue/ft-891-patches/blob/main/patches/menu-favorites/README.md> [#8](https://github.com/rwjblue/ft-891-patches/pull/8) [#10](https://github.com/rwjblue/ft-891-patches/pull/10) [#2](https://github.com/rwjblue/ft-891-patches/issues/2) [#4](https://github.com/rwjblue/ft-891-patches/issues/4)
- With Two-Page Soft Keys, hold F and tap CLAR on receive to switch between two sets of A, B and C keys. CLAR alone still controls RIT/XIT. Choose this mod or Per-Mode Soft Keys, not both. <https://github.com/rwjblue/ft-891-patches/blob/main/patches/softkey-pages/README.md> [#18](https://github.com/rwjblue/ft-891-patches/pull/18) [#1](https://github.com/rwjblue/ft-891-patches/issues/1)
