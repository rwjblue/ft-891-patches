; Beacon Bus slot 0 display handler (0x59010) for WSPR-2 cockpit & Setup UI.
; Uses beacon-bus shared 0x20 operating-frame display helpers.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/wspr-beacon/wspr_defs.inc"
	.text
	.align 2

	.global _wspr_display
	.global wspr_calc_sec_to_tx

	.equ SUB_TEXT_LINE,  42
	.equ LEFT_BADGES,    57
	.equ TOAST_LINE1,    125
	.equ TOAST_LINE2,    139

; ---------------------------------------------------------------------------
; wspr_calc_sec_to_tx -> r0 = seconds remaining until next even-min :01 (0..999)
; Preserves er3-er6. Clobbers er0-er2.
; ---------------------------------------------------------------------------
wspr_calc_sec_to_tx:
	jsr	@bb_utc_get:24		; r1l = utc_m, r1h = utc_s
	mov.b	r1l, r2l		; save utc_m
	sub.w	r0, r0
	btst	#0, r2l
	beq	.Lcst_even:8
	mov.w	#60, r0
.Lcst_even:
	mov.b	r1h, r1l
	extu.w	r1
	add.w	r1, r0			; r0 = cycle_s (0..119)
	cmp.w	#0, r0
	bne	.Lcst_not0:8
	mov.w	#1, r0
	bra	.Lcst_add_slots:8
.Lcst_not0:
	cmp.w	#1, r0
	bne	.Lcst_sub:8
	mov.b	@wspr_ram+WSPR_OFF_TX_MIN:24, r2h
	cmp.b	r2h, r2l
	beq	.Lcst_sub:8
	sub.w	r0, r0
	bra	.Lcst_add_slots:8
.Lcst_sub:
	mov.w	#121, r1
	sub.w	r0, r1
	mov.w	r1, r0
.Lcst_add_slots:
	mov.b	@wspr_ram+WSPR_OFF_SLOT_REM:24, r1l
	beq	.Lcst_clamp:8
	mov.b	#120, r1h
	mulxu.b	r1h, r1
	add.w	r1, r0
.Lcst_clamp:
	cmp.w	#999, r0
	bls	.Lcst_ret:8
	mov.w	#999, r0
.Lcst_ret:
	rts

; ---------------------------------------------------------------------------
; _wspr_display (beacon-bus display_slots[0], 0x59010)
;   Input: er1 = 0x20 frame base. Preserves er4-er6 and SP.
; ---------------------------------------------------------------------------
_wspr_display:
	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r0
	cmp.w	#WSPR_RAM_MAGIC, r0
	bne	.Ld_done:16

	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_IDLE, r0l
	beq	.Ld_check_notice:16

	cmp.b	#WSPR_ST_TX_WAIT, r0l
	beq	.Ld_chk_swr_yield:8
	cmp.b	#WSPR_ST_TX_MOD, r0l
	bne	.Ld_active_draw:8
.Ld_chk_swr_yield:
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x50, r0l
	bne	.Ld_done:16

.Ld_active_draw:
	bsr	.Ld_draw_badges:16
	bsr	.Ld_draw_softkeys:16

	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_ARMED, r0l
	beq	.Ld_armed:16
	cmp.b	#WSPR_ST_TUNING, r0l
	beq	.Ld_tuning:16
	cmp.b	#WSPR_ST_TX_DRAIN, r0l
	beq	.Ld_drain:16

	; --- TX_WAIT / TX_MOD: Page 4 bar "TX 1:47 004/162" ---
	mov.l	#wspr_sub_tx, er0
	bsr	.Ld_copy_sub15:16

	mov.l	er1, @-er7
	sub.b	r0l, r0l		; bb_sym_io get -> r0l = sym_idx
	jsr	@bb_sym_io:24
	mov.l	@er7+, er1
	mov.b	r0l, r2l		; save sym_idx

	mov.b	#162, r0l
	cmp.b	#162, r2l
	blo	.Ld_tx_sub:8
	sub.b	r0l, r0l
	bra	.Ld_tx_sec0:8
.Ld_tx_sub:
	sub.b	r2l, r0l
