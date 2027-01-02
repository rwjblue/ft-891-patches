; Isolated H8SX CPU unit tests for patches/wspr-beacon.
; Links against entry.s, encode.s, cat.s, menu.s, display.s and verifies:
;   1. Bit-exact 162-symbol (41 B packed) WSPR-2 encoding for 4 wsprd vectors
;   2. Band lookup and "CALL GRID" parser
;   3. AD9834 DDS2 FREQ0/FREQ1 ping-pong + PH3 FSELECT ordering + port_a_select_dds_bus
;   4. FRAM persistence + checksum fallback
;   5. CAT DT1 and BMC/BM commands
;   6. Exact 1 ms UTC clock rollover and 110,592 ms 162-symbol Bresenham frame
	.h8300sx
	.include "patches/beacon-bus/bb_defs.inc"
	.include "patches/wspr-beacon/wspr_defs.inc"
	.equ KEY_C, 5
	.equ TXB_WSPR_STATUS,     BB_TXB_OWN3_STATUS
	.equ TXB_WSPR_START,      BB_TXB_OWN3_START
	.equ TXB_WSPR_CANCEL,     BB_TXB_OWN3_CANCEL
	.equ TXB_WSPR_PROBE,      BB_TXB_OWN3_PROBE
	.equ TXB_WSPR_PROBE_OK,   BB_TXB_PROBE_OK
	.equ TXB_WSPR_TUNE_START, BB_TXB_OWN3_TUNE

	.data
	.align 2
	.global bb_ram, bb_tick_slots, bb_display_slots, bb_modal_key_slots, bb_turn_slots
bb_ram:             .space BB_RAM_SIZE, 0
bb_tick_slots:      .long _wspr_tick, 0xffffffff, 0xffffffff, 0xffffffff
bb_display_slots:   .long _wspr_display, 0xffffffff, 0xffffffff, 0xffffffff
bb_modal_key_slots: .long _wspr_modal_key, 0xffffffff, 0xffffffff, 0xffffffff
bb_turn_slots:      .long _wspr_turn, 0xffffffff, 0xffffffff, 0xffffffff

	.bss
	.align 2
	.global wspr_ram, tx_abi, vfo_a_record, vfo_b_record
	.global dds_2nd_lo_word, dds_3rd_lo_word, main_dial_counter
	.global tx_rx_seq_state, held_keys, panel_enc1_raw
	.global dial_motion_flags, key_event_flags, wait_display_flags
	.global swr_display_flags, mox_flags, cw_spot_flags
	.global vfo_temp_and_tx_flags, quick_dial_rounding_flags
	.global radio_mode_flags, cw_edit_and_list_flags, scan_status_flags
	.global wait_tuner_flags, panel_link, panel_tx_trigger_flags
	.global panel_popup_screen_flags, panel_list_screen_flags
	.global panel_test_mode_flags, cat_control_flags, panel_special_mode_flags
	.global atas_active_and_tx_flags, vfo_memory_mode_flags
	.global proc_eq_and_split_flags, io_porti, io_phdr, cat_cmd_buffer
	.global power_group, forward, reflected, tuner, tuner_active, tuner_select
	.global scale_low, scale_mid, scale_high
	.global menu_tx_tot_minutes, menu_ssb_bfo, menu_cw_bfo, menu_hf_other_pwr, menu_50m_other_pwr

wspr_ram:                 .space WSPR_OFF_RAM_SIZE
tx_abi:                   .space 4
vfo_a_record:             .space 90
vfo_b_record:             .space 90
dds_2nd_lo_word:          .space 4
dds_3rd_lo_word:          .space 4
main_dial_counter:        .space 1
tx_rx_seq_state:          .space 1
	.align 2
held_keys:                .space 4
panel_enc1_raw:           .space 1
dial_motion_flags:        .space 1
key_event_flags:          .space 1
wait_display_flags:       .space 1
swr_display_flags:        .space 1
mox_flags:                .space 1
cw_spot_flags:            .space 1
vfo_temp_and_tx_flags:    .space 1
quick_dial_rounding_flags:.space 1
radio_mode_flags:         .space 1
cw_edit_and_list_flags:   .space 1
scan_status_flags:        .space 1
wait_tuner_flags:         .space 1
tuner = wait_tuner_flags
tuner_active:             .space 1
tuner_select:             .space 1
power_group:              .space 1
forward:                  .space 1
reflected:                .space 1
scale_low:                .space 1
scale_mid:                .space 1
scale_high:               .space 1
menu_tx_tot_minutes:      .space 1
menu_ssb_bfo:             .space 1
menu_cw_bfo:              .space 1
menu_hf_other_pwr:        .space 1
menu_50m_other_pwr:       .space 1
panel_link:               .space 1
panel_tx_trigger_flags:   .space 1
panel_popup_screen_flags: .space 1
panel_list_screen_flags:  .space 1
panel_test_mode_flags:    .space 1
cat_control_flags:        .space 1
panel_special_mode_flags: .space 1
atas_active_and_tx_flags: .space 1
vfo_memory_mode_flags:    .space 1
proc_eq_and_split_flags:  .space 1
io_porti:                 .space 1
io_phdr:                  .space 1
	.align 2
cat_cmd_buffer:           .space 60

; Stub instrumentation & simulated FRAM
stub_fram:                .space 64
stub_dds_bus_sel:         .space 1
stub_active_glitch:       .space 1
	.align 2
stub_dds_prog_cnt:        .space 2
	.align 2
stub_last_freq0:          .space 4
stub_last_freq1:          .space 4
stub_cat_err_cnt:         .space 1
stub_cat_reply_len:       .space 1
stub_txb_state:           .space 1
stub_band_ok:             .space 1
stub_fc50_state:          .space 1
stub_fc50_abort_cnt:      .space 1
stub_call6:               .space 6
stub_grid4:               .space 4
	.align 2

	.text
	.align 2
	.global _main
	.global tx_call, pll_lock_debounce_task, fram_read_block, fram_write_block
	.global vfo_load_rx, vfo_load_a, vfo_load_b, vfo_flush_to_fram, vfo_save_to_fram, vfo_mark_dirty, tx_band_check_update
	.global port_a_select_dds_bus, dds_program_2nd_3rd_lo
	.global ext_tuner_start_tune, ext_tuner_get_state, ext_tuner_handle_abort_request, swr_sample
	.global beep_key_click, beep_error_tone, cat_send_error, cat_send_reply

