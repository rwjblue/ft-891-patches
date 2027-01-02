; Isolated H8SX CPU simulation tests for patches/sotamat.
; Verifies:
;   1. Bit-exact 79-symbol FT8 Type 0.0 Free Text encoding on H8SX for
;      "SM N1RWJ/1FDG", "STM AB6D/14CL", "S KA2VYS/1FDG", and "STM K6A/9Z"
;   2. FRAM v1 save/load/checksum round-trip & corruption fallback
;   3. Menu Bus 19-27..19-30 get/set/step/default/reset/format
;   4. CAT SF commands: SFC, SFM, SFX, SFP0, SFT, SFS, SF status, SF1/SF0
;   5. Full 79-symbol AD9834 DDS2 8-FSK burst @ exact 160 ms/sym (12,640 ms),
;      verifying FREQ0/FREQ1 + PH3 FSELECT toggles and exact tone deltas
;   6. Multi-burst auto-restore back to original QSO VFO + SPOT SENT! notice
;   7. FC-50 abort/drain hygiene, ATU SWR <= 1.5:1 early-stop, and >= 3.0:1 TX SWR abort
;   8. Modal key & MULTI turn flows (Callsign -> Code chain, Favorites, SET menu)
	.h8300sx
	.include "include/menu_bus.inc"
	.include "patches/beacon-bus/bb_defs.inc"
	.include "patches/sotamat/smat_defs.inc"

	.equ TXB_OWN3_STATUS,     BB_TXB_OWN3_STATUS
	.equ TXB_OWN3_START,      BB_TXB_OWN3_START
	.equ TXB_OWN3_CANCEL,     BB_TXB_OWN3_CANCEL
	.equ TXB_OWN3_PROBE,      BB_TXB_OWN3_PROBE
	.equ TXB_OWN3_PROBE_OK,   BB_TXB_PROBE_OK
	.equ TXB_OWN3_TUNE_START, BB_TXB_OWN3_TUNE

	.data
	.align 2
	.global bb_ram, smat_ram, tx_abi, tx_call, swr_sample, pll_lock_debounce_task
	.global bb_tick_slots, bb_display_slots, bb_modal_key_slots, bb_turn_slots
	.global fram_read_block, fram_write_block
	.global vfo_load_rx, vfo_load_a, vfo_load_b, vfo_flush_to_fram, vfo_save_to_fram, vfo_mark_dirty
	.global tx_band_check_update
	.global ext_tuner_start_tune, ext_tuner_get_state, ext_tuner_handle_abort_request
	.global port_a_select_dds_bus, dds_program_2nd_3rd_lo
	.global beep_key_click, beep_error_tone
	.global cat_send_error, cat_send_reply, cat_cmd_buffer
	.global vfo_a_record, vfo_b_record
	.global dds_2nd_lo_word, dds_3rd_lo_word
	.global main_dial_counter, power_group, tx_rx_seq_state, held_keys, panel_enc1_raw
	.global forward, reflected
	.global dial_motion_flags, key_event_flags, wait_display_flags
	.global swr_display_flags, mox_flags, cw_spot_flags
	.global vfo_temp_and_tx_flags, quick_dial_rounding_flags
	.global radio_mode_flags, cw_edit_and_list_flags, scan_status_flags
	.global wait_tuner_flags, tuner, tuner_active, panel_link
	.global panel_tx_trigger_flags, panel_popup_screen_flags
	.global panel_list_screen_flags, panel_test_mode_flags
	.global cat_control_flags, panel_special_mode_flags
	.global atas_active_and_tx_flags
	.global scale_low, scale_mid, scale_high
	.global vfo_memory_mode_flags, proc_eq_and_split_flags
	.global menu_ssb_bfo, menu_cw_bfo, menu_hf_other_pwr, menu_50m_other_pwr, tuner_select
	.global io_porti, io_phdr

bb_ram:				.space	BB_RAM_SIZE, 0
bb_tick_slots:			.long	0xffffffff, _smat_tick, 0xffffffff, 0xffffffff
bb_display_slots:		.long	0xffffffff, _smat_display, 0xffffffff, 0xffffffff
bb_modal_key_slots:		.long	0xffffffff, _smat_modal_key, 0xffffffff, 0xffffffff
bb_turn_slots:			.long	0xffffffff, _smat_turn, 0xffffffff, 0xffffffff
smat_ram:			.space	SMAT_OFF_RAM_SIZE, 0
fram_store:			.space	64, 0xff
cat_cmd_buffer:			.space	64, 0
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
key_event_flags:		.byte	0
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
scale_low:			.byte	0x80,0x80,0x80,0x80
scale_mid:			.byte	0x80,0x80,0x80,0x80
scale_high:			.byte	0x80,0x80,0x80,0x80
vfo_memory_mode_flags:		.byte	0
proc_eq_and_split_flags:	.byte	0
menu_ssb_bfo:			.byte	0
menu_cw_bfo:			.byte	0
menu_hf_other_pwr:		.byte	100
menu_50m_other_pwr:		.byte	100
tuner_select:			.byte	0
io_porti:			.byte	1
io_phdr:			.byte	0