.Ld_tx_sec0:
	mov.w	r2, @-er7		; save sym_idx
	extu.w	r0
	mov.w	#683, r2
	mulxu.w	r2, er0
	mov.w	#1000, r2
	divxu.w	r2, er0
	sub.w	e0, e0
	mov.w	#60, r2
	divxu.w	r2, er0
	add.b	#'0', r0l
	mov.b	r0l, @(SUB_TEXT_LINE+3:16, er1)
	mov.w	e0, r0
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+5, er3
	jsr	@bb_disp_fmt2:24

	; Format 3-digit symbol index (000..162) at SUB_TEXT_LINE+8..+10
	mov.w	@er7+, r2
	sub.w	r0, r0
	mov.b	r2l, r0l
	mov.b	#100, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	mov.b	r0l, @(SUB_TEXT_LINE+8:16, er1)
	mov.b	r0h, r0l
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+9, er3
	jsr	@bb_disp_fmt2:24

	mov.b	#1, r0l			; enable sub + CW_LINE_FLAG
	jmp	@bb_disp_enable_sub:24

.Ld_tuning:
	mov.l	er1, @-er7
	sub.b	r0l, r0l		; bb_tune_info -> r0l=kind, r0h=last_swr
	jsr	@bb_tune_info:24
	mov.l	@er7+, er1
	mov.w	r0, @-er7
	and.b	#0x03, r0l
	cmp.b	#1, r0l
	beq	.Ld_tun_fc50:8
	mov.l	#wspr_sub_tune_atu, er0
	bsr	.Ld_copy_sub15:16
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+7, er3
	bsr	.Ld_copy_band3:16
	mov.w	@er7+, r0
	cmp.b	#99, r0h
	bhi	.Ld_tun_en:8
	mov.b	r0h, r0l
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+11, er3
	jsr	@bb_disp_fmt_swr:24
	bra	.Ld_tun_en:8
.Ld_tun_fc50:
	adds	#2, er7
	mov.l	#wspr_sub_tune_fc50, er0
	bsr	.Ld_copy_sub15:16
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+11, er3
	bsr	.Ld_copy_band3:16
.Ld_tun_en:
	mov.b	#1, r0l
	jmp	@bb_disp_enable_sub:24

.Ld_drain:
	mov.l	#wspr_sub_end, er0
	bsr	.Ld_copy_sub15:16
	sub.b	r0l, r0l
	jmp	@bb_disp_enable_sub:24

; --- STATE_ARMED ---
.Ld_armed:
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	bne	.Ld_ui_editors:16

	mov.b	@wspr_ram+WSPR_OFF_NOTICE_TICKS:24, r0l
	beq	.Ld_armed_live:8
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_CODE:24, r0l
	cmp.b	#WSPR_N_SYNC, r0l
	bne	.Ld_arm_n_swr:8
	jsr	@bb_disp_open_dlg:24
	bsr	.Ld_fmt_id_line1:16
	mov.l	#wspr_t2_synced, er0
	bra	.Ld_copy_t2:16
.Ld_arm_n_swr:
	cmp.b	#WSPR_N_BAND_SWR, r0l
	beq	.Ld_fmt_band_swr:16
	cmp.b	#WSPR_N_TUNE_OK, r0l
	beq	.Ld_fmt_tune_ok:16
	cmp.b	#WSPR_N_TUNE_BAD, r0l
	beq	.Ld_fmt_tune_bad:16

.Ld_armed_live:
	mov.l	er1, @-er7
	mov.l	er3, @-er7
	jsr	@bb_utc_get:24
	mov.l	@er7+, er3
	mov.l	@er7+, er1
	mov.b	r0l, r0l
	bne	.Ld_countdown:8
	jsr	@bb_disp_open_dlg:24
	bsr	.Ld_fmt_id_line1:16
	mov.l	#wspr_t2_tap_sync, er0
	bra	.Ld_copy_t2:16

.Ld_countdown:
	mov.l	#wspr_sub_wait, er0
	bsr	.Ld_copy_sub15:16

	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r2l
	cmp.b	#3, r2l
	blo	.Ld_cd_time:8
	cmp.b	#6, r2l
	bhi	.Ld_cd_time:8
	mov.l	#wspr_ram+WSPR_OFF_DISP_GRID, er0
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE, er3
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24

.Ld_cd_time:
	mov.l	er1, @-er7
	bsr	wspr_calc_sec_to_tx:16
	mov.l	@er7+, er1
	sub.w	e0, e0
	mov.w	#60, r2
	divxu.w	r2, er0
	cmp.w	#9, r0
	bls	.Ld_m1:8
	mov.w	#9, r0
	mov.w	#59, e0
