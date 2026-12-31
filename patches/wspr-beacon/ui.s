; Interactive WSPR-2 front-panel cockpit modal key handler (_wspr_modal_key),
; safe MULTI turn handler (_wspr_turn), and on-radio [SET] editor
; (Mode/Bands/Callsign/Grid/Time/Tune/Power/Duty/Hop).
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

; ---------------------------------------------------------------------------
; wspr_ui_enter_first_setup
;   Called by wspr_try_arm when launched from front panel with no callsign set.
;   Pre-populates EDIT_BUF with spaces + "AA00" default grid and opens CALL edit.
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
wspr_ui_enter_first_setup:
	bset	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bsr	.Lui_load_edit_buf:16
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	mov.b	#WSPR_UI_EDIT_CALL, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	rts

; ---------------------------------------------------------------------------
; Helper: .Lui_load_edit_buf
;   Seeds WSPR_OFF_EDIT_BUF (call[6] + grid[4]) from the active resolved
;   identity (DISP_CALL/DISP_GRID — covers both FRAM and CW CH5), falling
;   back to FRAM or neutral defaults ("      " + "AA00"). Preserves er4-er6.
; ---------------------------------------------------------------------------
.Lui_load_edit_buf:
	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r0l
	cmp.b	#3, r0l
	blo	.Lleb_chk_fram:8
	cmp.b	#6, r0l
	bhi	.Lleb_chk_fram:8
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er2
	bra	.Lleb_copy10:8
.Lleb_chk_fram:
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Lleb_defaults:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er2
.Lleb_copy10:
	mov.l	#wspr_ram+WSPR_OFF_EDIT_BUF, er3
	mov.b	#10, r0h
.Lleb_cp:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lleb_cp:8
	rts
.Lleb_defaults:
	mov.l	#wspr_ram+WSPR_OFF_EDIT_BUF, er3
	mov.b	#' ', r0l
	mov.b	#6, r0h
.Lleb_sp:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lleb_sp:8
	mov.b	#'A', r0l
	mov.b	r0l, @er3+
	mov.b	#'A', r0l
	mov.b	r0l, @er3+
	mov.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#'0', r0l
	mov.b	r0l, @er3+
	rts

; ---------------------------------------------------------------------------
; _wspr_modal_key (Key Bus 1.2+ modal_key_ext[0], 0x58E00, all 6 phases 0..5)
;   Input:  r0l = key_code (0..31), r0h = phase (0=press, 1=short, 2=long,
;           3=multi, 4=repeat, 5=final).
;   Output: r0l = 1 consumed, 0 pass through to stock. Preserves er4-er6.
; ---------------------------------------------------------------------------
_wspr_modal_key:
	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r1
	cmp.w	#WSPR_RAM_MAGIC, r1
	bne	.Lmk_pass:8

	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r1l
	bne	.Lmk_active:8

	; IDLE: if a sticky fault notice is displayed, dismiss it cleanly on any press!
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
	; While TX_WAIT / TX_MOD / TX_DRAIN / TUNING: any press or multi-press aborts immediately!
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
	; Ignore opening key gesture until released
	btst	#0, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	bne	.Lmk_consume:16

	; Dispatch by UI_MODE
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

; --- UI_LIVE (Armed RX wait cockpit) ---
;   [A] SYNC (even :00), [B] TUNE (pre-flight), [C] SET (Setup), [CLAR] STOP
;   MULTI: short-tap = even :00 sync, long-hold = STOP; other keys = STOP
.Lmk_live:
	cmp.b	#KEY_MULTI, r0l
	beq	.Llv_multi:16
	cmp.b	#0, r0h			; handle A/B/C/CLAR/other on press edge
	bne	.Lmk_consume:16

	cmp.b	#KEY_A, r0l
	beq	.Llv_sync:8
	cmp.b	#KEY_B, r0l
	beq	.Llv_tune:8
	cmp.b	#KEY_C, r0l
	beq	.Llv_set:8
	; [CLAR] or any other front-panel key -> clean STOP & VFO restore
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
	; Queue manual pre-flight tune (runs in _wspr_tick once held_keys == 0!)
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
	cmp.b	#0, r0h			; press
	beq	.Llvm_press:8
	cmp.b	#1, r0h			; short_release
	beq	.Llvm_short:8
	cmp.b	#2, r0h			; long_hold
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

