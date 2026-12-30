; Display Bus slot 7 (0x4431C): full-screen MAIN-only WSPR cockpit & Setup UI.
; Unobstructed giant USB dial (RX) / RF carrier (TX), clean left badges, active
; bottom softkeys ([SYNC] [TUNE] [SET] [STOP]), meter-blanked lower 2x14 dialogs
; (zero clipped S-meter artifacts!), and operator-first Page 4 telemetry.
;
; Original clean-room H8SX assembly (MIT).
;
; ER1 points one byte before the 0x20 PANEL payload (payload offset k = @(k+1, er1)):
;   OP_FLAGS        = +8    (bit 0=2-line center toast, bit 3=lower pos)
;   METER_MODE      = +13   (payload[12]: 0x00=NONE, blanks meter behind dialog!)
;   METER_VALUE     = +14   (payload[13]: bar value)
;   SUB_FREQ_FLAGS  = +37   (bit 0=15-char op_sub_text_line)
;   SUB_TEXT_LINE   = +42   (15 ASCII bytes)
;   LEFT_BADGES     = +57   (5 x 4 B: [flags, c0, c1, c2])
;   SOFTKEYS        = +101  (4 x 6 B: [attr, c0..c4])
;   TOAST_LINE1     = +125  (14 ASCII bytes)
;   TOAST_LINE2     = +139  (14 ASCII bytes)
;   CW_LINE_FLAG    = +173  (payload byte 172 bit 0: active Page-4 line on TX)
	.h8300sx
	.include "patches/wspr-beacon/wspr_defs.inc"
	.text
	.align 2

	.global _wspr_display
	.global wspr_calc_sec_to_tx

	.equ OP_FLAGS,       8
	.equ METER_MODE,     13
	.equ METER_VALUE,    14
	.equ SUB_FREQ_FLAGS, 37
	.equ SUB_TEXT_LINE,  42
	.equ LEFT_BADGES,    57
	.equ SOFTKEYS,       101
	.equ TOAST_LINE1,    125
	.equ TOAST_LINE2,    139
	.equ CW_LINE_FLAG,   173

; ---------------------------------------------------------------------------
; wspr_calc_sec_to_tx: computes seconds remaining until next scheduled even-min
;   :01 TX start (0..999) in r0. Clobbers er0, er1.
; ---------------------------------------------------------------------------
wspr_calc_sec_to_tx:
	sub.w	r0, r0
	mov.b	@wspr_ram+WSPR_OFF_UTC_M:24, r1l
	btst	#0, r1l
	beq	.Lcst_even:8
	mov.w	#60, r0
.Lcst_even:
	sub.w	r1, r1
	mov.b	@wspr_ram+WSPR_OFF_UTC_S:24, r1l
	add.w	r1, r0			; r0 = cycle_s (0..119)

	cmp.w	#0, r0
	bne	.Lcst_not0:8
	mov.w	#1, r0
	bra	.Lcst_add_slots:8
.Lcst_not0:
	cmp.w	#1, r0
	bne	.Lcst_sub:8
	mov.b	@wspr_ram+WSPR_OFF_UTC_M:24, r1l
	mov.b	@wspr_ram+WSPR_OFF_TX_MIN:24, r1h
	cmp.b	r1h, r1l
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
; _wspr_display (Display Bus slot 7, 0x4431C)
;   Preserves er4-er6 and SP. Clobbers er0-er3.
; ---------------------------------------------------------------------------
_wspr_display:
	mov.b	@(OP_FLAGS:16, er1), r0l
	and.b	#0x67, r0l
	bne	.Ld_done:16

	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r0
	cmp.w	#WSPR_RAM_MAGIC, r0
	bne	.Ld_done:16

	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_IDLE, r0l
	beq	.Ld_check_notice:16

	; Yield to stock HI-SWR overlay only during active TX_MOD/TX_WAIT (not TUNING/IDLE notice)
	cmp.b	#WSPR_ST_TX_WAIT, r0l
	beq	.Ld_chk_swr_yield:8
	cmp.b	#WSPR_ST_TX_MOD, r0l
	bne	.Ld_active_draw:8
.Ld_chk_swr_yield:
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x50, r0l
	bne	.Ld_done:16

.Ld_active_draw:
	; 1. Dedicated left badge column (L0..L4) + context-aware softkeys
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
	mov.l	#wspr_sub_tx, er2
	bsr	.Ld_copy_sub15:16

	; Compute remaining seconds = ((162 - sym_idx) * 683) / 1000 -> M:SS at +3..+6
	mov.b	#162, r0l
	mov.b	@wspr_ram+WSPR_OFF_SYM_IDX:24, r2l
	cmp.b	#162, r2l
	blo	.Ld_tx_sub:8
	sub.b	r0l, r0l
	bra	.Ld_tx_sec0:8
