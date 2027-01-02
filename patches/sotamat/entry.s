; SOTAmāt FT8 Self-Spotter core FSM and MODS tool on top of patches/beacon-bus.
; Delegates UTC clock, AD9834 DDS2 SPI/FSK keying & glitch-free restore,
; VFO/mode/clarifier/BFO snapshot & restore, TX-bus Owner 3 supervision,
; FC-50/ATU pre-spot tuning, and sustained 3:1 SWR abort to beacon-bus.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "patches/sotamat/smat_defs.inc"
	.text
	.align 2

	.global _smat_tool
	.global _smat_tick
	.global smat_arm_or_spot
	.global smat_begin_spot
	.global smat_request_stop
	.global smat_sync_slot
	.global smat_apply_tone
	.global smat_recalc_eff_pwr
	.global smat_select_band
	.global smat_check_band_legal
	.global smat_start_tune
	.global smat_set_notice
	.global smat_set_sticky_notice
	.global smat_restore_vfo
	.global smat_secs_to_slot
	.global smat_band_names
	.global smat_rpts_counts

	.equ NOTICE_TICKS, 220		; 2.2 s notice toast

; ---------------------------------------------------------------------------
; _smat_tool (Function Pages MODS extended slot 8, 0x49E88; TOOL:SMAT, 0xaa)
; ---------------------------------------------------------------------------
_smat_tool:
	cmp.b	#0, r0l
	bne	.Lt_sel:8
	mov.l	#smat_tool_label, er2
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
	mov.w	#0x5258, r0		; "RX" -> close F-LIST and call RUN_RX
	rts
.Lt_run:
	cmp.b	#7, r0l			; RUN_RX
	beq	.Lt_toggle:8
	cmp.b	#8, r0l			; SHORTCUT
	beq	.Lt_toggle:8
	sub.w	r0, r0
	rts
.Lt_toggle:
	jsr	@smat_ensure_init:24
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	beq	.Lt_arm:8
	mov.b	#SMAT_N_STOP, r0l
	bsr	smat_request_stop:16
	mov.b	#1, r0l
	rts
.Lt_arm:
	sub.b	r0l, r0l		; from_cat = 0
	bsr	smat_arm_or_spot:16
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; smat_secs_to_slot -> r0l = seconds until next 15s UTC boundary (0..15)
; Preserves er3-er6. Clobbers er0-er2.
; ---------------------------------------------------------------------------
smat_secs_to_slot:
	jsr	@bb_utc_get:24		; r1h = utc_s
	mov.b	r1h, r0l
.Lsts_mod:
	cmp.b	#15, r0l
	blo	.Lsts_rem:8
	add.b	#-15, r0l
	bra	.Lsts_mod:8
.Lsts_rem:
	mov.b	r0l, r0l
	beq	.Lsts_at0:8
	mov.b	#15, r0h
	sub.b	r0l, r0h
	mov.b	r0h, r0l
	rts
.Lsts_at0:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; smat_sync_slot: snap shared UTC clock to 15s boundary (:00/:15/:30/:45).
; ---------------------------------------------------------------------------
smat_sync_slot:
	mov.b	#1, r0l			; kind 1 = 15s FT8 slot
	jsr	@bb_utc_sync_slot:24
	mov.b	#0xff, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SLOT:24
	rts

smat_restore_vfo:
	jmp	@bb_vfo_restore:24

; ---------------------------------------------------------------------------
; Notice helpers
; ---------------------------------------------------------------------------
smat_set_notice:
	mov.b	r0l, @smat_ram+SMAT_OFF_NOTICE_CODE:24
	mov.b	#NOTICE_TICKS, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_NOTICE_TICKS:24
	bclr	#1, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	rts

smat_set_sticky_notice:
	mov.b	r0l, @smat_ram+SMAT_OFF_NOTICE_CODE:24
	mov.b	#0xff, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_NOTICE_TICKS:24
	bset	#1, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	rts

