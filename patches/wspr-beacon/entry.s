; Standalone WSPR-2 Beacon core state machine and MODS tool on patches/beacon-bus.
; Delegates UTC clock, AD9834 DDS2 ping-pong 4-FSK keying & glitch-free restore,
; VFO/mode/clarifier/BFO snapshot & restore, TX-bus Owner 3 supervision,
; FC-50/ATU pre-TX tuning, and sustained >= 3.0:1 SWR abort to beacon-bus.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/wspr-beacon/wspr_defs.inc"
	.text
	.align 2

	.global _wspr_tool
	.global _wspr_tick
	.global wspr_try_arm
	.global wspr_request_stop
	.global wspr_do_even_sync
	.global wspr_apply_tone
	.global wspr_resolve_and_encode
	.global wspr_recalc_eff_pwr
	.global wspr_rebuild_run_mask
	.global wspr_tune_band_idx
	.global wspr_tune_next_band
	.global wspr_check_band_legal
	.global wspr_start_tune
	.global wspr_set_notice
	.global wspr_set_sticky_notice
	.global wspr_restore_vfo
	.global wspr_preview_band_freq

	.equ VFO_OFF_FREQ,      74
	.equ NOTICE_TICKS,      200	; 2.0 s notice duration (10 ms ticks)
	.equ SYNC_NOTICE_TICKS, 150	; 1.5 s sync banner

; ---------------------------------------------------------------------------
; _wspr_tool (Function Pages MODS extended slot 7, 0x49E84; TOOL:WSPR, 0xa9)
; ---------------------------------------------------------------------------
_wspr_tool:
	cmp.b	#0, r0l
	bne	.Lt_sel:8
	mov.l	#wspr_tool_label, er2
	mov.b	#6, r0l
.Lt_cp:
	mov.b	@er2+, r0h
	mov.b	r0h, @er1+
	dec.b	r0l
	bne	.Lt_cp:8
	sub.w	r0, r0
	rts
.Lt_sel:
	cmp.b	#1, r0l
	bne	.Lt_run:8
	mov.w	#0x5258, r0		; "RX"
	rts
.Lt_run:
	cmp.b	#7, r0l			; RUN_RX
	beq	.Lt_toggle:8
	cmp.b	#8, r0l			; SHORTCUT
	beq	.Lt_toggle:8
	sub.w	r0, r0
	rts
.Lt_toggle:
	jsr	@wspr_ensure_init:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	beq	.Lt_arm:8
	mov.b	#WSPR_N_STOP, r0l
	bsr	wspr_request_stop:16
	mov.b	#1, r0l
	rts
.Lt_arm:
	sub.b	r0l, r0l		; from_cat = 0
	bsr	wspr_try_arm:16
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; wspr_do_even_sync: snaps shared UTC clock to even minute :00, marks synced.
; ---------------------------------------------------------------------------
wspr_do_even_sync:
	sub.b	r0l, r0l		; kind 0 = even-min :00
	jsr	@bb_utc_sync_slot:24
	mov.l	#wspr_ram, er1
	mov.b	#0xff, r0l
	mov.b	r0l, @(WSPR_OFF_TX_MIN:16, er1)
	mov.b	r0l, @(WSPR_OFF_PRETUNE_MIN:16, er1)
	mov.b	#WSPR_N_SYNC, r0l
	mov.b	r0l, @(WSPR_OFF_NOTICE_CODE:16, er1)
	mov.b	#SYNC_NOTICE_TICKS, r0l
	mov.b	r0l, @(WSPR_OFF_NOTICE_TICKS:16, er1)
	bclr	#1, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	rts

wspr_restore_vfo:
	jmp	@bb_vfo_restore:24

wspr_preview_band_freq:
	jsr	@_wspr_band_center_hz:24
	sub.l	#1500, er0
	mov.b	#1, r1l			; USB
	jmp	@bb_vfo_set:24

wspr_set_notice:
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_CODE:24
	mov.b	#NOTICE_TICKS, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_TICKS:24
	bclr	#1, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	rts

wspr_set_sticky_notice:
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_CODE:24
	mov.b	#0xff, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_TICKS:24
	bset	#1, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	rts

; ---------------------------------------------------------------------------
; wspr_recalc_eff_pwr -> r0l = 5 or 10 W (clamped by 100% duty & 16-03/16-06)
; ---------------------------------------------------------------------------
wspr_recalc_eff_pwr:
	mov.b	@wspr_ram+WSPR_OFF_CFG_PWR:24, r0l
	sub.b	r0h, r0h
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r1l
	cmp.b	#10, r1l
	bne	.Lrep_d:8
	mov.b	#1, r0h			; 6m
.Lrep_d:
	sub.b	r1l, r1l
	mov.b	@wspr_ram+WSPR_OFF_CFG_DUTY:24, r1h
	cmp.b	#4, r1h			; 100% duty -> force 5W
	bne	.Lrep_go:8
	mov.b	#1, r1l