.Ld_tx_sub:
	sub.b	r2l, r0l
.Ld_tx_sec0:
	extu.w	r0
	mov.w	#683, r2
	mulxu.w	r2, er0			; er0 = remaining ms (0..110646)
	mov.w	#1000, r2
	divxu.w	r2, er0			; r0 = remaining sec (0..110)
	sub.w	e0, e0
	mov.w	#60, r2
	divxu.w	r2, er0			; r0 = min (0..1), e0 = sec (0..59)
	add.b	#'0', r0l
	mov.b	r0l, @(SUB_TEXT_LINE+3:16, er1)
	mov.w	e0, r0
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @(SUB_TEXT_LINE+5:16, er1)
	mov.b	r0h, @(SUB_TEXT_LINE+6:16, er1)

	; Format 3-digit symbol index (000..162) at SUB_TEXT_LINE+8..+10
	sub.w	r0, r0
	mov.b	@wspr_ram+WSPR_OFF_SYM_IDX:24, r0l
	mov.b	#100, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	mov.b	r0l, @(SUB_TEXT_LINE+8:16, er1)
	mov.b	r0h, r0l
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @(SUB_TEXT_LINE+9:16, er1)
	mov.b	r0h, @(SUB_TEXT_LINE+10:16, er1)

	; Advertise active Page-4 line in byte 172 bit 0 for dual-tx-meter PANEL 1.2+
	mov.b	@(CW_LINE_FLAG:16, er1), r0l
	or.b	#1, r0l
	mov.b	r0l, @(CW_LINE_FLAG:16, er1)
	bra	.Ld_enable_sub:16

.Ld_tuning:
	; Page 4 bar: "TUNING 40M 1.3 " or "FC-50 TUNE 40M "
	mov.b	@wspr_ram+WSPR_OFF_TUNE_KIND:24, r0l
	and.b	#0x03, r0l
	cmp.b	#1, r0l
	beq	.Ld_tun_fc50:8
	mov.l	#wspr_sub_tune_atu, er2	; "TUNING 00M ... "
	bsr	.Ld_copy_sub15:16
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+7, er3
	bsr	.Ld_copy_band3:16
	mov.b	@wspr_ram+WSPR_OFF_LAST_SWR:24, r0l
	cmp.b	#99, r0l
	bhi	.Ld_tun_en:8
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+11, er3
	bsr	.Ld_fmt_swr3:16
	bra	.Ld_tun_en:8
.Ld_tun_fc50:
	mov.l	#wspr_sub_tune_fc50, er2 ; "FC-50 TUNE 00M "
	bsr	.Ld_copy_sub15:16
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE+11, er3
	bsr	.Ld_copy_band3:16
.Ld_tun_en:
	mov.b	@(CW_LINE_FLAG:16, er1), r0l
	or.b	#1, r0l
	mov.b	r0l, @(CW_LINE_FLAG:16, er1)
	bra	.Ld_enable_sub:16

.Ld_drain:
	mov.l	#wspr_sub_end, er2
	bsr	.Ld_copy_sub15:16
	bra	.Ld_enable_sub:16

; --- STATE_ARMED (Either interactive [SET]/editor OR live RX cockpit) ---
.Ld_armed:
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	bne	.Ld_ui_editors:16

	; Check brief armed notices (SYNC, BAND_SWR, TUNE_OK, TUNE_BAD)
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_TICKS:24, r0l
	beq	.Ld_armed_live:8
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_CODE:24, r0l
	cmp.b	#WSPR_N_SYNC, r0l
	bne	.Ld_arm_n_swr:8
	bsr	.Ld_fmt_id_line1:16
	mov.l	#wspr_t2_synced, er2
	bsr	.Ld_copy_t2:16
	bra	.Ld_enable_toast2:16
.Ld_arm_n_swr:
	cmp.b	#WSPR_N_BAND_SWR, r0l
	beq	.Ld_fmt_band_swr:16
	cmp.b	#WSPR_N_TUNE_OK, r0l
	beq	.Ld_fmt_tune_ok:16
	cmp.b	#WSPR_N_TUNE_BAD, r0l
	beq	.Ld_fmt_tune_bad:16

.Ld_armed_live:
	mov.b	@wspr_ram+WSPR_OFF_SYNCED:24, r0l
	bne	.Ld_countdown:8
	; Unsynced: clear meter-blanked dialog showing CALL GRID MODE + "SYNC EVEN :00 "
	bsr	.Ld_fmt_id_line1:16
	mov.l	#wspr_t2_tap_sync, er2
	bsr	.Ld_copy_t2:16
	bra	.Ld_enable_toast2:16