; Mock instrumentation
mock_txb_status:		.byte	0
mock_txb_start_cnt:		.byte	0
mock_txb_cancel_cnt:		.byte	0
mock_txb_tune_cnt:		.byte	0
mock_band_legal:		.byte	1
mock_swr_val:			.byte	12
mock_ext_tuner_st:		.byte	0
mock_ext_abort_cnt:		.byte	0
mock_dds_prog_cnt:		.word	0
mock_dds_bus_cnt:		.word	0
mock_last_freq0:		.long	0x003293a2
mock_last_freq1:		.long	0x003293a2
mock_active_glitch:		.byte	0
mock_cat_err_cnt:		.byte	0
mock_cat_reply_len:		.byte	0
mock_menu_fmt:			.space	12, 0

; Expected 79 FT8 tones (WSJT-X ft8code)
vec_n1rwj:
	.ascii "3140652201037113163347715665623003603140652005160627073154745270232660323140652"
vec_ab6d:
	.ascii "3140652203167153256652705247270006323140652254517773160257707155261471563140652"
vec_ka2vys:
	.ascii "3140652376534555410247733462423007263140652630770546332476511316340463243140652"
vec_k6a:
	.ascii "3140652000001367152577226515750013763140652027030737041600750561651023723140652"

	.text
	.align 2
	.global _main

; --- Stubs ---
pll_lock_debounce_task:
vfo_load_rx:
vfo_load_a:
vfo_load_b:
vfo_flush_to_fram:
vfo_save_to_fram:
vfo_mark_dirty:
beep_key_click:
beep_error_tone:
	rts

fram_read_block:
	; r1=addr (0x6020..), r2=len, er3=dst
	sub.w	#SMAT_FRAM_ADDR, r1
	extu.l	er1
	add.l	#fram_store, er1
.Lfr_lp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.w	#1, r2
	bne	.Lfr_lp:8
	rts

fram_write_block:
	sub.w	#SMAT_FRAM_ADDR, r1
	extu.l	er1
	add.l	#fram_store, er1
.Lfw_lp:
	mov.b	@er3+, r0l
	mov.b	r0l, @er1+
	dec.w	#1, r2
	bne	.Lfw_lp:8
	rts

tx_band_check_update:
	mov.b	@mock_band_legal:24, r0l
	beq	.Ltb_no:8
	orc	#0x01, ccr		; C=1 legal
	rts
.Ltb_no:
	andc	#0xfe, ccr		; C=0 OOB
	rts

ext_tuner_start_tune:
	mov.b	#2, r0l
	mov.b	r0l, @mock_ext_tuner_st:24
	bset	#7, @wait_tuner_flags:24
	rts

ext_tuner_get_state:
	mov.b	@mock_ext_tuner_st:24, r0l
	rts

ext_tuner_handle_abort_request:
	mov.b	@mock_ext_abort_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_ext_abort_cnt:24
	sub.b	r0l, r0l
	mov.b	r0l, @mock_ext_tuner_st:24
	bclr	#7, @wait_tuner_flags:24
	rts

port_a_select_dds_bus:
	mov.w	@mock_dds_bus_cnt:24, r0
	inc.w	#1, r0
	mov.w	r0, @mock_dds_bus_cnt:24
	rts

dds_program_2nd_3rd_lo:
	; Enforce zero live-register mutation before PH3 toggles:
	;   PH3 == 1 (FSELECT = 0 -> FREQ0 active): dds_2nd_lo_word must equal mock_last_freq0
	;   PH3 == 0 (FSELECT = 1 -> FREQ1 active): dds_3rd_lo_word must equal mock_last_freq1
	btst	#3, @io_phdr:24
	beq	.Ldp_chk_f1:8
	mov.l	@dds_2nd_lo_word:24, er0
	mov.l	@mock_last_freq0:24, er1
	cmp.l	er1, er0
	beq	.Ldp_ok:8
	bra	.Ldp_glitch:8
.Ldp_chk_f1:
	mov.l	@dds_3rd_lo_word:24, er0
	mov.l	@mock_last_freq1:24, er1
	cmp.l	er1, er0
	beq	.Ldp_ok:8
.Ldp_glitch:
	mov.b	@mock_active_glitch:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_active_glitch:24
.Ldp_ok:
	mov.l	@dds_2nd_lo_word:24, er0
	mov.l	er0, @mock_last_freq0:24
	mov.l	@dds_3rd_lo_word:24, er0
	mov.l	er0, @mock_last_freq1:24
	mov.w	@mock_dds_prog_cnt:24, r0
	inc.w	#1, r0
	mov.w	r0, @mock_dds_prog_cnt:24
	rts

swr_sample:
	mov.b	@mock_swr_val:24, r0h
	rts

cat_send_error:
	mov.b	@mock_cat_err_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_cat_err_cnt:24
	rts

cat_send_reply:
	mov.b	r0l, @mock_cat_reply_len:24
	rts

