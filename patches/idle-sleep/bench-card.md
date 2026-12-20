# Bench verification card — `idle-sleep`

Use this checklist when measuring and verifying `patches/idle-sleep` v0.2.0 (MAIN `01-10` + PANEL `01-01`: CPU `SLEEP`, post-boot `SCKCR = 0x0112` clock reduction to `Iφ = Pφ = 22.12 MHz` / `Bφ = 11.06 MHz`, and MAIN unused `TMR0..7` + idle `SCI6` stops) on a physical FT-891 with an inline ammeter or bench PSU current readout at 13.8 V (no internal probing required) and a 50 Ω dummy load for TX checks.

## Pre-flight

- [ ] Built stackable `.patch.json` against your verified local `AH065_M_V0110.bin` and `AH065_P_V0101.bin`:
  - `mise -E h8 run build-patch patches/idle-sleep/patch.toml --image "$MAIN" --image "$PANEL" --stackable --out /tmp/ft891_idle_sleep.patch.json`
- [ ] Recorded **stock baseline** RX current at 13.8 V (consistent band, volume, backlight brightness, squelched/quiet RX, no antenna/dummy load) and **stock standby** current after soft power-off (~19 mA).
- [ ] Confirmed clean flashing and boot with MAIN-only first (optional mixed-flash sanity check), then MAIN + PANEL together.

## Current measurement (13.8 V inline / PSU readout)

Expected combined 3.3 V / 13.8 V RX reduction vs. stock for v0.2.0 (`SLEEP` + `SCKCR = 0x0112` + unused MAIN `TMR0..7`/`SCI6` stops): **~25–53 mA** (1:1 through the linear 3.3 V LDOs). Record readings under identical settings (same frequency, mode, AF level, backlight level, and squelch state):

- [ ] Stock MAIN + stock PANEL: RX = `____ mA`, soft power-off standby = `____ mA`
- [ ] Patched MAIN + stock PANEL: RX = `____ mA`, soft power-off standby = `____ mA`
- [ ] Patched MAIN + patched PANEL: RX = `____ mA`, soft power-off standby = `____ mA`

## Functional & non-regression checks

- [ ] **Boot & quiet RX soak (≥ 5 minutes):** Radio powers on at stock boot cadence with no watchdog resets, display flickers, or PANEL link hiccups.
- [ ] **Rapid VFO & MULTI tuning:** Spin Main VFO and MULTI rapidly; confirm smooth frequency tracking and immediate LCD updates with zero lag or UART overrun at 22.12 MHz.
- [ ] **CAT burst & FRAM backup test (38,400 bps):** Run continuous `FA;IF;DA;` polling (e.g., Hamlib / WSJT-X / flrig) for ≥ 2 minutes plus a read-only FRAM backup (`SPR` stream); confirm zero timeouts, dropped bytes, or `?;` replies.
- [ ] **Menu, F-LIST, and band scope:** Open Menu, browse items, toggle `F-LIST` functions, and run the built-in LCD band scope sweep; confirm normal sweep cadence and exit.
- [ ] **CW QSK & SSB PTT (into 50 Ω dummy load):** Key CW with QSK break-in ON and key SSB PTT at low power (10 W); confirm crisp keying/unkeying, unchanged sidetone pitch, zero added latency, and clean return to RX.
- [ ] **External FC-50 tuner attach/tune (if an FC-50 is on hand):**
  - [ ] Power off, attach the FC-50 control cable, power on, set Menu `16-15 TUNER SELECT = EXTERNAL`, and run a tune/bypass cycle via `[TUNE]`; confirm normal `SCI6` handshake and relay tuning (`tuner_sci6_init` keeps `MSTPC14` clear).
  - [ ] Power off, remove the FC-50, and confirm normal boot and RX current reduction with idle `SCI6` stopped.
- [ ] **Soft power-off & Standby current:**
  - [ ] Hold `[PWR]` until the radio powers off; confirm standby current returns to stock baseline (~19 mA, verifying `SBYCR.SSBY = 1` on both MAIN and PANEL) and `[PWR]` turns the radio back on cleanly.
  - [ ] Send CAT `PS0;` and confirm the same clean Standby current and wake via `[PWR]` or `PS1;`.
- [ ] **DC power-loss recovery (optional):** Cut 13.8 V bench supply while on RX, restore 13.8 V, and confirm clean power-on with saved VFO/settings intact.
