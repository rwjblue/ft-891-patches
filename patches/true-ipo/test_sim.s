; H8SX CPU simulator test harness for patches/true-ipo.
;
; Exercises the exact H8SX bit-manipulation sequence used by MAIN 01-10
; rf_frontend_gpio_update (0x0280dc) with the true-ipo 2-byte edit applied
; (`bclr #6` / `bclr #7` in the ATT=OFF, IPO=ON branch) across all 4x4 = 16
; (ATT, IPO) transitions and verifies:
;   1. Exact (PD6, PD7) truth table:
;        (ATT=0, AMP=1) Normal RX -> 0x80 (cache 1)
;        (ATT=0, AMP=0) True IPO  -> 0x00 (cache 0)
;        (ATT=1, AMP=1) ATT only  -> 0xc0 (cache 3)
;        (ATT=1, AMP=0) ATT + IPO -> 0x40 (cache 2)
;   2. Port D lower bits (5..0), synth_change_flags upper bits (7..2), and
;      io_pmdr non-PM2 bits are preserved on every call.
;   3. All 12 off-diagonal transitions update synth_change_flags bits 1..0,
;      set io_pmdr bit 2 (PM2), and reload band_change_pulse_timer to 14.
;   4. All 4 self-transitions leave io_pmdr and band_change_pulse_timer untouched.
;   5. Callee-saved registers er4..er6 and stack pointer er7 remain balanced.

	.h8300sx

	.section .bss
	.align 2
vfo_att_byte:		.space 1	; models 0xff2074 (bit 0 = ATT)
vfo_amp_byte:		.space 1	; models 0xff2076 (bit 1 = AMP / !IPO)
sim_io_pddr:		.space 1	; models 0xffff5c
sim_synth_flags:	.space 1	; models 0xff2014 (bits 1..0 = cached PD6, PD7)
sim_io_pmdr:		.space 1	; models 0xffee51 (bit 2 = PM2)
sim_pulse_timer:	.space 1	; models 0xff23d3 (band_change_pulse_timer)

	.section .rodata
	.align 2
; Four (att_byte, amp_byte, expected_pd67, expected_cache) test states:
;   0: ATT=0, AMP=1 (Normal RX) -> PD=0x80, cache=1
;   1: ATT=0, AMP=0 (True IPO)  -> PD=0x00, cache=0
;   2: ATT=1, AMP=1 (ATT only)  -> PD=0xc0, cache=3
;   3: ATT=1, AMP=0 (ATT + IPO) -> PD=0x40, cache=2
state_table:
	.byte 0x00, 0x02, 0x80, 0x01
	.byte 0x00, 0x00, 0x00, 0x00
	.byte 0x01, 0x02, 0xc0, 0x03
	.byte 0x01, 0x00, 0x40, 0x02

	.text
	.align 2
	.global _main

; Patched rf_frontend_gpio_update PD6/PD7 + cache/PM2/timer routine
; (exact H8SX instructions executed by MAIN 01-10 with true-ipo applied).
patched_pd67_update:
	btst	#0, @vfo_att_byte:32
	bne	.Latt_on
	btst	#1, @vfo_amp_byte:32
	beq	.Ltrue_ipo
	bra	.Lnormal_rx
.Latt_on:
	btst	#1, @vfo_amp_byte:32
	beq	.Latt_ipo
	bra	.Latt_only

.Ltrue_ipo:
	; Patched branch (0x02811a..0x028129): bclr #6 and bclr #7 (0x70 -> 0x72)
	bclr	#6, @sim_io_pddr:32
	bclr	#7, @sim_io_pddr:32
	bra	.Lcheck_cache

.Lnormal_rx:
	bclr	#6, @sim_io_pddr:32
	bset	#7, @sim_io_pddr:32
	bra	.Lcheck_cache

.Latt_ipo:
	bset	#6, @sim_io_pddr:32
	bclr	#7, @sim_io_pddr:32
	bra	.Lcheck_cache

.Latt_only:
	bset	#6, @sim_io_pddr:32
	bset	#7, @sim_io_pddr:32

.Lcheck_cache:
	bld	#6, @sim_io_pddr:32
	bxor	#1, @sim_synth_flags:32
	bcs	.Lchanged
	bld	#7, @sim_io_pddr:32
	bxor	#0, @sim_synth_flags:32
	bcc	.Ldone

.Lchanged:
	bld	#6, @sim_io_pddr:32
	bst	#1, @sim_synth_flags:32
	bld	#7, @sim_io_pddr:32
	bst	#0, @sim_synth_flags:32
	bset	#2, @sim_io_pmdr:32
	mov.b	#14, r0l
	mov.b	r0l, @sim_pulse_timer:32