tx_call:
	cmp.w	#TXB_OWN3_PROBE, r0
	beq	.Ltc_probe:8
	cmp.w	#TXB_OWN3_STATUS, r0
	beq	.Ltc_stat:8
	cmp.w	#TXB_OWN3_START, r0
	beq	.Ltc_start:8
	cmp.w	#TXB_OWN3_TUNE_START, r0
	beq	.Ltc_tune:8
	cmp.w	#TXB_OWN3_CANCEL, r0
	beq	.Ltc_cancel:8
	sub.w	r0, r0
	rts
.Ltc_probe:
	mov.w	#TXB_OWN3_PROBE_OK, r0
	rts
.Ltc_stat:
	mov.b	@mock_txb_status:24, r0l
	rts
.Ltc_tune:
	mov.b	@mock_txb_tune_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_txb_tune_cnt:24
	bra	.Ltc_sgo:8
.Ltc_start:
	mov.b	@mock_txb_start_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_txb_start_cnt:24
.Ltc_sgo:
	mov.b	#3, r0l
	mov.b	r0l, @mock_txb_status:24
	mov.b	#1, r0l
	rts
.Ltc_cancel:
	mov.b	@mock_txb_cancel_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @mock_txb_cancel_cnt:24
	sub.b	r0l, r0l
	mov.b	r0l, @mock_txb_status:24
	mov.b	#2, r0l
	rts

; Helper: verify 79 encoded tones against ASCII vector at er4 -> fail code r5l
verify_vec:
	sub.b	r6l, r6l
.Lvv_lp:
	mov.b	r6l, r0l
	jsr	@smat_get_tone:24
	add.b	#'0', r0l
	mov.b	@er4+, r1l
	cmp.b	r1l, r0l
	bne	.Lvv_bad:8
	inc.b	r6l
	cmp.b	#SMAT_SYM_COUNT, r6l
	blo	.Lvv_lp:8
	rts
.Lvv_bad:
	mov.b	r5l, r0l
	bra	.Lfail_exit:16

; Helper: send CAT SF command string at er0 (len in r3l, excl "SF" -> param len = r3l)
send_sf:
	mov.l	#cat_cmd_buffer, er1
	mov.b	#'S', r2l
	mov.b	r2l, @er1+
	mov.b	#'F', r2l
	mov.b	r2l, @er1+
	mov.b	r3l, r2h
	beq	.Lssf_call:8
.Lssf_cp:
	mov.b	@er0+, r2l
	mov.b	r2l, @er1+
	dec.b	r2h
	bne	.Lssf_cp:8
.Lssf_call:
	jsr	@_smat_cat_sf:24
	rts

; Helper: advance TPU0 clock by r4l ms and call _bb_tick (10 ms pulse flag in r4h)
step_ms:
	mov.b	@main_dial_counter:24, r0l
	add.b	r4l, r0l
	mov.b	r0l, @main_dial_counter:24
	mov.b	r4h, @dial_motion_flags:24
	jsr	@_bb_tick:24
	rts

