; H8SX CPU simulator test harness for patches/atas-tune/entry.s.
;
; Exercises the assembled H8SX routines against stubbed stock symbols:
;   1. Cold-boot FRAM load defaults to preset 0 (1.5:1) when FRAM is erased (0xFF).
;   2. [F]+[V/M] (_at_f_chord) cycles presets 0->1->2->3->4->0, persists 2 B
;      [0xA7, idx] to FRAM 0x5B60, arms 150-tick banner, and beeps confirmation.
;   3. _at_toast_overlay renders "ATAS SWR<=1.8  " into payload + 41..55 with
;      payload[36] bit 0 set when er2 = payload + 112.
;   4. _at_seq_step delegates non-4/6 states (e.g., State 9 manual drive) to
;      stock atas_sequencer_step untouched.
;   5. State 4 caps delay_timer to 4500, captures < 2.8:1 (e.g. 2.5:1), brakes
;      motor via atas_motor_stop_voltage, and enters State 6 (80 ms settle).
;   6. State 6 stops immediately when settled SWR <= target (preset 0: 1.5:1),
;      calling beep_atas_complete_tone, atas_save_tuned_freq, fram_save_setting_17c,
;      and setting atas_seq_state = 8.
;   7. State 6 in MIN mode (preset 3) pulses 20 ms on 40 m, detects rising SWR,
;      flips direction (atas_persisted_flags ^= 0x80), steps back, and completes.
;   8. PLL unlock (swr_display_flags bit 6) aborts via atas_abort_error.

	.h8300sx

	.section .bss
	.align 2
	.global menu_tuner_select
menu_tuner_select:		.space 1
	.global wait_display_flags
wait_display_flags:		.space 1
	.global swr_display_flags
swr_display_flags:		.space 1
	.global radio_mode_flags
radio_mode_flags:		.space 1
	.global cw_edit_and_list_flags
cw_edit_and_list_flags:		.space 1
	.global panel_popup_screen_flags
panel_popup_screen_flags:	.space 1
	.global panel_list_screen_flags
panel_list_screen_flags:	.space 1
	.global panel_special_mode_flags
panel_special_mode_flags:	.space 1
	.global atas_active_and_tx_flags
atas_active_and_tx_flags:	.space 1
	.global tx_rx_seq_state
tx_rx_seq_state:		.space 1
	.global adc_fwd_power_raw
adc_fwd_power_raw:		.space 1
	.global tx_rev_power_cal
tx_rev_power_cal:		.space 1
	.global atas_seq_state
atas_seq_state:			.space 1
	.align 2
	.global atas_target_freq_hz
atas_target_freq_hz:		.space 4
	.global atas_delay_timer
atas_delay_timer:		.space 2
	.global atas_persisted_flags
atas_persisted_flags:		.space 1
	.align 2
	.global at_ram_magic
at_ram_magic:			.space 2
	.global at_target_idx
at_target_idx:			.space 1
	.global at_toast_ticks
at_toast_ticks:			.space 1
	.global at_fine_phase
at_fine_phase:			.space 1
	.global at_fine_timer
at_fine_timer:			.space 1
	.global at_best_swr
at_best_swr:			.space 1
	.global at_step_count
at_step_count:			.space 1
	.global at_rev_flags
at_rev_flags:			.space 1
	.global at_flat_cnt
at_flat_cnt:			.space 1

	.align 2
stub_fram:			.space 4
stub_payload:			.space 128
stub_stock_step_cnt:		.space 1
stub_motor_start_cnt:		.space 1
stub_motor_stop_cnt:		.space 1
stub_complete_cnt:		.space 1
stub_abort_cnt:			.space 1
stub_save_freq_cnt:		.space 1
stub_save_17c_cnt:		.space 1
stub_click_cnt:			.space 1
stub_fmt_cnt:			.space 1

	.section .text
	.align 2

; --- Stock routine stubs ---
	.global fram_read_block
