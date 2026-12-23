# Bench verification card — `scope-band-switch`

> **Safety reminder:** This is a receive-only spectrum-scope fix (zero TX path
> changes, zero PANEL or DSP changes). Keep a verified stock
> `AH065_M_V0110.SFL` image and settings backup ready before flashing.

These are proposed physical bench checks, not measured results. Current
verification is `cpu` (host C, H8SX simulator, and dual-MCU `RadioSim`).

## Pre-flight

- [ ] Verify stock MAIN `01-10` image SHA-256 (`ce63d753…`), confirm
      `expect = 5e028526` at `0x0286c2`, and build `scope-band-switch.patch.json`.
- [ ] Flash MAIN via `891flash`, power-cycle the radio, and confirm normal
      operating receive and CAT (`ID;`).

## Boundary-crossing scope sweep checks (signal generator or antenna)

### 1. `13.9 MHz` 1st-LO VCO boundary (just below 20 m)
- [ ] Tune VFO-A to **`13.880 MHz`** (or `14.000 MHz` with `500 kHz` span) and
      inject a steady CW carrier on the **opposite** side of `13.9 MHz`
      (e.g., `13.920 MHz` when tuned to `13.880 MHz`, or `13.850 MHz` when
      tuned to `14.000 MHz`).
- [ ] Open Band Scope (`SCP`) and run a sweep (`SWP`): confirm the signal on
      the far side of `13.9 MHz` renders cleanly at normal level (no dead/flat
      VCO drop-out across `13.9 MHz`).
- [ ] Confirm receive audio and S-meter on the operating VFO return cleanly
      after the sweep finishes.

### 2. `9.9 MHz` RX BPF boundary (just below 30 m)
- [ ] Tune VFO-A to **`9.880 MHz`** (below `9.9 MHz`, `1.7–9.9 MHz` BPF) and
      inject a carrier at **`9.920 MHz`** (above `9.9 MHz`, `9.9–20.9 MHz` BPF),
      and repeat in reverse (`9.920 MHz` VFO, `9.880 MHz` carrier).
- [ ] Run a Band Scope sweep: confirm the carrier across `9.9 MHz` shows full
      passband sensitivity instead of RX BPF roll-off.

### 3. `20.9 MHz` and `33.0 MHz` boundaries (optional)
- [ ] Repeat across `20.9 MHz` (RX BPF) and `33.0 MHz` (combined RX BPF +
      1st-LO VCO 2 ↔ 3) and confirm clean traces and clean VFO restore.

### 4. Non-regression & coexistence
- [ ] Confirm in-band sweeps (e.g., `14.074 MHz` with `100 kHz` span) complete
      at normal speed without extra artifacts.
- [ ] Abort an active sweep by keying PTT into a dummy load and releasing:
      confirm normal TX and clean RX recovery on the operating VFO.
- [ ] If stacked with `scope-auto-level`, confirm `AUT`/`LV1`/`LV2`/`LV3`
      scaling works normally.

## Rollback

Reflash stock `AH065_M_V0110.SFL` via `891flash`. `scope-band-switch` writes
no FRAM slots, so stock firmware resumes cleanly without a factory reset.
