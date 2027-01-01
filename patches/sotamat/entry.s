; SOTAmāt FT8 Self-Spotter core FSM, 1 ms TPU0 UTC clock, AD9834 DDS2 8-FSK
; modulator (-0/-49/-97/-146/-195/-243/-292/-340 LSBs, 160 ms exact symbols),
; USB RX dial <-> CW-U RF TX switching, FC-50/ATU tuning, and MODS tool.
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "include/rx_guards.inc"
	.include "include/tx_bus_probe.inc"
	.include "include/swr_math.inc"
	.include "include/swr_tuner_path.inc"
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

	.equ VFO_OFF_MODE, 0
	.equ VFO_OFF_CLAR, 2
	.equ VFO_OFF_FREQ, 74
	.equ NOTICE_TICKS, 220		; 2.2 s notice toast
	.equ SYNC_NOTICE_TICKS, 150	; 1.5 s sync banner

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
; Preserves er1-er6. Clobbers r0.
; ---------------------------------------------------------------------------
smat_secs_to_slot:
	mov.b	@smat_ram+SMAT_OFF_UTC_S:24, r0l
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
; smat_sync_slot: snap UTC clock to :00 of current 15s slot, mark synced.
; Preserves er4-er6. Clobbers er0-er1.
; ---------------------------------------------------------------------------
smat_sync_slot:
	mov.b	@smat_ram+SMAT_OFF_UTC_S:24, r0l
	; Round down to nearest 15s boundary (0, 15, 30, 45)
	sub.b	r0h, r0h
	mov.b	#15, r1l
	divxu.b	r1l, r0			; r0l = slot 0..3
	mov.b	#15, r0h
	mulxu.b	r0h, r0			; r0l = 0, 15, 30, 45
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

; ---------------------------------------------------------------------------
; VFO record helpers (always use saved selector, never dirty FRAM)
; ---------------------------------------------------------------------------
.Lvfo_rec_from_flag:
	mov.l	#vfo_a_record, er2
	btst	#7, r0l
	beq	.Lvrf_ret:8
	mov.l	#vfo_b_record, er2
.Lvrf_ret:
	rts

.Lrestore_bfos:
	mov.b	@smat_ram+SMAT_OFF_SAVED_BFO:24, r0l
	mov.b	r0l, @menu_ssb_bfo:24
	mov.b	@smat_ram+SMAT_OFF_SAVED_CW_BFO:24, r0l
	and.b	#0x03, r0l
	mov.b	@menu_cw_bfo:24, r0h
	and.b	#0xfc, r0h
	or.b	r0h, r0l
	mov.b	r0l, @menu_cw_bfo:24
	mov.b	@smat_ram+SMAT_OFF_SAVED_CLAR:24, r0l
	and.b	#0x80, r0l
	mov.b	@vfo_a_record+VFO_OFF_CLAR:24, r0h
	and.b	#0x7f, r0h
	or.b	r0h, r0l
	mov.b	r0l, @vfo_a_record+VFO_OFF_CLAR:24
	rts

smat_restore_vfo:
	mov.b	@smat_ram+SMAT_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@smat_ram+SMAT_OFF_SAVED_FREQ:24, er0
	mov.l	er0, @(VFO_OFF_FREQ:16, er2)
	mov.b	@smat_ram+SMAT_OFF_SAVED_MODE:24, r0l
	mov.b	r0l, @(VFO_OFF_MODE:16, er2)
	bsr	.Lrestore_bfos:16
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	jsr	@vfo_mark_dirty:24
	ldm.l	@er7+, er4-er6
	rts

.Lset_vfo_freq_cwu:
	mov.b	#0x02, r1l		; CW-U mode (matches TX Bus Owner 3 + us-60m-vfo)
	bra	.Lset_vfo_freq_mode:8
.Lset_vfo_freq_usb:
	mov.b	#0x01, r1l		; USB mode
.Lset_vfo_freq_mode:
	mov.l	er0, @-er7
	mov.w	r1, @-er7
	mov.b	@smat_ram+SMAT_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.w	@er7+, r1
	mov.l	@er7+, er0
	mov.l	er0, @(VFO_OFF_FREQ:16, er2)
	mov.b	@smat_ram+SMAT_OFF_SAVED_MODE:24, r0l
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
	mov.b	#5, r0l
	mov.b	@smat_ram+SMAT_OFF_CFG_PWR:24, r0h
	beq	.Lrep_st:8
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0h
	cmp.b	#9, r0h			; 6m?
	beq	.Lrep_6m:8
	mov.b	@menu_hf_other_pwr:24, r0h
	bra	.Lrep_chk:8
.Lrep_6m:
	mov.b	@menu_50m_other_pwr:24, r0h
.Lrep_chk:
	cmp.b	#10, r0h
	blo	.Lrep_st:8
	mov.b	#10, r0l
.Lrep_st:
	mov.b	r0l, @smat_ram+SMAT_OFF_EFF_PWR:24
	rts

; ---------------------------------------------------------------------------
; Band table helpers: smat_band_usb_hz(r0l = band 0..9) -> er0 = USB dial Hz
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

; Find band index (0..9) containing er0 Hz, or 4 (20M) default if outside.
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

; ---------------------------------------------------------------------------
; smat_check_band_legal(r0l = band_idx 0..9) -> r0l = 1 legal CW-U TX, 0 OOB.
; Temporarily probes tx_band_check_update on dial + 1500 Hz in CW-U, then restores.
; Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
smat_check_band_legal:
	stm.l	er4-er6, @-er7
	bsr	.Lband_usb_hz:16
	add.l	#1500, er0		; RF carrier probe (e.g. 5.3585 MHz on 60m)
	mov.l	er0, er4
	mov.b	@smat_ram+SMAT_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	er2, er5
	mov.l	@(VFO_OFF_FREQ:16, er5), er6
	mov.b	@(VFO_OFF_MODE:16, er5), r0l
	mov.w	r0, @-er7
	mov.l	er4, @(VFO_OFF_FREQ:16, er5)
	and.b	#0xf0, r0l
	or.b	#0x02, r0l		; CW-U
	mov.b	r0l, @(VFO_OFF_MODE:16, er5)
	jsr	@tx_band_check_update:24
	bcc	.Lcbl_oob:8
	mov.b	#1, r4l
	bra	.Lcbl_res:8
.Lcbl_oob:
	sub.b	r4l, r4l
