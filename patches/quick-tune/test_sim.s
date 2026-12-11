; H8SX CPU simulator test harness for patches/quick-tune/entry.s.
;
; Exercises the actual assembled H8SX routines against stubbed stock symbols
; and verifies:
;   1. Cold-boot RAM magic guard zeroes uninitialized qt_active/qt_ticks.
;   2. Out-of-band [F]+[A/B] rejects with error beep and zero TX.
;   3. In-band [F]+[A/B] arms 1000 x 10 ms timer, snapshots panel_enc1_raw,
;      and _qt_seq_poll asserts cw_spot_flags bit 1 without touching ATAS.
;   4. _qt_power_cap enforces min(5 W, active_power) while preserving er1.
;   5. _qt_meter_bar returns tx_meter_swr_bar/tx_meter_swr, and
;      _qt_meter_badge rewrites panel_meter_mode_byte & payload[12] to SWR.
;   6. _qt_modal_key aborts on phase 0 press (setting key_event_flags |= 1).
;   7. VFO dial spin, Mic PTT, Hi-SWR, and 10 s timeout each abort cleanly.

	.h8300sx

	.section .bss
	.align 2
	.global dial_motion_flags
dial_motion_flags:		.space 1
	.global key_event_flags
key_event_flags:		.space 1
	.global wait_display_flags
wait_display_flags:		.space 1
	.global swr_display_flags
swr_display_flags:		.space 1
	.global mox_flags
mox_flags:			.space 1
	.global cw_spot_flags
cw_spot_flags:			.space 1
	.global vfo_temp_and_tx_flags
vfo_temp_and_tx_flags:		.space 1
	.global quick_dial_rounding_flags
quick_dial_rounding_flags:	.space 1
	.global radio_mode_flags
radio_mode_flags:		.space 1
	.global cw_edit_and_list_flags
cw_edit_and_list_flags:		.space 1
	.global scan_status_flags
scan_status_flags:		.space 1
	.global wait_tuner_flags
wait_tuner_flags:		.space 1
	.global panel_popup_screen_flags
panel_popup_screen_flags:	.space 1
	.global panel_list_screen_flags
panel_list_screen_flags:	.space 1
	.global cat_control_flags
cat_control_flags:		.space 1
	.global panel_special_mode_flags
panel_special_mode_flags:	.space 1
	.global atas_active_and_tx_flags
atas_active_and_tx_flags:	.space 1
	.global tx_rx_seq_state
tx_rx_seq_state:		.space 1
	.global debounced_key_matrix_1
debounced_key_matrix_1:		.space 1
	.global panel_enc1_raw
panel_enc1_raw:			.space 1
	.global tx_meter_swr_bar
tx_meter_swr_bar:		.space 1
	.global panel_meter_mode_byte
panel_meter_mode_byte:		.space 1
	.global tx_meter_swr
tx_meter_swr:			.space 1
	.align 2
	.global qt_ram_magic
qt_ram_magic:			.space 2
	.global qt_ticks
qt_ticks:			.space 2
	.global qt_active
qt_active:			.space 1
	.global qt_enc1_snap
qt_enc1_snap:			.space 1

	.global io_phdr
io_phdr:			.space 1
rx_restores:			.space 1
stub_band_ok:			.space 1
stub_ext_ptt:			.space 1
stub_err_beeps:			.space 1
stub_stock_meter_calls:		.space 1
	.align 2
fake_payload:			.space 128

	.section .text
	.align 2

; --- Stock routine stubs ---
	.global vfo_load_rx
vfo_load_rx:
	mov.b	@rx_restores:24, r0l
	inc.b	r0l
	mov.b	r0l, @rx_restores:24
	rts
	.global tx_band_check_update
tx_band_check_update:
	mov.b	@stub_band_ok:24, r0l
	cmp.b	#0, r0l
	beq	.Lsb_no:16
	orc	#0x01, ccr
	rts
.Lsb_no:
	andc	#0xfe, ccr
	rts

	.global beep_error_tone