; --- UI_SET_MENU (9-row on-radio Setup menu) ---
;   [A] PREV, [B] NEXT, [C]/MULTI-tap EDIT/CYCLE, [CLAR] BACK
.Lmk_set_menu:
	cmp.b	#0, r0h			; act on press edge
	bne	.Lmk_consume:16
	bset	#0, @key_event_flags:24
	cmp.b	#KEY_A, r0l
	beq	.Lsm_prev:8
	cmp.b	#KEY_B, r0l
	beq	.Lsm_next:16
	cmp.b	#KEY_C, r0l
	beq	.Lsm_act:16
	cmp.b	#KEY_MULTI, r0l
	beq	.Lsm_act:16
	cmp.b	#KEY_CLAR, r0l
	beq	.Lsm_back:16
	bra	.Lmk_consume:16

.Lsm_prev:
	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	bne	.Lsm_dec:8
	mov.b	#9, r0l
.Lsm_dec:
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SET_IDX:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsm_next:
	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	inc.b	r0l
	cmp.b	#9, r0l
	blo	.Lsm_st:8
	sub.b	r0l, r0l
.Lsm_st:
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
	; row 8: HOP policy (0..3)
	mov.b	@wspr_ram+WSPR_OFF_CFG_HOP:24, r0l
	inc.b	r0l
	and.b	#0x03, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_HOP:24
	jsr	@wspr_save_fram:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lsma_mode:
	; Cycle Menu 19-24 WSPR BANDS (0..7), rebuild RUN_MASK & tune!
	; If ATAS selected (16-15 == 2), keep locked to 0 (CURRENT)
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
	; Enter UI_EDIT_BANDS (11-band checkbox editor with live freq preview)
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
	inc.b	r0l
	cmp.b	#5, r0l
	blo	.Lsma_t_st:8
	sub.b	r0l, r0l
.Lsma_t_st:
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
	inc.b	r0l
	cmp.b	#6, r0l
	blo	.Lsma_d_st:8
	sub.b	r0l, r0l
.Lsma_d_st:
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_DUTY:24
	jsr	@wspr_recalc_eff_pwr:24
	jsr	@wspr_save_fram:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

; --- UI_EDIT_CALL (6-char callsign editor) ---
;   [A] <, [B]/MULTI >, [C] SAVE, [CLAR] BACK; MULTI turn = cycle char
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
	beq	.Lec_back:16
	bra	.Lmk_consume:16

.Lec_left:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	bne	.Lec_dec:8
	mov.b	#6, r0l
.Lec_dec:
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Lec_right:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	inc.b	r0l
	cmp.b	#6, r0l
	blo	.Lec_st:8
	sub.b	r0l, r0l
.Lec_st:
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
	; Compact EDIT_BUF[0..5] skipping leading/trailing spaces into stack tmp[0..5]
	stm.l	er4-er6, @-er7
	sub.l	#16, er7		; [0..5]=raw_call, [8..13]=norm_out
	mov.l	#wspr_ram+WSPR_OFF_EDIT_BUF, er4
	mov.b	#6, r6l			; keep length in r6l (never alias er4!)
	; Skip leading spaces
.Lecs_lead:
	mov.b	r6l, r6l
	beq	.Lecs_bad:16
	mov.b	@er4, r0l
	cmp.b	#' ', r0l
	bne	.Lecs_trim:8
	adds	#1, er4
	dec.b	r6l
	bra	.Lecs_lead:8