.Lcbl_res:
	mov.l	er6, @(VFO_OFF_FREQ:16, er5)
	mov.w	@er7+, r0
	mov.b	r0l, @(VFO_OFF_MODE:16, er5)
	jsr	@vfo_load_rx:24
	mov.b	r4l, r0l
	ldm.l	@er7+, er4-er6
	rts

; ---------------------------------------------------------------------------
; smat_select_band(r0l = band_idx 0..9): sets CUR_BAND, RX_FREQ, BAND_LEGAL,
;   recomputes EFF_PWR, clears TUNED_CUR, and tunes VFO to USB RX dial.
; Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
smat_select_band:
	mov.b	r0l, @smat_ram+SMAT_OFF_CUR_BAND:24
	sub.b	r0h, r0h
	mov.b	r0h, @smat_ram+SMAT_OFF_TUNED_CUR:24
	bsr	.Lband_usb_hz:16
	mov.l	er0, @smat_ram+SMAT_OFF_RX_FREQ:24
	mov.b	@smat_ram+SMAT_OFF_CUR_BAND:24, r0l
	bsr	smat_check_band_legal:16
	mov.b	r0l, @smat_ram+SMAT_OFF_BAND_LEGAL:24
	bsr	smat_recalc_eff_pwr:16
	mov.l	@smat_ram+SMAT_OFF_RX_FREQ:24, er0
	bra	.Lset_vfo_freq_usb:16

; ---------------------------------------------------------------------------
; Pick RF TX frequency = RX_FREQ + audio_offset (1000..2500 Hz)
; ---------------------------------------------------------------------------
.Lpick_tx_freq:
	mov.b	@smat_ram+SMAT_OFF_CFG_FREQ:24, r0l
	beq	.Lptf_rand:8
	cmp.b	#4, r0l
	bls	.Lptf_fixed:8
	mov.b	#2, r0l
.Lptf_fixed:
	; 1->10, 2->15, 3->20, 4->25 (x 100 Hz)
	mov.b	#5, r0h
	mulxu.b	r0h, r0
	add.b	#5, r0l
	bra	.Lptf_apply:8
.Lptf_rand:
	; Galois LFSR step -> 10..22 (1000..2200 Hz, avoids edge rolloff)
	mov.w	@smat_ram+SMAT_OFF_LFSR:24, r0
	shlr.w	r0
	bcc	.Lptf_nx:8
	xor.w	#0xb400, r0
.Lptf_nx:
	mov.w	r0, @smat_ram+SMAT_OFF_LFSR:24
	and.w	#0x00ff, r0
	mov.b	#13, r1l
	divxu.b	r1l, r0			; r0h = 0..12
	mov.b	r0h, r0l
	add.b	#10, r0l		; 10..22 (1000..2200 Hz)
.Lptf_apply:
	mov.b	r0l, @smat_ram+SMAT_OFF_CUR_OFF_IDX:24
	mov.b	#100, r0h
	mulxu.b	r0h, r0			; r0 = 1000..2500 Hz
	extu.l	er0
	mov.l	@smat_ram+SMAT_OFF_RX_FREQ:24, er1
	add.l	er1, er0
	mov.l	er0, @smat_ram+SMAT_OFF_TX_FREQ:24
	rts

; ---------------------------------------------------------------------------
; smat_apply_tone(r0l = tone 0..7): writes DDS2_BASE - delta into inactive
;   AD9834 FREQ0/FREQ1 register and atomically flips PH3 (FSELECT).
;   High-side 1st TX mixer inverts 1st IF (f_RF = f_1stLO - f_1stIF), so
;   decreasing DDS2 by delta raises transmitted RF by +6.25 Hz * tone.
;   Hardware inverter between MAIN PH3 (FSK) and AD9834 FSELECT:
;     PH3 == 0 -> FSELECT == 1 -> FREQ1 (dds_3rd_lo_word) is active
;     PH3 == 1 -> FSELECT == 0 -> FREQ0 (dds_2nd_lo_word) is active
; Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
smat_apply_tone:
	and.b	#0x07, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_CUR_TONE:24
	shll.b	r0l			; word offset = tone * 2
	extu.w	r0
	extu.l	er0
	mov.w	@(smat_dds2_tone_deltas:24, er0), r1
	extu.l	er1
	mov.l	@smat_ram+SMAT_OFF_DDS2_BASE:24, er0
	sub.l	er1, er0		; er0 = DDS2_BASE - delta (28-bit AD9834 word)
.Ldds2_write_and_flip:
	btst	#3, @io_phdr:24
	bne	.Lat_write_f1:8
	; PH3 == 0 (FSELECT == 1 -> FREQ1 active): write inactive FREQ0, then PH3 = 1 (FSELECT = 0 -> FREQ0)
	mov.l	er0, @dds_2nd_lo_word:24
	bsr	.Ldds2_prog:8
	bset	#3, @io_phdr:24
	rts
.Lat_write_f1:
	; PH3 == 1 (FSELECT == 0 -> FREQ0 active): write inactive FREQ1, then PH3 = 0 (FSELECT = 1 -> FREQ1)
	mov.l	er0, @dds_3rd_lo_word:24
	bsr	.Ldds2_prog:8
	bclr	#3, @io_phdr:24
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
	mov.l	@smat_ram+SMAT_OFF_DDS2_BASE:24, er0
	beq	.Lrdb_ret:8
	sub.l	er1, er1
	mov.l	er1, @smat_ram+SMAT_OFF_DDS2_BASE:24
	mov.b	@tx_rx_seq_state:24, r1l
	cmp.b	#3, r1l
	bne	.Lrdb_ph3:8
	mov.l	er0, @-er7
	bsr	.Ldds2_write_and_flip:8	; write inactive reg = base, switch active to base
	mov.l	@er7+, er0
	bsr	.Ldds2_write_and_flip:8	; write other (now inactive) reg = base (both == base)
.Lrdb_ph3:
	btst	#3, @smat_ram+SMAT_OFF_SAVED_PH3:24
	beq	.Lrdb_clr:8
	bset	#3, @io_phdr:24
	rts
.Lrdb_clr:
	bclr	#3, @io_phdr:24
.Lrdb_ret:
	rts