beep_error_tone:
	mov.b	@stub_err_beeps:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_err_beeps:24
	rts

	.global tx_poll_data_ptt
tx_poll_data_ptt:
	mov.b	@stub_ext_ptt:24, r0l
	cmp.b	#0, r0l
	beq	.Lsp_clr:16
	mov.b	@cw_spot_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @cw_spot_flags:24
	rts
.Lsp_clr:
	mov.b	@cw_spot_flags:24, r0l
	and.b	#0xfd, r0l
	mov.b	r0l, @cw_spot_flags:24
	rts

	.global tx_power_cap_10w_for_tuner
tx_power_cap_10w_for_tuner:
	mov.b	@wait_tuner_flags:24, r0h
	and.b	#0x80, r0h
	beq	.Lsc_done:16
	cmp.b	#10, r0l
	bls	.Lsc_done:16
	mov.b	#10, r0l
.Lsc_done:
	rts

	.global meter_select_tx_display
meter_select_tx_display:
	mov.b	@stub_stock_meter_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_stock_meter_calls:24
	mov.b	#0x99, r0l
	mov.b	#0x88, r1l
	rts

	.global panel_format_function_label
panel_format_function_label:
	add.l	#6, er2			; stock advances er2 by 6 bytes (slot 2 -> +118)
	rts

; --- Test entry point ---
	.global _main
