; Extended CAT command SF (SOTAmāt FT8 self-spotter control & config).
; Original clean-room H8SX assembly (MIT).
;
; SF (cat_handler_table[97], 0x019538):
;   SF;              -> replies SF<st><syn><rem2><done><tot><sym2>; (11 B)
;   SF0;             -> abort immediately & restore VFO, silent ack
;   SF1;             -> arm & start spot burst sequence on active/legal band (or ?;)
;   SFS;             -> snap 15s UTC slot clock to :00, silent ack
;   SFT;             -> replies SFTHHMMSS;
;   SFTHHMMSS;       -> set UTC clock (ms=0, synced=1), silent ack
;   SFC;             -> replies SFC<call6>; (or SFC------;)
;   SFC <CALL>;      -> save 3..6 char callsign to FRAM, silent ack
;   SFM;             -> replies SFM<suf4>; (or SFM----;)
;   SFM <SUF>;       -> save 1..4 char SOTAmāt suffix to FRAM (clears custom msg)
;   SFX;             -> replies SFX<msg13>;
;   SFX <1..13>;     -> set custom 13-char FT8 Free Text override in RAM
;   SFP<0..3>;       -> replies SFP<idx><suf4>;
;   SFP<0..3> <SUF>; -> save favorite suffix slot 0..3 to FRAM
	.h8300sx
	.include "patches/sotamat/smat_defs.inc"
	.text
	.align 2

	.global _smat_cat_sf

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
	andc	#0xfe, ccr
	rts
.Lp2_bad:
	orc	#0x01, ccr
	rts

.Lfmt_2dec:
	sub.b	r0h, r0h
	mov.b	#10, r1l
	divxu.b	r1l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er2+
	mov.b	r0h, @er2+
	rts

; Uppercase ASCII in r0l.
.Ltoupper:
	cmp.b	#'a', r0l
	blo	.Ltu_ok:8
	cmp.b	#'z', r0l
	bhi	.Ltu_ok:8
	add.b	#-32, r0l
.Ltu_ok:
	rts

; ---------------------------------------------------------------------------
; _smat_cat_sf (cat_handler_table[97])
;   r3l = parameter length. Preserves er4-er6 and SP.
; ---------------------------------------------------------------------------
_smat_cat_sf:
	mov.w	r3, @-er7
	jsr	@smat_ensure_init:24
	mov.w	@er7+, r3

	mov.b	r3l, r3l
	beq	.Lsf_status:16

	mov.b	@cat_cmd_buffer+2:24, r0l
	cmp.b	#'0', r0l
	beq	.Lsf_stop:16
	cmp.b	#'1', r0l
	beq	.Lsf_start:16
	cmp.b	#'S', r0l
	beq	.Lsf_sync:16
	cmp.b	#'T', r0l
	beq	.Lsf_time:16
	cmp.b	#'C', r0l
	beq	.Lsf_call:16
	cmp.b	#'M', r0l
	beq	.Lsf_code:16
	cmp.b	#'X', r0l
	beq	.Lsf_custom:16
	cmp.b	#'P', r0l
	beq	.Lsf_preset:16
.Lsf_err:
	jmp	@cat_send_error:24

; SF; -> SF<state><synced><rem2><done><tot><sym2>; (11 bytes)
.Lsf_status:
	mov.l	#cat_cmd_buffer+2, er2
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.b	@smat_ram+SMAT_OFF_SYNCED:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.l	er2, @-er7
	jsr	@smat_secs_to_slot:24	; r0l = 0..15
	mov.l	@er7+, er2
	bsr	.Lfmt_2dec:16
	mov.b	@smat_ram+SMAT_OFF_BURST_DONE:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.b	@smat_ram+SMAT_OFF_BURST_TOT:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er2+
	mov.b	@smat_ram+SMAT_OFF_SYM_IDX:24, r0l
	bsr	.Lfmt_2dec:16
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#11, r0l
	jmp	@cat_send_reply:24