.Lrep_go:
	jsr	@bb_calc_eff_pwr:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_EFF_PWR:24
	rts

; ---------------------------------------------------------------------------
; wspr_request_stop(r0l = notice_code)
; ---------------------------------------------------------------------------
wspr_request_stop:
	mov.w	r0, @-er7
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	bclr	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bclr	#2, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	beq	.Lrs_idle:8
	cmp.b	#WSPR_ST_ARMED, r0l
	beq	.Lrs_armed:8

	; TX_WAIT, TX_MOD, TX_DRAIN, or TUNING: cancel RF & drain
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	jsr	@bb_tx_cancel:24
	mov.b	#WSPR_ST_TX_DRAIN, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.w	@er7+, r0
	bsr	wspr_set_notice:16
	rts

.Lrs_armed:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_MULTI_HELD:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	jsr	@bb_vfo_restore:24
	mov.b	#WSPR_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.w	@er7+, r0
	bsr	wspr_set_notice:16
	rts

.Lrs_idle:
	adds	#2, er7
	rts

; ---------------------------------------------------------------------------
; wspr_resolve_and_encode -> r0l = 1 OK, 0 missing/invalid
; ---------------------------------------------------------------------------
wspr_resolve_and_encode:
	stm.l	er4-er6, @-er7
	bsr	wspr_recalc_eff_pwr:16
	mov.b	#37, r4h
	cmp.b	#10, r0l
	blo	.Lre_pwr_ok:8
	mov.b	#40, r4h
.Lre_pwr_ok:
	mov.b	@wspr_ram+WSPR_OFF_CFG_IDSRC:24, r4l
	cmp.b	#2, r4l
	beq	.Lre_try_ch5:8

	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Lre_fram_empty:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er0
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r1l
	mov.b	r4h, r1h
	mov.l	#wspr_ram+WSPR_OFF_GRID, er2
	jsr	@_wspr_encode:24
	cmp.b	#0, r0l
	beq	.Lre_fram_empty:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er0
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er3
	mov.b	#10, r2l
	jsr	@bb_disp_copy:24
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CLEN:24
	bra	.Lre_ok:16

.Lre_fram_empty:
	cmp.b	#1, r4l
	beq	.Lre_fail:16

.Lre_try_ch5:
	sub.l	#64, er7
	mov.w	#WSPR_CW_CH5_FRAM, r1
	mov.w	#52, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l
	beq	.Lre_ch5_fail:8
	cmp.b	#0xff, r0l
	beq	.Lre_ch5_fail:8

	mov.l	er7, er0
	adds	#2, er0
	mov.b	#50, r1l
	mov.l	er7, er2
	add.l	#52, er2
	mov.l	er7, er3
	add.l	#58, er3
	jsr	@_wspr_parse_call_grid:24
	cmp.b	#0, r0l
	beq	.Lre_ch5_fail:8

	mov.b	r0l, r5l
	mov.b	r0l, r1l
	mov.b	r4h, r1h
	mov.l	er7, er0
	add.l	#52, er0
	mov.l	er7, er2
	add.l	#58, er2
	jsr	@_wspr_encode:24
	cmp.b	#0, r0l
	beq	.Lre_ch5_fail:8
	mov.l	er7, er0
	add.l	#52, er0
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er3
	mov.b	#10, r2l
	jsr	@bb_disp_copy:24
	mov.b	r5l, @wspr_ram+WSPR_OFF_DISP_CLEN:24
	add.l	#64, er7
	bra	.Lre_ok:8

.Lre_ch5_fail:
	add.l	#64, er7
.Lre_fail:
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts
.Lre_ok:
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

wspr_check_band_legal:
	jsr	@_wspr_band_center_hz:24
	jmp	@bb_check_band_legal:24

wspr_recompute_hop_active:
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	jsr	@_wspr_popcount11:24
	sub.b	r1l, r1l
	cmp.b	#2, r0l
	blo	.Lrha_st:8
	mov.b	#1, r1l
.Lrha_st:
	mov.b	r1l, @wspr_ram+WSPR_OFF_HOP_ACTIVE:24
	rts

wspr_rebuild_run_mask:
	mov.b	r0l, r3h
	mov.b	@wspr_ram+WSPR_OFF_CFG_BANDS:24, r0l
	cmp.b	#0, r0l
	beq	.Lrrm_current:8
	cmp.b	#7, r0l
	beq	.Lrrm_custom:8
	cmp.b	#7, r0l
	bhi	.Lrrm_current:8
	sub.l	er2, er2
	mov.b	r0l, r2l
	shll.w	r2
	add.l	#wspr_preset_masks, er2
	mov.w	@er2, r0
	bra	.Lrrm_store:8
.Lrrm_custom:
	mov.w	@wspr_ram+WSPR_OFF_CFG_MASK:24, r0
	and.w	#0x07ff, r0
	bne	.Lrrm_store:8
	mov.w	#WSPR_DEFAULT_MASK, r0
	bra	.Lrrm_store:8
