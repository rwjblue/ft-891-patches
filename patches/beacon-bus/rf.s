; Shared RF/hardware/TX/tune/VFO/DDS2 services for patches/beacon-bus.
; Preserves all #394, #399, #400 hardware fixes:
;   - sub.l high-side 1st TX mixer DDS2 polarity (decreasing DDS2 raises RF)
;   - PH3 / AD9834 FSELECT Q1117 hardware inverter polarity
;   - 11-07 SSB BFO & 07-07 CW BFO RAM sync (preserving upper bits of 07-07)
;   - Clarifier bit 7 on vfo_a_record+2 (0xff20cc) for BOTH VFO-A and VFO-B
;   - Glitch-free dual-register AD9834 FREQ0/FREQ1 & PH3 restore on RX
;   - TX-bus Owner 3 burst supervision, FC-50/ATU pre-TX tuning, & >= 3:1 SWR abort
; Original clean-room H8SX assembly (MIT).
	.h8300sx
	.include "include/rx_guards.inc"
	.include "include/tx_bus_probe.inc"
	.include "include/swr_math.inc"
	.include "include/swr_tuner_path.inc"
	.include "patches/beacon-bus/bb_defs.inc"
	.text
	.align 2

	.global bb_dds2_begin_impl
	.global bb_dds2_apply_delta_impl
	.global bb_dds2_restore_impl
	.global bb_vfo_snapshot_impl
	.global bb_vfo_set_impl
	.global bb_vfo_restore_impl
	.global bb_vfo_restore_ext_impl
	.global bb_vfo_check_drift_impl
	.global bb_check_band_legal_impl
	.global bb_calc_eff_pwr_impl
	.global bb_check_rx_idle_impl
	.global bb_read_swr_impl
	.global bb_tx_start_impl
	.global bb_tx_cancel_impl
	.global bb_tx_status_impl
	.global bb_tx_swr_guard_impl
	.global bb_rx_drained_impl
	.global bb_tune_start_impl
	.global bb_tune_step_impl
	.global bb_tune_info_impl

; ---------------------------------------------------------------------------
; AD9834 DDS2 SPI/FSK keying + glitch-free restore
; ---------------------------------------------------------------------------
bb_dds2_begin_impl:
	mov.b	@io_phdr:24, r0l
	mov.b	r0l, @bb_ram+BB_OFF_SAVED_PH3:24
	mov.l	@dds_2nd_lo_word:24, er0
	mov.l	er0, @bb_ram+BB_OFF_DDS2_BASE:24
	rts

; Input: er0 = unsigned 32-bit delta LSBs to subtract from DDS2_BASE.
bb_dds2_apply_delta_impl:
	mov.l	@bb_ram+BB_OFF_DDS2_BASE:24, er1
	sub.l	er0, er1		; er1 = DDS2_BASE - delta (high-side LO inversion)
	mov.l	er1, er0
.Ldds2_write_and_flip:
	; Hardware inverter (Q1117) between MAIN PH3 (FSK) and AD9834 FSELECT:
	;   PH3 == 0 -> FSELECT == 1 -> FREQ1 (dds_3rd_lo_word) is active
	;   PH3 == 1 -> FSELECT == 0 -> FREQ0 (dds_2nd_lo_word) is active
	btst	#3, @io_phdr:24
	bne	.Ldwf_freq1:8
	mov.l	er0, @dds_2nd_lo_word:24
	bsr	.Ldds2_prog:8
	bset	#3, @io_phdr:24
	rts
.Ldwf_freq1:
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

; Idempotent glitch-free restore of both AD9834 FREQ0/FREQ1 to DDS2_BASE
; (while still in steady TX) and PH3 to SAVED_PH3.
bb_dds2_restore_impl:
	mov.l	@bb_ram+BB_OFF_DDS2_BASE:24, er0
	beq	.Lrdb_ret:8
	sub.l	er1, er1
	mov.l	er1, @bb_ram+BB_OFF_DDS2_BASE:24
	mov.b	@tx_rx_seq_state:24, r1l
	cmp.b	#3, r1l
	bne	.Lrdb_ph3:8
	mov.l	er0, @-er7
	bsr	.Ldds2_write_and_flip:8
	mov.l	@er7+, er0
	bsr	.Ldds2_write_and_flip:8