; ---------------------------------------------------------------------------
; smat_recalc_eff_pwr -> r0l = 5 or 10 W (clamped by stock 16-03/16-06)
; ---------------------------------------------------------------------------
smat_recalc_eff_pwr:
	mov.b	@smat_ram+SMAT_OFF_CFG_PWR:24, r0l
	sub.b	r0h, r0h
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r1l
	cmp.b	#9, r1l
	bne	.Lrep_go:8
	mov.b	#1, r0h			; 6m
.Lrep_go:
	sub.b	r1l, r1l		; force_5w = 0
	jsr	@bb_calc_eff_pwr:24
	mov.b	r0l, @smat_ram+SMAT_OFF_EFF_PWR:24
	rts

; ---------------------------------------------------------------------------
; Band table helpers
; ---------------------------------------------------------------------------
.Lband_usb_hz:
	extu.w	r0
	extu.l	er0
	mov.b	#12, r1l
	mulxu.b	r1l, r0
	extu.l	er0
	add.l	#smat_band_table, er0
	mov.l	@(8:16, er0), er0
	rts

.Lband_for_freq:
	mov.l	#smat_band_table, er1
	sub.b	r2l, r2l
.Lbff_lp:
	mov.l	@(0:16, er1), er3
	cmp.l	er3, er0
	blo	.Lbff_nxt:8
	mov.l	@(4:16, er1), er3
	cmp.l	er3, er0
	bls	.Lbff_hit:8
.Lbff_nxt:
	add.l	#12, er1
	inc.b	r2l
	cmp.b	#SMAT_BAND_COUNT, r2l
	blo	.Lbff_lp:8
	mov.b	#4, r0l			; default 20m (14.074)
	rts
.Lbff_hit:
	mov.b	r2l, r0l
	rts

smat_check_band_legal:
	bsr	.Lband_usb_hz:8
	add.l	#1500, er0
	jmp	@bb_check_band_legal:24

smat_select_band:
	mov.b	r0l, @smat_ram+SMAT_OFF_CUR_BAND:24
	sub.b	r0h, r0h
	mov.b	r0h, @smat_ram+SMAT_OFF_TUNED_CUR:24
	bsr	.Lband_usb_hz:8
	mov.l	er0, @-er7
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0l
	bsr	smat_check_band_legal:8
	mov.b	r0l, @smat_ram+SMAT_OFF_BAND_LEGAL:24
	bsr	smat_recalc_eff_pwr:16
	mov.l	@er7+, er1		; er1 = rx_freq
	mov.b	#3, r0l			; bb_freq_io set_rx + tune USB
	mov.b	#1, r0h
	jmp	@bb_freq_io:24

; Pick RF TX frequency = RX_FREQ + audio_offset (1000..2500 Hz)
.Lpick_tx_freq:
	mov.b	@smat_ram+SMAT_OFF_CFG_FREQ:24, r0l
	beq	.Lptf_rand:8
	cmp.b	#4, r0l
	bls	.Lptf_fixed:8
	mov.b	#2, r0l
.Lptf_fixed:
	mov.b	#5, r0h
	mulxu.b	r0h, r0
	add.b	#5, r0l
	bra	.Lptf_apply:8
.Lptf_rand:
	jsr	@bb_lfsr_next:24
	and.w	#0x00ff, r0
	mov.b	#13, r1l
	divxu.b	r1l, r0
	mov.b	r0h, r0l
	add.b	#10, r0l		; 10..22 (1000..2200 Hz)
.Lptf_apply:
	mov.b	r0l, @smat_ram+SMAT_OFF_CUR_OFF_IDX:24
	mov.b	#100, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	mov.l	er0, @-er7
	mov.b	#2, r0l			; get_rx
	jsr	@bb_freq_io:24
	mov.l	@er7+, er1
	add.l	er0, er1		; er1 = tx_freq
	mov.b	#1, r0l			; set_tx
	jsr	@bb_freq_io:24
	mov.l	er1, er0
	rts