.Ld_m1:
	add.b	#'0', r0l
	mov.b	r0l, @(SUB_TEXT_LINE+11:16, er1)
	mov.w	e0, r0
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+13, er3
	jsr	@bb_disp_fmt2:24
	sub.b	r0l, r0l
	jmp	@bb_disp_enable_sub:24

; --- On-radio [SET] menu & editors ---
.Ld_ui_editors:
	cmp.b	#WSPR_UI_SET_MENU, r0l
	beq	.Ld_ed_setmenu:16
	cmp.b	#WSPR_UI_EDIT_CALL, r0l
	beq	.Ld_ed_call:16
	cmp.b	#WSPR_UI_EDIT_GRID, r0l
	beq	.Ld_ed_grid:16
	cmp.b	#WSPR_UI_EDIT_BANDS, r0l
	beq	.Ld_ed_bands:16
	; UI_EDIT_TIME: shared beacon-bus dialog (er0=0 -> EVEN/ODD line 2!)
	sub.l	er0, er0
	jmp	@bb_disp_edit_time:24

.Ld_ed_setmenu:
	jsr	@bb_disp_open_dlg:24
	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	cmp.b	#9, r0l
	blo	.Ld_sm_ok:8
	sub.b	r0l, r0l
.Ld_sm_ok:
	mov.b	#14, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#wspr_set_titles, er0
	bsr	.Ld_copy_t1:16

	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	cmp.b	#0, r0l
	beq	.Ld_sm_v_mode:16
	cmp.b	#1, r0l
	beq	.Ld_sm_v_bands:16
	cmp.b	#2, r0l
	beq	.Ld_sm_v_call:16
	cmp.b	#3, r0l
	beq	.Ld_sm_v_grid:16
	cmp.b	#4, r0l
	beq	.Ld_sm_v_time:16
	cmp.b	#5, r0l
	beq	.Ld_sm_v_tune:16
	cmp.b	#6, r0l
	beq	.Ld_sm_v_pwr:16
	cmp.b	#7, r0l
	beq	.Ld_sm_v_duty:16
	mov.b	@wspr_ram+WSPR_OFF_CFG_HOP:24, r0l
	mov.l	#wspr_set_hop_vals, er2
	bra	.Ld_sm_lut14:16

.Ld_sm_v_mode:
	mov.b	@wspr_ram+WSPR_OFF_CFG_BANDS:24, r0l
	mov.l	#wspr_set_mode_vals, er2
	bra	.Ld_sm_lut14:16

.Ld_sm_v_bands:
	mov.l	#wspr_set_bands_val, er0
	bsr	.Ld_copy_t2:16
	mov.l	er1, @-er7
	mov.w	@wspr_ram+WSPR_OFF_CFG_MASK:24, r0
	jsr	@_wspr_popcount11:24
	mov.l	@er7+, er1
	mov.b	#10, r2l
	sub.b	r0h, r0h
	divxu.b	r2l, r0
	cmp.b	#0, r0l
	beq	.Ld_sm_b1:8
	add.b	#'0', r0l
	mov.b	r0l, @(TOAST_LINE2+6:16, er1)
.Ld_sm_b1:
	add.b	#'0', r0h
	mov.b	r0h, @(TOAST_LINE2+7:16, er1)
	rts

.Ld_sm_v_call:
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Ld_sm_unset:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er0
	mov.b	#6, r2l
	bra	.Ld_sm_cpn:8
.Ld_sm_v_grid:
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Ld_sm_unset:8
	mov.l	#wspr_ram+WSPR_OFF_GRID, er0
	mov.b	#4, r2l
.Ld_sm_cpn:
	mov.l	er1, er3
	add.l	#TOAST_LINE2+2, er3
	jmp	@bb_disp_copy:24
.Ld_sm_unset:
	mov.l	#wspr_set_unset, er0
	bra	.Ld_copy_t2:16

.Ld_sm_v_time:
	mov.l	#wspr_set_time_tpl, er0
	bsr	.Ld_copy_t2:16
	mov.l	er1, er3
	add.l	#TOAST_LINE2+4, er3
	jmp	@bb_disp_fmt_hms:24

.Ld_sm_v_tune:
	mov.b	@wspr_ram+WSPR_OFF_CFG_TUNE:24, r0l
	mov.l	#wspr_set_tune_vals, er2
	bra	.Ld_sm_lut14:8
.Ld_sm_v_pwr:
	mov.b	@wspr_ram+WSPR_OFF_CFG_PWR:24, r0l
	mov.l	#wspr_set_pwr_vals, er2
	bra	.Ld_sm_lut14:8