.Ld_countdown:
	; Synced RX wait: live S-meter unobstructed + clear 15-char Page 4 bar:
	;   "<GRID4> TX IN M:SS" (e.g. "FN41 TX IN 0:45") — always shows grid!
	mov.l	#wspr_sub_wait, er2	; "---- TX IN 0:00"
	bsr	.Ld_copy_sub15:16

	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r2l
	cmp.b	#3, r2l
	blo	.Ld_cd_time:8
	cmp.b	#6, r2l
	bhi	.Ld_cd_time:8
	mov.l	#wspr_ram+WSPR_OFF_DISP_GRID, er2
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE, er3
	mov.b	#4, r0h
.Ld_cd_cpgrid:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Ld_cd_cpgrid:8

.Ld_cd_time:
	; Format M:SS at SUB_TEXT_LINE+11..+14
	mov.l	er1, @-er7
	bsr	wspr_calc_sec_to_tx:16	; r0 = 0..999 s
	mov.l	@er7+, er1
	sub.w	e0, e0
	mov.w	#60, r2
	divxu.w	r2, er0			; r0 = min, e0 = sec
	cmp.w	#9, r0
	bls	.Ld_m1:8
	mov.w	#9, r0
	mov.w	#59, e0
.Ld_m1:
	add.b	#'0', r0l
	mov.b	r0l, @(SUB_TEXT_LINE+11:16, er1)
	mov.w	e0, r0
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @(SUB_TEXT_LINE+13:16, er1)
	mov.b	r0h, @(SUB_TEXT_LINE+14:16, er1)

.Ld_enable_sub:
	mov.b	@(SUB_FREQ_FLAGS:16, er1), r0l
	and.b	#0xfd, r0l		; clear alpha-tag bit 1
	or.b	#1, r0l			; enable 15-char op_sub_text_line
	mov.b	r0l, @(SUB_FREQ_FLAGS:16, er1)
	rts

; ---------------------------------------------------------------------------
; On-radio [SET] menu & interactive editors (lower 2x14 meter-blanked dialog!)
; ---------------------------------------------------------------------------
.Ld_ui_editors:
	cmp.b	#WSPR_UI_SET_MENU, r0l
	beq	.Ld_ed_setmenu:16
	cmp.b	#WSPR_UI_EDIT_CALL, r0l
	beq	.Ld_ed_call:16
	cmp.b	#WSPR_UI_EDIT_GRID, r0l
	beq	.Ld_ed_grid:16
	cmp.b	#WSPR_UI_EDIT_BANDS, r0l
	beq	.Ld_ed_bands:16
	bra	.Ld_ed_time:16

; --- UI_SET_MENU (9 rows: MODE, BANDS, CALL, GRID, TIME, TUNE, POWER, DUTY, HOP) ---
.Ld_ed_setmenu:
	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	cmp.b	#9, r0l
	blo	.Ld_sm_ok:8
	sub.b	r0l, r0l
.Ld_sm_ok:
	; Line 1 from 14-byte title table
	mov.b	#14, r0h
	mulxu.b	r0h, r0
	sub.l	er2, er2
	mov.w	r0, r2
	add.l	#wspr_set_titles, er2
	bsr	.Ld_copy_t1:16
	bsr	.Ld_clr_t2:16

	; Line 2: current value for active SET_IDX
	mov.b	@wspr_ram+WSPR_OFF_SET_IDX:24, r0l
	cmp.b	#0, r0l
	beq	.Ld_sm_v_mode:8
	cmp.b	#1, r0l
	beq	.Ld_sm_v_bands:8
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
	; row 8: HOP
	mov.b	@wspr_ram+WSPR_OFF_CFG_HOP:24, r0l
	mov.l	#wspr_set_hop_vals, er2
	bra	.Ld_sm_lut14:16

.Ld_sm_v_mode:
	mov.b	@wspr_ram+WSPR_OFF_CFG_BANDS:24, r0l
	mov.l	#wspr_set_mode_vals, er2
	bra	.Ld_sm_lut14:16

.Ld_sm_v_bands:
	; Show "EDIT (n BANDS)" using popcount(CFG_MASK)
	mov.l	#wspr_set_bands_val, er2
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
	bra	.Ld_enable_toast2:16

.Ld_sm_v_call:
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Ld_sm_unset:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er2
	mov.l	er1, er3
	add.l	#TOAST_LINE2+2, er3
	mov.b	#6, r0h
	bra	.Ld_sm_cpn:8
.Ld_sm_v_grid:
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Ld_sm_unset:8
	mov.l	#wspr_ram+WSPR_OFF_GRID, er2
	mov.l	er1, er3
	add.l	#TOAST_LINE2+2, er3
	mov.b	#4, r0h
.Ld_sm_cpn:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Ld_sm_cpn:8
	bra	.Ld_enable_toast2:16
.Ld_sm_unset:
	mov.l	#wspr_set_unset, er2
	bsr	.Ld_copy_t2:16
	bra	.Ld_enable_toast2:16

