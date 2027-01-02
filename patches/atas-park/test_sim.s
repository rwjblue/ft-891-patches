; H8SX CPU sim unit test for patches/atas-park (entry.s).
	.h8300sx
	.data
	.global wait_display_flags, swr_display_flags, mox_flags, cw_spot_flags
	.global cw_keyer_ctrl_flags, radio_mode_flags, cw_edit_and_list_flags
	.global wait_tuner_flags, tuner_active_flags, panel_list_screen_flags
	.global cat_control_flags, panel_special_mode_flags
	.global atas_active_and_tx_flags, atas_manual_ctrl_flags
	.global tx_rx_seq_state, debounced_key_matrix, cw_keyer_state, atas_seq_state
	.global atas_target_freq_hz, atas_persisted_flags, ap_ram
	.global io_phdr, io_port2, io_porta

wait_display_flags:		.byte 0
swr_display_flags:		.byte 0
mox_flags:			.byte 0
cw_spot_flags:			.byte 0
cw_keyer_ctrl_flags:		.byte 0
radio_mode_flags:		.byte 0
cw_edit_and_list_flags:		.byte 0
wait_tuner_flags:		.byte 0
tuner_active_flags:		.byte 0
panel_list_screen_flags:	.byte 0
cat_control_flags:		.byte 0
panel_special_mode_flags:	.byte 0
atas_active_and_tx_flags:	.byte 0
atas_manual_ctrl_flags:		.byte 0
tx_rx_seq_state:		.byte 0
	.align 2
debounced_key_matrix:		.long 0
cw_keyer_state:			.byte 0
atas_seq_state:			.byte 0
	.align 2
atas_target_freq_hz:		.long 0
atas_persisted_flags:		.byte 0x40
io_phdr:			.byte 0x00
io_port2:			.byte 0x90
io_porta:			.byte 0x00
	.align 2
ap_ram:				.space 8

is_atas_flag:			.byte 1
motor_dac:			.byte 0
save_17c_cnt:			.byte 0
save_freq_cnt:			.byte 0
complete_beep_cnt:		.byte 0
err_beep_cnt:			.byte 0
	.align 2
saved_freq_hz:			.long 0
label_buf:			.space 8
op_frame:			.space 184

	.text
	.align 2
	.global fram_save_setting_17c, atas_get_tuner_select
	.global atas_motor_start, atas_motor_stop_voltage, atas_motor_stop
	.global atas_save_tuned_freq, beep_key_click, beep_error_tone
	.global beep_atas_complete_tone, _main

atas_get_tuner_select:
	mov.b	@is_atas_flag:24, r0l
	cmp.b	#1, r0l			; Z set iff ATAS
	rts

fram_save_setting_17c:
	mov.b	@save_17c_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @save_17c_cnt:24
	rts

atas_motor_start:
	bset	#0, @atas_active_and_tx_flags:24
	mov.b	@atas_persisted_flags:24, r0l
	bpl	.Lms_up:8
	mov.b	#0x51, r0l
	bra	.Lms_wr:8
.Lms_up:
	mov.b	#0xff, r0l
.Lms_wr:
	mov.b	r0l, @motor_dac:24
	rts

atas_motor_stop_voltage:
	bset	#0, @atas_active_and_tx_flags:24
	mov.b	#0x60, r0l
	mov.b	r0l, @motor_dac:24
	rts

atas_motor_stop:
	bclr	#0, @atas_active_and_tx_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @motor_dac:24
	rts

atas_save_tuned_freq:
	mov.l	@atas_target_freq_hz:24, er0
	mov.l	er0, @saved_freq_hz:24
	mov.b	@save_freq_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @save_freq_cnt:24
	rts

beep_key_click:
	rts

beep_error_tone:
	mov.b	@err_beep_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @err_beep_cnt:24
	rts

beep_atas_complete_tone:
	mov.b	@complete_beep_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @complete_beep_cnt:24
	rts

