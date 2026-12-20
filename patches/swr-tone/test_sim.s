; H8SX CPU simulator test harness for patches/swr-tone/entry.s.
	.h8300sx
	.data
	.align 2
	.global st_ram_magic, st_enabled, st_toast_ticks, st_state, st_timer_ms, st_cur_step
st_ram_magic:		.word 0
st_enabled:		.byte 0
st_toast_ticks:		.byte 0
st_state:		.byte 0
st_timer_ms:		.byte 0
st_cur_step:		.word 0

	.align 2
	.global tx_abi
tx_abi:			.word 0x5401, 0x5301
sim_qt_status:		.byte 0
sim_sw_status:		.byte 0

	.align 2
	.global dial_motion_flags, wait_display_flags, swr_display_flags
	.global rx_busy_flags, mox_flags, cw_spot_flags, vfo_temp_and_tx_flags
	.global radio_mode_flags, cw_edit_and_list_flags, wait_tuner_flags
	.global tuner_active_flags, panel_popup_screen_flags
	.global panel_list_screen_flags, panel_test_mode_flags
	.global cat_control_flags, sidetone_active_flags, beep_playback_flags
	.global sidetone_1750_flags, panel_special_mode_flags
	.global atas_active_and_tx_flags, power_group, tick_elapsed_delta
	.global tx_rx_seq_state, forward, reflected
	.global sidetone_phase_accum, sidetone_phase_step
	.global sidetone_env_state, sidetone_env_step, sidetone_pwm_sample
	.global scale_low, scale_mid, scale_high
	.global io_phdr, io_tier_3, io_tgrb_3

dial_motion_flags:	.byte 0
wait_display_flags:	.byte 0
swr_display_flags:	.byte 0
rx_busy_flags:		.byte 0
mox_flags:		.byte 0
cw_spot_flags:		.byte 0
vfo_temp_and_tx_flags:	.byte 0
radio_mode_flags:	.byte 0
cw_edit_and_list_flags:	.byte 0
wait_tuner_flags:	.byte 0
tuner_active_flags:	.byte 0
panel_popup_screen_flags: .byte 0
panel_list_screen_flags: .byte 0
panel_test_mode_flags:	.byte 0
cat_control_flags:	.byte 0
sidetone_active_flags:	.byte 0
beep_playback_flags:	.byte 0
sidetone_1750_flags:	.byte 0
panel_special_mode_flags: .byte 0
atas_active_and_tx_flags: .byte 0
power_group:		.byte 2
tick_elapsed_delta:	.byte 10
tx_rx_seq_state:	.byte 0
forward:		.byte 100
reflected:		.byte 20
	.align 2
sidetone_phase_accum:	.word 0x1234
sidetone_phase_step:	.word 0
sidetone_env_state:	.byte 0
sidetone_env_step:	.byte 0
sidetone_pwm_sample:	.byte 0
scale_low:		.byte 128
scale_mid:		.byte 128
scale_high:		.byte 128
io_phdr:		.byte 0
io_tier_3:		.byte 0
	.align 2
io_tgrb_3:		.word 0

; Simulated 2 B FRAM record (0x5B64..0x5B65) & call counters
sim_fram:		.byte 0xff, 0xff
sim_pwm_calls:		.byte 0
sim_stop_calls:		.byte 0
sim_dac_calls:		.byte 0
sim_beep_calls:		.byte 0
sim_fram_writes:	.byte 0
sim_loop_cnt:		.byte 0
	.align 2
op_frame:		.space 184

	.text
	.align 2
	.global swr_sample
swr_sample:
	.include "patches/swr-meter/meter.s"

	.text
	.align 2
	.global _main
	.global af_rf_sql_control_task, fram_read_block, fram_write_block
	.global beep_key_click, sidetone_pwm_enable, sidetone_stop
	.global audio_dac_ch8_beep_moni_vol, tx_call

af_rf_sql_control_task:
	mov.l	#0x11223344, er0
	mov.l	#0x55667788, er1
	mov.l	#0x99aabbcc, er2
	mov.l	#0xddeeff01, er3
	ldc	#1, ccr
	rts

fram_read_block:
	cmp.w	#0x5b64, r1
	bne	.Lstub_bad
	cmp.w	#2, r2
	bne	.Lstub_bad
	mov.b	@sim_fram:24, r0l
	mov.b	r0l, @er3
	mov.b	@sim_fram+1:24, r0l
	mov.b	r0l, @(1:16, er3)
	rts
.Lstub_bad:
	sub.b	r0l, r0l
	mov.b	r0l, @er3
	mov.b	r0l, @(1:16, er3)
	rts

fram_write_block:
	cmp.w	#0x5b64, r1
	bne	.Lfw_done
	cmp.w	#2, r2
	bne	.Lfw_done
	mov.b	@er3, r0l
	mov.b	r0l, @sim_fram:24
	mov.b	@(1:16, er3), r0l
	mov.b	r0l, @sim_fram+1:24
	mov.b	@sim_fram_writes:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_fram_writes:24
.Lfw_done:
	rts

