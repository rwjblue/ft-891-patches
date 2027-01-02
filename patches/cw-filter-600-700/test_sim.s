; H8SX CPU simulator harness for patches/cw-filter-600-700/entry.s

	.h8300sx

	.section .bss
	.align 2
	.global multi_knob_dir_flags
	.global operating_mode
	.global cw_normal_width_code
multi_knob_dir_flags:	.space 1
operating_mode:		.space 1
cw_normal_width_code:	.space 1
other_width_code:	.space 1
test_cw_code:		.space 1
test_stock_calls:	.space 1
test_disp_calls:	.space 1
test_tail_last:		.space 1

	.section .text
	.align 2
	.global _main
	.global knob_step_u8_clamped
	.global cw_width_selector
	.global cw_width_words
	.global width_display_lookup_tail
	.global rx_width_selector_dispatch
	.global get_effective_rx_mode_id

_main:
	mov.l	er7, er6
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5

	; 1. Non-CW-normal pointer delegates straight to knob_step_u8_clamped
	sub.b	r0l, r0l
	mov.b	r0l, @test_stock_calls:32
	mov.l	#other_width_code, er1
	jsr	@_cw600_knob_step
	mov.b	@test_stock_calls:32, r0l
	cmp.b	#1, r0l
	bne	.Lfail1:16

	; 2. CW Normal stepping CW: 500(9) -> 600(17) -> 700(18) -> 800(10)
	;    preserving upper 3 bits (0xa0)
	mov.b	#0x00, r0l		; bit 2 = 0 (CW widen)
	mov.b	r0l, @multi_knob_dir_flags:32
	mov.b	#0xa9, r0l		; 0xa0 | 9 (500 Hz)
	mov.b	r0l, @cw_normal_width_code:32

	mov.l	#cw_normal_width_code, er1
	jsr	@_cw600_knob_step
	bcc	.Lfail2:16
	mov.b	@cw_normal_width_code:32, r0l
	cmp.b	#0xb1, r0l		; 0xa0 | 17 (600 Hz)
	bne	.Lfail2:16

	mov.l	#cw_normal_width_code, er1
	jsr	@_cw600_knob_step
	bcc	.Lfail2:16
	mov.b	@cw_normal_width_code:32, r0l
	cmp.b	#0xb2, r0l		; 0xa0 | 18 (700 Hz)
	bne	.Lfail2:16

	mov.l	#cw_normal_width_code, er1
	jsr	@_cw600_knob_step
	bcc	.Lfail2:16
	mov.b	@cw_normal_width_code:32, r0l
	cmp.b	#0xaa, r0l		; 0xa0 | 10 (800 Hz)
	bne	.Lfail2:16

	; 3. Clamp at 3000 Hz (code 16)
	mov.b	#0xb0, r0l		; 0xa0 | 16
	mov.b	r0l, @cw_normal_width_code:32
	mov.l	#cw_normal_width_code, er1
	jsr	@_cw600_knob_step
	bcs	.Lfail3:16
	mov.b	@cw_normal_width_code:32, r0l
	cmp.b	#0xb0, r0l
	bne	.Lfail3:16

	; 4. CCW stepping: 800(10) -> 700(18) -> 600(17) -> 500(9) -> clamp
	mov.b	#0x04, r0l		; bit 2 = 1 (CCW narrow)
	mov.b	r0l, @multi_knob_dir_flags:32
	mov.b	#0xaa, r0l		; 0xa0 | 10 (800 Hz)
	mov.b	r0l, @cw_normal_width_code:32

	mov.l	#cw_normal_width_code, er1
	jsr	@_cw600_knob_step
	bcc	.Lfail4:16
	mov.b	@cw_normal_width_code:32, r0l
	cmp.b	#0xb2, r0l		; 0xa0 | 18 (700 Hz)
	bne	.Lfail4:16

	mov.l	#cw_normal_width_code, er1
	jsr	@_cw600_knob_step
	bcc	.Lfail4:16
	mov.b	@cw_normal_width_code:32, r0l
	cmp.b	#0xb1, r0l		; 0xa0 | 17 (600 Hz)
	bne	.Lfail4:16

	mov.l	#cw_normal_width_code, er1
	jsr	@_cw600_knob_step
	bcc	.Lfail4:16
	mov.b	@cw_normal_width_code:32, r0l
	cmp.b	#0xa9, r0l		; 0xa0 | 9 (500 Hz)
	bne	.Lfail4:16

	mov.l	#cw_normal_width_code, er1
	jsr	@_cw600_knob_step
	bcs	.Lfail4:16		; clamped at 500 Hz

	; 5. width_display_lookup: CW-U (2) code 17 -> 600, CW-L (3) code 18 -> 700
	mov.b	#2, r0l
	mov.b	r0l, @operating_mode:32
	mov.b	#17, r0l
	mov.b	r0l, @test_cw_code:32
	jsr	@_cw600_width_display_lookup
	cmp.l	#600, er1
	bne	.Lfail5:16

	mov.b	#3, r0l
	mov.b	r0l, @operating_mode:32
	mov.b	#18, r0l
	mov.b	r0l, @test_cw_code:32
	jsr	@_cw600_width_display_lookup
	cmp.l	#700, er1
	bne	.Lfail5:16

	; Stock CW code 9 -> passes r1l = 9 + 0x19 = 0x22 to width_display_lookup_tail
	mov.b	#9, r0l
	mov.b	r0l, @test_cw_code:32
	jsr	@_cw600_width_display_lookup
	mov.b	@test_tail_last:32, r0l
	cmp.b	#0x22, r0l
	bne	.Lfail5:16

	; Non-CW mode (USB = 1) delegates to rx_width_selector_dispatch
	sub.b	r0l, r0l
	mov.b	r0l, @test_disp_calls:32
	mov.b	#1, r0l
	mov.b	r0l, @operating_mode:32
	jsr	@_cw600_width_display_lookup
	mov.b	@test_disp_calls:32, r0l
	cmp.b	#1, r0l
	bne	.Lfail5:16

	; 6. _cw600_lo_width_word: 34 -> 600, 36 -> 700, 18 -> 500, 20 -> 800
	mov.l	#34, er0
	jsr	@_cw600_lo_width_word
	cmp.l	#600, er0
	bne	.Lfail6:16

	mov.l	#36, er0
	jsr	@_cw600_lo_width_word
	cmp.l	#700, er0
	bne	.Lfail6:16

	mov.l	#18, er0
	jsr	@_cw600_lo_width_word
	cmp.l	#500, er0
	bne	.Lfail6:16

	mov.l	#20, er0
	jsr	@_cw600_lo_width_word
	cmp.l	#800, er0
	bne	.Lfail6:16

	; Callee-saved registers and stack balanced
	cmp.l	#0x11223344, er4
	bne	.Lfail7:16
	cmp.l	#0x55667788, er5
	bne	.Lfail7:16
	cmp.l	er6, er7
	bne	.Lfail7:16

	sub.l	er0, er0
	rts

