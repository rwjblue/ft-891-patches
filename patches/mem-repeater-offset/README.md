# Per-Memory Repeater Offsets & Odd-Split TX (`mem-repeater-offset`)

Stores a per-memory FM repeater offset (or arbitrary odd-split TX frequency)
for standard memory channels `01`–`99` in an external SPI FRAM sidecar table,
so each 6 m and 10 m FM repeater memory keeps its own TX split independently of
global Menu `09-05` (`RPT SHIFT 50MHz`) and `09-04` (`RPT SHIFT 28MHz`).

On stock MAIN `01-10`, each memory channel stores only one frequency plus a
2-bit repeater shift direction (`SIMP`, `+`, or `-`). Changing Menu `09-05`
(for example between 500 kHz, 1 MHz, and an odd-split 6 m repeater such as
53.130 MHz RX / 51.430 MHz TX, `-1.700 MHz`) retroactively changes the TX
frequency of every saved 6 m FM repeater memory channel.

> **Simulator tested only (`cpu`).** Verified in host C unit tests, the H8SX
> CPU simulator, and full dual-MCU `RadioSim` acceptance tests across distinct
> 6 m and 10 m offsets, Kenwood-style `SPL` + `A→M` odd-split saves, `REV`
> input listening, TX band-edge checks, `M→A` round-trip, clear/overwrite
> hygiene, non-FM preservation, reboot persistence, stock rollback safety, and
> Recommended stack coexistence. Physical radio bench verification is pending —
> see the [bench card](bench-card.md).

## How to use it

Two workflows save per-memory splits automatically (no extra menus required):

1. **Odd-split TX via `SPL` + `A→M` (Kenwood style):**
   - Set your **RX** frequency in FM on VFO-A (e.g., `53.130 MHz`).
   - Set your **TX** frequency in FM on VFO-B (e.g., `51.430 MHz`).
   - Enable **`SPL`** (split).
   - Save to any memory channel `01`–`99` with **`A→M`** (front panel or CAT `AM;`).
   - The channel stores `53.130 MHz` with native `-` shift (`+` when TX > RX) in
     the stock memory record and records the exact `1,700,000 Hz` offset in the
     FRAM sidecar. Turn off `SPL` and recall the memory channel: RX stays on
     `53.130 MHz`, TX transmits on `51.430 MHz`, and **`REV`** listens on
     `51.430 MHz`.

2. **Per-channel Menu `09-05` / `09-04` snapshot:**
   - Tune a 6 m or 10 m FM repeater with `+` or `-` shift active (e.g., Menu
     `09-05` = `500 kHz` for one repeater, then `1000 kHz` for another) and save
     with **`A→M`** or CAT **`MW`**.
   - Each memory captures the Menu `09-05` (6 m) or `09-04` (10 m) offset that
     was active at save time. Later changes to Menu `09-05` / `09-04` do not
     alter previously saved memories.

### Additional behavior

- **`M→A` copy back to VFO:** Copying a memory channel whose stored offset
  differs from the current global Menu `09-05` / `09-04` automatically populates
  VFO-A with the RX frequency (`SIMP`), VFO-B with the exact TX frequency
  (`SIMP`), and enables `SPL` so transmitting immediately hits the exact TX
  frequency. Memories whose offset matches the current global menu copy back as
  standard VFO `+`/`-` shift without forcing `SPL`.
- **Native integration:** Hooks directly into `vfo_apply_fm_repeater_shift`
  (`0x026818`), so stock `+`/`-` indicators, **`REV`** input listening, TX
  clarifier, and stock TX band-edge checks (`vfo_check_tx_freq_allowed`) all
  operate normally.
- **Clear / overwrite / tag hygiene:**
  - Overwriting a channel with a simplex or non-FM (SSB, CW, AM, RTTY, DATA)
    memory clears its sidecar entry.
  - Clearing/masking a channel in `M-LIST` clears its sidecar entry.
  - Editing or toggling a memory's alpha-tag (`TAG`) or adjusting CTCSS/DCS in
    memory mode preserves its sidecar entry.
  - Switching a memory to `SIMP` via `RPT` or CAT `OS00;` disables shift
    immediately without erasing the stored offset if you switch back to `+`/`-`.
- **Scope & stock compatibility:**
  - Applies only to standard memory channels `01`–`99` in plain Memory mode on
    10 m (`28.0–29.7 MHz`) and 6 m (`50.0–54.0 MHz`) FM.
  - VFO mode, Memory Tune (`MT`), QMB, PMS (`P1L`–`P9U`), HOME, 60 m (`501`–`513`),
    `EMG`, and all non-FM modes behave identically to stock.
  - Pre-existing memories saved before installing this mod fall back cleanly to
    global Menu `09-04` / `09-05`.
  - **Stock-rollback safe:** Stock 90-byte memory records (`0x275C..0x507D`)
    contain only standard FT-891 fields; flashing back to stock firmware
    preserves every memory cleanly (reverting shift magnitudes to global
    `09-04` / `09-05`).

## Technical details & resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| Target | MAIN `01-10` only | `0 B` PANEL, `0 B` DSP, `0` bus slots |
| MAIN flash cave | `1,556 B` at `0x38000`–`0x38613` | Sidecar FRAM/cache helpers and 5 hook handlers |
| MAIN hooks | `0x026820`, `0x006442`, `0x01B832`, `0x00303C`, `0x0062BE` | FM shift apply, `A→M`, CAT `MW`, memory clear/mask, `M→A` |
| MAIN scratch RAM | `20 B` at `0xFFA400`–`0xFFA413` | Cold-boot header cache, active-channel lookup cache, and 8 B FRAM I/O scratch |
| External SPI FRAM | `808 B` at `0x6C00`–`0x6F27` | 16 B `MRO1` header + `99 × 8 B` channel slots (`tag`, `flags`, XOR checksum, big-endian `offset_mag_hz`) |
| Requires / Conflicts | None / None | Standalone; stacks cleanly with all local and community patches |

### Build & verify

After [toolchain setup](../../CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator),
run `mise -E h8 run verify-all mem-repeater-offset` from the repo root.