.Ld_sm_v_duty:
	mov.b	@wspr_ram+WSPR_OFF_CFG_DUTY:24, r0l
	mov.l	#wspr_set_duty_vals, er2
.Ld_sm_lut14:
	mov.b	#14, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	er2, er0
	bra	.Ld_copy_t2:16

.Ld_ed_call:
	mov.l	#wspr_ed_call_lbl, er0
	mov.b	#0, r2l
	mov.b	#6, r2h
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r3l
	jmp	@bb_disp_edit_caret:24

.Ld_ed_grid:
	mov.l	#wspr_ed_grid_lbl, er0
	mov.b	#6, r2l
	mov.b	#4, r2h
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r3l
	jmp	@bb_disp_edit_caret:24

.Ld_ed_bands:
	jsr	@bb_disp_open_dlg:24
	mov.l	#wspr_ed_bands_t1, er0
	bsr	.Ld_copy_t1:16
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1+5, er3
	bsr	.Ld_copy_band3:16

	mov.b	@wspr_ram+WSPR_OFF_EDIT_LEGAL:24, r0l
	bne	.Ld_eb_chk_mask:8
	mov.l	#wspr_str_oob, er0
	bra	.Ld_eb_st3:8
.Ld_eb_chk_mask:
	mov.l	er1, @-er7
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@_wspr_band_bit:24
	mov.l	@er7+, er1
	mov.w	@wspr_ram+WSPR_OFF_EDIT_MASK:24, r2
	and.w	r2, r0
	beq	.Ld_eb_off:8
	mov.l	#wspr_str_on, er0
	bra	.Ld_eb_st3:8
.Ld_eb_off:
	mov.l	#wspr_str_off, er0
.Ld_eb_st3:
	mov.l	er1, er3
	add.l	#TOAST_LINE1+10, er3
	mov.b	#3, r2l
	jsr	@bb_disp_copy:24

	mov.l	#wspr_ed_bands_t2, er0
	bsr	.Ld_copy_t2:16
	mov.l	er1, @-er7
	mov.w	@wspr_ram+WSPR_OFF_EDIT_MASK:24, r0
	jsr	@_wspr_popcount11:24
	mov.l	@er7+, er1
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	cmp.b	#0, r0l
	beq	.Ld_eb_c1:8
	add.b	#'0', r0l
	mov.b	r0l, @(TOAST_LINE2+8:16, er1)
.Ld_eb_c1:
	add.b	#'0', r0h
	mov.b	r0h, @(TOAST_LINE2+9:16, er1)
	rts

; --- Notice dialogs (IDLE or ARMED) ---
.Ld_check_notice:
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_TICKS:24, r0l
	beq	.Ld_done:16
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_CODE:24, r0l
	beq	.Ld_done:16
	cmp.b	#WSPR_N_BAND_SWR, r0l
	beq	.Ld_fmt_band_swr:8
	cmp.b	#WSPR_N_TUNE_OK, r0l
	beq	.Ld_fmt_tune_ok:8
	cmp.b	#WSPR_N_TUNE_BAD, r0l
	beq	.Ld_fmt_tune_bad:16
	cmp.b	#11, r0l
	bhi	.Ld_done:16
	cmp.b	#10, r0l
	blo	.Ld_nt_18:8
	dec.b	r0l
.Ld_nt_18:
	dec.b	r0l
	mov.b	#28, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#wspr_notice_lines, er0
	mov.l	er0, @-er7
	jsr	@bb_disp_open_dlg:24
	mov.l	@er7+, er0
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	mov.b	#28, r2l
	jmp	@bb_disp_copy:24

.Ld_fmt_band_swr:
	jsr	@bb_disp_open_dlg:24
	mov.l	#wspr_t1_band_swr, er0
	bsr	.Ld_copy_t1:16
	mov.b	@wspr_ram+WSPR_OFF_SWR_BAND:24, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	bsr	.Ld_copy_band3:16
	mov.l	#wspr_t2_band_swr, er0
	bra	.Ld_copy_t2:16

