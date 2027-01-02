; Beacon Bus slot 1 modal_key (0x59024) and turn (0x59034) handlers for SOTAmāt.
; Uses beacon-bus shared editor buffer, char37 stepping, wrap stepping, and UTC nudge.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/sotamat/smat_defs.inc"
	.text
	.align 2

	.global _smat_modal_key
	.global _smat_turn
	.global smat_ui_open_call
	.global smat_ui_open_code

	.equ KEY_MULTI,  0x00
	.equ KEY_A,      0x02
	.equ KEY_B,      0x03
	.equ KEY_CLAR,   0x04
	.equ KEY_C,      0x05
	.equ SET_COUNT,  7

smat_ui_open_call:
	mov.b	#SMAT_UI_EDIT_CALL, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	sub.l	er2, er2
	mov.b	@smat_ram+SMAT_OFF_CALL_VALID:24, r0l
	beq	.Loc_ld:8
	mov.l	#smat_ram+SMAT_OFF_CALL, er2
.Loc_ld:
	sub.b	r0l, r0l		; bb_edit_io op 0 = load
	mov.b	#6, r1l
	mov.b	#6, r1h
	jmp	@bb_edit_io:24

smat_ui_open_code:
	mov.b	#SMAT_UI_EDIT_CODE, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	sub.l	er2, er2
	mov.b	@smat_ram+SMAT_OFF_SUF_LEN:24, r0l
	beq	.Locd_seed:8
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er2
	sub.b	r0l, r0l
	mov.b	#4, r1l
	mov.b	#4, r1h
	jmp	@bb_edit_io:24
.Locd_seed:
	sub.b	r0l, r0l
	mov.b	#0, r1l
	mov.b	#4, r1h
	jsr	@bb_edit_io:24
	mov.b	#3, r0l			; write_byte(pos=0, '0')
	sub.b	r0h, r0h
	mov.b	#'0', r1l
	jmp	@bb_edit_io:24

; ---------------------------------------------------------------------------
; _smat_modal_key (beacon-bus modal_key_slots[1], 0x59024)
; ---------------------------------------------------------------------------
_smat_modal_key:
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r1
	cmp.w	#SMAT_RAM_MAGIC, r1
	bne	.Lmk_pass:16

	mov.b	@smat_ram+SMAT_OFF_STATE:24, r1l
	bne	.Lmk_active:8
	btst	#1, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	beq	.Lmk_pass:16
	mov.b	r0h, r0h
	bne	.Lmk_pass:16
	bclr	#1, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	sub.b	r1l, r1l
	mov.b	r1l, @smat_ram+SMAT_OFF_NOTICE_TICKS:24
	mov.b	r1l, @smat_ram+SMAT_OFF_NOTICE_CODE:24
	mov.b	#1, r0l
	rts

.Lmk_active:
	btst	#SMAT_AF_WAIT_REL, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Lmk_chk_st:8
	mov.b	r0h, r0h
	bne	.Lmk_consume:16

.Lmk_chk_st:
	cmp.b	#SMAT_ST_ARMED, r1l
	beq	.Lmk_armed:8
	mov.b	r0h, r0h
	bne	.Lmk_consume:16
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	mov.b	#1, r0l
	rts

.Lmk_armed:
	mov.b	r0h, r0h
	bne	.Lmk_rel_chk:8

	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r1l
	beq	.Lui_live_key:16
	cmp.b	#SMAT_UI_SET_MENU, r1l
	beq	.Lui_set_key:16
	cmp.b	#SMAT_UI_EDIT_CALL, r1l
	beq	.Lui_call_key:16
	cmp.b	#SMAT_UI_EDIT_CODE, r1l
	beq	.Lui_code_key:16
	cmp.b	#SMAT_UI_EDIT_TIME, r1l
	beq	.Lui_time_key:16
	bra	.Lmk_consume:16

.Lmk_rel_chk:
	cmp.b	#KEY_MULTI, r0l
	beq	.Lmk_consume:16
	cmp.b	#KEY_A, r0l
	beq	.Lmk_consume:16
	cmp.b	#KEY_B, r0l
	beq	.Lmk_consume:16
	cmp.b	#KEY_C, r0l
	beq	.Lmk_consume:16
	cmp.b	#KEY_CLAR, r0l
	beq	.Lmk_consume:16
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r1l
	bne	.Lmk_consume:16
.Lmk_pass:
	sub.b	r0l, r0l
	rts
.Lmk_consume:
	mov.b	#1, r0l
	rts

; --- UI_LIVE ---
.Lui_live_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Llv_off:8
	cmp.b	#KEY_A, r0l
	beq	.Llv_go:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Llv_go:8
	cmp.b	#KEY_B, r0l
	beq	.Llv_code:8
	cmp.b	#KEY_C, r0l
	beq	.Llv_set:8
	bra	.Lmk_pass:16

