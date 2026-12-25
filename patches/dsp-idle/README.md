# DSP Idle Sleep, SPI1 Throttle & DNR/DNF Gating (`dsp-idle`)

> **STOP — HARDWARE CODEC GUARD (`DSP 02-05` / `CS4270` ONLY):**
> This patch targets **only** FT-891 radios running stock **DSP `02-05`** (`Menu 18-02 DSP VERSION == 02-05`, Cirrus Logic **`CS4270`** audio codec).
> It is **incompatible** with `V02-06` and rev-5 `V02-08` (`TLV320AIC3204`) hardware. Always confirm `Menu 18-02` displays `02-05` before building or flashing any DSP image.

> **Status: Simulator-verified (`cpu`, v0.2.0).** Verified by C674x static hazard audit, offline encoding tests, real `AH065_V0205.dat` solo + `ft891_scope` stacking checks, and the native C99 C674x system emulator (bit-exact audio checksums, `MEGPD` sleep measurements, 250 Hz `SPI1`, live UART0 DNR/DNF toggle resets, and `[-0.9f, +0.9f]` limiter unit checks). Physical radio bench verification is pending — see [the bench checklist](bench-card.md) and [#228](https://github.com/rwjblue/ft-891-patches/issues/228).

## What it does

Stock FT-891 DSP `02-05` (`TMS320C6746` at `368.64 MHz`) busy-spins 100% in `dsp_main` (`0x11815000`) with zero `IDLE` / `PDCCMD` power-down usage, re-triggers `SPI1` (`ADC101S021` S-meter ADC) inside `dsp_isr_int7` at ~48 kHz (`20.8 µs` period) even though MAIN only polls S-meter every ~300 ms, and executes the full `dsp_dnr_update` (~12% CPU) and `dsp_auto_notch_run` (~8.2% CPU) filter pipelines on every 250 Hz AF frame even when DNR and DNF are turned OFF.

`dsp-idle` v0.2.0 captures **`70.9%`** `MEGPD` idle sleep during active unmuted SSB RX (`GP0[9] = 1`, DNR/DNF OFF — up from `53.1%` in v0.1.0, saving ~297k cycles / **+20.1% CPU** per 250 Hz frame) and `65.9%`–`72.1%` during squelched/muted RX:

1. **Throttles `SPI1`/`INT7` from ~48 kHz to 250 Hz** (5 in-place 32-bit words in `dsp_isr_int7`):
   - Removes the unconditional `SPIDAT0 = 0` self-retrigger at `0x11812ed4` (clearing the parallel `p`-bit on `0x11812ed0`).
   - Adjusts the `LED1` phase-wrap counter at `0x11812f00` from `10000` to `51` so `LED1` keeps its exact ~208 ms blink period at 250 Hz.
   - Removes the 50%-duty-cycle averaging skip at `0x11812f64` and makes `MVK.L2 7, B0` at `0x11812f68` unconditional so `ILC = 7` always initializes the 8-pair `SPLOOP` averaging loop (preventing a 40-second AGC/S-meter freeze at 250 Hz).
2. **Replaces the `dsp_main` busy-spin loop** (`0x11815170` `B.S1 dsp_idle_loop` -> `0x11836700` cave):
   - Always runs `dsp_uart0_cmd_task` (`0x1180eb20`).
   - When `dsp_audio_frame_ready` (`0x11825c9c`, set at 250 Hz by `INT5`) is nonzero, writes `0` to `SPIDAT0` (`0x01f0e038`) right before `CALLP dsp_main_process_task` (`0x11804a84`), so the `~20.8 µs` SPI1 conversion finishes while the CPU is already awake (zero extra `INT7` wakeups from `IDLE`, zero changes to hot 3 kHz `dsp_isr_int5`).
   - Skips `IDLE` whenever `dsp_uart0_rx_count` (`0x11833246`), `dsp_tx_active_flag` (`0x11825c86`), or `dsp_dvs_stage` (`0x11833310`, NOR flash voice-memory state machine) is nonzero.
   - Otherwise sets `PDCCMD.MEGPD` (bit 16 at `0x01810000`), waits 2 cycles, executes `IDLE` (`0x0001e000`), and loops back to `dsp_idle_loop`.
3. **Gates `dsp_dnr_update` off when DNR is disabled** (v0.2.0, parallel hook `CALLP.S2 dsp_dnr_gate, B3 ||` at `0x11809294` in non-compact FP `0x11809280`):
   - Checks `dsp_reg_dnr_level` (`0x11832096`); when nonzero, tail-branches directly to stock `dsp_dnr_update` (`0x1180da0c`) with `A4` and `B3` intact.
   - When `0` (OFF), checks previous-active-level latch `0x1182f5c6`: on the single `nonzero -> 0` transition frame, tail-jumps to leaf `dsp_dnr_init` (`0x1180d800`) to zero all 128 adaptive weights, biquads, and the dry-to-wet crossfade ramp (`0x1182f5d0 = 0.0f`) so future `0 -> N` re-enables fade in smoothly with zero stale-band transient; on steady-state OFF frames, returns immediately (`B.S2 B3`) leaving `*A4` bit-identical to stock.
4. **Gates `dsp_auto_notch_run` off when DNF is disabled** (v0.2.0, parallel hook `CALLP.S2 dsp_auto_notch_gate, B3 ||` at `0x1180928c` in non-compact FP `0x11809280`):
   - Checks `dsp_reg_auto_notch` (`0x11832098`); when nonzero, tail-branches directly to stock `dsp_auto_notch_run` (`0x118072c0`) with `A4` and `B3` intact.
   - When `0` (OFF), clears `dsp_auto_notch_cached_command` (`0x11822006 = 0`) so the next `0 -> 1` enable triggers stock's full 2-bank LMS reset inside `dsp_auto_notch_update` (`0x11806ccc`), runs a 48-sample in-place `[-0.9f, +0.9f]` float limiter on `*A4` (~747 cycles / `0.05%` CPU, matching stock `dsp_auto_notch_run`'s unconditional clamp before the 24-bit McASP0 DAC), and returns (`B.S2 B3`).