; ---------------------------------------------------------------------------
; smat_request_stop(r0l = notice_code)
;   Disarms cleanly from ARMED (restoring QSO VFO) or cancels active TX/TUNE
;   and enters TX_DRAIN (deferring VFO restore until confirmed full RX).
; ---------------------------------------------------------------------------
smat_request_stop:
	mov.w	r0, @-er7
	mov.l	#smat_ram, er3
	sub.b	r0l, r0l
	mov.b	r0l, @(SMAT_OFF_UI_MODE:16, er3)
	mov.b	r0l, @(SMAT_OFF_SPOT_ACTIVE:16, er3)
	bclr	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24
	bclr	#2, @smat_ram+SMAT_OFF_EDIT_FLAGS:24

	mov.b	@(SMAT_OFF_STATE:16, er3), r0l
	beq	.Lrs_idle:8
	cmp.b	#SMAT_ST_ARMED, r0l
	beq	.Lrs_armed:8

	; TX_WAIT, TX_MOD, TX_DRAIN, or TUNING: cancel RF and drain
	bclr	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	cmp.b	#SMAT_ST_TUNING, r0l
	bne	.Lrs_cancel_txb:8
	mov.b	@(SMAT_OFF_TUNE_KIND:16, er3), r0l
	and.b	#0x03, r0l
	cmp.b	#1, r0l			; stock FC-50 active?
	bne	.Lrs_cancel_txb:8
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_handle_abort_request:24
	ldm.l	@er7+, er4-er6
	bra	.Lrs_enter_drain:8

.Lrs_cancel_txb:
	btst	#SMAT_AF_TX_OWNED, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Lrs_enter_drain:8
	mov.w	#TXB_OWN3_CANCEL, r0
	jsr	@tx_call:24
.Lrs_enter_drain:
	mov.b	#SMAT_ST_TX_DRAIN, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bra	.Lrs_notice:8

.Lrs_armed:
	bsr	smat_restore_vfo:16
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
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
; smat_arm_or_spot(r0l = from_cat: 0=front-panel cockpit, 1=CAT SF1 immediate)
;   Returns r0l = 1 on success, 0 on refusal.
; ---------------------------------------------------------------------------
smat_arm_or_spot:
	stm.l	er4-er5, @-er7
	mov.b	r0l, r4l		; r4l = from_cat
	jsr	@smat_ensure_init:24

	; Must be idle
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	bne	.Laos_busy:16

	; Verify idle RX environment (panel link, no SPLIT/memory/menu/scan/TX)
	btst	#7, @panel_link:24
	beq	.Laos_busy:16
	btst	#4, @proc_eq_and_split_flags:24
	bne	.Laos_busy:16
	mov.b	@vfo_memory_mode_flags:24, r0l
	and.b	#0x7e, r0l
	bne	.Laos_busy:16
	mov.l	#.Lsmat_rx_guards, er2
	bsr	.Lsmat_rx_walk:16
	beq	.Laos_busy:16

	; Verify TX Bus ABI present & all owners (1, 2, 3) idle (mutual exclusion with wspr-beacon / others!)
	mov.w	@tx_abi:24, r0
	cmp.w	#TXB_ABI_MAGIC, r0
	bne	.Laos_busy:16
	bsr	.Lsmat_txb_busy:16
	bne	.Laos_busy:16
	mov.w	#TXB_OWN3_PROBE, r0
	jsr	@tx_call:24
	cmp.w	#TXB_OWN3_PROBE_OK, r0
	bne	.Laos_busy:16
	mov.w	#TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	mov.b	r0l, r0l
	bne	.Laos_busy:16

	; Preserve any pending VFO FRAM saves before borrowing RAM VFO
	stm.l	er4-er6, @-er7
	jsr	@vfo_flush_to_fram:24
	ldm.l	@er7+, er4-er6

	; Snapshot active QSO VFO (freq, mode, clarifier, BFO, enc1)
	mov.l	#smat_ram, er3
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x80, r0l
	mov.b	r0l, @(SMAT_OFF_SAVED_VFO:16, er3)
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(VFO_OFF_FREQ:16, er2), er0
	mov.l	er0, @(SMAT_OFF_SAVED_FREQ:16, er3)
	mov.b	@(VFO_OFF_MODE:16, er2), r1l
	mov.b	r1l, @(SMAT_OFF_SAVED_MODE:16, er3)
	mov.b	@vfo_a_record+VFO_OFF_CLAR:24, r1l
	mov.b	r1l, @(SMAT_OFF_SAVED_CLAR:16, er3)
	bclr	#7, @vfo_a_record+VFO_OFF_CLAR:24
	mov.b	@menu_ssb_bfo:24, r1l
	mov.b	r1l, @(SMAT_OFF_SAVED_BFO:16, er3)
	mov.b	@menu_cw_bfo:24, r1l
	mov.b	r1l, @(SMAT_OFF_SAVED_CW_BFO:16, er3)
	mov.b	@panel_enc1_raw:24, r1l
	mov.b	r1l, @(SMAT_OFF_ENC1_SNAP:16, er3)

	; Select FT8 band matching current QSO frequency (default 20m)
	bsr	.Lband_for_freq:16
	bsr	smat_select_band:16

	; Reset runtime session fields
	mov.l	#smat_ram, er3
	sub.l	er0, er0
	mov.l	er0, @(SMAT_OFF_DDS2_BASE:16, er3)
	mov.b	r0l, @(SMAT_OFF_SPOT_ACTIVE:16, er3)
	mov.b	r0l, @(SMAT_OFF_BURST_DONE:16, er3)
	mov.b	r0l, @(SMAT_OFF_SYM_IDX:16, er3)
	mov.b	r0l, @(SMAT_OFF_UI_MODE:16, er3)
	mov.b	@(SMAT_OFF_ARM_FLAGS:16, er3), r0l
	and.b	#0xd1, r0l		; clear DRAIN_REARM(1), TX_OWNED(2), REENCODE(3), PEND_TUNE(5)
	mov.b	r0l, @(SMAT_OFF_ARM_FLAGS:16, er3)
	mov.b	#0xff, r0l
	mov.b	r0l, @(SMAT_OFF_LAST_SLOT:16, er3)

	mov.b	@(SMAT_OFF_CFG_RPTS:16, er3), r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(smat_rpts_counts:24, er0), r0l
	mov.b	r0l, @(SMAT_OFF_BURST_TOT:16, er3)

	; CAT launch requires valid encoded message & legal band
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
	bsr	smat_restore_vfo:16
	mov.b	#SMAT_N_OOB, r0l
	bsr	smat_set_notice:16
	bra	.Laos_fail:8
.Laos_cat_noid:
	bsr	smat_restore_vfo:16
	mov.b	#SMAT_N_NOID, r0l
	bsr	smat_set_notice:16
	bra	.Laos_fail:8