_main:
	; --- Test 1: Bit-exact 162-symbol WSPR-2 encoder on 4 wsprd vectors ---
	mov.b	#11, r6l
	mov.l	#str_n1rwj, er0
	mov.b	#5, r1l
	mov.b	#37, r1h
	mov.l	#str_fn41, er2
	jsr	@_wspr_encode:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.l	#ref_n1rwj, er0
	bsr	.Lcmp41:16
	bne	.Lfail:16

	mov.b	#12, r6l
	mov.l	#str_k1jt, er0
	mov.b	#4, r1l
	mov.b	#30, r1h
	mov.l	#str_fn20, er2
	jsr	@_wspr_encode:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.l	#ref_k1jt, er0
	bsr	.Lcmp41:16
	bne	.Lfail:16

	mov.l	#str_kd2abc, er0
	mov.b	#6, r1l
	mov.b	#40, r1h
	mov.l	#str_em73, er2
	jsr	@_wspr_encode:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.l	#ref_kd2abc, er0
	bsr	.Lcmp41:16
	bne	.Lfail:16

	mov.l	#str_2e0abc, er0
	mov.b	#6, r1l
	mov.b	#37, r1h
	mov.l	#str_io91, er2
	jsr	@_wspr_encode:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.l	#ref_2e0abc, er0
	bsr	.Lcmp41:16
	bne	.Lfail:16

	; Check unpack of first 4 symbols of 2E0ABC IO91 37: 1, 1, 2, 0
	mov.b	#0, r0l
	jsr	@_wspr_unpack_sym:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#1, r0l
	jsr	@_wspr_unpack_sym:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	#2, r0l
	jsr	@_wspr_unpack_sym:24
	cmp.b	#2, r0l
	bne	.Lfail:16
	mov.b	#3, r0l
	jsr	@_wspr_unpack_sym:24
	cmp.b	#0, r0l
	bne	.Lfail:16

	; Reject invalid callsign / grid / dBm
	mov.l	#str_bad_call, er0
	mov.b	#5, r1l
	mov.b	#37, r1h
	mov.l	#str_fn41, er2
	jsr	@_wspr_encode:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	mov.l	#str_n1rwj, er0
	mov.b	#5, r1l
	mov.b	#38, r1h		; invalid dBm
	mov.l	#str_fn41, er2
	jsr	@_wspr_encode:24
	cmp.b	#0, r0l
	bne	.Lfail:16

	mov.b	#20, r6l
	; --- Test 2: Band lookup & parser ---
	mov.l	#14074000, er0
	jsr	@_wspr_find_band:24
	cmp.l	#14097100, er0
	bne	.Lfail:16
	mov.l	#7074000, er0
	jsr	@_wspr_find_band:24
	cmp.l	#7040100, er0
	bne	.Lfail:16
	mov.l	#15000000, er0
	jsr	@_wspr_find_band:24
	cmp.l	#0, er0
	bne	.Lfail:16

	mov.l	#str_ch5_ok, er0
	mov.b	#16, r1l
	mov.l	#stub_call6, er2
	mov.l	#stub_grid4, er3
	jsr	@_wspr_parse_call_grid:24
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.b	@stub_call6:24, r0l
	cmp.b	#'N', r0l
	bne	.Lfail:16
	mov.b	@stub_grid4+3:24, r0l
	cmp.b	#'1', r0l
	bne	.Lfail:16

	; Also accept 6-char grid ("n1rwj fn41ab") and truncate cleanly to "FN41"
	mov.l	#str_ch5_6g, er0
	mov.b	#16, r1l
	mov.l	#stub_call6, er2
	mov.l	#stub_grid4, er3
	jsr	@_wspr_parse_call_grid:24
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.b	@stub_grid4+3:24, r0l
	cmp.b	#'1', r0l
	bne	.Lfail:16

	mov.b	#30, r6l
	; --- Test 3: AD9834 DDS2 FREQ0/FREQ1 ping-pong & inverting PH3 FSELECT ---
	; Hardware inverter: PH3==0 -> FSELECT==1 (FREQ1 active), PH3==1 -> FSELECT==0 (FREQ0 active)
	mov.l	#0x003293a2, er0
	mov.l	er0, @bb_ram+BB_OFF_DDS2_BASE:24
	mov.l	er0, @dds_2nd_lo_word:24
	mov.l	er0, @dds_3rd_lo_word:24
	mov.l	er0, @stub_last_freq0:24
	mov.l	er0, @stub_last_freq1:24
	sub.b	r0l, r0l
	mov.b	r0l, @stub_active_glitch:24
	mov.b	#0xff, r0l
	mov.b	r0l, @bb_ram+BB_OFF_CUR_TONE:24
	sub.b	r0l, r0l
	mov.b	r0l, @io_phdr:24	; PH3 = 0 (FSELECT = 1 -> FREQ1 active)
	sub.w	r0, r0
	mov.w	r0, @stub_dds_prog_cnt:24

	; Apply tone 3 (-34): PH3==0 (FREQ1 active) -> must write inactive FREQ0 (0x329380)
	; and set PH3 = 1 (FSELECT = 0 -> FREQ0 active), leaving FREQ1 untouched!
	mov.b	#3, r0l
	jsr	@wspr_apply_tone:24
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x00329380, er0
	bne	.Lfail:16
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lfail:16
	btst	#3, @io_phdr:24
	beq	.Lfail:16
	mov.b	@stub_active_glitch:24, r0l
	bne	.Lfail:16
	mov.w	@stub_dds_prog_cnt:24, r0
	cmp.w	#1, r0
	bne	.Lfail:16

	; Repeat tone 3: must NOT reprogram DDS2 or toggle PH3 (PH3=1 -> active FREQ0 stays 0x329380!)
	mov.b	#3, r0l
	jsr	@wspr_apply_tone:24
	mov.w	@stub_dds_prog_cnt:24, r0
	cmp.w	#1, r0
	bne	.Lfail:16
	btst	#3, @io_phdr:24
	beq	.Lfail:16
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x00329380, er0
	bne	.Lfail:16

	; Apply tone 1 (-11): PH3==1 (FREQ0 active) -> must write inactive FREQ1 (0x329397)
	; and clear PH3 = 0 (FSELECT = 1 -> FREQ1 active), leaving FREQ0 untouched!
	mov.b	#1, r0l
	jsr	@wspr_apply_tone:24
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x00329397, er0
	bne	.Lfail:16
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x00329380, er0
	bne	.Lfail:16
	btst	#3, @io_phdr:24
	bne	.Lfail:16
	mov.b	@stub_active_glitch:24, r0l
	bne	.Lfail:16
	mov.w	@stub_dds_prog_cnt:24, r0
	cmp.w	#2, r0
	bne	.Lfail:16

	; Repeat tone 1: must NOT reprogram DDS2 or toggle PH3 (PH3=0 -> active FREQ1 stays 0x329397!)
	mov.b	#1, r0l
	jsr	@wspr_apply_tone:24
	mov.w	@stub_dds_prog_cnt:24, r0
	cmp.w	#2, r0
	bne	.Lfail:16
	btst	#3, @io_phdr:24
	bne	.Lfail:16
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x00329397, er0
	bne	.Lfail:16

	mov.b	#40, r6l
	; --- Test 4: Cold boot FRAM init, CAT DT1 & BMC persistence ---
	sub.w	r0, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_MAGIC:24
	; Set up CAT "BMC N1RWJ FN41;"
	mov.l	#cmd_bmc_set, er0
	mov.l	#cat_cmd_buffer, er1
	mov.b	#15, r2l
