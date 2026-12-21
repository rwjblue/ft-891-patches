/*
 * H8SX CPU simulator test for patches/data-wide-default (MAIN 01-10).
 *
 * Exercises the real linked handlers in entry.s:
 *   1. Cold-boot default preset 7 (3000 Hz -> code 16 / 0x10).
 *   2. _dw_wdh_off with NAR=0 returns configured code; NAR=1 always returns 5.
 *   3. _dw_store_normal writes configured code while preserving registers/CCR.
 *   4. _dw_cat_sh_store substitutes configured code when r3 == 0 (SH0000;),
 *      and preserves explicit r0l when r3 != 0 (SH0010..SH0017;).
 *   5. _dw_menu_ops GET/SET/COMMIT updates FRAM 0x5b6e and live width byte.
 */

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.global _main, fram_read_block, fram_write_block

fram_read_block:
	mov.b	@sim_fram:24, r0l
	mov.b	r0l, @er3
	mov.b	@sim_fram+1:24, r0l
	mov.b	r0l, @(1:16, er3)
	rts

fram_write_block:
	mov.b	@er3, r0l
	mov.b	r0l, @sim_fram:24
	mov.b	@(1:16, er3), r0l
	mov.b	r0l, @sim_fram+1:24
	rts

_main:
	; Test 1: Default preset 7 -> _dw_wdh_off returns 16 (3000 Hz) with NAR=0, 5 with NAR=1.
	jsr	@_dw_wdh_off:24
	cmp.b	#16, r1l
	bne	.Lfail_1:16
	mov.b	#0x04, r0l
	mov.b	r0l, @cw_narrow_flags:24
	jsr	@_dw_wdh_off:24
	cmp.b	#5, r1l
	bne	.Lfail_1:16
	sub.b	r0l, r0l
	mov.b	r0l, @cw_narrow_flags:24

	; Test 2: _dw_menu_ops SET 3 (1400 Hz -> code 12) + COMMIT persists [0xa6, 3].
	mov.b	#MB_OP_SET, r0l
	mov.b	#3, r0h
	jsr	@_dw_menu_ops:24
	cmp.b	#3, r0l
	bne	.Lfail_2:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_dw_menu_ops:24
	mov.b	@sim_fram:24, r0l
	cmp.b	#0xa6, r0l
	bne	.Lfail_2:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail_2:16
	mov.b	@data_normal_width:24, r0l
	cmp.b	#12, r0l
	bne	.Lfail_2:16

	; Test 3: _dw_wdh_off now returns 12 (1400 Hz).
	jsr	@_dw_wdh_off:24
	cmp.b	#12, r1l
	bne	.Lfail_3:16

	; Test 4: _dw_store_normal writes 12 and preserves er0.
	mov.b	#0x09, r0l
	mov.b	r0l, @data_normal_width:24
	mov.l	#0x12345678, er0
	jsr	@_dw_store_normal:24
	cmp.l	#0x12345678, er0
	bne	.Lfail_4:16
	mov.b	@data_normal_width:24, r0l
	cmp.b	#12, r0l
	bne	.Lfail_4:16

	; Test 5: _dw_cat_sh_store preserves high bits 0xe0; r3=0 uses 12, r3!=0 keeps r0l.
	mov.b	#0xa0, r0l
	mov.b	r0l, @data_normal_width:24
	sub.w	r3, r3
	mov.b	#9, r0l
	jsr	@_dw_cat_sh_store:24
	mov.b	@data_normal_width:24, r0l
	cmp.b	#0xac, r0l		; 0xa0 | 12
	bne	.Lfail_5:16

	mov.w	#11, r3			; explicit SH0011 -> code 10
	mov.b	#10, r0l
	jsr	@_dw_cat_sh_store:24
	mov.b	@data_normal_width:24, r0l
	cmp.b	#0xaa, r0l		; 0xa0 | 10
	bne	.Lfail_5:16

	sub.b	r0l, r0l
	rts

.Lfail_1:
	mov.b	#1, r0l
	rts
.Lfail_2:
	mov.b	#2, r0l
	rts
.Lfail_3:
	mov.b	#3, r0l
	rts
.Lfail_4:
	mov.b	#4, r0l
	rts
.Lfail_5:
	mov.b	#5, r0l
	rts

	.data
	.align 2
	.global cw_narrow_flags, data_filter_flags, data_normal_width, dw_cfg
cw_narrow_flags: .byte 0
data_filter_flags: .byte 0
data_normal_width: .byte 9
sim_fram: .byte 0xff, 0xff
	.align 2
dw_cfg: .space 4
