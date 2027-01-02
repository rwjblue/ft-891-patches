# ATAS-120A Park Mode — Bench Verification Card

**Status:** Simulator tested (`0.1.0`) — physical FT-891 + ATAS-120A bench verification required.
**Board scope:** MAIN `01-10` only (`0 B` PANEL, `0 B` DSP).
**Dependencies:** `key-bus` (1.2.0+), `lifecycle-bus` (1.2.0+), `function-pages` (1.2.0+), `display-bus` (0.8.0+).

## Safety prerequisites

- Use a grounded, properly mounted ATAS-120A with a direct DC coax path (no DC-blocking balun or dummy load inline during motor tests) and a current-limited power supply.
- Monitor RF output on an inline wattmeter to verify **0 W RF** throughout parking.

## Bench verification checklist

1. **Non-ATAS refusal:**
   - Set Menu `16-15 TUNER SELECT = OFF` (or `EXTERNAL`).
   - Run `MODS → PARK` and confirm error beep, `SET ATAS` toast, zero DC bias change on coax, and zero TX.
2. **Full RF-free retract (`16-15 = ATAS`):**
   - Start with the ATAS-120A extended (e.g., tuned on 40 m or 20 m).
   - Tap `MODS → PARK` (or a bound `A`/`B`/`C` or `F+A/B/C` shortcut).
   - Confirm:
     - Inline wattmeter reads **0 W** (zero RF TX, TX LED stays off).
     - Coax bias drops to ATAS DOWN (~8–9 V DC) and the whip retracts smoothly.
     - LCD top-center counts down `PARK 60s` → `PARK 1s`.
     - Bottom limit switch halts travel cleanly with no false overcurrent trip.
     - At 0 s, motor brakes for 100 ms (`PARK STOP`) and cuts to 0 V DC, completion chime sounds, and `PARKED` toast appears.
3. **Post-park direct extension:**
   - Immediately press `TNR` on 20 m (or 40 m) after parking and confirm the radio extends the whip directly (no second 60 s blind retract) and tunes cleanly.
4. **Instant abort checks:**
   - Start `MODS → PARK` from an extended whip and press any front-panel key mid-retract: confirm immediate stop (`PARK STOP` → `PARK ABORT`), 0 V DC after 100 ms, and that releasing the key triggers no unintended action.
   - Repeat aborting via microphone PTT: confirm motor stops cleanly before/without RF collision.
5. **Coexistence:**
   - Verify stacking with `atas-tune` and `cat-atas-tune` (`AC002;` / `AC000;`).
