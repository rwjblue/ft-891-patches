; Beacon Bus slot 0 modal_key (0x59020) and turn (0x59030) handlers for WSPR-2.
; Uses beacon-bus shared editor buffer, char37 stepping, wrap stepping, and UTC nudge.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/wspr-beacon/wspr_defs.inc"
	.text
	.align 2

	.global _wspr_modal_key
	.global _wspr_turn
	.global wspr_ui_enter_first_setup

	.equ KEY_MULTI, 0
	.equ KEY_A,     2
	.equ KEY_B,     3
	.equ KEY_CLAR,  4
	.equ KEY_C,     5

wspr_ui_enter_first_setup:
	bset	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bsr	.Lui_load_edit_buf:8
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	mov.b	#WSPR_UI_EDIT_CALL, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	rts

; Seed beacon-bus edit_buf[0..9] from DISP_CALL/GRID, FRAM, or "      AA00".
.Lui_load_edit_buf:
	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r0l
	cmp.b	#3, r0l
	blo	.Lleb_chk_fram:8
	cmp.b	#6, r0l
	bhi	.Lleb_chk_fram:8
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er2
	bra	.Lleb_load:8
.Lleb_chk_fram:
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Lleb_def:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er2
	bra	.Lleb_load:8
.Lleb_def:
	mov.l	#.Ldef_call_grid, er2
.Lleb_load:
	sub.b	r0l, r0l		; bb_edit_io op 0 = load(len=10, pad=10)
	mov.b	#10, r1l
	mov.b	#10, r1h
	jmp	@bb_edit_io:24

; ---------------------------------------------------------------------------
; _wspr_modal_key (beacon-bus modal_key_slots[0], 0x59020)
; ---------------------------------------------------------------------------
_wspr_modal_key:
	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r1
	cmp.w	#WSPR_RAM_MAGIC, r1
	bne	.Lmk_pass:8

	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r1l
	bne	.Lmk_active:8

	; IDLE: dismiss sticky fault notice on any press
	btst	#1, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	beq	.Lmk_pass:8
	cmp.b	#0, r0h
	bne	.Lmk_pass:8
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_TICKS:24
	bclr	#1, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bset	#0, @key_event_flags:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lmk_pass:
	sub.b	r0l, r0l
	rts

.Lmk_active:
	cmp.b	#WSPR_ST_ARMED, r1l
	beq	.Lmk_armed:8
	cmp.b	#0, r0h
	beq	.Lmk_tx_abort:8
	cmp.b	#3, r0h
	bne	.Lmk_consume:16
.Lmk_tx_abort:
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	bset	#0, @key_event_flags:24
	mov.b	#1, r0l
	rts

.Lmk_armed:
	btst	#0, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	bne	.Lmk_consume:16

	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r1l
	cmp.b	#WSPR_UI_LIVE, r1l
	beq	.Lmk_live:8
	cmp.b	#WSPR_UI_SET_MENU, r1l
	beq	.Lmk_set_menu:16
	cmp.b	#WSPR_UI_EDIT_CALL, r1l
	beq	.Lmk_edit_call:16
	cmp.b	#WSPR_UI_EDIT_GRID, r1l
	beq	.Lmk_edit_grid:16
	cmp.b	#WSPR_UI_EDIT_BANDS, r1l
	beq	.Lmk_edit_bands:16
	cmp.b	#WSPR_UI_EDIT_TIME, r1l
	beq	.Lmk_edit_time:16
	bra	.Lmk_consume:16