.Ld_sm_v_time:
	; Show live "UTC HH:MM:SS  "
	mov.l	#wspr_set_time_tpl, er2
	bsr	.Ld_copy_t2:16
	mov.l	er1, er3
	add.l	#TOAST_LINE2+4, er3
	bsr	.Ld_fmt_hms:16
	bra	.Ld_enable_toast2:16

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
	sub.l	er3, er3
	mov.w	r0, r3
	add.l	er3, er2
	bsr	.Ld_copy_t2:16
	bra	.Ld_enable_toast2:16

; --- UI_EDIT_CALL ---
;   Line 1: "CALL: N1RWJ   " (EDIT_BUF[0..5] at col +6..+11)
;   Line 2: "      ^       " (caret '^' under active EDIT_POS)
.Ld_ed_call:
	mov.l	#wspr_ed_call_t1, er2
	bsr	.Ld_copy_t1:16
	mov.l	#wspr_ram+WSPR_OFF_EDIT_BUF, er2
	mov.l	er1, er3
	add.l	#TOAST_LINE1+6, er3
	mov.b	#6, r0h
.Ld_ec_cp:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Ld_ec_cp:8
	bsr	.Ld_clr_t2:16
	sub.l	er3, er3
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r3l
	cmp.b	#6, r3l
	blo	.Ld_ec_cur:8
	sub.b	r3l, r3l
.Ld_ec_cur:
	add.l	er1, er3
	mov.b	#'^', r0l
	mov.b	r0l, @(TOAST_LINE2+6:16, er3)
	bra	.Ld_enable_toast2:16

; --- UI_EDIT_GRID ---
;   Line 1: "GRID: FN41    " (EDIT_BUF[6..9] at col +6..+9)
;   Line 2: "      ^ (A-R) " or "        ^ 0-9 "
.Ld_ed_grid:
	mov.l	#wspr_ed_grid_t1, er2
	bsr	.Ld_copy_t1:16
	mov.l	#wspr_ram+WSPR_OFF_EDIT_BUF+6, er2
	mov.l	er1, er3
	add.l	#TOAST_LINE1+6, er3
	mov.b	#4, r0h
.Ld_eg_cp:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Ld_eg_cp:8
	bsr	.Ld_clr_t2:16
	sub.l	er3, er3
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r3l
	and.b	#0x03, r3l
	add.l	er1, er3
	mov.b	#'^', r0l
	mov.b	r0l, @(TOAST_LINE2+6:16, er3)
	bra	.Ld_enable_toast2:16

; --- UI_EDIT_BANDS ---
;   Line 1: "BAND 40M: ON  " (or "OFF" / "OOB")
;   Line 2: "ACTIVE:  4/11 "
.Ld_ed_bands:
	mov.l	#wspr_ed_bands_t1, er2
	bsr	.Ld_copy_t1:16
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1+5, er3
	bsr	.Ld_copy_band3:16

	; Show "OOB" (Out Of Band) if band fails TX band check, else "ON " / "OFF"
	mov.b	@wspr_ram+WSPR_OFF_EDIT_LEGAL:24, r0l
	bne	.Ld_eb_chk_mask:8
	mov.b	#'O', r0l
	mov.b	r0l, @(TOAST_LINE1+10:16, er1)
	mov.b	#'O', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#'B', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
	bra	.Ld_eb_l2:8

.Ld_eb_chk_mask:
	; Check if EDIT_POS bit is ON in EDIT_MASK
	mov.b	@wspr_ram+WSPR_OFF_EDIT_POS:24, r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_EDIT_MASK:24, r2
	and.w	r2, r0
	beq	.Ld_eb_off:8
	mov.b	#'O', r0l
	mov.b	r0l, @(TOAST_LINE1+10:16, er1)
	mov.b	#'N', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#' ', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
	bra	.Ld_eb_l2:8
.Ld_eb_off:
	mov.b	#'O', r0l
	mov.b	r0l, @(TOAST_LINE1+10:16, er1)
	mov.b	#'F', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#'F', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
.Ld_eb_l2:
	mov.l	#wspr_ed_bands_t2, er2	; "ACTIVE:  0/11 "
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
	bra	.Ld_enable_toast2:16

; --- UI_EDIT_TIME ---
;   Line 1: "UTC 14:32:05  "
;   Line 2: "EVEN MIN (TX) " or "ODD MIN (WAIT)"
.Ld_ed_time:
	mov.l	#wspr_set_time_tpl, er2
	bsr	.Ld_copy_t1:16
	mov.l	er1, er3
	add.l	#TOAST_LINE1+4, er3
	bsr	.Ld_fmt_hms:16
	mov.l	#wspr_ed_time_even, er2
	btst	#0, @wspr_ram+WSPR_OFF_UTC_M:24
	beq	.Ld_et_l2:8
	mov.l	#wspr_ed_time_odd, er2