.Lcp_bmc:
	mov.b	@er0+, r3l
	mov.b	r3l, @er1+
	dec.b	r2l
	bne	.Lcp_bmc:8
	mov.b	#12, r3l		; "C N1RWJ FN41" = 12 bytes
	jsr	@_wspr_cat_bm:24
	mov.b	@stub_cat_err_cnt:24, r0l
	bne	.Lfail:16
	; Force cold-boot reload from stub_fram and verify callsign/grid survived!
	sub.w	r0, r0
	mov.w	r0, @wspr_ram+WSPR_OFF_MAGIC:24
	jsr	@wspr_ensure_init:24
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CALL:24, r0l
	cmp.b	#'N', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_GRID:24, r0l
	cmp.b	#'F', r0l
	bne	.Lfail:16

	; Test CAT DT1235959; -> advance 1000 ms -> DT1; must read DT1000000;
	mov.l	#cmd_dt_set, er0
	mov.l	#cat_cmd_buffer, er1
	mov.b	#10, r2l
.Lcp_dt:
	mov.b	@er0+, r3l
	mov.b	r3l, @er1+
	dec.b	r2l
	bne	.Lcp_dt:8
	mov.b	#7, r3l
	jsr	@_wspr_cat_dt:24
	mov.b	@stub_cat_err_cnt:24, r0l
	bne	.Lfail:16

	; Advance main_dial_counter by 200 ms x 5 = 1000 ms
	mov.b	#5, r4l
.Lroll_loop:
	mov.b	@main_dial_counter:24, r0l
	add.b	#200, r0l
	mov.b	r0l, @main_dial_counter:24
	jsr	@_bb_tick:24
	dec.b	r4l
	bne	.Lroll_loop:8

	mov.b	@bb_ram+BB_OFF_UTC_H:24, r0l
	bne	.Lfail:16
	mov.b	@bb_ram+BB_OFF_UTC_M:24, r0l
	bne	.Lfail:16
	mov.b	@bb_ram+BB_OFF_UTC_S:24, r0l
	bne	.Lfail:16
	mov.w	@bb_ram+BB_OFF_UTC_MS:24, r0
	bne	.Lfail:16

	mov.b	#50, r6l
	; --- Test 5: Exact 110,592 ms 162-symbol Bresenham modulation run ---
	mov.w	#0x5401, r0
	mov.w	r0, @tx_abi:24
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_link:24
	mov.b	#0x01, r0l
	mov.b	r0l, @io_porti:24
	mov.b	#1, r0l
	mov.b	r0l, @stub_band_ok:24
	mov.b	#10, r0l
	mov.b	r0l, @menu_hf_other_pwr:24
	mov.b	r0l, @menu_50m_other_pwr:24
	; Seed 07-07 CW BFO = LSB (1) + 07-10 upper bits (0x08) -> 0x09
	mov.b	#0x09, r0l
	mov.b	r0l, @menu_cw_bfo:24
	; Seed vfo_a_record+2 = 0x8f (Clarifier bit 7 ON + bit 3 FC-50 IN + bits 2..0)
	mov.b	#0x8f, r0l
	mov.b	r0l, @vfo_a_record+2:24
	mov.l	#14074000, er0
	mov.l	er0, @vfo_a_record+74:24
	mov.b	#1, r0l			; from_cat = 1
	jsr	@wspr_try_arm:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#14095600, er0		; retuned to 20m WSPR USB RX dial (14.095.600)
	bne	.Lfail:16
	; Verify 07-07 CW BFO cleared to USB (0) while preserving upper bits (0x08)
	mov.b	@menu_cw_bfo:24, r0l
	cmp.b	#0x08, r0l
	bne	.Lfail:16
	; Verify Clarifier bit 7 cleared while preserving bit 3 and bits 2..0 (0x0f)!
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x0f, r0l
	bne	.Lfail:16

	; Trigger :01 window by advancing 1000 ms (00:00:00 -> 00:00:01)
	mov.b	#5, r4l
.Ltrig_loop:
	mov.b	@main_dial_counter:24, r0l
	add.b	#200, r0l
	mov.b	r0l, @main_dial_counter:24
	jsr	@_bb_tick:24
	dec.b	r4l
	bne	.Ltrig_loop:8
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_WAIT, r0l
	bne	.Lfail:16
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#14097100, er0		; shifted to 20m WSPR RF carrier (14.097.100) for TX!
	bne	.Lfail:16

	; Simulate TX sequencer reaching state 3 + RF gate bit 2 high + PH3 = 1 (FREQ0 active)
	mov.l	#0x003293a2, er0
	mov.l	er0, @dds_2nd_lo_word:24
	mov.l	er0, @dds_3rd_lo_word:24
	mov.l	er0, @stub_last_freq0:24
	mov.l	er0, @stub_last_freq1:24
	sub.b	r0l, r0l
	mov.b	r0l, @stub_active_glitch:24
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	#0x0e, r0l		; PH3=1 (FREQ0 active), PH2=1 (carrier gate), PH1=1 (TX relay)
	mov.b	r0l, @io_phdr:24
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#51, r6l
	jsr	@_bb_tick:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_MOD, r0l
	bne	.Lfail:16

	; Step symbol-by-symbol across ALL 162 symbols (0..161) using exact Bresenham
	; 682/683/683 ms timing (total 110,591 ms through sym 161, +1 ms = 110,592 ms finish),
	; asserting on EVERY symbol (incl. consecutive identical tones!) that the active
	; register (PH3 ? FREQ0 : FREQ1) holds exact DDS2_BASE - delta(sym[k]) with 0 glitches!
	sub.b	r4l, r4l		; k = 0..161
	sub.b	r4h, r4h		; bres_phase = 0..2