.Lrrm_current:
	mov.b	r3h, r0l
	cmp.b	#11, r0l
	bhs	.Lrrm_fail:8
	jsr	@_wspr_band_bit:24
.Lrrm_store:
	mov.w	r0, @wspr_ram+WSPR_OFF_RUN_MASK:24
	sub.w	r1, r1
	mov.w	r1, @wspr_ram+WSPR_OFF_SKIP_MASK:24
	jsr	@_wspr_popcount11:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_INIT_COUNT:24
	bsr	wspr_recompute_hop_active:16
	mov.b	#1, r0l
	rts
.Lrrm_fail:
	sub.b	r0l, r0l
	rts

wspr_tune_band_idx:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r4l
	bsr	wspr_check_band_legal:16
	cmp.b	#0, r0l
	beq	.Ltbi_fail:8

	mov.b	r4l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CUR_BAND:24
	jsr	@_wspr_band_center_hz:24
	mov.l	er0, er5		; center_hz
	sub.l	#1500, er0
	mov.l	er0, er6		; rx_freq
	jsr	@_wspr_pick_offset_hz:24
	cmp.b	#2, r4l			; 60m upper guard fold
	bne	.Ltbi_add_off:8
	mov.l	er0, er0
	ble	.Ltbi_add_off:8
	neg.l	er0
.Ltbi_add_off:
	add.l	er5, er0		; tx_freq
	mov.l	er0, er1
	mov.b	#1, r0l			; bb_freq_io set_tx
	jsr	@bb_freq_io:24

	mov.l	er6, er1		; rx_freq
	mov.b	#3, r0l			; bb_freq_io set_rx + tune USB
	mov.b	#1, r0h
	jsr	@bb_freq_io:24

	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TUNED_CUR:24
	bsr	wspr_recalc_eff_pwr:16
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts
.Ltbi_fail:
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts

wspr_tune_next_band:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r4l
	mov.b	r1l, r4h
.Ltnb_loop:
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	beq	.Ltnb_none:16
	mov.b	r4l, r4l
	beq	.Ltnb_advance:8
	cmp.b	#11, r4h
	bhs	.Ltnb_advance:8
	mov.b	r4h, r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r1
	and.w	r1, r0
	beq	.Ltnb_advance:8
	mov.b	r4h, r6l
	bra	.Ltnb_try:8

.Ltnb_advance:
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	mov.b	#0xff, r1l
	mov.b	r4l, r4l
	bne	.Ltnb_sel:8
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r1l
.Ltnb_sel:
	mov.b	@wspr_ram+WSPR_OFF_CFG_HOP:24, r1h
	and.b	#1, r1h
	jsr	@_wspr_select_next_band:24
	cmp.b	#0xff, r0l
	beq	.Ltnb_none:16
	mov.b	r0l, r6l

.Ltnb_try:
	mov.b	r6l, r0l
	bsr	wspr_tune_band_idx:16
	cmp.b	#0, r0l
	bne	.Ltnb_ok:8

	mov.b	r6l, r0l
	jsr	@_wspr_band_bit:24
	not.w	r0
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r1
	and.w	r0, r1
	mov.w	r1, @wspr_ram+WSPR_OFF_RUN_MASK:24
	mov.b	#0xff, r4h
	bra	.Ltnb_loop:8

.Ltnb_ok:
	mov.b	r4l, r4l
	beq	.Ltnb_hop:8
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	jsr	@_wspr_popcount11:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_INIT_COUNT:24
.Ltnb_hop:
	bsr	wspr_recompute_hop_active:16
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts
.Ltnb_none:
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; wspr_try_arm(r0l = from_cat) -> r0l = 1 armed, 0 refused
; ---------------------------------------------------------------------------
wspr_try_arm:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r4l
	jsr	@wspr_ensure_init:24

	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	bne	.Larm_busy:16

	; Require TX Bus Owner 3 + RX idle + PLL lock + no HI-SWR
	mov.b	#0x07, r0l		; bit0=txb, bit1=pll+pl90, bit2=swr_flags
	jsr	@bb_check_rx_idle:24
	beq	.Larm_busy:16

	; Check stock 05-10 / 05-14 TX TOT != 1 MIN
	mov.b	@menu_tx_tot_minutes:24, r0l
	and.b	#0x1f, r0l
	cmp.b	#1, r0l
	beq	.Larm_tot:16

	; Claim exclusive beacon-bus session (mutual exclusion with sotamat!)
	mov.b	#WSPR_CLIENT_ID, r0l
	jsr	@bb_session_claim:24
	beq	.Larm_busy:16

	; Read current active VFO frequency to determine band index
	mov.l	#vfo_a_record, er2
	btst	#7, @proc_eq_and_split_flags:24
	beq	.Larm_vfa:8
	mov.l	#vfo_b_record, er2