.Lecs_trim:
	; Trim trailing spaces
	mov.l	er4, er5
	sub.l	er0, er0
	mov.b	r6l, r0l
	add.l	er0, er5
.Lecs_trloop:
	mov.b	r6l, r6l
	beq	.Lecs_bad:16
	subs	#1, er5
	mov.b	@er5, r0l
	cmp.b	#' ', r0l
	bne	.Lecs_validate:8
	dec.b	r6l
	bra	.Lecs_trloop:8

.Lecs_validate:
	; Validate raw callsign [er4, len=r6l] via _wspr_normalize_call
	mov.l	er4, er0
	mov.b	r6l, r1l
	mov.l	er7, er2
	add.l	#8, er2
	jsr	@_wspr_normalize_call:24
	cmp.b	#0, r0l
	beq	.Lecs_bad:16

	; Valid callsign! Commit space-padded callsign to WSPR_OFF_CALL + CALL_LEN
	mov.l	#wspr_ram+WSPR_OFF_CALL, er3
	mov.b	#' ', r0l
	mov.b	#6, r0h
.Lecs_pad:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lecs_pad:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er3
	mov.b	r6l, r0h
.Lecs_cp:
	mov.b	@er4+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lecs_cp:8
	mov.b	r6l, @wspr_ram+WSPR_OFF_CALL_LEN:24

	; First-time setup OR no valid grid yet -> advance straight to UI_EDIT_GRID!
	btst	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bne	.Lecs_to_grid:8
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Lecs_to_grid:8

	; Already have valid grid: if editing callsign while CW CH5 was active,
	; preserve the active CH5 grid too and switch IDSRC to AUTO so edit applies.
	mov.b	@wspr_ram+WSPR_OFF_CFG_IDSRC:24, r0l
	cmp.b	#2, r0l
	bne	.Lecs_save_fram:8
	mov.l	#wspr_ram+WSPR_OFF_EDIT_BUF+6, er2
	mov.l	#wspr_ram+WSPR_OFF_GRID, er3
	mov.b	#4, r0h
.Lecs_cpg:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lecs_cpg:8
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_IDSRC:24
.Lecs_save_fram:
	jsr	@wspr_save_fram:24
	bset	#3, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	jsr	@beep_key_click:24
	add.l	#16, er7
	ldm.l	@er7+, er4-er6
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
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Lecs_bad:
	jsr	@beep_error_tone:24
	add.l	#16, er7
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

; --- UI_EDIT_GRID (4-char Maidenhead grid editor, A-R / 0-9 constrained!) ---
;   [A] <, [B]/MULTI >, [C] SAVE, [CLAR] BACK; MULTI turn = cycle constrained char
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
	beq	.Leg_back:16
	bra	.Lmk_consume:16

.Leg_left:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	bne	.Leg_dec:8
	mov.b	#4, r0l
.Leg_dec:
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Leg_right:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	inc.b	r0l
	and.b	#0x03, r0l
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
	; Copy 4-char grid from EDIT_BUF+6..+9 into WSPR_OFF_GRID
	mov.l	#wspr_ram+WSPR_OFF_EDIT_BUF+6, er2
	mov.l	#wspr_ram+WSPR_OFF_GRID, er3
	mov.b	#4, r0h
.Legs_cp:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Legs_cp:8
	; If we just arrived from .Lec_save (EDIT_FLAGS bit 3), preserve the newly
	; entered callsign in WSPR_OFF_CALL! Otherwise, if FRAM CALL_LEN isn't set
	; yet or CW CH5 is active (IDSRC == 2), preserve resolved DISP_CALL/CLEN.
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
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er2
	mov.l	#wspr_ram+WSPR_OFF_CALL, er3
	mov.b	#6, r0h
.Legs_cpc:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Legs_cpc:8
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
	; First-time setup -> land directly in UI_LIVE ready to sync EVEN :00!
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

