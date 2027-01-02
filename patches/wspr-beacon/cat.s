; Extended CAT commands DT (shared UTC clock sync) and BM (WSPR beacon control).
; Uses beacon-bus shared UTC clock, 2-digit parse/format, and sym_idx API.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/wspr-beacon/wspr_defs.inc"
	.text
	.align 2

	.global _wspr_cat_dt
	.global _wspr_cat_bm

; Format u16 (0..999) in r0 as 3 ASCII digits at @er3+.
.Lfmt_3dec:
	sub.w	e0, e0
	mov.w	#100, r1
	divxu.w	r1, er0
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.w	e0, r0
	jmp	@bb_disp_fmt2:24

; ---------------------------------------------------------------------------
; _wspr_cat_dt (cat_handler_table[26]): DT1; / DT1HHMMSS; (shared UTC clock!)
; ---------------------------------------------------------------------------
_wspr_cat_dt:
	mov.w	r3, @-er7
	jsr	@wspr_ensure_init:24
	mov.w	@er7+, r3

	cmp.b	#1, r3l
	beq	.Ldt_read:8
	cmp.b	#7, r3l
	beq	.Ldt_set:8
.Ldt_err:
	jmp	@cat_send_error:24

.Ldt_read:
	mov.b	@cat_cmd_buffer+2:24, r0l
	cmp.b	#'1', r0l
	bne	.Ldt_err:8
	mov.l	#cat_cmd_buffer+3, er3
	jsr	@bb_utc_get:24		; r0h=h, r1l=m, r1h=s
	mov.w	r1, @-er7
	mov.b	r0h, r0l
	jsr	@bb_disp_fmt2:24
	mov.w	@er7, r1
	mov.b	r1l, r0l
	jsr	@bb_disp_fmt2:24
	mov.w	@er7+, r1
	mov.b	r1h, r0l
	jsr	@bb_disp_fmt2:24
	mov.b	#';', r0l
	mov.b	r0l, @er3
	mov.b	#10, r0l
	jmp	@cat_send_reply:24

.Ldt_set:
	mov.b	@cat_cmd_buffer+2:24, r0l
	cmp.b	#'1', r0l
	bne	.Ldt_err:16
	mov.l	#cat_cmd_buffer+3, er2
	jsr	@bb_parse_2dec:24
	bcs	.Ldt_err:16
	cmp.b	#23, r0l
	bhi	.Ldt_err:16
	mov.b	r0l, r3h
	jsr	@bb_parse_2dec:24
	bcs	.Ldt_err:16
	cmp.b	#59, r0l
	bhi	.Ldt_err:16
	mov.b	r0l, r1h
	jsr	@bb_parse_2dec:24
	bcs	.Ldt_err:16
	cmp.b	#59, r0l
	bhi	.Ldt_err:16
	mov.b	r3h, r0h		; h
	mov.b	r1h, r1l		; m
	mov.b	r0l, r1h		; s
	jsr	@bb_utc_set:24
	mov.b	#0xff, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_MIN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
	rts

.Lparse_hex1:
	cmp.b	#'0', r0l
	blo	.Lph_bad:8
	cmp.b	#'9', r0l
	bhi	.Lph_upper:8
	add.b	#-'0', r0l
	andc	#0xfe, ccr
	rts
.Lph_upper:
	cmp.b	#'A', r0l
	blo	.Lph_bad:8
	cmp.b	#'F', r0l
	bhi	.Lph_lower:8
	add.b	#-('A' - 10), r0l
	andc	#0xfe, ccr
	rts
.Lph_lower:
	cmp.b	#'a', r0l
	blo	.Lph_bad:8
	cmp.b	#'f', r0l
	bhi	.Lph_bad:8
	add.b	#-('a' - 10), r0l
	andc	#0xfe, ccr
	rts
.Lph_bad:
	orc	#0x01, ccr
	rts

.Lfmt_hex1:
	and.b	#0x0f, r0l
	cmp.b	#9, r0l
	bhi	.Lfh_af:8
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	rts
.Lfh_af:
	add.b	#('A' - 10), r0l
	mov.b	r0l, @er3+
	rts

; ---------------------------------------------------------------------------
; _wspr_cat_bm (cat_handler_table[11])
; ---------------------------------------------------------------------------
_wspr_cat_bm:
	mov.w	r3, @-er7
	jsr	@wspr_ensure_init:24
	mov.w	@er7+, r3

	cmp.b	#0, r3l
	beq	.Lbm_status:16
	cmp.b	#1, r3l
	beq	.Lbm_one:8
	mov.b	@cat_cmd_buffer+2:24, r0l
	cmp.b	#'B', r0l
	bne	.Lbm_chk_c:8
	cmp.b	#4, r3l
	bne	.Lbm_err:8
	bra	.Lbm_set_mask:16
.Lbm_chk_c:
	cmp.b	#'C', r0l
	bne	.Lbm_err:8
	cmp.b	#9, r3l
	blo	.Lbm_err:8
	bra	.Lbm_set_call:16

