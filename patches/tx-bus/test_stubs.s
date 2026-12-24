; Common host-independent stubs for the TX Bus and Quick Tune CPU tests.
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
	.global tx_carrier_blank_timer
tx_carrier_blank_timer:		.space 1
	.global panel_link, panel_test_mode_flags, panel_tx_trigger_flags
panel_link:			.space 1
panel_test_mode_flags:		.space 1
panel_tx_trigger_flags:		.space 1
	.align 2
	.global held_keys, debounced_key_matrix_1
held_keys:			.space 1
debounced_key_matrix_1:		.space 3
	.global panel_enc1_raw
panel_enc1_raw:			.space 1
	.global tx_meter_swr_bar
tx_meter_swr_bar:		.space 1
	.global panel_meter_mode_byte
panel_meter_mode_byte:		.space 1
	.global tx_meter_swr
tx_meter_swr:			.space 1
	.align 2
	.global txb_ram_magic
txb_ram_magic:			.space 2
	.global txb_ticks
txb_ticks:			.space 2
	.global txb_active
txb_active:			.space 1
	.global txb_enc1_snap
txb_enc1_snap:			.space 1

	.global txb_cap
txb_cap: .space 1
	.global txb_stable
txb_stable: .space 1
	.global txb_scan_flags
txb_scan_flags: .space 1
	.global txb_burst_ticks
txb_burst_ticks: .space 1
	.global io_porti
io_porti:			.space 1
	.global io_phdr
io_phdr:			.space 1
rx_restores:			.space 1
stub_band_ok:			.space 1
stub_ext_ptt:			.space 1
stub_err_beeps:			.space 1
stub_stock_meter_calls:		.space 1
	.align 2
fake_payload:			.space 182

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
	; Mirror stock tx_band_check_update clobbering callee-saved registers.
	mov.l	#0xdead0004, er4
	mov.l	#0xdead0005, er5
	mov.l	#0xdead0006, er6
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