; --- UI_EDIT_BANDS (11-band on-radio checkbox editor) ---
;   [A] PRST (cycle starter templates), [B]/MULTI TOGL, [C] SAVE, [CLAR] BACK
;   MULTI turn = scroll 160m..6m with live WSPR dial preview on giant LCD!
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
	; Cycle built-in presets 1..6 into EDIT_MASK as a starter template!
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
	; Refuse toggling region-blocked bands (e.g. 60m on stock US) or clearing last band!
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@wspr_check_band_legal:24
	cmp.b	#0, r0l
	beq	.Leb_err:8
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_EDIT_MASK:24, r1
	xor.w	r0, r1
	beq	.Leb_err:8		; never allow 0 bands selected!
	mov.w	r1, @wspr_ram+WSPR_OFF_EDIT_MASK:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts
.Leb_err:
	jsr	@beep_error_tone:24
	mov.b	#1, r0l
	rts

.Leb_save:
	; Guard ATAS-120A (16-15 == 2): reject multi-band masks before persisting!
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
	; Commit custom mask to FRAM, set BANDS=CUSTOM, rebuild run mask & tune
	mov.w	@wspr_ram+WSPR_OFF_EDIT_MASK:24, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_CFG_MASK:24
	mov.b	#7, r0l			; CUSTOM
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

; --- UI_EDIT_TIME (Live UTC clock verify, ±1s nudge, +1m even/odd flip, EV00 snap) ---
;   [A] -1S, [B] +1S, [C] EV00 (snap even :00), MULTI +1M flip, [CLAR] BACK
.Lmk_edit_time:
	cmp.b	#0, r0h
	bne	.Lmk_consume:16
	bset	#0, @key_event_flags:24
	cmp.b	#KEY_A, r0l
	beq	.Let_m1s:8
	cmp.b	#KEY_B, r0l
	beq	.Let_p1s:8
	cmp.b	#KEY_C, r0l
	beq	.Let_ev00:16
	cmp.b	#KEY_MULTI, r0l
	beq	.Let_p1m:16
	cmp.b	#KEY_CLAR, r0l
	beq	.Let_back:16
	bra	.Lmk_consume:16

.Let_m1s:
	mov.b	@wspr_ram+WSPR_OFF_UTC_S:24, r0l
	bne	.Let_m1s_dec:8
	mov.b	#59, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_S:24
	bsr	.Lui_dec_min:16
	bra	.Let_done:8
.Let_m1s_dec:
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_S:24
	bra	.Let_done:8

.Let_p1s:
	mov.b	@wspr_ram+WSPR_OFF_UTC_S:24, r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Let_p1s_st:8
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_S:24
	bsr	.Lui_inc_min:16
	bra	.Let_done:8
.Let_p1s_st:
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_S:24
	bra	.Let_done:8

.Let_p1m:
	bsr	.Lui_inc_min:16
	bra	.Let_done:8

.Let_ev00:
	jsr	@wspr_do_even_sync:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

.Let_done:
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SYNCED:24
	mov.b	#0xff, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_MIN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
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

; Minute increment / decrement helpers (wrap 0..59 and 0..23 hours)
.Lui_inc_min:
	mov.b	@wspr_ram+WSPR_OFF_UTC_M:24, r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Luim_st:8
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_M:24
	mov.b	@wspr_ram+WSPR_OFF_UTC_H:24, r0l
	inc.b	r0l
	cmp.b	#24, r0l
	blo	.Luih_st:8
	sub.b	r0l, r0l
.Luih_st:
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_H:24
	rts
.Luim_st:
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_M:24
	rts

.Lui_dec_min:
	mov.b	@wspr_ram+WSPR_OFF_UTC_M:24, r0l
	bne	.Luid_m:8
	mov.b	#59, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_M:24
	mov.b	@wspr_ram+WSPR_OFF_UTC_H:24, r0l
	bne	.Luid_h:8
	mov.b	#24, r0l
