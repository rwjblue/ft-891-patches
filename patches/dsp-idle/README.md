# DSP Idle Sleep & SPI1 Throttle (`dsp-idle`)

> **STOP — HARDWARE CODEC GUARD (`DSP 02-05` / `CS4270` ONLY):**
> This patch targets **only** FT-891 radios running stock **DSP `02-05`** (`Menu 18-02 DSP VERSION == 02-05`, Cirrus Logic **`CS4270`** audio codec).
> It is **incompatible** with `V02-06` and rev-5 `V02-08` (`TLV320AIC3204`) hardware. Always confirm `Menu 18-02` displays `02-05` before building or flashing any DSP image.

> **Status: Untested offline prototype (`untested`, v0.1.0).** Verified by C674x static hazard audit, offline encoding tests, and real `AH065_V0205.dat` solo + `ft891_scope` stacking checks. Dynamic DSP emulation (`C674xSysEmu`) and physical radio bench verification have **not** been run yet — see [the bench checklist](bench-card.md) and [#228](https://github.com/rwjblue/ft-891-patches/issues/228).

## What it does

Stock FT-891 DSP `02-05` (`TMS320C6746` at `368.64 MHz`) busy-spins 100% in `dsp_main` (`0x11815000`) with zero `IDLE` / `PDCCMD` power-down usage, and re-triggers `SPI1` (`ADC101S021` S-meter ADC) inside `dsp_isr_int7` at ~48 kHz (`20.8 µs` period) even though MAIN only polls S-meter every ~300 ms.

`dsp-idle` captures ~61.5% idle sleep headroom (~160–275 mW at `1.2 V` `CVDD`, estimated **~45–70 mA** at `13.8 V` through the `TPS650061` buck + upstream linear LDOs) with zero audio-chain changes:

1. **Throttles `SPI1`/`INT7` from ~48 kHz to 250 Hz** (5 in-place 32-bit words in `dsp_isr_int7`):
   - Removes the unconditional `SPIDAT0 = 0` self-retrigger at `0x11812ed4` (clearing the parallel `p`-bit on `0x11812ed0`).
   - Adjusts the `LED1` phase-wrap counter at `0x11812f00` from `10000` to `51` so `LED1` keeps its exact ~208 ms blink period at 250 Hz.
   - Removes the 50%-duty-cycle averaging skip at `0x11812f64` and makes `MVK.L2 7, B0` at `0x11812f68` unconditional so `ILC = 7` always initializes the 8-pair `SPLOOP` averaging loop (preventing a 40-second AGC/S-meter freeze at 250 Hz).
2. **Replaces the `dsp_main` busy-spin loop** (`0x11815170` `B.S1 0x1183E000` -> 192 B L2 cave):
   - Always runs `dsp_uart0_cmd_task` (`0x1180eb20`).
   - When `dsp_audio_frame_ready` (`0x11825c9c`, set at 250 Hz by `INT5`) is nonzero, writes `0` to `SPIDAT0` (`0x01f0e038`) right before `CALLP dsp_main_process_task` (`0x11804a84`), so the `~20.8 µs` SPI1 conversion finishes while the CPU is already awake (zero extra `INT7` wakeups from `IDLE`, zero changes to hot 3 kHz `dsp_isr_int5`).
   - Skips `IDLE` whenever `dsp_uart0_rx_count` (`0x11833246`), `dsp_tx_active_flag` (`0x11825c86`), or `dsp_dvs_stage` (`0x11833310`, NOR flash voice-memory state machine) is nonzero.
   - Otherwise sets `PDCCMD.MEGPD` (bit 16 at `0x01810000`), waits 2 cycles, executes `IDLE` (`0x0001e000`), and loops back to `dsp_idle_loop`.

## Stacking & compatibility

- **Target:** DSP `02-05` (`CS4270` codec only). Zero MAIN or PANEL changes.
- **Requires:** None (standalone).
- **Conflicts:** None.
- **Stacks cleanly with `ft891_scope`:** Uses `0x1183E000..0x1183E0BF` (192 B), completely disjoint from `ft891_scope`'s hook (`0x1180EB24`), FFT buffers (`0x1183A000..0x1183C3FF`), cave (`0x1183F000..0x1183FE87`), and virtual peek (`0x1183FF00..0x1183FFFF`). Combined `.dat` size (~128,188 B) stays safely under the 131,072 B (`0x20000`, 2 × 64 KiB) NOR sector ceiling.
- **Excluded from universal `bench-kit` Stage 2D:** Opt-in only via `--include-dsp-0205` with explicit `Menu 18-02 == 02-05` verification.

## Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| DSP `02-05` in-place edits | `0x11812ed0`, `0x11812ed4`, `0x11812f00`, `0x11812f64`, `0x11812f68` | 5 words in `dsp_isr_int7` (250 Hz `SPI1` throttle + continuous AGC/S-meter averaging + 208 ms `LED1` blink). |
| DSP `02-05` hook | `0x11815170` (`B.S1 dsp_idle_loop`) | `dsp_main` loop back-edge; reuses stock `0x11815174` `NOP 5`. |
| DSP L2 cave | `0x1183E000`–`0x1183E0BF` (192 B) | 44 instructions + 4 `NOP` padding words = 6 non-compact 32-byte fetch packets; zero EMIFA (`0x60000000`) references. |
| DSP L2 RAM / Stack | `0 B` L2 RAM, `0 B` stack | Uses only caller-saved `A0..A3` and `B3`. |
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