.Ld_et_l2:
	bsr	.Ld_copy_t2:16
	bra	.Ld_enable_toast2:16

; ---------------------------------------------------------------------------
; Notice dialogs (IDLE or ARMED)
; ---------------------------------------------------------------------------
.Ld_check_notice:
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_TICKS:24, r0l
	beq	.Ld_done:16
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_CODE:24, r0l
	beq	.Ld_done:16
	cmp.b	#WSPR_N_BAND_SWR, r0l
	beq	.Ld_fmt_band_swr:16
	cmp.b	#WSPR_N_TUNE_OK, r0l
	beq	.Ld_fmt_tune_ok:16
	cmp.b	#WSPR_N_TUNE_BAD, r0l
	beq	.Ld_fmt_tune_bad:16
	cmp.b	#11, r0l
	bhi	.Ld_done:16
	; Table lookup: 1..8, 10 (TOT -> idx 8), 11 (ATAS -> idx 9)
	cmp.b	#10, r0l
	blo	.Ld_nt_18:8
	dec.b	r0l			; skip slot 9 (BAND_SWR)
.Ld_nt_18:
	dec.b	r0l
	mov.b	#28, r0h
	mulxu.b	r0h, r0
	sub.l	er2, er2
	mov.w	r0, r2
	add.l	#wspr_notice_lines, er2
	bsr	.Ld_copy_t1:16
	bsr	.Ld_copy_t2:16
	bra	.Ld_enable_toast2:16

.Ld_fmt_band_swr:
	mov.l	#wspr_t1_band_swr, er2	; "00M HI-SWR!   "
	bsr	.Ld_copy_t1:16
	mov.b	@wspr_ram+WSPR_OFF_SWR_BAND:24, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	bsr	.Ld_copy_band3:16
	mov.l	#wspr_t2_band_swr, er2
	bsr	.Ld_copy_t2:16
	bra	.Ld_enable_toast2:16

.Ld_fmt_tune_ok:
	mov.l	#wspr_t1_tune_ok, er2	; "00M SWR OK    "
	bsr	.Ld_copy_t1:16
	mov.b	@wspr_ram+WSPR_OFF_TUNE_BAND:24, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	bsr	.Ld_copy_band3:16
	mov.b	@wspr_ram+WSPR_OFF_LAST_SWR:24, r0l
	cmp.b	#99, r0l
	bhi	.Ld_fto_l2:8
	mov.l	er1, er3
	add.l	#TOAST_LINE1+8, er3
	bsr	.Ld_fmt_swr3:16
	mov.b	#' ', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#'O', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
	mov.b	#'K', r0l
	mov.b	r0l, @(TOAST_LINE1+13:16, er1)
.Ld_fto_l2:
	mov.l	#wspr_t2_tune_ok, er2
	bsr	.Ld_copy_t2:16
	bra	.Ld_enable_toast2:16

.Ld_fmt_tune_bad:
	mov.l	#wspr_t1_tune_bad, er2	; "00M HI-SWR!   "
	bsr	.Ld_copy_t1:16
	mov.b	@wspr_ram+WSPR_OFF_TUNE_BAND:24, r0l
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	bsr	.Ld_copy_band3:16
	mov.b	@wspr_ram+WSPR_OFF_LAST_SWR:24, r0l
	cmp.b	#99, r0l
	bhi	.Ld_ftb_l2:8
	mov.b	#'S', r0l
	mov.b	r0l, @(TOAST_LINE1+4:16, er1)
	mov.b	#'W', r0l
	mov.b	r0l, @(TOAST_LINE1+5:16, er1)
	mov.b	#'R', r0l
	mov.b	r0l, @(TOAST_LINE1+6:16, er1)
	mov.b	#' ', r0l
	mov.b	r0l, @(TOAST_LINE1+7:16, er1)
	mov.l	er1, er3
	add.l	#TOAST_LINE1+8, er3
	bsr	.Ld_fmt_swr3:16
	mov.b	#'!', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
.Ld_ftb_l2:
	mov.l	#wspr_t2_tune_bad, er2
	bsr	.Ld_copy_t2:16

.Ld_enable_toast2:
	; Blank S-meter/PO badge & bar behind lower dialog so zero stubs peek out!
	sub.b	r0l, r0l
	mov.b	r0l, @(METER_MODE:16, er1)
	mov.b	r0l, @(METER_VALUE:16, er1)
	mov.b	@(SUB_FREQ_FLAGS:16, er1), r0l
	and.b	#0xfc, r0l
	mov.b	r0l, @(SUB_FREQ_FLAGS:16, er1)
	; OP_FLAGS bit 0 (two-line center toast) | bit 3 (lower pos -> freq unobstructed!)
	mov.b	@(OP_FLAGS:16, er1), r0l
	or.b	#0x09, r0l
	mov.b	r0l, @(OP_FLAGS:16, er1)