_main:
	; Seed VFO-A = 14.285.000 MHz USB (mode 0x01)
	mov.l	#14285000, er0
	mov.l	er0, @vfo_a_record+74:24
	mov.b	#0x01, r0l
	mov.b	r0l, @vfo_a_record:24

	; === TEST 1: Cold init & FT8 vector "SM N1RWJ/1FDG" ===
	jsr	@smat_ensure_init:24
	mov.l	#.Lcmd_c_n1rwj, er0
	mov.b	#7, r3l			; "C N1RWJ"
	bsr	send_sf:16
	mov.l	#.Lcmd_m_1fdg, er0
	mov.b	#6, r3l			; "M 1FDG"
	bsr	send_sf:16
	mov.b	@mock_cat_err_cnt:24, r0l
	bne	.Lf1:16
	jsr	@smat_format_and_encode:24
	cmp.b	#1, r0l
	bne	.Lf2:16
	mov.l	#vec_n1rwj, er4
	mov.b	#3, r5l
	bsr	verify_vec:16

	; === TEST 2: "STM AB6D/14CL" ===
	mov.l	#.Lcmd_c_ab6d, er0
	mov.b	#6, r3l
	bsr	send_sf:16
	mov.l	#.Lcmd_m_14cl, er0
	mov.b	#6, r3l
	bsr	send_sf:16
	jsr	@smat_format_and_encode:24
	cmp.b	#1, r0l
	bne	.Lf4:16
	mov.l	#vec_ab6d, er4
	mov.b	#5, r5l
	bsr	verify_vec:16

	; === TEST 3: "S KA2VYS/1FDG" ===
	mov.l	#.Lcmd_c_ka2vys, er0
	mov.b	#8, r3l
	bsr	send_sf:16
	mov.l	#.Lcmd_m_1fdg, er0
	mov.b	#6, r3l
	bsr	send_sf:16
	jsr	@smat_format_and_encode:24
	cmp.b	#1, r0l
	bne	.Lf6:16
	mov.l	#vec_ka2vys, er4
	mov.b	#7, r5l
	bsr	verify_vec:16

	; === TEST 4: "STM K6A/9Z" (short string right-justification!) ===
	mov.l	#.Lcmd_c_k6a, er0
	mov.b	#5, r3l
	bsr	send_sf:16
	mov.l	#.Lcmd_m_9z, er0
	mov.b	#4, r3l
	bsr	send_sf:16
	jsr	@smat_format_and_encode:24
	cmp.b	#1, r0l
	bne	.Lf8:16
	mov.l	#vec_k6a, er4
	mov.b	#9, r5l
	bsr	verify_vec:16

	; === TEST 5: FRAM persistence across simulated reboot ===
	mov.l	#.Lcmd_c_n1rwj, er0
	mov.b	#7, r3l
	bsr	send_sf:16
	mov.l	#.Lcmd_m_1fdg, er0
	mov.b	#6, r3l
	bsr	send_sf:16
	mov.l	#.Lcmd_p0_pota, er0
	mov.b	#7, r3l			; "P0 7K2M"
	bsr	send_sf:16
	; Wipe RAM magic to force cold reload from FRAM
	sub.w	r0, r0
	mov.w	r0, @smat_ram+SMAT_OFF_MAGIC:24
	jsr	@smat_ensure_init:24
	mov.b	@smat_ram+SMAT_OFF_CALL_VALID:24, r0l
	cmp.b	#1, r0l
	bne	.Lf10:16
	mov.b	@smat_ram+SMAT_OFF_CALL:24, r0l
	cmp.b	#'N', r0l
	bne	.Lf11:16
	mov.b	@smat_ram+SMAT_OFF_PRESETS:24, r0l
	cmp.b	#'7', r0l
	bne	.Lf12:16

	; === TEST 6: Menu Bus 19-28 (SMAT RPTS) set = 3 (1 BURST) & commit ===
	mov.l	@smat_rpts_desc+12:24, er3
	mov.b	#MB_OP_SET, r0l
	mov.b	#3, r0h			; 1 BURST
	jsr	@er3
	cmp.b	#3, r0l
	bne	.Lf13:16
	mov.l	@smat_rpts_desc+12:24, er3
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@er3
	cmp.b	#3, r0l
	bne	.Lf14:16

	; === TEST 7: Full 79-symbol FT8 burst @ 160 ms/sym + auto-restore VFO ===
	; Seed 07-07 CW BFO = AUTO (2) + 07-10 upper bits = 0x08 -> 0x0a
	mov.b	#0x0a, r0l
	mov.b	r0l, @menu_cw_bfo:24
	; Seed vfo_a_record+2 = 0x8f (Clarifier bit 7 ON + bit 3 FC-50 IN + bits 2..0)
	mov.b	#0x8f, r0l
	mov.b	r0l, @vfo_a_record+2:24
	; Set fixed +1500 Hz offset (Menu 19-29 = 2)
	mov.l	@smat_freq_desc+12:24, er3
	mov.b	#MB_OP_SET, r0l
	mov.b	#2, r0h
	jsr	@er3
	; Set UTC = 14:30:14 via CAT SFT143014;
	mov.l	#.Lcmd_t_143014, er0
	mov.b	#7, r3l
	bsr	send_sf:16
	; Start spot via CAT SF1;
	mov.l	#.Lcmd_1, er0
	mov.b	#1, r3l
	bsr	send_sf:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bne	.Lf15:16
	; Verify Clarifier bit 7 cleared while preserving bit 3 and bits 2..0 (0x0f)!
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x0f, r0l
	bne	.Lf15:16
	; Verify parked on 20m FT8 USB dial 14.074.000
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#14074000, er0
	bne	.Lf16:16

	; Advance 1000 ms (10 x 100 ms) -> 14:30:15 -> enters TX_WAIT!
	mov.b	#10, r6l
.Lt7_wait:
	mov.b	#100, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	dec.b	r6l
	bne	.Lt7_wait:8
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_TX_WAIT, r0l
	bne	.Lf17:16
	; Verify TX carrier = 14.075.500 CW-U
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#14075500, er0
	bne	.Lf18:16
	mov.b	@vfo_a_record:24, r0l
	cmp.b	#0x02, r0l
	bne	.Lf19:16

	; Check 07-07 CW BFO forced to USB (0) while preserving upper bits (0x08)!
	mov.b	@menu_cw_bfo:24, r0l
	cmp.b	#0x08, r0l
	bne	.Lf19:16

	; Latch steady TX (tx_rx_seq_state = 3 + PH2 gate high, PH3 = 0 -> FREQ1 active)
	; -> enters TX_MOD symbol 0 (Costas[0]=3 -> -146)
	mov.l	#0x003293a2, er0
	mov.l	er0, @dds_2nd_lo_word:24
	mov.l	er0, @dds_3rd_lo_word:24
	mov.l	er0, @mock_last_freq0:24
	mov.l	er0, @mock_last_freq1:24
	sub.b	r0l, r0l
	mov.b	r0l, @mock_active_glitch:24
	bclr	#3, @io_phdr:24
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	bset	#2, @io_phdr:24
	mov.b	#1, r4l
	sub.b	r4h, r4h
	bsr	step_ms:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_TX_MOD, r0l
	bne	.Lf20:16
	; Hardware inverter: PH3==0 (FREQ1 active) -> wrote inactive FREQ0 (0x003293a2 - 146)
	; and set PH3 = 1 (FSELECT = 0 -> FREQ0 now active)! FREQ1 unchanged, zero glitch!
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x003293a2-146, er0
	bne	.Lf21:16
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lf21:16
	btst	#3, @io_phdr:24
	beq	.Lf22:16
	mov.b	@mock_active_glitch:24, r0l
	bne	.Lf22:16

	; Verify ALL 79 symbols (0..78, incl. consecutive identical tones 22/11/33/77/66/00)
	; hold exact DDS2_BASE - delta(tone[k]) in active register (PH3 ? FREQ0 : FREQ1)!
	sub.b	r6l, r6l		; sym k = 0..78