.Llv_off:
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	bra	.Lmk_consume:16

.Llv_go:
	jsr	@bb_utc_get:24
	mov.b	r0l, r0l
	bne	.Llv_already_syn:8
	jsr	@smat_sync_slot:24
	mov.b	#SMAT_N_SYNC, r0l
	jsr	@smat_set_notice:24
	jsr	@smat_begin_spot:24
	bra	.Llv_beep_ok:8
.Llv_already_syn:
	mov.b	@smat_ram+SMAT_OFF_SPOT_ACTIVE:24, r0l
	bne	.Llv_resync:8
	jsr	@smat_begin_spot:24
	mov.b	r0l, r0l
	beq	.Llv_beep_err:8
	bra	.Llv_beep_ok:8
.Llv_resync:
	jsr	@smat_sync_slot:24
	mov.b	#SMAT_N_SYNC, r0l
	jsr	@smat_set_notice:24
.Llv_beep_ok:
	stm.l	er4-er6, @-er7
	jsr	@beep_key_click:24
	ldm.l	@er7+, er4-er6
	bra	.Lmk_consume:16
.Llv_beep_err:
	stm.l	er4-er6, @-er7
	jsr	@beep_error_tone:24
	ldm.l	@er7+, er4-er6
	bra	.Lmk_consume:16

.Llv_code:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SPOT_ACTIVE:24
	bclr	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bsr	smat_ui_open_code:16
	bra	.Llv_beep_ok:8

.Llv_set:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SPOT_ACTIVE:24
	mov.b	r0l, @smat_ram+SMAT_OFF_SET_IDX:24
	mov.b	#SMAT_UI_SET_MENU, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:8

; --- UI_SET_MENU (7 items) ---
.Lui_set_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Lset_esc:8
	cmp.b	#KEY_A, r0l
	beq	.Lset_prv:8
	cmp.b	#KEY_B, r0l
	beq	.Lset_nxt:8
	cmp.b	#KEY_C, r0l
	beq	.Lset_sel:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Lset_sel:8
	bra	.Lmk_consume:16

.Lset_esc:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Lset_prv:
	mov.b	#1, r1l
	bra	.Lset_step:8
.Lset_nxt:
	sub.b	r1l, r1l
.Lset_step:
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r0l
	mov.b	#SET_COUNT, r0h
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @smat_ram+SMAT_OFF_SET_IDX:24
	bra	.Llv_beep_ok:16

.Lset_sel:
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r0l
	beq	.Lss_call:16
	cmp.b	#1, r0l
	beq	.Lss_fav:16
	cmp.b	#2, r0l
	beq	.Lss_rpts:16
	cmp.b	#3, r0l
	beq	.Lss_pwr:16
	cmp.b	#4, r0l
	beq	.Lss_freq:16
	cmp.b	#5, r0l
	beq	.Lss_tune:16
	mov.b	#SMAT_UI_EDIT_TIME, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Lss_call:
	bclr	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bsr	smat_ui_open_call:16
	bra	.Llv_beep_ok:16

.Lss_fav:
	mov.b	@smat_ram+SMAT_OFF_SUF_LEN:24, r0l
	beq	.Llv_beep_err:16
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r0l
	and.b	#3, r0l
	shll.b	#2, r0l
	extu.w	r0
	extu.l	er0
	add.l	#smat_ram+SMAT_OFF_PRESETS, er0
	mov.l	er0, er3
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er0
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r0l
	inc.b	r0l
	and.b	#3, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_FAV_IDX:24
	jsr	@smat_save_fram:24
	mov.b	#SMAT_N_SAVED, r0l
	jsr	@smat_set_notice:24
	bra	.Llv_beep_ok:16

.Lss_rpts:
	mov.b	@smat_ram+SMAT_OFF_CFG_RPTS:24, r0l
	mov.b	#4, r0h
	sub.b	r1l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_RPTS:24
	extu.w	r0
	extu.l	er0
	mov.b	@(smat_rpts_counts:24, er0), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_BURST_TOT:24
	jsr	@smat_save_fram:24
	bra	.Llv_beep_ok:16

.Lss_pwr:
	mov.b	@smat_ram+SMAT_OFF_CFG_PWR:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_PWR:24
	jsr	@smat_recalc_eff_pwr:24
	jsr	@smat_save_fram:24
	bra	.Llv_beep_ok:16

.Lss_freq:
	mov.b	@smat_ram+SMAT_OFF_CFG_FREQ:24, r0l
	mov.b	#5, r0h
	sub.b	r1l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_FREQ:24
	jsr	@smat_save_fram:24
	bra	.Llv_beep_ok:16