.Larm_vfa:
	mov.l	@(VFO_OFF_FREQ:16, er2), er0
	jsr	@_wspr_find_band_idx:24
	mov.b	r0l, r5l		; cur_vfo_band_idx

	bsr	wspr_rebuild_run_mask:16
	cmp.b	#0, r0l
	beq	.Larm_band_rel:16

	; Guard ATAS-120A (16-15 == 2): refuse multi-band hopping
	mov.b	@tuner_select:24, r0l
	and.b	#0x07, r0l
	cmp.b	#2, r0l
	bne	.Larm_chk_id:8
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	bne	.Larm_atas_rel:16

.Larm_chk_id:
	bsr	wspr_resolve_and_encode:16
	mov.b	r0l, r5h		; id_valid
	cmp.b	#0, r5h
	bne	.Larm_snap:8
	mov.b	r4l, r4l
	bne	.Larm_noid_rel:16

.Larm_snap:
	; Snapshot VFO + settle both VFO FRAM saves + clear Clarifier bit 7
	mov.b	#1, r0l			; flush_both = 1
	jsr	@bb_vfo_snapshot:24

	; Tune to first eligible band (USB RX dial + region OOB filter)
	mov.b	r5l, r1l
	mov.b	#1, r0l			; is_initial = 1
	bsr	wspr_tune_next_band:16
	cmp.b	#0, r0l
	beq	.Larm_oob_rel:16

	mov.l	#wspr_ram, er1
	sub.w	r0, r0
	mov.w	r0, @(WSPR_OFF_TUNED_MASK:16, er1)
	mov.b	r0l, @(WSPR_OFF_SLOT_REM:16, er1)
	mov.b	r0l, @(WSPR_OFF_MULTI_HELD:16, er1)
	mov.b	r0l, @(WSPR_OFF_NOTICE_TICKS:16, er1)
	mov.b	r0l, @(WSPR_OFF_TX_COUNT:16, er1)
	mov.b	r0l, @(WSPR_OFF_UI_MODE:16, er1)
	mov.b	r0l, @(WSPR_OFF_EDIT_FLAGS:16, er1)
	mov.b	#0xff, r0l
	mov.b	r0l, @(WSPR_OFF_TX_MIN:16, er1)
	mov.b	r0l, @(WSPR_OFF_PRETUNE_MIN:16, er1)

	mov.b	#1, r0l
	mov.b	r4l, r4l
	beq	.Larm_set_af:8
	sub.b	r0l, r0l
.Larm_set_af:
	mov.b	r0l, @(WSPR_OFF_ARM_FLAGS:16, er1)
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)

	mov.b	r5h, r5h
	bne	.Larm_done_ok:8
	jsr	@wspr_ui_enter_first_setup:24

.Larm_done_ok:
	jsr	@beep_key_click:24
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Larm_oob_rel:
	jsr	@bb_vfo_restore:24
.Larm_band_rel:
	mov.b	#WSPR_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.b	#WSPR_N_BAND, r0l
	bra	.Larm_fail_notice:8
.Larm_noid_rel:
	mov.b	#WSPR_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.b	#WSPR_N_NOID, r0l
	bra	.Larm_fail_notice:8
.Larm_atas_rel:
	mov.b	#WSPR_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.b	#WSPR_N_ATAS, r0l
	bra	.Larm_fail_sticky:8
.Larm_tot:
	mov.b	#WSPR_N_TOT, r0l
	bra	.Larm_fail_sticky:8
.Larm_busy:
	mov.b	#WSPR_N_BUSY, r0l
.Larm_fail_notice:
	mov.b	r4l, r4l
	bne	.Larm_ret0:8
	bsr	wspr_set_notice:16
	jsr	@beep_error_tone:24
	bra	.Larm_ret0:8
.Larm_fail_sticky:
	mov.b	r4l, r4l
	bne	.Larm_ret0:8
	bsr	wspr_set_sticky_notice:16
	jsr	@beep_error_tone:24
.Larm_ret0:
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; wspr_start_tune(r0l = is_manual) -> r0l = 1 started, 0 denied
; ---------------------------------------------------------------------------
wspr_start_tune:
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r1l
	cmp.b	#WSPR_ST_ARMED, r1l
	bne	.Lst_deny:8
	mov.w	r0, @-er7		; save is_manual
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TUNE_BAND:24
	mov.b	#2, r0l			; get_rx
	jsr	@bb_freq_io:24
	mov.l	er0, @-er7		; save rx_freq
	sub.b	r0l, r0l		; get_tx
	jsr	@bb_freq_io:24		; er0 = tune_rf_hz = TX_FREQ
	mov.l	@er7+, er2		; er2 = rx_freq
	mov.w	@er7+, r1
	mov.b	r1l, r1h		; is_manual
	mov.b	@wspr_ram+WSPR_OFF_CFG_TUNE:24, r1l
	jsr	@bb_tune_start:24
	mov.b	r0l, r0l
	beq	.Lst_deny:8
	mov.b	#WSPR_ST_TUNING, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#1, r0l
	rts