.Lrdb_ph3:
	btst	#3, @bb_ram+BB_OFF_SAVED_PH3:24
	beq	.Lrdb_clr:8
	bset	#3, @io_phdr:24
	rts
.Lrdb_clr:
	bclr	#3, @io_phdr:24
.Lrdb_ret:
	rts

; ---------------------------------------------------------------------------
; VFO / Mode / Clarifier / BFO snapshot, set, restore, ext-cancel, & drift
; ---------------------------------------------------------------------------
.Lvfo_rec_from_flag:
	mov.l	#vfo_a_record, er2
	btst	#7, r0l
	beq	.Lvrf_ret:8
	mov.l	#vfo_b_record, er2
.Lvrf_ret:
	rts

.Lrestore_bfos_and_clar:
	mov.b	@bb_ram+BB_OFF_SAVED_BFO:24, r0l
	mov.b	r0l, @menu_ssb_bfo:24
	mov.b	@bb_ram+BB_OFF_SAVED_CW_BFO:24, r0l
	and.b	#0x03, r0l
	mov.b	@menu_cw_bfo:24, r0h
	and.b	#0xfc, r0h
	or.b	r0h, r0l
	mov.b	r0l, @menu_cw_bfo:24
	mov.b	@bb_ram+BB_OFF_SAVED_CLAR:24, r0l
	and.b	#0x80, r0l
	mov.b	@vfo_a_record+BB_VFO_OFF_CLAR:24, r0h
	and.b	#0x7f, r0h
	or.b	r0h, r0l
	mov.b	r0l, @vfo_a_record+BB_VFO_OFF_CLAR:24
	rts

; bb_vfo_snapshot_impl(r0l = flush_both: 0=active only, 1=settle both VFOs)
;   Returns er0 = saved active VFO Hz. Preserves er4-er6.
bb_vfo_snapshot_impl:
	stm.l	er4-er6, @-er7
	mov.b	r0l, r4l		; save flush_both

	mov.l	#bb_ram, er3
	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x80, r0l
	mov.b	r0l, @(BB_OFF_SAVED_VFO:16, er3)
	bsr	.Lvfo_rec_from_flag:8
	mov.l	@(BB_VFO_OFF_FREQ:16, er2), er5
	mov.l	er5, @(BB_OFF_SAVED_FREQ:16, er3)
	mov.b	@(BB_VFO_OFF_MODE:16, er2), r1l
	mov.b	r1l, @(BB_OFF_SAVED_MODE:16, er3)
	mov.b	@vfo_a_record+BB_VFO_OFF_CLAR:24, r1l
	mov.b	r1l, @(BB_OFF_SAVED_CLAR:16, er3)
	mov.b	@menu_ssb_bfo:24, r1l
	mov.b	r1l, @(BB_OFF_SAVED_BFO:16, er3)
	mov.b	@menu_cw_bfo:24, r1l
	mov.b	r1l, @(BB_OFF_SAVED_CW_BFO:16, er3)
	mov.b	@panel_enc1_raw:24, r1l
	mov.b	r1l, @(BB_OFF_ENC1_SNAP:16, er3)

	; Flush pending VFO FRAM saves BEFORE mutating RAM VFO or clearing CLAR
	stm.l	er4-er6, @-er7
	mov.b	r4l, r4l
	bne	.Lvsn_both:8
	jsr	@vfo_flush_to_fram:24
	bra	.Lvsn_clr:16

.Lvsn_both:
	mov.b	@dial_motion_flags:24, r0l
	and.b	#0xf0, r0l
	beq	.Lvsn_clr:16
	mov.b	@dial_motion_flags:24, r0l
	and.b	#0xa0, r0l
	cmp.b	#0xa0, r0l
	bne	.Lvsn_act:8
	btst	#7, @proc_eq_and_split_flags:24
	bne	.Lvsn_fa:8
	jsr	@vfo_load_b:24
	bra	.Lvsn_inact:8
.Lvsn_fa:
	jsr	@vfo_load_a:24
.Lvsn_inact:
	jsr	@vfo_flush_to_fram:24
	jsr	@vfo_load_rx:24
	jsr	@vfo_save_to_fram:24
	bra	.Lvsn_tail:8
.Lvsn_act:
	jsr	@vfo_load_rx:24
	jsr	@vfo_flush_to_fram:24
