; Shared 0x20 operating-frame display helpers and UI navigation/editor helpers
; for patches/beacon-bus.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/beacon-bus/bb_defs.inc"
	.text
	.align 2

	.global bb_disp_copy_impl
	.global bb_disp_spaces_impl
	.global bb_disp_open_dlg_impl
	.global bb_disp_fmt2_impl
	.global bb_disp_fmt_hms_impl
	.global bb_disp_fmt_swr_impl
	.global bb_disp_set_sk24_impl
	.global bb_disp_enable_sub_impl
	.global bb_disp_edit_caret_impl
	.global bb_disp_edit_time_impl
	.global bb_ui_step_wrap_impl
	.global bb_edit_step_char37_impl

; Copy r2l bytes (1..255) from @er0+ to @er3+. Preserves er1, er4-er6.
bb_disp_copy_impl:
	mov.b	@er0+, r2h
	mov.b	r2h, @er3+
	dec.b	r2l
	bne	bb_disp_copy_impl:8
	rts

; Fill r2l spaces (1..255) at @er3+. Preserves er1, er4-er6.
bb_disp_spaces_impl:
	mov.b	#' ', r0l
.Lsp_lp:
	mov.b	r0l, @er3+
	dec.b	r2l
	bne	.Lsp_lp:8
	rts

; Open lower 2x14 meter-blanked dialog & clear 28 spaces at TOAST_LINE1..2.
; Input: er1 = 0x20 frame base. Preserves er1, er4-er6.
bb_disp_open_dlg_impl:
	sub.b	r0l, r0l
	mov.b	r0l, @(BB_METER_MODE:16, er1)
	mov.b	r0l, @(BB_METER_VALUE:16, er1)
	mov.b	@(BB_SUB_FREQ_FLAGS:16, er1), r0l
	and.b	#0xfc, r0l
	mov.b	r0l, @(BB_SUB_FREQ_FLAGS:16, er1)
	mov.b	@(BB_OP_FLAGS:16, er1), r0l
	or.b	#0x09, r0l		; bit 0 = 2-line toast, bit 3 = lower pos
	mov.b	r0l, @(BB_OP_FLAGS:16, er1)
	mov.l	er1, er3
	add.l	#BB_TOAST_LINE1, er3
	mov.b	#28, r2l
	bra	bb_disp_spaces_impl:8

; Format u8 (0..99) in r0l as 2 ASCII digits at @er3+. Preserves er1, er4-er6.
bb_disp_fmt2_impl:
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er3+
	mov.b	r0h, @er3+
	rts

; Format shared UTC "HH:MM:SS" (8 bytes) at @er3+. Preserves er1, er4-er6.
bb_disp_fmt_hms_impl:
	mov.b	@bb_ram+BB_OFF_UTC_H:24, r0l
	bsr	bb_disp_fmt2_impl:8
	mov.b	#':', r0l
	mov.b	r0l, @er3+
	mov.b	@bb_ram+BB_OFF_UTC_M:24, r0l
	bsr	bb_disp_fmt2_impl:8
	mov.b	#':', r0l
	mov.b	r0l, @er3+
	mov.b	@bb_ram+BB_OFF_UTC_S:24, r0l
	bra	bb_disp_fmt2_impl:8

; Format SWR tenths (10..99) in r0l as "X.Y" (or "-.-" if >99) at @er3+.
; Preserves er1, er4-er6.
bb_disp_fmt_swr_impl:
	cmp.b	#99, r0l
	bhi	.Lfsw_unk:8
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er3+
	mov.b	#'.', r2l
	mov.b	r2l, @er3+
	mov.b	r0h, @er3+
	rts
.Lfsw_unk:
	mov.b	#'-', r0l
	mov.b	r0l, @er3+
	mov.b	#'.', r0l
	mov.b	r0l, @er3+
	mov.b	#'-', r0l
	mov.b	r0l, @er3+
	rts

; Copy 24-byte softkey bar from @er0 into er1 + BB_SOFTKEYS. Preserves er1, er4-er6.
bb_disp_set_sk24_impl:
	mov.l	er1, er3
	add.l	#BB_SOFTKEYS, er3
	mov.b	#24, r2l
	bra	bb_disp_copy_impl:16

; Enable 15-char op_sub_text_line on er1 (clears alpha-tag bit 1).
; If r0l != 0, also sets CW_LINE_FLAG bit 0 (Page-4 active on TX).
; Preserves er1, er4-er6.
bb_disp_enable_sub_impl:
	mov.b	r0l, r0l
	beq	.Ldes_sub:8
	mov.b	@(BB_CW_LINE_FLAG:16, er1), r0h
	or.b	#0x01, r0h
	mov.b	r0h, @(BB_CW_LINE_FLAG:16, er1)
.Ldes_sub:
	mov.b	@(BB_SUB_FREQ_FLAGS:16, er1), r0h
	and.b	#0xfd, r0h
	or.b	#0x01, r0h
	mov.b	r0h, @(BB_SUB_FREQ_FLAGS:16, er1)
	rts