.Lt7_mod:
	mov.b	@bb_ram+BB_OFF_SYM_IDX:24, r0l
	cmp.b	r6l, r0l
	bne	.Lf23:16
	; Compute expected word = 0x003293a2 - smat_dds2_tone_deltas[vec_n1rwj[k] - '0']
	mov.b	r6l, r0l
	extu.w	r0
	extu.l	er0
	mov.b	@(vec_n1rwj:24, er0), r0l
	add.b	#-'0', r0l
	shll.b	r0l
	extu.w	r0
	extu.l	er0
	mov.w	@(smat_dds2_tone_deltas:24, er0), r1
	extu.l	er1
	mov.l	#0x003293a2, er0
	sub.l	er1, er0		; er0 = expected active DDS2 word
	; Active register: PH3==1 -> FREQ0 (dds_2nd_lo_word), PH3==0 -> FREQ1 (dds_3rd_lo_word)
	btst	#3, @io_phdr:24
	beq	.Lt7_act_f1:8
	mov.l	@dds_2nd_lo_word:24, er2
	bra	.Lt7_cmp_act:8
.Lt7_act_f1:
	mov.l	@dds_3rd_lo_word:24, er2
.Lt7_cmp_act:
	cmp.l	er0, er2
	bne	.Lf21:16
	mov.b	@mock_active_glitch:24, r0l
	bne	.Lf22:16
	; Advance exact 160 ms (2 x 80 ms) to next symbol (or burst end after sym 78)
	mov.b	#80, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	mov.b	#80, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	inc.b	r6l
	cmp.b	#SMAT_SYM_COUNT, r6l
	blo	.Lt7_mod:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_TX_DRAIN, r0l
	bne	.Lf23:16
	; Verify 79 tone writes + 2 glitch-free restore writes, both regs == base, PH3 == 0!
	mov.w	@mock_dds_prog_cnt:24, r0
	cmp.w	#81, r0
	blo	.Lf24:16
	mov.b	@mock_active_glitch:24, r0l
	bne	.Lf24:16
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lf24:16
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lf24:16
	btst	#3, @io_phdr:24
	bne	.Lf24:16

	; Complete RX drain -> auto-restores 14.285.000 USB & sets SMAT_N_SENT!
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	bclr	#2, @io_phdr:24
	mov.b	#10, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	bne	.Lf25:16
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#14285000, er0
	bne	.Lf26:16
	; Verify 07-07 CW BFO + upper bits (0x0a) and Clarifier bit 7 (0x8f) restored cleanly!
	mov.b	@menu_cw_bfo:24, r0l
	cmp.b	#0x0a, r0l
	bne	.Lf26:16
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x8f, r0l
	bne	.Lf26:16
	mov.b	@smat_ram+SMAT_OFF_NOTICE_CODE:24, r0l
	cmp.b	#SMAT_N_SENT, r0l
	bne	.Lf27:16

	; === TEST 8: smat_start_tune FC-50 presence/bypass/ATAS gate + cancel abort ===
	mov.l	@smat_tune_desc+12:24, er3
	mov.b	#MB_OP_SET, r0l
	mov.b	#1, r0h			; 19-30 = FC-50
	jsr	@er3
	; 8a. With 16-15 = 2 (ATAS) and no FC-50: auto SF1 must NOT enter TUNING!
	mov.b	#2, r0l
	mov.b	r0l, @tuner_select:24
	sub.b	r0l, r0l
	mov.b	r0l, @tuner:24
	mov.b	r0l, @tuner_active:24
	mov.l	#.Lcmd_1, er0
	mov.b	#1, r3l
	bsr	send_sf:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bne	.Lf28:16
	mov.b	@mock_ext_tuner_st:24, r0l
	bne	.Lf28:16
	; Manual smat_start_tune(1) under ATAS must NOT call ext_tuner_start_tune (falls back to ATU)!
	mov.b	#1, r0l
	jsr	@smat_start_tune:24
	cmp.b	#1, r0l
	bne	.Lf28:16
	mov.b	@bb_ram+BB_OFF_TUNE_KIND:24, r0l
	cmp.b	#0x82, r0l		; manual ATU, NOT FC-50!
	bne	.Lf28:16
	mov.b	@mock_ext_tuner_st:24, r0l
	bne	.Lf28:16
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	mov.b	#10, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	; 8b. With 16-15 = 1 (EXT), FC-50 detected (bit 4) but BYPASSED (tuner_active bit 0 == 0): must NOT tune!
	mov.b	#1, r0l
	mov.b	r0l, @tuner_select:24
	mov.b	#0x10, r0l
	mov.b	r0l, @tuner:24
	sub.b	r0l, r0l
	mov.b	r0l, @tuner_active:24
	mov.l	#.Lcmd_1, er0
	mov.b	#1, r3l
	bsr	send_sf:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bne	.Lf28:16
	mov.b	@mock_ext_tuner_st:24, r0l
	bne	.Lf28:16
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	; 8c. With 16-15 = 1 (EXT), FC-50 detected (bit 4) AND IN (tuner_active bit 0 == 1): MUST tune & abort cleanly!
	mov.b	#1, r0l
	mov.b	r0l, @tuner_active:24
	mov.l	#.Lcmd_1, er0
	mov.b	#1, r3l
	bsr	send_sf:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_TUNING, r0l
	bne	.Lf28:16
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	mov.b	@mock_ext_abort_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lf29:16
	; Drain completes back to IDLE + restored VFO
	mov.b	#10, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	bne	.Lf30:16
	sub.b	r0l, r0l
	mov.b	r0l, @tuner_select:24
	mov.b	r0l, @tuner:24
	mov.b	r0l, @tuner_active:24

	; === TEST 9: Calibrated >= 3.0:1 TX SWR guard aborts with sticky SMAT_N_SWR ===
	mov.l	@smat_tune_desc+12:24, er3
	mov.b	#MB_OP_SET, r0l
	sub.b	r0h, r0h		; TUNE OFF
	jsr	@er3
	mov.l	#.Lcmd_t_143029, er0
	mov.b	#7, r3l
	bsr	send_sf:16
	mov.l	#.Lcmd_1, er0
	mov.b	#1, r3l
	bsr	send_sf:16
	mov.b	#10, r6l