.Laos_panel:
	mov.b	#SMAT_ST_ARMED, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	bset	#SMAT_AF_WAIT_REL, @smat_ram+SMAT_OFF_ARM_FLAGS:24

	; Guided first-time setup: if callsign unset -> open CALL editor (chaining to CODE!)
	mov.b	@smat_ram+SMAT_OFF_CALL_VALID:24, r0l
	bne	.Laos_chk_code:8
	bset	#0, @smat_ram+SMAT_OFF_EDIT_FLAGS:24	; first-time chain flag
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
	; Queue encode on next tick so _smat_tool stays ultra-fast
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
; smat_begin_spot: arms SPOT_ACTIVE=1 from SMAT_ST_ARMED (starts pre-tune if needed).
; Returns r0l = 1 started, 0 refused.
; ---------------------------------------------------------------------------
smat_begin_spot:
	mov.l	#smat_ram, er3
	mov.b	@(SMAT_OFF_BAND_LEGAL:16, er3), r0l
	beq	.Lbs_oob:8
	; If deferred encode is queued (from UI), let _smat_tick finish it before TX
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

	; Optional pre-spot tune if CFG_TUNE != 0 and band not yet tuned
	mov.b	@(SMAT_OFF_CFG_TUNE:16, er3), r0l
	beq	.Lbs_ret1:8
	mov.b	@(SMAT_OFF_TUNED_CUR:16, er3), r0l
	bne	.Lbs_ret1:8
	mov.l	@held_keys:24, er0
	bne	.Lbs_defer_tune:8
	sub.b	r0l, r0l		; is_manual = 0 (CAT / key-idle start)
	bsr	smat_start_tune:16
	bra	.Lbs_ret1:8
.Lbs_defer_tune:
	; Key is still held (front-panel tap): defer tune launch to _smat_tick after release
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
; smat_start_tune(r0l = is_manual: 0=auto pre-spot, 1=manual check)
;   Launches FC-50 (iff smat_tuner_path r0h == 2, i.e. 16-15=EXT & FC-50 IN)
;   or ATU 5/8/10 W carrier on FT8 center (+1500 Hz) CW-U.
;   Returns r0l = 1 started, 0 denied.
; ---------------------------------------------------------------------------
smat_start_tune:
	mov.w	r0, @-er7		; save is_manual in r0l
	mov.l	#smat_ram, er3
	mov.b	@(SMAT_OFF_BAND_LEGAL:16, er3), r1l
	beq	.Lstn_deny:16

	; Determine tune kind BEFORE touching VFO:
	;   Auto (is_manual==0): 19-30==1 -> FC-50 iff r0h==2 (else deny), >=2 -> ATU
	;   Manual (is_manual!=0): FC-50 iff r0h==2, else ATU (5/8/10 W per 19-30)
	mov.b	@(SMAT_OFF_CFG_TUNE:16, er3), r1l
	mov.b	r0l, r0l
	bne	.Lstn_pick_man:8
	cmp.b	#1, r1l
	beq	.Lstn_try_fc50:8
	cmp.b	#2, r1l
	blo	.Lstn_deny:16
	bra	.Lstn_init_atu:8

.Lstn_pick_man:
	bsr	smat_tuner_path:16	; r0h = 2 iff FC-50 attached & IN
	cmp.b	#2, r0h
	beq	.Lstn_init_fc50:8
	bra	.Lstn_init_atu:8

.Lstn_try_fc50:
	bsr	smat_tuner_path:16	; r0h = 2 iff FC-50 attached & IN
	cmp.b	#2, r0h
	bne	.Lstn_deny:16

.Lstn_init_fc50:
	bsr	.Lstn_prep_vfo:8
	mov.w	@er7+, r0
	mov.b	#1, r1l
	mov.b	r0l, r0l
	beq	.Lstn_f_go:8
	bset	#7, r1l
.Lstn_f_go:
	mov.l	#smat_ram, er3
	mov.b	r1l, @(SMAT_OFF_TUNE_KIND:16, er3)
	mov.b	#SMAT_ST_TUNING, r0l
	mov.b	r0l, @(SMAT_OFF_STATE:16, er3)
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_start_tune:24
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Lstn_init_atu:
	bsr	.Lstn_prep_vfo:8
	; Determine ATU watts: CFG_TUNE 3->8W, 4->10W, else 5W
	mov.b	#5, r1h
	mov.b	@smat_ram+SMAT_OFF_CFG_TUNE:24, r0l
	cmp.b	#3, r0l
	beq	.Lstn_w8:8
	cmp.b	#4, r0l
	bne	.Lstn_wgo:8
	mov.b	#10, r1h
	bra	.Lstn_wgo:8
.Lstn_w8:
	mov.b	#8, r1h
.Lstn_wgo:
	mov.b	#SMAT_TUNE_WATCHDOG_S, r1l
	mov.w	#TXB_OWN3_TUNE_START, r0
	jsr	@tx_call:24
	mov.b	r0l, r0l
	beq	.Lstn_atu_fail:8
	bset	#SMAT_AF_TX_OWNED, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	mov.w	@er7+, r0
	mov.b	#2, r1l
	mov.b	r0l, r0l
	beq	.Lstn_a_go:8
	bset	#7, r1l
.Lstn_a_go:
	mov.l	#smat_ram, er3
	mov.b	r1l, @(SMAT_OFF_TUNE_KIND:16, er3)
	mov.b	#SMAT_ST_TUNING, r0l
	mov.b	r0l, @(SMAT_OFF_STATE:16, er3)
	mov.b	#1, r0l
	rts

.Lstn_prep_vfo:
	mov.l	#smat_ram, er3
	mov.b	@(SMAT_OFF_CUR_BAND:16, er3), r0l
	mov.b	r0l, @(SMAT_OFF_SAVED_BAND:16, er3)
	sub.w	r0, r0
	mov.b	r0l, @(SMAT_OFF_TUNE_FAILED:16, er3)
	mov.b	r0l, @(SMAT_OFF_SWR_STABLE:16, er3)
	mov.b	r0l, @(SMAT_OFF_SWR_PEAK:16, er3)
	mov.w	r0, @(SMAT_OFF_TUNE_TICKS:16, er3)
	mov.b	#0xff, r0l
	mov.b	r0l, @(SMAT_OFF_LAST_SWR:16, er3)
	mov.l	@(SMAT_OFF_RX_FREQ:16, er3), er0
	add.l	#1500, er0
	bra	.Lset_vfo_freq_cwu:16

.Lstn_atu_fail:
	mov.l	@smat_ram+SMAT_OFF_RX_FREQ:24, er0
	bsr	.Lset_vfo_freq_usb:16