beep_key_click:
	mov.b	@sim_beep_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_beep_calls:24
	rts

sidetone_pwm_enable:
	sub.b	r0l, r0l
	mov.b	r0l, @sidetone_env_state:24
	mov.b	r0l, @sidetone_env_step:24
	mov.b	#0x1f, r0l
	mov.b	r0l, @sidetone_pwm_sample:24
	bset	#0, @io_tier_3:24
	bset	#5, @sidetone_active_flags:24
	mov.b	@sim_pwm_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_pwm_calls:24
	rts

sidetone_stop:
	mov.b	@beep_playback_flags:24, r0l
	and.b	#0x77, r0l
	mov.b	r0l, @beep_playback_flags:24
	mov.b	@sidetone_1750_flags:24, r0l
	and.b	#0x7f, r0l
	mov.b	r0l, @sidetone_1750_flags:24
	mov.b	@sidetone_active_flags:24, r0l
	and.b	#0xbc, r0l
	mov.b	r0l, @sidetone_active_flags:24
	mov.b	#2, r0l
	mov.b	r0l, @sidetone_env_state:24
	mov.b	#45, r0l
	mov.b	r0l, @sidetone_env_step:24
	mov.b	@sim_stop_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_stop_calls:24
	rts

audio_dac_ch8_beep_moni_vol:
	mov.b	@sim_dac_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_dac_calls:24
	; Clobber er0..er3 to ensure _st_tick does not depend on them surviving.
	mov.l	#0xdeadbeef, er0
	mov.l	#0xcafebabe, er1
	mov.l	#0xfeedface, er2
	mov.l	#0x0badf00d, er3
	rts

tx_call:
	cmp.w	#0x0100, r0
	beq	.Ltxc_qt
	cmp.w	#0x0200, r0
	beq	.Ltxc_sw
	sub.w	r0, r0
	rts
.Ltxc_qt:
	sub.w	r0, r0
	mov.b	@sim_qt_status:24, r0l
	rts
.Ltxc_sw:
	sub.w	r0, r0
	mov.b	@sim_sw_status:24, r0l
	rts

; Helper macro: call _st_tick and verify er0..er6, CCR, and SP preservation.
	.macro call_tick
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	jsr	@_st_tick:24
	bcc	.Lfail:16
	cmp.l	#0x11223344, er0
	bne	.Lfail:16
	cmp.l	#0x55667788, er1
	bne	.Lfail:16
	cmp.l	#0x99aabbcc, er2
	bne	.Lfail:16
	cmp.l	#0xddeeff01, er3
	bne	.Lfail:16
	cmp.l	#0x44444444, er4
	bne	.Lfail:16
	cmp.l	#0x55555555, er5
	bne	.Lfail:16
	cmp.l	er6, er7
	bne	.Lfail:16
	.endm

	.macro putb sym, val
	mov.b	#\val, r0l
	mov.b	r0l, @\sym:24
	.endm

	.macro assertb sym, val, code
	mov.b	#\code, r3l
	mov.b	@\sym:24, r0l
	cmp.b	#\val, r0l
	bne	.Lfail:16
	.endm

	.macro assertw sym, val, code
	mov.b	#\code, r3l
	mov.w	@\sym:24, r0
	cmp.w	#\val, r0
	bne	.Lfail:16
	.endm