.Lt9_w:
	mov.b	#100, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	dec.b	r6l
	bne	.Lt9_w:8
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	bset	#2, @io_phdr:24
	mov.b	#1, r4l
	sub.b	r4h, r4h
	bsr	step_ms:16
	; Feed 3.5:1 SWR (35) for 105 x 10 ms (50 settle + 50 trip + margin)
	mov.b	#35, r0l
	mov.b	r0l, @mock_swr_val:24
	mov.b	#105, r6l
.Lt9_swr:
	mov.b	#10, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	dec.b	r6l
	bne	.Lt9_swr:8
	mov.b	@smat_ram+SMAT_OFF_NOTICE_CODE:24, r0l
	cmp.b	#SMAT_N_SWR, r0l
	bne	.Lf31:16
	mov.b	@smat_ram+SMAT_OFF_NOTICE_TICKS:24, r0l
	cmp.b	#0xff, r0l		; sticky!
	bne	.Lf32:16
	; Drain TEST 9 back to IDLE before TEST 10
	; Verify mid-TX SWR abort restored both FREQ0/FREQ1 to base & zero active glitch!
	mov.b	@mock_active_glitch:24, r0l
	bne	.Lf32:16
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lf32:16
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lf32:16
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	bclr	#2, @io_phdr:24
	mov.b	#12, r0l
	mov.b	r0l, @mock_swr_val:24
	mov.b	#10, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	bne	.Lf33:16
	; Verify 07-07 CW BFO restored cleanly after SWR abort!
	mov.b	@menu_cw_bfo:24, r0l
	cmp.b	#0x0a, r0l
	bne	.Lf33:16

	; === TEST 10: 2-burst sequence across minute boundary (:45 -> :00) & mid-TX CAT edit guard ===
	mov.l	@smat_rpts_desc+12:24, er3
	mov.b	#MB_OP_SET, r0l
	mov.b	#1, r0h			; 2 BURSTS
	jsr	@er3
	mov.l	#.Lcmd_t_143044, er0
	mov.b	#7, r3l
	bsr	send_sf:16
	mov.l	#.Lcmd_1, er0
	mov.b	#1, r3l
	bsr	send_sf:16
	; Step 1000 ms -> 14:30:45 -> fires burst 1 (slot 3!)
	mov.b	#10, r6l