.Ldone:
	rts

_main:
	mov.l	er7, er6
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5

	; Loop src = 0..3 (r2l), dst = 0..3 (r2h)
	sub.b	r2l, r2l
.Lsrc_loop:
	sub.b	r2h, r2h
.Ldst_loop:
	; Seed registers with non-zero sentinel bits outside the updated fields
	mov.b	#0x2a, r0l
	mov.b	r0l, @sim_io_pddr:32
	mov.b	#0xa8, r0l
	mov.b	r0l, @sim_synth_flags:32
	mov.b	#0x51, r0l
	mov.b	r0l, @sim_io_pmdr:32
	sub.b	r0l, r0l
	mov.b	r0l, @sim_pulse_timer:32

	; Load src state entry: er1 = &state_table[src * 4]
	sub.l	er1, er1
	mov.b	r2l, r1l
	shll.l	#2, er1
	add.l	#state_table, er1
	mov.b	@er1, r0l
	mov.b	r0l, @vfo_att_byte:32
	mov.b	@(1, er1), r0l
	mov.b	r0l, @vfo_amp_byte:32

	; Apply src state and verify initial outputs
	jsr	@patched_pd67_update:24
	mov.b	@(2, er1), r0h
	or.b	#0x2a, r0h
	mov.b	@sim_io_pddr:32, r0l
	cmp.b	r0h, r0l
	bne	.Lfail1:16

	mov.b	@(3, er1), r0h
	or.b	#0xa8, r0h
	mov.b	@sim_synth_flags:32, r0l
	cmp.b	r0h, r0l
	bne	.Lfail2:16

	; Reset PM2 and timer before applying dst transition
	mov.b	#0x51, r0l
	mov.b	r0l, @sim_io_pmdr:32
	sub.b	r0l, r0l
	mov.b	r0l, @sim_pulse_timer:32

	; Load dst state entry: er3 = &state_table[dst * 4]
	sub.l	er3, er3
	mov.b	r2h, r3l
	shll.l	#2, er3
	add.l	#state_table, er3
	mov.b	@er3, r0l
	mov.b	r0l, @vfo_att_byte:32
	mov.b	@(1, er3), r0l
	mov.b	r0l, @vfo_amp_byte:32

	jsr	@patched_pd67_update:24

	; Verify PD6/PD7 and preserved lower bits 5..0 (0x2a)
	mov.b	@(2, er3), r0h
	or.b	#0x2a, r0h
	mov.b	@sim_io_pddr:32, r0l
	cmp.b	r0h, r0l
	bne	.Lfail3:16

	; Verify cache bits 1..0 and preserved upper bits 7..2 (0xa8)
	mov.b	@(3, er3), r0h
	or.b	#0xa8, r0h
	mov.b	@sim_synth_flags:32, r0l
	cmp.b	r0h, r0l
	bne	.Lfail4:16

	; Verify PM2 and band_change_pulse_timer: fired iff src != dst
	cmp.b	r2l, r2h
	beq	.Lexpect_no_pulse

	mov.b	@sim_io_pmdr:32, r0l
	cmp.b	#0x55, r0l
	bne	.Lfail5:16
	mov.b	@sim_pulse_timer:32, r0l
	cmp.b	#14, r0l
	bne	.Lfail6:16
	bra	.Lnext_dst

.Lexpect_no_pulse:
	mov.b	@sim_io_pmdr:32, r0l
	cmp.b	#0x51, r0l
	bne	.Lfail7:16
	mov.b	@sim_pulse_timer:32, r0l
	bne	.Lfail8:16

.Lnext_dst:
	inc.b	r2h
	cmp.b	#4, r2h
	blo	.Ldst_loop:16

	inc.b	r2l
	cmp.b	#4, r2l
	blo	.Lsrc_loop:16

	; Verify callee-saved registers and stack balance
	cmp.l	#0x11223344, er4
	bne	.Lfail9
	cmp.l	#0x55667788, er5
	bne	.Lfail9
	cmp.l	er6, er7
	bne	.Lfail9

	sub.l	er0, er0
	rts

.Lfail1:
	mov.b	#1, r0l
	rts
.Lfail2:
	mov.b	#2, r0l
	rts
.Lfail3:
	mov.b	#3, r0l
	rts
.Lfail4:
	mov.b	#4, r0l
	rts
.Lfail5:
	mov.b	#5, r0l
	rts
.Lfail6:
	mov.b	#6, r0l
	rts
.Lfail7:
	mov.b	#7, r0l
	rts
.Lfail8:
	mov.b	#8, r0l
	rts
.Lfail9:
	mov.b	#9, r0l
	rts
