; H8SX CPU simulator harness for patches/scope-band-switch/entry.s.
;
; Verifies that _scope_band_switch_tail:
;   1. Calls dds_program_2nd_3rd_lo first, then tail-jumps to rf_shift_reg_update.
;   2. Returns cleanly to the caller of synth_tune_scope_freq with balanced SP
;      and callee-saved registers er4..er6 intact.

	.h8300sx
	.data
	.align 2
call_step:	.byte 0
dds_order:	.byte 0
rf_order:	.byte 0
rf_count:	.byte 0

	.text
	.align 2
	.global _main, dds_program_2nd_3rd_lo, rf_shift_reg_update

dds_program_2nd_3rd_lo:
	mov.b	@call_step:24, r0l
	inc.b	r0l
	mov.b	r0l, @call_step:24
	mov.b	r0l, @dds_order:24
	rts

rf_shift_reg_update:
	mov.b	@call_step:24, r0l
	inc.b	r0l
	mov.b	r0l, @call_step:24
	mov.b	r0l, @rf_order:24
	mov.b	@rf_count:24, r0l
	inc.b	r0l
	mov.b	r0l, @rf_count:24
	rts

; Model synth_tune_scope_freq's tail at 0x0286c2 (`jmp @_scope_band_switch_tail:24`).
sim_synth_tune_scope_freq_tail:
	jmp	@_scope_band_switch_tail:24

_main:
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5
	mov.l	er7, er6

	; First invocation: dds_program_2nd_3rd_lo (1) then rf_shift_reg_update (2).
	jsr	@sim_synth_tune_scope_freq_tail:24
	cmp.l	er6, er7
	bne	.Lfail_1:16
	cmp.l	#0x11223344, er4
	bne	.Lfail_2:16
	cmp.l	#0x55667788, er5
	bne	.Lfail_2:16
	mov.b	@dds_order:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@rf_order:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_4:16
	mov.b	@rf_count:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_5:16

	; Second invocation: order advances to 3 -> 4, stack stays balanced.
	jsr	@sim_synth_tune_scope_freq_tail:24
	cmp.l	er6, er7
	bne	.Lfail_6:16
	mov.b	@dds_order:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail_7:16
	mov.b	@rf_order:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_8:16
	mov.b	@rf_count:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_9:16

	sub.l	er0, er0
	rts

.Lfail_1: mov.b #1, r0l
	rts
.Lfail_2: mov.b #2, r0l
	rts
.Lfail_3: mov.b #3, r0l
	rts
.Lfail_4: mov.b #4, r0l
	rts
.Lfail_5: mov.b #5, r0l
	rts
.Lfail_6: mov.b #6, r0l
	rts
.Lfail_7: mov.b #7, r0l
	rts
.Lfail_8: mov.b #8, r0l
	rts
.Lfail_9: mov.b #9, r0l
	rts