; --- UI_LIVE ---
.Lmk_live:
	cmp.b	#KEY_MULTI, r0l
	beq	.Llv_multi:16
	cmp.b	#0, r0h
	bne	.Lmk_consume:16

	cmp.b	#KEY_A, r0l
	beq	.Llv_sync:8
	cmp.b	#KEY_B, r0l
	beq	.Llv_tune:8
	cmp.b	#KEY_C, r0l
	beq	.Llv_set:8
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	bset	#0, @key_event_flags:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Llv_sync:
	jsr	@wspr_do_even_sync:24
	bset	#0, @key_event_flags:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Llv_tune:
	bset	#2, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	bset	#0, @key_event_flags:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Llv_set:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SET_IDX:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_TICKS:24
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	bset	#0, @key_event_flags:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Llv_multi:
	cmp.b	#0, r0h
	beq	.Llvm_press:8
	cmp.b	#1, r0h
	beq	.Llvm_short:8
	cmp.b	#2, r0h
	beq	.Llvm_long:8
	bra	.Lmk_consume:16
.Llvm_press:
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_MULTI_HELD:24
	rts
.Llvm_short:
	mov.b	@wspr_ram+WSPR_OFF_MULTI_HELD:24, r0l
	beq	.Lmk_consume:16
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_MULTI_HELD:24
	jsr	@wspr_do_even_sync:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts
.Llvm_long:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_MULTI_HELD:24
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	bset	#0, @key_event_flags:24
	mov.b	#1, r0l
	rts

; --- UI_SET_MENU (9 rows) ---
.Lmk_set_menu:
	cmp.b	#0, r0h
	bne	.Lmk_consume:16
	bset	#0, @key_event_flags:24
	cmp.b	#KEY_A, r0l
	beq	.Lsm_prev:8
	cmp.b	#KEY_B, r0l
	beq	.Lsm_next:8
	cmp.b	#KEY_C, r0l
	beq	.Lsm_act:16
	cmp.b	#KEY_MULTI, r0l
	beq	.Lsm_act:16
	cmp.b	#KEY_CLAR, r0l
	beq	.Lsm_back:8
	bra	.Lmk_consume:16

.Lsm_prev:
	mov.b	#1, r1l
	bra	.Lsm_step:8
.Lsm_next:
	sub.b	r1l, r1l
.Lsm_step:
	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	mov.b	#9, r0h
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_SET_IDX:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsm_back:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsm_act:
	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	cmp.b	#0, r0l
	beq	.Lsma_mode:8
	cmp.b	#1, r0l
	beq	.Lsma_bands:16
	cmp.b	#2, r0l
	beq	.Lsma_call:16
	cmp.b	#3, r0l
	beq	.Lsma_grid:16
	cmp.b	#4, r0l
	beq	.Lsma_time:16
	cmp.b	#5, r0l
	beq	.Lsma_tune:16
	cmp.b	#6, r0l
	beq	.Lsma_pwr:16
	cmp.b	#7, r0l
	beq	.Lsma_duty:16
	; row 8: HOP
	mov.b	@wspr_ram+WSPR_OFF_CFG_HOP:24, r0l
	inc.b	r0l
	and.b	#0x03, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_HOP:24
	jsr	@wspr_save_fram:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_mode:
	mov.b	@tuner_select:24, r0l
	and.b	#0x07, r0l
	cmp.b	#2, r0l
	bne	.Lsma_m_inc:8
	jsr	@beep_error_tone:24
	mov.b	#1, r0l
	rts
.Lsma_m_inc:
	mov.b	@wspr_ram+WSPR_OFF_CFG_BANDS:24, r0l
	inc.b	r0l
	and.b	#0x07, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_BANDS:24
	jsr	@wspr_save_fram:24
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	jsr	@wspr_rebuild_run_mask:24
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r1l
	mov.b	#1, r0l
	jsr	@wspr_tune_next_band:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_bands:
	mov.w	@wspr_ram+WSPR_OFF_CFG_MASK:24, r0
	and.w	#0x07ff, r0
	bne	.Lsma_b_ok:8
	mov.w	#WSPR_DEFAULT_MASK, r0
