/*
 * H8SX CPU simulator test for patches/band-filters (MAIN 01-10).
 *
 * Exercises _bf_filter_reset and _bf_menu_ops (19-06 BAND FILTERS) across:
 *   1. Cold-boot default mode 2 (ALL): skips stock_filter_reset completely.
 *   2. Mode 0 (OFF): calls stock_filter_reset directly.
 *   3. Mode 1 (SFT+WDH): preserves WDH/SFT flags and width/shift bytes across
 *      all 4 filter blocks (SSB/CW/RTTY/DATA) while letting stock_filter_reset
 *      clear Contour/Notch/DNR/Clarifier.
 *   4. Cold-boot vfo_synth_flags bit 0 guard always skips reset.
 *   5. _bf_menu_ops GET/SET/COMMIT persists to FRAM 0x5b6c.
 */

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.global _main, stock_filter_reset, fram_read_block, fram_write_block

stock_filter_reset:
	; Mark reset called and wipe all 4 filter blocks (40 bytes) to 0x00.
	mov.b	#1, r0l
	mov.b	r0l, @stock_called:24
	mov.l	#ssb_filter_block, er0
	sub.b	r1l, r1l
	mov.b	#40, r2l
.Lclr:
	mov.b	r1l, @er0+
	dec.b	r2l
	bne	.Lclr
	rts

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
	; Seed SSB block (+0..9) and DATA block (+30..39) with known values.
	mov.b	#0x83, r0l		; Contour + WDH + SFT
	mov.b	r0l, @ssb_filter_block+1:24
	mov.b	#0x09, r0l
	mov.b	r0l, @ssb_filter_block+7:24
	mov.b	#0x01, r0l
	mov.b	r0l, @ssb_filter_block+8:24
	mov.b	#0xc8, r0l
	mov.b	r0l, @ssb_filter_block+9:24
	mov.b	#0x82, r0l		; Contour + WDH on DATA
	mov.b	r0l, @ssb_filter_block+31:24
	mov.b	#0x10, r0l
	mov.b	r0l, @ssb_filter_block+37:24

	; Test 1: Erased FRAM -> default mode 2 (ALL) -> stock_filter_reset NOT called.
	jsr	@_bf_filter_reset:24
	mov.b	@stock_called:24, r0l
	bne	.Lfail_1:16
	mov.b	@ssb_filter_block+1:24, r0l
	cmp.b	#0x83, r0l
	bne	.Lfail_1:16

	; Test 2: _bf_menu_ops GET returns 2; SET 1 + COMMIT persists [0xa5, 1].
	mov.b	#MB_OP_GET, r0l
	jsr	@_bf_menu_ops:24
	cmp.b	#2, r0l
	bne	.Lfail_2:16
	mov.b	#MB_OP_SET, r0l
	mov.b	#1, r0h
	jsr	@_bf_menu_ops:24
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_bf_menu_ops:24
	mov.b	@sim_fram:24, r0l
	cmp.b	#0xa5, r0l
	bne	.Lfail_2:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_2:16

	; Test 3: Mode 1 (SFT+WDH) runs stock_filter_reset (clearing Contour bit 7)
	; while preserving WDH/SFT (bits 1..0) and width/shift bytes across SSB + DATA.
	jsr	@_bf_filter_reset:24
	mov.b	@stock_called:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@ssb_filter_block+1:24, r0l
	cmp.b	#0x03, r0l		; Contour cleared, WDH+SFT kept
	bne	.Lfail_3:16
	mov.b	@ssb_filter_block+7:24, r0l
	cmp.b	#0x09, r0l
	bne	.Lfail_3:16
	mov.b	@ssb_filter_block+9:24, r0l
	cmp.b	#0xc8, r0l
	bne	.Lfail_3:16
	mov.b	@ssb_filter_block+31:24, r0l
	cmp.b	#0x02, r0l		; DATA Contour cleared, WDH kept
	bne	.Lfail_3:16
	mov.b	@ssb_filter_block+37:24, r0l
	cmp.b	#0x10, r0l
	bne	.Lfail_3:16

	; Test 4: Mode 0 (OFF) lets stock_filter_reset wipe everything.
	sub.b	r0l, r0l
	mov.b	r0l, @stock_called:24
	mov.b	#MB_OP_SET, r0l
	mov.b	#0, r0h
	jsr	@_bf_menu_ops:24
	jsr	@_bf_filter_reset:24
	mov.b	@stock_called:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_4:16
	mov.b	@ssb_filter_block+7:24, r0l
	bne	.Lfail_4:16

	; Test 5: Cold-boot vfo_synth_flags bit 0 skips reset even in Mode 0.
	sub.b	r0l, r0l
	mov.b	r0l, @stock_called:24
	mov.b	#1, r0l
	mov.b	r0l, @vfo_synth_flags:24
	jsr	@_bf_filter_reset:24
	mov.b	@stock_called:24, r0l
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
	.global vfo_synth_flags, ssb_filter_block, bf_cfg
vfo_synth_flags: .byte 0
stock_called: .byte 0
sim_fram: .byte 0xff, 0xff
	.align 2
bf_cfg: .space 4
ssb_filter_block: .space 40
