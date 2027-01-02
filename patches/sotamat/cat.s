; Extended CAT command SF (SOTAmāt FT8 self-spotter control & config).
; Uses beacon-bus shared UTC clock, 2-digit parse/format, and sym_idx API.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/sotamat/smat_defs.inc"
	.text
	.align 2

	.global _smat_cat_sf

.Ltoupper:
	cmp.b	#'a', r0l
	blo	.Ltu_ok:8
	cmp.b	#'z', r0l
	bhi	.Ltu_ok:8
	add.b	#-32, r0l
.Ltu_ok:
	rts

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
	mov.l	#cat_cmd_buffer+2, er3
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	jsr	@bb_utc_get:24		; r0l = shared synced flag
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	jsr	@smat_secs_to_slot:24
	jsr	@bb_disp_fmt2:24
	mov.b	@smat_ram+SMAT_OFF_BURST_DONE:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	@smat_ram+SMAT_OFF_BURST_TOT:24, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_TX_MOD, r0l
	beq	.Lsfs_sym:8
	sub.b	r0l, r0l
	bra	.Lsfs_fsym:8
.Lsfs_sym:
	sub.b	r0l, r0l		; bb_sym_io get -> r0l = sym_idx
	jsr	@bb_sym_io:24
.Lsfs_fsym:
	jsr	@bb_disp_fmt2:24
	mov.b	#';', r0l
	mov.b	r0l, @er3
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
	mov.b	#1, r0l
	jsr	@smat_arm_or_spot:24
	mov.b	r0l, r0l
	beq	.Lsf_err:16
	rts

.Lsf_sync:
	cmp.b	#1, r3l
	bne	.Lsf_err:16
	jsr	@smat_sync_slot:24
	rts

; SFT; / SFTHHMMSS; (shared UTC clock!)
.Lsf_time:
	cmp.b	#1, r3l
	beq	.Lsft_read:8
	cmp.b	#7, r3l
	bne	.Lsf_err:16
	mov.l	#cat_cmd_buffer+3, er2
	jsr	@bb_parse_2dec:24
	bcs	.Lsf_err:16
	cmp.b	#23, r0l
	bhi	.Lsf_err:16
	mov.b	r0l, r3h
	jsr	@bb_parse_2dec:24
	bcs	.Lsf_err:16
	cmp.b	#59, r0l
	bhi	.Lsf_err:16
	mov.b	r0l, r1h
	jsr	@bb_parse_2dec:24
	bcs	.Lsf_err:16
	cmp.b	#59, r0l
	bhi	.Lsf_err:16
	mov.b	r3h, r0h		; h
	mov.b	r1h, r1l		; m
	mov.b	r0l, r1h		; s
	jsr	@bb_utc_set:24
	mov.b	#0xff, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SLOT:24
	rts

.Lsft_read:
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

; SFC; / SFC <CALL>;
.Lsf_call:
	cmp.b	#1, r3l
	beq	.Lsfc_read:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bhi	.Lsf_err:16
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
	mov.l	#smat_ram+SMAT_OFF_CALL, er3
	mov.b	#6, r2l
	jsr	@bb_disp_spaces:24
	mov.l	er7, er0
	mov.l	#smat_ram+SMAT_OFF_CALL, er3
	mov.b	r1l, r2l
	jsr	@bb_disp_copy:24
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
	mov.l	#cat_cmd_buffer+3, er3
	mov.b	@smat_ram+SMAT_OFF_CALL_VALID:24, r0l
	beq	.Lsfc_dash:8
	mov.l	#smat_ram+SMAT_OFF_CALL, er0
	mov.b	#6, r2l
	jsr	@bb_disp_copy:24
	bra	.Lsfc_end:8
.Lsfc_dash:
	mov.b	#'-', r0l
	mov.b	#6, r0h
.Lsfc_dcp:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lsfc_dcp:8
.Lsfc_end:
	mov.b	#';', r0l
	mov.b	r0l, @er3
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
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er3
	mov.b	#4, r2l
	jsr	@bb_disp_spaces:24
	mov.l	er7, er0
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er3
	mov.b	r1l, r2l
	jsr	@bb_disp_copy:24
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
	mov.l	#cat_cmd_buffer+3, er3
	mov.b	@smat_ram+SMAT_OFF_SUF_LEN:24, r0l
	beq	.Lsfm_dash:8
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er0
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24
	bra	.Lsfm_end:8
.Lsfm_dash:
	mov.b	#'-', r0l
	mov.b	#4, r0h
.Lsfm_dcp:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lsfm_dcp:8
.Lsfm_end:
	mov.b	#';', r0l
	mov.b	r0l, @er3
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
	mov.l	er2, @-er7		; preserve CAT text ptr across bb_disp_spaces
	mov.l	#smat_ram+SMAT_OFF_MSG13, er3
	mov.b	#13, r2l
	jsr	@bb_disp_spaces:24
	mov.l	@er7+, er2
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
	mov.l	#cat_cmd_buffer+3, er3
	mov.l	#smat_ram+SMAT_OFF_MSG13, er0
	mov.b	#13, r2l
	jsr	@bb_disp_copy:24
	mov.b	#';', r0l
	mov.b	r0l, @er3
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
	mov.b	r2l, r0l
	shll.b	#2, r0l
	extu.w	r0
	extu.l	er0
	add.l	#smat_ram+SMAT_OFF_PRESETS, er0
	cmp.b	#2, r3l
	beq	.Lsfp_read:16

	mov.l	er0, @-er7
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
	mov.l	@(4:16, er7), er3
	mov.b	#4, r2l
	jsr	@bb_disp_spaces:24
	mov.l	er7, er0
	mov.l	@(4:16, er7), er3
	mov.b	r1l, r2l
	jsr	@bb_disp_copy:24
	add.l	#8, er7
	jsr	@smat_save_fram:24
	rts
.Lsfp_bad:
	add.l	#4, er7
.Lsfp_err_pop:
	add.l	#4, er7
	bra	.Lsf_err:16

.Lsfp_read:
	mov.l	#cat_cmd_buffer+4, er3
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24
	mov.b	#';', r0l
	mov.b	r0l, @er3
	mov.b	#9, r0l
	jmp	@cat_send_reply:24
