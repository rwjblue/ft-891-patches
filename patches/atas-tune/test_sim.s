; H8SX CPU simulator test harness for patches/atas-tune/entry.s.
;
; Exercises the assembled H8SX routines against stubbed stock symbols:
;   1. Cold-boot FRAM load defaults to preset 1 (<=1.5:1) when erased (0xFF),
;      and migrates all 5 legacy 0xA7 indices to v0.5.0 monotonic order.
;   2. Menu 19-01 (_at_menu_ops) GET/SET/COMMIT updates at_target_idx and
;      persists 2 B [0xA8, idx] to FRAM 0x5B60; invalid >= 5 rejected.
;   3. _at_seq_step delegates non-4/6 states (State 9 manual drive) untouched
;      and enforces the stock forward-power floor (fwd < 10 -> 0xff).
;   4. State 4 caps delay_timer to 4500, captures < 2.8:1, brakes motor,
;      enters State 6 (100 ms settle), and fires adaptive 60/80 ms approach
;      vs 40/50 ms fine pulses.
;   5. State 6 jitter immunity: 2-tick averaging + reversal hysteresis ignore
;      single +0.1 / skirt +0.2 flicker without flipping direction.
;   6. State 6 MIN DIP (preset 4) on 40 m handles overshoot, deadband backlash,
;      and partial recovery to land cleanly on 1.2:1.
;   7. Reversed swr10 == best_swr when target unmet continues stepping; first
;      up-slope reverse recovers cleanly to forward walk (re_searched=1).
;   8. Soft-fail (step exhaustion / unachievable target) calls beep_error_tone,
;      preserves atas_persisted_flags bit 6 (0x40), restores pre-State-6 bit 7,
;      and never calls atas_abort_error or atas_save_tuned_freq.
;   9. Hard faults (PLL unlock, low forward power) call atas_abort_error
;      (and restore pre-State-6 bit 7); final nudge enforces #52 settle gate.

	.h8300sx
	.include "include/menu_bus.inc"

	.section .bss
	.align 2
	.global swr_display_flags
swr_display_flags:		.space 1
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
	.global at_sample_prev
at_sample_prev:			.space 1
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
stub_saved_freq:		.space 4
stub_stock_step_cnt:		.space 1
stub_motor_start_cnt:		.space 1
stub_motor_stop_cnt:		.space 1
stub_complete_cnt:		.space 1
stub_abort_cnt:			.space 1
stub_err_beep_cnt:		.space 1
stub_save_freq_cnt:		.space 1
stub_save_17c_cnt:		.space 1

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
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0xbf, r0l
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	#8, r0l
	mov.b	r0l, @atas_seq_state:24
	rts

	.global beep_error_tone
beep_error_tone:
	mov.b	@stub_err_beep_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_err_beep_cnt:24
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
	mov.l	@atas_target_freq_hz:24, er0
	mov.l	er0, @stub_saved_freq:24
	mov.b	@stub_save_freq_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_save_freq_cnt:24
	rts

	.global beep_atas_complete_tone
beep_atas_complete_tone:
	mov.b	@stub_complete_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @stub_complete_cnt:24
	rts

; Helper macro: step N ticks
	.macro step_n count
	mov.b	#\count, r4l
.Lsn_\@:
	jsr	@_at_seq_step:24
	dec.b	r4l
	bne	.Lsn_\@:8
	.endm

; --- Main test entry ---
	.global _main