.Lmod_sym_loop:
	mov.b	#52, r6l
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_MOD, r0l
	bne	.Lfail:16
	mov.b	#53, r6l
	mov.b	@bb_ram+BB_OFF_SYM_IDX:24, r0l
	cmp.b	r4l, r0l
	bne	.Lfail:16
	; Compute expected active DDS2 word = 0x003293a2 - wspr_tone_deltas[unpack(k)]
	mov.b	#54, r6l
	mov.b	r4l, r0l
	jsr	@_wspr_unpack_sym:24
	sub.l	er1, er1
	mov.b	r0l, r1l
	add.l	#wspr_tone_deltas, er1
	sub.l	er0, er0
	mov.b	@er1, r0l
	mov.l	#0x003293a2, er1
	sub.l	er0, er1		; er1 = expected active word
	btst	#3, @io_phdr:24
	beq	.Lmod_act_f1:8
	mov.l	@dds_2nd_lo_word:24, er2
	bra	.Lmod_act_cmp:8
.Lmod_act_f1:
	mov.l	@dds_3rd_lo_word:24, er2
.Lmod_act_cmp:
	cmp.l	er1, er2
	bne	.Lfail:16
	mov.b	#55, r6l
	mov.b	@stub_active_glitch:24, r0l
	bne	.Lfail:16

	; Advance symbol duration: 682 ms (phase 0) or 683 ms (phase 1, 2); on sym 161 advance 682 ms (-1 ms)!
	; (3 x 200 ms = 600 ms, then 82 or 83 ms, or 82 ms on final sym 161 since phase 161%3==2 -> 683-1=682!)
	mov.b	#3, r5l
.Lmod_sub200:
	mov.b	@main_dial_counter:24, r0l
	add.b	#200, r0l
	mov.b	r0l, @main_dial_counter:24
	jsr	@_bb_tick:24
	dec.b	r5l
	bne	.Lmod_sub200:8
	mov.b	#83, r5h
	mov.b	r4h, r4h
	bne	.Lmod_rem_chk161:8
	mov.b	#82, r5h
.Lmod_rem_chk161:
	cmp.b	#161, r4l
	bne	.Lmod_rem_step:8
	dec.b	r5h			; hold 1 ms short of 110,592 ms on sym 161!
.Lmod_rem_step:
	mov.b	@main_dial_counter:24, r0l
	add.b	r5h, r0l
	mov.b	r0l, @main_dial_counter:24
	jsr	@_bb_tick:24
	inc.b	r4h
	cmp.b	#3, r4h
	blo	.Lmod_next_k:8
	sub.b	r4h, r4h
.Lmod_next_k:
	inc.b	r4l
	cmp.b	#162, r4l
	blo	.Lmod_sym_loop:16

	; At exact 110,591 ms: MUST still be in TX_MOD at sym 161!
	mov.b	#56, r6l
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_MOD, r0l
	bne	.Lfail:16
	mov.b	@bb_ram+BB_OFF_SYM_IDX:24, r0l
	cmp.b	#161, r0l
	bne	.Lfail:16

	; Advance 1 more ms (total = exact 110,592 ms!): MUST finish & enter TX_DRAIN,
	; restoring BOTH FREQ0 and FREQ1 to 0x003293a2 and PH3 == 1 with zero glitch!
	mov.b	#57, r6l
	mov.b	@main_dial_counter:24, r0l
	inc.b	r0l
	mov.b	r0l, @main_dial_counter:24
	jsr	@_bb_tick:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_DRAIN, r0l
	bne	.Lfail:16
	mov.b	@bb_ram+BB_OFF_SYM_IDX:24, r0l
	cmp.b	#162, r0l
	bne	.Lfail:16
	mov.b	#58, r6l
	mov.b	@stub_active_glitch:24, r0l
	bne	.Lfail:16
	mov.l	@dds_2nd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lfail:16
	mov.l	@dds_3rd_lo_word:24, er0
	cmp.l	#0x003293a2, er0
	bne	.Lfail:16
	btst	#3, @io_phdr:24
	beq	.Lfail:16
	mov.b	#59, r6l

	; Confirm full RX -> automatically re-arms to ARMED for next duty-cycle window!
	sub.b	r0l, r0l
	mov.b	r0l, @stub_txb_state:24
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	r0l, @io_phdr:24
	mov.b	r0l, @wait_display_flags:24
	jsr	@_bb_tick:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_ARMED, r0l
	bne	.Lfail:16

	; Cancel -> restores original 14,074,000 Hz VFO, 07-07 CW BFO, and Clarifier bit 7 cleanly!
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	bne	.Lfail:16
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#14074000, er0
	bne	.Lfail:16
	mov.b	@menu_cw_bfo:24, r0l
	cmp.b	#0x09, r0l
	bne	.Lfail:16
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x8f, r0l
	bne	.Lfail:16

	; --- Test 7: Band-hopping helpers (SEQ wrap, RAND no-repeat, RANDOM offset) ---
	mov.b	#71, r6l
	mov.w	#0x02a8, r0		; 40/20/15/10m (bits 3,5,7,9)
	jsr	@_wspr_popcount11:24
	cmp.b	#4, r0l
	bne	.Lfail:16

	; SEQ cycle: 0xff -> 3 -> 5 -> 7 -> 9 -> 3
	mov.w	#0x02a8, r0
	mov.b	#0xff, r1l
	sub.b	r1h, r1h
	jsr	@_wspr_select_next_band:24
	cmp.b	#3, r0l
	bne	.Lfail:16
	mov.w	#0x02a8, r0
	mov.b	#3, r1l
	sub.b	r1h, r1h
	jsr	@_wspr_select_next_band:24
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.w	#0x02a8, r0
	mov.b	#9, r1l
	sub.b	r1h, r1h
	jsr	@_wspr_select_next_band:24
	cmp.b	#3, r0l
	bne	.Lfail:16

	; RAND never repeats cur_band when >= 2 bands enabled
	mov.b	#72, r6l
	mov.b	#5, r4l			; prev = 20m
	mov.b	#16, r4h