## Stacking & compatibility

- **Target:** DSP `02-05` (`CS4270` codec only). Zero MAIN or PANEL changes.
- **Requires:** None (standalone).
- **Conflicts:** None.
- **Stacks cleanly with `ft891_scope`, `ft891_eq`, `cat-dvs-upload`, and `cessb`:** Uses `0x11836700..0x1183681F` (288 B), completely disjoint from `ft891_scope`'s hook (`0x1180EB24`), FFT buffers (`0x1183A000..0x1183C3FF`), cave (`0x1183F000..0x1183FE87`), and virtual peek (`0x1183FF00..0x1183FFFF`), `ft891_eq` (`0x1183A000..0x1183FE60`), `cat-dvs-upload` (`0x11836900..0x11836D3F`), and `cessb` (`0x11836000..0x1183665F`). Full 4-way combined `.dat` size (`131,020 B`) stays safely under the `131,072 B` (`0x20000`, 2 × 64 KiB) NOR sector ceiling (`52 B` headroom).
- **Excluded from universal `bench-kit` Stage 2D:** Opt-in only via `--include-dsp-0205` with explicit `Menu 18-02 == 02-05` verification.

## Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| DSP `02-05` in-place edits | `0x11812ed0`, `0x11812ed4`, `0x11812f00`, `0x11812f64`, `0x11812f68` | 5 words in `dsp_isr_int7` (250 Hz `SPI1` throttle + continuous AGC/S-meter averaging + 208 ms `LED1` blink). |
| DSP `02-05` hooks | `0x1180928c` (`CALLP.S2 dsp_auto_notch_gate, B3 \|\|`), `0x11809294` (`CALLP.S2 dsp_dnr_gate, B3 \|\|`), `0x11815170` (`B.S1 dsp_idle_loop`) | Preserves parallel `p`-bit in non-compact FP `0x11809280`; reuses stock `0x11815174` `NOP 5`. |
| DSP L2 cave | `0x11836700`–`0x1183681F` (288 B) | 68 active instructions + 4 `NOP` padding words = 9 non-compact 32-byte fetch packets; zero EMIFA (`0x60000000`) references. |
| DSP L2 RAM / Stack | `0 B` L2 RAM, `0 B` stack | Uses only caller-saved `A0..A7`, `B0`, and `B3`. |
| MAIN / PANEL | `0 B` | DSP-only patch (`"format": "dat-l2"`). |

## Build & verify

```sh
mise run check
mise -E h8 run verify-all dsp-idle
```

Build a clean-room `"dat-l2"` JSON (or private stock-verified JSON outside any Git/jj checkout):

```sh
OUT=$(mktemp -d)
mise run build-patch patches/dsp-idle/patch.toml --out "$OUT/dsp-idle.public.patch.json"
mise run build-patch patches/dsp-idle/patch.toml \
  --image /path/to/AH065_V0205.dat --stackable --out "$OUT/dsp-idle.patch.json"
```

See [the bench checklist](bench-card.md) before any physical radio test.