; smat_apply_tone(r0l = tone 0..7)
smat_apply_tone:
	and.b	#0x07, r0l
	mov.b	r0l, r0h
	mov.b	#3, r0l			; bb_sym_io set_tone
	mov.w	r0, @-er7
	jsr	@bb_sym_io:24
	mov.w	@er7+, r0
	mov.b	r0h, r0l
	shll.b	r0l
	extu.w	r0
	extu.l	er0
	mov.w	@(smat_dds2_tone_deltas:24, er0), r1
	extu.l	er1
	mov.l	er1, er0
	jmp	@bb_dds2_apply_delta:24

; ---------------------------------------------------------------------------
; smat_request_stop(r0l = notice_code)
; ---------------------------------------------------------------------------
smat_request_stop:
	mov.w	r0, @-er7
	mov.l	#smat_ram, er3
	sub.b	r0l, r0l
	mov.b	r0l, @(SMAT_OFF_UI_MODE:16, er3)
	mov.b	r0l, @(SMAT_OFF_SPOT_ACTIVE:16, er3)
	bclr	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24

	mov.b	@(SMAT_OFF_STATE:16, er3), r0l
	beq	.Lrs_idle:8
	cmp.b	#SMAT_ST_ARMED, r0l
	beq	.Lrs_armed:8

	; TX_WAIT, TX_MOD, TX_DRAIN, or TUNING: cancel RF and drain
	bclr	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	jsr	@bb_tx_cancel:24
	mov.b	#SMAT_ST_TX_DRAIN, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bra	.Lrs_notice:8

.Lrs_armed:
	jsr	@bb_vfo_restore:24
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	mov.b	#SMAT_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	bra	.Lrs_notice:8

.Lrs_idle:
	mov.w	@er7+, r0
	rts

.Lrs_notice:
	mov.w	@er7+, r0
	mov.b	r0l, r0l
	beq	.Lrs_done:8
	cmp.b	#SMAT_N_SWR, r0l
	beq	.Lrs_sticky:8
	cmp.b	#SMAT_N_PLL, r0l
	beq	.Lrs_sticky:8
	bsr	smat_set_notice:16
	rts
.Lrs_sticky:
	bsr	smat_set_sticky_notice:16
.Lrs_done:
	rts

; ---------------------------------------------------------------------------
; smat_arm_or_spot(r0l = from_cat: 0=panel, 1=CAT SF1) -> r0l = 1 OK, 0 busy
; ---------------------------------------------------------------------------
smat_arm_or_spot:
	stm.l	er4-er5, @-er7
	mov.b	r0l, r4l
	jsr	@smat_ensure_init:24

	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	bne	.Laos_busy:16

	; Verify RX idle + TX-bus Owner 3 idle
	mov.b	#0x01, r0l		; bit 0 = check tx-bus + Owner 3
	jsr	@bb_check_rx_idle:24
	beq	.Laos_busy:16

	; Claim exclusive beacon-bus session (mutual exclusion with wspr-beacon!)
	mov.b	#SMAT_CLIENT_ID, r0l
	jsr	@bb_session_claim:24
	beq	.Laos_busy:16

	; Snapshot active QSO VFO (freq, mode, clarifier, BFOs, enc1) + flush FRAM
	sub.b	r0l, r0l		; flush_both = 0
	jsr	@bb_vfo_snapshot:24	; er0 = saved QSO freq Hz

	; Select FT8 band matching current QSO frequency (default 20m)
	bsr	.Lband_for_freq:16
	bsr	smat_select_band:16

	; Reset runtime session fields
	mov.l	#smat_ram, er3
	sub.b	r0l, r0l
	mov.b	r0l, @(SMAT_OFF_SPOT_ACTIVE:16, er3)
	mov.b	r0l, @(SMAT_OFF_BURST_DONE:16, er3)
	mov.b	r0l, @(SMAT_OFF_UI_MODE:16, er3)
	mov.b	@(SMAT_OFF_ARM_FLAGS:16, er3), r0l
	and.b	#0xd1, r0l		; clear DRAIN_REARM, REENCODE, PEND_TUNE
	mov.b	r0l, @(SMAT_OFF_ARM_FLAGS:16, er3)
	mov.b	#0xff, r0l
	mov.b	r0l, @(SMAT_OFF_LAST_SLOT:16, er3)

	mov.b	#4, r0l			; bb_sym_io reset
	mov.b	#0xff, r0h
	sub.w	r1, r1
	jsr	@bb_sym_io:24

	mov.b	@smat_ram+SMAT_OFF_CFG_RPTS:24, r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(smat_rpts_counts:24, er0), r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_BURST_TOT:24

	; CAT launch requires legal band & valid encoded message
	mov.b	r4l, r4l
	beq	.Laos_panel:8
	mov.b	@smat_ram+SMAT_OFF_BAND_LEGAL:24, r0l
	beq	.Laos_cat_oob:8
	jsr	@smat_format_and_encode:24
	mov.b	r0l, r0l
	beq	.Laos_cat_noid:8
	mov.b	#SMAT_ST_ARMED, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bsr	smat_begin_spot:16
	mov.b	#1, r0l
	ldm.l	@er7+, er4-er5
	rts

