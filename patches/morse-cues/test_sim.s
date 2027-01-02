; H8SX CPU sim unit test for patches/morse-cues (entry.s).
	.h8300sx
	.data
	.global wait_display_flags, swr_display_flags, mox_flags, cw_spot_flags
	.global cw_keyer_ctrl_flags, radio_mode_flags, cw_edit_and_list_flags
	.global scan_flags, wait_tuner_flags, tuner_active_flags
	.global panel_popup_screen_flags, panel_list_screen_flags, cat_control_flags
	.global sidetone_active_flags, beep_playback_flags, sidetone_1750_flags
	.global panel_special_mode_flags, atas_active_and_tx_flags
	.global operating_mode, splash_timer, tx_rx_seq_state
	.global active_cw_pitch_code, sidetone_phase_accum, sidetone_phase_step
	.global sidetone_env_state, sidetone_env_step, sidetone_pwm_sample
	.global cw_keyer_state, vfo_mem_flags, vfo_band_indices, qmb_flags
	.global mode_select_cursor, menu_ssb_bfo, menu_beep_level
	.global mc_ram, io_phdr, io_port2, io_tier_3, io_tgrb_3
	.global cw_sidetone_pitch_index_table, sidetone_phase_step_table

wait_display_flags:		.byte 0
swr_display_flags:		.byte 0
mox_flags:			.byte 0
cw_spot_flags:			.byte 0
cw_keyer_ctrl_flags:		.byte 0
radio_mode_flags:		.byte 0
cw_edit_and_list_flags:		.byte 0
scan_flags:			.byte 0
wait_tuner_flags:		.byte 0
tuner_active_flags:		.byte 0
panel_popup_screen_flags:	.byte 0
panel_list_screen_flags:	.byte 0
cat_control_flags:		.byte 0
sidetone_active_flags:		.byte 0
beep_playback_flags:		.byte 0
sidetone_1750_flags:		.byte 0
panel_special_mode_flags:	.byte 0
atas_active_and_tx_flags:	.byte 0
operating_mode:			.byte 0
	.align 2
splash_timer:			.word 0
tx_rx_seq_state:		.byte 0
active_cw_pitch_code:		.byte 40
	.align 2
sidetone_phase_accum:		.word 0
sidetone_phase_step:		.word 0
sidetone_env_state:		.byte 0
sidetone_env_step:		.byte 0
sidetone_pwm_sample:		.byte 0
cw_keyer_state:			.byte 0
vfo_mem_flags:			.byte 0
vfo_band_indices:		.byte 3		; 40m
qmb_flags:			.byte 0
mode_select_cursor:		.byte 0
menu_ssb_bfo:			.byte 2		; AUTO
menu_beep_level:		.byte 10
io_phdr:			.byte 0x00	; TX carrier gate low (RX)
io_port2:			.byte 0x90	; MIC/DATA PTT released (bits 4,7 high)
io_tier_3:			.byte 0
	.align 2
io_tgrb_3:			.word 0x001f
	.align 2
mc_ram:				.space 24

fram_store:			.byte 0xff, 0xff, 0xff, 0xff
enable_cnt:			.byte 0
stop_cnt:			.byte 0
dac_cnt:			.byte 0
std_usb_flag:			.byte 1

	.align 2
cw_sidetone_pitch_index_table:
	.space 40, 1
	.byte 2
	.space 35, 1
	.align 2
sidetone_phase_step_table:
	.word 0x0800, 0x0a00, 0x1099

	.text
	.align 2
	.global fram_read_block, fram_write_block, sidetone_pwm_enable
	.global sidetone_stop, audio_dac_ch8_beep_moni_vol
	.global get_effective_rx_mode_id, standard_usb, _main

fram_read_block:
	mov.l	#fram_store, er0
	mov.l	@er0, er1
	mov.l	er1, @er3
	rts

fram_write_block:
	mov.l	#fram_store, er0
	mov.l	@er3, er1
	mov.l	er1, @er0
	rts

sidetone_pwm_enable:
	bset	#5, @sidetone_active_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @sidetone_env_state:24
	mov.b	r0l, @sidetone_env_step:24
	mov.b	@enable_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @enable_cnt:24
	rts

sidetone_stop:
	mov.b	#2, r0l
	mov.b	r0l, @sidetone_env_state:24
	mov.b	#45, r0l
	mov.b	r0l, @sidetone_env_step:24
	mov.b	@stop_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stop_cnt:24
	rts

audio_dac_ch8_beep_moni_vol:
	mov.b	@dac_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @dac_cnt:24
	rts