.Luid_h:
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_H:24
	rts
.Luid_m:
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UTC_M:24
	rts

; ---------------------------------------------------------------------------
; _wspr_turn (Key Bus turn[4], 0x402D0)
;   Input:  r0l = raw step magnitude, r0h = 0 forward (CW) / 4 reverse (CCW)
;   Output: r0l = 1 consumed, 0 pass through to stock. Preserves er4-er6.
;   NOTE: While ARMED on RX, turning MULTI NEVER aborts WSPR!
;         - In UI_LIVE: steps through active hop bands (or safe no-op in 1-band).
;         - In UI_SET_MENU / editors: scrolls rows, characters, bands, or minutes!
;         - During TX / TUNING: still aborts immediately for safety!
; ---------------------------------------------------------------------------
_wspr_turn:
	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r1
	cmp.w	#WSPR_RAM_MAGIC, r1
	bne	.Ltn_pass:8
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r1l
	beq	.Ltn_pass:8
	cmp.b	#WSPR_ST_ARMED, r1l
	beq	.Ltn_armed:8

	; Active TX / TUNING: turn MULTI aborts immediately!
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	mov.b	#1, r0l
	rts

.Ltn_pass:
	sub.b	r0l, r0l
	rts

.Ltn_armed:
	mov.b	r0h, r2l		; save dir: 0=CW, 4=CCW
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r1l
	cmp.b	#WSPR_UI_LIVE, r1l
	beq	.Ltn_live:8
	cmp.b	#WSPR_UI_SET_MENU, r1l
	beq	.Ltn_set_menu:8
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
	; Safe MULTI turn in UI_LIVE: if hopping, step to next/prev band in RUN_MASK
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	beq	.Ltn_ret1:16		; 1-band mode: safe no-op!
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r1l
	mov.b	#11, r1h
.Ltn_lv_scan:
	mov.b	r2l, r2l
	bne	.Ltn_lv_ccw:8
	inc.b	r1l
	cmp.b	#11, r1l
	blo	.Ltn_lv_chk:8
	sub.b	r1l, r1l
	bra	.Ltn_lv_chk:8
.Ltn_lv_ccw:
	mov.b	r1l, r1l
	bne	.Ltn_lv_dec:8
	mov.b	#11, r1l
.Ltn_lv_dec:
	dec.b	r1l
.Ltn_lv_chk:
	mov.b	r1l, r0l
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
	mov.b	r2l, r2l
	bne	.Ltn_sm_ccw:8
	inc.b	r0l
	cmp.b	#9, r0l
	blo	.Ltn_sm_st:8
	sub.b	r0l, r0l
	bra	.Ltn_sm_st:8
.Ltn_sm_ccw:
	mov.b	r0l, r0l
	bne	.Ltn_sm_dec:8
	mov.b	#9, r0l
.Ltn_sm_dec:
	dec.b	r0l
.Ltn_sm_st:
	mov.b	r0l, @wspr_ram+WSPR_OFF_SET_IDX:24
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:16

.Ltn_edit_call:
	; Cycle EDIT_BUF[EDIT_POS] through 37-char table: ' ', 'A'..'Z', '0'..'9'
	sub.l	er3, er3
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r3l
	cmp.b	#6, r3l
	bhs	.Ltn_ret1:16
	add.l	#wspr_ram+WSPR_OFF_EDIT_BUF, er3
	mov.b	@er3, r0l
	; Map current ASCII char to index 0..36 in wspr_call_chars
	mov.l	#wspr_call_chars, er1
	sub.b	r0h, r0h
.Ltn_ec_find:
	mov.b	@er1+, r3l
	cmp.b	r0l, r3l
	beq	.Ltn_ec_found:8
	inc.b	r0h
	cmp.b	#37, r0h
	blo	.Ltn_ec_find:8
	sub.b	r0h, r0h