.Lvsn_tail:
	mov.b	@dial_motion_flags:24, r0l
	and.b	#0xf0, r0l
	beq	.Lvsn_clr:8
	jsr	@vfo_load_rx:24
	jsr	@vfo_flush_to_fram:24

.Lvsn_clr:
	ldm.l	@er7+, er4-er6
	bclr	#7, @vfo_a_record+BB_VFO_OFF_CLAR:24
	mov.l	er5, er0
	ldm.l	@er7+, er4-er6
	rts

; bb_vfo_set_impl(er0 = freq_hz, r1l = mode: 1=USB, 2=CW-U)
;   Preserves er4-er6. Clobbers er0-er3.
bb_vfo_set_impl:
	mov.l	er0, @-er7
	mov.w	r1, @-er7
	mov.b	@bb_ram+BB_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.w	@er7+, r1
	mov.l	@er7+, er0
	mov.l	er0, @(BB_VFO_OFF_FREQ:16, er2)
	mov.b	@bb_ram+BB_OFF_SAVED_MODE:24, r0l
	and.b	#0xf0, r0l
	or.b	r1l, r0l
	mov.b	r0l, @(BB_VFO_OFF_MODE:16, er2)
	mov.b	@menu_ssb_bfo:24, r0l
	and.b	#0xfc, r0l
	mov.b	r0l, @menu_ssb_bfo:24
	mov.b	@menu_cw_bfo:24, r0l
	and.b	#0xfc, r0l
	mov.b	r0l, @menu_cw_bfo:24
	bclr	#7, @vfo_a_record+BB_VFO_OFF_CLAR:24
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	jsr	@vfo_mark_dirty:24
	ldm.l	@er7+, er4-er6
	rts

; bb_vfo_restore_impl: restores saved VFO freq/mode/BFOs/clarifier without FRAM dirty.
bb_vfo_restore_impl:
	mov.b	@bb_ram+BB_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@bb_ram+BB_OFF_SAVED_FREQ:24, er0
	mov.l	er0, @(BB_VFO_OFF_FREQ:16, er2)
	mov.b	@bb_ram+BB_OFF_SAVED_MODE:24, r0l
	mov.b	r0l, @(BB_VFO_OFF_MODE:16, er2)
	bsr	.Lrestore_bfos_and_clar:16
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	jsr	@vfo_mark_dirty:24
	ldm.l	@er7+, er4-er6
	rts

; bb_vfo_restore_ext_impl(er0 = expected_rx_freq): handles SV;/CAT/selector abort.
bb_vfo_restore_ext_impl:
	mov.l	er0, er1
	mov.b	@bb_ram+BB_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(BB_VFO_OFF_FREQ:16, er2), er0
	cmp.l	er1, er0
	beq	.Lvre_res:8
	mov.b	@bb_ram+BB_OFF_SAVED_VFO:24, r0l
	xor.b	#0x80, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(BB_VFO_OFF_FREQ:16, er2), er0
	cmp.l	er1, er0
	bne	.Lvre_bfos:8
.Lvre_res:
	mov.l	@bb_ram+BB_OFF_SAVED_FREQ:24, er0
	mov.l	er0, @(BB_VFO_OFF_FREQ:16, er2)
	mov.b	@bb_ram+BB_OFF_SAVED_MODE:24, r0l
	mov.b	r0l, @(BB_VFO_OFF_MODE:16, er2)
.Lvre_bfos:
	bsr	.Lrestore_bfos_and_clar:16
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	jsr	@vfo_mark_dirty:24
	ldm.l	@er7+, er4-er6
	rts

; bb_vfo_check_drift_impl(er0 = expected_rx_freq, r1l = skip_freq_chk)
;   Returns r0l: 0=clean, 1=dial spin, 2=external VFO switch or retune.
bb_vfo_check_drift_impl:
	mov.b	@panel_enc1_raw:24, r2l
	mov.b	@bb_ram+BB_OFF_ENC1_SNAP:24, r2h
	cmp.b	r2h, r2l
	bne	.Lvcd_dial:8
	mov.b	@proc_eq_and_split_flags:24, r2l
	and.b	#0x80, r2l
	mov.b	@bb_ram+BB_OFF_SAVED_VFO:24, r2h
	cmp.b	r2h, r2l
	bne	.Lvcd_ext:8
	mov.b	r1l, r1l
	bne	.Lvcd_ok:8
	mov.l	er0, er1
	mov.b	r2h, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	@(BB_VFO_OFF_FREQ:16, er2), er0
	cmp.l	er1, er0
	bne	.Lvcd_ext:8