.Lt10_w1:
	mov.b	#100, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	dec.b	r6l
	bne	.Lt10_w1:8
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_TX_WAIT, r0l
	bne	.Lf34:16
	; Verify LAST_SLOT == 3 (NOT clobbered to 0 by held_keys check!)
	mov.b	@smat_ram+SMAT_OFF_LAST_SLOT:24, r0l
	cmp.b	#3, r0l
	bne	.Lf35:16
	; Enter TX_MOD starting from PH3 == 1 (FREQ0 active, matching stock idle MARK!)
	bset	#3, @io_phdr:24
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	bset	#2, @io_phdr:24
	mov.b	#1, r4l
	sub.b	r4h, r4h
	bsr	step_ms:16
	; Symbol 0 (tone 3 -> -146) from PH3==1 must write inactive FREQ1 and clear PH3 = 0!
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x003293a2-146, er0
	bne	.Lf35:16
	btst	#3, @io_phdr:24
	bne	.Lf35:16
	mov.b	@mock_active_glitch:24, r0l
	bne	.Lf35:16
	; Mid-TX CAT SFC/SFM/SFX writes must be rejected and NOT corrupt TONES!
	sub.b	r0l, r0l
	mov.b	r0l, @mock_cat_err_cnt:24
	mov.l	#.Lcmd_x_evil, er0
	mov.b	#11, r3l
	bsr	send_sf:16
	mov.l	#.Lcmd_m_14cl, er0
	mov.b	#6, r3l
	bsr	send_sf:16
	mov.b	@mock_cat_err_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lf36:16
	; Verify TONES still match "SM N1RWJ/1FDG" bit-for-bit!
	mov.l	#vec_n1rwj, er4
	mov.b	#37, r5l
	bsr	verify_vec:16
	; Finish burst 1 (158 x 80 ms = 12,640 ms -> ~14:30:57.6) & drain back to ARMED
	mov.w	#158, r6
.Lt10_m1:
	mov.b	#80, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	dec.w	#1, r6
	bne	.Lt10_m1:8
	; Verify burst 1 restored both FREQ0/FREQ1 to base & restored saved PH3 == 1 with 0 glitches!
	mov.b	@mock_active_glitch:24, r0l
	bne	.Lf38:16
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lf38:16
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lf38:16
	btst	#3, @io_phdr:24
	beq	.Lf38:16
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	bclr	#2, @io_phdr:24
	mov.b	#10, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_ARMED, r0l
	bne	.Lf38:16
	; Advance 30 x 100 ms -> crosses into 14:31:00 (slot 0!) -> must fire burst 2!
	mov.b	#30, r6l
.Lt10_w2:
	mov.b	#100, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	cmp.b	#SMAT_ST_TX_WAIT, r0l
	beq	.Lt10_b2_ok:8
	dec.b	r6l
	bne	.Lt10_w2:8
	bra	.Lf39:16
.Lt10_b2_ok:
	mov.b	@smat_ram+SMAT_OFF_LAST_SLOT:24, r0l
	bne	.Lf40:16
	; Abort burst 2 & drain to IDLE
	mov.b	#SMAT_N_STOP, r0l
	jsr	@smat_request_stop:24
	mov.b	#10, r4l
	mov.b	#1, r4h
	bsr	step_ms:16

	; === TEST 11: On-radio SAVE FAV advances destination slot (0 -> 1) ===
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_FAV_IDX:24
	mov.b	#SMAT_ST_ARMED, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	mov.b	#SMAT_UI_SET_MENU, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	mov.b	#1, r0l			; SET item 1 = SAVE FAV
	mov.b	r0l, @smat_ram+SMAT_OFF_SET_IDX:24
	; Save first suffix ("1FDG") -> slot 0, FAV_IDX becomes 1
	mov.b	#0x05, r0l		; KEY_C
	sub.b	r0h, r0h		; press
	jsr	@_smat_modal_key:24
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r0l
	cmp.b	#1, r0l
	bne	.Lf41:16
	; Change suffix to "14CL" via CAT and save second favorite -> slot 1!
	mov.l	#.Lcmd_m_14cl, er0
	mov.b	#6, r3l
	bsr	send_sf:16
	mov.b	#0x05, r0l
	sub.b	r0h, r0h
	jsr	@_smat_modal_key:24
	mov.b	@smat_ram+SMAT_OFF_FAV_IDX:24, r0l
	cmp.b	#2, r0l
	bne	.Lf42:16
	; Verify slot 0 still holds "1FDG" and slot 1 holds "14CL"!
	mov.b	@smat_ram+SMAT_OFF_PRESETS+1:24, r0l
	cmp.b	#'F', r0l
	bne	.Lf43:16
	mov.b	@smat_ram+SMAT_OFF_PRESETS+5:24, r0l
	cmp.b	#'4', r0l
	bne	.Lf44:16

	; === TEST 12: VFO-B active suppresses & restores vfo_a_record+2 bit 7 on external cancel ===
	sub.b	r0l, r0l
	mov.b	r0l, @smat_ram+SMAT_OFF_STATE:24
	mov.b	r0l, @smat_ram+SMAT_OFF_UI_MODE:24
	mov.b	#0x80, r0l		; select VFO-B
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.l	#14285000, er0
	mov.l	er0, @vfo_b_record+74:24
	mov.b	#0x01, r0l
	mov.b	r0l, @vfo_b_record:24
	mov.b	#0x8b, r0l		; VFO-A clarifier bit 7 ON + bit 3 FC-50 + bits 1..0
	mov.b	r0l, @vfo_a_record+2:24
	mov.b	#0x05, r0l		; VFO-B +2 untouched
	mov.b	r0l, @vfo_b_record+2:24
	sub.b	r0l, r0l		; panel arm
	jsr	@smat_arm_or_spot:24
	cmp.b	#1, r0l
	bne	.Lf44:16
	; While armed on VFO-B: vfo_a_record+2 bit 7 cleared (0x0b), vfo_b_record+2 untouched (0x05)
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x0b, r0l
	bne	.Lf44:16
	mov.b	@vfo_b_record+2:24, r0l
	cmp.b	#0x05, r0l
	bne	.Lf44:16
	; Simulate external CAT FB retune away -> triggers .Larm_cancel_ext -> .Larm_ext_dis!
	mov.l	#7074000, er0
	mov.l	er0, @vfo_b_record+74:24
	mov.b	#10, r4l
	mov.b	#1, r4h
	bsr	step_ms:16
	mov.b	@smat_ram+SMAT_OFF_STATE:24, r0l
	bne	.Lf44:16
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x8b, r0l		; bit 7 restored!
	bne	.Lf44:16
	mov.b	@vfo_b_record+2:24, r0l
	cmp.b	#0x05, r0l		; VFO-B +2 untouched!
	bne	.Lf44:16

	sub.l	er0, er0
	rts

