; Standalone WSPR-2 Beacon core state machine, 1 ms TPU0 UTC clock,
; AD9834 DDS2 ping-pong 4-FSK modulator, USB RX dial <-> RF TX carrier
; switching, FC-50 / ATU pre-TX tuning with SWR early-stop, and MODS tool.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "include/rx_guards.inc"
	.include "include/tx_bus_probe.inc"
	.include "include/swr_math.inc"
	.include "include/swr_tuner_path.inc"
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

	.equ VFO_OFF_MODE, 0		; operating mode byte (+0 in 90 B VFO record, low nibble 1=USB)
	.equ VFO_OFF_CLAR, 2		; clarifier_flags offset inside 90 B VFO record
	.equ VFO_OFF_FREQ, 74		; frequency Hz offset inside 90 B VFO record
	.equ NOTICE_TICKS, 200		; 2.0 s notice duration (10 ms ticks)
	.equ SYNC_NOTICE_TICKS, 150	; 1.5 s sync banner

; ---------------------------------------------------------------------------
; _wspr_tool (Function Pages MODS extended slot 7, 0x49E84; TOOL:WSPR, 0xa9)
;   r0l == 0: copy length-prefixed label to @er1
;   r0l == 1: SELECT -> return 0x5258 ("RX") so Function Pages runs RUN_RX
;   r0l == 7 (RUN_RX) or 8 (SHORTCUT): toggle arm/stop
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
	mov.b	#1, r0l			; consume gesture even on refusal notice
	rts

; ---------------------------------------------------------------------------
; wspr_do_even_sync
;   Snaps UTC clock to :00 of an even minute (ms = 0, sec = 0, min &= 0xFE),
;   marks clock synced, clears TX_MIN/PRETUNE_MIN, and posts confirmation.
;   Preserves er4-er6. Clobbers er0-er1.
; ---------------------------------------------------------------------------
wspr_do_even_sync:
	mov.l	#wspr_ram, er1
	mov.b	@(WSPR_OFF_UTC_M:16, er1), r0l
	and.b	#0xfe, r0l		; force even minute
	mov.b	r0l, @(WSPR_OFF_UTC_M:16, er1)
	sub.w	r0, r0
	mov.b	r0l, @(WSPR_OFF_UTC_S:16, er1)
	mov.w	r0, @(WSPR_OFF_UTC_MS:16, er1)
	mov.b	@main_dial_counter:24, r0l
	mov.b	r0l, @(WSPR_OFF_PREV_TICK:16, er1)
	mov.b	#1, r0l
	mov.b	r0l, @(WSPR_OFF_SYNCED:16, er1)
	mov.b	#0xff, r0l
	mov.b	r0l, @(WSPR_OFF_TX_MIN:16, er1)
	mov.b	r0l, @(WSPR_OFF_PRETUNE_MIN:16, er1)
	mov.b	#WSPR_N_SYNC, r0l
	mov.b	r0l, @(WSPR_OFF_NOTICE_CODE:16, er1)
	mov.b	#SYNC_NOTICE_TICKS, r0l
	mov.b	r0l, @(WSPR_OFF_NOTICE_TICKS:16, er1)
	bclr	#1, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	rts

; ---------------------------------------------------------------------------
; Helper: .Lvfo_rec_from_flag -> er2 = vfo_a_record or vfo_b_record
;   Input: r0l bit 7 (0 = VFO-A, 0x80 = VFO-B). Preserves r0l.
; ---------------------------------------------------------------------------
.Lvfo_rec_from_flag:
	mov.l	#vfo_a_record, er2
	btst	#7, r0l
	beq	.Lvrf_ret:8
	mov.l	#vfo_b_record, er2
.Lvrf_ret:
	rts

; ---------------------------------------------------------------------------
; Helper: .Lrestore_bfos
;   Restores saved RAM Menu 11-07 SSB BFO and Menu 07-07 CW BFO (bits 1..0,
;   preserving upper bits of 0xff8d6e such as 07-10 CW wave shape).
;   Preserves er1-er6. Clobbers r0.
; ---------------------------------------------------------------------------
.Lrestore_bfos:
	mov.b	@wspr_ram+WSPR_OFF_SAVED_BFO:24, r0l
	mov.b	r0l, @menu_ssb_bfo:24
	mov.b	@wspr_ram+WSPR_OFF_SAVED_CW_BFO:24, r0l
	and.b	#0x03, r0l
	mov.b	@menu_cw_bfo:24, r0h
	and.b	#0xfc, r0h
	or.b	r0h, r0l
	mov.b	r0l, @menu_cw_bfo:24
	mov.b	@wspr_ram+WSPR_OFF_SAVED_CLAR:24, r0l
	and.b	#0x80, r0l
	mov.b	@vfo_a_record+VFO_OFF_CLAR:24, r0h
	and.b	#0x7f, r0h
	or.b	r0h, r0l
	mov.b	r0l, @vfo_a_record+VFO_OFF_CLAR:24
	rts

; ---------------------------------------------------------------------------
; Helper: wspr_restore_vfo
;   Restores saved VFO frequency, operating mode, clarifier, and BFO bytes
;   without dirtying FRAM. Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
wspr_restore_vfo:
	mov.b	@wspr_ram+WSPR_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@wspr_ram+WSPR_OFF_SAVED_FREQ:24, er0
	mov.l	er0, @(VFO_OFF_FREQ:16, er2)
	mov.b	@wspr_ram+WSPR_OFF_SAVED_MODE:24, r0l
	mov.b	r0l, @(VFO_OFF_MODE:16, er2)
	bsr	.Lrestore_bfos:16
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	jsr	@vfo_mark_dirty:24
	ldm.l	@er7+, er4-er6
	rts

; ---------------------------------------------------------------------------
; Helpers: .Lset_vfo_freq_usb / .Lset_vfo_freq_cwu (er0 = freq Hz)
;   Writes er0 and USB (1) or CW-U (2) mode into borrowed VFO record and reloads.
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
.Lset_vfo_freq_cwu:
	mov.b	#0x02, r1l		; CW-U mode (matches TX Bus carrier + us-60m-vfo)
	bra	.Lset_vfo_freq_mode:8
.Lset_vfo_freq_usb:
	mov.b	#0x01, r1l		; USB mode (id = 1)
.Lset_vfo_freq_mode:
	mov.l	er0, @-er7
	mov.w	r1, @-er7
	mov.b	@wspr_ram+WSPR_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.w	@er7+, r1
	mov.l	@er7+, er0
	mov.l	er0, @(VFO_OFF_FREQ:16, er2)
	mov.b	@wspr_ram+WSPR_OFF_SAVED_MODE:24, r0l
	and.b	#0xf0, r0l
	or.b	r1l, r0l
	mov.b	r0l, @(VFO_OFF_MODE:16, er2)
	; Force RAM 11-07 SSB BFO = USB (0) and 07-07 CW BFO = USB (0, leaving
	; upper bits like 07-10 untouched) so RX stays USB and TX shows CWU.
	mov.b	@menu_ssb_bfo:24, r0l
	and.b	#0xfc, r0l
	mov.b	r0l, @menu_ssb_bfo:24
	mov.b	@menu_cw_bfo:24, r0l
	and.b	#0xfc, r0l
	mov.b	r0l, @menu_cw_bfo:24
	; Suppress Clarifier (RIT/XIT/TRX = vfo_a_record+2 bit 7, even on VFO-B)
	; while preserving bit 3 (FC-50 tuner-in) and all other bits.
	bclr	#7, @vfo_a_record+VFO_OFF_CLAR:24
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	jsr	@vfo_mark_dirty:24
	ldm.l	@er7+, er4-er6
	rts

; ---------------------------------------------------------------------------
; Helper: wspr_preview_band_freq (r0l = band_idx 0..10)
;   Updates active VFO display to band's WSPR USB RX dial during Band Editor.
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
wspr_preview_band_freq:
	jsr	@_wspr_band_center_hz:24
	sub.l	#1500, er0
	bra	.Lset_vfo_freq_usb:8

; ---------------------------------------------------------------------------
; Helpers: wspr_set_notice (2.0 s) / wspr_set_sticky_notice (until key press)
;   Input: r0l = notice_code. Preserves er1-er6.
; ---------------------------------------------------------------------------
wspr_set_notice:
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_CODE:24
	mov.b	#NOTICE_TICKS, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_TICKS:24
	bclr	#1, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	rts

wspr_set_sticky_notice:
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_CODE:24
	mov.b	#0xff, r0l		; 0xff = sticky until any key dismisses
	mov.b	r0l, @wspr_ram+WSPR_OFF_NOTICE_TICKS:24
	bset	#1, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	rts

