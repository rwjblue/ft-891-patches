; Extended CAT commands DT (UTC clock sync) and BM (WSPR beacon control/config).
; Original clean-room H8SX assembly (MIT).
;
; DT (cat_handler_table[26], 0x01941C):
;   DT1;          -> replies DT1HHMMSS; (live UTC clock)
;   DT1HHMMSS;    -> sets UTC clock (ms=0, marks synced), silent ack
;
; BM (cat_handler_table[11], 0x0193E0):
;   BM;           -> replies BM<state><synced><rem3><sym3>; (11 B)
;   BM0;          -> stop beacon immediately, silent ack
;   BM1;          -> arm/start beacon on current band, silent ack (or ?;)
;   BMS;          -> sync clock to even minute :00, silent ack
;   BMC;          -> replies BMC<call6><grid4>; (or BMC----------;)
;   BMC<C> <G>;   -> parse & save callsign + 4-char grid to FRAM, silent ack
;   BMB;          -> replies BMB<3 uppercase hex>; (custom 11-bit band mask)
;   BMB<HHH>;     -> save custom 11-bit band mask (001..7FF) + set BANDS=CUSTOM
	.h8300sx
	.include "patches/wspr-beacon/wspr_defs.inc"
	.text
	.align 2

	.global _wspr_cat_dt
	.global _wspr_cat_bm

; ---------------------------------------------------------------------------
; Parse 2 ASCII digits at @er2 into r0l (0..99). Carry clear = OK, Carry set = err.
; Advances er2 by 2. Clobbers r0, r1l.
; ---------------------------------------------------------------------------
.Lparse_2dec:
	mov.b	@er2+, r0l
	add.b	#-'0', r0l
	cmp.b	#9, r0l
	bhi	.Lp2_bad:8
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	mov.b	@er2+, r1l
	add.b	#-'0', r1l
	cmp.b	#9, r1l
	bhi	.Lp2_bad:8
	add.b	r1l, r0l
	andc	#0xfe, ccr		; clear C (valid)
	rts
.Lp2_bad:
	orc	#0x01, ccr		; set C (invalid)
	rts

; Format u8 (0..99) in r0l as 2 ASCII digits at @er2+. Clobbers r0, r1l.
.Lfmt_2dec:
	sub.b	r0h, r0h
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens, r0h = ones
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er2+
	mov.b	r0h, @er2+
	rts

; Format u16 (0..999) in r0 as 3 ASCII digits at @er2+. Clobbers er0, r1.
.Lfmt_3dec:
	sub.w	e0, e0
	mov.w	#100, r1
	divxu.w	r1, er0			; r0 = hundreds, e0 = rem (0..99)
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.w	e0, r0
	bra	.Lfmt_2dec:8

; ---------------------------------------------------------------------------
; _wspr_cat_dt (cat_handler_table[26])
;   r3l = parameter length. Must preserve er4-er6 and SP.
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
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	@wspr_ram+WSPR_OFF_UTC_H:24, r0l
	bsr	.Lfmt_2dec:16
	mov.b	@wspr_ram+WSPR_OFF_UTC_M:24, r0l
	bsr	.Lfmt_2dec:16
	mov.b	@wspr_ram+WSPR_OFF_UTC_S:24, r0l
	bsr	.Lfmt_2dec:16
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#10, r0l		; "DT1HHMMSS;"
	jmp	@cat_send_reply:24

.Ldt_set:
	mov.b	@cat_cmd_buffer+2:24, r0l
	cmp.b	#'1', r0l
	bne	.Ldt_err:16
	mov.l	#cat_cmd_buffer+3, er2
	bsr	.Lparse_2dec:16
	bcs	.Ldt_err:16
	cmp.b	#23, r0l
	bhi	.Ldt_err:16
	mov.b	r0l, r3h		; save HH
	bsr	.Lparse_2dec:16
	bcs	.Ldt_err:16
	cmp.b	#59, r0l
	bhi	.Ldt_err:16
	mov.b	r0l, r1h		; save MM
	bsr	.Lparse_2dec:16
	bcs	.Ldt_err:16
	cmp.b	#59, r0l
	bhi	.Ldt_err:16

	; Commit UTC HH:MM:SS, ms=0, snapshot TPU0 counter, mark synced
	mov.b	r3h, @wspr_ram+WSPR_OFF_UTC_H:24
	mov.b	r1h, @wspr_ram+WSPR_OFF_UTC_M:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_S:24
	sub.w	r0, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_UTC_MS:24
	mov.b	@main_dial_counter:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_PREV_TICK:24
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SYNCED:24
	mov.b	#0xff, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_MIN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
	rts

; Parse 1 ASCII hex digit in r0l -> r0l (0..15). Carry clear = OK, set = err.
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

; Format low nibble of r0l (0..15) as uppercase ASCII hex at @er2+. Clobbers r0l.
.Lfmt_hex1:
	and.b	#0x0f, r0l
	cmp.b	#9, r0l
	bhi	.Lfh_af:8
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	rts
.Lfh_af:
	add.b	#('A' - 10), r0l
	mov.b	r0l, @er2+
	rts

