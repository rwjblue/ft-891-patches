; FT-891 MAIN 01-10: Spectrum Scope RX BPF & 1st-LO VCO Band Switch Fix
; (patches/scope-band-switch).
;
; Stock synth_tune_scope_freq (0x028648) recomputes synth_rx_band_index
; (0xff23ac) and pll_vco_band_sel (0xff2388), arms the VCO settle delay and PM2
; blanking pulse, and programs the 1st-LO PLL and dual DDS chips — without ever
; calling rf_shift_reg_update (0x027e1c).
;
; Hooked at 0x0286c2 (`jmp @_scope_band_switch_tail:24`, replacing
; `jsr @0x028526:24` immediately before `rts` at 0x0286c6):
;   1. Call stock dds_program_2nd_3rd_lo (0x028526).
;   2. Tail-jump to stock rf_shift_reg_update (0x027e1c), matching the exact
;      programming sequence in vfo_frequency_synth_task (0x0266a0 -> 0x0266a4).
;
; rf_shift_reg_update diffs the assembled 3-byte image against
; rf_shift_reg_last_bytes (0xff23b4..0xff23b6), so bins that stay within the
; same RX BPF and VCO bank perform zero Port A latch-6 transfers. When the
; sweep ends in state 4, stock sets vfo_synth_flags bit 7 and
; vfo_frequency_synth_task restores the operating VFO's shift-register state.

	.h8300sx
	.text
	.align 2

	.global _scope_band_switch_tail

_scope_band_switch_tail:
	jsr	@dds_program_2nd_3rd_lo:24
	jmp	@rf_shift_reg_update:24