.Lsf_stop:
	cmp.b	#1, r3l
	bne	.Lsf_err:16
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	rts

.Lsf_start:
	cmp.b	#1, r3l
	bne	.Lsf_err:16
	mov.b	#1, r0l			; r0l=1 -> CAT auto-spot launch
	jsr	@smat_arm_or_spot:24
	mov.b	r0l, r0l
	beq	.Lsf_err:16
	rts

.Lsf_sync:
	cmp.b	#1, r3l
	bne	.Lsf_err:16
	jsr	@smat_sync_slot:24
	rts

; SFT; / SFTHHMMSS;
.Lsf_time:
	cmp.b	#1, r3l
	beq	.Lsft_read:8
	cmp.b	#7, r3l
	bne	.Lsf_err:16
	mov.l	#cat_cmd_buffer+3, er2
	bsr	.Lparse_2dec:16
	bcs	.Lsf_err:16
	cmp.b	#23, r0l
	bhi	.Lsf_err:16
	mov.b	r0l, r3h
	bsr	.Lparse_2dec:16
	bcs	.Lsf_err:16
	cmp.b	#59, r0l
	bhi	.Lsf_err:16
	mov.b	r0l, r1h
	bsr	.Lparse_2dec:16
	bcs	.Lsf_err:16
	cmp.b	#59, r0l
	bhi	.Lsf_err:16
	mov.b	r3h, @smat_ram+SMAT_OFF_UTC_H:24
	mov.b	r1h, @smat_ram+SMAT_OFF_UTC_M:24
	mov.b	r0l, @smat_ram+SMAT_OFF_UTC_S:24
	sub.w	r0, r0
	mov.w	r0, @smat_ram+SMAT_OFF_UTC_MS:24
	mov.b	@main_dial_counter:24, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_PREV_TICK:24
	mov.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SYNCED:24
	mov.b	#0xff, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SLOT:24
	rts

.Lsft_read:
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	@smat_ram+SMAT_OFF_UTC_H:24, r0l
	bsr	.Lfmt_2dec:16
	mov.b	@smat_ram+SMAT_OFF_UTC_M:24, r0l
	bsr	.Lfmt_2dec:16
	mov.b	@smat_ram+SMAT_OFF_UTC_S:24, r0l
	bsr	.Lfmt_2dec:16
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#10, r0l
	jmp	@cat_send_reply:24

; SFC; / SFC <CALL>;
.Lsf_call:
	cmp.b	#1, r3l
	beq	.Lsfc_read:16
	; Reject message edits while a TX/tune burst is actively in flight
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bhi	.Lsf_err:16
	; Allow optional single space after 'C': SFC N1RWJ; or SFCN1RWJ;
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	r3l, r1l
	dec.b	r1l
	mov.b	@er2, r0l
	cmp.b	#' ', r0l
	bne	.Lsfc_chk:8
	inc.l	#1, er2
	dec.b	r1l
.Lsfc_chk:
	cmp.b	#3, r1l
	blo	.Lsf_err:16
	cmp.b	#6, r1l
	bhi	.Lsf_err:16
	; Copy uppercase to 8 B stack buf & validate (use er3 as dst, never er0!)
	sub.l	#8, er7
	mov.l	er7, er3
	mov.b	r1l, r1h
.Lsfc_up:
	mov.b	@er2+, r0l
	bsr	.Ltoupper:16
	mov.b	r0l, @er3+
	dec.b	r1h
	bne	.Lsfc_up:8
	mov.w	r1, @-er7
	mov.l	er7, er0
	adds	#2, er0
	jsr	@smat_validate_call:24
	mov.w	@er7+, r1
	mov.b	r0l, r0l
	beq	.Lsfc_bad:8
	; Commit to RAM + FRAM
	mov.l	#smat_ram+SMAT_OFF_CALL, er2
	mov.b	#6, r0h
	mov.b	#' ', r0l