.Lvcd_ok:
	sub.b	r0l, r0l
	rts
.Lvcd_dial:
	mov.b	#1, r0l
	rts
.Lvcd_ext:
	mov.b	#2, r0l
	rts

; ---------------------------------------------------------------------------
; bb_check_band_legal_impl(er0 = probe_rf_hz) -> r0l = 1 legal CW-U TX, 0 OOB
; Preserves er4-er6. Clobbers er0-er3.
; ---------------------------------------------------------------------------
bb_check_band_legal_impl:
	stm.l	er4-er6, @-er7
	mov.l	er0, er4
	mov.b	@bb_ram+BB_OFF_SAVED_VFO:24, r0l
	bsr	.Lvfo_rec_from_flag:16
	mov.l	er2, er5
	mov.l	@(BB_VFO_OFF_FREQ:16, er5), er6
	mov.l	er4, @(BB_VFO_OFF_FREQ:16, er5)
	mov.b	@(BB_VFO_OFF_MODE:16, er5), r4h
	mov.b	r4h, r0l
	and.b	#0xf0, r0l
	or.b	#0x02, r0l		; CW-U
	mov.b	r0l, @(BB_VFO_OFF_MODE:16, er5)
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	jsr	@tx_band_check_update:24
	mov.b	#0, r0l
	bcc	.Lcbl_done:8
	mov.b	#1, r0l
.Lcbl_done:
	mov.w	r0, @-er7
	jsr	@vfo_load_rx:24
	mov.w	@er7+, r0
	ldm.l	@er7+, er4-er6
	mov.l	er6, @(BB_VFO_OFF_FREQ:16, er5)
	mov.b	r4h, r1l
	mov.b	r1l, @(BB_VFO_OFF_MODE:16, er5)
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7
	jsr	@vfo_load_rx:24
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldm.l	@er7+, er4-er6
	rts

; ---------------------------------------------------------------------------
; bb_calc_eff_pwr_impl(r0l = cfg_pwr, r0h = is_6m, r1l = force_5w) -> r0l = 5 or 10
; Preserves er2-er6.
; ---------------------------------------------------------------------------
bb_calc_eff_pwr_impl:
	mov.b	r0l, r0l
	beq	.Lcep_5:8
	mov.b	r1l, r1l
	bne	.Lcep_5:8
	mov.b	r0h, r0h
	bne	.Lcep_6m:8
	mov.b	@menu_hf_other_pwr:24, r0l
	bra	.Lcep_chk:8
.Lcep_6m:
	mov.b	@menu_50m_other_pwr:24, r0l
.Lcep_chk:
	cmp.b	#10, r0l
	blo	.Lcep_5:8
	mov.b	#10, r0l
	rts
.Lcep_5:
	mov.b	#5, r0l
	rts

; ---------------------------------------------------------------------------
; bb_check_rx_idle_impl(r0l = flags)
;   bit 0: also require TX Bus ABI + all owners idle + Owner 3 probe OK
;   bit 1: also require raw PLL lock (io_porti bit 0) & panel_link & 0x90 == 0x80
;   bit 2: also require swr_display_flags & 0x50 == 0 (HI-SWR / PLL alarm clear)
; Returns r0l = 1 idle/ready, 0 busy. Preserves er4-er6.
; ---------------------------------------------------------------------------
bb_check_rx_idle_impl:
	mov.b	r0l, r1l
	btst	#1, r1l
	bne	.Lcri_pl90:8
	btst	#7, @panel_link:24
	beq	.Lcri_no:8
	bra	.Lcri_vfo:8
.Lcri_pl90:
	mov.b	@panel_link:24, r0l
	and.b	#0x90, r0l
	cmp.b	#0x80, r0l
	bne	.Lcri_no:8
	btst	#0, @io_porti:24
	beq	.Lcri_no:8
.Lcri_vfo:
	btst	#4, @proc_eq_and_split_flags:24
	bne	.Lcri_no:8
	mov.b	@vfo_memory_mode_flags:24, r0l
	and.b	#0x7e, r0l
	bne	.Lcri_no:8
	btst	#2, r1l
	beq	.Lcri_walk:8
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x50, r0l
	bne	.Lcri_no:8