.Lrand_loop:
	mov.w	#0x02a8, r0
	mov.b	r4l, r1l
	mov.b	#1, r1h
	jsr	@_wspr_select_next_band:24
	cmp.b	r4l, r0l
	beq	.Lfail:16
	mov.b	r0l, r4l
	dec.b	r4h
	bne	.Lrand_loop:8

	; --- Test 8: CAT BMB custom mask read/write/reject ---
	mov.b	#73, r6l
	mov.l	#cat_cmd_buffer, er0
	mov.b	#'B', r1l
	mov.b	r1l, @er0+
	mov.b	#'M', r1l
	mov.b	r1l, @er0+
	mov.b	#'B', r1l
	mov.b	r1l, @er0+
	mov.b	#'0', r1l
	mov.b	r1l, @er0+
	mov.b	#'2', r1l
	mov.b	r1l, @er0+
	mov.b	#'8', r1l		; 0x028 = 40m (bit 3) + 20m (bit 5)
	mov.b	r1l, @er0+
	mov.b	#';', r1l
	mov.b	r1l, @er0
	mov.b	#4, r3l
	jsr	@_wspr_cat_bm:24
	mov.w	@wspr_ram+WSPR_OFF_CFG_MASK:24, r0
	cmp.w	#0x0028, r0
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CFG_BANDS:24, r0l
	cmp.b	#7, r0l			; auto-selected CUSTOM
	bne	.Lfail:16

	; Read back via BMB; -> "BMB028;"
	mov.b	#1, r3l
	jsr	@_wspr_cat_bm:24
	mov.b	@stub_cat_reply_len:24, r0l
	cmp.b	#7, r0l
	bne	.Lfail:16
	mov.b	@cat_cmd_buffer+3:24, r0l
	cmp.b	#'0', r0l
	bne	.Lfail:16
	mov.b	@cat_cmd_buffer+4:24, r0l
	cmp.b	#'2', r0l
	bne	.Lfail:16
	mov.b	@cat_cmd_buffer+5:24, r0l
	cmp.b	#'8', r0l
	bne	.Lfail:16

	; Reject empty mask BMB000;
	mov.b	#74, r6l
	mov.b	#'0', r1l
	mov.b	r1l, @cat_cmd_buffer+3:24
	mov.b	r1l, @cat_cmd_buffer+4:24
	mov.b	r1l, @cat_cmd_buffer+5:24
	mov.b	@stub_cat_err_cnt:24, r4l
	mov.b	#4, r3l
	jsr	@_wspr_cat_bm:24
	mov.b	@stub_cat_err_cnt:24, r0l
	cmp.b	r4l, r0l
	beq	.Lfail:16

	; --- Test 9: Multi-band SEQ SKIP on HI-SWR hops 40m -> 20m & stays ARMED ---
	mov.b	#75, r6l
	mov.l	#7074000, er0
	mov.l	er0, @vfo_a_record+74:24
	mov.b	#2, r0l			; SEQ SKIP
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_HOP:24
	mov.b	#1, r0l			; from_cat = 1
	jsr	@wspr_try_arm:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#7038600, er0		; armed on 40m USB RX dial (7.038.600)
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; Simulate TX on 40m then HI-SWR drop
	mov.b	#WSPR_ST_TX_MOD, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#2, r0l			; TX Bus dropped request (draining)
	mov.b	r0l, @stub_txb_state:24
	mov.b	#0x10, r0l		; HI-SWR bit 4
	mov.b	r0l, @swr_display_flags:24
	jsr	@_bb_tick:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_DRAIN, r0l
	bne	.Lfail:16
	mov.w	@wspr_ram+WSPR_OFF_RUN_MASK:24, r0
	cmp.w	#0x0020, r0		; 40m bit cleared, 20m bit remains!
	bne	.Lfail:16

	; Drain to RX & clear transient HI-SWR bit 4 -> hops cleanly to 20m (14,097,100)!
	sub.b	r0l, r0l
	mov.b	r0l, @stub_txb_state:24
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	r0l, @io_phdr:24
	mov.b	r0l, @wait_display_flags:24
	mov.b	r0l, @swr_display_flags:24
	jsr	@_bb_tick:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_ARMED, r0l
	bne	.Lfail:16
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#14095600, er0		; hopped to 20m USB RX dial!
	bne	.Lfail:16

	; Stop & verify original 40m 7,074,000 Hz restored
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#7074000, er0
	bne	.Lfail:16

	; --- Test 76: Front-panel callsign editor save (.Lec_save) ---
	mov.b	#76, r6l
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#WSPR_UI_EDIT_CALL, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	mov.b	#' ', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+0:24
	mov.b	#'K', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+1:24
	mov.b	#'1', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+2:24
	mov.b	#'A', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+3:24
	mov.b	#'B', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+4:24
	mov.b	#'C', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+5:24
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	sub.b	r0h, r0h		; phase 0 = press
	mov.b	#KEY_C, r0l		; [SAV]
	jsr	@_wspr_modal_key:24
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CALL+0:24, r0l
	cmp.b	#'K', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CALL+4:24, r0l
	cmp.b	#'C', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CALL+5:24, r0l
	cmp.b	#' ', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	cmp.b	#WSPR_UI_SET_MENU, r0l
	bne	.Lfail:16

	; --- Test 77: Cancelling during FC-50 tune calls ext_tuner_handle_abort_request ---
	mov.b	#77, r6l
	sub.b	r0l, r0l
	mov.b	r0l, @stub_fc50_abort_cnt:24
	mov.b	#1, r0l
	mov.b	r0l, @stub_fc50_state:24
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_tuner_flags:24
	mov.b	#WSPR_ST_TUNING, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#0x81, r0l		; manual FC-50 tune
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_KIND:24
	mov.b	#WSPR_N_STOP, r0l
	jsr	@wspr_request_stop:24
	mov.b	@stub_fc50_abort_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TX_DRAIN, r0l
	bne	.Lfail:16
	; Drain settles back to IDLE once FC-50 state & wait_tuner_flags clear
	sub.b	r0l, r0l
	mov.b	r0l, @stub_txb_state:24
	jsr	@_bb_tick:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	bne	.Lfail:16

	; --- Test 78: ATAS single-band guard in SET -> BANDS save (.Leb_save) ---
	mov.b	#78, r6l
	mov.b	#2, r0l			; 16-15 = ATAS
	mov.b	r0l, @tuner_select:24
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_BANDS:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_HOP_ACTIVE:24
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#WSPR_UI_EDIT_BANDS, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	mov.w	#0x01a4, r0		; 4 bands (40/20/15/10) -> must be rejected for ATAS!
	mov.w	r0, @wspr_ram+WSPR_OFF_EDIT_MASK:24
	sub.b	r0h, r0h
	mov.b	#KEY_C, r0l		; [SAV]
	jsr	@_wspr_modal_key:24
	mov.b	@wspr_ram+WSPR_OFF_CFG_BANDS:24, r0l
	bne	.Lfail:16		; must NOT switch to CUSTOM!
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_CODE:24, r0l
	cmp.b	#WSPR_N_ATAS, r0l
	bne	.Lfail:16
	; Single-band mask under ATAS succeeds with HOP_ACTIVE == 0
	mov.b	#WSPR_UI_EDIT_BANDS, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	mov.w	#0x0004, r0		; 40m only (1 band)
	mov.w	r0, @wspr_ram+WSPR_OFF_EDIT_MASK:24
	sub.b	r0h, r0h
	mov.b	#KEY_C, r0l		; [SAV]
	jsr	@_wspr_modal_key:24
	mov.b	@wspr_ram+WSPR_OFF_CFG_BANDS:24, r0l
	cmp.b	#7, r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_HOP_ACTIVE:24, r0l
	bne	.Lfail:16

	; --- Test 79: FC-50 15 s timeout requests abort once & drains before VFO change ---
	mov.b	#79, r6l
	sub.b	r0l, r0l
	mov.b	r0l, @stub_fc50_abort_cnt:24
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_FAILED:24
	mov.b	#1, r0l
	mov.b	r0l, @stub_fc50_state:24
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_tuner_flags:24
	mov.b	#3, r0l			; TX sequencer still active!
	mov.b	r0l, @tx_rx_seq_state:24
	mov.l	#7040100, er0
	mov.l	er0, @vfo_a_record+74:24
	mov.l	#7038600, er0
	mov.l	er0, @bb_ram+BB_OFF_RX_FREQ:24
	mov.b	#WSPR_ST_TUNING, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#0x81, r0l		; manual FC-50 tune
	mov.b	r0l, @bb_ram+BB_OFF_TUNE_KIND:24
	mov.w	#1500, r0
	mov.w	r0, @bb_ram+BB_OFF_TUNE_TICKS:24
	; First tick at 15 s: aborts FC-50 once, but keeps TX_FREQ while tx_rx_seq_state == 3!
	jsr	@_bb_tick:24
	mov.b	@stub_fc50_abort_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_TUNING, r0l
	bne	.Lfail:16
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#7040100, er0		; MUST NOT change VFO while sequencer active!
	bne	.Lfail:16
	; Second tick while still draining: must NOT re-call abort!
	jsr	@_bb_tick:24
	mov.b	@stub_fc50_abort_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	; Once sequencer reaches RX (0): restores RX_FREQ, returns ARMED with TUNE_BAD!
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	jsr	@_bb_tick:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	cmp.b	#WSPR_ST_ARMED, r0l
	bne	.Lfail:16
	mov.l	@vfo_a_record+74:24, er0
	cmp.l	#7038600, er0
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_NOTICE_CODE:24, r0l
	cmp.b	#WSPR_N_TUNE_BAD, r0l
	bne	.Lfail:16

	; --- Test 80: Saving edited grid when armed from CW CH5 preserves resolved callsign ---
	mov.b	#80, r6l
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_LEN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	mov.b	#5, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CLEN:24
	mov.b	#'W', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+0:24
	mov.b	#'1', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+1:24
	mov.b	#'A', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+2:24
	mov.b	#'W', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+3:24
	mov.b	#' ', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+4:24
	mov.b	#' ', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+5:24
	mov.b	#'4', r0l
	mov.b	#4, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CLEN:24
	mov.b	#'F', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+6:24
	mov.b	#'N', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+7:24
	mov.b	#'3', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+8:24
	mov.b	#'1', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+9:24
	mov.b	#WSPR_ST_ARMED, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	#WSPR_UI_EDIT_GRID, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	sub.b	r0h, r0h
	mov.b	#KEY_C, r0l		; [SAV]
	jsr	@_wspr_modal_key:24
	mov.b	@wspr_ram+WSPR_OFF_CALL_VALID:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CALL_LEN:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CALL+0:24, r0l
	cmp.b	#'W', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_GRID+2:24, r0l
	cmp.b	#'3', r0l
	bne	.Lfail:16
	btst	#3, @wspr_ram+WSPR_OFF_ARM_FLAGS:24
	beq	.Lfail:16

	; --- Test 81: With FRAM ID stored AND 19-23 = CW CH5, SET -> GRID preserves CH5 callsign ---
	mov.b	#81, r6l
	mov.b	#1, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	mov.b	#5, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_LEN:24
	mov.b	#'K', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL+0:24
	mov.b	#'1', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL+1:24
	mov.b	#'O', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL+2:24
	mov.b	#'L', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL+3:24
	mov.b	#'D', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL+4:24
	mov.b	#' ', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL+5:24
	mov.b	#'E', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_GRID+0:24
	mov.b	#'M', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_GRID+1:24
	mov.b	#'1', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_GRID+2:24
	mov.b	#'0', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_GRID+3:24
	; Active resolved CH5 identity: N1CH5 / FN41 with CFG_IDSRC = 2 (CW CH5)
	mov.b	#2, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_IDSRC:24
	mov.b	#5, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CLEN:24
	mov.b	#'N', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+0:24
	mov.b	#'1', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+1:24
	mov.b	#'C', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+2:24
	mov.b	#'H', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+3:24
	mov.b	#'5', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+4:24
	mov.b	#' ', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+5:24
	mov.b	#'F', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_GRID+0:24
	mov.b	#'N', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_GRID+1:24
	mov.b	#'4', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_GRID+2:24
	mov.b	#'1', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_GRID+3:24
	; Open SET -> GRID (row 3) via modal_key -> must seed EDIT_BUF from CH5 (FN41)!
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	mov.b	#3, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SET_IDX:24
	sub.b	r0h, r0h
	mov.b	#KEY_C, r0l		; [SEL] -> UI_EDIT_GRID
	jsr	@_wspr_modal_key:24
	mov.b	@bb_ram+BB_OFF_EDIT_BUF+6:24, r0l
	cmp.b	#'F', r0l		; seeded from active CH5, NOT inactive FRAM EM10!
	bne	.Lfail:16
	mov.b	#'2', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+9:24	; edit FN41 -> FN42
	sub.b	r0h, r0h
	mov.b	#KEY_C, r0l		; [SAV]
	jsr	@_wspr_modal_key:24
	; Callsign MUST stay N1CH5 (NOT revert to K1OLD!), grid FN42, IDSRC AUTO (0)
	mov.b	@wspr_ram+WSPR_OFF_CALL+0:24, r0l
	cmp.b	#'N', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CALL+4:24, r0l
	cmp.b	#'5', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_GRID+3:24, r0l
	cmp.b	#'2', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CFG_IDSRC:24, r0l
	bne	.Lfail:16

	; --- Test 82: Under CW CH5 + CALL_VALID=0, SET -> CALL -> GRID keeps NEW callsign ---
	mov.b	#82, r6l
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_VALID:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CALL_LEN:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_EDIT_FLAGS:24
	mov.b	#2, r0l			; CFG_IDSRC = CW CH5
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_IDSRC:24
	mov.b	#5, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CLEN:24
	mov.b	#'O', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+0:24
	mov.b	#'L', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+1:24
	mov.b	#'1', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+2:24
	mov.b	#'C', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+3:24
	mov.b	#'H', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+4:24
	mov.b	#' ', r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_DISP_CALL+5:24
	; Open SET -> CALL (row 2), edit to "N1NEW ", save -> auto-advances to GRID
	mov.b	#WSPR_UI_SET_MENU, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	mov.b	#2, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_SET_IDX:24
	sub.b	r0h, r0h
	mov.b	#KEY_C, r0l		; [SEL] -> UI_EDIT_CALL
	jsr	@_wspr_modal_key:24
	mov.b	#'N', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+0:24
	mov.b	#'1', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+1:24
	mov.b	#'N', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+2:24
	mov.b	#'E', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+3:24
	mov.b	#'W', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+4:24
	mov.b	#' ', r0l
	mov.b	r0l, @bb_ram+BB_OFF_EDIT_BUF+5:24
	sub.b	r0h, r0h
	mov.b	#KEY_C, r0l		; [SAV] call -> UI_EDIT_GRID (sets EDIT_FLAGS bit 3)
	jsr	@_wspr_modal_key:24
	mov.b	@wspr_ram+WSPR_OFF_UI_MODE:24, r0l
	cmp.b	#WSPR_UI_EDIT_GRID, r0l
	bne	.Lfail:16
	sub.b	r0h, r0h
	mov.b	#KEY_C, r0l		; [SAV] grid -> MUST keep N1NEW, NOT old OL1CH!
	jsr	@_wspr_modal_key:24
	mov.b	@wspr_ram+WSPR_OFF_CALL+0:24, r0l
	cmp.b	#'N', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CALL+4:24, r0l
	cmp.b	#'W', r0l
	bne	.Lfail:16
	mov.b	@wspr_ram+WSPR_OFF_CFG_IDSRC:24, r0l
	bne	.Lfail:16

	; --- Test 83: VFO-B active suppresses & restores vfo_a_record+2 bit 7 on external cancel ---
	mov.b	#83, r6l
	sub.b	r0l, r0l
	mov.b	r0l, @wspr_ram+WSPR_OFF_STATE:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_UI_MODE:24
	mov.b	r0l, @wspr_ram+WSPR_OFF_CFG_BANDS:24	; CURRENT (1-band)
	mov.b	r0l, @tuner_select:24
	mov.b	#0x80, r0l		; select VFO-B
	mov.b	r0l, @proc_eq_and_split_flags:24
	mov.l	#14074000, er0
	mov.l	er0, @vfo_b_record+74:24
	mov.b	#0x01, r0l
	mov.b	r0l, @vfo_b_record:24
	mov.b	#0x8b, r0l		; VFO-A clarifier bit 7 ON + bit 3 FC-50 + bits 1..0
	mov.b	r0l, @vfo_a_record+2:24
	mov.b	#0x05, r0l		; VFO-B +2 untouched
	mov.b	r0l, @vfo_b_record+2:24
	mov.b	#1, r0l			; from_cat = 1
	jsr	@wspr_try_arm:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	; While armed on VFO-B: vfo_a_record+2 bit 7 cleared (0x0b), vfo_b_record+2 untouched (0x05)
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x0b, r0l
	bne	.Lfail:16
	mov.b	@vfo_b_record+2:24, r0l
	cmp.b	#0x05, r0l
	bne	.Lfail:16
	; Simulate external CAT FB retune away -> triggers .Larm_cancel_ext -> .Larm_ext_disarm!
	mov.l	#7074000, er0
	mov.l	er0, @vfo_b_record+74:24
	jsr	@_bb_tick:24
	mov.b	@wspr_ram+WSPR_OFF_STATE:24, r0l
	bne	.Lfail:16
	mov.b	@vfo_a_record+2:24, r0l
	cmp.b	#0x8b, r0l		; bit 7 restored!
	bne	.Lfail:16
	mov.b	@vfo_b_record+2:24, r0l
	cmp.b	#0x05, r0l		; VFO-B +2 untouched!
	bne	.Lfail:16

	sub.l	er0, er0
	rts