.Ld_done:
	rts

; ---------------------------------------------------------------------------
; Helper: .Ld_fmt_id_line1
;   Formats "<CALL> <GRID> <MODE>" (14 B) into TOAST_LINE1, e.g. "N1RWJ FN41 1BD"
;   or "N1RWJ FN41 4B ". Preserves er1. Clobbers er0, er2, er3.
; ---------------------------------------------------------------------------
.Ld_fmt_id_line1:
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	mov.b	#' ', r0l
	mov.b	#14, r0h
.Lfi_sp:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lfi_sp:8

	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r0h
	cmp.b	#3, r0h
	blo	.Lfi_fallback:16
	cmp.b	#6, r0h
	bhi	.Lfi_fallback:16

	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er2
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
.Lfi_cpcall:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lfi_cpcall:8

	; Place 4-char grid at +6 (or +7 for 6-char call, skipping mode tag if tight)
	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r0l
	cmp.b	#6, r0l
	beq	.Lfi_6c:8
	mov.l	er1, er3
	add.l	#TOAST_LINE1+6, er3
	bra	.Lfi_cpgrid:8
.Lfi_6c:
	mov.l	er1, er3
	add.l	#TOAST_LINE1+7, er3
.Lfi_cpgrid:
	mov.l	#wspr_ram+WSPR_OFF_DISP_GRID, er2
	mov.b	#4, r0h
.Lfi_gloop:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lfi_gloop:8

	; Stamp "1BD" or "nB " at +11..+13 when call_len <= 5
	mov.b	@wspr_ram+WSPR_OFF_DISP_CLEN:24, r0l
	cmp.b	#6, r0l
	beq	.Lfi_ret:8
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	bne	.Lfi_hop:8
	mov.b	#'1', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#'B', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
	mov.b	#'D', r0l
	mov.b	r0l, @(TOAST_LINE1+13:16, er1)
	rts
.Lfi_hop:
	mov.l	er1, @-er7
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	jsr	@_wspr_popcount11:24
	mov.l	@er7+, er1
	cmp.b	#9, r0l
	bls	.Lfi_h1:8
	mov.b	#'1', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#'0', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
	mov.b	#'B', r0l
	mov.b	r0l, @(TOAST_LINE1+13:16, er1)
	rts
.Lfi_h1:
	add.b	#'0', r0l
	mov.b	r0l, @(TOAST_LINE1+11:16, er1)
	mov.b	#'B', r0l
	mov.b	r0l, @(TOAST_LINE1+12:16, er1)
.Lfi_ret:
	rts

.Lfi_fallback:
	mov.l	#wspr_t1_default, er2
	bra	.Ld_copy_t1:16

; ---------------------------------------------------------------------------
; Helper: .Ld_draw_badges
;   Left status column L0..L4 (20 B at LEFT_BADGES):
;     L0: [WSP] (inverted)
;     L1: [TX] (inverted), TUN, SET, SYN (unsynced), or RX (synced)
;     L2: 5W / 10W (honest effective power)
;     L3: duty cycle (20%/25%/33%/50%/ALL/10%) — NEVER bare "100"!
;     L4: 1BD, 4B, or 3/4 (when bands skipped due to HI-SWR!)
; ---------------------------------------------------------------------------
.Ld_draw_badges:
	mov.l	er1, er3
	add.l	#LEFT_BADGES, er3

	; L0: inverted [WSP]
	mov.l	#wspr_bdg_wsp, er2
	bsr	.Ld_cp4:16

	; L1: State badge
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_WAIT, r0l
	beq	.Ldb_tx:8
	cmp.b	#WSPR_ST_TX_MOD, r0l
	beq	.Ldb_tx:8
	cmp.b	#WSPR_ST_TUNING, r0l
	beq	.Ldb_tun:8
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	bne	.Ldb_set:8
	mov.b	@wspr_ram+WSPR_OFF_SYNCED:24, r0l
	beq	.Ldb_syn:8
	mov.l	#wspr_bdg_rx, er2
	bra	.Ldb_l1_cp:8
.Ldb_tx:
	mov.l	#wspr_bdg_tx, er2
	bra	.Ldb_l1_cp:8
.Ldb_tun:
	mov.l	#wspr_bdg_tun, er2
	bra	.Ldb_l1_cp:8
.Ldb_set:
	mov.l	#wspr_bdg_set, er2
	bra	.Ldb_l1_cp:8
.Ldb_syn:
	mov.l	#wspr_bdg_syn, er2