.Lst_deny:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; wspr_apply_tone(r0l = symbol 0..3)
; ---------------------------------------------------------------------------
wspr_apply_tone:
	and.b	#3, r0l
	mov.w	r0, @-er7
	sub.b	r0l, r0l		; bb_sym_io get -> r0h = cur_tone
	jsr	@bb_sym_io:24
	mov.w	@er7+, r1		; r1l = new tone
	cmp.b	r0h, r1l
	beq	.Lat_done:8
	mov.b	#3, r0l			; set_tone(r1l)
	mov.b	r1l, r0h
	mov.w	r1, @-er7
	jsr	@bb_sym_io:24
	mov.w	@er7+, r1
	sub.l	er0, er0
	mov.b	r1l, r0l
	mov.b	@(wspr_tone_deltas:24, er0), r0l
	extu.w	r0
	extu.l	er0
	jmp	@bb_dds2_apply_delta:24
.Lat_done:
	rts

; ---------------------------------------------------------------------------
; _wspr_tick (beacon-bus tick_slots[0], 0x59000)
;   Input: r0l = dt_ms (0..255), r0h = is_10ms_pulse (0/1).
;   Preserves er4-er6 and SP.
; ---------------------------------------------------------------------------
_wspr_tick:
	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r1
	cmp.w	#WSPR_RAM_MAGIC, r1
	bne	.Ltick_fast_ret:8
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r1l
	bne	.Ltick_slow:8
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_TICKS:24, r1l
	bne	.Ltick_slow:8
.Ltick_fast_ret:
	rts

.Ltick_slow:
	stm.l	er4-er5, @-er7
	mov.w	r0, r4			; r4l = dt_ms, r4h = is_10ms

	; Age 10 ms notice timer (0xff = sticky)
	mov.b	r4h, r4h
	beq	.Lfsm:8
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_TICKS:24, r0l
	beq	.Lfsm:8
	cmp.b	#0xff, r0l
	beq	.Lfsm:8
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_TICKS:24

.Lfsm:
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	beq	.Ltick_ret:16
	cmp.b	#WSPR_ST_ARMED, r0l
	beq	.Lst_armed:16
	cmp.b	#WSPR_ST_TX_WAIT, r0l
	beq	.Lst_tx_wait:16
	cmp.b	#WSPR_ST_TX_MOD, r0l
	beq	.Lst_tx_mod:16
	cmp.b	#WSPR_ST_TX_DRAIN, r0l
	beq	.Lst_tx_drain:16
	cmp.b	#WSPR_ST_TUNING, r0l
	beq	.Lst_tuning:16
	bra	.Ltick_ret:16

; --- STATE_ARMED ---
.Lst_armed:
	btst	#0, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Larm_chk_cancel:8
	mov.l	@held_keys:24, er0
	bne	.Ltick_ret:16
	bclr	#0, @wspr_ram+WSPR_OFF_ARM_FLAGS:24

.Larm_chk_cancel:
	; Check VFO dial spin / external VFO swap or CAT retune (skip freq during Band Editor preview)
	mov.b	#2, r0l			; get_rx
	jsr	@bb_freq_io:24
	sub.b	r1l, r1l
	btst	#2, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	beq	.Larm_chk_dr:8
	mov.b	#1, r1l
.Larm_chk_dr:
	jsr	@bb_vfo_check_drift:24
	cmp.b	#1, r0l
	beq	.Larm_cancel_stop:16
	cmp.b	#2, r0l
	beq	.Larm_cancel_ext:16

	; Deferred K=32 WSPR-2 re-encode queued by Callsign/Grid editor
	btst	#3, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Larm_no_reenc:8
	bclr	#3, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	bsr	wspr_resolve_and_encode:16
.Larm_no_reenc:

	; Competing TX, Menu, Popup, List, Scan, ATAS, FC-50, SPLIT, or link loss -> stop
	mov.b	#0x04, r0l		; bit2 = check swr_display_flags 0x50
	jsr	@bb_check_rx_idle:24
	beq	.Larm_cancel_int:16

	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	bne	.Ltick_ret:16

	; Pending manual [B] TUN request
	btst	#2, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Larm_no_man_tune:8
	mov.l	@held_keys:24, er0
	bne	.Ltick_ret:16
	bclr	#2, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#1, r0l
	bsr	wspr_start_tune:16
	cmp.b	#0, r0l
	bne	.Ltick_ret:16
	jsr	@beep_error_tone:24