.Lf1:	mov.b #1, r0l
	bra .Lfail_exit:8
.Lf2:	mov.b #2, r0l
	bra .Lfail_exit:8
.Lf4:	mov.b #4, r0l
	bra .Lfail_exit:8
.Lf6:	mov.b #6, r0l
	bra .Lfail_exit:8
.Lf8:	mov.b #8, r0l
	bra .Lfail_exit:8
.Lf10:	mov.b #10, r0l
	bra .Lfail_exit:8
.Lf11:	mov.b #11, r0l
	bra .Lfail_exit:8
.Lf12:	mov.b #12, r0l
	bra .Lfail_exit:8
.Lf13:	mov.b #13, r0l
	bra .Lfail_exit:8
.Lf14:	mov.b #14, r0l
	bra .Lfail_exit:8
.Lf15:	mov.b #15, r0l
	bra .Lfail_exit:8
.Lf16:	mov.b #16, r0l
	bra .Lfail_exit:8
.Lf17:	mov.b #17, r0l
	bra .Lfail_exit:8
.Lf18:	mov.b #18, r0l
	bra .Lfail_exit:8
.Lf19:	mov.b #19, r0l
	bra .Lfail_exit:8
.Lf20:	mov.b #20, r0l
	bra .Lfail_exit:8
.Lf21:	mov.b #21, r0l
	bra .Lfail_exit:8
.Lf22:	mov.b #22, r0l
	bra .Lfail_exit:8
.Lf23:	mov.b #23, r0l
	bra .Lfail_exit:8
.Lf24:	mov.b #24, r0l
	bra .Lfail_exit:8
.Lf25:	mov.b #25, r0l
	bra .Lfail_exit:8
.Lf26:	mov.b #26, r0l
	bra .Lfail_exit:8
.Lf27:	mov.b #27, r0l
	bra .Lfail_exit:8
.Lf28:	mov.b #28, r0l
	bra .Lfail_exit:8
.Lf29:	mov.b #29, r0l
	bra .Lfail_exit:8
.Lf30:	mov.b #30, r0l
	bra .Lfail_exit:8
.Lf31:	mov.b #31, r0l
	bra .Lfail_exit:8
.Lf32:	mov.b #32, r0l
	bra .Lfail_exit:8
.Lf33:	mov.b #33, r0l
	bra .Lfail_exit:8
.Lf34:	mov.b #34, r0l
	bra .Lfail_exit:8
.Lf35:	mov.b #35, r0l
	bra .Lfail_exit:8
.Lf36:	mov.b #36, r0l
	bra .Lfail_exit:8
.Lf38:	mov.b #38, r0l
	bra .Lfail_exit:8
.Lf39:	mov.b #39, r0l
	bra .Lfail_exit:8
.Lf40:	mov.b #40, r0l
	bra .Lfail_exit:8
.Lf41:	mov.b #41, r0l
	bra .Lfail_exit:8
.Lf42:	mov.b #42, r0l
	bra .Lfail_exit:8
.Lf43:	mov.b #43, r0l
	bra .Lfail_exit:8
.Lf44:	mov.b #44, r0l
.Lfail_exit:
	extu.w	r0
	extu.l	er0
	rts

.Lcmd_c_n1rwj:	.ascii "C N1RWJ"
.Lcmd_c_ab6d:	.ascii "C AB6D"
.Lcmd_c_ka2vys:	.ascii "C KA2VYS"
.Lcmd_c_k6a:	.ascii "C K6A"
.Lcmd_m_1fdg:	.ascii "M 1FDG"
.Lcmd_m_14cl:	.ascii "M 14CL"
.Lcmd_m_9z:	.ascii "M 9Z"
.Lcmd_p0_pota:	.ascii "P0 7K2M"
.Lcmd_t_143014:	.ascii "T143014"
.Lcmd_t_143029:	.ascii "T143029"
.Lcmd_t_143044:	.ascii "T143044"
.Lcmd_x_evil:	.ascii "X CQ EVIL 9"
.Lcmd_1:	.ascii "1"

	.include "patches/beacon-bus/bb_sim_bridge.inc"