.Lstn_deny:
	adds	#2, er7
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; _smat_tick (main_task_loop 0x0015E2, wraps stock scan_task 0x029B86)
; ---------------------------------------------------------------------------
_smat_tick:
	jsr	@scan_task:24

	; Quiet-RX fast path: zero overhead until SOTAmāt has ever been initialized
	mov.w	@smat_ram+SMAT_OFF_MAGIC:24, r0
	cmp.w	#SMAT_RAM_MAGIC, r0
	bne	.Ltk_fast_ret:8

	stm.l	er0-er3, @-er7
	stm.l	er4-er6, @-er7
	bsr	.Ltick_body:16
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
.Ltk_fast_ret:
	rts

.Ltick_body:
	; 1. Advance 1 ms TPU0 UTC clock (delta in r4l)
	mov.l	#smat_ram, er3
	mov.b	@main_dial_counter:24, r0l
	mov.b	@(SMAT_OFF_PREV_TICK:16, er3), r1l
	mov.b	r0l, @(SMAT_OFF_PREV_TICK:16, er3)
	sub.b	r1l, r0l		; wrapped u8 delta ms
	mov.b	r0l, r4l
	beq	.Ltb_clk_done:8

	extu.w	r0
	mov.w	@(SMAT_OFF_UTC_MS:16, er3), r1
	add.w	r0, r1
.Ltb_ms_lp:
	cmp.w	#1000, r1
	blo	.Ltb_ms_st:8
	add.w	#-1000, r1
	mov.b	@(SMAT_OFF_UTC_S:16, er3), r0l
	inc.b	r0l
	cmp.b	#60, r0l
	blo	.Ltb_sec_st:8
	sub.b	r0l, r0l
	mov.b	@(SMAT_OFF_UTC_M:16, er3), r0h
	inc.b	r0h
	cmp.b	#60, r0h
	blo	.Ltb_min_st:8
	sub.b	r0h, r0h
	mov.b	@(SMAT_OFF_UTC_H:16, er3), r2l
	inc.b	r2l
	cmp.b	#24, r2l
	blo	.Ltb_hr_st:8
	sub.b	r2l, r2l
.Ltb_hr_st:
	mov.b	r2l, @(SMAT_OFF_UTC_H:16, er3)
.Ltb_min_st:
	mov.b	r0h, @(SMAT_OFF_UTC_M:16, er3)
.Ltb_sec_st:
	mov.b	r0l, @(SMAT_OFF_UTC_S:16, er3)
	bra	.Ltb_ms_lp:8
.Ltb_ms_st:
	mov.w	r1, @(SMAT_OFF_UTC_MS:16, er3)
.Ltb_clk_done:

	; 2. 10 ms pulse flag in r4h
	sub.b	r4h, r4h
	btst	#0, @dial_motion_flags:24
	beq	.Ltb_not_10ms:8
	mov.b	#1, r4h
	mov.b	@(SMAT_OFF_NOTICE_TICKS:16, er3), r0l
	beq	.Ltb_not_10ms:8
	cmp.b	#0xff, r0l		; sticky notice
	beq	.Ltb_not_10ms:8
	dec.b	r0l
	mov.b	r0l, @(SMAT_OFF_NOTICE_TICKS:16, er3)
	bne	.Ltb_not_10ms:8
	mov.b	r0l, @(SMAT_OFF_NOTICE_CODE:16, er3)
.Ltb_not_10ms:

	; 3. Deferred FT8 encode (only when IDLE or ARMED — never mutate TONES mid-burst!)
	btst	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Ltb_no_reenc:8
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bhi	.Ltb_no_reenc:8
	bclr	#SMAT_AF_REENCODE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	jsr	@smat_format_and_encode:24
.Ltb_no_reenc:

	; 4. Release wait-key-release latch once all keys released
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
	rts

; --- STATE 1: ARMED (on FT8 USB dial; fires burst on 15s slot when SPOT_ACTIVE) ---
.Lst_armed:
	; Abort if user spins main VFO dial
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	@smat_ram+SMAT_OFF_ENC1_SNAP:24, r1l
	cmp.b	r1l, r0l
	bne	.Larm_abort:16

	; Abort if user switched VFO, swapped VFOs (SV;), or CAT retuned away
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x80, r0l
	mov.b	@smat_ram+SMAT_OFF_SAVED_VFO:24, r1l
	cmp.b	r1l, r0l
	bne	.Larm_cancel_ext:16
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(VFO_OFF_FREQ:16, er2), er0
	mov.l	@smat_ram+SMAT_OFF_RX_FREQ:24, er1
	cmp.l	er1, er0
	bne	.Larm_cancel_ext:16

	; Abort if user keyed PTT/CW/MOX, lost panel link, or entered SPLIT/MEM/menu/scan
	btst	#7, @panel_link:24
	beq	.Larm_abort:16
	btst	#4, @proc_eq_and_split_flags:24
	bne	.Larm_abort:16
	mov.b	@vfo_memory_mode_flags:24, r0l
	and.b	#0x7e, r0l
	bne	.Larm_abort:16
	mov.l	#.Lsmat_rx_guards, er2
	bsr	.Lsmat_rx_walk:16
	beq	.Larm_abort:16

	; Deferred pre-spot tune queued from front-panel [A] GO! (fires once keys released)
	btst	#SMAT_AF_PEND_TUNE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Larm_chk_ready:8
	mov.l	@held_keys:24, er0
	bne	.Ltb_ret:16
	bclr	#SMAT_AF_PEND_TUNE, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	sub.b	r0l, r0l		; is_manual = 0
	bsr	smat_start_tune:16
	rts