; ---------------------------------------------------------------------------
; wspr_recalc_eff_pwr
;   Computes honest effective TX power (5 or 10 W) into WSPR_OFF_EFF_PWR:
;     - 5 W if Menu 19-20 == 0
;     - 5 W if Menu 19-21 == 4 (100% bench duty thermal clamp)
;     - 5 W if stock 16-03 HF OTHER (or 16-06 50M OTHER on 6m) < 10 W
;     - else 10 W.
;   Output: r0l = 5 or 10. Preserves er1-er6.
; ---------------------------------------------------------------------------
wspr_recalc_eff_pwr:
	mov.b	#5, r0l
	mov.b	@wspr_ram+WSPR_OFF_CFG_PWR:24, r0h
	beq	.Lrep_store:8
	mov.b	@wspr_ram+WSPR_OFF_CFG_DUTY:24, r0h
	cmp.b	#4, r0h			; 100% duty clamped to 5 W max
	beq	.Lrep_store:8
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0h
	cmp.b	#10, r0h
	beq	.Lrep_6m:8
	mov.b	@menu_hf_other_pwr:24, r0h
	bra	.Lrep_chk:8
.Lrep_6m:
	mov.b	@menu_50m_other_pwr:24, r0h
.Lrep_chk:
	cmp.b	#10, r0h
	blo	.Lrep_store:8
	mov.b	#10, r0l
.Lrep_store:
	mov.b	r0l, @wspr_ram+WSPR_OFF_EFF_PWR:24
	rts

; ---------------------------------------------------------------------------
; wspr_request_stop (r0l = notice_code)
;   Immediately disarms if ARMED (restoring VFO), or cancels active TX/TUNE
;   and enters TX_DRAIN (deferring VFO restore until confirmed RX).
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
wspr_request_stop:
	mov.w	r0, @-er7		; save notice_code in r0l
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	bclr	#0, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bclr	#2, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	beq	.Lrs_already_idle:8
	cmp.b	#WSPR_ST_ARMED, r0l
	beq	.Lrs_from_armed:8

	; TX_WAIT, TX_MOD, TX_DRAIN, or TUNING: cancel active RF operation & drain
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	cmp.b	#WSPR_ST_TUNING, r0l
	bne	.Lrs_cancel_txb:8
	mov.b	@wspr_ram+WSPR_OFF_TUNE_KIND:24, r0l
	and.b	#0x03, r0l
	cmp.b	#1, r0l			; stock FC-50 tune active?
	bne	.Lrs_cancel_txb:8
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TUNE_KIND:24
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_handle_abort_request:24
	ldm.l	@er7+, er4-er6
	bra	.Lrs_to_drain:8
.Lrs_cancel_txb:
	mov.w	#TXB_WSPR_CANCEL, r0
	jsr	@tx_call:24
.Lrs_to_drain:
	mov.b	#WSPR_ST_TX_DRAIN, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.w	@er7+, r0
	bsr	wspr_set_notice:16
	rts

.Lrs_from_armed:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_MULTI_HELD:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	bsr	wspr_restore_vfo:16
	mov.w	@er7+, r0
	bsr	wspr_set_notice:16
	rts

.Lrs_already_idle:
	adds	#2, er7
	rts

; ---------------------------------------------------------------------------
; Helper: wspr_resolve_and_encode
;   Resolves callsign + grid per Menu 19-23 (AUTO / FRAM ONLY / CW CH5) and
;   encodes 162 symbols into wspr_ram+WSPR_OFF_PACKED using honest effective dBm.
;   Output: r0l = 1 OK, 0 missing/invalid. Preserves er4-er6.
; ---------------------------------------------------------------------------
wspr_resolve_and_encode:
	stm.l	er4-er6, @-er7
	bsr	wspr_recalc_eff_pwr:16
	mov.b	#37, r4h		; 5 W -> 37 dBm
	cmp.b	#10, r0l
	blo	.Lre_pwr_ok:8
	mov.b	#40, r4h		; 10 W -> 40 dBm
.Lre_pwr_ok:
	mov.b	@wspr_ram+WSPR_OFF_CFG_IDSRC:24, r4l
	cmp.b	#2, r4l			; 2 = CW CH5 only
	beq	.Lre_try_ch5:8

	; Try FRAM callsign/grid (for AUTO=0 or FRAM ONLY=1)
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	beq	.Lre_fram_empty:8
	mov.l	#wspr_ram+WSPR_OFF_CALL, er0
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r1l
	mov.b	r4h, r1h		; power_dbm
	mov.l	#wspr_ram+WSPR_OFF_GRID, er2
	jsr	@_wspr_encode:24
	cmp.b	#0, r0l
	beq	.Lre_fram_empty:8
	; Cache resolved FRAM callsign+grid into post-encode display buffer (0x60..0x6a)
	mov.l	#wspr_ram+WSPR_OFF_CALL, er2
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er3
	mov.b	#10, r0h
.Lre_cp_f:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lre_cp_f:8
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CLEN:24
	bra	.Lre_ok:16

.Lre_fram_empty:
	cmp.b	#1, r4l			; 1 = FRAM ONLY (do not fall back)
	beq	.Lre_fail:16

.Lre_try_ch5:
	; Read 52-byte CW keyer memory CH5 from FRAM 0x0676 into stack buffer
	sub.l	#64, er7		; [0..51]=CH5 FRAM, [52..57]=call6, [58..61]=grid4
	mov.w	#WSPR_CW_CH5_FRAM, r1
	mov.w	#52, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l		; byte 0 = populated length (0x00 or 0xff = empty)
	beq	.Lre_ch5_fail:8
	cmp.b	#0xff, r0l
	beq	.Lre_ch5_fail:8

	; ASCII text begins at offset +2 (50 chars)
	mov.l	er7, er0
	adds	#2, er0
	mov.b	#50, r1l
	mov.l	er7, er2
	add.l	#52, er2		; out_call6
	mov.l	er7, er3
	add.l	#58, er3		; out_grid4
	jsr	@_wspr_parse_call_grid:24
	cmp.b	#0, r0l
	beq	.Lre_ch5_fail:8

	mov.b	r0l, r5l		; save call_len across _wspr_encode
	mov.b	r0l, r1l		; call_len
	mov.b	r4h, r1h		; power_dbm
	mov.l	er7, er0
	add.l	#52, er0
	mov.l	er7, er2
	add.l	#58, er2
	jsr	@_wspr_encode:24
	cmp.b	#0, r0l
	beq	.Lre_ch5_fail:8
	; Cache resolved CH5 callsign+grid into post-encode display buffer (0x60..0x6a)
	mov.l	er7, er2
	add.l	#52, er2
	mov.l	#wspr_ram+WSPR_OFF_DISP_CALL, er3
	mov.b	#10, r0h
.Lre_cp_c:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lre_cp_c:8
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

; ---------------------------------------------------------------------------
; wspr_check_band_legal (r0l = band_idx 0..10)
;   Tests stock TX band limits for band_idx without permanently altering VFO.
;   Output: r0l = 1 legal, 0 region-blocked. Preserves er4-er6.
; ---------------------------------------------------------------------------
wspr_check_band_legal:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r4l
	mov.b	@wspr_ram+WSPR_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	er2, er5		; borrowed VFO record ptr
	mov.l	@(VFO_OFF_FREQ:16, er5), er6	; save current freq
	mov.b	@(VFO_OFF_MODE:16, er5), r4h	; save current mode

	mov.b	r4l, r0l
	jsr	@_wspr_band_center_hz:24
	mov.l	er0, @(VFO_OFF_FREQ:16, er5)
	mov.b	r4h, r0l
	and.b	#0xf0, r0l
	or.b	#0x02, r0l		; CW-U mode (matches TX Bus carrier + us-60m-vfo)
	mov.b	r0l, @(VFO_OFF_MODE:16, er5)
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	jsr	@tx_band_check_update:24
	mov.b	#0, r0l
	bcc	.Lcbl_chk_done:8
	mov.b	#1, r0l
.Lcbl_chk_done:
	mov.w	r0, @-er7
	jsr	@vfo_load_rx:24
	mov.w	@er7+, r0
	ldm.l	@er7+, er4-er6

	; Restore exact prior RAM VFO freq + mode
	mov.l	er6, @(VFO_OFF_FREQ:16, er5)
	mov.b	r4h, r1l
	mov.b	r1l, @(VFO_OFF_MODE:16, er5)
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldm.l	@er7+, er4-er6
	rts

; ---------------------------------------------------------------------------
; Helper: wspr_recompute_hop_active
;   Updates WSPR_OFF_HOP_ACTIVE (1 if popcount(RUN_MASK) >= 2, else 0).
;   Preserves er4-er6. Clobbers er0-er1.
; ---------------------------------------------------------------------------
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

; ---------------------------------------------------------------------------
; wspr_rebuild_run_mask (r0l = cur_vfo_band_idx or 0xff)
;   Builds WSPR_OFF_RUN_MASK from Menu 19-24 (WSPR BANDS) and resets SKIP_MASK,
;   INIT_COUNT, and HOP_ACTIVE. Output: r0l = 1 OK, 0 invalid/empty.
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
wspr_rebuild_run_mask:
	mov.b	r0l, r3h		; save cur VFO band idx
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