.Lcri_walk:
	mov.l	#.Lbb_rx_guards, er2
	bsr	bb_rx_guard_walk:16
	beq	.Lcri_no:8
	btst	#0, r1l
	beq	.Lcri_ok:8

	; Verify TX Bus 0.11+ Owner 3 present & idle across all owners
	mov.w	@tx_abi:24, r0
	cmp.w	#BB_TXB_ABI_MAGIC, r0
	bne	.Lcri_no:8
	bsr	bb_tx_bus_busy:16
	bne	.Lcri_no:8
	mov.w	#BB_TXB_OWN3_PROBE, r0
	jsr	@tx_call:24
	cmp.w	#BB_TXB_PROBE_OK, r0
	bne	.Lcri_no:8
	mov.w	#BB_TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	mov.b	r0l, r0l
	bne	.Lcri_no:8
.Lcri_ok:
	mov.b	#1, r0l
	rts
.Lcri_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; bb_read_swr_impl -> r0l = calibrated SWR tenths (10..99, or 0xff invalid)
; ---------------------------------------------------------------------------
bb_read_swr_impl:
	bsr	bb_swr_scale:16
	beq	.Lrs_bad:8
	mov.b	@forward:24, r0l
	mov.b	@reflected:24, r1l
	mov.b	#1, r2h
	jsr	@swr_sample:24
	mov.b	r0h, r0l
	rts
.Lrs_bad:
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; TX-bus Owner 3 burst start / cancel / status / sustained >=3:1 SWR guard / RX drain
; ---------------------------------------------------------------------------
; bb_tx_start_impl(er0 = tx_freq_hz, r1h = watts, r1l = watchdog_s) -> r0l = 1 started, 0 refused
bb_tx_start_impl:
	mov.w	r1, @-er7
	mov.l	er0, @bb_ram+BB_OFF_TX_FREQ:24
	mov.b	#2, r1l			; CW-U
	bsr	bb_vfo_set_impl:16
	mov.w	@er7+, r1
	mov.w	#BB_TXB_OWN3_START, r0
	jsr	@tx_call:24
	mov.w	#BB_TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Ltxs_fail:8
	mov.l	#bb_ram, er3
	sub.l	er0, er0
	mov.l	er0, @(BB_OFF_DDS2_BASE:16, er3)
	mov.b	r0l, @(BB_OFF_SWR3_TICKS:16, er3)
	mov.b	r0l, @(BB_OFF_TX_SETTLE:16, er3)
	mov.b	#1, r0l
	mov.b	r0l, @(BB_OFF_TX_OWNED:16, er3)
	rts
.Ltxs_fail:
	sub.b	r0l, r0l
	rts

bb_tx_cancel_impl:
	mov.b	@bb_ram+BB_OFF_TUNE_KIND:24, r0l
	and.b	#0x03, r0l
	cmp.b	#1, r0l			; FC-50 active?
	bne	.Ltxc_txb:8
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_KIND:24
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_handle_abort_request:24
	ldm.l	@er7+, er4-er6
	rts
.Ltxc_txb:
	mov.b	@bb_ram+BB_OFF_TX_OWNED:24, r0l
	beq	.Ltxc_ret:8
	mov.w	#BB_TXB_OWN3_CANCEL, r0
	jsr	@tx_call:24
.Ltxc_ret:
	rts

bb_tx_status_impl:
	mov.w	#BB_TXB_OWN3_STATUS, r0
	jmp	@tx_call:24

; bb_tx_swr_guard_impl (call on 10 ms pulse during TX_MOD)
;   Returns r0l = 1 if sustained >= 3.0:1 SWR aborted TX (DDS2 restored + TX cancelled), else 0.
bb_tx_swr_guard_impl:
	mov.b	@bb_ram+BB_OFF_TX_SETTLE:24, r0l
	cmp.b	#50, r0l
	blo	.Lsg_inc_settle:8
	btst	#3, @swr_display_flags:24
	bne	.Lsg_hit:8
	bsr	bb_read_swr_impl:16
	cmp.b	#0xff, r0l
	beq	.Lsg_clr:8
	mov.b	r0l, @bb_ram+BB_OFF_LAST_SWR:24
	cmp.b	#30, r0l
	blo	.Lsg_clr:8
