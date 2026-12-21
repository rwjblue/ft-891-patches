# Bench verification card — `dsp-idle`

> **STOP — MANDATORY HARDWARE PRE-FLIGHT (`Menu 18-02 == 02-05` ONLY):**
>
> 1. Power on the FT-891 and open **Menu `18-02` (`DSP VERSION`)**.
> 2. **Confirm it displays `02-05`** (Cirrus Logic **`CS4270`** audio codec).
> 3. **DO NOT PROCEED** if `Menu 18-02` displays **`02-06`**, **`02-08`** (rev-5 `TLV320AIC3204` codec), or anything other than `02-05`. Flashing a `02-05` DSP image onto `V02-06`/`V02-08` hardware will break DSP audio/codec operation.
> 4. Verify your local stock `AH065_V0205.dat` SHA-256 matches `c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600` (124,260 bytes) and keep a known-good copy ready for rollback.

Use this checklist when measuring and verifying `patches/dsp-idle` v0.2.0 (`DSP 02-05` / `CS4270` only) on a physical FT-891 with an inline ammeter or bench PSU current readout at **13.8 V** and a **50 Ω dummy load** for TX checks.

## Pre-flight & recovery readiness

- [ ] Confirmed **Menu `18-02 DSP VERSION == 02-05`** on the target radio.
- [ ] Verified stock `AH065_V0205.dat` checksum (`124,260` bytes, SHA-256 `c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600`).
- [ ] Confirmed installed DSP version over normal-mode CAT (`ft891flash --check-versions "$PORT"`) and confirmed `DSP WRITE MODE` (`[PWR/LOCK]` + `[F]` + `[C]` while powering on; do **not** slide MAIN `PGM` switch for DSP updates).
- [ ] Built private `.dat` / stackable `"dat-l2"` JSON strictly outside any Git/jj checkout:
  - `mise run build-patch patches/dsp-idle/patch.toml --image /path/to/AH065_V0205.dat --stackable --out /tmp/ft891_dsp_idle.patch.json`
- [ ] Confirmed composed `.dat` file length is `≤ 131,072` bytes (`0x20000`, 2 × 64 KiB NOR sectors) — solo is `124,620` B; stacked with `ft891_scope` is `128,348` B — and flashed in `DSP WRITE MODE` with version and SHA-256 guards:
  - `ft891flash --dsp --installed-version 02-05 --expect-sha256 "dsp:<candidate-sha256>" "$PORT" /path/to/patched/AH065_V0205.dat`
- [ ] Recorded **stock baseline** 13.8 V RX current (consistent band, mode, AF gain, backlight level, squelched/quiet RX, 50 Ω dummy load or terminated input).

## Stock `AH065_V0205.dat` recovery procedure

`dsp-idle` contains **zero** EMIFA NOR flash (`0x60000000`) references, so the NOR-resident DSP secondary bootloader remains untouched. To restore stock DSP `02-05` at any time:

1. Turn off the radio. Disconnect antenna, mic, key, and accessories; leave stable 13.8 V DC and the CP210x Enhanced CAT USB cable connected (keep rear `PGM` switch at `RIGHT`).
2. Hold **`[PWR/LOCK]` + `[F]` + `[C]`** until the display reads **`DSP WRITE MODE`**.
3. Run:
   ```sh
   # Normal mode first (optional if already verified above):
   ft891flash --check-versions "$PORT"
   # In DSP WRITE MODE ([PWR/LOCK]+[F]+[C]):
   ft891flash --dsp --installed-version 02-05 --expect-sha256 "dsp:c5ca7361d8baa5891994c54baf94b1f879a7e504bc2a3f8f3e4181c7f7d53600" "$PORT" /path/to/stock/AH065_V0205.dat
   ```
4. Power-cycle the radio and confirm **Menu `18-02`** reads `02-05` and RX audio/S-meter operate normally.

## 13.8 V inline current measurement protocol