; ---------------------------------------------------------------------------
; wspr_tune_band_idx (r0l = band_idx 0..10)
;   Verifies TX band limits for band_idx, computes TX_FREQ (center + offset)
;   and RX_FREQ (center - 1500 Hz USB dial), tunes RAM VFO to USB RX_FREQ,
;   updates CUR_BAND / EFF_PWR / TUNED_CUR=0.
;   Output: r0l = 1 OK, 0 out-of-band. Preserves er4-er6.
; ---------------------------------------------------------------------------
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
	mov.l	er0, @wspr_ram+WSPR_OFF_RX_FREQ:24
	mov.l	er0, er6		; rx_freq
	jsr	@_wspr_pick_offset_hz:24
	; On 60m (5.366.200 MHz WRC-15 / US CW upper guard edge), fold positive
	; offsets downward so TX_FREQ stays inside 5.366.120..5.366.200 MHz!
	cmp.b	#2, r4l
	bne	.Ltbi_add_off:8
	mov.l	er0, er0
	ble	.Ltbi_add_off:8
	neg.l	er0
.Ltbi_add_off:
	add.l	er5, er0		; tx_freq = center_hz + offset_hz
	mov.l	er0, @wspr_ram+WSPR_OFF_TX_FREQ:24

	mov.l	er6, er0
	bsr	.Lset_vfo_freq_usb:16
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

; ---------------------------------------------------------------------------
; wspr_tune_next_band (r0l = is_initial, r1l = pref_band_idx or 0xff)
;   Selects the next eligible band from RUN_MASK per CFG_HOP (SEQ/RAND),
;   verifies stock TX band limits via wspr_tune_band_idx, dropping region-OOB
;   bands (e.g. 60m on stock US) and retrying until a legal band is tuned.
;   Output: r0l = 1 tuned OK, 0 no legal bands left. Preserves er4-er6.
; ---------------------------------------------------------------------------
wspr_tune_next_band:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r4l		; is_initial
	mov.b	r1l, r4h		; pref_band
.Ltnb_loop:
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	beq	.Ltnb_none:16
	; On initial arm, prefer current VFO band if it is in RUN_MASK!
	mov.b	r4l, r4l
	beq	.Ltnb_advance:8
	cmp.b	#11, r4h
	bhs	.Ltnb_advance:8
	mov.b	r4h, r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r1
	and.w	r1, r0
	beq	.Ltnb_advance:8
	mov.b	r4h, r6l		; start right on current VFO band!
	bra	.Ltnb_try:8

.Ltnb_advance:
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	mov.b	#0xff, r1l		; initial without match -> start from lowest band
	mov.b	r4l, r4l
	bne	.Ltnb_sel:8
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r1l
.Ltnb_sel:
	mov.b	@wspr_ram+WSPR_OFF_CFG_HOP:24, r1h
	and.b	#1, r1h			; 0=SEQ, 1=RAND
	jsr	@_wspr_select_next_band:24
	cmp.b	#0xff, r0l
	beq	.Ltnb_none:16
	mov.b	r0l, r6l		; candidate band idx

.Ltnb_try:
	mov.b	r6l, r0l
	bsr	wspr_tune_band_idx:16
	cmp.b	#0, r0l
	bne	.Ltnb_ok:8

	; Out-of-band in this radio region: clear bit from RUN_MASK and retry!
	mov.b	r6l, r0l
	jsr	@_wspr_band_bit:24
	not.w	r0
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r1
	and.w	r0, r1
	mov.w	r1, @wspr_ram+WSPR_OFF_RUN_MASK:24
	mov.b	#0xff, r4h
	bra	.Ltnb_loop:8

.Ltnb_ok:
	; Recompute INIT_COUNT (on initial) and HOP_ACTIVE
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
; wspr_try_arm (r0l = from_cat: 0 panel, 1 CAT)
;   Validates TX Bus Owner 3 (0.11+), RX idle guards, 05-10 TOT != 1 min,
;   ATAS multi-band guard, band/preset mask, and callsign/grid.
;   On front-panel launch with no callsign/grid yet, guides operator directly
;   into the on-radio Callsign/Grid editor instead of refusing!
;   Output: r0l = 1 armed, 0 refused. Preserves er4-er6.
; ---------------------------------------------------------------------------
wspr_try_arm:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r4l		; save from_cat
	jsr	@wspr_ensure_init:24

	; Must be IDLE
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	bne	.Larm_busy:16

	; Require TX Bus 0.11+ (Owner 3 + pre-tune support) and idle across all owners
	mov.w	@tx_abi:24, r0
	cmp.w	#TXB_ABI_MAGIC, r0
	bne	.Larm_busy:16
	mov.w	#TXB_WSPR_PROBE, r0
	jsr	@tx_call:24
	cmp.w	#TXB_WSPR_PROBE_OK, r0
	bne	.Larm_busy:16
	bsr	wspr_tx_bus_busy:16
	bne	.Larm_busy:16
	mov.w	#TXB_WSPR_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#0, r0l
	bne	.Larm_busy:16

	; Check stock 05-10 / 05-14 TX TOT != 1 MIN (110.6 s WSPR needs >= 2 MIN or OFF!)
	mov.b	@menu_tx_tot_minutes:24, r0l
	and.b	#0x1f, r0l
	cmp.b	#1, r0l
	beq	.Larm_tot:16

	; RX idle, simplex plain VFO, PANEL connected, PLL locked, no Hi-SWR
	mov.b	@panel_link:24, r0l
	and.b	#0x90, r0l
	cmp.b	#0x80, r0l
	bne	.Larm_busy:16
	mov.b	@vfo_memory_mode_flags:24, r0l
	and.b	#0x7e, r0l		; must be plain VFO
	bne	.Larm_busy:16
	mov.b	@proc_eq_and_split_flags:24, r0l
	btst	#4, r0l			; refuse SPLIT
	bne	.Larm_busy:16
	btst	#0, @io_porti:24	; raw PLL lock
	beq	.Larm_busy:16
	mov.l	#wspr_arm_guards, er2
	bsr	wspr_rx_guard_walk:16
	beq	.Larm_busy:16

	; Snapshot active VFO record and current VFO band index (0..10 or 0xff)
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x80, r0l
	mov.b	r0l, r4h		; saved_vfo_sel
	bsr	.Lvfo_rec_from_flag:16
	mov.l	er2, er5		; active VFO record ptr
	mov.l	@(VFO_OFF_FREQ:16, er5), er6
	mov.l	er6, er0
	jsr	@_wspr_find_band_idx:24
	mov.b	r0l, r3h		; cur_vfo_band_idx (0..10 or 0xff)

	; Build RUN_MASK from Menu 19-24 (CURRENT / presets / CUSTOM)
	bsr	wspr_rebuild_run_mask:16
	cmp.b	#0, r0l
	beq	.Larm_band:16

	; Guard ATAS-120A (16-15 == 2): refuse multi-band hopping (allow single-band!)
	mov.b	@tuner_select:24, r0l
	and.b	#0x07, r0l
	cmp.b	#2, r0l
	bne	.Larm_chk_id:8
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	bne	.Larm_atas:16

.Larm_chk_id:
	; Resolve callsign & grid and encode 162 WSPR-2 symbols
	mov.w	r3, @-er7		; save cur VFO band idx (r3h)
	bsr	wspr_resolve_and_encode:16
	mov.b	r0l, r3l		; 1=ID valid, 0=missing
	cmp.b	#0, r3l
	bne	.Larm_id_ok:8
	; From CAT: refuse missing callsign cleanly. From panel: enter Callsign Editor!
	mov.b	r4l, r4l
	bne	.Larm_noid_pop:16
.Larm_id_ok:
	mov.w	r3, @-er7		; push id_valid in r3l

	; Snapshot saved VFO state before touching RAM VFO
	mov.l	#wspr_ram, er3
	mov.b	r4h, @(WSPR_OFF_SAVED_VFO:16, er3)
	mov.l	er6, @(WSPR_OFF_SAVED_FREQ:16, er3)
	mov.b	@(VFO_OFF_MODE:16, er5), r0l
	mov.b	r0l, @(WSPR_OFF_SAVED_MODE:16, er3)
	mov.b	@vfo_a_record+VFO_OFF_CLAR:24, r0l
	mov.b	r0l, @(WSPR_OFF_SAVED_CLAR:16, er3)
	mov.b	@menu_ssb_bfo:24, r0l
	mov.b	r0l, @(WSPR_OFF_SAVED_BFO:16, er3)
	mov.b	@menu_cw_bfo:24, r0l
	mov.b	r0l, @(WSPR_OFF_SAVED_CW_BFO:16, er3)
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	r0l, @(WSPR_OFF_ENC1_SNAP:16, er3)

	; Settle existing VFO saves for BOTH VFOs before placing temporary WSPR Hz in RAM.
	mov.b	@dial_motion_flags:24, r0l
	and.b	#0xf0, r0l
	beq	.Larm_no_flush:16
	stm.l	er4-er6, @-er7
	mov.b	@dial_motion_flags:24, r0l
	and.b	#0xa0, r0l
	cmp.b	#0xa0, r0l
	bne	.Larm_flush_act:8
	btst	#7, @proc_eq_and_split_flags:24
	bne	.Larm_flush_a:8
	jsr	@vfo_load_b:24
	bra	.Larm_flush_inact:8