_main:
	; 1. Lifecycle INIT + callee-saved check.
	mov.l	#0x12345678, er4
	mov.l	#0x9abcdef0, er5
	sub.w	r0, r0
	jsr	@_ap_lifecycle
	cmp.l	#0x12345678, er4
	bne	.Lfail:16
	cmp.l	#0x9abcdef0, er5
	bne	.Lfail:16

	; 2. MODS DRAW writes [4, 'P','A','R','K',' '] and SELECT returns 0x5258 ('RX').
	sub.w	r0, r0
	mov.l	#label_buf, er1
	jsr	@_ap_tool
	mov.l	@label_buf:24, er0
	cmp.l	#0x04504152, er0	; 4,'P','A','R'
	bne	.Lfail:16
	mov.w	#0x0001, r0
	jsr	@_ap_tool
	cmp.w	#0x5258, r0
	bne	.Lfail:16

	; 3. Non-ATAS refuses without starting motor.
	sub.b	r0l, r0l
	mov.b	r0l, @is_atas_flag:24
	mov.w	#0x0007, r0		; RUN_RX
	jsr	@_ap_tool
	mov.b	@motor_dac:24, r0l
	bne	.Lfail:16
	mov.b	@err_beep_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 4. Full RF-free park: ATAS enabled -> RUN_RX starts DOWN (0x51), busy bit 5, TX bit 4 == 0!
	mov.b	#1, r0l
	mov.b	r0l, @is_atas_flag:24
	mov.w	#0x0007, r0
	jsr	@_ap_tool
	mov.b	@motor_dac:24, r0l
	cmp.b	#0x51, r0l
	bne	.Lfail:16
	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0x31, r0l
	cmp.b	#0x21, r0l		; busy + motor, ZERO TX bit 4!
	bne	.Lfail:16

	; Verify Display Bus renders "PARK  60s ".
	mov.l	#op_frame, er1
	jsr	@_ap_draw
	mov.l	@op_frame+153:24, er0
	cmp.l	#0x5041524b, er0	; "PARK"
	bne	.Lfail:16

	; Fast-forward timer to 2 ticks remaining and step to completion.
	mov.w	#2, r0
	mov.w	r0, @ap_ram+2:24
	mov.w	#0x0001, r0
	jsr	@_ap_lifecycle		; 2 -> 1
	mov.w	#0x0001, r0
	jsr	@_ap_lifecycle		; 1 -> 0 -> BRAKING (0x60)
	mov.b	@motor_dac:24, r0l
	cmp.b	#0x60, r0l
	bne	.Lfail:16
	; Step 10 ticks (100 ms brake).
	mov.w	#10, r6
.Lbrk_loop:
	mov.w	#0x0001, r0
	jsr	@_ap_lifecycle
	dec.w	#1, r6
	bne	.Lbrk_loop:8
	; Motor OFF (0x00), busy cleared, 60 MHz saved, bit 6=1 bit 7=0!
	mov.b	@motor_dac:24, r0l
	bne	.Lfail:16
	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0x31, r0l
	bne	.Lfail:16
	mov.l	@saved_freq_hz:24, er0
	cmp.l	#0x03938700, er0	; 60,000,000 Hz
	bne	.Lfail:16
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0xc0, r0l
	cmp.b	#0x40, r0l		; bit 6=1 (known), bit 7=0 (UP)
	bne	.Lfail:16
	mov.b	@complete_beep_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail:16

	; 5. Start via SHORTCUT (8) and abort via _ap_key press (phase 0).
	mov.w	#0x0008, r0
	jsr	@_ap_tool
	mov.b	@motor_dac:24, r0l
	cmp.b	#0x51, r0l
	bne	.Lfail:16
	; Phase 1 release (launch key) must NOT abort!
	mov.w	#0x0102, r0		; phase=1, key=2
	jsr	@_ap_key
	cmp.b	#0, r0l
	bne	.Lfail:16
	; Phase 0 press (any key) aborts and consumes!
	mov.w	#0x0004, r0		; phase=0, key=4 (CLAR)
	jsr	@_ap_key
	cmp.b	#1, r0l
	bne	.Lfail:16
	; Next tick enters BRAKING (0x60), then 10 ticks finish with bit 6 == 0.
	mov.w	#0x0001, r0
	jsr	@_ap_lifecycle
	mov.b	@motor_dac:24, r0l
	cmp.b	#0x60, r0l
	bne	.Lfail:16
	mov.w	#10, r6
.Labt_loop:
	mov.w	#0x0001, r0
	jsr	@_ap_lifecycle
	dec.w	#1, r6
	bne	.Labt_loop:8
	mov.b	@motor_dac:24, r0l
	bne	.Lfail:16
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0x40, r0l
	bne	.Lfail:16		; unknown position after abort!

	sub.l	er0, er0
	rts
.Lfail:
	mov.l	#1, er0
	rts