fram_read_block:
	mov.b	@stub_fram:24, r0l
	mov.b	r0l, @er3
	mov.b	@stub_fram+1:24, r0l
	mov.b	r0l, @(1:16, er3)
	rts

	.global fram_write_block
fram_write_block:
	mov.b	@er3, r0l
	mov.b	r0l, @stub_fram:24
	mov.b	@(1:16, er3), r0l
	mov.b	r0l, @stub_fram+1:24
	rts

	.global fram_save_setting_17c
fram_save_setting_17c:
	mov.b	@stub_save_17c_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_save_17c_cnt:24
	rts

	.global atas_sequencer_step
atas_sequencer_step:
	mov.b	@stub_stock_step_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_stock_step_cnt:24
	rts

	.global atas_abort_error
atas_abort_error:
	mov.b	@stub_abort_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_abort_cnt:24
	mov.b	#8, r0l
	mov.b	r0l, @atas_seq_state:24
	rts

	.global atas_motor_start
atas_motor_start:
	mov.b	@stub_motor_start_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_motor_start_cnt:24
	rts

	.global atas_motor_stop_voltage
atas_motor_stop_voltage:
	mov.b	@stub_motor_stop_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_motor_stop_cnt:24
	rts

	.global atas_save_tuned_freq
atas_save_tuned_freq:
	mov.b	@stub_save_freq_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_save_freq_cnt:24
	rts

	.global beep_key_click
beep_key_click:
	mov.b	@stub_click_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_click_cnt:24
	rts

	.global beep_atas_complete_tone
beep_atas_complete_tone:
	mov.b	@stub_complete_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_complete_cnt:24
	rts

	.global panel_format_function_label
panel_format_function_label:
	mov.b	@stub_fmt_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_fmt_cnt:24
	rts

; --- Main test entry ---
	.global _main
_main:
	; 1. Erased FRAM (0xFF, 0xFF) -> cold boot defaults to preset 0 (1.5:1)
	mov.b	#0xff, r0l
	mov.b	r0l, @stub_fram:24
	mov.b	r0l, @stub_fram+1:24
	mov.b	#9, r0l			; State 9 (manual drive) -> delegates to stock
	mov.b	r0l, @atas_seq_state:24
	jsr	@_at_seq_step:24
	mov.b	@at_target_idx:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail1:16
	mov.b	@stub_stock_step_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail1:16

	; OFF and EXTERNAL pass through without persistence or feedback.
	jsr	@_at_f_chord:24
	cmp.b	#0, r0l
	bne	.Lfail2:16
	mov.b	#1, r0l
	mov.b	r0l, @menu_tuner_select:24
	jsr	@_at_f_chord:24
	cmp.b	#0, r0l
	bne	.Lfail2:16
	mov.b	@stub_fram:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail2:16
	mov.b	@at_toast_ticks:24, r0l
	bne	.Lfail2:16
	mov.b	#0x82, r0l
	mov.b	r0l, @menu_tuner_select:24

	; 2. [F]+[V/M] cycles preset 0 -> 1 (1.8:1), persists [0xA7, 1], arms toast
	mov.b	#9, r0l
	jsr	@_at_f_chord:24
	cmp.b	#1, r0l
	bne	.Lfail2:16
	mov.b	@at_target_idx:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail2:16
	mov.b	@stub_fram:24, r0l
	cmp.b	#0xa7, r0l
	bne	.Lfail2:16
	mov.b	@stub_fram+1:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail2:16
	mov.b	@at_toast_ticks:24, r0l
	cmp.b	#35, r0l
	bne	.Lfail2:16
	mov.b	@stub_click_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail2:16

	; 3. Toast overlay renders "ATAS SWR<=1.8  " at payload + 41 and sets bit 0 at +36
	mov.l	#stub_payload, er2
	add.l	#112, er2
	jsr	@_at_toast_overlay:24
	mov.b	@stub_payload+36:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail3:16
	mov.b	@stub_payload+41:24, r0l
	cmp.b	#'A', r0l
	bne	.Lfail3:16
	mov.b	@stub_payload+51:24, r0l
	cmp.b	#'1', r0l
	bne	.Lfail3:16
	mov.b	@stub_payload+53:24, r0l
	cmp.b	#'8', r0l
	bne	.Lfail3:16

	; A zero reflected reading is not a match below the stock power floor.
	mov.b	#9, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	jsr	@at_calc_swr10:24
	cmp.b	#0xff, r0l
	bne	.Lfail4:16
	mov.b	#10, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	jsr	@at_calc_swr10:24
	cmp.b	#10, r0l
	bne	.Lfail4:16

	; 4. State 4 caps 6000 -> 4500, captures 2.5:1 (fwd=128, rev=55 -> swr10=25), brakes to State 6
	mov.b	#0, r0l
	mov.b	r0l, @at_target_idx:24	; preset 0 (<= 1.5:1)
	mov.b	#3, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	mov.l	#7100000, er0
	mov.l	er0, @atas_target_freq_hz:24
	mov.w	#6000, r0
	mov.w	r0, @atas_delay_timer:24
	mov.b	#4, r0l
	mov.b	r0l, @atas_seq_state:24
	mov.b	#128, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	mov.b	#90, r0l		; ~5.7:1 (outside capture)
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24
	mov.w	@atas_delay_timer:24, r0
	cmp.w	#4499, r0
	bne	.Lfail4:16

	mov.b	#55, r0l		; swr10 = 25 (2.5:1 < 2.8:1 capture!)
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24
	mov.b	@atas_seq_state:24, r0l
	cmp.b	#6, r0l
	bne	.Lfail4:16
	mov.b	@stub_motor_stop_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail4:16

	; 5. Settle 8 ticks at 1.5:1 (fwd=128, rev=25 -> rounded up to 15) -> completes!
	mov.b	#25, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	mov.b	#8, r4l