.Larm_flush_a:
	jsr	@vfo_load_a:24
.Larm_flush_inact:
	jsr	@vfo_flush_to_fram:24
	jsr	@vfo_load_rx:24
	jsr	@vfo_save_to_fram:24
	bra	.Larm_flush_tail:8
.Larm_flush_act:
	jsr	@vfo_load_rx:24
	jsr	@vfo_flush_to_fram:24
.Larm_flush_tail:
	mov.b	@dial_motion_flags:24, r0l
	and.b	#0xf0, r0l
	beq	.Larm_flush_done:8
	jsr	@vfo_load_rx:24
	jsr	@vfo_flush_to_fram:24
.Larm_flush_done:
	ldm.l	@er7+, er4-er6
.Larm_no_flush:
	; Suppress Clarifier AFTER FRAM flush (zero FRAM pollution) and BEFORE band check
	bclr	#7, @vfo_a_record+VFO_OFF_CLAR:24
	; Tune to first eligible band (USB RX dial + region OOB filter)
	mov.w	@er7+, r2		; r2l = id_valid
	mov.w	@er7+, r3		; r3h = cur VFO band idx
	mov.w	r2, @-er7		; keep id_valid
	mov.b	r3h, r1l
	mov.b	#1, r0l			; is_initial = 1
	bsr	wspr_tune_next_band:16
	mov.w	@er7+, r2		; r2l = id_valid
	cmp.b	#0, r0l
	beq	.Larm_oob:16

	; Reset session counters & enter ARMED state!
	mov.l	#wspr_ram, er1
	sub.l	er0, er0
	mov.l	er0, @(WSPR_OFF_DDS2_BASE:16, er1)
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
	mov.b	r0l, @(WSPR_OFF_LAST_SWR:16, er1)

	; Panel arm waits for opening key release; CAT arm monitors immediately
	mov.b	#1, r0l
	mov.b	r4l, r4l
	beq	.Larm_set_af:8
	sub.b	r0l, r0l
.Larm_set_af:
	mov.b	r0l, @(WSPR_OFF_ARM_FLAGS:16, er1)
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)

	; If front-panel arm had no callsign yet, jump straight into Callsign Editor!
	mov.b	r2l, r2l
	bne	.Larm_done_ok:8
	jsr	@wspr_ui_enter_first_setup:24

.Larm_done_ok:
	jsr	@beep_key_click:24
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Larm_noid_pop:
	adds	#2, er7
	mov.b	#WSPR_N_NOID, r0l
	bra	.Larm_fail_notice:8

.Larm_oob:
	bsr	wspr_restore_vfo:16
.Larm_band:
	mov.b	#WSPR_N_BAND, r0l
	bra	.Larm_fail_notice:8
.Larm_tot:
	mov.b	#WSPR_N_TOT, r0l
	bra	.Larm_fail_sticky:8
.Larm_atas:
	mov.b	#WSPR_N_ATAS, r0l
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
; wspr_start_tune (r0l = is_manual: 1 from [B] TUNE softkey, 0 quiet-gap auto)
;   Launches either stock FC-50 tune or TX Bus Owner 3 pre-tune carrier (0x0304)
;   on the current band's WSPR RF carrier (TX_FREQ).
;   Output: r0l = 1 started, 0 refused/unavailable. Preserves er4-er6.
; ---------------------------------------------------------------------------
wspr_start_tune:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r4l		; is_manual (0 or 1)
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_ARMED, r0l
	bne	.Lst_deny:16

	; Determine tune kind: 1 = FC-50, 2 = ATU carrier (r4h = watts for ATU)
	mov.b	@wspr_ram+WSPR_OFF_CFG_TUNE:24, r5l
	mov.b	r4l, r4l
	bne	.Lst_pick_man:8
	; Quiet-gap auto-tune: 1 = FC-50, 2 = 5W, 3 = 8W, 4 = 10W
	cmp.b	#1, r5l
	beq	.Lst_try_fc50:8
	cmp.b	#2, r5l
	blo	.Lst_deny:16
	bra	.Lst_atu_watts:8

.Lst_pick_man:
	; Manual [TUNE]: if FC-50 is attached & IN, use FC-50; else ATU carrier
	bsr	wspr_tuner_path:16	; r0h = 2 if FC-50 IN
	cmp.b	#2, r0h
	beq	.Lst_do_fc50:8
	bra	.Lst_atu_watts:8

.Lst_try_fc50:
	bsr	wspr_tuner_path:16
	cmp.b	#2, r0h
	bne	.Lst_deny:16

.Lst_do_fc50:
	; Switch RAM VFO to WSPR TX_FREQ (CW-U) and trigger stock FC-50 tune cycle!
	mov.l	@wspr_ram+WSPR_OFF_TX_FREQ:24, er0
	bsr	.Lset_vfo_freq_cwu:16
	mov.l	#wspr_ram, er1
	mov.b	#1, r0l
	mov.b	r4l, r4l
	beq	.Lst_fc_kind:8
	or.b	#0x80, r0l		; bit 7 = manual
.Lst_fc_kind:
	mov.b	r0l, @(WSPR_OFF_TUNE_KIND:16, er1)
	sub.w	r0, r0
	mov.w	r0, @(WSPR_OFF_TUNE_TICKS:16, er1)
	mov.b	r0l, @(WSPR_OFF_TUNE_FAILED:16, er1)
	mov.b	#0xff, r0l
	mov.b	r0l, @(WSPR_OFF_LAST_SWR:16, er1)
	mov.b	@(WSPR_OFF_CUR_BAND:16, er1), r0l
	mov.b	r0l, @(WSPR_OFF_TUNE_BAND:16, er1)
	mov.b	#WSPR_ST_TUNING, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_start_tune:24
	ldm.l	@er7+, er4-er6
	bra	.Lst_ok:16

.Lst_atu_watts:
	; Resolve ATU carrier watts: OFF/ATU5 -> 5W, ATU8 -> 8W, ATU10 -> 10W
	mov.b	#5, r4h
	cmp.b	#3, r5l
	bne	.Lst_aw_10:8
	mov.b	#8, r4h
	bra	.Lst_do_atu:8
.Lst_aw_10:
	cmp.b	#4, r5l
	bne	.Lst_do_atu:8
	mov.b	#10, r4h

.Lst_do_atu:
	; Switch RAM VFO to WSPR TX_FREQ (CW-U) before starting Owner 3 pre-tune burst
	mov.l	@wspr_ram+WSPR_OFF_TX_FREQ:24, er0
	bsr	.Lset_vfo_freq_cwu:16
	mov.b	r4h, r1h		; watts (5/8/10)
	mov.b	#WSPR_TUNE_WATCHDOG_S, r1l ; 6 s max
	mov.w	#TXB_WSPR_TUNE_START, r0
	jsr	@tx_call:24
	mov.w	#TXB_WSPR_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Lst_atu_refused:8

	mov.l	#wspr_ram, er1
	mov.b	#2, r0l
	mov.b	r4l, r4l
	beq	.Lst_atu_kind:8
	or.b	#0x80, r0l
.Lst_atu_kind:
	mov.b	r0l, @(WSPR_OFF_TUNE_KIND:16, er1)
	sub.w	r0, r0
	mov.w	r0, @(WSPR_OFF_TUNE_TICKS:16, er1)
	mov.b	r0l, @(WSPR_OFF_SWR_STABLE:16, er1)
	mov.b	r0l, @(WSPR_OFF_SWR_PEAK:16, er1)
	mov.b	r0l, @(WSPR_OFF_TUNE_FAILED:16, er1)
	mov.b	#0xff, r0l
	mov.b	r0l, @(WSPR_OFF_LAST_SWR:16, er1)
	mov.b	@(WSPR_OFF_CUR_BAND:16, er1), r0l
	mov.b	r0l, @(WSPR_OFF_TUNE_BAND:16, er1)
	mov.b	#WSPR_ST_TUNING, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)
.Lst_ok:
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Lst_atu_refused:
	; Restore RX_FREQ since ATU burst didn't start
	mov.l	@wspr_ram+WSPR_OFF_RX_FREQ:24, er0
	bsr	.Lset_vfo_freq_usb:16