.Lsma_b_ok:
	mov.w	r0, @wspr_ram+WSPR_OFF_EDIT_MASK:24
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	sub.b	r1l, r1l
	mov.b	r1l, @wspr_ram+WSPR_OFF_EDIT_PRST:24
	bset	#2, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	mov.b	#WSPR_UI_EDIT_BANDS, r1l
	mov.b	r1l, @wspr_ram+WSPR_OFF_UI_MODE:24
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@wspr_check_band_legal:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_LEGAL:24
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@wspr_preview_band_freq:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_call:
	bsr	.Lui_load_edit_buf:16
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	mov.b	#WSPR_UI_EDIT_CALL, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_grid:
	bclr	#3, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bsr	.Lui_load_edit_buf:16
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	mov.b	#WSPR_UI_EDIT_GRID, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_time:
	mov.b	#WSPR_UI_EDIT_TIME, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_tune:
	mov.b	@wspr_ram+WSPR_OFF_CFG_TUNE:24, r0l
	mov.b	#5, r0h
	sub.b	r1l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_TUNE:24
	jsr	@wspr_save_fram:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_pwr:
	mov.b	@wspr_ram+WSPR_OFF_CFG_PWR:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_PWR:24
	jsr	@wspr_recalc_eff_pwr:24
	jsr	@wspr_save_fram:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_duty:
	mov.b	@wspr_ram+WSPR_OFF_CFG_DUTY:24, r0l
	mov.b	#6, r0h
	sub.b	r1l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_DUTY:24
	jsr	@wspr_recalc_eff_pwr:24
	jsr	@wspr_save_fram:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

; --- UI_EDIT_CALL ---
.Lmk_edit_call:
	cmp.b	#0, r0h
	bne	.Lmk_consume:16
	bset	#0, @key_event_flags:24
	cmp.b	#KEY_A, r0l
	beq	.Lec_left:8
	cmp.b	#KEY_B, r0l
	beq	.Lec_right:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Lec_right:8
	cmp.b	#KEY_C, r0l
	beq	.Lec_save:16
	cmp.b	#KEY_CLAR, r0l
	beq	.Lec_back:8
	bra	.Lmk_consume:16

.Lec_left:
	mov.b	#1, r1l
	bra	.Lec_step:8
.Lec_right:
	sub.b	r1l, r1l
.Lec_step:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	mov.b	#6, r0h
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lec_back:
	btst	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	beq	.Lec_to_set:8
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts
.Lec_to_set:
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lec_save:
	stm.l	er4-er5, @-er7
	sub.l	#16, er7		; [0..5]=trimmed_raw, [8..13]=norm_out
	mov.b	#5, r0l			; bb_edit_io trim_both_copy(6, dst=er7)
	mov.b	#6, r0h
	mov.l	er7, er2
	jsr	@bb_edit_io:24
	mov.b	r0l, r4l		; r4l = trimmed len
	beq	.Lecs_bad:16

	mov.l	er7, er0
	mov.b	r4l, r1l
	mov.l	er7, er2
	add.l	#8, er2
	jsr	@_wspr_normalize_call:24
	cmp.b	#0, r0l
	beq	.Lecs_bad:16

	mov.l	#wspr_ram+WSPR_OFF_CALL, er3
	mov.b	#6, r2l
	jsr	@bb_disp_spaces:24
	mov.l	er7, er0
	mov.l	#wspr_ram+WSPR_OFF_CALL, er3
	mov.b	r4l, r2l
	jsr	@bb_disp_copy:24
	mov.b	r4l, @wspr_ram+WSPR_OFF_CALL_LEN:24

	btst	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bne	.Lecs_to_grid:8
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Lecs_to_grid:8

	mov.b	@wspr_ram+WSPR_OFF_CFG_IDSRC:24, r0l
	cmp.b	#2, r0l
	bne	.Lecs_save_fram:8
	mov.b	#1, r0l			; copy_out edit_buf[6..9] -> WSPR_OFF_GRID
	mov.b	#6, r0h
	mov.b	#4, r1l
	mov.l	#wspr_ram+WSPR_OFF_GRID, er2
	jsr	@bb_edit_io:24
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_IDSRC:24
.Lecs_save_fram:
	jsr	@wspr_save_fram:24
	bset	#3, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	add.l	#16, er7
	ldm.l	@er7+, er4-er5
	mov.b	#1, r0l
	rts