.Laos_cat_oob:
	mov.b	#SMAT_N_OOB, r0l
	bra	.Laos_rel_fail:8
.Laos_cat_noid:
	mov.b	#SMAT_N_NOID, r0l
.Laos_rel_fail:
	mov.w	r0, @-er7
	jsr	@bb_vfo_restore:24
	mov.b	#SMAT_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.w	@er7+, r0
	bsr	smat_set_notice:16
	bra	.Laos_fail:8

.Laos_panel:
	mov.b	#SMAT_ST_ARMED, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bset	#SMAT_AF_WAIT_REL, @smat_ram+SMAT_OFF_ARM_FLAGS:24

	mov.b	@smat_ram+SMAT_OFF_CALL_VALID:24, r0l
	bne	.Laos_chk_code:8
	bset	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	jsr	@smat_ui_open_call:24
	bra	.Laos_ok:8

.Laos_chk_code:
	btst	#SMAT_AF_CUSTOM_MSG, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	bne	.Laos_enc:8
	mov.b	@smat_ram+SMAT_OFF_SUF_LEN:24, r0l
	bne	.Laos_enc:8
	jsr	@smat_ui_open_code:24
	bra	.Laos_ok:8

.Laos_enc:
	bset	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
.Laos_ok:
	mov.b	#1, r0l
	ldm.l	@er7+, er4-er5
	rts

.Laos_busy:
	mov.b	#SMAT_N_BUSY, r0l
	bsr	smat_set_notice:16
.Laos_fail:
	sub.b	r0l, r0l
	ldm.l	@er7+, er4-er5
	rts

; ---------------------------------------------------------------------------
; smat_begin_spot -> r0l = 1 started, 0 refused
; ---------------------------------------------------------------------------
smat_begin_spot:
	mov.l	#smat_ram, er3
	mov.b	@(SMAT_OFF_BAND_LEGAL:16, er3), r0l
	beq	.Lbs_oob:8
	btst	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	bne	.Lbs_valid:8
	mov.b	@(SMAT_OFF_MSG_VALID:16, er3), r0l
	beq	.Lbs_noid:8
.Lbs_valid:
	sub.b	r0l, r0l
	mov.b	r0l, @(SMAT_OFF_BURST_DONE:16, er3)
	mov.b	r0l, @(SMAT_OFF_UI_MODE:16, er3)
	mov.b	@(SMAT_OFF_CFG_RPTS:16, er3), r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(smat_rpts_counts:24, er0), r0l
	mov.b	r0l, @(SMAT_OFF_BURST_TOT:16, er3)
	mov.b	#0xff, r0l
	mov.b	r0l, @(SMAT_OFF_LAST_SLOT:16, er3)
	mov.b	#1, r0l
	mov.b	r0l, @(SMAT_OFF_SPOT_ACTIVE:16, er3)

	mov.b	@(SMAT_OFF_CFG_TUNE:16, er3), r0l
	beq	.Lbs_ret1:8
	mov.b	@(SMAT_OFF_TUNED_CUR:16, er3), r0l
	bne	.Lbs_ret1:8
	mov.l	@held_keys:24, er0
	bne	.Lbs_defer:8
	sub.b	r0l, r0l		; is_manual = 0
	bsr	smat_start_tune:16
	bra	.Lbs_ret1:8