.Lss_tune:
	mov.b	@smat_ram+SMAT_OFF_CFG_TUNE:24, r0l
	mov.b	#5, r0h
	sub.b	r1l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @smat_ram+SMAT_OFF_CFG_TUNE:24
	jsr	@smat_save_fram:24
	bra	.Llv_beep_ok:16

; --- UI_EDIT_CALL ---
.Lui_call_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Lec_esc:8
	cmp.b	#KEY_A, r0l
	beq	.Lec_left:8
	cmp.b	#KEY_B, r0l
	beq	.Lec_right:8
	cmp.b	#KEY_C, r0l
	beq	.Lec_save:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Lec_save:8
	bra	.Lmk_consume:16

.Lec_esc:
	btst	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bne	.Lec_esc_stop:8
	mov.b	#SMAT_UI_SET_MENU, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16
.Lec_esc_stop:
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	bra	.Lmk_consume:16

.Lec_left:
	mov.b	#1, r1l
	bra	.Lec_step:8
.Lec_right:
	sub.b	r1l, r1l
.Lec_step:
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	mov.b	#6, r0h
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	bra	.Llv_beep_ok:16

.Lec_save:
	mov.b	#4, r0l			; bb_edit_io trim_trailing(6)
	mov.b	#6, r0h
	jsr	@bb_edit_io:24
	mov.b	r0l, r0l
	beq	.Lec_bad:16
	sub.l	#8, er7			; temp copy of edit_buf[0..5]
	mov.w	r0, @-er7		; save trimmed len
	mov.b	#1, r0l			; copy_out(dst=er7+2, off=0, len=6)
	sub.b	r0h, r0h
	mov.b	#6, r1l
	mov.l	er7, er2
	adds	#2, er2
	jsr	@bb_edit_io:24
	mov.w	@er7, r1		; r1l = trimmed len
	mov.l	er7, er0
	adds	#2, er0
	jsr	@smat_validate_call:24
	mov.w	@er7+, r2		; r2l = trimmed len
	mov.b	r0l, r0l
	beq	.Lec_bad_pop:8

	mov.l	er7, er0
	mov.l	#smat_ram+SMAT_OFF_CALL, er3
	mov.w	r2, @-er7
	mov.b	#6, r2l
	jsr	@bb_disp_copy:24
	mov.w	@er7+, r2
	add.l	#8, er7
	mov.b	r2l, @smat_ram+SMAT_OFF_CALL_LEN:24
	mov.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CALL_VALID:24
	bclr	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	jsr	@smat_save_fram:24
	bset	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24

	btst	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	beq	.Lec_done_set:8
	bclr	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bsr	smat_ui_open_code:16
	bra	.Llv_beep_ok:16
.Lec_done_set:
	mov.b	#SMAT_UI_LIVE, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16
.Lec_bad_pop:
	add.l	#8, er7
.Lec_bad:
	mov.b	#SMAT_N_BAD_ID, r0l
	jsr	@smat_set_notice:24
	bra	.Llv_beep_err:16

; --- UI_EDIT_CODE ---
.Lui_code_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Lecd_esc:8
	cmp.b	#KEY_A, r0l
	beq	.Lecd_fav:8
	cmp.b	#KEY_B, r0l
	beq	.Lecd_right:8
	cmp.b	#KEY_C, r0l
	beq	.Lecd_save:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Lecd_save:8
	bra	.Lmk_consume:16

.Lecd_esc:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Lecd_fav:
	mov.b	#4, r2h
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r2l
.Lecd_flp:
	inc.b	r2l
	and.b	#3, r2l
	mov.b	r2l, r0l
	shll.b	#2, r0l
	extu.w	r0
	extu.l	er0
	add.l	#smat_ram+SMAT_OFF_PRESETS, er0
	mov.b	@er0, r1l
	cmp.b	#' ', r1l
	bne	.Lecd_fhit:8
	dec.b	r2h
	bne	.Lecd_flp:8
	bra	.Llv_beep_err:16
.Lecd_fhit:
	mov.b	r2l, @smat_ram+SMAT_OFF_FAV_IDX:24
	mov.l	er0, er2		; src = preset slot
	sub.b	r0l, r0l		; bb_edit_io load(4, pad=4)
	mov.b	#4, r1l
	mov.b	#4, r1h
	jsr	@bb_edit_io:24
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	bra	.Llv_beep_ok:16

.Lecd_right:
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	mov.b	#4, r0h
	sub.b	r1l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @smat_ram+SMAT_OFF_EDIT_POS:24
	bra	.Llv_beep_ok:16