.Larm_no_man_tune:

	; Require shared UTC clock synced
	jsr	@bb_utc_get:24		; r0l=synced, r1l=utc_m, r1h=utc_s
	mov.b	r0l, r0l
	beq	.Ltick_ret:16
	mov.w	r1, r5			; r5l = utc_m, r5h = utc_s

	; --- Quiet-gap (:52..:56 of odd minute) Pre-TX Auto-Tune ---
	mov.b	@wspr_ram+WSPR_OFF_SLOT_REM:24, r0l
	bne	.Larm_chk_txwin:8
	mov.b	@wspr_ram+WSPR_OFF_CFG_TUNE:24, r0l
	beq	.Larm_chk_txwin:8
	btst	#0, r5l			; odd minute only
	beq	.Larm_chk_txwin:8
	cmp.b	#52, r5h
	blo	.Larm_chk_txwin:8
	cmp.b	#56, r5h
	bhi	.Larm_chk_txwin:8
	mov.b	@wspr_ram+WSPR_OFF_PRETUNE_MIN:24, r1l
	cmp.b	r1l, r5l
	beq	.Larm_chk_txwin:8

	mov.b	@wspr_ram+WSPR_OFF_CFG_TUNE:24, r1h
	cmp.b	#1, r1h
	bne	.Larm_chk_atu_need:8
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_TUNED_MASK:24, r1
	and.w	r1, r0
	bne	.Larm_chk_txwin:8
	bra	.Larm_fire_pretune:8
.Larm_chk_atu_need:
	mov.b	@wspr_ram+WSPR_OFF_TUNED_CUR:24, r0l
	bne	.Larm_chk_txwin:8

.Larm_fire_pretune:
	mov.b	r5l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
	sub.b	r0l, r0l
	bsr	wspr_start_tune:16
	cmp.b	#0, r0l
	bne	.Ltick_ret:16

.Larm_chk_txwin:
	btst	#0, r5l			; even minute only
	bne	.Ltick_ret:16
	cmp.b	#1, r5h			; :01 start
	bne	.Ltick_ret:16
	mov.b	@wspr_ram+WSPR_OFF_TX_MIN:24, r1l
	cmp.b	r1l, r5l
	beq	.Ltick_ret:16
	mov.b	r5l, @wspr_ram+WSPR_OFF_TX_MIN:24

	mov.b	@wspr_ram+WSPR_OFF_SLOT_REM:24, r0l
	beq	.Larm_fire_tx:8
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SLOT_REM:24
	bra	.Ltick_ret:16

.Larm_fire_tx:
	bsr	wspr_resolve_and_encode:16
	cmp.b	#0, r0l
	beq	.Larm_cancel_noid:16

	sub.l	er2, er2
	mov.b	@wspr_ram+WSPR_OFF_CFG_DUTY:24, r2l
	cmp.b	#5, r2l
	bls	.Larm_duty_ok:8
	mov.b	#1, r2l
.Larm_duty_ok:
	add.l	#wspr_duty_periods, er2
	mov.b	@er2, r0l
	dec.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SLOT_REM:24

	sub.b	r0l, r0l		; get_tx
	jsr	@bb_freq_io:24
	mov.b	@wspr_ram+WSPR_OFF_EFF_PWR:24, r1h
	mov.b	#WSPR_TX_WATCHDOG_S, r1l
	jsr	@bb_tx_start:24
	cmp.b	#0, r0l
	beq	.Larm_cancel_int:16

	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_BRES:24
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#4, r0l			; bb_sym_io reset
	mov.b	#0xff, r0h
	sub.w	r1, r1
	jsr	@bb_sym_io:24
	mov.b	#WSPR_ST_TX_WAIT, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16

.Larm_cancel_ext:
	mov.b	#2, r0l			; get_rx
	jsr	@bb_freq_io:24
	jsr	@bb_vfo_restore_ext:24
	mov.l	#wspr_ram, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)
	mov.b	r0l, @(WSPR_OFF_UI_MODE:16, er1)
	mov.b	r0l, @(WSPR_OFF_MULTI_HELD:16, er1)
	mov.b	r0l, @(WSPR_OFF_ARM_FLAGS:16, er1)
	mov.b	@(WSPR_OFF_EDIT_FLAGS:16, er1), r0l
	and.b	#0xfa, r0l
	mov.b	r0l, @(WSPR_OFF_EDIT_FLAGS:16, er1)
	mov.b	#WSPR_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.b	#WSPR_N_INT, r0l
	bsr	wspr_set_notice:16
	bra	.Ltick_ret:16

.Larm_cancel_noid:
	mov.b	#WSPR_N_NOID, r0l
	bra	.Larm_do_stop:8
.Larm_cancel_int:
	mov.b	#WSPR_N_INT, r0l
	bra	.Larm_do_stop:8
.Larm_cancel_stop:
	mov.b	#WSPR_N_STOP, r0l
.Larm_do_stop:
	bsr	wspr_request_stop:16
	bra	.Ltick_ret:16