.Lbs_defer:
	bset	#SMAT_AF_PEND_TUNE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
.Lbs_ret1:
	mov.b	#1, r0l
	rts
.Lbs_oob:
	mov.b	#SMAT_N_OOB, r0l
	bsr	smat_set_notice:16
	sub.b	r0l, r0l
	rts
.Lbs_noid:
	mov.b	#SMAT_N_NOID, r0l
	bsr	smat_set_notice:16
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; smat_start_tune(r0l = is_manual) -> r0l = 1 started, 0 denied
; ---------------------------------------------------------------------------
smat_start_tune:
	mov.b	@smat_ram+SMAT_OFF_BAND_LEGAL:24, r1l
	beq	.Lstn_deny:8
	mov.w	r0, @-er7		; save is_manual
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SAVED_BAND:24
	mov.b	#2, r0l			; bb_freq_io get_rx
	jsr	@bb_freq_io:24
	mov.l	er0, er2		; rx_freq_hz
	add.l	#1500, er0		; tune_rf_hz = dial + 1500 Hz
	mov.w	@er7+, r1
	mov.b	r1l, r1h		; r1h = is_manual
	mov.b	@smat_ram+SMAT_OFF_CFG_TUNE:24, r1l
	jsr	@bb_tune_start:24
	mov.b	r0l, r0l
	beq	.Lstn_deny:8
	mov.b	#SMAT_ST_TUNING, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	mov.b	#1, r0l
	rts
.Lstn_deny:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; _smat_tick (beacon-bus tick_slots[1], 0x59004)
;   Input: r0l = dt_ms (0..255), r0h = is_10ms_pulse (0/1).
;   Preserves er4-er6 and SP.
; ---------------------------------------------------------------------------
_smat_tick:
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r1
	cmp.w	#SMAT_RAM_MAGIC, r1
	bne	.Ltk_fast_ret:16

	stm.l	er4-er5, @-er7
	mov.w	r0, r4			; r4l = dt_ms, r4h = is_10ms

	; 1. Age 10 ms notice timer
	mov.b	r4h, r4h
	beq	.Ltb_no_10ms:8
	mov.b	@smat_ram+SMAT_OFF_NOTICE_TICKS:24, r0l
	beq	.Ltb_no_10ms:8
	cmp.b	#0xff, r0l
	beq	.Ltb_no_10ms:8
	dec.b	r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_NOTICE_TICKS:24
	bne	.Ltb_no_10ms:8
	mov.b	r0l, @smat_ram+SMAT_OFF_NOTICE_CODE:24
.Ltb_no_10ms:

	; 2. Deferred FT8 encode (only when IDLE or ARMED)
	btst	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Ltb_no_reenc:8
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bhi	.Ltb_no_reenc:8
	bclr	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	jsr	@smat_format_and_encode:24
.Ltb_no_reenc:

	; 3. Release wait-key-release latch once all keys released
	btst	#SMAT_AF_WAIT_REL, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Ltb_fsm:8
	mov.l	@held_keys:24, er0
	bne	.Ltb_fsm:8
	bclr	#SMAT_AF_WAIT_REL, @smat_ram+SMAT_OFF_ARM_FLAGS:24

.Ltb_fsm:
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	beq	.Ltb_ret:16
	cmp.b	#SMAT_ST_ARMED, r0l
	beq	.Lst_armed:16
	cmp.b	#SMAT_ST_TX_WAIT, r0l
	beq	.Lst_tx_wait:16
	cmp.b	#SMAT_ST_TX_MOD, r0l
	beq	.Lst_tx_mod:16
	cmp.b	#SMAT_ST_TX_DRAIN, r0l
	beq	.Lst_tx_drain:16
	cmp.b	#SMAT_ST_TUNING, r0l
	beq	.Lst_tuning:16
.Ltb_ret:
	ldm.l	@er7+, er4-er5
.Ltk_fast_ret:
	rts

