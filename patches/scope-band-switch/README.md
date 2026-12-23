# Spectrum Scope RX BPF & VCO Band Switch Fix (`scope-band-switch`)

Fixes a stock MAIN `01-10` bug where the built-in spectrum scope sweeps across
an RX band-pass filter (`1.7`, `9.9`, `20.9`, or `33.0 MHz`) or 1st-LO VCO
(`13.9` or `33.0 MHz`) boundary without latching the new filter or VCO bank
into the 24-bit RF shift register.

In stock MAIN `01-10`, `synth_tune_scope_freq` (`0x028648`) recomputes
`synth_rx_band_index` (`0xff23ac`) and `pll_vco_band_sel` (`0xff2388`), flags
VCO bank changes for the 20-tick settle delay, asserts the 6-tick `PM2`
blanking pulse, and reprograms the 1st-LO PLL and both DDS chips — but omits
`rf_shift_reg_update` (`0x027e1c`). As a result, the hardware RX BPF and 1st-LO
VCO bank stay latched on the pre-sweep band for the entire sweep until state
`4` restores the operating VFO.

`scope-band-switch` hooks the tail call of `synth_tune_scope_freq` at
`0x0286c2` to call `dds_program_2nd_3rd_lo` (`0x028526`) and tail-jump into
stock `rf_shift_reg_update` (`0x027e1c`), matching the exact hardware sequence
in `vfo_frequency_synth_task` (`0x0266a0` → `0x0266a4`).

> **Simulator tested only (`cpu`).** Verified in host C unit tests, the H8SX
> CPU simulator, and full dual-MCU `RadioSim` acceptance tests (decoding live
> Port A latch-6 shift-register transfers across `9.9`, `13.9`, and `33.0 MHz`,
> state-4 VFO restoration, and Recommended stack coexistence alongside
> `scope-auto-level`). Physical bench verification is still pending — see the
> [bench card](bench-card.md).

## How it works

- **Exact stock sequence:** Replaces `0x0286c2` (`jsr @0x028526:24` right
  before `rts`) with `jmp @_scope_band_switch_tail:24` into an 8-byte cave that
  runs `jsr @0x028526:24` (`dds_program_2nd_3rd_lo`) and `jmp @0x027e1c:24`
  (`rf_shift_reg_update`).
- **Zero extra traffic on in-band bins:** Stock `rf_shift_reg_update` compares
  the newly assembled 3-byte image against `rf_shift_reg_last_bytes`
  (`0xff23b4`–`0xff23b6`) and returns without touching Port A whenever the
  bytes are unchanged (and `vfo_synth_flags` bit 7 is clear).
- **TX LPF and active VFO preserved:** `synth_tune_scope_freq` does not touch
  `synth_tx_lpf_band_index` (`0xff23ad`), and `scope_sweep_task` only runs on
  RX (`wait_display_flags` bit 7 clear), so TX LPF and control bits remain
  unchanged throughout the sweep.
- **Clean state-4 restore:** When the 191-bin sweep completes (or aborts on
  TX), stock state `4` sets `vfo_synth_flags |= 0x80` and
  `vfo_frequency_synth_task` restores the operating VFO's `synth_rx_band_index`,
  `pll_vco_band_sel`, and latched RF shift-register bytes.

## Footprint and stacking

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` flash cave | `8 B` at `0x54700` | `jsr @0x028526:24; jmp @0x027e1c:24` |
| MAIN `01-10` hook | `0x0286c2` (`5e028526` → `jmp`) | Tail of `synth_tune_scope_freq` (`0x028648`) |
| MAIN RAM | `0 B` | Uses stock `rf_shift_reg_last_bytes` cache |
| FRAM | `0 B` | 100% rollback-safe |
| Requires / Conflicts | None / None | Stacks cleanly with `scope-auto-level` and all local/community patches |