; --- STATE_TUNING ---
.Lst_tuning:
	sub.l	er0, er0
	mov.b	#1, r1l
	jsr	@bb_vfo_check_drift:24
	cmp.b	#1, r0l
	beq	.Larm_cancel_stop:16

	mov.b	r4h, r0l		; is_10ms_pulse
	mov.b	#1, r0h			; foldback_80 = 1 (WSPR 80% foldback guard)
	jsr	@bb_tune_step:24
	cmp.b	#0, r0l
	beq	.Ltick_ret:16
	mov.w	r0, r5			; r5l = 1 OK / 2 BAD, r5h = tune_kind

	; Restore USB RX dial
	mov.b	#2, r0l
	jsr	@bb_freq_io:24
	mov.b	#1, r1l
	jsr	@bb_vfo_set:24

	cmp.b	#1, r5l
	bne	.Ltun_bad:8
	; If FC-50 (kind & 3 == 1), record band in TUNED_MASK
	mov.b	r5h, r0l
	and.b	#0x03, r0l
	cmp.b	#1, r0l
	bne	.Ltun_ok_mark:8
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_TUNED_MASK:24, r1
	or.w	r0, r1
	mov.w	r1, @wspr_ram+WSPR_OFF_TUNED_MASK:24
.Ltun_ok_mark:
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TUNED_CUR:24
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	btst	#7, r5h
	beq	.Ltick_ret:16
	mov.b	#WSPR_N_TUNE_OK, r0l
	bsr	wspr_set_notice:16
	jsr	@beep_key_click:24
	bra	.Ltick_ret:16

.Ltun_bad:
	btst	#7, r5h
	beq	.Ltun_auto_bad:8
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#WSPR_N_TUNE_BAD, r0l
	bsr	wspr_set_notice:16
	jsr	@beep_error_tone:24
	bra	.Ltick_ret:16

.Ltun_auto_bad:
	bsr	.Lskip_cur_band:16
	beq	.Ltun_auto_abort:8
	sub.b	r0l, r0l
	mov.b	#0xff, r1l
	bsr	wspr_tune_next_band:16
	cmp.b	#0, r0l
	beq	.Ltun_auto_abort:8
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#WSPR_N_BAND_SWR, r0l
	bsr	wspr_set_notice:16
	bra	.Ltick_ret:16

.Ltun_auto_abort:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	jsr	@bb_vfo_restore:24
	mov.b	#WSPR_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.b	#WSPR_N_SWR, r0l
	bsr	wspr_set_sticky_notice:16
	jsr	@beep_error_tone:24
	bra	.Ltick_ret:16

; --- STATE_TX_WAIT ---
.Lst_tx_wait:
	jsr	@bb_tx_status:24
	cmp.b	#3, r0l
	bne	.Ltx_classify_abort:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltick_ret:16
	btst	#2, @io_phdr:24
	beq	.Ltick_ret:16

	jsr	@bb_dds2_begin:24
	mov.b	#4, r0l			; bb_sym_io reset(sym_ms=682, cur_tone=0xff)
	mov.b	#0xff, r0h
	mov.w	#682, r1
	jsr	@bb_sym_io:24
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_BRES:24
	sub.b	r0l, r0l
	jsr	@_wspr_unpack_sym:24
	bsr	wspr_apply_tone:16
	mov.b	#WSPR_ST_TX_MOD, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16

; --- STATE_TX_MOD (162 symbols @ 682/683/683 ms Bresenham) ---
.Lst_tx_mod:
	jsr	@bb_tx_status:24
	cmp.b	#3, r0l
	bne	.Ltx_classify_abort:16

	mov.b	r4h, r4h
	beq	.Lmod_timing:8
	jsr	@bb_tx_swr_guard:24
	bne	.Ltx_swr_fault:16

.Lmod_timing:
	mov.b	r4l, r4l
	beq	.Ltick_ret:16
	sub.b	r0l, r0l		; bb_sym_io get -> r0l=idx, r1=sym_ms
	jsr	@bb_sym_io:24
	mov.b	r0l, r5h		; r5h = sym_idx
	sub.w	r2, r2
	mov.b	r4l, r2l
	sub.w	r2, r1
	bgt	.Lmod_store_ms:8

	mov.w	r1, r3			; carry overshoot in r3 <= 0
.Lmod_adv:
	inc.b	r5h
	cmp.b	#162, r5h
	bhs	.Lmod_finish:8

	mov.b	@wspr_ram+WSPR_OFF_BRES:24, r1l
	mov.w	#683, r2
	mov.b	r1l, r1l
	bne	.Lmod_b_inc:8
	mov.w	#682, r2
.Lmod_b_inc:
	inc.b	r1l
	cmp.b	#3, r1l
	blo	.Lmod_b_st:8
	sub.b	r1l, r1l
.Lmod_b_st:
	mov.b	r1l, @wspr_ram+WSPR_OFF_BRES:24
	add.w	r2, r3
	ble	.Lmod_adv:8

	mov.w	r3, r1
	mov.b	#1, r0l			; set_ms(r1)
	jsr	@bb_sym_io:24
	mov.b	#2, r0l			; set_idx(r5h)
	mov.b	r5h, r0h
	jsr	@bb_sym_io:24
	mov.b	r5h, r0l
	jsr	@_wspr_unpack_sym:24
	bsr	wspr_apply_tone:16
	bra	.Ltick_ret:16