_main:
	mov.l	er7, er6

	; 1. Cold boot with erased FRAM (0xFF, 0xFF) defaults OFF (0).
	call_tick
	assertw	st_ram_magic, 0x5354, 1
	assertb	st_enabled, 0, 2

	; 2. [F]+[A>M] in normal RX toggles ON, persists FRAM, beeps, arms toast.
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	jsr	@_st_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	cmp.l	#0x44444444, er4
	bne	.Lfail:16
	cmp.l	#0x55555555, er5
	bne	.Lfail:16
	cmp.l	er6, er7
	bne	.Lfail:16
	assertb	st_enabled, 1, 3
	assertb	sim_fram, 0x53, 4
	assertb	sim_fram+1, 1, 5
	assertb	sim_beep_calls, 1, 6
	assertb	st_toast_ticks, 150, 7

	; 3. Display Bus Slot 3 renders ON toast when clear, yields when flag set.
	putb	op_frame, 0x20
	putb	op_frame+8, 0x00
	mov.l	#op_frame, er1
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	jsr	@_st_toast_frame:24
	cmp.l	#0x44444444, er4
	bne	.Lfail:16
	cmp.l	#0x55555555, er5
	bne	.Lfail:16
	assertb	op_frame+8, 0x01, 8
	assertb	op_frame+128, 'S', 9
	assertb	op_frame+145, 'O', 10
	assertb	op_frame+146, 'N', 11

	; Yield when stock/earlier overlay bit is set.
	putb	op_frame+8, 0x02
	putb	op_frame+128, 0
	mov.l	#op_frame, er1
	jsr	@_st_toast_frame:24
	assertb	op_frame+8, 0x02, 12
	assertb	op_frame+128, 0, 13

	; 4. Chord blocked when TX-Bus is busy or guarded radio_mode_flags bits set;
	;    sticky/stale post-Menu-edit bits (0x02/0x04/0x06) still allow toggling.
	.irp allowed,0x02,0x04,0x06
	putb	radio_mode_flags, \allowed
	jsr	@_st_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	assertb	st_enabled, 0, 14
	jsr	@_st_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	assertb	st_enabled, 1, 14
	.endr
	.irp blocked,0x01,0x08,0x0c,0x80
	putb	radio_mode_flags, \blocked
	jsr	@_st_f_chord:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	.endr
	putb	radio_mode_flags, 0
	putb	wait_tuner_flags, 0x40		; stale FC-50 bit 6 allowed
	jsr	@_st_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	jsr	@_st_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail:16
	putb	wait_tuner_flags, 0x80		; active FC-50 bit 7 blocked
	jsr	@_st_f_chord:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	putb	wait_tuner_flags, 0
	putb	sim_qt_status, 3
	jsr	@_st_f_chord:24
	cmp.b	#0, r0l
	bne	.Lfail:16
	assertb	st_enabled, 1, 14

	; 5. Quick Tune settle (30 ms) -> fresh start at 1.0:1 (reflected=0 -> 0x0b56).
	putb	tx_rx_seq_state, 3
	putb	wait_display_flags, 0x80
	putb	io_phdr, 0x04
	putb	forward, 100
	putb	reflected, 0
	putb	dial_motion_flags, 0x01
	putb	tick_elapsed_delta, 10

	call_tick			; IDLE -> SETTLING (and clears toast_ticks on TX)
	assertb	st_toast_ticks, 0, 15
	assertb	st_state, 1, 16
	assertb	sim_pwm_calls, 0, 17
	call_tick			; 10 ms
	call_tick			; 20 ms
	assertb	st_state, 1, 18
	call_tick			; 30 ms -> PLAYING at 480 Hz (0x0b56)
	assertb	st_state, 2, 19
	assertw	st_cur_step, 0x0b56, 20
	assertw	sidetone_phase_step, 0x0b56, 21
	assertw	sidetone_phase_accum, 0, 22
	assertb	sim_pwm_calls, 1, 23
	assertb	sim_dac_calls, 1, 24

	; 6. Live slew toward 3.0:1 (reflected=50 -> 0x12fb) on 10 ms pulses.
	putb	reflected, 50
	putb	dial_motion_flags, 0
	call_tick			; no 10 ms pulse -> step unchanged
	assertw	sidetone_phase_step, 0x0b56, 25
	putb	dial_motion_flags, 1
	putb	sim_loop_cnt, 16
.Lslew_loop:
	call_tick
	mov.b	@sim_loop_cnt:24, r0l
	dec.b	r0l
	mov.b	r0l, @sim_loop_cnt:24
	bne	.Lslew_loop
	assertw	st_cur_step, 0x12fb, 26
	assertw	sidetone_phase_step, 0x12fb, 27

	; 7. Stale tick (>= 150 ms) stops immediately, then 8 ms failsafe restores cleanly.
	putb	tick_elapsed_delta, 150
	call_tick
	assertb	st_state, 3, 28
	assertb	sim_stop_calls, 1, 29
	putb	tick_elapsed_delta, 4
	call_tick
	assertb	st_state, 3, 30
	call_tick			; 8 ms elapsed, env_step==45 -> failsafe runs
	assertb	st_state, 0, 31
	assertb	io_tier_3, 0, 32
	assertb	sidetone_active_flags, 0, 33
	assertb	sidetone_env_state, 0, 34
	assertw	io_tgrb_3, 0x001f, 35
	assertb	sidetone_pwm_sample, 0x1f, 36
	assertb	sim_dac_calls, 2, 37

	; 8. SWR Sweep (owner=2): reflected==0 and swr10>=30 stay silent; 1.5:1 plays 0x0ce5.
	putb	sim_qt_status, 0
	putb	sim_sw_status, 3
	putb	tick_elapsed_delta, 10
	putb	reflected, 0
	call_tick			; IDLE -> SETTLING
	call_tick			; 10 ms
	call_tick			; 20 ms
	call_tick			; 30 ms -> reflected==0 rejected in sweep
	assertb	st_state, 1, 38
	putb	reflected, 50		; 3.0:1 -> rejected in sweep
	call_tick
	assertb	st_state, 1, 39
	putb	reflected, 20		; 1.5:1 -> plays 0x0ce5 immediately
	call_tick
	assertb	st_state, 2, 40
	assertw	sidetone_phase_step, 0x0ce5, 41

	; 9. Stock TPU3 preemption during PLAYING yields WITHOUT calling sidetone_stop.
	putb	beep_playback_flags, 0x20
	call_tick
	assertb	st_state, 0, 42
	assertb	sim_stop_calls, 1, 43	; unchanged!
	putb	beep_playback_flags, 0

	; 10. Clean exit.
	sub.l	er0, er0
	rts

.Lfail:
	sub.l	er0, er0
	mov.b	r3l, r0l
	bne	.Lret_fail
	mov.b	#0xff, r0l
.Lret_fail:
	rts
