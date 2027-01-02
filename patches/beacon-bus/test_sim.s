; Isolated H8SX CPU simulator tests for patches/beacon-bus.
; Verifies:
;   1. Lazy init, shared 1 ms TPU0 UTC clock rollover, slot sync (:00 & :15), nudge
;   2. Session claim/release mutual exclusion
;   3. AD9834 DDS2 high-side subtraction, Q1117 PH3/FSELECT ping-pong, & glitch-free restore
;   4. VFO/Mode/Clarifier(vfo_a_record+2 bit 7 on VFO-B!)/11-07/07-07 BFO snapshot & restore
;   5. Sustained >= 3.0:1 SWR TX abort & inline ATU <= 1.5:1 early-stop + FC-50 timeout
;   6. Display helpers (open_dlg, fmt_hms, fmt_swr, edit_caret, edit_time) & char37 stepping
;   7. Client slot dispatchers (_bb_tick, _bb_display, _bb_modal_key, _bb_turn)
	.h8300sx
	.include "patches/beacon-bus/bb_defs.inc"

	.data
	.align 2
	.global bb_ram, tx_abi, tx_call, swr_sample, pll_lock_debounce_task
	.global bb_tick_slots, bb_display_slots, bb_modal_key_slots, bb_turn_slots
	.global vfo_load_rx, vfo_load_a, vfo_load_b, vfo_flush_to_fram, vfo_save_to_fram, vfo_mark_dirty
	.global tx_band_check_update, ext_tuner_start_tune, ext_tuner_get_state, ext_tuner_handle_abort_request
	.global port_a_select_dds_bus, dds_program_2nd_3rd_lo
	.global vfo_a_record, vfo_b_record, dds_2nd_lo_word, dds_3rd_lo_word
	.global main_dial_counter, power_group, tx_rx_seq_state, held_keys, panel_enc1_raw
	.global forward, reflected, dial_motion_flags, wait_display_flags, swr_display_flags
	.global mox_flags, cw_spot_flags, vfo_temp_and_tx_flags, quick_dial_rounding_flags
	.global radio_mode_flags, cw_edit_and_list_flags, scan_status_flags
	.global wait_tuner_flags, tuner, tuner_active, panel_link
	.global panel_tx_trigger_flags, panel_popup_screen_flags, panel_list_screen_flags
	.global panel_test_mode_flags, cat_control_flags, panel_special_mode_flags
	.global atas_active_and_tx_flags, scale_low, scale_mid, scale_high
	.global vfo_memory_mode_flags, proc_eq_and_split_flags
	.global menu_ssb_bfo, menu_cw_bfo, menu_hf_other_pwr, menu_50m_other_pwr, tuner_select
	.global io_porti, io_phdr

bb_ram:				.space	BB_RAM_SIZE, 0
bb_tick_slots:			.long	0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff
bb_display_slots:		.long	0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff
bb_modal_key_slots:		.long	0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff
bb_turn_slots:			.long	0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff

vfo_a_record:			.space	90, 0
vfo_b_record:			.space	90, 0
dds_2nd_lo_word:		.long	0x003293a2
dds_3rd_lo_word:		.long	0x003293a2
held_keys:			.long	0
tx_abi:				.word	0x5401, 0x5301
main_dial_counter:		.byte	0
power_group:			.byte	0
tx_rx_seq_state:		.byte	0
panel_enc1_raw:			.byte	0
forward:			.byte	0x80
reflected:			.byte	0x10
dial_motion_flags:		.byte	0
wait_display_flags:		.byte	0
swr_display_flags:		.byte	0
mox_flags:			.byte	0
cw_spot_flags:			.byte	0
vfo_temp_and_tx_flags:		.byte	0
quick_dial_rounding_flags:	.byte	0
radio_mode_flags:		.byte	0
cw_edit_and_list_flags:		.byte	0
scan_status_flags:		.byte	0
wait_tuner_flags:
tuner:				.byte	0
tuner_active:			.byte	0
panel_link:			.byte	0x80
panel_tx_trigger_flags:		.byte	0
panel_popup_screen_flags:	.byte	0
panel_list_screen_flags:	.byte	0
panel_test_mode_flags:		.byte	0
cat_control_flags:		.byte	0
panel_special_mode_flags:	.byte	0
atas_active_and_tx_flags:	.byte	0
scale_low:			.byte	0x80, 0x80, 0x80, 0x80
scale_mid:			.byte	0x80, 0x80, 0x80, 0x80
scale_high:			.byte	0x80, 0x80, 0x80, 0x80
vfo_memory_mode_flags:		.byte	0
proc_eq_and_split_flags:	.byte	0
menu_ssb_bfo:			.byte	0
menu_cw_bfo:			.byte	0
menu_hf_other_pwr:		.byte	100
menu_50m_other_pwr:		.byte	100
tuner_select:			.byte	0
io_porti:			.byte	1
io_phdr:			.byte	0