.Lsg_hit:
	mov.b	@bb_ram+BB_OFF_SWR3_TICKS:24, r0l
	inc.b	r0l
	mov.b	r0l, @bb_ram+BB_OFF_SWR3_TICKS:24
	cmp.b	#50, r0l
	blo	.Lsg_ok:8
	bsr	bb_dds2_restore_impl:16
	mov.w	#BB_TXB_OWN3_CANCEL, r0
	jsr	@tx_call:24
	mov.b	#1, r0l
	rts
.Lsg_inc_settle:
	inc.b	r0l
	mov.b	r0l, @bb_ram+BB_OFF_TX_SETTLE:24
	bra	.Lsg_ok:8
.Lsg_clr:
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_SWR3_TICKS:24
.Lsg_ok:
	sub.b	r0l, r0l
	rts

; bb_rx_drained_impl -> r0l = 1 when DDS2 restored & full RX + FC-50 + TX-bus idle
bb_rx_drained_impl:
	bsr	bb_dds2_restore_impl:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Ldr_no:8
	mov.b	@io_phdr:24, r0l
	and.b	#0x06, r0l
	bne	.Ldr_no:8
	btst	#7, @wait_display_flags:24
	bne	.Ldr_no:8
	mov.b	@bb_ram+BB_OFF_TX_OWNED:24, r0l
	beq	.Ldr_fc50:8
	mov.w	#BB_TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	mov.b	r0l, r0l
	bne	.Ldr_no:8
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TX_OWNED:24
.Ldr_fc50:
	btst	#7, @wait_tuner_flags:24
	bne	.Ldr_no:8
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_get_state:24
	ldm.l	@er7+, er4-er6
	mov.b	r0l, r0l
	bne	.Ldr_no:8
	mov.b	#1, r0l
	rts
.Ldr_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Pre-TX FC-50 / ATU (5W/8W/10W) tuning supervision
; ---------------------------------------------------------------------------
; bb_tune_start_impl(er0 = tune_rf_hz, er2 = rx_freq_hz, r1l = cfg_tune, r1h = is_manual)
;   Returns r0l = 1 started, 0 denied/refused. Preserves er4-er6.
bb_tune_start_impl:
	stm.l	er4-er6, @-er7
	mov.l	er0, er4		; tune_rf_hz
	mov.l	er2, er5		; rx_freq_hz
	mov.w	r1, r6			; r6l = cfg_tune, r6h = is_manual

	; Decide FC-50 vs ATU BEFORE touching VFO
	mov.b	r6h, r6h
	bne	.Lts_man:8
	cmp.b	#1, r6l
	beq	.Lts_try_fc50:8
	cmp.b	#2, r6l
	blo	.Lts_deny:16
	bra	.Lts_atu:8
.Lts_man:
	bsr	bb_tuner_path:16
	cmp.b	#2, r0h
	beq	.Lts_fc50:8
	bra	.Lts_atu:8
.Lts_try_fc50:
	bsr	bb_tuner_path:16
	cmp.b	#2, r0h
	bne	.Lts_deny:16

.Lts_fc50:
	bsr	.Lts_prep:8
	mov.b	#1, r0l
	mov.b	r6h, r6h
	beq	.Lts_fk:8
	or.b	#0x80, r0l
.Lts_fk:
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_KIND:24
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_start_tune:24
	ldm.l	@er7+, er4-er6
	bra	.Lts_ok:16

.Lts_atu:
	bsr	.Lts_prep:8
	mov.b	#5, r1h
	cmp.b	#3, r6l
	beq	.Lts_w8:8
	cmp.b	#4, r6l
	bne	.Lts_wgo:8
	mov.b	#10, r1h
	bra	.Lts_wgo:8
.Lts_w8:
	mov.b	#8, r1h
.Lts_wgo:
	mov.b	#BB_TUNE_WATCHDOG_S, r1l
	mov.w	#BB_TXB_OWN3_TUNE, r0
	jsr	@tx_call:24
	mov.w	#BB_TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Lts_atu_fail:8
	mov.b	#1, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TX_OWNED:24
	mov.b	#2, r0l
	mov.b	r6h, r6h
	beq	.Lts_ak:8
	or.b	#0x80, r0l