.Larm_chk_ready:
	; Ready to trigger next FT8 burst?
	mov.l	#smat_ram, er3
	mov.b	@(SMAT_OFF_SPOT_ACTIVE:16, er3), r0l
	beq	.Ltb_ret:16
	mov.b	@(SMAT_OFF_SYNCED:16, er3), r0l
	beq	.Ltb_ret:16
	mov.b	@(SMAT_OFF_UI_MODE:16, er3), r0l
	bne	.Ltb_ret:16
	mov.b	@(SMAT_OFF_MSG_VALID:16, er3), r0l
	beq	.Ltb_ret:16
	mov.b	@(SMAT_OFF_BAND_LEGAL:16, er3), r0l
	beq	.Ltb_ret:16

	; Check if at start of a 15-second UTC slot (UTC_S % 15 == 0, UTC_MS < 900)
	mov.b	@(SMAT_OFF_UTC_S:16, er3), r0l
	sub.b	r0h, r0h
	mov.b	#15, r1l
	divxu.b	r1l, r0			; r0l = slot 0..3, r0h = rem 0..14
	mov.b	r0h, r0h
	bne	.Ltb_ret:16
	mov.b	@(SMAT_OFF_LAST_SLOT:16, er3), r1l
	cmp.b	r1l, r0l
	beq	.Ltb_ret:16
	mov.w	@(SMAT_OFF_UTC_MS:16, er3), r2
	cmp.w	#900, r2
	bhs	.Ltb_ret:16

	; Wait until all panel keys are released before keying TX (use er1 so r0l slot stays intact!)
	mov.l	@held_keys:24, er1
	bne	.Ltb_ret:16

	; Latch slot, pick audio offset, switch to CW-U RF carrier, request TX Bus Owner 3
	mov.b	r0l, @(SMAT_OFF_LAST_SLOT:16, er3)
	bsr	.Lpick_tx_freq:16
	mov.l	@smat_ram+SMAT_OFF_TX_FREQ:24, er0
	bsr	.Lset_vfo_freq_cwu:16
	bsr	smat_recalc_eff_pwr:16
	mov.b	r0l, r1h		; 5 or 10 W
	mov.b	#SMAT_TX_WATCHDOG_S, r1l
	mov.w	#TXB_OWN3_START, r0
	jsr	@tx_call:24
	mov.b	r0l, r0l
	beq	.Larm_tx_fail:8
	bset	#SMAT_AF_TX_OWNED, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	bset	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	mov.b	#SMAT_ST_TX_WAIT, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	rts

.Larm_tx_fail:
	; Restore USB RX dial and abort spot
	mov.l	@smat_ram+SMAT_OFF_RX_FREQ:24, er0
	bsr	.Lset_vfo_freq_usb:16
	mov.b	#SMAT_N_BUSY, r0l
	bsr	smat_request_stop:16
	rts

.Larm_cancel_ext:
	; External CAT retune, VFO swap (SV;), or VFO selector switch:
	;   1. If borrowed VFO record still holds RX_FREQ (selector switch), restore into it.
	;   2. Else if opposite VFO record holds RX_FREQ (VFO swap SV;), restore into it.
	;   3. Else (explicit FA/FB retune), leave both VFOs untouched.
	mov.l	@smat_ram+SMAT_OFF_RX_FREQ:24, er1
	mov.b	@smat_ram+SMAT_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(VFO_OFF_FREQ:16, er2), er0
	cmp.l	er1, er0
	beq	.Larm_ext_res:8
	mov.b	@smat_ram+SMAT_OFF_SAVED_VFO:24, r0l
	xor.b	#0x80, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(VFO_OFF_FREQ:16, er2), er0
	cmp.l	er1, er0
	bne	.Larm_ext_dis:8
.Larm_ext_res:
	mov.l	@smat_ram+SMAT_OFF_SAVED_FREQ:24, er0
	mov.l	er0, @(VFO_OFF_FREQ:16, er2)
	mov.b	@smat_ram+SMAT_OFF_SAVED_MODE:24, r0l
	mov.b	r0l, @(VFO_OFF_MODE:16, er2)
.Larm_ext_dis:
	bsr	.Lrestore_bfos:16
	jsr	@vfo_load_rx:24
	jsr	@vfo_mark_dirty:24
	mov.l	#smat_ram, er3
	sub.b	r0l, r0l
	mov.b	r0l, @(SMAT_OFF_STATE:16, er3)
	mov.b	r0l, @(SMAT_OFF_SPOT_ACTIVE:16, er3)
	mov.b	r0l, @(SMAT_OFF_UI_MODE:16, er3)
	mov.b	r0l, @(SMAT_OFF_ARM_FLAGS:16, er3)
	mov.b	#SMAT_N_INT, r0l
	bsr	smat_set_notice:16
	rts

.Larm_abort:
	mov.b	#SMAT_N_INT, r0l
	bsr	smat_request_stop:16
	rts

; --- STATE 2: TX_WAIT (waiting for tx_rx_seq_state == 3 + PH2 carrier gate) ---
.Lst_tx_wait:
	mov.w	#TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Ltx_lost:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltb_ret:16
	btst	#2, @io_phdr:24
	beq	.Ltb_ret:16

	; Steady TX reached! Snapshot PH3 & DDS2 base, then start symbol 0 (160 ms exact)
	mov.l	#smat_ram, er3
	mov.b	@io_phdr:24, r0l
	mov.b	r0l, @(SMAT_OFF_SAVED_PH3:16, er3)
	mov.l	@dds_2nd_lo_word:24, er0
	mov.l	er0, @(SMAT_OFF_DDS2_BASE:16, er3)
	sub.b	r0l, r0l
	mov.b	r0l, @(SMAT_OFF_SYM_IDX:16, er3)
	mov.b	r0l, @(SMAT_OFF_TX_SETTLE:16, er3)
	mov.b	r0l, @(SMAT_OFF_SWR3_TICKS:16, er3)
	mov.w	#SMAT_SYM_MS, r0
	mov.w	r0, @(SMAT_OFF_SYM_MS:16, er3)
	sub.b	r0l, r0l
	jsr	@smat_get_tone:24
	bsr	smat_apply_tone:16
	mov.b	#SMAT_ST_TX_MOD, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	rts

; --- STATE 3: TX_MOD (79 FT8 symbols @ 160 ms exact = 12.640 s) ---
.Lst_tx_mod:
	; Verify TX Bus still active & radio still in steady TX
	mov.w	#TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Ltx_lost:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltx_lost:16

	; Main dial spin aborts immediately
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	@smat_ram+SMAT_OFF_ENC1_SNAP:24, r1l
	cmp.b	r1l, r0l
	bne	.Ltx_user_abort:16

	; 10 ms calibrated >= 3.0:1 SWR guard (after 500 ms settle, 500 ms sustained)
	mov.b	r4h, r4h
	beq	.Ltxm_step:16
	mov.b	@smat_ram+SMAT_OFF_TX_SETTLE:24, r0l
	cmp.b	#50, r0l
	bhs	.Ltxm_swr_chk:8
	inc.b	r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_TX_SETTLE:24
	bra	.Ltxm_step:16