.Ltn_ec_found:
	mov.b	r2l, r2l
	bne	.Ltn_ec_ccw:8
	inc.b	r0h
	cmp.b	#37, r0h
	blo	.Ltn_ec_wr:8
	sub.b	r0h, r0h
	bra	.Ltn_ec_wr:8
.Ltn_ec_ccw:
	mov.b	r0h, r0h
	bne	.Ltn_ec_dec:8
	mov.b	#37, r0h
.Ltn_ec_dec:
	dec.b	r0h
.Ltn_ec_wr:
	sub.l	er1, er1
	mov.b	r0h, r1l
	add.l	#wspr_call_chars, er1
	mov.b	@er1, r0l
	sub.l	er3, er3
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r3l
	add.l	#wspr_ram+WSPR_OFF_EDIT_BUF, er3
	mov.b	r0l, @er3
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:16

.Ltn_edit_grid:
	; Constrained Maidenhead: pos 0..1 -> 'A'..'R', pos 2..3 -> '0'..'9'
	sub.l	er3, er3
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r3l
	cmp.b	#4, r3l
	bhs	.Ltn_ret1:16
	mov.b	r3l, r1h		; save pos
	add.l	#wspr_ram+WSPR_OFF_EDIT_BUF+6, er3
	mov.b	@er3, r0l
	cmp.b	#2, r1h
	bhs	.Ltn_eg_dig:8
	; 'A'..'R'
	mov.b	r2l, r2l
	bne	.Ltn_eg_lccw:8
	inc.b	r0l
	cmp.b	#'R', r0l
	bls	.Ltn_eg_st:8
	mov.b	#'A', r0l
	bra	.Ltn_eg_st:8
.Ltn_eg_lccw:
	cmp.b	#'A', r0l
	bhi	.Ltn_eg_ldec:8
	mov.b	#'R', r0l
	bra	.Ltn_eg_st:8
.Ltn_eg_ldec:
	dec.b	r0l
	bra	.Ltn_eg_st:8
.Ltn_eg_dig:
	; '0'..'9'
	mov.b	r2l, r2l
	bne	.Ltn_eg_dccw:8
	inc.b	r0l
	cmp.b	#'9', r0l
	bls	.Ltn_eg_st:8
	mov.b	#'0', r0l
	bra	.Ltn_eg_st:8
.Ltn_eg_dccw:
	cmp.b	#'0', r0l
	bhi	.Ltn_eg_ddec:8
	mov.b	#'9', r0l
	bra	.Ltn_eg_st:8
.Ltn_eg_ddec:
	dec.b	r0l
.Ltn_eg_st:
	mov.b	r0l, @er3
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:16

.Ltn_edit_bands:
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	mov.b	r2l, r2l
	bne	.Ltn_eb_ccw:8
	inc.b	r0l
	cmp.b	#11, r0l
	blo	.Ltn_eb_st:8
	sub.b	r0l, r0l
	bra	.Ltn_eb_st:8
.Ltn_eb_ccw:
	mov.b	r0l, r0l
	bne	.Ltn_eb_dec:8
	mov.b	#11, r0l
.Ltn_eb_dec:
	dec.b	r0l
.Ltn_eb_st:
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_POS:24
	jsr	@wspr_check_band_legal:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_LEGAL:24
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@wspr_preview_band_freq:24
	jsr	@beep_key_click:24
	bra	.Ltn_ret1:8

.Ltn_edit_time:
	mov.b	r2l, r2l
	bne	.Ltn_et_ccw:8
	bsr	.Lui_inc_min:16
	bra	.Ltn_et_ok:8
.Ltn_et_ccw:
	bsr	.Lui_dec_min:16
.Ltn_et_ok:
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SYNCED:24
	mov.b	#0xff, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_MIN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
	jsr	@beep_key_click:24

.Ltn_ret1:
	mov.b	#1, r0l
	rts

	.section .rodata
	.align 2
wspr_call_chars:
	.ascii	" ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