.Lst_deny:
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; wspr_apply_tone (r0l = symbol 0..3)
;   Programs the inactive AD9834 DDS2 register (FREQ0 or FREQ1) with
;   base_word - wspr_tone_deltas[sym] via stock SPI driver, then flips PH3.
;   High-side 1st TX mixer inverts 1st IF (f_RF = f_1stLO - f_1stIF), so
;   decreasing DDS2 by delta raises transmitted RF by +1.4648 Hz * sym.
;   Hardware inverter between MAIN PH3 (FSK) and AD9834 FSELECT:
;     PH3 == 0 -> FSELECT == 1 -> FREQ1 (dds_3rd_lo_word) is active
;     PH3 == 1 -> FSELECT == 0 -> FREQ0 (dds_2nd_lo_word) is active
;   Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
wspr_apply_tone:
	and.b	#3, r0l
	mov.b	@wspr_ram+WSPR_OFF_CUR_TONE:24, r0h
	cmp.b	r0h, r0l
	beq	.Lat_done:8
	mov.b	r0l, @wspr_ram+WSPR_OFF_CUR_TONE:24

	; target = wspr_dds2_base - wspr_tone_deltas[tone]
	sub.l	er1, er1
	mov.b	r0l, r1l
	add.l	#wspr_tone_deltas, er1
	sub.l	er0, er0
	mov.b	@er1, r0l
	mov.l	@wspr_ram+WSPR_OFF_DDS2_BASE:24, er1
	sub.l	er0, er1		; er1 = DDS2_BASE - delta (28-bit AD9834 word)

.Ldds2_write_and_flip:
	btst	#3, @io_phdr:24
	bne	.Lat_use_freq1:8

	; PH3 == 0 (FSELECT == 1 -> FREQ1 active): write inactive FREQ0, then PH3 = 1 (FSELECT = 0 -> FREQ0)
	mov.l	er1, @dds_2nd_lo_word:24
	bsr	.Ldds2_prog:8
	bset	#3, @io_phdr:24
	rts

.Lat_use_freq1:
	; PH3 == 1 (FSELECT == 0 -> FREQ0 active): write inactive FREQ1, then PH3 = 0 (FSELECT = 1 -> FREQ1)
	mov.l	er1, @dds_3rd_lo_word:24
	bsr	.Ldds2_prog:8
	bclr	#3, @io_phdr:24
.Lat_done:
	rts

.Ldds2_prog:
	stm.l	er4-er6, @-er7
	jsr	@port_a_select_dds_bus:24
	jsr	@dds_program_2nd_3rd_lo:24
	ldm.l	@er7+, er4-er6
	rts

; Glitch-free restore of both AD9834 FREQ0/FREQ1 to DDS2_BASE (while still in
; steady TX) and restoration of PH3 (FSELECT) to pre-TX SAVED_PH3. Idempotent.
.Lrestore_dds2_base:
	mov.l	@wspr_ram+WSPR_OFF_DDS2_BASE:24, er1
	beq	.Lrdb_ret:8
	sub.l	er0, er0
	mov.l	er0, @wspr_ram+WSPR_OFF_DDS2_BASE:24
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Lrdb_ph3:8
	mov.l	er1, @-er7
	bsr	.Ldds2_write_and_flip:8	; write inactive reg = base, switch active to base
	mov.l	@er7+, er1
	bsr	.Ldds2_write_and_flip:8	; write other (now inactive) reg = base (both == base)
.Lrdb_ph3:
	btst	#3, @wspr_ram+WSPR_OFF_SAVED_PH3:24
	beq	.Lrdb_clr:8
	bset	#3, @io_phdr:24
	rts
.Lrdb_clr:
	bclr	#3, @io_phdr:24
.Lrdb_ret:
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x0015DE, jsr): _wspr_tick
;   Wraps pll_lock_debounce_task (0x029AFC) in main_task_loop.
;   Fast-paths quiet RX in ~10 instructions when IDLE, unsynced, and no notice.
; ---------------------------------------------------------------------------
_wspr_tick:
	jsr	@pll_lock_debounce_task:24

	mov.l	er0, @-er7
	mov.w	@wspr_ram+WSPR_OFF_MAGIC:24, r0
	cmp.w	#WSPR_RAM_MAGIC, r0
	bne	.Ltick_fast_ret:8
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	bne	.Ltick_slow:8
	mov.b	@wspr_ram+WSPR_OFF_SYNCED:24, r0l
	bne	.Ltick_slow:8
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_TICKS:24, r0l
	bne	.Ltick_slow:8
.Ltick_fast_ret:
	mov.l	@er7+, er0
	rts

.Ltick_slow:
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	; --- 1. Advance 1 ms UTC clock from TPU0 main_dial_counter ---
	mov.l	#wspr_ram, er3
	mov.b	@main_dial_counter:24, r1l
	mov.b	@(WSPR_OFF_PREV_TICK:16, er3), r2l
	mov.b	r1l, @(WSPR_OFF_PREV_TICK:16, er3)
	sub.b	r2l, r1l		; delta_ms (u8 wrap-safe, 0..255)
	mov.b	r1l, r4l		; save delta_ms in r4l for TX_MOD

	mov.b	r1l, r0l
	beq	.Lclk_done:8

	sub.w	r1, r1
	mov.b	r0l, r1l
	mov.w	@(WSPR_OFF_UTC_MS:16, er3), r0
	add.w	r1, r0
	cmp.w	#1000, r0
	blo	.Lclk_store_ms:8
	sub.w	#1000, r0
	mov.w	r0, @(WSPR_OFF_UTC_MS:16, er3)

	mov.b	@(WSPR_OFF_UTC_S:16, er3), r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Lclk_store_s:8
	sub.b	r0l, r0l
	mov.b	r0l, @(WSPR_OFF_UTC_S:16, er3)

	mov.b	@(WSPR_OFF_UTC_M:16, er3), r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Lclk_store_m:8
	sub.b	r0l, r0l
	mov.b	r0l, @(WSPR_OFF_UTC_M:16, er3)

	mov.b	@(WSPR_OFF_UTC_H:16, er3), r0l
	inc.b	r0l
	cmp.b	#24, r0l
	blo	.Lclk_store_h:8
	sub.b	r0l, r0l
.Lclk_store_h:
	mov.b	r0l, @(WSPR_OFF_UTC_H:16, er3)
	bra	.Lclk_done:8
.Lclk_store_m:
	mov.b	r0l, @(WSPR_OFF_UTC_M:16, er3)
	bra	.Lclk_done:8
.Lclk_store_s:
	mov.b	r0l, @(WSPR_OFF_UTC_S:16, er3)
	bra	.Lclk_done:8
.Lclk_store_ms:
	mov.w	r0, @(WSPR_OFF_UTC_MS:16, er3)
.Lclk_done:

	; --- 2. Age 10 ms notice timer (0xff = sticky until key press) ---
	btst	#0, @dial_motion_flags:24
	beq	.Lfsm:8
	mov.b	@(WSPR_OFF_NOTICE_TICKS:16, er3), r0l
	beq	.Lfsm:8
	cmp.b	#0xff, r0l		; sticky fault notice never auto-expires
	beq	.Lfsm:8
	dec.b	r0l
	mov.b	r0l, @(WSPR_OFF_NOTICE_TICKS:16, er3)

	; --- 3. Beacon state machine ---
.Lfsm:
	mov.b	@(WSPR_OFF_STATE:16, er3), r0l
	beq	.Ltick_ret:16		; STATE_IDLE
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

; --- STATE_ARMED (RX wait on USB dial or interactive [SET] editor) ---
.Lst_armed:
	; Wait for opening key release if armed from MODS/hotkey
	btst	#0, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Larm_chk_cancel:8
	mov.l	@held_keys:24, er0
	bne	.Ltick_ret:16
	bclr	#0, @wspr_ram+WSPR_OFF_ARM_FLAGS:24

.Larm_chk_cancel:
	; Main VFO dial moved -> instant stop & restore VFO
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	@wspr_ram+WSPR_OFF_ENC1_SNAP:24, r0h
	cmp.b	r0h, r0l
	bne	.Larm_cancel_stop:16

	; External CAT VFO retune or VFO A/B swap (skip freq check during Band Editor preview)
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x80, r0l
	mov.b	@wspr_ram+WSPR_OFF_SAVED_VFO:24, r0h
	cmp.b	r0h, r0l
	bne	.Larm_cancel_ext:16
	btst	#2, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	bne	.Larm_skip_freq_chk:8
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(VFO_OFF_FREQ:16, er2), er0
	mov.l	@wspr_ram+WSPR_OFF_RX_FREQ:24, er1
	cmp.l	er1, er0
	bne	.Larm_cancel_ext:16
.Larm_skip_freq_chk:
	; Deferred K=32 WSPR-2 re-encode queued by Callsign/Grid editor (key-bus budget)
	btst	#3, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Larm_no_reenc:8
	bclr	#3, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	bsr	wspr_resolve_and_encode:16