.Lts_ak:
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_KIND:24
.Lts_ok:
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Lts_prep:
	mov.l	#bb_ram, er3
	sub.w	r0, r0
	mov.w	r0, @(BB_OFF_TUNE_TICKS:16, er3)
	mov.b	r0l, @(BB_OFF_SWR_STABLE:16, er3)
	mov.b	r0l, @(BB_OFF_SWR_PEAK:16, er3)
	mov.b	r0l, @(BB_OFF_TUNE_FAILED:16, er3)
	mov.b	#0xff, r0l
	mov.b	r0l, @(BB_OFF_LAST_SWR:16, er3)
	mov.l	er4, er0
	mov.b	#2, r1l			; CW-U
	bra	bb_vfo_set_impl:16

.Lts_atu_fail:
	mov.l	er5, er0
	mov.b	#1, r1l			; restore USB RX dial
	bsr	bb_vfo_set_impl:16
.Lts_deny:
	ldm.l	@er7+, er4-er6
	sub.b	r0l, r0l
	rts

; bb_tune_step_impl(r0l = is_10ms_pulse, r0h = foldback_80_flag)
;   Supervises FC-50 or ATU tuning until confirmed RX drain.
;   Returns r0l: 0=running, 1=done OK (drained), 2=done BAD (drained); r0h=tune_kind.
bb_tune_step_impl:
	stm.l	er4-er5, @-er7
	mov.w	r0, r4			; r4l = is_10ms, r4h = foldback_80

	mov.b	r4l, r4l
	beq	.Ltst_kind:8
	mov.w	@bb_ram+BB_OFF_TUNE_TICKS:24, r0
	inc.w	#1, r0
	mov.w	r0, @bb_ram+BB_OFF_TUNE_TICKS:24

.Ltst_kind:
	mov.b	@bb_ram+BB_OFF_TUNE_KIND:24, r5l
	mov.b	r5l, r0l
	and.b	#0x03, r0l
	cmp.b	#1, r0l
	beq	.Ltst_fc50:16

	; --- Inline ATU carrier tune ---
	mov.w	#BB_TXB_OWN3_STATUS, r0
	jsr	@tx_call:24
	cmp.b	#3, r0l
	bne	.Ltst_atu_drain:16

	mov.b	r4l, r4l
	beq	.Ltst_run:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Ltst_run:16
	btst	#2, @io_phdr:24
	beq	.Ltst_run:16

	; Track peak forward ADC
	mov.b	@forward:24, r1l
	mov.b	@bb_ram+BB_OFF_SWR_PEAK:24, r2l
	cmp.b	r2l, r1l
	bls	.Ltst_swr:8
	mov.b	r1l, @bb_ram+BB_OFF_SWR_PEAK:24
	mov.b	r1l, r2l
.Ltst_swr:
	mov.w	r2, @-er7
	bsr	bb_read_swr_impl:16
	mov.w	@er7+, r2
	cmp.b	#0xff, r0l
	beq	.Ltst_atu_rst:8
	mov.b	r0l, @bb_ram+BB_OFF_LAST_SWR:24

	; Skip first 500 ms startup and ignore foldback/alarm ticks
	mov.w	@bb_ram+BB_OFF_TUNE_TICKS:24, r3
	cmp.w	#50, r3
	blo	.Ltst_run:16
	mov.b	@swr_display_flags:24, r3l
	and.b	#0x58, r3l
	bne	.Ltst_atu_rst:8

	; Optional 80% forward foldback guard (fwd * 5 >= peak * 4)
	mov.b	r4h, r4h
	beq	.Ltst_chk15:8
	mov.b	@forward:24, r1l
	mov.b	#5, r1h
	mulxu.b	r1h, r1
	extu.w	r2
	shll.w	#2, r2
	cmp.w	r2, r1
	blo	.Ltst_atu_rst:8
.Ltst_chk15:
	cmp.b	#15, r0l		; <= 1.5:1?
	bhi	.Ltst_atu_rst:8
	mov.b	@bb_ram+BB_OFF_SWR_STABLE:24, r0l
	inc.b	r0l
	mov.b	r0l, @bb_ram+BB_OFF_SWR_STABLE:24
	cmp.b	#50, r0l		; 500 ms steady <= 1.5:1 -> early-stop!
	blo	.Ltst_run:16
	mov.w	#BB_TXB_OWN3_CANCEL, r0
	jsr	@tx_call:24
	bra	.Ltst_run:16

.Ltst_atu_rst:
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_SWR_STABLE:24
	bra	.Ltst_run:16

.Ltst_atu_drain:
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x58, r0l
	beq	.Ltst_ad_chk:8
	mov.b	#1, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_FAILED:24
