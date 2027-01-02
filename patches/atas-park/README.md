# ATAS-120A Park Mode · MAIN 01-10

![RadioSim FT-891 LCD strip showing MODS -> PARK, RF-free DC retract countdown, and PARKED completion](../../docs/screenshots/atas-park.png)

[Issue #401](https://github.com/rwjblue/ft-891-patches/issues/401) ·
[Bench verification card](bench-card.md)

One-tap hands-free, RF-free DC-only ATAS-120A retract from **`MODS → PARK`**
(`TOOL:PARK`, permanent code `0xac`, automatically bindable to plain
`A`/`B`/`C`, `F + A/B/C`, and `F + MULTI`).

## How it works

1. On idle RX with Menu `16-15 TUNER SELECT = ATAS`, tap **`MODS → PARK`** (or
   any bound soft key / Shift shortcut).
   - If Menu `16-15` is not `ATAS`, the radio refuses with an error beep and a
     2-second `SET ATAS` toast without energizing the motor or transmitting.
2. **RF-free DC-only retract:** sets ATAS busy (`0xff2054` bit 5, **never**
   setting the TX request bit 4), drives the stock ATAS motor DOWN DC voltage
   (`RF DAC CH10 = 0x51`, ~8–9 V DC, zero RF carrier) with stock overcurrent
   supervision (`atas_overcurrent_check` on `io_porta` bit 7) active, and runs
   a bounded **60-second** timer (`PARK 60s`..`PARK 1s`) matching stock
   auto-tune's retract ceiling so the ATAS-120A bottom limit switch halts
   travel cleanly.
3. **Instant abort:** pressing **any** front-panel key (`key-bus`
   `modal_key_ext[2]`), tapping the bound shortcut again, keying PTT/MOX/CW,
   changing Menu `16-15`, triggering `TNR` / `CAT AC000;`, or tripping
   overcurrent immediately stops retract via the stock **100 ms brake-to-off**
   sequence (`0x60` → `0x00`), clears the known-position bit (`atas_persisted_flags`
   bit 6 = `0`), and shows `PARK ABORT` or `PARK FAULT`.
4. **Clean post-park `TNR` extension:** when the 60-second retract finishes
   cleanly, `atas-park` finishes the 100 ms brake-to-off sequence, saves
   `60,000,000 Hz` as `atas_last_tuned_freq_hz` (FRAM `0x017e`) with
   `atas_persisted_flags` bit 6 = `1` (known) and bit 7 = `0` (UP, FRAM
   `0x017c`), plays the ATAS completion chime, and shows `PARKED`. The next
   normal `TNR` tune on HF extends directly instead of running another
   60-second blind retract first.

## Footprint & coexistence

- **MAIN 01-10:** code cave at `0x56700` (zero stock hooks), `8 B` scratch RAM
  (`0xFF9A58..0xFF9A5F`), `0 B` extra FRAM (updates stock ATAS FRAM
  `0x017c..0x0181` via stock helpers).
- **Bus slots:** `lifecycle-bus` 1.2+ extended slot `9` (`0x58e44`), `key-bus`
  1.2+ `modal_key_ext` slot `2` (`0x58e08`), `display-bus` 0.8+ extended slot
  `9` (`0x58e24`), and `function-pages` 1.2+ extended `MODS` slot `10`
  (`0x49e90`, `TOOL:PARK`, code `0xac`).
- **Coexistence:** stacks cleanly with `atas-tune`, `cat-atas-tune`,
  `softkey-pages`, `menu-favorites`, and `shift-multi`.
- **PANEL / DSP:** `0 B` (MAIN-only, compatible with all hardware revisions).