.Lsfc_sp:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfc_sp:8
	mov.l	er7, er3
	mov.l	#smat_ram+SMAT_OFF_CALL, er2
	mov.b	r1l, r0h
.Lsfc_cp:
	mov.b	@er3+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfc_cp:8
	mov.b	r1l, @smat_ram+SMAT_OFF_CALL_LEN:24
	mov.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CALL_VALID:24
	bclr	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	add.l	#8, er7
	jsr	@smat_save_fram:24
	bset	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	rts
.Lsfc_bad:
	add.l	#8, er7
	bra	.Lsf_err:16

.Lsfc_read:
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	@smat_ram+SMAT_OFF_CALL_VALID:24, r0l
	beq	.Lsfc_dash:8
	mov.l	#smat_ram+SMAT_OFF_CALL, er1
	mov.b	#6, r0h
.Lsfc_rcp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfc_rcp:8
	bra	.Lsfc_end:8
.Lsfc_dash:
	mov.b	#'-', r0l
	mov.b	#6, r0h
.Lsfc_dcp:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfc_dcp:8
.Lsfc_end:
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#10, r0l
	jmp	@cat_send_reply:24

; SFM; / SFM <SUF>;
.Lsf_code:
	cmp.b	#1, r3l
	beq	.Lsfm_read:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bhi	.Lsf_err:16
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	r3l, r1l
	dec.b	r1l
	mov.b	@er2, r0l
	cmp.b	#' ', r0l
	bne	.Lsfm_chk:8
	inc.l	#1, er2
	dec.b	r1l
.Lsfm_chk:
	cmp.b	#1, r1l
	blo	.Lsf_err:16
	cmp.b	#4, r1l
	bhi	.Lsf_err:16
	sub.l	#4, er7
	mov.l	er7, er3
	mov.b	r1l, r1h
.Lsfm_up:
	mov.b	@er2+, r0l
	bsr	.Ltoupper:16
	mov.b	r0l, @er3+
	dec.b	r1h
	bne	.Lsfm_up:8
	mov.w	r1, @-er7
	mov.l	er7, er0
	adds	#2, er0
	jsr	@smat_validate_code:24
	mov.w	@er7+, r1
	mov.b	r0l, r0l
	beq	.Lsfm_bad:8
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er2
	mov.b	#4, r0h
	mov.b	#' ', r0l
.Lsfm_sp:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfm_sp:8
	mov.l	er7, er3
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er2
	mov.b	r1l, r0h
.Lsfm_cp:
	mov.b	@er3+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfm_cp:8
	mov.b	r1l, @smat_ram+SMAT_OFF_SUF_LEN:24
	bclr	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	add.l	#4, er7
	jsr	@smat_save_fram:24
	bset	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	rts
.Lsfm_bad:
	add.l	#4, er7
	bra	.Lsf_err:16

.Lsfm_read:
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	@smat_ram+SMAT_OFF_SUF_LEN:24, r0l
	beq	.Lsfm_dash:8
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er1
	mov.b	#4, r0h
.Lsfm_rcp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfm_rcp:8
	bra	.Lsfm_end:8
.Lsfm_dash:
	mov.b	#'-', r0l
	mov.b	#4, r0h
.Lsfm_dcp:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfm_dcp:8
.Lsfm_end:
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#8, r0l
	jmp	@cat_send_reply:24

; SFX; / SFX <1..13 FT8 free text chars>;
.Lsf_custom:
	cmp.b	#1, r3l
	beq	.Lsfx_read:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bhi	.Lsf_err:16
	mov.l	#cat_cmd_buffer+3, er2
	mov.b	r3l, r1l
	dec.b	r1l
	mov.b	@er2, r0l
	cmp.b	#' ', r0l
	bne	.Lsfx_chk:8
	inc.l	#1, er2
	dec.b	r1l