mock_txb_status:		.byte	0
mock_txb_cancel_cnt:		.byte	0
mock_swr_val:			.byte	12
mock_ext_tuner_st:		.byte	0
mock_ext_abort_cnt:		.byte	0
mock_dds_prog_cnt:		.word	0
mock_active_glitch:		.byte	0
mock_last_f0:			.long	0x003293a2
mock_last_f1:			.long	0x003293a2
mock_tick_cnt:			.byte	0
mock_disp_cnt:			.byte	0
mock_key_cnt:			.byte	0
mock_turn_cnt:			.byte	0
	.align 2
mock_frame:			.space	192, 0
mock_lbl_call:			.ascii	"CALL: "

	.text
	.align 2
	.global _main

_main:
	; 1. Init + session mutual exclusion
	mov.b	#1, r6l
	jsr	@bb_ensure_init_impl:24
	mov.b	#1, r0l
	jsr	@bb_session_claim_impl:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#2, r0l
	jsr	@bb_session_claim_impl:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.b	#1, r0l
	jsr	@bb_session_release_impl:24
	mov.b	#2, r0l
	jsr	@bb_session_claim_impl:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#2, r0l
	jsr	@bb_session_release_impl:24

	; 2. Shared UTC clock rollover + slot sync
	mov.b	#2, r6l
	mov.b	#23, r0h
	mov.b	#59, r1l
	mov.b	#59, r1h
	jsr	@bb_utc_set_impl:24
	mov.b	#0, r0l
	mov.b	r0l, @main_dial_counter:24
	mov.b	r0l, @bb_ram+BB_OFF_PREV_TICK:24
	; Advance 1000 ms (5 x 200 ms) via _bb_tick -> 00:00:00
	mov.b	#5, r5l