.Lecs_to_grid:
	bset	#3, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	mov.b	#WSPR_UI_EDIT_GRID, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	add.l	#16, er7
	ldm.l	@er7+, er4-er5
	mov.b	#1, r0l
	rts

.Lecs_bad:
	jsr	@beep_error_tone:24
	add.l	#16, er7
	ldm.l	@er7+, er4-er5
	mov.b	#1, r0l
	rts

; --- UI_EDIT_GRID ---
.Lmk_edit_grid:
	cmp.b	#0, r0h
	bne	.Lmk_consume:16
	bset	#0, @key_event_flags:24
	cmp.b	#KEY_A, r0l
	beq	.Leg_left:8
	cmp.b	#KEY_B, r0l
	beq	.Leg_right:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Leg_right:8
	cmp.b	#KEY_C, r0l
	beq	.Leg_save:16
	cmp.b	#KEY_CLAR, r0l
	beq	.Leg_back:8
	bra	.Lmk_consume:16

.Leg_left:
	mov.b	#1, r1l
	bra	.Leg_step:8
.Leg_right:
	sub.b	r1l, r1l
.Leg_step:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	mov.b	#4, r0h
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Leg_back:
	bclr	#3, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	btst	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	beq	.Leg_to_set:8
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	mov.b	#WSPR_UI_EDIT_CALL, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts
.Leg_to_set:
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Leg_save:
	mov.b	#1, r0l			; bb_edit_io copy_out(off=6, len=4, dst=WSPR_OFF_GRID)
	mov.b	#6, r0h
	mov.b	#4, r1l
	mov.l	#wspr_ram+WSPR_OFF_GRID, er2
	jsr	@bb_edit_io:24

	btst	#3, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	beq	.Legs_chk_src:8
	bclr	#3, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bra	.Legs_chk_len:8
.Legs_chk_src:
	mov.b	@wspr_ram+WSPR_OFF_CFG_IDSRC:24, r0l
	cmp.b	#2, r0l
	beq	.Legs_from_disp:8
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r0l
	cmp.b	#3, r0l
	bhs	.Legs_commit:8
.Legs_from_disp:
	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r0l
	cmp.b	#3, r0l
	blo	.Legs_chk_len:8
	cmp.b	#6, r0l
	bhi	.Legs_chk_len:8
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_LEN:24
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er0
	mov.l	#wspr_ram+WSPR_OFF_CALL, er3
	mov.b	#6, r2l
	jsr	@bb_disp_copy:24
.Legs_chk_len:
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r0l
	cmp.b	#3, r0l
	blo	.Legs_done:8
.Legs_commit:
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_IDSRC:24
	jsr	@wspr_save_fram:24
	bset	#3, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
.Legs_done:
	btst	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	beq	.Legs_to_set:8
	bclr	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts
.Legs_to_set:
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

; --- UI_EDIT_BANDS ---
.Lmk_edit_bands:
	cmp.b	#0, r0h
	bne	.Lmk_consume:16
	bset	#0, @key_event_flags:24
	cmp.b	#KEY_A, r0l
	beq	.Leb_prst:8
	cmp.b	#KEY_B, r0l
	beq	.Leb_togl:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Leb_togl:8
	cmp.b	#KEY_C, r0l
	beq	.Leb_save:16
	cmp.b	#KEY_CLAR, r0l
	beq	.Leb_back:16
	bra	.Lmk_consume:16

.Leb_prst:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_PRST:24, r0l
	inc.b	r0l
	cmp.b	#6, r0l
	bls	.Leb_p_ok:8
	mov.b	#1, r0l