.Ltxm_swr_chk:
	; Triggers if stock swr_display_flags bit 3 OR calibrated swr_sample >= 3.0:1 (30)
	btst	#3, @swr_display_flags:24
	bne	.Ltxm_swr_hit:8
	bsr	.Lsmat_read_swr:16	; r0l = calibrated SWR tenths (10..99, 0xff invalid)
	cmp.b	#0xff, r0l
	beq	.Ltxm_swr_clr:8
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SWR:24
	cmp.b	#30, r0l		; >= 3.0:1?
	blo	.Ltxm_swr_clr:8
.Ltxm_swr_hit:
	mov.b	@smat_ram+SMAT_OFF_SWR3_TICKS:24, r0l
	inc.b	r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SWR3_TICKS:24
	cmp.b	#50, r0l		; 500 ms sustained?
	blo	.Ltxm_step:8
	bsr	.Lrestore_dds2_base:16
	mov.b	#SMAT_N_SWR, r0l
	bsr	smat_request_stop:16
	rts
.Ltxm_swr_clr:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SWR3_TICKS:24

.Ltxm_step:
	mov.b	r4l, r4l		; dt_ms from TPU0
	beq	.Ltb_ret:16
	mov.b	r4l, r0l
	extu.w	r0
	mov.w	@smat_ram+SMAT_OFF_SYM_MS:24, r1
	sub.w	r0, r1
	bgt	.Ltxm_store_ms:8

	mov.b	@smat_ram+SMAT_OFF_SYM_IDX:24, r0l
.Ltxm_adv:
	add.w	#SMAT_SYM_MS, r1
	inc.b	r0l
	cmp.b	#SMAT_SYM_COUNT, r0l
	bhs	.Ltxm_finish_burst:8
	cmp.w	#0, r1
	ble	.Ltxm_adv:8
	mov.w	r1, @smat_ram+SMAT_OFF_SYM_MS:24
	mov.w	r0, @-er7
	jsr	@smat_get_tone:24
	bsr	smat_apply_tone:16
	mov.w	@er7+, r0
	mov.b	r0l, @smat_ram+SMAT_OFF_SYM_IDX:24
	rts

.Ltxm_store_ms:
	mov.w	r1, @smat_ram+SMAT_OFF_SYM_MS:24
	rts

.Ltxm_finish_burst:
	bsr	.Lrestore_dds2_base:16
	mov.w	#TXB_OWN3_CANCEL, r0
	jsr	@tx_call:24
	bset	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	mov.b	#SMAT_ST_TX_DRAIN, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	rts

.Ltx_user_abort:
	mov.b	#SMAT_N_INT, r0l
	bsr	smat_request_stop:16
	rts

.Ltx_lost:
	; Determine fault cause: Hi-SWR (bit 4), PLL/PA alarm (bit 6), or generic interrupt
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
	rts

; --- STATE 5: TUNING (FC-50 or inline ATU pre-flight/pre-spot tune) ---
.Lst_tuning:
	mov.b	r4h, r4h
	beq	.Ltb_ret:16
	mov.w	@smat_ram+SMAT_OFF_TUNE_TICKS:24, r0
	inc.w	#1, r0
	mov.w	r0, @smat_ram+SMAT_OFF_TUNE_TICKS:24

	mov.b	@smat_ram+SMAT_OFF_TUNE_KIND:24, r1l
	and.b	#0x03, r1l
	cmp.b	#1, r1l
	beq	.Ltun_fc50:16

	; Inline ATU carrier (tx-bus 0x0304): check active, sample SWR, early-stop <= 1.5:1
	mov.w	#TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Ltun_atu_ended:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltb_ret:16
	btst	#2, @io_phdr:24
	beq	.Ltb_ret:16

	mov.b	@forward:24, r0l
	mov.b	@smat_ram+SMAT_OFF_SWR_PEAK:24, r1l
	cmp.b	r1l, r0l
	bls	.Ltun_swr_rd:8
	mov.b	r0l, @smat_ram+SMAT_OFF_SWR_PEAK:24
.Ltun_swr_rd:
	bsr	.Lsmat_read_swr:16	; r0l = calibrated SWR tenths (10..99, 0xff invalid)
	cmp.b	#0xff, r0l
	beq	.Ltun_atu_rst:8
	mov.b	r0l, @smat_ram+SMAT_OFF_LAST_SWR:24
	; Skip first 500 ms startup and ignore foldback/alarm ticks
	mov.w	@smat_ram+SMAT_OFF_TUNE_TICKS:24, r3
	cmp.w	#50, r3
	blo	.Ltb_ret:16
	mov.b	@swr_display_flags:24, r3l
	and.b	#0x58, r3l
	bne	.Ltun_atu_rst:8
	cmp.b	#15, r0l		; <= 1.5:1?
	bhi	.Ltun_atu_rst:8
	mov.b	@smat_ram+SMAT_OFF_SWR_STABLE:24, r0l
	inc.b	r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SWR_STABLE:24
	cmp.b	#50, r0l		; 500 ms stable <= 1.5:1 -> early-stop!
	blo	.Ltb_ret:16
	mov.w	#TXB_OWN3_CANCEL, r0
	jsr	@tx_call:24
	bra	.Ltun_atu_ended:8
.Ltun_atu_rst:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SWR_STABLE:24
	rts

.Ltun_atu_ended:
	; Evaluate final SWR: fail if SWR > 2.5:1 or peak forward < 4
	mov.l	#smat_ram, er3
	mov.b	@(SMAT_OFF_SWR_PEAK:16, er3), r0l
	cmp.b	#4, r0l
	blo	.Ltun_mark_bad:8
	mov.b	@(SMAT_OFF_LAST_SWR:16, er3), r0l
	cmp.b	#25, r0l
	bhi	.Ltun_mark_bad:8
	mov.b	#1, r0l
	mov.b	r0l, @(SMAT_OFF_TUNED_CUR:16, er3)
	bra	.Ltun_to_drain:8

.Ltun_fc50:
	; Wait at least 300 ms for FC-50 start, timeout at 15 s (1500 ticks)
	cmp.w	#30, r0
	blo	.Ltb_ret:16
	cmp.w	#1500, r0
	bhs	.Ltun_fc50_to:8
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_get_state:24
	ldm.l	@er7+, er4-er6
	mov.b	r0l, r0l
	bne	.Ltb_ret:16
	btst	#7, @wait_tuner_flags:24
	bne	.Ltb_ret:16
	; FC-50 finished cleanly! Check if stock flagged Hi-SWR
	mov.b	@swr_display_flags:24, r0l
	btst	#4, r0l
	bne	.Ltun_mark_bad:8
	mov.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_TUNED_CUR:24
	bra	.Ltun_to_drain:8