; --- STATE 1: ARMED ---
.Lst_armed:
	; Check VFO dial spin / external VFO swap or CAT retune
	mov.b	#2, r0l			; get_rx
	jsr	@bb_freq_io:24
	sub.b	r1l, r1l		; skip_freq_chk = 0
	jsr	@bb_vfo_check_drift:24
	cmp.b	#1, r0l
	beq	.Larm_abort:16
	cmp.b	#2, r0l
	beq	.Larm_cancel_ext:16

	; Check RX idle environment
	sub.b	r0l, r0l
	jsr	@bb_check_rx_idle:24
	beq	.Larm_abort:16

	; Deferred pre-spot tune from front-panel [A] GO!
	btst	#SMAT_AF_PEND_TUNE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Larm_chk_ready:8
	mov.l	@held_keys:24, er0
	bne	.Ltb_ret:16
	bclr	#SMAT_AF_PEND_TUNE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	sub.b	r0l, r0l
	bsr	smat_start_tune:16
	bra	.Ltb_ret:16

.Larm_chk_ready:
	mov.l	#smat_ram, er3
	mov.b	@(SMAT_OFF_SPOT_ACTIVE:16, er3), r0l
	beq	.Ltb_ret:16
	mov.b	@(SMAT_OFF_UI_MODE:16, er3), r0l
	bne	.Ltb_ret:16
	mov.b	@(SMAT_OFF_MSG_VALID:16, er3), r0l
	beq	.Ltb_ret:16
	mov.b	@(SMAT_OFF_BAND_LEGAL:16, er3), r0l
	beq	.Ltb_ret:16

	jsr	@bb_utc_get:24		; r0l=synced, r1h=utc_s, r2=utc_ms
	mov.b	r0l, r0l
	beq	.Ltb_ret:16
	cmp.w	#900, r2
	bhs	.Ltb_ret:16
	mov.b	r1h, r0l
	sub.b	r0h, r0h
	mov.b	#15, r1l
	divxu.b	r1l, r0			; r0l = slot 0..3, r0h = rem 0..14
	mov.b	r0h, r0h
	bne	.Ltb_ret:16
	mov.b	@smat_ram+SMAT_OFF_LAST_SLOT:24, r1l
	cmp.b	r1l, r0l
	beq	.Ltb_ret:16

	mov.l	@held_keys:24, er1
	bne	.Ltb_ret:16

	; Latch slot, pick audio offset, start CW-U RF carrier via beacon-bus
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SLOT:24
	bsr	.Lpick_tx_freq:16	; er0 = tx_freq
	mov.l	er0, @-er7
	bsr	smat_recalc_eff_pwr:16
	mov.b	r0l, r1h
	mov.b	#SMAT_TX_WATCHDOG_S, r1l
	mov.l	@er7+, er0
	jsr	@bb_tx_start:24
	mov.b	r0l, r0l
	beq	.Larm_tx_fail:8
	bset	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	mov.b	#SMAT_ST_TX_WAIT, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bra	.Ltb_ret:16

.Larm_tx_fail:
	mov.b	#2, r0l
	jsr	@bb_freq_io:24
	mov.b	#1, r1l
	jsr	@bb_vfo_set:24
	mov.b	#SMAT_N_BUSY, r0l
	bsr	smat_request_stop:16
	bra	.Ltb_ret:16

.Larm_cancel_ext:
	mov.b	#2, r0l
	jsr	@bb_freq_io:24
	jsr	@bb_vfo_restore_ext:24
	mov.l	#smat_ram, er3
	sub.b	r0l, r0l
	mov.b	r0l, @(SMAT_OFF_STATE:16, er3)
	mov.b	r0l, @(SMAT_OFF_SPOT_ACTIVE:16, er3)
	mov.b	r0l, @(SMAT_OFF_UI_MODE:16, er3)
	mov.b	r0l, @(SMAT_OFF_ARM_FLAGS:16, er3)
	mov.b	#SMAT_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.b	#SMAT_N_INT, r0l
	bsr	smat_set_notice:16
	bra	.Ltb_ret:16

