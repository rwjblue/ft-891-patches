# Bench verification card — `mem-repeater-offset`

> **Safety reminder:** Use a 50 Ω dummy load for all transmit tests. Keep a
> verified stock `AH065_M_V0110.SFL` image and FRAM backup ready before
> flashing.

These are proposed physical bench checks, not measured results. Current
verification is `cpu` (host C, H8SX simulator, and dual-MCU `RadioSim`).

## Pre-flight

- [ ] Verify stock MAIN `01-10` image SHA-256 (`ce63d753…`), confirm hook
      `expect` bytes match, and build `mem-repeater-offset.patch.json`.
- [ ] Flash MAIN via `891flash`, power-cycle the radio, and confirm normal
      receive, memory recall, and CAT (`ID;`).

## Test matrix (dummy load + frequency counter or second receiver)

### 1. Distinct 6 m FM menu-snapshot offsets
- [ ] Set Menu `09-05` (`RPT SHIFT 50MHz`) = `1000 kHz`, tune VFO-A to
      `53.010 MHz` FM with `-` shift, and save to `M-01` via `A→M`.
- [ ] Change Menu `09-05` = `500 kHz`, tune VFO-A to `52.890 MHz` FM with `-`
      shift, and save to `M-02` via `A→M`.
- [ ] Change Menu `09-05` = `2000 kHz`, switch to Memory mode:
  - [ ] Recall `M-01`, key PTT into dummy load: verify TX = `52.010 MHz`
        (`-1.000 MHz`). Press `REV`: verify RX = `52.010 MHz`.
  - [ ] Recall `M-02`, key PTT into dummy load: verify TX = `52.390 MHz`
        (`-500 kHz`). Press `REV`: verify RX = `52.390 MHz`.

### 2. Odd-split 6 m FM via `SPL` + `A→M`
- [ ] In VFO mode, set VFO-A = `53.130 MHz` FM (`SIMP`), VFO-B = `51.430 MHz`
      FM (`SIMP`), enable `SPL`, and save to `M-03` via `A→M`.
- [ ] Turn `SPL` OFF, switch to Memory mode, recall `M-03`:
  - [ ] Verify RX displays `53.130 MHz` with `-` shift indicator.
  - [ ] Key PTT into dummy load: verify TX = `51.430 MHz` (`-1.700 MHz`).
  - [ ] Press `REV`: verify RX tunes to `51.430 MHz`; press `REV` again to
        return to `53.130 MHz`.

### 3. 10 m FM offsets & odd-split
- [ ] Save `M-10` at `29.620 MHz` FM `-` with Menu `09-04` = `100 kHz`, and
      `M-11` via `SPL` + `A→M` at `29.680 MHz` RX / `29.500 MHz` TX (`-180 kHz`).
- [ ] Change Menu `09-04` = `500 kHz`; verify `M-10` transmits on `29.520 MHz`
      and `M-11` transmits on `29.500 MHz`.

### 4. Reboot persistence, `M→A`, clear hygiene, and non-FM
- [ ] Power-cycle the radio and re-verify `M-01`, `M-02`, `M-03`, `M-10`, and
      `M-11` transmit on their exact saved TX frequencies.
- [ ] Recall `M-03` (`53.130 / 51.430`) while Menu `09-05` = `2000 kHz` and
      run `M→A`: verify VFO-A = `53.130 MHz` (`SIMP`), VFO-B = `51.430 MHz`
      (`SIMP`), and `SPL` is enabled.
- [ ] Overwrite `M-02` with `14.200 MHz` USB and confirm normal simplex SSB TX.
- [ ] Clear/mask `M-03` via `M-LIST` `CLR` and verify normal clear behavior.

## Rollback

Reflash stock `AH065_M_V0110.SFL` via `891flash`. Stock 90-byte memory records
are untouched, so all memories load cleanly on stock firmware without a factory
reset (shift magnitudes revert to global Menu `09-04` / `09-05`).