.Larm_no_reenc:

	; Competing TX, Menu, Popup, List, Scan, ATAS, FC-50, SPLIT, or link loss -> stop
	mov.b	@panel_link:24, r0l
	btst	#7, r0l
	beq	.Larm_cancel_int:16
	mov.b	@proc_eq_and_split_flags:24, r0l
	btst	#4, r0l
	bne	.Larm_cancel_int:16
	mov.b	@vfo_memory_mode_flags:24, r0l
	and.b	#0x7e, r0l
	bne	.Larm_cancel_int:16
	mov.l	#wspr_arm_guards, er2
	bsr	wspr_rx_guard_walk:16
	beq	.Larm_cancel_int:16

	; Do NOT fire auto-tune or TX while operator is inside [SET] / editor!
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	bne	.Ltick_ret:16

	; Pending manual [B] TUN request (fires cleanly once all keys are released!)
	btst	#2, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Larm_no_man_tune:8
	mov.l	@held_keys:24, er0
	bne	.Ltick_ret:16
	bclr	#2, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#1, r0l			; is_manual = 1
	bsr	wspr_start_tune:16
	cmp.b	#0, r0l
	bne	.Ltick_ret:16
	jsr	@beep_error_tone:24
.Larm_no_man_tune:

	; Require synced clock before scheduling quiet-gap tune or TX
	mov.l	#wspr_ram, er3
	mov.b	@(WSPR_OFF_SYNCED:16, er3), r0l
	beq	.Ltick_ret:16

	; --- Quiet-gap (:52..:56 of odd minute) Pre-TX Auto-Tune ---
	mov.b	@(WSPR_OFF_SLOT_REM:16, er3), r0l
	bne	.Larm_chk_txwin:8
	mov.b	@(WSPR_OFF_CFG_TUNE:16, er3), r0l
	beq	.Larm_chk_txwin:8
	mov.b	@(WSPR_OFF_UTC_M:16, er3), r0l
	btst	#0, r0l			; odd minute only (right before even :00)
	beq	.Larm_chk_txwin:8
	mov.b	@(WSPR_OFF_UTC_S:16, er3), r0h
	cmp.b	#52, r0h
	blo	.Larm_chk_txwin:8
	cmp.b	#56, r0h
	bhi	.Larm_chk_txwin:8
	mov.b	@(WSPR_OFF_PRETUNE_MIN:16, er3), r1l
	cmp.b	r1l, r0l
	beq	.Larm_chk_txwin:8

	; Check if this band actually needs tuning (FC-50: once/band; ATU: every band change)
	mov.b	@(WSPR_OFF_CFG_TUNE:16, er3), r1h
	cmp.b	#1, r1h
	bne	.Larm_chk_atu_need:8
	; FC-50: skip if already in TUNED_MASK
	mov.b	@(WSPR_OFF_CUR_BAND:16, er3), r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_TUNED_MASK:24, r1
	and.w	r1, r0
	bne	.Larm_chk_txwin:8
	bra	.Larm_fire_pretune:8
.Larm_chk_atu_need:
	mov.b	@(WSPR_OFF_TUNED_CUR:16, er3), r0l
	bne	.Larm_chk_txwin:8

.Larm_fire_pretune:
	mov.b	@wspr_ram+WSPR_OFF_UTC_M:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_PRETUNE_MIN:24
	sub.b	r0l, r0l		; is_manual = 0
	bsr	wspr_start_tune:16
	cmp.b	#0, r0l
	bne	.Ltick_ret:16

.Larm_chk_txwin:
	; Check if synced even-minute :01 TX window arrived
	mov.l	#wspr_ram, er3
	mov.b	@(WSPR_OFF_UTC_M:16, er3), r0l
	btst	#0, r0l			; even minute only
	bne	.Ltick_ret:16
	mov.b	@(WSPR_OFF_UTC_S:16, er3), r0h
	cmp.b	#1, r0h			; :01 start
	bne	.Ltick_ret:16
	mov.b	@(WSPR_OFF_TX_MIN:16, er3), r1l
	cmp.b	r1l, r0l		; already triggered in this even minute?
	beq	.Ltick_ret:16
	mov.b	r0l, @(WSPR_OFF_TX_MIN:16, er3)

	; Duty-cycle gate: transmit when slot_rem == 0, else decrement and skip
	mov.b	@(WSPR_OFF_SLOT_REM:16, er3), r0l
	beq	.Larm_fire_tx:8
	dec.b	r0l
	mov.b	r0l, @(WSPR_OFF_SLOT_REM:16, er3)
	bra	.Ltick_ret:16

.Larm_fire_tx:
	; Re-encode symbols (picks up live 19-20 power / 16-03 clamp / callsign edits)
	bsr	wspr_resolve_and_encode:16
	cmp.b	#0, r0l
	beq	.Larm_cancel_noid:16

	; Reload next duty-cycle rest count = period - 1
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

	; Shift RAM VFO from USB RX dial (center - 1500) to WSPR RF carrier (TX_FREQ, CW-U)!
	mov.l	@wspr_ram+WSPR_OFF_TX_FREQ:24, er0
	bsr	.Lset_vfo_freq_cwu:16

	; Request TX via TX Bus Owner 3 (r1h = honest EFF_PWR 5 or 10 W, r1l = 115 s)
	mov.b	@wspr_ram+WSPR_OFF_EFF_PWR:24, r1h
	mov.b	#WSPR_TX_WATCHDOG_S, r1l
	mov.w	#TXB_WSPR_START, r0
	jsr	@tx_call:24
	mov.w	#TXB_WSPR_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Larm_cancel_int:16

	; Enter TX_WAIT_GATE
	mov.l	#wspr_ram, er1
	sub.l	er0, er0
	mov.l	er0, @(WSPR_OFF_DDS2_BASE:16, er1)
	mov.b	r0l, @(WSPR_OFF_SYM_IDX:16, er1)
	mov.b	r0l, @(WSPR_OFF_BRES:16, er1)
	mov.b	r0l, @(WSPR_OFF_SWR3_TICKS:16, er1)
	mov.b	r0l, @(WSPR_OFF_TX_SETTLE:16, er1)
	mov.b	#0xff, r0l
	mov.b	r0l, @(WSPR_OFF_CUR_TONE:16, er1)
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#WSPR_ST_TX_WAIT, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)
	bra	.Ltick_ret:16

.Larm_cancel_ext:
	; External CAT retune, VFO swap (SV;), or VFO selector switch:
	;   1. If borrowed VFO record still holds WSPR_OFF_RX_FREQ (selector
	;      switch), restore SAVED_FREQ/SAVED_MODE/SAVED_CLAR into it.
	;   2. Else if opposite VFO record holds WSPR_OFF_RX_FREQ (VFO swap),
	;      restore SAVED_FREQ/SAVED_MODE/SAVED_CLAR into opposite record.
	;   3. Else (explicit FA/FB retune), leave both VFOs untouched.
	mov.l	@wspr_ram+WSPR_OFF_RX_FREQ:24, er1
	mov.b	@wspr_ram+WSPR_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(VFO_OFF_FREQ:16, er2), er0
	cmp.l	er1, er0
	beq	.Larm_ext_restore_er2:8
	mov.b	@wspr_ram+WSPR_OFF_SAVED_VFO:24, r0l
	xor.b	#0x80, r0l		; check opposite VFO record (reload after er0 clobber!)
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(VFO_OFF_FREQ:16, er2), er0
	cmp.l	er1, er0
	bne	.Larm_ext_disarm:8
.Larm_ext_restore_er2:
	mov.l	@wspr_ram+WSPR_OFF_SAVED_FREQ:24, er0
	mov.l	er0, @(VFO_OFF_FREQ:16, er2)
	mov.b	@wspr_ram+WSPR_OFF_SAVED_MODE:24, r0l
	mov.b	r0l, @(VFO_OFF_MODE:16, er2)
.Larm_ext_disarm:
	bsr	.Lrestore_bfos:16
	jsr	@vfo_load_rx:24
	jsr	@vfo_mark_dirty:24
	mov.l	#wspr_ram, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)
	mov.b	r0l, @(WSPR_OFF_UI_MODE:16, er1)
	mov.b	r0l, @(WSPR_OFF_MULTI_HELD:16, er1)
	mov.b	r0l, @(WSPR_OFF_ARM_FLAGS:16, er1)
	mov.b	@(WSPR_OFF_EDIT_FLAGS:16, er1), r0l
	and.b	#0xfa, r0l		; clear bits 0 & 2
	mov.b	r0l, @(WSPR_OFF_EDIT_FLAGS:16, er1)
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