.Ltst_ad_chk:
	bsr	bb_rx_drained_impl:16
	beq	.Ltst_run:16
	; Evaluate ATU match quality
	mov.b	@bb_ram+BB_OFF_TUNE_FAILED:24, r0l
	bne	.Ltst_bad:16
	mov.b	r4h, r4h
	bne	.Ltst_ad_swr:8
	mov.b	@bb_ram+BB_OFF_SWR_PEAK:24, r0l
	cmp.b	#4, r0l
	blo	.Ltst_bad:16
.Ltst_ad_swr:
	mov.b	@bb_ram+BB_OFF_LAST_SWR:24, r0l
	cmp.b	#0xff, r0l
	beq	.Ltst_ad_ff:8
	cmp.b	#25, r0l
	bhi	.Ltst_bad:16
	bra	.Ltst_ok:16
.Ltst_ad_ff:
	mov.b	r4h, r4h
	beq	.Ltst_bad:16		; sotamat requires a valid SWR sample
	bra	.Ltst_ok:16

.Ltst_fc50:
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x58, r0l
	beq	.Ltst_f_tmo:8
	mov.b	@bb_ram+BB_OFF_TUNE_FAILED:24, r0l
	bne	.Ltst_f_tmo:8
	mov.b	#1, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_FAILED:24
.Ltst_f_tmo:
	mov.w	@bb_ram+BB_OFF_TUNE_TICKS:24, r0
	cmp.w	#30, r0			; >= 300 ms settle before checking done
	blo	.Ltst_run:8
	cmp.w	#1500, r0		; 15 s safety timeout
	blo	.Ltst_f_poll:8
	mov.b	@bb_ram+BB_OFF_TUNE_FAILED:24, r0l
	cmp.b	#2, r0l
	beq	.Ltst_f_poll:8
	mov.b	#2, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_FAILED:24
	stm.l	er4-er6, @-er7
	jsr	@ext_tuner_handle_abort_request:24
	ldm.l	@er7+, er4-er6
.Ltst_f_poll:
	bsr	bb_rx_drained_impl:16
	beq	.Ltst_run:8
	mov.b	@bb_ram+BB_OFF_TUNE_FAILED:24, r0l
	bne	.Ltst_bad:8

.Ltst_ok:
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_KIND:24
	mov.b	r5l, r0h
	mov.b	#1, r0l
	ldm.l	@er7+, er4-er5
	rts
.Ltst_bad:
	mov.b	#1, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_FAILED:24
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_KIND:24
	mov.b	r5l, r0h
	mov.b	#2, r0l
	ldm.l	@er7+, er4-er5
	rts
.Ltst_run:
	mov.b	r5l, r0h
	sub.b	r0l, r0l
	ldm.l	@er7+, er4-er5
	rts

; bb_tune_info_impl(r0l = clear_kind: 1 clears TUNE_KIND)
;   Returns r0l = old TUNE_KIND, r0h = LAST_SWR, r1l = TUNE_FAILED.
bb_tune_info_impl:
	mov.b	r0l, r1h
	mov.b	@bb_ram+BB_OFF_TUNE_KIND:24, r0l
	mov.b	@bb_ram+BB_OFF_LAST_SWR:24, r0h
	mov.b	@bb_ram+BB_OFF_TUNE_FAILED:24, r1l
	mov.b	r1h, r1h
	beq	.Lti_ret:8
	sub.b	r1h, r1h
	mov.b	r1h, @bb_ram+BB_OFF_TUNE_KIND:24
.Lti_ret:
	rts

; ---------------------------------------------------------------------------
; Shared guard walkers & tables
; ---------------------------------------------------------------------------
	RX_GUARD_DEFINE_WALKER bb_rx_guard_walk
	TX_BUS_DEFINE_IS_BUSY bb_tx_bus_busy
	SWR_DEFINE_LOOKUP_SCALE bb_swr_scale
	SWR_DEFINE_TUNER_PATH bb_tuner_path

	.section .rodata
	.align 2
.Lbb_rx_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY tuner_active, 0x02
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY panel_tx_trigger_flags, 0x80
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
	RX_GUARD_ENTRY atas_active_and_tx_flags, 0xb0
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_ENTRY scan_status_flags, 0x80
	RX_GUARD_ENTRY quick_dial_rounding_flags, 0x80
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x41
	RX_GUARD_END
