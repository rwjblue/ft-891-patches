# Bench verification card — `cat-queue-sync`

> **Safety reminder:** This is a receive-path CAT queue synchronization fix
> (zero TX path changes, zero PANEL or DSP changes, 0 B RAM, 0 B FRAM). Keep a
> verified stock `AH065_M_V0110.SFL` image and settings backup ready before
> flashing.

These are proposed physical bench checks, not measured results. Current
verification is `cpu` (host C, H8SX simulator, and dual-MCU `RadioSim`).

## Pre-flight

- [ ] Verify stock MAIN `01-10` image SHA-256 (`ce63d753…`), confirm
      `expect = 1a086aa8` at `0x019298`, and build `cat-queue-sync.patch.json`.
- [ ] Flash MAIN via `891flash`, power-cycle the radio, and confirm normal
      operating receive and `ID;` (`ID0650;`) over USB CAT.

## Test matrix (USB CAT at 38400 bps)

### 1. Back-to-back CAT bursts at 38400 bps
- [ ] Set Menu `05-06 CAT RATE` to **`38400`** (`EX05063;`).
- [ ] From a host script, send 1,000 consecutive unpaced multi-command bursts
      such as `FA014200000;MD02;FA;MD0;` with no inter-command delay between
      commands inside each burst.
- [ ] Confirm zero `?;` replies and 100% matching `FA014200000;MD02;` responses.

### 2. Auto Information (`AI1;`) + active rig control
- [ ] Enable Auto Information (`AI1;`), spin the main VFO dial while sending
      back-to-back `FA;MD0;ID;` queries at 38400 bps.
- [ ] Confirm zero `?;` errors, no dropped CAT replies, and clean return after
      `AI0;`.

### 3. Rig-control software soak (Hamlib / WSJT-X / FLRig)
- [ ] Run normal WSJT-X or `rigctld` polling for 10+ minutes at 38400 bps while
      switching bands, modes, and menus; confirm zero spurious `?;` protocol
      retries and normal front-panel / CW keyer responsiveness.

### 4. Coexistence with `ft891_scope` (if installed)
- [ ] If stacking with upstream `ft891_scope`, verify both normal CAT bursts
      and waterfall/scope CAT operation continue working cleanly (`0x0192db`
      hook untouched).

## Rollback

Reflash stock `AH065_M_V0110.SFL` via `891flash`. `cat-queue-sync` writes no
FRAM slots, so stock firmware resumes cleanly without a factory reset.