.Larm_abort:
	mov.b	#SMAT_N_INT, r0l
	bsr	smat_request_stop:16
	bra	.Ltb_ret:16

; --- STATE 2: TX_WAIT ---
.Lst_tx_wait:
	jsr	@bb_tx_status:24
	cmp.b	#3, r0l
	bne	.Ltx_lost:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltb_ret:16
	btst	#2, @io_phdr:24
	beq	.Ltb_ret:16

	jsr	@bb_dds2_begin:24
	mov.b	#4, r0l			; bb_sym_io reset
	mov.b	#0xff, r0h
	mov.w	#SMAT_SYM_MS, r1
	jsr	@bb_sym_io:24
	sub.b	r0l, r0l
	jsr	@smat_get_tone:24
	bsr	smat_apply_tone:16
	mov.b	#SMAT_ST_TX_MOD, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bra	.Ltb_ret:16

; --- STATE 3: TX_MOD (79 FT8 symbols @ 160 ms exact = 12.640 s) ---
.Lst_tx_mod:
	jsr	@bb_tx_status:24
	cmp.b	#3, r0l
	bne	.Ltx_lost:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltx_lost:16

	; Main dial spin aborts immediately
	sub.l	er0, er0
	mov.b	#1, r1l			; skip_freq_chk = 1 (check enc1 + vfo sel)
	jsr	@bb_vfo_check_drift:24
	cmp.b	#1, r0l
	beq	.Ltx_user_abort:16

	; 10 ms calibrated >= 3.0:1 SWR guard (500 ms settle + 500 ms sustained)
	mov.b	r4h, r4h
	beq	.Ltxm_step:8
	jsr	@bb_tx_swr_guard:24
	beq	.Ltxm_step:8
	mov.b	#SMAT_N_SWR, r0l
	bsr	smat_request_stop:16
	bra	.Ltb_ret:16

.Ltxm_step:
	mov.b	r4l, r4l
	beq	.Ltb_ret:16
	mov.b	#0, r0l			; bb_sym_io get -> r0l=idx, r1=sym_ms
	jsr	@bb_sym_io:24
	mov.b	r0l, r5l		; r5l = sym_idx
	sub.w	r2, r2
	mov.b	r4l, r2l
	sub.w	r2, r1			; r1 = sym_ms - dt_ms
	bgt	.Ltxm_store_ms:8

.Ltxm_adv:
	add.w	#SMAT_SYM_MS, r1
	inc.b	r5l
	cmp.b	#SMAT_SYM_COUNT, r5l
	bhs	.Ltxm_finish_burst:8
	cmp.w	#0, r1
	ble	.Ltxm_adv:8
	mov.b	#1, r0l			; set_ms(r1)
	jsr	@bb_sym_io:24
	mov.b	#2, r0l			; set_idx(r5l)
	mov.b	r5l, r0h
	jsr	@bb_sym_io:24
	mov.b	r5l, r0l
	jsr	@smat_get_tone:24
	bsr	smat_apply_tone:16
	bra	.Ltb_ret:16

.Ltxm_store_ms:
	mov.b	#1, r0l			; set_ms(r1)
	jsr	@bb_sym_io:24
	bra	.Ltb_ret:16

.Ltxm_finish_burst:
	jsr	@bb_dds2_restore:24
	jsr	@bb_tx_cancel:24
	bset	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	mov.b	#SMAT_ST_TX_DRAIN, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bra	.Ltb_ret:16

.Ltx_user_abort:
	mov.b	#SMAT_N_INT, r0l
	bsr	smat_request_stop:16
	bra	.Ltb_ret:16

.Ltx_lost:
	mov.b	@swr_display_flags:24, r0l
	btst	#4, r0l
	bne	.Ltxl_swr:8
	btst	#6, r0l
	bne	.Ltxl_pll:8
	mov.b	#SMAT_N_INT, r0l
	bra	.Ltxl_stop:8
.Ltxl_swr:
	mov.b	#SMAT_N_SWR, r0l
	bra	.Ltxl_stop:8
.Ltxl_pll:
	mov.b	#SMAT_N_PLL, r0l