Expected RX current reduction vs. stock DSP `02-05` with DNR and DNF OFF (`70.9%` active-RX `MEGPD` sleep vs. `53.1%` in v0.1.0): **~55–85 mA** at 13.8 V (`~200–320 mW` saved at `1.2 V` `CVDD` through the `TPS650061` buck + upstream linear LDO). Turning DNR or DNF ON should raise current smoothly back toward v0.1.0 levels (`60.3%` / `63.7%` `MEGPD` sleep). Measure under identical band, mode, AF level, backlight level, and input termination:

- [ ] Stock DSP `02-05` (quiet SSB RX, DNF/DNR OFF): `____ mA` @ `13.8 V`
- [ ] Stock DSP `02-05` (quiet CW narrow RX, 500 Hz): `____ mA` @ `13.8 V`
- [ ] `dsp-idle` solo (quiet SSB RX, DNF/DNR OFF): `____ mA` @ `13.8 V` (delta = `____ mA`)
- [ ] `dsp-idle` solo (quiet SSB RX, DNR=5, DNF OFF): `____ mA` @ `13.8 V` (delta vs OFF = `____ mA`)
- [ ] `dsp-idle` solo (quiet SSB RX, DNR OFF, DNF ON): `____ mA` @ `13.8 V` (delta vs OFF = `____ mA`)
- [ ] `dsp-idle` solo (quiet CW narrow RX, 500 Hz): `____ mA` @ `13.8 V` (delta = `____ mA`)
- [ ] `dsp-idle` + `ft891_scope` stacked (if testing stacked): `____ mA` @ `13.8 V`

## Functional & non-regression checks

- [ ] **Boot & quiet RX soak (≥ 10 minutes):** Radio boots cleanly, Menu `18-02` reports `02-05`, zero audio dropouts, clicks, buzz, or DSP resets.
- [ ] **AGC & S-meter responsiveness (critical 250 Hz `SPI1` check):** Inject a stepped RF signal or tune across a strong carrier/WWV; verify S-meter tracks immediately with **zero** multi-second stall or 40-second freeze, and AGC attack/decay sounds identical to stock.
- [ ] **DNR & DNF toggle transient and overload checks (v0.2.0 Phase 2 gates):**
  - Toggle `DNR` (`OFF -> level 5 -> OFF -> level 5`, including after changing bands/noise floors): confirm smooth ~0.8 s fade-in with **zero** pop, click, or stale-band burst (verifying `dsp_dnr_init` reset on disable).
  - Toggle `DNF` (`OFF -> ON -> OFF -> ON`) on a steady carrier/heterodyne: confirm crisp notch convergence every time with **zero** stale-weight glitch (verifying `0x11822006 = 0` reset) and clean audio on strong signal spikes (verifying the `[-0.9f, +0.9f]` limiter).
  - Toggle `NB`, `CONTOUR`, `APF`, `WIDTH`, and `SHIFT` on SSB and CW; confirm instant response and clean audio with zero artifacts.
- [ ] **UART0 / CAT link responsiveness:** Poll `SM0;` (S-meter) and change modes/widths rapidly via CAT and front panel for ≥ 2 minutes; confirm zero DSP command lag or timeouts.
- [ ] **TX & CW QSK (into 50 Ω dummy load):** Key CW with QSK break-in ON and key SSB PTT at low power (10 W); confirm clean TX audio/keying, accurate PO/ALC/SWR metering, and immediate return to RX (verifying `dsp_tx_active_flag` guard).
- [ ] **DVS voice memory (if equipped / tested):** Record and play back a short DVS voice message; confirm clean NOR flash operation without stalling (verifying `dsp_dvs_stage` guard).
- [ ] **Stacked `ft891_scope` check (optional):** Arm and read `ZS` spectrum frames over CAT; confirm normal FFT spectrum output alongside reduced idle RX current.
- [ ] **Clean stock rollback:** Flash stock `AH065_V0205.dat` via `DSP WRITE MODE` and verify current returns to stock baseline.