.Lfail:
	mov.b	r6l, r0l
	rts

; Compare 41 bytes at @er0 against bb_ram+BB_OFF_TONES -> Z set if equal.
.Lcmp41:
	mov.l	#bb_ram+BB_OFF_TONES, er1
	mov.b	#41, r2l
.Lc41_loop:
	mov.b	@er0+, r3l
	mov.b	@er1+, r3h
	cmp.b	r3h, r3l
	bne	.Lc41_ret:8
	dec.b	r2l
	bne	.Lc41_loop:8
	sub.b	r0l, r0l
	rts
.Lc41_ret:
	mov.b	#1, r0l
	rts

; --- Minimal stock/bus stubs ---
tx_call:
	cmp.w	#TXB_WSPR_PROBE, r0
	bne	.Ltc_st:8
	mov.w	#TXB_WSPR_PROBE_OK, r0
	rts
.Ltc_st:
	cmp.w	#TXB_WSPR_STATUS, r0
	bne	.Ltc_go:8
	mov.b	@stub_txb_state:24, r0l
	rts
.Ltc_go:
	cmp.w	#TXB_WSPR_START, r0
	beq	.Ltc_start:8
	cmp.w	#TXB_WSPR_TUNE_START, r0
	bne	.Ltc_can:8
.Ltc_start:
	mov.b	#3, r0l
	mov.b	r0l, @stub_txb_state:24
	mov.b	#1, r0l
	rts