.Lsfx_chk:
	cmp.b	#1, r1l
	blo	.Lsf_err:16
	cmp.b	#13, r1l
	bhi	.Lsf_err:16
	; Stage into MSG13 (space-padded), set CUSTOM_MSG, encode immediately to validate chars
	mov.l	#smat_ram+SMAT_OFF_MSG13, er3
	mov.b	#13, r0h
	mov.b	#' ', r0l
.Lsfx_sp:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lsfx_sp:8
	mov.l	#smat_ram+SMAT_OFF_MSG13, er3
	mov.b	r1l, r0h
.Lsfx_cp:
	mov.b	@er2+, r0l
	bsr	.Ltoupper:16
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lsfx_cp:8
	bset	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	jsr	@smat_format_and_encode:24
	mov.b	r0l, r0l
	bne	.Lsfx_ok:8
	bclr	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	bset	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	bra	.Lsf_err:16
.Lsfx_ok:
	rts

.Lsfx_read:
	mov.l	#cat_cmd_buffer+3, er2
	mov.l	#smat_ram+SMAT_OFF_MSG13, er1
	mov.b	#13, r0h
.Lsfx_rcp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfx_rcp:8
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#17, r0l
	jmp	@cat_send_reply:24

; SFP<0..3>; / SFP<0..3> <SUF>;
.Lsf_preset:
	cmp.b	#2, r3l
	blo	.Lsf_err:16
	mov.b	@cat_cmd_buffer+3:24, r2l
	add.b	#-'0', r2l
	cmp.b	#3, r2l
	bhi	.Lsf_err:16
	; Slot addr = smat_ram + SMAT_OFF_PRESETS + r2l * 4
	mov.b	r2l, r0l
	shll.b	#2, r0l
	extu.w	r0
	extu.l	er0
	add.l	#smat_ram+SMAT_OFF_PRESETS, er0
	cmp.b	#2, r3l
	beq	.Lsfp_read:16

	; Write favorite suffix
	mov.l	er0, @-er7		; save slot ptr
	mov.l	#cat_cmd_buffer+4, er2
	mov.b	r3l, r1l
	add.b	#-2, r1l
	mov.b	@er2, r0l
	cmp.b	#' ', r0l
	bne	.Lsfp_chk:8
	inc.l	#1, er2
	dec.b	r1l
.Lsfp_chk:
	cmp.b	#1, r1l
	blo	.Lsfp_err_pop:8
	cmp.b	#4, r1l
	bhi	.Lsfp_err_pop:8
	sub.l	#4, er7
	mov.l	er7, er3
	mov.b	r1l, r1h
.Lsfp_up:
	mov.b	@er2+, r0l
	bsr	.Ltoupper:16
	mov.b	r0l, @er3+
	dec.b	r1h
	bne	.Lsfp_up:8
	mov.w	r1, @-er7
	mov.l	er7, er0
	adds	#2, er0
	jsr	@smat_validate_code:24
	mov.w	@er7+, r1
	mov.b	r0l, r0l
	beq	.Lsfp_bad:8
	mov.l	@(4:16, er7), er2	; slot ptr
	mov.b	#4, r0h
	mov.b	#' ', r0l
.Lsfp_sp:
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfp_sp:8
	mov.l	er7, er3
	mov.l	@(4:16, er7), er2
	mov.b	r1l, r0h
.Lsfp_cp:
	mov.b	@er3+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfp_cp:8
	add.l	#8, er7			; pop temp[4] + slot ptr
	jsr	@smat_save_fram:24
	rts
.Lsfp_bad:
	add.l	#4, er7
.Lsfp_err_pop:
	add.l	#4, er7
	bra	.Lsf_err:16

.Lsfp_read:
	mov.l	er0, er1
	mov.l	#cat_cmd_buffer+4, er2
	mov.b	#4, r0h
.Lsfp_rcp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lsfp_rcp:8
	mov.b	#';', r0l
	mov.b	r0l, @er2
	mov.b	#9, r0l
	jmp	@cat_send_reply:24