.Lfail1:
	mov.l	#1, er0
	rts
.Lfail2:
	mov.l	#2, er0
	rts
.Lfail3:
	mov.l	#3, er0
	rts
.Lfail4:
	mov.l	#4, er0
	rts
.Lfail5:
	mov.l	#5, er0
	rts
.Lfail6:
	mov.l	#6, er0
	rts
.Lfail7:
	mov.l	#7, er0
	rts

knob_step_u8_clamped:
	mov.b	@test_stock_calls:32, r0l
	inc.b	r0l
	mov.b	r0l, @test_stock_calls:32
	andc	#0xfe, ccr
	rts

get_effective_rx_mode_id:
	rts

cw_width_selector:
	mov.b	@test_cw_code:32, r1l
	rts

rx_width_selector_dispatch:
	mov.b	@test_disp_calls:32, r0l
	inc.b	r0l
	mov.b	r0l, @test_disp_calls:32
	mov.b	#0x0d, r1l
	rts

width_display_lookup_tail:
	mov.b	r1l, @test_tail_last:32
	mov.l	#500, er1
	rts

	.balign	2
cw_width_words:
	.word	50, 100, 150, 200, 250, 300, 350, 400, 450
	.word	500, 800, 1200, 1500, 1800, 2100, 2400, 3000