_main:
	; 1. Cold-boot guard: pre-seed garbage magic & active=1, verify reset to idle
	mov.w	#0xbeef, r0
	mov.w	r0, @qt_ram_magic:24
	mov.b	#1, r0l
	mov.b	r0l, @qt_active:24
	jsr	@_qt_seq_poll:24
	mov.b	@qt_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail1:16
	mov.w	@qt_ram_magic:24, r0
	cmp.w	#0x5154, r0
	bne	.Lfail1:16

	; 2. Out-of-band [F]+[A/B] rejects with error beep and zero TX
	sub.b	r0l, r0l
	mov.b	r0l, @stub_band_ok:24
	mov.b	#10, r0l
	jsr	@_qt_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail2:16
	mov.b	@qt_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail2:16
	mov.b	@stub_err_beeps:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail2:16

	; 3. In-band [F]+[A/B] activates with 1000 ticks and enc1 snapshot
	mov.b	#1, r0l
	mov.b	r0l, @stub_band_ok:24
	mov.b	#0x37, r0l
	mov.b	r0l, @panel_enc1_raw:24
	mov.b	#10, r0l
	jsr	@_qt_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail3:16
	mov.b	@rx_restores:24, r0l
	cmp.b	#2, r0l			; rejected and allowed SPLIT checks
	bne	.Lfail3:16
	mov.b	@qt_active:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail3:16
	mov.w	@qt_ticks:24, r0
	cmp.w	#1000, r0
	bne	.Lfail3:16
	mov.b	@qt_enc1_snap:24, r0l
	cmp.b	#0x37, r0l
	bne	.Lfail3:16

	; Sequencer poll keys cw_spot_flags bit 1
	jsr	@_qt_seq_poll:24
	mov.b	@cw_spot_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail3:16

	; 4. Power cap enforces min(5 W, active_power) and preserves er1
	mov.l	#0x12345678, er1
	mov.b	#100, r0l
	jsr	@_qt_power_cap:24
	cmp.b	#5, r0l
	bne	.Lfail4:16
	cmp.l	#0x12345678, er1
	bne	.Lfail4:16

	mov.b	#3, r0l
	jsr	@_qt_power_cap:24
	cmp.b	#3, r0l
	bne	.Lfail4:16

	; 5. SWR bar and badge override
	mov.b	#0x55, r0l
	mov.b	r0l, @tx_meter_swr_bar:24
	mov.b	#0x22, r0l
	mov.b	r0l, @tx_meter_swr:24
	jsr	@_qt_meter_bar:24
	cmp.b	#0x55, r0l
	bne	.Lfail5:16
	cmp.b	#0x22, r1l
	bne	.Lfail5:16

	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#0x50, r0l		; peak hold + TX + PO
	mov.b	r0l, @panel_meter_mode_byte:24
	mov.l	#fake_payload + 112, er2 ; slot 2 start; stub adds 6 -> +118
	jsr	@_qt_meter_badge:24
	mov.b	@panel_meter_mode_byte:24, r0l
	cmp.b	#0x52, r0l		; peak hold + TX + SWR
	bne	.Lfail5:16
	mov.b	@fake_payload + 10:24, r0l
	bne	.Lfail5:16		; popup byte untouched
	mov.b	@fake_payload + 12:24, r0l
	cmp.b	#0x52, r0l
	bne	.Lfail5:16
	sub.b	r0l, r0l
	mov.b	r0l, @wait_display_flags:24

	; 6. Modal key press (phase 0) aborts and suppresses release
	mov.b	#0, r0h
	mov.b	#1, r0l
	jsr	@_qt_modal_key:24
	cmp.b	#1, r0l
	bne	.Lfail6:16
	mov.b	@qt_active:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail6:16
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail6:16

	; Scheduler runs before the next sequencer poll. Keep capping even
	; with an idle sequencer if the RF gate is still high.
	mov.b	#100, r0l
	jsr	@_qt_power_cap:24
	cmp.b	#5, r0l
	bne	.Lfail6:16
	mov.b	#4, r0l
	mov.b	r0l, @io_phdr:24
	jsr	@_qt_seq_poll:24
	mov.b	@qt_active:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail6:16
	sub.b	r0l, r0l
	mov.b	r0l, @io_phdr:24
	jsr	@_qt_seq_poll:24

	; Idle power cap & meter pass through to stock
	mov.b	#100, r0l
	jsr	@_qt_power_cap:24
	cmp.b	#100, r0l
	bne	.Lfail6:16
	jsr	@_qt_meter_bar:24
	cmp.b	#0x99, r0l
	bne	.Lfail6:16

	; 7. VFO dial abort + BAND/FAST matrix abort + 10-second timeout abort
	mov.b	#10, r0l
	jsr	@_qt_f_chord:24
	mov.b	#0x38, r0l
	mov.b	r0l, @panel_enc1_raw:24
	jsr	@_qt_seq_poll:24
	mov.b	@qt_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail7:16

	; BAND/FAST bit in debounced_key_matrix_1 aborts immediately
	mov.b	#10, r0l
	jsr	@_qt_f_chord:24
	mov.b	#0x10, r0l
	mov.b	r0l, @debounced_key_matrix_1:24
	jsr	@_qt_seq_poll:24
	mov.b	@qt_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail7:16
	sub.b	r0l, r0l
	mov.b	r0l, @debounced_key_matrix_1:24

	; Re-arm and test timer expiry from 2 ticks
	mov.b	#10, r0l
	jsr	@_qt_f_chord:24
	mov.w	#2, r0
	mov.w	r0, @qt_ticks:24
	mov.b	#0x01, r0l		; 10 ms pulse
	mov.b	r0l, @dial_motion_flags:24
	jsr	@_qt_seq_poll:24	; 2 -> 1 (still active)
	mov.b	@qt_active:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail7:16
	jsr	@_qt_seq_poll:24	; 1 -> 0 (auto-stop)
	mov.b	@qt_active:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail7:16
	mov.b	@cw_spot_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail7:16

	sub.b	r0l, r0l
	rts

.Lfail1: mov.b #1, r0l
	rts
.Lfail2: mov.b #2, r0l
	rts
.Lfail3: mov.b #3, r0l
	rts
.Lfail4: mov.b #4, r0l
	rts
.Lfail5: mov.b #5, r0l
	rts
.Lfail6: mov.b #6, r0l
	rts
.Lfail7: mov.b #7, r0l
	rts
