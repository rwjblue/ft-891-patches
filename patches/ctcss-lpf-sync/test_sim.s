; H8SX CPU simulator harness for patches/ctcss-lpf-sync/entry.s.
;
; Exercises both real linked trampolines (_ctcss_lpf_sync_ctcss and
; _ctcss_lpf_sync_dcs) against stubs modeling stock ctcss_rx_load_filter_coeffs
; (0x02cd12) and dcs_rx_tpu4_start (0x02d354):
;   1. CTCSS tone index 0x13 (127.3 Hz) sets ctcss_isr_flags bit 4 and PD2 = 1
;      while preserving all non-PD2 bits of io_pddr.
;   2. CTCSS tone index 0x14 (131.8 Hz) clears ctcss_isr_flags bit 4 and PD2 = 0
;      while preserving all non-PD2 bits of io_pddr.
;   3. Full sweep of tone indices 0..49 verifies PD2 == (idx < 0x14).
;   4. DCS start sets ctcss_isr_flags bit 4 and PD2 = 1 from PD2 = 0.
;   5. General-purpose registers er4..er6 and SP stay balanced across every call.

	.h8300sx
	.data
	.align 2
	.global ctcss_isr_flags, io_pddr
ctcss_isr_flags:	.byte 0
io_pddr:		.byte 0
sim_tone_index:		.byte 0
ctcss_calls:		.byte 0
dcs_calls:		.byte 0

	.text
	.align 2
	.global _main, ctcss_rx_load_filter_coeffs, dcs_rx_tpu4_start

ctcss_rx_load_filter_coeffs:
	mov.b	@ctcss_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @ctcss_calls:24
	mov.b	@sim_tone_index:24, r0l
	cmp.b	#0x14, r0l
	bhs	.Lstub_hi:8
	bset	#4, @ctcss_isr_flags:24
	rts
.Lstub_hi:
	bclr	#4, @ctcss_isr_flags:24
	rts

dcs_rx_tpu4_start:
	mov.b	@dcs_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @dcs_calls:24
	bset	#7, @ctcss_isr_flags:24
	bset	#4, @ctcss_isr_flags:24
	rts

; Model ctcss_dcs_sync_mode's two RX tail calls (0x02c918 and 0x02c92e).
sim_ctcss_tail:
	jmp	@_ctcss_lpf_sync_ctcss:24

sim_dcs_tail:
	jmp	@_ctcss_lpf_sync_dcs:24

_main:
	mov.l	#0x12345678, er4
	mov.l	#0x9abcdef0, er5
	mov.l	er7, er6

	; Test 1: Cold boot into TSQL 127.3 Hz (0x13), starting with PD2 = 0, other bits = 0xa9.
	mov.b	#0x00, r0l
	mov.b	r0l, @ctcss_isr_flags:24
	mov.b	#0xa9, r0l
	mov.b	r0l, @io_pddr:24
	mov.b	#0x13, r0l
	mov.b	r0l, @sim_tone_index:24
	jsr	@sim_ctcss_tail:24
	cmp.l	er6, er7
	bne	.Lfail_1:16
	mov.b	@io_pddr:24, r0l
	cmp.b	#0xad, r0l		; 0xa9 | 0x04
	bne	.Lfail_1:16

	; Test 2: MULTI scroll 127.3 Hz (0x13) -> 131.8 Hz (0x14) clears PD2 immediately.
	mov.b	#0x14, r0l
	mov.b	r0l, @sim_tone_index:24
	jsr	@sim_ctcss_tail:24
	cmp.l	er6, er7
	bne	.Lfail_2:16
	mov.b	@io_pddr:24, r0l
	cmp.b	#0xa9, r0l		; 0xad & ~0x04
	bne	.Lfail_2:16

	; Test 3: Sweep all 50 tone indices (0..49) preserving other Port D bits 0x5b.
	mov.b	#0x5b, r0l
	mov.b	r0l, @io_pddr:24
	sub.b	r3l, r3l
.Lloop_tones:
	mov.b	r3l, @sim_tone_index:24
	jsr	@sim_ctcss_tail:24
	cmp.l	er6, er7
	bne	.Lfail_3:16
	mov.b	@io_pddr:24, r0l
	cmp.b	#0x14, r3l
	bhs	.Lexpect_clr:8
	cmp.b	#0x5f, r0l		; 0x5b | 0x04
	bne	.Lfail_3:16
	bra	.Lnext_tone:8
.Lexpect_clr:
	cmp.b	#0x5b, r0l
	bne	.Lfail_3:16
.Lnext_tone:
	inc.b	r3l
	cmp.b	#50, r3l
	blo	.Lloop_tones:8

	; Test 4: Cold boot / MULTI scroll into DCS sets PD2 = 1 from PD2 = 0.
	mov.b	#0x00, r0l
	mov.b	r0l, @ctcss_isr_flags:24
	mov.b	#0xa0, r0l
	mov.b	r0l, @io_pddr:24
	jsr	@sim_dcs_tail:24
	cmp.l	er6, er7
	bne	.Lfail_4:16
	mov.b	@io_pddr:24, r0l
	cmp.b	#0xa4, r0l		; 0xa0 | 0x04
	bne	.Lfail_4:16
	mov.b	@dcs_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_4:16

	; Test 5: Callee-saved registers er4..er5 untouched.
	cmp.l	#0x12345678, er4
	bne	.Lfail_5:16
	cmp.l	#0x9abcdef0, er5
	bne	.Lfail_5:16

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