.Ldb_l1_cp:
	bsr	.Ld_cp4:16

	; L2: honest effective power (5W or 10W)
	mov.l	#wspr_bdg_5w, er2
	mov.b	@wspr_ram+WSPR_OFF_EFF_PWR:24, r0l
	cmp.b	#10, r0l
	blo	.Ldb_l2_cp:8
	mov.l	#wspr_bdg_10w, er2
.Ldb_l2_cp:
	bsr	.Ld_cp4:16

	; L3: duty cycle (0..5: 20%, 25%, 33%, 50%, ALL, 10%)
	sub.l	er2, er2
	mov.b	@wspr_ram+WSPR_OFF_CFG_DUTY:24, r2l
	cmp.b	#5, r2l
	bls	.Ldb_duty_ok:8
	mov.b	#1, r2l
.Ldb_duty_ok:
	shll.w	r2
	shll.w	r2
	add.l	#wspr_bdg_duty, er2
	bsr	.Ld_cp4:16

	; L4: Band count ("1BD", "4B ", or "3/4" if any bands were skipped!)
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
	mov.b	#0xa0, r2l		; 2-char centered "4B "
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
	mov.l	#wspr_bdg_1bd, er2
	bra	.Ld_cp4:16
.Ldb_l4_skip:
	; Format "<active>/<init>" (e.g. "3/4") in inverted L4 alert badge!
	mov.l	er1, @-er7
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	jsr	@_wspr_popcount11:24
	mov.l	@er7+, er1
	cmp.b	#9, r0l
	bls	.Ldb_s1:8
	mov.b	#9, r0l
.Ldb_s1:
	mov.b	#0xc0, r2l		; inverted 3-char alert badge!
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

; ---------------------------------------------------------------------------
; Helper: .Ld_draw_softkeys
;   Paints context-aware 4 x 6 B softkeys ([A], [B], [C], [CLAR]).
;   Preserves er1. Clobbers er0, er2, er3.
; ---------------------------------------------------------------------------
.Ld_draw_softkeys:
	mov.l	er1, er3
	add.l	#SOFTKEYS, er3

	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_ARMED, r0l
	bne	.Lds_tx_keys:8

	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	cmp.b	#WSPR_UI_LIVE, r0l
	beq	.Lds_live_keys:8
	cmp.b	#WSPR_UI_SET_MENU, r0l
	beq	.Lds_set_keys:8
	cmp.b	#WSPR_UI_EDIT_BANDS, r0l
	beq	.Lds_bands_keys:8
	cmp.b	#WSPR_UI_EDIT_TIME, r0l
	beq	.Lds_time_keys:8
	; EDIT_CALL / EDIT_GRID: [<] [>] [SAVE] [BACK]
	mov.l	#wspr_sk_callgrid, er2
	bra	.Lds_cp24:8

.Lds_set_keys:
	mov.l	#wspr_sk_setmenu, er2
	bra	.Lds_cp24:8
.Lds_bands_keys:
	mov.l	#wspr_sk_bands, er2
	bra	.Lds_cp24:8
.Lds_time_keys:
	mov.l	#wspr_sk_time, er2
	bra	.Lds_cp24:8

.Lds_live_keys:
	; [SYNC] (inverted when unsynced!) [TUNE] [SET] [STOP]
	mov.l	#wspr_sk_live_unsync, er2
	mov.b	@wspr_ram+WSPR_OFF_SYNCED:24, r0l
	beq	.Lds_cp24:8
	mov.l	#wspr_sk_live_synced, er2
	bra	.Lds_cp24:8

.Lds_tx_keys:
	; Blank [A]/[B]/[C] + inverted [STOP] on [CLAR]
	mov.l	#wspr_sk_tx, er2

.Lds_cp24:
	mov.b	#24, r0h
.Lds_loop:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lds_loop:8
	rts

; ---------------------------------------------------------------------------
; Formatting helpers (preserve er1)
; ---------------------------------------------------------------------------
; Copy 3-char band label ("160","80M","40M",..,"6M ") for r0l (0..10) to @er3
.Ld_copy_band3:
	cmp.b	#11, r0l
	blo	.Lcb_ok:8
	sub.b	r0l, r0l
.Lcb_ok:
	sub.l	er2, er2
	mov.b	r0l, r2l
	shll.w	r2
	shll.w	r2
	add.l	#wspr_band_tags, er2
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	rts

; Format SWR tenths (10..99) in r0l as "X.Y" at @er3
.Ld_fmt_swr3:
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#'.', r2l
	mov.b	r2l, @er3+
	add.b	#'0', r0h
	mov.b	r0h, @er3+
	rts