.Ltun_fc50_to:
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_handle_abort_request:24
	ldm.l	@er7+, er4-er6
.Ltun_mark_bad:
	mov.b	#1, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_TUNE_FAILED:24

.Ltun_to_drain:
	bset	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	mov.b	#SMAT_ST_TX_DRAIN, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	rts

; --- STATE 4: TX_DRAIN (wait for confirmed full RX + FC-50 idle before VFO change) ---
.Lst_tx_drain:
	; Restore DDS2/PH3 here (in main-loop tick, never inside key-bus modal handler)
	bsr	.Lrestore_dds2_base:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Ltb_ret:16
	mov.b	@io_phdr:24, r0l
	and.b	#0x06, r0l
	bne	.Ltb_ret:16
	btst	#7, @wait_display_flags:24
	bne	.Ltb_ret:16
	btst	#SMAT_AF_TX_OWNED, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Ldr_fc50:8
	mov.w	#TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	mov.b	r0l, r0l
	bne	.Ltb_ret:16
	bclr	#SMAT_AF_TX_OWNED, @smat_ram+SMAT_OFF_ARM_FLAGS:24
.Ldr_fc50:
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_get_state:24
	ldm.l	@er7+, er4-er6
	mov.b	r0l, r0l
	bne	.Ltb_ret:16
	btst	#7, @wait_tuner_flags:24
	bne	.Ltb_ret:16

	; Full RX confirmed! Decide: stop/restore OR re-arm/complete burst
	btst	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24
	beq	.Ldr_full_stop:16
	bclr	#SMAT_AF_DRAIN_REARM, @smat_ram+SMAT_OFF_ARM_FLAGS:24

	; Did we just finish TUNING (TUNE_KIND != 0)?
	mov.b	@smat_ram+SMAT_OFF_TUNE_KIND:24, r0l
	beq	.Ldr_after_tx:8
	sub.b	r1l, r1l
	mov.b	r1l, @smat_ram+SMAT_OFF_TUNE_KIND:24

	; Restore USB RX dial after tune
	mov.l	@smat_ram+SMAT_OFF_RX_FREQ:24, er0
	bsr	.Lset_vfo_freq_usb:16
	mov.b	#SMAT_ST_ARMED, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24

	mov.b	@smat_ram+SMAT_OFF_TUNE_FAILED:24, r0l
	bne	.Ldr_tune_bad:8
	mov.b	#SMAT_N_TUNE_OK, r0l
	bsr	smat_set_notice:16
	rts
.Ldr_tune_bad:
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_SPOT_ACTIVE:24
	mov.b	#SMAT_N_TUNE_BAD, r0l
	bsr	smat_set_notice:16
	rts

.Ldr_after_tx:
	; Completed one 12.64 s FT8 burst!
	mov.b	@smat_ram+SMAT_OFF_BURST_DONE:24, r0l
	inc.b	r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_BURST_DONE:24
	mov.b	@smat_ram+SMAT_OFF_BURST_TOT:24, r1l
	cmp.b	r1l, r0l
	bhs	.Ldr_all_sent:8

	; More bursts to go: return to USB RX dial & wait for next 15s slot
	mov.l	@smat_ram+SMAT_OFF_RX_FREQ:24, er0
	bsr	.Lset_vfo_freq_usb:16
	mov.b	#SMAT_ST_ARMED, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	rts

.Ldr_all_sent:
	; All bursts sent! Snapshot MSG13 for confirmation toast & auto-restore QSO VFO!
	mov.l	#smat_ram+SMAT_OFF_MSG13, er0
	mov.l	#smat_ram+SMAT_OFF_TOAST_MSG, er1
	mov.b	#13, r2l
.Ldr_cpmsg:
	mov.b	@er0+, r2h
	mov.b	r2h, @er1+
	dec.b	r2l
	bne	.Ldr_cpmsg:8

	bsr	smat_restore_vfo:16
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	mov.b	r0l, @smat_ram+SMAT_OFF_SPOT_ACTIVE:24
	mov.b	#SMAT_N_SENT, r0l
	bsr	smat_set_notice:16
	stm.l	er4-er6, @-er7
	jsr	@beep_key_click:24
	ldm.l	@er7+, er4-er6
	rts

.Ldr_full_stop:
	bsr	smat_restore_vfo:16
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	mov.b	r0l, @smat_ram+SMAT_OFF_TUNE_KIND:24
	rts

; ---------------------------------------------------------------------------
; .Lsmat_read_swr -> r0l = calibrated SWR tenths (10..99, or 0xff invalid)
;   Calls swr_sample(r0l=fwd, r1l=rev, r2l=scale, r2h=1) -> r0h = high_tenths.
; Preserves er4-er6. Clobbers er0-er2.
; ---------------------------------------------------------------------------
.Lsmat_read_swr:
	bsr	smat_swr_scale:16	; r0l=1 & r2l=scale if valid
	beq	.Lsrs_bad:8
	mov.b	@forward:24, r0l
	mov.b	@reflected:24, r1l
	mov.b	#1, r2h
	jsr	@swr_sample:24		; returns r0h = high_tenths (10..99, 255 invalid)
	mov.b	r0h, r0l
	rts
.Lsrs_bad:
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; Shared guard walkers & constant tables
; ---------------------------------------------------------------------------
	RX_GUARD_DEFINE_WALKER .Lsmat_rx_walk
	TX_BUS_DEFINE_IS_BUSY .Lsmat_txb_busy
	SWR_DEFINE_LOOKUP_SCALE smat_swr_scale
	SWR_DEFINE_TUNER_PATH smat_tuner_path

	.section .rodata
	.align 2
.Lsmat_rx_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY tuner_active, 0x02
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x40
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY scan_status_flags, 0x80
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_ENTRY atas_active_and_tx_flags, 0xb0
	RX_GUARD_END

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
	.long	5250000,   5410000,   5357000	; 1: 60M (WRC-15 / US 60m w/ us-60m-vfo)
	.long	7000000,   7300000,   7074000	; 2: 40M
	.long	10100000,  10150000,  10136000	; 3: 30M
	.long	14000000,  14350000,  14074000	; 4: 20M
	.long	18068000,  18168000,  18100000	; 5: 17M
	.long	21000000,  21450000,  21074000	; 6: 15M
	.long	24890000,  24990000,  24915000	; 7: 12M
	.long	28000000,  29700000,  28074000	; 8: 10M
	.long	50000000,  54000000,  50313000	; 9: 6M