; --- STATE_TUNING (FC-50 or ATU pre-TX carrier with SWR early-stop) ---
.Lst_tuning:
	; Any VFO dial move aborts tuning immediately!
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	@wspr_ram+WSPR_OFF_ENC1_SNAP:24, r0h
	cmp.b	r0h, r0l
	bne	.Larm_cancel_stop:16

	; Advance 10 ms tune timer
	btst	#0, @dial_motion_flags:24
	beq	.Ltun_chk_kind:8
	mov.w	@wspr_ram+WSPR_OFF_TUNE_TICKS:24, r0
	inc.w	#1, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_TUNE_TICKS:24

.Ltun_chk_kind:
	mov.b	@wspr_ram+WSPR_OFF_TUNE_KIND:24, r0l
	and.b	#0x03, r0l
	cmp.b	#1, r0l
	beq	.Ltun_fc50:16

	; --- ATU carrier tune (Owner 3 op 0x0304) ---
	mov.w	#TXB_WSPR_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Ltun_atu_drain:16

	; Sample calibrated SWR once per 10 ms tick when carrier gate is steady
	btst	#0, @dial_motion_flags:24
	beq	.Ltick_ret:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltick_ret:16
	btst	#2, @io_phdr:24
	beq	.Ltick_ret:16

	bsr	wspr_swr_scale:16
	beq	.Ltun_atu_reset_st:8
	mov.b	@forward:24, r0l
	mov.b	@reflected:24, r1l
	mov.b	#1, r2h
	jsr	@swr_sample:24		; r0h = high_tenths (10..99 or 255)
	cmp.b	#255, r0h
	beq	.Ltun_atu_reset_st:8
	mov.b	r0h, @wspr_ram+WSPR_OFF_LAST_SWR:24

	; Track peak forward for 80% foldback guard
	mov.b	@forward:24, r1l
	mov.b	@wspr_ram+WSPR_OFF_SWR_PEAK:24, r2l
	cmp.b	r2l, r1l
	bls	.Ltun_atu_fold:8
	mov.b	r1l, @wspr_ram+WSPR_OFF_SWR_PEAK:24
	mov.b	r1l, r2l
.Ltun_atu_fold:
	; Skip first 500 ms startup before counting early-stop stability
	mov.w	@wspr_ram+WSPR_OFF_TUNE_TICKS:24, r3
	cmp.w	#50, r3
	blo	.Ltick_ret:16
	mov.b	@swr_display_flags:24, r3l
	and.b	#0x58, r3l
	bne	.Ltun_atu_reset_st:8
	mov.b	#5, r1h
	mulxu.b	r1h, r1			; fwd * 5
	extu.w	r2
	shll.w	#2, r2			; peak * 4
	cmp.w	r2, r1			; fwd * 5 >= peak * 4 (80%)
	blo	.Ltun_atu_reset_st:8
	cmp.b	#15, r0h		; SWR <= 1.5:1?
	bhi	.Ltun_atu_reset_st:8

	mov.b	@wspr_ram+WSPR_OFF_SWR_STABLE:24, r0l
	inc.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SWR_STABLE:24
	cmp.b	#50, r0l		; steady <= 1.5:1 for 500 ms -> stop early!
	blo	.Ltick_ret:16
	mov.w	#TXB_WSPR_CANCEL, r0
	jsr	@tx_call:24
	bra	.Ltick_ret:16

.Ltun_atu_reset_st:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SWR_STABLE:24
	bra	.Ltick_ret:16

.Ltun_atu_drain:
	; Capture any SWR flag before stock RX clears it
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x58, r0l
	beq	.Ltun_atu_rxchk:8
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TUNE_FAILED:24
.Ltun_atu_rxchk:
	mov.w	#TXB_WSPR_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#0, r0l
	bne	.Ltick_ret:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Ltick_ret:16
	mov.b	@io_phdr:24, r0l
	and.b	#0x06, r0l
	bne	.Ltick_ret:16
	btst	#7, @wait_display_flags:24
	bne	.Ltick_ret:16
	; Evaluate final ATU match quality: bad if TUNE_FAILED or (LAST_SWR != 0xff && > 25)
	mov.b	@wspr_ram+WSPR_OFF_TUNE_FAILED:24, r0l
	bne	.Ltun_finish_bad:16
	mov.b	@wspr_ram+WSPR_OFF_LAST_SWR:24, r0l
	cmp.b	#0xff, r0l
	beq	.Ltun_finish_ok:16
	cmp.b	#25, r0l		; > 2.5:1 -> fail!
	bhi	.Ltun_finish_bad:16
	bra	.Ltun_finish_ok:16

.Ltun_fc50:
	; Latch any SWR/PA fault seen before RX teardown clears it
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x58, r0l
	beq	.Ltun_fc50_tmo:8
	mov.b	@wspr_ram+WSPR_OFF_TUNE_FAILED:24, r0l
	bne	.Ltun_fc50_tmo:8
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TUNE_FAILED:24
.Ltun_fc50_tmo:
	; Wait at least 100 ms; on 15 s timeout, request FC-50 abort once & drain!
	mov.w	@wspr_ram+WSPR_OFF_TUNE_TICKS:24, r0
	cmp.w	#10, r0
	blo	.Ltick_ret:16
	cmp.w	#1500, r0		; 15 s safety timeout
	blo	.Ltun_fc50_poll:8
	mov.b	@wspr_ram+WSPR_OFF_TUNE_FAILED:24, r0l
	cmp.b	#2, r0l			; abort already requested?
	beq	.Ltun_fc50_poll:8
	mov.b	#2, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TUNE_FAILED:24
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_handle_abort_request:24
	ldm.l	@er7+, er4-er6
.Ltun_fc50_poll:
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_get_state:24
	ldm.l	@er7+, er4-er6
	cmp.b	#0, r0l
	bne	.Ltick_ret:16
	btst	#7, @wait_tuner_flags:24
	bne	.Ltick_ret:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Ltick_ret:16
	mov.b	@io_phdr:24, r0l
	and.b	#0x06, r0l
	bne	.Ltick_ret:16
	btst	#7, @wait_display_flags:24
	bne	.Ltick_ret:16
	mov.b	@wspr_ram+WSPR_OFF_TUNE_FAILED:24, r0l
	bne	.Ltun_finish_bad:8

	; Mark band as FC-50 tuned for the rest of this session!
	mov.b	@wspr_ram+WSPR_OFF_CUR_BAND:24, r0l
	jsr	@_wspr_band_bit:24
	mov.w	@wspr_ram+WSPR_OFF_TUNED_MASK:24, r1
	or.w	r0, r1
	mov.w	r1, @wspr_ram+WSPR_OFF_TUNED_MASK:24

.Ltun_finish_ok:
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TUNED_CUR:24
	mov.l	@wspr_ram+WSPR_OFF_RX_FREQ:24, er0
	bsr	.Lset_vfo_freq_usb:16
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	btst	#7, @wspr_ram+WSPR_OFF_TUNE_KIND:24
	beq	.Ltick_ret:16		; quiet-gap auto-tune silently ready for :01!
	mov.b	#WSPR_N_TUNE_OK, r0l
	bsr	wspr_set_notice:16
	jsr	@beep_key_click:24
	bra	.Ltick_ret:16

.Ltun_finish_bad:
	mov.l	@wspr_ram+WSPR_OFF_RX_FREQ:24, er0
	bsr	.Lset_vfo_freq_usb:16
	btst	#7, @wspr_ram+WSPR_OFF_TUNE_KIND:24
	beq	.Ltun_auto_bad:8
	; Manual [TUNE] failed: stay ARMED with clear SWR warning so operator can fix antenna!
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#WSPR_N_TUNE_BAD, r0l
	bsr	wspr_set_notice:16
	jsr	@beep_error_tone:24
	bra	.Ltick_ret:16

.Ltun_auto_bad:
	; Quiet-gap auto-tune failed: apply STOP or SKIP policy BEFORE :01!
	bsr	.Lskip_cur_band:16
	beq	.Ltun_auto_abort:8
	sub.b	r0l, r0l		; is_initial = 0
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
	bsr	wspr_restore_vfo:16
	mov.b	#WSPR_N_SWR, r0l
	bsr	wspr_set_sticky_notice:16
	jsr	@beep_error_tone:24
	bra	.Ltick_ret:16

; --- STATE_TX_WAIT (waiting for sequencer state 3 + RF carrier gate bit 2) ---
.Lst_tx_wait:
	mov.w	#TXB_WSPR_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Ltx_classify_abort:16

	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltick_ret:16
	btst	#2, @io_phdr:24
	beq	.Ltick_ret:16

	; Steady CW-USB TX gate is HIGH! Snapshot PH3 & base DDS2 word, then emit symbol 0!
	mov.b	@io_phdr:24, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SAVED_PH3:24
	mov.l	@dds_2nd_lo_word:24, er0
	mov.l	er0, @wspr_ram+WSPR_OFF_DDS2_BASE:24
	sub.b	r0l, r0l
	jsr	@_wspr_unpack_sym:24
	bsr	wspr_apply_tone:16

	; Arm symbol 0 duration = 682 ms (Bresenham phase 0 -> next phase 1)
	mov.w	#682, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_SYM_MS:24
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_BRES:24
	mov.b	#WSPR_ST_TX_MOD, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16