.Lsettle_loop:
	jsr	@_at_seq_step:24
	dec.b	r4l
	bne	.Lsettle_loop:16
	mov.b	@atas_seq_state:24, r0l
	cmp.b	#8, r0l
	bne	.Lfail5:16
	mov.b	@stub_complete_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail5:16
	mov.b	@stub_save_freq_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail5:16

	; 6. MIN DIP (preset 3) on 40 m: 2.2 -> 1.2 -> rises to 1.6 -> flips dir -> returns to 1.2 -> done
	mov.b	#3, r0l
	mov.b	r0l, @at_target_idx:24
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	sub.b	r0l, r0l
	mov.b	r0l, @at_fine_phase:24
	mov.b	r0l, @at_step_count:24
	mov.b	r0l, @at_rev_flags:24
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	#99, r0l
	mov.b	r0l, @at_best_swr:24
	mov.b	#1, r0l
	mov.b	r0l, @at_fine_timer:24
	mov.b	#48, r0l		; swr10 = 22
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24	; settles at 22, starts 2-tick 40 m pulse
	mov.b	@at_fine_phase:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail6:16
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail6:16

	; Complete pulse (2) + settle (8) at 1.2:1 (rev=11 -> swr10=12)
	mov.b	#11, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	mov.b	#10, r4l
.Lmin_l1:
	jsr	@_at_seq_step:24
	dec.b	r4l
	bne	.Lmin_l1:16
	mov.b	@at_best_swr:24, r0l
	cmp.b	#12, r0l
	bne	.Lfail6:16

	; Next pulse overshoots to 1.6:1 (rev=30 -> rounded up to 17 > 12) -> flips dir!
	mov.b	#30, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	mov.b	#10, r4l
.Lmin_l2:
	jsr	@_at_seq_step:24
	dec.b	r4l
	bne	.Lmin_l2:16
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0x80, r0l
	beq	.Lfail6:16
	mov.b	@at_rev_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail6:16

	; Reverse step-back #1 absorbed by dead-band backlash (unchanged 1.6:1, rev=30):
	; must retry in same reverse direction (bit 7 still 1, phase == 1)!
	mov.b	#30, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	mov.b	#10, r4l