; ---------------------------------------------------------------------------
; _wspr_cat_bm (cat_handler_table[11])
;   r3l = parameter length. Must preserve er4-er6 and SP.
; ---------------------------------------------------------------------------
_wspr_cat_bm:
	mov.w	r3, @-er7
	jsr	@wspr_ensure_init:24
	mov.w	@er7+, r3

	cmp.b	#0, r3l
	beq	.Lbm_status:16
	cmp.b	#1, r3l
	beq	.Lbm_one:8
	; BMB<HHH>; -> r3l == 4 and buf[2] == 'B'
	mov.b	@cat_cmd_buffer+2:24, r0l
	cmp.b	#'B', r0l
	bne	.Lbm_chk_c:8
	cmp.b	#4, r3l
	bne	.Lbm_err:8
	bra	.Lbm_set_mask:16
.Lbm_chk_c:
	; BMC<call> <grid>; -> r3l >= 9 and buf[2] == 'C'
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
	mov.b	#1, r0l			; from_cat = 1
	jsr	@wspr_try_arm:24
	cmp.b	#0, r0l
	beq	.Lbm_err:8
	rts

.Lbm_sync:
	jsr	@wspr_do_even_sync:24
	rts

.Lbm_status:
	; "BM<state><synced><rem3><sym3>;" (11 bytes)
	mov.l	#cat_cmd_buffer+2, er2
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	mov.b	r0l, r3h		; save state
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.b	@wspr_ram+WSPR_OFF_SYNCED:24, r0l
	mov.b	r0l, r3l		; save synced
	add.b	#'0', r0l
	mov.b	r0l, @er2+

	; rem3: only meaningful when ARMED and synced
	sub.w	r0, r0
	cmp.b	#WSPR_ST_ARMED, r3h
	bne	.Lbms_rem_fmt:8
	mov.b	r3l, r3l
	beq	.Lbms_rem_fmt:8
	mov.l	er2, @-er7
	jsr	@wspr_calc_sec_to_tx:24
	mov.l	@er7+, er2
.Lbms_rem_fmt:
	bsr	.Lfmt_3dec:16

	; sym3: active symbol index during TX_WAIT/TX_MOD, else 000
	sub.w	r0, r0
	cmp.b	#WSPR_ST_TX_WAIT, r3h
	beq	.Lbms_sym:8
	cmp.b	#WSPR_ST_TX_MOD, r3h
	bne	.Lbms_sym_fmt:8
.Lbms_sym:
	mov.b	@wspr_ram+WSPR_OFF_SYM_IDX:24, r0l
.Lbms_sym_fmt:
	bsr	.Lfmt_3dec:16
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#11, r0l
	jmp	@cat_send_reply:24

.Lbm_get_call:
	; "BMC<call6><grid4>;" (14 bytes) or "BMC----------;" if unset
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Lbmc_unset:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er1
	mov.b	#10, r0h
.Lbmc_cp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lbmc_cp:8
	bra	.Lbmc_send:8
.Lbmc_unset:
	mov.b	#'-', r0l
	mov.b	#10, r0h
.Lbmc_dash:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lbmc_dash:8
.Lbmc_send:
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#14, r0l
	jmp	@cat_send_reply:24

.Lbm_set_call:
	; Parse into 12-byte stack buffer so invalid input never corrupts RAM/FRAM
	sub.l	#12, er7		; [0..5]=call6, [6..9]=grid4
	mov.l	#cat_cmd_buffer+3, er0
	mov.b	r3l, r1l
	dec.b	r1l			; exclude 'C'
	mov.l	er7, er2		; out_call6
	mov.l	er7, er3
	add.l	#6, er3			; out_grid4
	jsr	@_wspr_parse_call_grid:24
	cmp.b	#0, r0l
	beq	.Lbmc_bad:8

	; Commit to RAM + FRAM
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_LEN:24
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	mov.l	er7, er1
	mov.l	#wspr_ram+WSPR_OFF_CALL, er2
	mov.b	#10, r0h
.Lbmc_save_cp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lbmc_save_cp:8
	add.l	#12, er7
	jsr	@wspr_save_fram:24
	rts

.Lbmc_bad:
	add.l	#12, er7
	jmp	@cat_send_error:24

.Lbm_get_mask:
	; "BMB<HHH>;" (7 bytes)
	mov.l	#cat_cmd_buffer+3, er2
	mov.w	@wspr_ram+WSPR_OFF_CFG_MASK:24, r1
	mov.b	r1h, r0l
	bsr	.Lfmt_hex1:16		; bits 11..8
	mov.b	r1l, r0l
	shlr.b	#2, r0l
	shlr.b	#2, r0l
	bsr	.Lfmt_hex1:16		; bits 7..4
	mov.b	r1l, r0l
	bsr	.Lfmt_hex1:16		; bits 3..0
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#7, r0l
	jmp	@cat_send_reply:24

.Lbm_set_mask:
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	@er2+, r0l
	bsr	.Lparse_hex1:16
	bcs	.Lbmb_err:16
	cmp.b	#7, r0l			; bit 11 must be 0 (11-bit mask 0x001..0x7ff)
	bhi	.Lbmb_err:16
	mov.b	r0l, r1h		; high nibble (bits 10..8)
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
	beq	.Lbmb_err:16		; reject empty mask 000
	mov.w	r1, @wspr_ram+WSPR_OFF_CFG_MASK:24
	mov.b	#7, r0l			; auto-select Menu 19-24 = CUSTOM
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_BANDS:24
	jsr	@wspr_save_fram:24
	rts
.Lbmb_err:
	jmp	@cat_send_error:24