; Render shared 2x14 caret editor dialog from bb_ram + BB_OFF_EDIT_BUF:
;   Input: er1 = frame, er0 = 6-byte label ptr ("CALL: "/"CODE: "/"GRID: "),
;          r2l = buf_off (0 or 6), r2h = buf_len (4 or 6), r3l = cursor_pos (0..5).
;   Preserves er1, er4-er6.
bb_disp_edit_caret_impl:
	stm.l	er4-er6, @-er7
	mov.l	er0, er4		; label6 ptr
	mov.w	r2, r5			; r5l = buf_off, r5h = buf_len
	mov.b	r3l, r6l		; r6l = cursor_pos
	bsr	bb_disp_open_dlg_impl:16
	mov.l	er1, er3
	add.l	#BB_TOAST_LINE1, er3
	mov.l	er4, er0
	mov.b	#6, r2l
	bsr	bb_disp_copy_impl:16
	sub.l	er0, er0
	mov.b	r5l, r0l
	add.l	#bb_ram+BB_OFF_EDIT_BUF, er0
	mov.b	r5h, r2l
	bsr	bb_disp_copy_impl:16
	sub.l	er3, er3
	mov.b	r6l, r3l
	add.l	er1, er3
	mov.b	#'^', r0l
	mov.b	r0l, @(BB_TOAST_LINE2+6:16, er3)
	ldm.l	@er7+, er4-er6
	rts

; Render shared 2x14 UI_EDIT_TIME dialog:
;   Input: er1 = frame, er0 = 14-byte Line 2 string ptr (or 0 for WSPR EVEN/ODD).
;   Line 1: "UTC HH:MM:SS  "
;   Line 2: @er0 (or "EVEN MIN (TX) " / "ODD MIN (WAIT)" when er0 == 0).
;   Preserves er1, er4-er6.
bb_disp_edit_time_impl:
	mov.l	er0, @-er7
	bsr	bb_disp_open_dlg_impl:16
	mov.l	er1, er3
	add.l	#BB_TOAST_LINE1, er3
	mov.l	#.Lbb_utc_pfx, er0
	mov.b	#4, r2l
	bsr	bb_disp_copy_impl:16
	bsr	bb_disp_fmt_hms_impl:16
	mov.l	@er7+, er0
	mov.l	er0, er0
	bne	.Ldet_cp2:8
	mov.l	#.Lbb_time_even, er0
	btst	#0, @bb_ram+BB_OFF_UTC_M:24
	beq	.Ldet_cp2:8
	mov.l	#.Lbb_time_odd, er0
.Ldet_cp2:
	mov.l	er1, er3
	add.l	#BB_TOAST_LINE2, er3
	mov.b	#14, r2l
	bra	bb_disp_copy_impl:16

; Step unsigned index r0l within [0, r0h) in direction r1l (0=CW/inc, !=0=CCW/dec).
; Returns wrapped r0l. Preserves er2-er6.
bb_ui_step_wrap_impl:
	mov.b	r1l, r1l
	bne	.Lusw_ccw:8
	inc.b	r0l
	cmp.b	r0h, r0l
	blo	.Lusw_ret:8
	sub.b	r0l, r0l
	rts
.Lusw_ccw:
	mov.b	r0l, r0l
	bne	.Lusw_dec:8
	mov.b	r0h, r0l
.Lusw_dec:
	dec.b	r0l
.Lusw_ret:
	rts

; Step bb_ram[BB_OFF_EDIT_BUF + r0l] through 37-char alphabet (" A..Z0..9")
; in direction r0h (0=CW, !=0=CCW). Returns new ASCII char in r0l.
; Preserves er4-er6. Clobbers er0-er3.
bb_edit_step_char37_impl:
	sub.l	er2, er2
	mov.b	r0l, r2l
	add.l	#bb_ram+BB_OFF_EDIT_BUF, er2
	mov.b	@er2, r1l
	mov.b	r0h, r1h		; save dir
	mov.l	#.Lbb_chars37, er3
	sub.b	r0l, r0l
.Lsc37_find:
	mov.b	@er3+, r0h
	cmp.b	r1l, r0h
	beq	.Lsc37_found:8
	inc.b	r0l
	cmp.b	#37, r0l
	blo	.Lsc37_find:8
	sub.b	r0l, r0l
.Lsc37_found:
	mov.b	#37, r0h
	mov.b	r1h, r1l
	bsr	bb_ui_step_wrap_impl:8
	sub.l	er3, er3
	mov.b	r0l, r3l
	mov.b	@(.Lbb_chars37:24, er3), r0l
	mov.b	r0l, @er2
	rts

	.section .rodata
	.align 2
.Lbb_utc_pfx:	.ascii	"UTC "
.Lbb_time_even:	.ascii	"EVEN MIN (TX) "
.Lbb_time_odd:	.ascii	"ODD MIN (WAIT)"
.Lbb_chars37:	.ascii	" ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