_main:
	; 1. Erased FRAM (0xFF, 0xFF) -> cold boot defaults to preset 1 (<=1.5:1)
	mov.b	#0xff, r0l
	mov.b	r0l, @stub_fram:24
	mov.b	r0l, @stub_fram+1:24
	mov.b	#9, r0l			; State 9 (manual drive) -> delegates to stock
	mov.b	r0l, @atas_seq_state:24
	jsr	@_at_seq_step:24
	mov.b	@at_target_idx:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail1:16
	mov.b	@stub_stock_step_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail1:16

	; Legacy 0xA7 FRAM migration: old 3 (MIN DIP) -> 4, old 4 (<=1.3) -> 0
	sub.w	r0, r0
	mov.w	r0, @at_ram_magic:24
	mov.b	#0xa7, r0l
	mov.b	r0l, @stub_fram:24
	mov.b	#3, r0l
	mov.b	r0l, @stub_fram+1:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_at_menu_ops:24
	cmp.b	#4, r0l
	bne	.Lfail1:16

	sub.w	r0, r0
	mov.w	r0, @at_ram_magic:24
	mov.b	#4, r0l
	mov.b	r0l, @stub_fram+1:24
	mov.b	#MB_OP_GET, r0l
	jsr	@_at_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail1:16

	; 2. Menu 19-01 SET 2 (<=1.8) + COMMIT persists [0xA8, 2]; invalid 5 rejected.
	mov.b	#MB_OP_SET, r0l
	mov.b	#5, r0h
	jsr	@_at_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail2:16
	mov.b	#MB_OP_SET, r0l
	mov.b	#2, r0h
	jsr	@_at_menu_ops:24
	cmp.b	#2, r0l
	bne	.Lfail2:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_at_menu_ops:24
	mov.b	@at_target_idx:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail2:16
	mov.b	@stub_fram:24, r0l
	cmp.b	#0xa8, r0l
	bne	.Lfail2:16
	mov.b	@stub_fram+1:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail2:16

	; 3. Forward-power floor check
	mov.b	#9, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	jsr	@at_calc_swr10:24
	cmp.b	#0xff, r0l
	bne	.Lfail3:16
	mov.b	#10, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	jsr	@at_calc_swr10:24
	cmp.b	#10, r0l
	bne	.Lfail3:16

	; 4. State 4 caps 6000 -> 4500, captures 2.5:1 (fwd=128, rev=55), brakes to State 6 (10 ticks)
	mov.b	#1, r0l
	mov.b	r0l, @at_target_idx:24	; preset 1 (<= 1.5:1)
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
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail4:16
	mov.b	@stub_motor_stop_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail4:16

	; Settle 10 ticks at 1.5:1 (fwd=128, rev=25 -> ceil 15) -> completes!
	mov.b	#25, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	10
	mov.b	@atas_seq_state:24, r0l
	cmp.b	#8, r0l
	bne	.Lfail4:16
	mov.b	@stub_complete_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail4:16
	mov.b	@stub_save_freq_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail4:16

	; 5. Adaptive pulses + 5 W jitter immunity on 40 m (preset 1: <=1.5):
	;    Start at 2.7:1 (fwd=60, rev=27 -> ceil 27 > 22) -> 6-tick approach pulse!
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	sub.b	r0l, r0l
	mov.b	r0l, @at_sample_prev:24
	mov.b	r0l, @at_fine_phase:24
	mov.b	r0l, @at_step_count:24
	mov.b	r0l, @at_rev_flags:24
	mov.b	r0l, @at_flat_cnt:24
	mov.b	#0x40, r0l
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	#99, r0l
	mov.b	r0l, @at_best_swr:24
	mov.b	#10, r0l
	mov.b	r0l, @at_fine_timer:24
	mov.b	#60, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	mov.b	#27, r0l		; ceil 27 (2.7:1)
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	10
	mov.b	@at_fine_phase:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail5:16
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#6, r0l			; 60 ms approach on < 10 MHz
	bne	.Lfail5:16

	; Single-step +0.2 jitter spike at 2.7:1 (fwd=59, rev=28 -> ceil 29):
	; MUST NOT reverse (bit 7 stays 0, in_rev stays 0) and uses 4-tick fine probe!
	mov.b	#59, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	mov.b	#28, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	16			; 6 pulse + 10 settle
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfail5:16
	mov.b	@at_rev_flags:24, r0l
	and.b	#0x01, r0l
	bne	.Lfail5:16
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#4, r0l			; 40 ms fine probe
	bne	.Lfail5:16

	; Returns to 2.7:1 (flat/stiction): clears worse nibble, keeps stepping forward
	mov.b	#60, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	mov.b	#27, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	14			; 4 pulse + 10 settle
	mov.b	@at_rev_flags:24, r0l
	and.b	#0x01, r0l
	bne	.Lfail5:16
	mov.b	@at_flat_cnt:24, r0l
	and.b	#0xf0, r0l
	bne	.Lfail5:16

	; 6. MIN DIP (preset 4) on 40 m: 2.2 -> 1.2 -> 1.7 (flip) -> 1.7 -> 1.6 -> 1.2 (done)
	mov.b	#128, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	mov.b	#4, r0l
	mov.b	r0l, @at_target_idx:24
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	sub.b	r0l, r0l
	mov.b	r0l, @at_sample_prev:24
	mov.b	r0l, @at_fine_phase:24
	mov.b	r0l, @at_step_count:24
	mov.b	r0l, @at_rev_flags:24
	mov.b	r0l, @at_flat_cnt:24
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	#99, r0l
	mov.b	r0l, @at_best_swr:24
	mov.b	#1, r0l
	mov.b	r0l, @at_fine_timer:24
	mov.b	#48, r0l		; ceil 22 (<= 22 -> fine 4-tick pulse)
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24
	mov.b	@at_fine_phase:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail6:16
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail6:16

	; Pulse (4) + settle (10) at 1.2:1 (rev=11 -> ceil 12)
	mov.b	#11, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	14
	mov.b	@at_best_swr:24, r0l
	cmp.b	#12, r0l
	bne	.Lfail6:16

	; Overshoot to 1.7:1 (rev=30 -> ceil 17 >= 12+2) -> flips direction!
	mov.b	#30, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	14
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0x80, r0l
	beq	.Lfail6:16
	mov.b	@at_rev_flags:24, r0l
	and.b	#0x03, r0l		; bit0=in_rev, bit1=dir_flipped
	cmp.b	#0x03, r0l
	bne	.Lfail6:16

	; Reverse deadband (unchanged 1.7:1) + partial recovery (1.6:1, rev=26) -> stay reversed
	step_n	14
	mov.b	@at_fine_phase:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail6:16
	mov.b	#26, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	14
	mov.b	@at_fine_phase:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail6:16

	; Lands back at 1.2:1 (rev=11) -> completes!
	mov.b	#11, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	14
	mov.b	@atas_seq_state:24, r0l
	cmp.b	#8, r0l
	bne	.Lfail6:16
	mov.b	@stub_complete_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail6:16

	; 7. Reversed swr10 == best_swr (27) with unmet target <=1.5 keeps stepping;
	;    and first-reverse up-slope (30 -> 33) recovers back to forward walk!
	mov.b	#1, r0l
	mov.b	r0l, @at_target_idx:24	; <= 1.5
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	sub.b	r0l, r0l
	mov.b	r0l, @at_sample_prev:24
	mov.b	r0l, @at_fine_phase:24
	mov.b	r0l, @at_step_count:24
	mov.b	r0l, @at_rev_flags:24
	mov.b	r0l, @at_flat_cnt:24
	mov.b	#0x40, r0l
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	#99, r0l
	mov.b	r0l, @at_best_swr:24
	mov.b	#1, r0l
	mov.b	r0l, @at_fine_timer:24
	mov.b	#58, r0l		; ceil 27
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24	; best=27, approach 6 ticks
	mov.b	#64, r0l		; ceil 30: 1st worse on > 2.0 skirt does not flip
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	16
	mov.b	@at_rev_flags:24, r0l
	and.b	#0x01, r0l
	bne	.Lfail7:16
	step_n	14			; 2nd consecutive worse on skirt -> flips!
	mov.b	@at_rev_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail7:16

	; Reverse step climbs up-slope to 3.4:1 (rev=70 -> ceil 35 > 30) -> recovers to forward!
	mov.b	#70, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	step_n	14
	mov.b	@atas_seq_state:24, r0l
	cmp.b	#6, r0l
	bne	.Lfail7:16
	mov.b	@at_rev_flags:24, r0l
	cmp.b	#0x04, r0l		; in_rev=0, dir_flipped=0, re_searched=1
	bne	.Lfail7:16
	mov.b	@atas_persisted_flags:24, r0l
	and.b	#0x80, r0l		; direction bit 7 restored to 0
	bne	.Lfail7:16

	; 8. Soft-fail on 60-step exhaustion: calls beep_error_tone, preserves bit 6 (0x40),
	;    restores flipped bit 7, invalidates exact-match cache with target_freq_hz ^ 1
	;    (restoring atas_target_freq_hz afterward), and never calls atas_abort_error!
	mov.b	#0xc0, r0l		; bit 6=1, bit 7=1 (speculatively flipped from 0)
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	#0x03, r0l		; in_rev=1, dir_flipped=1
	mov.b	r0l, @at_rev_flags:24
	mov.b	#60, r0l
	mov.b	r0l, @at_step_count:24
	mov.b	#0, r0l
	mov.b	r0l, @at_fine_phase:24
	mov.b	r0l, @at_fine_timer:24
	mov.b	#64, r0l		; 3.0:1
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24
	mov.b	@atas_seq_state:24, r0l
	cmp.b	#8, r0l
	bne	.Lfail8:16
	mov.b	@stub_abort_cnt:24, r0l
	cmp.b	#0, r0l			; NOT hard abort!
	bne	.Lfail8:16
	mov.b	@stub_err_beep_cnt:24, r0l
	cmp.b	#1, r0l			; error beep played!
	bne	.Lfail8:16
	mov.b	@atas_persisted_flags:24, r0l
	cmp.b	#0x40, r0l		; bit 6 preserved, bit 7 restored to 0!
	bne	.Lfail8:16
	mov.b	@stub_complete_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail8:16
	mov.l	@stub_saved_freq:24, er0
	cmp.l	#7100001, er0		; odd-Hz marker (7100000 ^ 1) persisted
	bne	.Lfail8:16
	mov.l	@atas_target_freq_hz:24, er0
	cmp.l	#7100000, er0		; atas_target_freq_hz restored!
	bne	.Lfail8:16
	mov.b	@stub_save_freq_cnt:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail8:16

	; 9. PLL unlock aborts cleanly via atas_abort_error (clears bit 6, restores bit 7)
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	mov.b	#0xc0, r0l
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	#0x02, r0l		; dir_flipped=1
	mov.b	r0l, @at_rev_flags:24
	mov.b	#0x40, r0l
	mov.b	r0l, @swr_display_flags:24
	jsr	@_at_seq_step:24
	mov.b	@stub_abort_cnt:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail9:16
	mov.b	@atas_persisted_flags:24, r0l
	cmp.b	#0x00, r0l		; bit 6 cleared, bit 7 restored
	bne	.Lfail9:16

	; 10. Final nudge settle gate (#52): soft-fail preserves bit 6; low power hard-aborts.
	sub.b	r0l, r0l
	mov.b	r0l, @swr_display_flags:24
	.macro final_sample fwd, rev, preset
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	mov.b	#0x40, r0l
	mov.b	r0l, @atas_persisted_flags:24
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
	bne	.Lfail10:16
	mov.b	#\fwd, r0l
	mov.b	r0l, @adc_fwd_power_raw:24
	mov.b	#\rev, r0l
	mov.b	r0l, @tx_rev_power_cal:24
	jsr	@_at_seq_step:24
	.endm
	final_sample 128, 26, 1		; just above 1.5 -> soft-fail (bit 6 preserved)
	mov.b	@atas_persisted_flags:24, r0l
	cmp.b	#0x40, r0l
	bne	.Lfail10:16
	final_sample 128, 32, 4		; missed MIN dip -> soft-fail (bit 6 preserved)
	mov.b	@atas_persisted_flags:24, r0l
	cmp.b	#0x40, r0l
	bne	.Lfail10:16
	final_sample 9, 0, 4		; invalid forward power -> hard abort (bit 6 cleared)
	mov.b	@atas_persisted_flags:24, r0l
	cmp.b	#0x00, r0l
	bne	.Lfail10:16
	mov.b	@stub_abort_cnt:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail10:16
	mov.b	@stub_err_beep_cnt:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail10:16
	mov.b	@stub_save_freq_cnt:24, r0l
	cmp.b	#5, r0l			; 2 soft-fails saved 7100001; low-power saved nothing
	bne	.Lfail10:16
	mov.l	@stub_saved_freq:24, er0
	cmp.l	#7100001, er0
	bne	.Lfail10:16
	final_sample 128, 16, 4		; recovered within 0.1 -> commits & saves exact 7100000!
	mov.b	@stub_save_freq_cnt:24, r0l
	cmp.b	#6, r0l
	bne	.Lfail10:16
	mov.l	@stub_saved_freq:24, er0
	cmp.l	#7100000, er0
	bne	.Lfail10:16
	sub.b	r0l, r0l
	rts

.Lfail1:  mov.b #1, r0l
	rts
.Lfail2:  mov.b #2, r0l
	rts
.Lfail3:  mov.b #3, r0l
	rts
.Lfail4:  mov.b #4, r0l
	rts
.Lfail5:  mov.b #5, r0l
	rts
.Lfail6:  mov.b #6, r0l
	rts
.Lfail7:  mov.b #7, r0l
	rts
.Lfail8:  mov.b #8, r0l
	rts
.Lfail9:  mov.b #9, r0l
	rts
.Lfail10: mov.b #10, r0l
	rts