.Ld_fmt_tune_ok:
	jsr	@bb_disp_open_dlg:24
	mov.l	#wspr_t1_tune_ok, er0
	bsr	.Ld_copy_t1:16
	mov.b	@wspr_ram+WSPR_OFF_TUNE_BAND:24, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	bsr	.Ld_copy_band3:16
	mov.l	er1, @-er7
	sub.b	r0l, r0l
	jsr	@bb_tune_info:24
	mov.l	@er7+, er1
	cmp.b	#99, r0h
	bhi	.Ld_fto_l2:8
	mov.b	r0h, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1+8, er3
	jsr	@bb_disp_fmt_swr:24
	mov.b	#' ', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#'O', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
	mov.b	#'K', r0l
	mov.b	r0l, @(TOAST_LINE1+13:16, er1)
.Ld_fto_l2:
	mov.l	#wspr_t2_tune_ok, er0
	bra	.Ld_copy_t2:16

.Ld_fmt_tune_bad:
	jsr	@bb_disp_open_dlg:24
	mov.l	#wspr_t1_tune_bad, er0
	bsr	.Ld_copy_t1:16
	mov.b	@wspr_ram+WSPR_OFF_TUNE_BAND:24, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	bsr	.Ld_copy_band3:16
	mov.l	er1, @-er7
	sub.b	r0l, r0l
	jsr	@bb_tune_info:24
	mov.l	@er7+, er1
	cmp.b	#99, r0h
	bhi	.Ld_ftb_l2:8
	mov.b	r0h, r0l
	mov.w	r0, @-er7
	mov.l	#wspr_str_swr_sp, er0
	mov.l	er1, er3
	add.l	#TOAST_LINE1+4, er3
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24
	mov.w	@er7+, r0
	jsr	@bb_disp_fmt_swr:24
	mov.b	#'!', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
.Ld_ftb_l2:
	mov.l	#wspr_t2_tune_bad, er0
	bra	.Ld_copy_t2:16

.Ld_done:
	rts

; --- Helper: .Ld_fmt_id_line1 ---
.Ld_fmt_id_line1:
	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r2l
	cmp.b	#3, r2l
	blo	.Lfi_fallback:16
	cmp.b	#6, r2l
	bhi	.Lfi_fallback:16
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er0
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	jsr	@bb_disp_copy:24

	mov.l	er1, er3
	add.l	#TOAST_LINE1+6, er3
	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r0l
	cmp.b	#6, r0l
	bne	.Lfi_g:8
	adds	#1, er3
.Lfi_g:
	mov.l	#wspr_ram+WSPR_OFF_DISP_GRID, er0
	mov.b	#4, r2l
	jsr	@bb_disp_copy:24

	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r0l
	cmp.b	#6, r0l
	beq	.Lfi_ret:8
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	bne	.Lfi_hop:8
	mov.l	#wspr_str_1bd, er0
	mov.l	er1, er3
	add.l	#TOAST_LINE1+11, er3
	mov.b	#3, r2l
	jmp	@bb_disp_copy:24
.Lfi_hop:
	mov.l	er1, @-er7
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	jsr	@_wspr_popcount11:24
	mov.l	@er7+, er1
	cmp.b	#9, r0l
	bls	.Lfi_h1:8
	mov.l	#wspr_str_10b, er0
	mov.l	er1, er3
	add.l	#TOAST_LINE1+11, er3
	mov.b	#3, r2l
	jmp	@bb_disp_copy:24
.Lfi_h1:
	add.b	#'0', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#'B', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
.Lfi_ret:
	rts
.Lfi_fallback:
	mov.l	#wspr_t1_default, er0
	bra	.Ld_copy_t1:16

; --- Helper: .Ld_draw_badges ---
.Ld_draw_badges:
	mov.l	er1, er3
	add.l	#LEFT_BADGES, er3
	mov.l	#wspr_bdg_wsp, er0
	bsr	.Ld_cp4:16

	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_WAIT, r0l
	beq	.Ldb_tx:8
	cmp.b	#WSPR_ST_TX_MOD, r0l
	beq	.Ldb_tx:8
	cmp.b	#WSPR_ST_TUNING, r0l
	beq	.Ldb_tun:8
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	bne	.Ldb_set:8
	mov.l	er1, @-er7
	mov.l	er3, @-er7
	jsr	@bb_utc_get:24
	mov.l	@er7+, er3
	mov.l	@er7+, er1
	mov.b	r0l, r0l
	beq	.Ldb_syn:8
	mov.l	#wspr_bdg_rx, er0
	bra	.Ldb_l1_cp:8
.Ldb_tx:
	mov.l	#wspr_bdg_tx, er0
	bra	.Ldb_l1_cp:8
.Ldb_tun:
	mov.l	#wspr_bdg_tun, er0
	bra	.Ldb_l1_cp:8