.Leb_p_ok:
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_PRST:24
	sub.l	er2, er2
	mov.b	r0l, r2l
	shll.w	r2
	add.l	#wspr_preset_masks, er2
	mov.w	@er2, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_EDIT_MASK:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Leb_togl:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@wspr_check_band_legal:24
	cmp.b	#0, r0l
	beq	.Leb_err:8
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_EDIT_MASK:24, r1
	xor.w	r0, r1
	beq	.Leb_err:8
	mov.w	r1, @wspr_ram+WSPR_OFF_EDIT_MASK:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts
.Leb_err:
	jsr	@beep_error_tone:24
	mov.b	#1, r0l
	rts

.Leb_save:
	mov.b	@tuner_select:24, r0l
	and.b	#0x07, r0l
	cmp.b	#2, r0l
	bne	.Leb_save_ok:8
	mov.w	@wspr_ram+WSPR_OFF_EDIT_MASK:24, r0
	jsr	@_wspr_popcount11:24
	cmp.b	#1, r0l
	bls	.Leb_save_ok:8
	bclr	#2, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	jsr	@wspr_preview_band_freq:24
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	mov.b	#WSPR_N_ATAS, r0l
	jsr	@wspr_set_sticky_notice:24
	jsr	@beep_error_tone:24
	mov.b	#1, r0l
	rts

.Leb_save_ok:
	mov.w	@wspr_ram+WSPR_OFF_EDIT_MASK:24, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_CFG_MASK:24
	mov.b	#7, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_BANDS:24
	jsr	@wspr_save_fram:24
	bclr	#2, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	jsr	@wspr_rebuild_run_mask:24
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r1l
	mov.b	#1, r0l
	jsr	@wspr_tune_next_band:24
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Leb_back:
	bclr	#2, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	jsr	@wspr_preview_band_freq:24
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

; --- UI_EDIT_TIME ---
.Lmk_edit_time:
	cmp.b	#0, r0h
	bne	.Lmk_consume:16
	bset	#0, @key_event_flags:24
	cmp.b	#KEY_A, r0l
	beq	.Let_m1s:8
	cmp.b	#KEY_B, r0l
	beq	.Let_p1s:8
	cmp.b	#KEY_C, r0l
	beq	.Let_ev00:8
	cmp.b	#KEY_MULTI, r0l
	beq	.Let_p1m:8
	cmp.b	#KEY_CLAR, r0l
	beq	.Let_back:8
	bra	.Lmk_consume:16

.Let_m1s:
	mov.b	#0, r0l
	bra	.Let_nudge:8
.Let_p1s:
	mov.b	#1, r0l
	bra	.Let_nudge:8
.Let_p1m:
	mov.b	#2, r0l
.Let_nudge:
	mov.b	#2, r0h			; mark_synced
	jsr	@bb_utc_nudge:24
	mov.b	#0xff, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_MIN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Let_ev00:
	jsr	@wspr_do_even_sync:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Let_back:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lmk_consume:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; _wspr_turn (beacon-bus turn_slots[0], 0x59030)
; ---------------------------------------------------------------------------
_wspr_turn:
	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r1
	cmp.w	#WSPR_RAM_MAGIC, r1
	bne	.Ltn_pass:8
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r1l
	beq	.Ltn_pass:8
	cmp.b	#WSPR_ST_ARMED, r1l
	beq	.Ltn_armed:8

	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	mov.b	#1, r0l
	rts

.Ltn_pass:
	sub.b	r0l, r0l
	rts