; --- STATE_TX_MOD (162-symbol 4-FSK modulation at exact 682/683/683 ms) ---
.Lst_tx_mod:
	mov.w	#TXB_WSPR_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Ltx_classify_abort:16

	; Sustained >= 3.0:1 SWR guard (500 ms continuous after 500 ms TX settle):
	; triggers if stock swr_display_flags bit 3 OR calibrated swr_sample >= 3.0:1 (30)!
	btst	#0, @dial_motion_flags:24
	beq	.Lmod_timing:8
	mov.b	@wspr_ram+WSPR_OFF_TX_SETTLE:24, r0l
	cmp.b	#50, r0l
	blo	.Lmod_inc_settle:8
	btst	#3, @swr_display_flags:24
	bne	.Lmod_swr3_hit:8
	bsr	wspr_swr_scale:16
	beq	.Lmod_clr_swr3:8
	mov.b	@forward:24, r0l
	mov.b	@reflected:24, r1l
	mov.b	#1, r2h
	jsr	@swr_sample:24		; r0h = calibrated SWR tenths (10..99, 255=invalid)
	cmp.b	#255, r0h
	beq	.Lmod_clr_swr3:8
	cmp.b	#30, r0h		; >= 3.0:1?
	blo	.Lmod_clr_swr3:8
.Lmod_swr3_hit:
	mov.b	@wspr_ram+WSPR_OFF_SWR3_TICKS:24, r0l
	inc.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SWR3_TICKS:24
	cmp.b	#50, r0l		; 500 ms continuous >= 3.0:1 SWR -> abort/skip!
	blo	.Lmod_timing:8
	bsr	.Lrestore_dds2_base:16
	mov.w	#TXB_WSPR_CANCEL, r0
	jsr	@tx_call:24
	bra	.Ltx_swr_fault:16
.Lmod_inc_settle:
	inc.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_SETTLE:24
	bra	.Lmod_timing:8
.Lmod_clr_swr3:
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SWR3_TICKS:24

.Lmod_timing:
	mov.b	r4l, r4l		; delta_ms from TPU0
	beq	.Ltick_ret:16
	mov.l	#wspr_ram, er3
	sub.w	r1, r1
	mov.b	r4l, r1l
	mov.w	@(WSPR_OFF_SYM_MS:16, er3), r0
	sub.w	r1, r0
	bgt	.Lmod_store_ms:8

	; Advance symbol index (carry overshoot in r0 <= 0 for zero drift!)
	mov.w	r0, r5
.Lmod_adv:
	mov.b	@(WSPR_OFF_SYM_IDX:16, er3), r0l
	inc.b	r0l
	mov.b	r0l, @(WSPR_OFF_SYM_IDX:16, er3)
	cmp.b	#162, r0l
	bhs	.Lmod_finish:8

	; Bresenham step: 0 -> +682 ms, 1 -> +683 ms, 2 -> +683 ms (wrap to 0)
	mov.b	@(WSPR_OFF_BRES:16, er3), r1l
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
	mov.b	r1l, @(WSPR_OFF_BRES:16, er3)
	add.w	r2, r5
	ble	.Lmod_adv:8

	mov.w	r5, @(WSPR_OFF_SYM_MS:16, er3)
	mov.b	@(WSPR_OFF_SYM_IDX:16, er3), r0l
	jsr	@_wspr_unpack_sym:24
	bsr	wspr_apply_tone:16
	bra	.Ltick_ret:16

.Lmod_store_ms:
	mov.w	r0, @(WSPR_OFF_SYM_MS:16, er3)
	bra	.Ltick_ret:16

.Lmod_finish:
	; All 162 symbols complete! Increment TX_COUNT, cancel Owner 3, re-arm after drain
	mov.b	@wspr_ram+WSPR_OFF_TX_COUNT:24, r0l
	cmp.b	#99, r0l
	bhs	.Lmod_fin_cancel:8
	inc.b	r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_TX_COUNT:24
.Lmod_fin_cancel:
	bsr	.Lrestore_dds2_base:16
	bset	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24	; re-arm (and hop) on RX
	mov.w	#TXB_WSPR_CANCEL, r0
	jsr	@tx_call:24
	mov.b	#WSPR_ST_TX_DRAIN, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16

.Ltx_classify_abort:
	; TX Bus dropped our Owner 3 request — restore DDS2/PH3 & classify reason.
	bsr	.Lrestore_dds2_base:16
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#WSPR_N_PLL, r0l
	btst	#6, @swr_display_flags:24
	bne	.Ltx_ab_sticky:8
	btst	#0, @io_porti:24
	beq	.Ltx_ab_sticky:8

	; Antenna HI-SWR (bit 4): in SKIP hop modes, drop band & keep hopping if >=1 left
	btst	#4, @swr_display_flags:24
	beq	.Ltx_ab_chk_key:8
.Ltx_swr_fault:
	bsr	.Lskip_cur_band:16
	beq	.Ltx_ab_swr_stop:8
	; Remaining bands exist: re-arm after RX drain & hop to next band!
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
	mov.b	@panel_enc1_raw:24, r1l
	mov.b	@wspr_ram+WSPR_OFF_ENC1_SNAP:24, r1h
	cmp.b	r1h, r1l
	bne	.Ltx_ab_pub:8
	mov.b	#WSPR_N_INT, r0l
.Ltx_ab_pub:
	bsr	wspr_set_notice:16
	mov.b	#WSPR_ST_TX_DRAIN, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:16

; --- STATE_TX_DRAIN (wait for confirmed full RX before re-arm or VFO restore) ---
.Lst_tx_drain:
	; Restore DDS2/PH3 here (in main-loop tick, never inside key-bus modal handler)
	bsr	.Lrestore_dds2_base:16
	mov.l	@held_keys:24, er0
	bne	.Ldr_cancel:8
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	@wspr_ram+WSPR_OFF_ENC1_SNAP:24, r0h
	cmp.b	r0h, r0l
	beq	.Ldr_chk_rx:8
.Ldr_cancel:
	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#WSPR_N_STOP, r0l
	bsr	wspr_set_notice:16
.Ldr_chk_rx:
	mov.w	#TXB_WSPR_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#0, r0l
	bne	.Ltick_ret:16
	btst	#7, @wait_tuner_flags:24
	bne	.Ltick_ret:16
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_get_state:24
	ldm.l	@er7+, er4-er6
	cmp.b	#0, r0l
	bne	.Ltick_ret:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Ltick_ret:16
	mov.b	@io_phdr:24, r0l
	and.b	#0x06, r0l
	bne	.Ltick_ret:16
	btst	#7, @wait_display_flags:24
	bne	.Ltick_ret:16

	; Confirmed full RX! Either hop/re-arm for next window or restore & IDLE
	btst	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Ldr_to_idle:8
	btst	#6, @swr_display_flags:24
	bne	.Ldr_to_idle:8
	btst	#4, @swr_display_flags:24
	bne	.Ltick_ret:8

	bclr	#1, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	; Advance to next band (or refresh RX_FREQ / random offset on single-band)
	sub.b	r0l, r0l		; is_initial = 0
	mov.b	#0xff, r1l
	bsr	wspr_tune_next_band:16
	cmp.b	#0, r0l
	beq	.Ldr_to_idle:8
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	bra	.Ltick_ret:8

.Ldr_to_idle:
	mov.l	#wspr_ram, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(WSPR_OFF_STATE:16, er1)
	mov.b	r0l, @(WSPR_OFF_UI_MODE:16, er1)
	mov.b	r0l, @(WSPR_OFF_MULTI_HELD:16, er1)
	mov.b	r0l, @(WSPR_OFF_ARM_FLAGS:16, er1)
	bsr	wspr_restore_vfo:16

.Ltick_ret:
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; Helper: .Lskip_cur_band -> r0l = 1 (Z=0) if CUR_BAND skipped & bands remain, else 0 (Z=1)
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

	RX_GUARD_DEFINE_WALKER wspr_rx_guard_walk
	TX_BUS_DEFINE_IS_BUSY wspr_tx_bus_busy
	SWR_DEFINE_LOOKUP_SCALE wspr_swr_scale
	SWR_DEFINE_TUNER_PATH wspr_tuner_path

	.section .rodata
	.align 2
wspr_tool_label:
	.byte	4
	.ascii	"WSPR "

	.align 2
wspr_arm_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY panel_tx_trigger_flags, 0x80
	RX_GUARD_ENTRY swr_display_flags, 0x50
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
	RX_GUARD_ENTRY atas_active_and_tx_flags, 0xb0
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_ENTRY scan_status_flags, 0x80
	RX_GUARD_ENTRY quick_dial_rounding_flags, 0x80
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x41
	RX_GUARD_END