.Ldb_set:
	mov.l	#wspr_bdg_set, er0
	bra	.Ldb_l1_cp:8
.Ldb_syn:
	mov.l	#wspr_bdg_syn, er0
.Ldb_l1_cp:
	bsr	.Ld_cp4:16

	mov.l	#wspr_bdg_5w, er0
	mov.b	@wspr_ram+WSPR_OFF_EFF_PWR:24, r2l
	cmp.b	#10, r2l
	blo	.Ldb_l2_cp:8
	mov.l	#wspr_bdg_10w, er0
.Ldb_l2_cp:
	bsr	.Ld_cp4:16

	sub.l	er0, er0
	mov.b	@wspr_ram+WSPR_OFF_CFG_DUTY:24, r0l
	cmp.b	#5, r0l
	bls	.Ldb_duty_ok:8
	mov.b	#1, r0l
.Ldb_duty_ok:
	shll.w	r0
	shll.w	r0
	add.l	#wspr_bdg_duty, er0
	bsr	.Ld_cp4:16

	mov.w	@wspr_ram+WSPR_OFF_SKIP_MASK:24, r0
	bne	.Ldb_l4_skip:8
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	beq	.Ldb_l4_1bd:8
	mov.l	er1, @-er7
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	jsr	@_wspr_popcount11:24
	mov.l	@er7+, er1
	cmp.b	#10, r0l
	bhs	.Ldb_l4_10b:8
	mov.b	#0xa0, r2l
	mov.b	r2l, @er3+
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#'B', r0l
	mov.b	r0l, @er3+
	mov.b	#' ', r0l
	mov.b	r0l, @er3+
	rts
.Ldb_l4_10b:
	mov.b	#0x80, r2l
	mov.b	r2l, @er3+
	mov.b	#'1', r2l
	mov.b	r2l, @er3+
	add.b	#('0' - 10), r0l
	mov.b	r0l, @er3+
	mov.b	#'B', r2l
	mov.b	r2l, @er3+
	rts
.Ldb_l4_1bd:
	mov.l	#wspr_bdg_1bd, er0
	bra	.Ld_cp4:16
.Ldb_l4_skip:
	mov.l	er1, @-er7
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	jsr	@_wspr_popcount11:24
	mov.l	@er7+, er1
	cmp.b	#9, r0l
	bls	.Ldb_s1:8
	mov.b	#9, r0l
.Ldb_s1:
	mov.b	#0xc0, r2l
	mov.b	r2l, @er3+
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#'/', r2l
	mov.b	r2l, @er3+
	mov.b	@wspr_ram+WSPR_OFF_INIT_COUNT:24, r0l
	cmp.b	#9, r0l
	bls	.Ldb_s2:8
	mov.b	#9, r0l
.Ldb_s2:
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	rts

; --- Helper: .Ld_draw_softkeys ---
.Ld_draw_softkeys:
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_ARMED, r0l
	bne	.Lds_tx:8
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	cmp.b	#WSPR_UI_LIVE, r0l
	beq	.Lds_live:8
	cmp.b	#WSPR_UI_SET_MENU, r0l
	beq	.Lds_set:8
	cmp.b	#WSPR_UI_EDIT_BANDS, r0l
	beq	.Lds_bands:8
	cmp.b	#WSPR_UI_EDIT_TIME, r0l
	beq	.Lds_time:8
	mov.l	#wspr_sk_callgrid, er0
	jmp	@bb_disp_set_sk24:24
.Lds_set:
	mov.l	#wspr_sk_setmenu, er0
	jmp	@bb_disp_set_sk24:24
.Lds_bands:
	mov.l	#wspr_sk_bands, er0
	jmp	@bb_disp_set_sk24:24
.Lds_time:
	mov.l	#wspr_sk_time, er0
	jmp	@bb_disp_set_sk24:24
.Lds_live:
	mov.l	er1, @-er7
	mov.l	er3, @-er7
	jsr	@bb_utc_get:24
	mov.l	@er7+, er3
	mov.l	@er7+, er1
	mov.b	r0l, r0l
	beq	.Lds_unsync:8
	mov.l	#wspr_sk_live_synced, er0
	bra	.Lds_go:8
.Lds_unsync:
	mov.l	#wspr_sk_live_unsync, er0
	bra	.Lds_go:8
.Lds_tx:
	mov.l	#wspr_sk_tx, er0