.Lbm_one:
	mov.b	@cat_cmd_buffer+2:24, r0l
	cmp.b	#'0', r0l
	beq	.Lbm_stop:8
	cmp.b	#'1', r0l
	beq	.Lbm_start:8
	cmp.b	#'S', r0l
	beq	.Lbm_sync:8
	cmp.b	#'B', r0l
	beq	.Lbm_get_mask:16
	cmp.b	#'C', r0l
	beq	.Lbm_get_call:16
.Lbm_err:
	jmp	@cat_send_error:24

.Lbm_stop:
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	rts

.Lbm_start:
	mov.b	#1, r0l
	jsr	@wspr_try_arm:24
	cmp.b	#0, r0l
	beq	.Lbm_err:8
	rts

.Lbm_sync:
	jsr	@wspr_do_even_sync:24
	rts

.Lbm_status:
	; "BM<state><synced><rem3><sym3>;" (11 bytes)
	mov.l	er4, @-er7
	mov.l	#cat_cmd_buffer+2, er3
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r4h
	mov.b	r4h, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	jsr	@bb_utc_get:24		; r0l = synced
	mov.b	r0l, r4l
	add.b	#'0', r0l
	mov.b	r0l, @er3+

	sub.w	r0, r0
	cmp.b	#WSPR_ST_ARMED, r4h
	bne	.Lbms_rem_fmt:8
	mov.b	r4l, r4l
	beq	.Lbms_rem_fmt:8
	jsr	@wspr_calc_sec_to_tx:24
.Lbms_rem_fmt:
	bsr	.Lfmt_3dec:16

	sub.w	r0, r0
	cmp.b	#WSPR_ST_TX_WAIT, r4h
	beq	.Lbms_sym:8
	cmp.b	#WSPR_ST_TX_MOD, r4h
	bne	.Lbms_sym_fmt:8
.Lbms_sym:
	sub.b	r0l, r0l
	jsr	@bb_sym_io:24
	extu.w	r0
.Lbms_sym_fmt:
	bsr	.Lfmt_3dec:16
	mov.b	#';', r0l
	mov.b	r0l, @er3
	mov.l	@er7+, er4
	mov.b	#11, r0l
	jmp	@cat_send_reply:24

.Lbm_get_call:
	mov.l	#cat_cmd_buffer+3, er3
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Lbmc_unset:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er0
	mov.b	#10, r2l
	jsr	@bb_disp_copy:24
	bra	.Lbmc_send:8
.Lbmc_unset:
	mov.b	#'-', r0l
	mov.b	#10, r0h
.Lbmc_dash:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lbmc_dash:8
.Lbmc_send:
	mov.b	#';', r0l
	mov.b	r0l, @er3
	mov.b	#14, r0l
	jmp	@cat_send_reply:24

.Lbm_set_call:
	sub.l	#12, er7
	mov.l	#cat_cmd_buffer+3, er0
	mov.b	r3l, r1l
	dec.b	r1l
	mov.l	er7, er2
	mov.l	er7, er3
	add.l	#6, er3
	jsr	@_wspr_parse_call_grid:24
	cmp.b	#0, r0l
	beq	.Lbmc_bad:8

	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_LEN:24
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	mov.l	er7, er0
	mov.l	#wspr_ram+WSPR_OFF_CALL, er3
	mov.b	#10, r2l
	jsr	@bb_disp_copy:24
	add.l	#12, er7
	jsr	@wspr_save_fram:24
	rts
.Lbmc_bad:
	add.l	#12, er7
	jmp	@cat_send_error:24

.Lbm_get_mask:
	mov.l	#cat_cmd_buffer+3, er3
	mov.w	@wspr_ram+WSPR_OFF_CFG_MASK:24, r1
	mov.b	r1h, r0l
	bsr	.Lfmt_hex1:16
	mov.b	r1l, r0l
	shlr.b	#2, r0l
	shlr.b	#2, r0l
	bsr	.Lfmt_hex1:16
	mov.b	r1l, r0l
	bsr	.Lfmt_hex1:16
	mov.b	#';', r0l
	mov.b	r0l, @er3
	mov.b	#7, r0l
	jmp	@cat_send_reply:24

.Lbm_set_mask:
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	@er2+, r0l
	bsr	.Lparse_hex1:16
	bcs	.Lbmb_err:16
	cmp.b	#7, r0l
	bhi	.Lbmb_err:16
	mov.b	r0l, r1h
	mov.b	@er2+, r0l
	bsr	.Lparse_hex1:16
	bcs	.Lbmb_err:16
	shll.b	#2, r0l
	shll.b	#2, r0l
	mov.b	r0l, r1l
	mov.b	@er2+, r0l
	bsr	.Lparse_hex1:16
	bcs	.Lbmb_err:16
	or.b	r0l, r1l
	mov.w	r1, r1
	beq	.Lbmb_err:16
	mov.w	r1, @wspr_ram+WSPR_OFF_CFG_MASK:24
	mov.b	#7, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_BANDS:24
	jsr	@wspr_save_fram:24
	rts
.Lbmb_err:
	jmp	@cat_send_error:24