.Ltc_can:
	cmp.w	#TXB_WSPR_CANCEL, r0
	bne	.Ltc_zero:8
	mov.b	#2, r0l
	mov.b	r0l, @stub_txb_state:24
	rts
.Ltc_zero:
	sub.w	r0, r0
	rts

pll_lock_debounce_task:
vfo_load_rx:
vfo_load_a:
vfo_load_b:
vfo_flush_to_fram:
vfo_save_to_fram:
vfo_mark_dirty:
	rts

ext_tuner_start_tune:
	mov.b	#1, r0l
	mov.b	r0l, @stub_fc50_state:24
	bset	#7, @wait_tuner_flags:24
	rts

ext_tuner_handle_abort_request:
	mov.b	@stub_fc50_abort_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_fc50_abort_cnt:24
	sub.b	r0l, r0l
	mov.b	r0l, @stub_fc50_state:24
	bclr	#7, @wait_tuner_flags:24
	rts

beep_key_click:
beep_error_tone:
	rts

ext_tuner_get_state:
	mov.b	@stub_fc50_state:24, r0l
	rts

swr_sample:
	mov.w	#0x0d0d, r0		; 1.3:1
	rts

tx_band_check_update:
	mov.b	@stub_band_ok:24, r0l
	beq	.Ltbc_no:8
	orc	#0x01, ccr
	rts