.Lds_go:
	jmp	@bb_disp_set_sk24:24

; --- Thin wrappers over beacon-bus copy helpers ---
.Ld_copy_band3:
	cmp.b	#11, r0l
	blo	.Lcb_ok:8
	sub.b	r0l, r0l
.Lcb_ok:
	extu.w	r0
	extu.l	er0
	shll.w	r0
	shll.w	r0
	add.l	#wspr_band_tags, er0
	mov.b	#3, r2l
	jmp	@bb_disp_copy:24

.Ld_cp4:
	mov.b	#4, r2l
	jmp	@bb_disp_copy:24

.Ld_copy_sub15:
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE, er3
	mov.b	#15, r2l
	jmp	@bb_disp_copy:24

.Ld_copy_t1:
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	mov.b	#14, r2l
	jmp	@bb_disp_copy:24

.Ld_copy_t2:
	mov.l	er1, er3
	add.l	#TOAST_LINE2, er3
	mov.b	#14, r2l
	jmp	@bb_disp_copy:24

	.section .rodata
	.align 2
wspr_sub_tx:        .ascii "TX 0:00 000/162"
wspr_sub_end:       .ascii "WSPR TX END    "
wspr_sub_wait:      .ascii "---- TX IN 0:00"
wspr_sub_tune_atu:  .ascii "TUNING 00M ... "
wspr_sub_tune_fc50: .ascii "FC-50 TUNE 00M "

wspr_t1_default:    .ascii "WSPR BEACON   "
wspr_t1_band_swr:   .ascii "00M HI-SWR!   "
wspr_t1_tune_ok:    .ascii "00M SWR OK    "
wspr_t1_tune_bad:   .ascii "00M HI-SWR!   "
wspr_t2_tap_sync:   .ascii "SYNC EVEN :00 "
wspr_t2_synced:     .ascii "SYNCED EVEN:00"
wspr_t2_band_swr:   .ascii "SKIP TO NEXT  "
wspr_t2_tune_ok:    .ascii "READY FOR WSPR"
wspr_t2_tune_bad:   .ascii "CHECK ANTENNA "
wspr_str_oob:       .ascii "OOB"
wspr_str_on:        .ascii "ON "
wspr_str_off:       .ascii "OFF"
wspr_str_swr_sp:    .ascii "SWR "
wspr_str_1bd:       .ascii "1BD"
wspr_str_10b:       .ascii "10B"

wspr_notice_lines:
	.ascii	"WSPR STOPPED  VFO RESTORED  "	; 1: STOP
	.ascii	"WSPR HI-SWR!  TX ABORTED    "	; 2: SWR
	.ascii	"WSPR PLL ERR! TX ABORTED    "	; 3: PLL
	.ascii	"WSPR STOPPED  INTERRUPTED   "	; 4: INT
	.ascii	"WSPR NO CALL! SET VIA [SET] "	; 5: NOID
	.ascii	"WSPR BAD BAND TUNE HAM BAND "	; 6: BAND
	.ascii	"WSPR BEACON   SYNCED EVEN:00"	; 7: SYNC
	.ascii	"WSPR BUSY     CHECK RX/VFO  "	; 8: BUSY
	.ascii	"TX TOT = 1 MINSET 05-10 >=2M"	; 10: TOT
	.ascii	"ATAS: 1-BAND! SET 19-24 CUR "	; 11: ATAS

wspr_set_titles:
	.ascii	"SET 1/9: MODE "
	.ascii	"SET 2/9: BANDS"
	.ascii	"SET 3/9: CALL "
	.ascii	"SET 4/9: GRID "
	.ascii	"SET 5/9: TIME "
	.ascii	"SET 6/9: TUNE "
	.ascii	"SET 7/9: POWER"
	.ascii	"SET 8/9: DUTY "
	.ascii	"SET 9/9: HOP  "

wspr_set_mode_vals:
	.ascii	"  THIS BAND   "
	.ascii	"  40-10 EFHW  "
	.ascii	"  40-10 ALL   "
	.ascii	"  80-10 EFHW  "
	.ascii	"  80-10 ALL   "
	.ascii	"  DAY HF      "
	.ascii	"  NIGHT HF    "
	.ascii	"  CUSTOM      "

wspr_set_tune_vals:
	.ascii	"  OFF         "
	.ascii	"  FC-50 AUTO  "
	.ascii	"  ATU 5W AUTO "
	.ascii	"  ATU 8W AUTO "
	.ascii	"  ATU 10W AUTO"