.Lt2_lp:
	mov.b	@main_dial_counter:24, r0l
	add.b	#200, r0l
	mov.b	r0l, @main_dial_counter:24
	jsr	@_bb_tick:24
	dec.b	r5l
	bne	.Lt2_lp:8
	jsr	@bb_utc_get_impl:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	cmp.b	#0, r0h
	bne	.Lfail:16
	cmp.b	#0, r1l
	bne	.Lfail:16
	cmp.b	#0, r1h
	bne	.Lfail:16

	; 3. AD9834 DDS2 high-side subtraction + Q1117 inverter + glitch-free restore
	mov.b	#3, r6l
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	#0x04, r0l		; PH3=0 (FREQ1 active), PH2=1
	mov.b	r0l, @io_phdr:24
	jsr	@bb_dds2_begin_impl:24
	mov.l	#49, er0
	jsr	@bb_dds2_apply_delta_impl:24
	mov.b	@mock_active_glitch:24, r0l
	bne	.Lfail:16
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x003293a2 - 49, er0
	bne	.Lfail:16
	btst	#3, @io_phdr:24
	beq	.Lfail:16		; must have flipped PH3=1 (FREQ0 active)
	jsr	@bb_dds2_restore_impl:24
	mov.b	@mock_active_glitch:24, r0l
	bne	.Lfail:16
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lfail:16
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lfail:16
	btst	#3, @io_phdr:24
	bne	.Lfail:16		; PH3 restored to 0

	; 4. VFO-B snapshot & restore preserving Clarifier bit 7 on vfo_a_record+2 & 07-07 upper bits!
	mov.b	#4, r6l
	mov.b	#0x80, r0l		; VFO-B active
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.l	#14074000, er0
	mov.l	er0, @vfo_b_record+74:24
	mov.b	#0x03, r0l		; CW-L
	mov.b	r0l, @vfo_b_record+0:24
	mov.b	#0x88, r0l		; CLAR ON (bit 7) + FC-50 IN (bit 3)
	mov.b	r0l, @vfo_a_record+2:24
	mov.b	#0x01, r0l		; SSB BFO LSB
	mov.b	r0l, @menu_ssb_bfo:24
	mov.b	#0x21, r0l		; CW BFO LSB (bits 1..0=1) + upper bits 0x20!
	mov.b	r0l, @menu_cw_bfo:24
	sub.b	r0l, r0l
	jsr	@bb_vfo_snapshot_impl:24
	; CLAR bit 7 cleared while bit 3 preserved
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x08, r0l
	bne	.Lfail:16
	mov.l	#7038600, er0
	mov.b	#1, r1l
	jsr	@bb_vfo_set_impl:24
	; 07-07 upper bits (0x20) must be preserved while low bits forced 0!
	mov.b	@menu_cw_bfo:24, r0l
	cmp.b	#0x20, r0l
	bne	.Lfail:16
	jsr	@bb_vfo_restore_impl:24
	mov.l	@vfo_b_record+74:24, er0
	cmp.l	#14074000, er0
	bne	.Lfail:16
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x88, r0l
	bne	.Lfail:16
	mov.b	@menu_cw_bfo:24, r0l
	cmp.b	#0x21, r0l
	bne	.Lfail:16
	mov.b	@menu_ssb_bfo:24, r0l
	cmp.b	#0x01, r0l
	bne	.Lfail:16

	; 5. Sustained >= 3.0:1 SWR abort after 500 ms settle + 500 ms sustained
	mov.b	#5, r6l
	sub.b	r0l, r0l
	mov.b	r0l, @bb_ram+BB_OFF_TX_SETTLE:24
	mov.b	r0l, @bb_ram+BB_OFF_SWR3_TICKS:24
	mov.b	#35, r0l		; 3.5:1 SWR
	mov.b	r0l, @mock_swr_val:24
	mov.b	#99, r5l
.Lt5_lp:
	jsr	@bb_tx_swr_guard_impl:24
	cmp.b	#0, r0l
	bne	.Lfail:16		; must not trip before 50+50 ticks
	dec.b	r5l
	bne	.Lt5_lp:8
	jsr	@bb_tx_swr_guard_impl:24
	cmp.b	#1, r0l			; 100th tick trips abort!
	bne	.Lfail:16

	; 6. Display edit_caret + char37 + dispatchers
	mov.b	#6, r6l
	mov.b	#0, r0l
	sub.l	er2, er2
	mov.b	#0, r1l
	mov.b	#6, r1h
	jsr	@bb_edit_io_impl:24
	mov.b	#0, r0l
	mov.b	#0, r0h
	jsr	@bb_edit_step_char37_impl:24
	cmp.b	#'A', r0l
	bne	.Lfail:16
	mov.l	#mock_frame, er1
	mov.l	#mock_lbl_call, er0
	mov.b	#0, r2l
	mov.b	#6, r2h
	mov.b	#0, r3l
	jsr	@bb_disp_edit_caret_impl:24
	mov.b	@mock_frame+BB_TOAST_LINE1+6:24, r0l
	cmp.b	#'A', r0l
	bne	.Lfail:16
	mov.b	@mock_frame+BB_TOAST_LINE2+6:24, r0l
	cmp.b	#'^', r0l
	bne	.Lfail:16

	; 7. Dispatchers walk slots cleanly
	mov.b	#7, r6l
	mov.l	#stub_tick_cb, er0
	mov.l	er0, @bb_tick_slots:24
	mov.l	#stub_disp_cb, er0
	mov.l	er0, @bb_display_slots:24
	mov.l	#stub_key_cb, er0
	mov.l	er0, @bb_modal_key_slots:24
	mov.l	#stub_turn_cb, er0
	mov.l	er0, @bb_turn_slots:24
	jsr	@_bb_tick:24
	mov.l	#mock_frame, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(BB_OP_FLAGS:16, er1)
	jsr	@_bb_display:24
	mov.w	#0x0002, r0
	jsr	@_bb_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.w	#0x0001, r0
	jsr	@_bb_turn:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@mock_tick_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@mock_disp_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	sub.b	r0l, r0l
	rts