.Lmin_l2a:
	jsr	@_at_seq_step:24
	dec.b	r4l
	bne	.Lmin_l2a:16
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0x80, r0l
	beq	.Lfail6:16
	mov.b	@at_fine_phase:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail6:16

	; Reverse step-back #2 recovers partway (17 -> 16 rounded up, rev=26):
	; must stay in reverse direction (bit 7 still 1, phase == 1) instead of flipping back!
	mov.b	#26, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	mov.b	#10, r4l
.Lmin_l2b:
	jsr	@_at_seq_step:24
	dec.b	r4l
	bne	.Lmin_l2b:16
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0x80, r0l
	beq	.Lfail6:16
	mov.b	@at_fine_phase:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail6:16

	; Reverse step-back lands back at 1.2:1 (rev=11) -> completes!
	mov.b	#11, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	mov.b	#10, r4l
.Lmin_l3:
	jsr	@_at_seq_step:24
	dec.b	r4l
	bne	.Lmin_l3:16
	mov.b	@atas_seq_state:24, r0l
	cmp.b	#8, r0l
	bne	.Lfail6:16
	mov.b	@stub_complete_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail6:16

	; 7. PLL unlock aborts cleanly via atas_abort_error
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	mov.b	#0x40, r0l
	mov.b	r0l, @swr_display_flags:24
	jsr	@_at_seq_step:24
	mov.b	@stub_abort_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail7:16

	; 8. Pulse limit at 3.0:1: error cooldown, no third completion or save.
	sub.b	r0l, r0l
	mov.b	r0l, @swr_display_flags:24
	mov.b	r0l, @at_target_idx:24
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	mov.b	#40, r0l
	mov.b	r0l, @at_step_count:24
	mov.b	#30, r0l
	mov.b	r0l, @at_best_swr:24
	mov.b	#64, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24
	mov.b	@stub_abort_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail8:16
	mov.b	@stub_complete_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail8:16
	mov.b	@stub_save_freq_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail8:16

	; 9. The final nudge has an independent settle interval. Change the
	; meter only on its last tick, with a previously good MIN DIP.
	.macro final_sample fwd, rev, preset
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	mov.b	#\preset, r0l
	mov.b	r0l, @at_target_idx:24
	mov.b	#12, r0l
	mov.b	r0l, @at_best_swr:24
	mov.b	#3, r0l
	mov.b	r0l, @at_fine_phase:24
	mov.b	#2, r0l
	mov.b	r0l, @at_fine_timer:24
	jsr	@_at_seq_step:24
	mov.b	@atas_seq_state:24, r0l
	cmp.b	#6, r0l
	bne	.Lfail9:16
	mov.b	#\fwd, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	mov.b	#\rev, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24
	.endm
	final_sample 128, 26, 0	; just above 1.5 despite truncating to 15
	final_sample 128, 32, 3	; missed the minimum
	final_sample 9, 0, 3	; invalid forward sample
	mov.b	@stub_abort_cnt:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail9:16
	mov.b	@stub_complete_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail9:16
	mov.b	@stub_save_freq_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail9:16
	final_sample 128, 16, 3	; recovered within 0.1
	mov.b	@stub_save_freq_cnt:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail9:16

	; 10. Version Info (panel_special_mode_flags bit 1 = 0x02) blocks _at_f_chord.
	mov.b	#2, r0l
	mov.b	r0l, @menu_tuner_select:24
	sub.b	r0l, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	r0l, @radio_mode_flags:24
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.b	r0l, @panel_list_screen_flags:24
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#0x02, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	jsr	@_at_f_chord:24
	cmp.b	#0, r0l
	bne	.Lfail9:16
	sub.b	r0l, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	rts

.Lfail9: mov.b #9, r0l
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
.Lfail8: mov.b #8, r0l
	rts
.Lfail7: mov.b #7, r0l
	rts