; Format "HH:MM:SS" from UTC RAM to @er3 (8 bytes). Preserves er1.
.Ld_fmt_hms:
	mov.b	@wspr_ram+WSPR_OFF_UTC_H:24, r0l
	bsr	.Ld_fmt_2d:8
	mov.b	#':', r0l
	mov.b	r0l, @er3+
	mov.b	@wspr_ram+WSPR_OFF_UTC_M:24, r0l
	bsr	.Ld_fmt_2d:8
	mov.b	#':', r0l
	mov.b	r0l, @er3+
	mov.b	@wspr_ram+WSPR_OFF_UTC_S:24, r0l
.Ld_fmt_2d:
	sub.b	r0h, r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @er3+
	mov.b	r0h, @er3+
	rts

.Ld_clr_t2:
	mov.l	er1, er3
	add.l	#TOAST_LINE2, er3
	mov.b	#' ', r0l
	mov.b	#14, r0h
.Lct2_lp:
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lct2_lp:8
	rts

.Ld_cp4:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	rts

.Ld_copy_sub15:
	mov.l	er1, er3
	add.l	#SUB_TEXT_LINE, er3
	mov.b	#15, r0h
	bra	.Ld_cp_n:8

.Ld_copy_t1:
	mov.l	er1, er3
	add.l	#TOAST_LINE1, er3
	mov.b	#14, r0h
	bra	.Ld_cp_n:8

.Ld_copy_t2:
	mov.l	er1, er3
	add.l	#TOAST_LINE2, er3
	mov.b	#14, r0h
.Ld_cp_n:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Ld_cp_n:8
	rts

	.section .rodata
	.align 2
wspr_sub_tx:        .ascii "TX 0:00 000/162"	; 15 B
wspr_sub_end:       .ascii "WSPR TX END    "	; 15 B
wspr_sub_wait:      .ascii "---- TX IN 0:00"	; 15 B
wspr_sub_tune_atu:  .ascii "TUNING 00M ... "	; 15 B
wspr_sub_tune_fc50: .ascii "FC-50 TUNE 00M "	; 15 B

wspr_t1_default:    .ascii "WSPR BEACON   "	; 14 B
wspr_t1_band_swr:   .ascii "00M HI-SWR!   "	; 14 B
wspr_t1_tune_ok:    .ascii "00M SWR OK    "	; 14 B
wspr_t1_tune_bad:   .ascii "00M HI-SWR!   "	; 14 B
wspr_t2_tap_sync:   .ascii "SYNC EVEN :00 "	; 14 B
wspr_t2_synced:     .ascii "SYNCED EVEN:00"	; 14 B
wspr_t2_band_swr:   .ascii "SKIP TO NEXT  "	; 14 B
wspr_t2_tune_ok:    .ascii "READY FOR WSPR"	; 14 B
wspr_t2_tune_bad:   .ascii "CHECK ANTENNA "	; 14 B

; 2 x 14 B (28 B per entry): 1..8, plus 10 (TOT) and 11 (ATAS)
wspr_notice_lines:
	.ascii	"WSPR STOPPED  VFO RESTORED  "	; 1: STOP
	.ascii	"WSPR HI-SWR!  TX ABORTED    "	; 2: SWR (sticky)
	.ascii	"WSPR PLL ERR! TX ABORTED    "	; 3: PLL (sticky)
	.ascii	"WSPR STOPPED  INTERRUPTED   "	; 4: INT
	.ascii	"WSPR NO CALL! SET VIA [SET] "	; 5: NOID
	.ascii	"WSPR BAD BAND TUNE HAM BAND "	; 6: BAND
	.ascii	"WSPR BEACON   SYNCED EVEN:00"	; 7: SYNC
	.ascii	"WSPR BUSY     CHECK RX/VFO  "	; 8: BUSY
	.ascii	"TX TOT = 1 MINSET 05-10 >=2M"	; 10: TOT (sticky)
	.ascii	"ATAS: 1-BAND! SET 19-24 CUR "	; 11: ATAS (sticky)

; [SET] menu titles (9 x 14 B)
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

wspr_set_bands_val: .ascii "EDIT ( 0 BNDS)"	; 14 B
wspr_set_unset:     .ascii "  (NOT SET)   "	; 14 B
wspr_set_time_tpl:  .ascii "UTC 00:00:00  "	; 14 B
wspr_ed_call_t1:    .ascii "CALL:         "	; 14 B
wspr_ed_grid_t1:    .ascii "GRID:         "	; 14 B
wspr_ed_bands_t1:   .ascii "BAND 00M: OFF "	; 14 B
wspr_ed_bands_t2:   .ascii "ACTIVE:  0/11 "	; 14 B
wspr_ed_time_even:  .ascii "EVEN MIN (TX) "	; 14 B
wspr_ed_time_odd:   .ascii "ODD MIN (WAIT)"	; 14 B

; Side badge records [flags, c0, c1, c2]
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

; Softkey bars (4 x 6 B = 24 B): stock PANEL renders max 3 chars per softkey!
;   bit 7 = inverted, low nibble = char count (1..3)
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