.Lmod_store_ms:
	mov.b	#1, r0l
	jsr	@bb_sym_io:24
	bra	.Ltick_ret:16

.Lmod_finish:
	mov.b	#2, r0l			; record sym_idx = 162 for status/diagnostics
	mov.b	r5h, r0h
	jsr	@bb_sym_io:24
	mov.b	@wspr_ram+WSPR_OFF_TX_COUNT:24, r0l
	cmp.b	#99, r0l
	bhs	.Lmod_fin_cancel:8
	inc.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_COUNT:24
.Lmod_fin_cancel:
	jsr	@bb_dds2_restore:24
	bset	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	jsr	@bb_tx_cancel:24
	mov.b	#WSPR_ST_TX_DRAIN, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16

.Ltx_swr_fault:
	jsr	@bb_dds2_restore:24
	jsr	@bb_tx_cancel:24
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	bra	.Ltx_swr_skip:8

.Ltx_classify_abort:
	jsr	@bb_dds2_restore:24
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#WSPR_N_PLL, r0l
	btst	#6, @swr_display_flags:24
	bne	.Ltx_ab_sticky:8
	btst	#0, @io_porti:24
	beq	.Ltx_ab_sticky:8
	btst	#4, @swr_display_flags:24
	beq	.Ltx_ab_chk_key:8
.Ltx_swr_skip:
	bsr	.Lskip_cur_band:16
	beq	.Ltx_ab_swr_stop:8
	bset	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#WSPR_N_BAND_SWR, r0l
	bra	.Ltx_ab_pub:8
.Ltx_ab_swr_stop:
	mov.b	#WSPR_N_SWR, r0l
.Ltx_ab_sticky:
	bsr	wspr_set_sticky_notice:16
	mov.b	#WSPR_ST_TX_DRAIN, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16
.Ltx_ab_chk_key:
	mov.b	#WSPR_N_STOP, r0l
	mov.l	@held_keys:24, er1
	bne	.Ltx_ab_pub:8
	sub.l	er0, er0
	mov.b	#1, r1l
	jsr	@bb_vfo_check_drift:24
	cmp.b	#1, r0l
	beq	.Ltx_ab_stop_n:8
	mov.b	#WSPR_N_INT, r0l
	bra	.Ltx_ab_pub:8
.Ltx_ab_stop_n:
	mov.b	#WSPR_N_STOP, r0l
.Ltx_ab_pub:
	bsr	wspr_set_notice:16
	mov.b	#WSPR_ST_TX_DRAIN, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16

; --- STATE_TX_DRAIN ---
.Lst_tx_drain:
	mov.l	@held_keys:24, er0
	bne	.Ldr_cancel:8
	sub.l	er0, er0
	mov.b	#1, r1l
	jsr	@bb_vfo_check_drift:24
	cmp.b	#1, r0l
	bne	.Ldr_chk_rx:8
.Ldr_cancel:
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#WSPR_N_STOP, r0l
	bsr	wspr_set_notice:16
.Ldr_chk_rx:
	jsr	@bb_rx_drained:24
	beq	.Ltick_ret:16

	btst	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Ldr_to_idle:8
	btst	#6, @swr_display_flags:24
	bne	.Ldr_to_idle:8
	btst	#4, @swr_display_flags:24
	bne	.Ltick_ret:16

	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	sub.b	r0l, r0l
	mov.b	#0xff, r1l
	bsr	wspr_tune_next_band:16
	cmp.b	#0, r0l
	beq	.Ldr_to_idle:8
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16

.Ldr_to_idle:
	mov.l	#wspr_ram, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)
	mov.b	r0l, @(WSPR_OFF_UI_MODE:16, er1)
	mov.b	r0l, @(WSPR_OFF_MULTI_HELD:16, er1)
	mov.b	r0l, @(WSPR_OFF_ARM_FLAGS:16, er1)
	jsr	@bb_vfo_restore:24
	mov.b	#WSPR_CLIENT_ID, r0l
	jsr	@bb_session_release:24

.Ltick_ret:
	ldm.l	@er7+, er4-er5
	rts

.Lskip_cur_band:
	btst	#1, @wspr_ram+WSPR_OFF_CFG_HOP:24
	beq	.Lscb_abort:8
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SWR_BAND:24
	jsr	@_wspr_band_bit:24
	mov.l	#wspr_ram, er2
	mov.w	@(WSPR_OFF_SKIP_MASK:16, er2), r1
	or.w	r0, r1
	mov.w	r1, @(WSPR_OFF_SKIP_MASK:16, er2)
	not.w	r0
	mov.w	@(WSPR_OFF_RUN_MASK:16, er2), r1
	and.w	r0, r1
	mov.w	r1, @(WSPR_OFF_RUN_MASK:16, er2)
	beq	.Lscb_abort:8
	mov.b	#1, r0l
	rts
.Lscb_abort:
	sub.b	r0l, r0l
	rts

	.section .rodata
	.align 2
wspr_tool_label:
	.byte	4
	.ascii	"WSPR "