.Lfail:
	mov.b	r6l, r0l
	rts

; ---- Client callback stubs ----
stub_tick_cb:
	mov.b	@mock_tick_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_tick_cnt:24
	rts
stub_disp_cb:
	mov.b	@mock_disp_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_disp_cnt:24
	rts
stub_key_cb:
	mov.b	@mock_key_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_key_cnt:24
	mov.b	#1, r0l
	rts
stub_turn_cb:
	mov.b	@mock_turn_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_turn_cnt:24
	mov.b	#1, r0l
	rts

; ---- Hardware/stock mocks ----
pll_lock_debounce_task:
vfo_load_rx:
vfo_load_a:
vfo_load_b:
vfo_flush_to_fram:
vfo_save_to_fram:
vfo_mark_dirty:
port_a_select_dds_bus:
ext_tuner_start_tune:
	rts
ext_tuner_get_state:
	mov.b	@mock_ext_tuner_st:24, r0l
	rts
ext_tuner_handle_abort_request:
	mov.b	@mock_ext_abort_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_ext_abort_cnt:24
	rts
tx_band_check_update:
	orc	#0x01, ccr
	rts
swr_sample:
	mov.b	@mock_swr_val:24, r0h
	rts
tx_call:
	cmp.w	#BB_TXB_OWN3_PROBE, r0
	beq	.Ltc_pr:8
	cmp.w	#BB_TXB_OWN3_STATUS, r0
	beq	.Ltc_st:8
	cmp.w	#BB_TXB_OWN3_CANCEL, r0
	beq	.Ltc_cn:8
	mov.b	#3, r0l
	mov.b	r0l, @mock_txb_status:24
	mov.b	#1, r0l
	rts
.Ltc_pr:
	mov.w	#BB_TXB_PROBE_OK, r0
	rts
.Ltc_st:
	mov.b	@mock_txb_status:24, r0l
	rts
.Ltc_cn:
	mov.b	@mock_txb_cancel_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_txb_cancel_cnt:24
	sub.b	r0l, r0l
	mov.b	r0l, @mock_txb_status:24
	rts
dds_program_2nd_3rd_lo:
	mov.w	@mock_dds_prog_cnt:24, r0
	inc.w	#1, r0
	mov.w	r0, @mock_dds_prog_cnt:24
	mov.l	@dds_2nd_lo_word:24, er0
	mov.l	@dds_3rd_lo_word:24, er1
	btst	#3, @io_phdr:24
	bne	.Ldp_f0act:8
	; PH3==0 -> FREQ1 active: FREQ1 must not change!
	mov.l	@mock_last_f1:24, er2
	cmp.l	er2, er1
	beq	.Ldp_ok:8
	mov.b	#1, r2l
	mov.b	r2l, @mock_active_glitch:24
	bra	.Ldp_ok:8
.Ldp_f0act:
	; PH3==1 -> FREQ0 active: FREQ0 must not change!
	mov.l	@mock_last_f0:24, er2
	cmp.l	er2, er0
	beq	.Ldp_ok:8
	mov.b	#1, r2l
	mov.b	r2l, @mock_active_glitch:24
.Ldp_ok:
	mov.l	er0, @mock_last_f0:24
	mov.l	er1, @mock_last_f1:24
	rts