.Ltbc_no:
	andc	#0xfe, ccr
	rts

port_a_select_dds_bus:
	mov.b	#1, r0l
	mov.b	r0l, @stub_dds_bus_sel:24
	rts

dds_program_2nd_3rd_lo:
	; Enforce that port_a_select_dds_bus was called before programming DDS2, AND
	; that the currently active register (PH3 ? FREQ0 : FREQ1) was NOT mutated!
	mov.b	@stub_dds_bus_sel:24, r0l
	beq	.Lfail:16
	sub.b	r0l, r0l
	mov.b	r0l, @stub_dds_bus_sel:24
	btst	#3, @io_phdr:24
	beq	.Ldp_chk_f1:8
	mov.l	@dds_2nd_lo_word:24, er0
	mov.l	@stub_last_freq0:24, er1
	cmp.l	er1, er0
	beq	.Ldp_ok:8
	bra	.Ldp_glitch:8
.Ldp_chk_f1:
	mov.l	@dds_3rd_lo_word:24, er0
	mov.l	@stub_last_freq1:24, er1
	cmp.l	er1, er0
	beq	.Ldp_ok:8
.Ldp_glitch:
	mov.b	@stub_active_glitch:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_active_glitch:24
.Ldp_ok:
	mov.l	@dds_2nd_lo_word:24, er0
	mov.l	er0, @stub_last_freq0:24
	mov.l	@dds_3rd_lo_word:24, er0
	mov.l	er0, @stub_last_freq1:24
	mov.w	@stub_dds_prog_cnt:24, r0
	inc.w	#1, r0
	mov.w	r0, @stub_dds_prog_cnt:24
	rts

fram_read_block:
	; r1 = addr (WSPR_FRAM_ADDR), r2 = len, er3 = dst
	mov.l	#stub_fram, er0
	bra	.Lfr_cp:8
fram_write_block:
	mov.l	#stub_fram, er0
.Lfw_cp:
	mov.b	@er3+, r1l
	mov.b	r1l, @er0+
	dec.w	#1, r2
	bne	.Lfw_cp:8
	rts
.Lfr_cp:
	mov.b	@er0+, r1l
	mov.b	r1l, @er3+
	dec.w	#1, r2
	bne	.Lfr_cp:8
	rts

cat_send_error:
	mov.b	@stub_cat_err_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_cat_err_cnt:24
	rts

cat_send_reply:
	mov.b	r0l, @stub_cat_reply_len:24
	rts

	.section .rodata
	.align 2
str_n1rwj:    .ascii "N1RWJ"
str_fn41:     .ascii "FN41"
str_k1jt:     .ascii "K1JT"
str_fn20:     .ascii "FN20"
str_kd2abc:   .ascii "KD2ABC"
str_em73:     .ascii "EM73"
str_2e0abc:   .ascii "2E0ABC"
str_io91:     .ascii "IO91"
str_bad_call: .ascii "ABCDE"
str_ch5_ok:   .ascii "n1rwj fn41     }"
str_ch5_6g:   .ascii "n1rwj fn41ab   }"
cmd_bmc_set:  .ascii "BMC N1RWJ FN41;"
cmd_dt_set:   .ascii "DT1235959;"

ref_n1rwj:
	.byte 0x2f, 0x88, 0x89, 0x9d, 0x3a, 0x4c, 0x9f, 0x20, 0xb8, 0xee
	.byte 0x82, 0xb8, 0xad, 0x6f, 0x62, 0x91, 0x6a, 0x19, 0x9b, 0x69
	.byte 0x1a, 0x2d, 0x94, 0x91, 0x32, 0x80, 0xe9, 0x72, 0x79, 0x58
	.byte 0x26, 0xfc, 0x2a, 0x66, 0x5a, 0xa8, 0x4a, 0xb9, 0x85, 0xb4, 0x02

ref_k1jt:
	.byte 0x2f, 0xa2, 0xa9, 0x1f, 0xba, 0x4c, 0x9d, 0x28, 0x98, 0xe4
	.byte 0x2a, 0xb0, 0x2d, 0xcf, 0x40, 0x31, 0xc2, 0xb3, 0x13, 0xc1
	.byte 0x1a, 0x85, 0x94, 0xb3, 0xba, 0xaa, 0x41, 0x72, 0xd9, 0x52
	.byte 0x26, 0x56, 0xa2, 0xec, 0x72, 0xa0, 0xca, 0x9b, 0x87, 0xb6, 0x0a

ref_kd2abc:
	.byte 0x07, 0x20, 0x8b, 0x9d, 0x10, 0xcc, 0x9f, 0x00, 0xb2, 0x6e
	.byte 0xa2, 0x98, 0x0f, 0x4d, 0xe0, 0x11, 0xc8, 0x39, 0x19, 0xc9
	.byte 0xb0, 0x2f, 0x1e, 0x11, 0x32, 0x88, 0xeb, 0x70, 0xf1, 0x50
	.byte 0x8c, 0x7e, 0x2a, 0x46, 0x7a, 0x80, 0x68, 0xb1, 0x25, 0x36, 0x08

ref_2e0abc:
	.byte 0x25, 0x02, 0xa3, 0xb5, 0x9a, 0x4e, 0x9d, 0x20, 0x38, 0x4e
	.byte 0x0a, 0x90, 0x2f, 0x45, 0xe2, 0x9b, 0x48, 0x93, 0x99, 0x6b
	.byte 0x10, 0x2f, 0x36, 0xb9, 0x18, 0x82, 0xc1, 0x7a, 0x79, 0x7a
	.byte 0xae, 0xd4, 0x28, 0xe6, 0x58, 0xa8, 0x42, 0x99, 0x85, 0x94, 0x00

	.include "patches/beacon-bus/bb_sim_bridge.inc"