.Ltxl_stop:
	bsr	smat_request_stop:16
	bra	.Ltb_ret:16

; --- STATE 5: TUNING (supervised by beacon-bus until confirmed RX drain) ---
.Lst_tuning:
	mov.b	r4h, r0l		; is_10ms_pulse
	sub.b	r0h, r0h		; foldback_80 = 0 (sotamat peak>=4 mode)
	jsr	@bb_tune_step:24
	cmp.b	#0, r0l
	beq	.Ltb_ret:16
	mov.b	r0l, r5l		; 1=OK, 2=BAD
	; Restore USB RX dial & return to ARMED
	mov.b	#2, r0l
	jsr	@bb_freq_io:24
	mov.b	#1, r1l
	jsr	@bb_vfo_set:24
	mov.b	#SMAT_ST_ARMED, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	cmp.b	#1, r5l
	bne	.Ltun_bad:8
	mov.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_TUNED_CUR:24
	mov.b	#SMAT_N_TUNE_OK, r0l
	bsr	smat_set_notice:16
	bra	.Ltb_ret:16
.Ltun_bad:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SPOT_ACTIVE:24
	mov.b	#SMAT_N_TUNE_BAD, r0l
	bsr	smat_set_notice:16
	bra	.Ltb_ret:16

; --- STATE 4: TX_DRAIN ---
.Lst_tx_drain:
	jsr	@bb_rx_drained:24
	beq	.Ltb_ret:16

	btst	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Ldr_full_stop:16
	bclr	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24

	; Completed one 12.64 s FT8 burst!
	mov.b	@smat_ram+SMAT_OFF_BURST_DONE:24, r0l
	inc.b	r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_BURST_DONE:24
	mov.b	@smat_ram+SMAT_OFF_BURST_TOT:24, r1l
	cmp.b	r1l, r0l
	bhs	.Ldr_all_sent:8

	; More bursts to go: return to USB RX dial & wait for next 15s slot
	mov.b	#2, r0l
	jsr	@bb_freq_io:24
	mov.b	#1, r1l
	jsr	@bb_vfo_set:24
	mov.b	#SMAT_ST_ARMED, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bra	.Ltb_ret:16

.Ldr_all_sent:
	jsr	@bb_vfo_restore:24
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	mov.b	r0l, @smat_ram+SMAT_OFF_SPOT_ACTIVE:24
	mov.b	#SMAT_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	mov.b	#SMAT_N_SENT, r0l
	bsr	smat_set_notice:16
	stm.l	er4-er6, @-er7
	jsr	@beep_key_click:24
	ldm.l	@er7+, er4-er6
	bra	.Ltb_ret:16

.Ldr_full_stop:
	jsr	@bb_vfo_restore:24
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	mov.b	#1, r0l
	jsr	@bb_tune_info:24	; clear any lingering tune_kind
	mov.b	#SMAT_CLIENT_ID, r0l
	jsr	@bb_session_release:24
	bra	.Ltb_ret:16

	.section .rodata
	.align 2
smat_tool_label:
	.byte	4
	.ascii	"SMAT "

smat_rpts_counts:
	.byte	3, 2, 4, 1		; Menu 19-28: 0=3x, 1=2x, 2=4x, 3=1x

smat_band_names:
	.ascii	"80M60M40M30M20M17M15M12M10M 6M"

	.align 2
smat_band_table:
	; min_hz,    max_hz,    usb_dial_hz
	.long	3500000,   4000000,   3573000	; 0: 80M
	.long	5250000,   5410000,   5357000	; 1: 60M
	.long	7000000,   7300000,   7074000	; 2: 40M
	.long	10100000,  10150000,  10136000	; 3: 30M
	.long	14000000,  14350000,  14074000	; 4: 20M
	.long	18068000,  18168000,  18100000	; 5: 17M
	.long	21000000,  21450000,  21074000	; 6: 15M
	.long	24890000,  24990000,  24915000	; 7: 12M
	.long	28000000,  29700000,  28074000	; 8: 10M
	.long	50000000,  54000000,  50313000	; 9: 6M