wspr_set_pwr_vals:
	.ascii	"  5W (37 dBm) "
	.ascii	"  10W (40 dBm)"

wspr_set_duty_vals:
	.ascii	"  20% (1/5)   "
	.ascii	"  25% (1/4)   "
	.ascii	"  33% (1/3)   "
	.ascii	"  50% (1/2)   "
	.ascii	"  100% (5W)   "
	.ascii	"  10% (1/10)  "

wspr_set_hop_vals:
	.ascii	"  SEQ / STOP  "
	.ascii	"  RAND / STOP "
	.ascii	"  SEQ / SKIP  "
	.ascii	"  RAND / SKIP "

wspr_set_bands_val: .ascii "EDIT ( 0 BNDS)"
wspr_set_unset:     .ascii "  (NOT SET)   "
wspr_set_time_tpl:  .ascii "UTC 00:00:00  "
wspr_ed_call_lbl:   .ascii "CALL: "
wspr_ed_grid_lbl:   .ascii "GRID: "
wspr_ed_bands_t1:   .ascii "BAND 00M: OFF "
wspr_ed_bands_t2:   .ascii "ACTIVE:  0/11 "

wspr_bdg_wsp:  .byte 0xc0, 'W', 'S', 'P'
wspr_bdg_tx:   .byte 0xe0, 'T', 'X', ' '
wspr_bdg_syn:  .byte 0x80, 'S', 'Y', 'N'
wspr_bdg_rx:   .byte 0xa0, 'R', 'X', ' '
wspr_bdg_tun:  .byte 0x80, 'T', 'U', 'N'
wspr_bdg_set:  .byte 0x80, 'S', 'E', 'T'
wspr_bdg_5w:   .byte 0xa0, '5', 'W', ' '
wspr_bdg_10w:  .byte 0x80, '1', '0', 'W'
wspr_bdg_1bd:  .byte 0x80, '1', 'B', 'D'

wspr_bdg_duty:
	.byte 0x80, '2', '0', '%'
	.byte 0x80, '2', '5', '%'
	.byte 0x80, '3', '3', '%'
	.byte 0x80, '5', '0', '%'
	.byte 0x80, 'A', 'L', 'L'
	.byte 0x80, '1', '0', '%'

wspr_sk_live_unsync:
	.byte 0x83, ':', '0', '0', ' ', ' '
	.byte 0x03, 'T', 'U', 'N', ' ', ' '
	.byte 0x03, 'S', 'E', 'T', ' ', ' '
	.byte 0x83, 'O', 'F', 'F', ' ', ' '

wspr_sk_live_synced:
	.byte 0x03, ':', '0', '0', ' ', ' '
	.byte 0x03, 'T', 'U', 'N', ' ', ' '
	.byte 0x03, 'S', 'E', 'T', ' ', ' '
	.byte 0x83, 'O', 'F', 'F', ' ', ' '

wspr_sk_tx:
	.byte 0x00, 0, 0, 0, 0, 0
	.byte 0x00, 0, 0, 0, 0, 0
	.byte 0x00, 0, 0, 0, 0, 0
	.byte 0x83, 'O', 'F', 'F', ' ', ' '

wspr_sk_setmenu:
	.byte 0x03, 'P', 'R', 'V', ' ', ' '
	.byte 0x03, 'N', 'X', 'T', ' ', ' '
	.byte 0x03, 'S', 'E', 'L', ' ', ' '
	.byte 0x03, 'E', 'S', 'C', ' ', ' '

wspr_sk_callgrid:
	.byte 0x01, '<', ' ', ' ', ' ', ' '
	.byte 0x01, '>', ' ', ' ', ' ', ' '
	.byte 0x83, 'S', 'A', 'V', ' ', ' '
	.byte 0x03, 'E', 'S', 'C', ' ', ' '

wspr_sk_bands:
	.byte 0x03, 'P', 'R', 'E', ' ', ' '
	.byte 0x03, 'T', 'G', 'L', ' ', ' '
	.byte 0x83, 'S', 'A', 'V', ' ', ' '
	.byte 0x03, 'E', 'S', 'C', ' ', ' '

wspr_sk_time:
	.byte 0x03, '-', '1', 'S', ' ', ' '
	.byte 0x03, '+', '1', 'S', ' ', ' '
	.byte 0x83, ':', '0', '0', ' ', ' '
	.byte 0x03, 'E', 'S', 'C', ' ', ' '