.Lecd_save:
	mov.b	#4, r0l			; bb_edit_io trim_trailing(4)
	mov.b	#4, r0h
	jsr	@bb_edit_io:24
	mov.b	r0l, r0l
	beq	.Lecd_bad:16
	sub.l	#4, er7
	mov.w	r0, @-er7
	mov.b	#1, r0l			; copy_out(dst=er7+2, off=0, len=4)
	sub.b	r0h, r0h
	mov.b	#4, r1l
	mov.l	er7, er2
	adds	#2, er2
	jsr	@bb_edit_io:24
	mov.w	@er7, r1
	mov.l	er7, er0
	adds	#2, er0
	jsr	@smat_validate_code:24
	mov.w	@er7+, r2
	mov.b	r0l, r0l
	beq	.Lecd_bad_pop:8

	mov.l	er7, er0
	mov.l	#smat_ram+SMAT_OFF_SUFFIX, er3
	mov.w	r2, @-er7
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24
	mov.w	@er7+, r2
	add.l	#4, er7
	mov.b	r2l, @smat_ram+SMAT_OFF_SUF_LEN:24
	bclr	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	jsr	@smat_save_fram:24
	bset	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	mov.b	#SMAT_UI_LIVE, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16
.Lecd_bad_pop:
	add.l	#4, er7
.Lecd_bad:
	mov.b	#SMAT_N_BAD_CODE, r0l
	jsr	@smat_set_notice:24
	bra	.Llv_beep_err:16

; --- UI_EDIT_TIME ---
.Lui_time_key:
	cmp.b	#KEY_CLAR, r0l
	beq	.Let_esc:8
	cmp.b	#KEY_A, r0l
	beq	.Let_m1:8
	cmp.b	#KEY_B, r0l
	beq	.Let_p1:8
	cmp.b	#KEY_C, r0l
	beq	.Let_snap:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Let_snap:8
	bra	.Lmk_consume:16

.Let_esc:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	bra	.Llv_beep_ok:16

.Let_m1:
	mov.b	#4, r0l			; op 4 = -1s sec-only wrap
	bra	.Let_nudge:8
.Let_p1:
	mov.b	#5, r0l			; op 5 = +1s sec-only wrap
.Let_nudge:
	mov.b	#3, r0h			; zero_ms | mark_synced
	jsr	@bb_utc_nudge:24
	mov.b	#0xff, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SLOT:24
	bra	.Llv_beep_ok:16

.Let_snap:
	jsr	@smat_sync_slot:24
	bra	.Llv_beep_ok:16

; ---------------------------------------------------------------------------
; _smat_turn (beacon-bus turn_slots[1], 0x59034)
; ---------------------------------------------------------------------------
_smat_turn:
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r1
	cmp.w	#SMAT_RAM_MAGIC, r1
	bne	.Ltn_pass:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r1l
	beq	.Ltn_pass:16

	cmp.b	#SMAT_ST_ARMED, r1l
	beq	.Ltn_armed:8
	mov.b	#SMAT_N_INT, r0l
	jsr	@smat_request_stop:24
	mov.b	#1, r0l
	rts

.Ltn_armed:
	and.b	#4, r0h			; dir: 0=CW, 4=CCW
	mov.b	r0h, r1l
	mov.b	@smat_ram+SMAT_OFF_UI_MODE:24, r2l
	beq	.Ltn_live_band:8
	cmp.b	#SMAT_UI_SET_MENU, r2l
	beq	.Ltn_set:8
	cmp.b	#SMAT_UI_EDIT_CALL, r2l
	beq	.Ltn_char:8
	cmp.b	#SMAT_UI_EDIT_CODE, r2l
	beq	.Ltn_char:8
	; UI_EDIT_TIME: +-1s sec-only wrap
	mov.b	#5, r0l
	mov.b	r1l, r1l
	beq	.Ltn_tgo:8
	mov.b	#4, r0l
.Ltn_tgo:
	sub.b	r0h, r0h
	jsr	@bb_utc_nudge:24
	mov.b	#1, r0l
	rts

.Ltn_live_band:
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0l
	mov.b	#SMAT_BAND_COUNT, r0h
	jsr	@bb_ui_step_wrap:24
	jsr	@smat_select_band:24
	mov.b	#1, r0l
	rts

.Ltn_set:
	mov.b	@smat_ram+SMAT_OFF_SET_IDX:24, r0l
	mov.b	#SET_COUNT, r0h
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @smat_ram+SMAT_OFF_SET_IDX:24
	mov.b	#1, r0l
	rts

.Ltn_char:
	mov.b	@smat_ram+SMAT_OFF_EDIT_POS:24, r0l
	mov.b	r1l, r0h
	jsr	@bb_edit_step_char37:24
	mov.b	#1, r0l
	rts

.Ltn_pass:
	sub.b	r0l, r0l
	rts