.Ltn_armed:
	mov.b	r0h, r2l
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r1l
	cmp.b	#WSPR_UI_LIVE, r1l
	beq	.Ltn_live:8
	cmp.b	#WSPR_UI_SET_MENU, r1l
	beq	.Ltn_set_menu:16
	cmp.b	#WSPR_UI_EDIT_CALL, r1l
	beq	.Ltn_edit_call:16
	cmp.b	#WSPR_UI_EDIT_GRID, r1l
	beq	.Ltn_edit_grid:16
	cmp.b	#WSPR_UI_EDIT_BANDS, r1l
	beq	.Ltn_edit_bands:16
	cmp.b	#WSPR_UI_EDIT_TIME, r1l
	beq	.Ltn_edit_time:16
	mov.b	#1, r0l
	rts

.Ltn_live:
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	beq	.Ltn_ret1:16
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r1l
	mov.b	#11, r1h
.Ltn_lv_scan:
	mov.b	r1l, r0l
	mov.b	#11, r0h
	mov.w	r1, @-er7
	mov.b	r2l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.w	@er7+, r1
	mov.b	r0l, r1l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r3
	and.w	r3, r0
	bne	.Ltn_lv_hit:8
	dec.b	r1h
	bne	.Ltn_lv_scan:8
	bra	.Ltn_ret1:16
.Ltn_lv_hit:
	mov.b	r1l, r0l
	jsr	@wspr_tune_band_idx:24
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:16

.Ltn_set_menu:
	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	mov.b	#9, r0h
	mov.b	r2l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_SET_IDX:24
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:16

.Ltn_edit_call:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	cmp.b	#6, r0l
	bhs	.Ltn_ret1:16
	mov.b	r2l, r0h
	jsr	@bb_edit_step_char37:24
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:16

.Ltn_edit_grid:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r1h
	cmp.b	#4, r1h
	bhs	.Ltn_ret1:16
	mov.b	r1h, r0h
	add.b	#6, r0h			; edit_buf[6 + pos]
	mov.b	#2, r0l			; bb_edit_io read_byte
	mov.w	r1, @-er7
	mov.w	r2, @-er7
	jsr	@bb_edit_io:24		; r0l = cur char
	mov.w	@er7+, r2
	mov.w	@er7+, r1
	cmp.b	#2, r1h
	bhs	.Ltn_eg_dig:8
	; 'A'..'R' (18 chars)
	add.b	#-'A', r0l
	cmp.b	#18, r0l
	blo	.Ltn_eg_lgo:8
	sub.b	r0l, r0l
.Ltn_eg_lgo:
	mov.b	#18, r0h
	mov.w	r1, @-er7
	mov.b	r2l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.w	@er7+, r1
	add.b	#'A', r0l
	bra	.Ltn_eg_wr:8
.Ltn_eg_dig:
	; '0'..'9' (10 chars)
	add.b	#-'0', r0l
	cmp.b	#10, r0l
	blo	.Ltn_eg_dgo:8
	sub.b	r0l, r0l
.Ltn_eg_dgo:
	mov.b	#10, r0h
	mov.w	r1, @-er7
	mov.b	r2l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.w	@er7+, r1
	add.b	#'0', r0l
.Ltn_eg_wr:
	mov.b	r0l, r1l		; val
	mov.b	r1h, r0h
	add.b	#6, r0h			; pos
	mov.b	#3, r0l			; bb_edit_io write_byte
	jsr	@bb_edit_io:24
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:16

.Ltn_edit_bands:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	mov.b	#11, r0h
	mov.b	r2l, r1l
	jsr	@bb_ui_step_wrap:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	jsr	@wspr_check_band_legal:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_LEGAL:24
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@wspr_preview_band_freq:24
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:8

.Ltn_edit_time:
	mov.b	#2, r0l			; +1m
	mov.b	r2l, r2l
	beq	.Ltn_et_go:8
	mov.b	#3, r0l			; -1m
.Ltn_et_go:
	mov.b	#2, r0h			; mark_synced
	jsr	@bb_utc_nudge:24
	mov.b	#0xff, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_MIN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
	jsr	@beep_key_click:24

.Ltn_ret1:
	mov.b	#1, r0l
	rts

	.section .rodata
.Ldef_call_grid:
	.ascii	"      AA00"