get_effective_rx_mode_id:
	rts

standard_usb:
	mov.b	@std_usb_flag:24, r0l
	beq	.Lsu_clr:8
	orc	#1, ccr
	rts
.Lsu_clr:
	andc	#0xfe, ccr
	rts

	.macro tick_n count
	mov.w	#\count, r6
1:
	mov.w	#0x0001, r0
	jsr	@_mc_lifecycle
	dec.w	#1, r6
	bne	1b
	.endm

_main:
	; Verify callee-saved preservation across INIT.
	mov.l	#0x11223344, er4
	mov.l	#0x55667788, er5
	sub.w	r0, r0
	jsr	@_mc_lifecycle
	cmp.l	#0x11223344, er4
	bne	.Lfail:16
	cmp.l	#0x55667788, er5
	bne	.Lfail:16

	; Default OFF on erased FRAM: Menu GET returns 0.
	mov.w	#0x0000, r0		; GET
	jsr	@_mc_menu_ops
	cmp.b	#0, r0l
	bne	.Lfail:16

	; Set Menu 19-40 = 3 (MODE+BAND) and COMMIT -> FRAM ['M', 1, 3, 0].
	mov.w	#0x0301, r0		; SET 3
	jsr	@_mc_menu_ops
	mov.w	#0x0002, r0		; COMMIT
	jsr	@_mc_menu_ops
	mov.l	@fram_store:24, er0
	cmp.l	#0x4d010300, er0
	bne	.Lfail:16

	; Change mode 0 (LSB) -> 1 (USB -> 'U' = ..- = 3 marks).
	mov.b	#1, r0l
	mov.b	r0l, @operating_mode:24
	tick_n	120
	mov.b	@enable_cnt:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16
	mov.b	@stop_cnt:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16
	mov.w	@sidetone_phase_step:24, r0
	cmp.w	#0x1099, r0
	bne	.Lfail:16
	; After failsafe, TPU3 bit 5 is cleanly cleared.
	btst	#5, @sidetone_active_flags:24
	bne	.Lfail:16

	; Band change 40m (3) -> 6m (10 -> '6' = -.... = 5 marks).
	sub.b	r0l, r0l
	mov.b	r0l, @enable_cnt:24
	mov.b	r0l, @stop_cnt:24
	mov.b	#10, r0l
	mov.b	r0l, @vfo_band_indices:24
	tick_n	150
	mov.b	@enable_cnt:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail:16
	mov.b	@stop_cnt:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail:16

	; Mode Select mid-announcement commit suppression:
	; Open Mode Select (bit 5), scroll cursor 0 -> 2 ('R' = .-. = 3 marks),
	; commit RTTY-L (mode 6) mid-mark -> must NOT clobber r2h or truncate 'R'!
	sub.b	r0l, r0l
	mov.b	r0l, @enable_cnt:24
	mov.b	r0l, @stop_cnt:24
	mov.b	r0l, @mode_select_cursor:24
	mov.b	#0x20, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	tick_n	2			; enter Mode Select at cursor 0
	mov.b	#2, r0l
	mov.b	r0l, @mode_select_cursor:24
	tick_n	2			; starts mark 1 of 'R'
	mov.b	@enable_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16
	; Commit RTTY-L (mode 6 -> 'R') mid-mark without stopping or restarting!
	sub.b	r0l, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#6, r0l
	mov.b	r0l, @operating_mode:24
	tick_n	120
	mov.b	@enable_cnt:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16
	mov.b	@stop_cnt:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail:16
	mov.b	@mc_ram+14:24, r0l
	cmp.b	#'R', r0l
	bne	.Lfail:16

	; Lockout test: change mode while TX active -> zero marks!
	sub.b	r0l, r0l
	mov.b	r0l, @enable_cnt:24
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.b	#2, r0l
	mov.b	r0l, @operating_mode:24
	tick_n	40
	mov.b	@enable_cnt:24, r0l
	bne	.Lfail:16
	; Return to RX: baseline was synced silently -> still 0 marks!
	sub.b	r0l, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	tick_n	40
	mov.b	@enable_cnt:24, r0l
	bne	.Lfail:16

	; Menu 05-04 = 0 mutes cues cleanly.
	sub.b	r0l, r0l
	mov.b	r0l, @menu_beep_level:24
	mov.b	#5, r0l
	mov.b	r0l, @operating_mode:24
	tick_n	40
	mov.b	@enable_cnt:24, r0l
	bne	.Lfail:16

	sub.l	er0, er0
	rts
.Lfail:
	mov.l	#1, er0
	rts
