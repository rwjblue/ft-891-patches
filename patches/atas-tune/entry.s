; FT-891 MAIN 01-10: Smart ATAS-120A Tuning (patches/atas-tune).
;
; Solves 40 m ATAS-120A overshoot and 2-minute runaway cycles:
;   - Wider coarse capture in State 4 (< 2.8:1 instead of stock < 2.1:1),
;     catching narrow 40 m nulls and marginal ~2.2:1 mobile ground planes.
;   - Immediate brake (0x60 stop voltage) upon coarse capture, followed by
;     band-aware pulsed fine-tune micro-steps (20 ms on < 10 MHz, 40 ms on
;     30 m-6 m) with 80 ms coast+ADC settle and 1-tap reverse step-back.
;   - Configurable SWR stop target cycled via [F] + [V/M] (key-bus f_chord[9]
;     at 0x40224) and persisted in 2 B FRAM (0x5B60..0x5B61):
;       0 = <= 1.5:1 (default)   "ATAS SWR<=1.5  "
;       1 = <= 1.8:1             "ATAS SWR<=1.8  "
;       2 = <= 2.0:1             "ATAS SWR<=2.0  "
;       3 = MIN dip-seek         "ATAS: MIN DIP  "
;       4 = <= 1.3:1             "ATAS SWR<=1.3  "
;   - Caps per-direction coarse search timeout to 45 s (4500 x 10 ms).
;   - Leaves atas_overcurrent_check (0x01dfa4), 10 W TX cap (0x02bd4c),
;     State 8 cooldown, and manual UP/DOWN (States 9-15) 100% stock.
;
; Scratch RAM (0xFF9036..0xFF903F, 10 B):
;   0xFF9036..0xFF9037  at_ram_magic   (uint16_t: 0x4154 'AT' cold-boot guard)
;   0xFF9038            at_target_idx  (uint8_t: 0..4 preset index)
;   0xFF9039            at_toast_ticks (uint8_t: 0..150 live banner timer)
;   0xFF903A            at_fine_phase  (uint8_t: 0=SETTLE 1=PULSE 2=FINAL_P 3=FINAL_S)
;   0xFF903B            at_fine_timer  (uint8_t: 10 ms countdown)
;   0xFF903C            at_best_swr    (uint8_t: best settled swr10, 99=none)
;   0xFF903D            at_step_count  (uint8_t: total fine pulses, max 40)
;   0xFF903E            at_rev_flags   (uint8_t: bit0=reversed, bits7..1=rev_steps)
;   0xFF903F            at_flat_cnt    (uint8_t: consecutive equal-SWR samples)

	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/rx_guards.inc"
	.include "include/sub_text_line.inc"
	.include "include/swr_math.inc"
	.section .text
	.align 2

	.equ AT_SETTLE_TICKS, 8
	.equ AT_PULSE_LOW_BAND_TICKS, 2
	.equ AT_PULSE_HIGH_BAND_TICKS, 4
	.equ AT_MAX_FINE_STEPS, 40
	.equ AT_MAX_REV_STEPS, 6

	.global at_calc_swr10
	.global _at_f_chord
	.global _at_seq_step
	.global _at_toast_overlay
	.global _at_menu_ops
	.global atas_menu_desc

; ---------------------------------------------------------------------------
; Helper: at_reset_fine
;   Clears fine-tune sub-FSM scratch bytes. Clobbers: r0l.
; ---------------------------------------------------------------------------
at_reset_fine:
	sub.b	r0l, r0l
	mov.b	r0l, @at_fine_phase:24
	mov.b	r0l, @at_fine_timer:24
	mov.b	r0l, @at_step_count:24
	mov.b	r0l, @at_rev_flags:24
	mov.b	r0l, @at_flat_cnt:24
	mov.b	#99, r0l
	mov.b	r0l, @at_best_swr:24
	rts

; ---------------------------------------------------------------------------
; Helper: at_ensure_loaded
;   Loads persisted preset index from FRAM 0x5B60..0x5B61 on cold boot.
;   Preserves: er2, er4-er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
at_ensure_loaded:
	mov.w	@at_ram_magic:24, r0
	cmp.w	#0x4154, r0		; 'AT'
	beq	.Lel_done:16

	mov.l	er2, @-er7
	sub.l	#4, er7			; 2 B stack scratch buffer
	mov.w	#0x5b60, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#0xa7, r0l
	bne	.Lel_default:16
	mov.b	@(1:16, er7), r0l
	cmp.b	#5, r0l
	blo	.Lel_store:16
.Lel_default:
	sub.b	r0l, r0l		; default preset 0 (<= 1.5:1)
.Lel_store:
	mov.b	r0l, @at_target_idx:24
	add.l	#4, er7
	mov.l	@er7+, er2

	sub.b	r0l, r0l
	mov.b	r0l, @at_toast_ticks:24
	jsr	@at_reset_fine:24
	mov.w	#0x4154, r0
	mov.w	r0, @at_ram_magic:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: at_calc_swr10
;   Computes swr10 = clamp(10 * (fwd + rev) / (fwd - rev), 10, 99) via shared
;   include/swr_math.inc.
;   Output: r0l = floor (10..99), r0h = ceiling (10..99), or 0xff/0xff below
;           the forward-power floor. Clobbers: er0, er1 (preserves er2..er6).
; ---------------------------------------------------------------------------
at_calc_swr10:
	mov.l	er2, @-er7
	mov.b	@adc_fwd_power_raw:24, r0l
	mov.b	@tx_rev_power_cal:24, r1l
	bsr	at_swr_corrected:16
	mov.l	@er7+, er2
	rts

	SWR_DEFINE_CORRECTED at_swr_corrected, at_swr_ratio_10
	SWR_DEFINE_RATIO_10 at_swr_ratio_10

; ---------------------------------------------------------------------------
; key-bus f_chord[9] (0x40224): _at_f_chord ([F] + [V/M])
;   Cycles ATAS SWR target preset (0..4), persists to FRAM 0x5B60..0x5B61,
;   triggers 1.5 s banner, and beeps confirmation.
;   Output: r0l = 1 (consumed) or 0 (fall through to stock).
; ---------------------------------------------------------------------------
_at_f_chord:
	mov.b	@menu_tuner_select:24, r0l
	and.b	#7, r0l
	cmp.b	#2, r0l			; 16-15 = ATAS
	bne	.Lfc_pass:16

	; Only act on normal RX operating screen (idle RX, no popups/menus/TX).
	RX_GUARD_CALL_PRESERVE_ER23 at_f_chord_guards, at_rx_guard_walk
	beq	.Lfc_pass:16

	mov.l	er2, @-er7
	mov.l	er3, @-er7
	jsr	@at_ensure_loaded:24

	mov.b	@at_target_idx:24, r0l
	inc.b	r0l
	cmp.b	#5, r0l
	blo	.Lfc_wrap_ok:16
	sub.b	r0l, r0l
.Lfc_wrap_ok:
	mov.b	r0l, @at_target_idx:24

	; Persist 2 B [0xA7, target_idx] to FRAM 0x5B60
	bsr	at_save_fram:16

	mov.b	#35, r0l		; ~1.75 s live banner (~20 Hz payload frames)
	mov.b	r0l, @at_toast_ticks:24
	jsr	@beep_key_click:24

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.b	#1, r0l
	rts

.Lfc_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x022f4e, jsr): _at_toast_overlay
;   Wraps 2nd panel_format_function_label call (slot 1 = [B]) in
;   panel_build_operating_payload. After stock returns, er2 = payload + 112.
;   While at_toast_ticks > 0, writes 15-char ATAS target banner into
;   op_sub_text_line (payload + 41..55) and sets op_sub_freq_flags bit 0.
; ---------------------------------------------------------------------------
_at_toast_overlay:
	jsr	@panel_format_function_label:24

	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	jsr	@at_ensure_loaded:24

	mov.b	@at_toast_ticks:24, r0l
	cmp.b	#0, r0l
	beq	.Lto_done:16
	dec.b	r0l
	mov.b	r0l, @at_toast_ticks:24

	; er2 = payload base (current er2 - 112)
	sub.l	#112, er2
	bsr	at_sub_text_line_init:16	; enables bit 0, returns er3 = er2 + 41

	; er1 = &at_banner_table[target_idx * 15]
	sub.l	er0, er0
	mov.b	@at_target_idx:24, r0l
	cmp.b	#5, r0l
	blo	.Lto_idx_ok:16
	sub.b	r0l, r0l
.Lto_idx_ok:
	mov.b	#15, r1l
	mulxu.b	r1l, r0
	mov.l	#at_banner_table, er1
	add.l	er0, er1

	mov.b	#15, r0h
.Lto_copy:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lto_copy:16

.Lto_done:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x01df50, jsr): _at_seq_step
;   Called on every 10 ms tick inside atas_tuner_task AFTER stock
;   atas_overcurrent_check (0x01dfa4) has already run.
;   Delegates States 0-3, 5, 7, 8, and 9-15 (manual UP/DOWN) directly to
;   stock atas_sequencer_step (0x01e042). Enhances States 4 and 6.
; ---------------------------------------------------------------------------
_at_seq_step:
	jsr	@at_ensure_loaded:24

	mov.b	@atas_seq_state:24, r0l
	cmp.b	#4, r0l
	beq	.Lss_active:16
	cmp.b	#6, r0l
	beq	.Lss_active:16

	jsr	@at_reset_fine:24
	jmp	@atas_sequencer_step:24

.Lss_active:
	; Stock safety check for States 4 and 6: PLL unlock or TX drop -> abort
	mov.b	@swr_display_flags:24, r1l
	and.b	#0x40, r1l
	bne	.Lss_abort:16
	mov.b	@tx_rx_seq_state:24, r1l
	cmp.b	#3, r1l
	bne	.Lss_abort:16

	cmp.b	#4, r0l
	bne	.Lss_state6:16

; --- State 4: Enhanced Coarse Search ---
	; Cap per-direction timeout at 4500 ticks (45 s) instead of 60 s
	mov.w	@atas_delay_timer:24, r0
	cmp.w	#4500, r0
	bls	.Ls4_swr:8
	mov.w	#4500, r0
	mov.w	r0, @atas_delay_timer:24

.Ls4_swr:
	jsr	@at_calc_swr10:24	; r0l = swr10 (10..99)
	cmp.b	#28, r0l		; < 28 => <= 2.7:1 coarse capture
	bhs	.Ls4_timer:8

	; Captured valley! Brake motor immediately and enter pulsed State 6.
	jsr	@atas_motor_stop_voltage:24
	jsr	@at_reset_fine:24
	mov.b	#AT_SETTLE_TICKS, r0l	; coast+ADC settle
	mov.b	r0l, @at_fine_timer:24
	mov.b	#6, r0l
	mov.b	r0l, @atas_seq_state:24
	rts

.Ls4_timer:
	mov.w	@atas_delay_timer:24, r0
	cmp.w	#0, r0
	beq	.Ls4_expired:8
	dec.w	#1, r0
	mov.w	r0, @atas_delay_timer:24
	bne	.Lss_ret:8

.Ls4_expired:
	jsr	@atas_motor_stop_voltage:24
	mov.b	@atas_active_and_tx_flags:24, r0l
	btst	#2, r0l
	bne	.Lss_abort:16		; already flipped direction once -> error

	; Flip direction once, persist, and enter stock State 5 (1 s pause)
	mov.b	@atas_persisted_flags:24, r0l
	xor.b	#0x80, r0l
	mov.b	r0l, @atas_persisted_flags:24
	jsr	@fram_save_setting_17c:24
	mov.b	@atas_active_and_tx_flags:24, r0l
	or.b	#0x04, r0l
	mov.b	r0l, @atas_active_and_tx_flags:24
	mov.b	#5, r0l
	mov.b	r0l, @atas_seq_state:24
	mov.w	#100, r0
	mov.w	r0, @atas_delay_timer:24
.Lss_ret:
	rts

.Lss_abort:
	jsr	@at_reset_fine:24
	jmp	@atas_abort_error:24

; --- State 6: Pulsed Fine-Tune + Configurable SWR Target + 1-Tap Step-Back ---
.Lss_state6:
	mov.b	@at_fine_phase:24, r0l
	cmp.b	#1, r0l
	beq	.Ls6_phase_pulse:8
	cmp.b	#2, r0l
	beq	.Ls6_phase_final_pulse:16
	cmp.b	#3, r0l
	beq	.Ls6_phase_final_settle:16
	bra	.Ls6_phase_settle:16

.Ls6_phase_pulse:
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#0, r0l
	beq	.Ls6_pp_stop:8
	dec.b	r0l
	mov.b	r0l, @at_fine_timer:24
	bne	.Lss_ret:16
.Ls6_pp_stop:
	jsr	@atas_motor_stop_voltage:24
	mov.b	@at_step_count:24, r0l
	inc.b	r0l
	mov.b	r0l, @at_step_count:24
	sub.b	r0l, r0l
	mov.b	r0l, @at_fine_phase:24	; PHASE_SETTLE
	mov.b	#AT_SETTLE_TICKS, r0l
	mov.b	r0l, @at_fine_timer:24
	rts

.Ls6_phase_final_pulse:
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#0, r0l
	beq	.Ls6_fp_stop:8
	dec.b	r0l
	mov.b	r0l, @at_fine_timer:24
	bne	.Lss_ret:16
.Ls6_fp_stop:
	jsr	@atas_motor_stop_voltage:24
	mov.b	#3, r0l
	mov.b	r0l, @at_fine_phase:24	; PHASE_FINAL_SETTLE
	mov.b	#AT_SETTLE_TICKS, r0l
	mov.b	r0l, @at_fine_timer:24
	rts

.Ls6_phase_final_settle:
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#0, r0l
	beq	.Ls6_complete:16
	dec.b	r0l
	mov.b	r0l, @at_fine_timer:24
	bne	.Lss_ret:16
	bra	.Ls6_complete:16

.Ls6_phase_settle:
	mov.b	@at_fine_timer:24, r0l
	cmp.b	#0, r0l
	beq	.Ls6_settled:8
	dec.b	r0l
	mov.b	r0l, @at_fine_timer:24
	bne	.Lss_ret:16

.Ls6_settled:
	; Sample only after the motor has stopped and the settle timer expired.
	mov.l	er2, @-er7
	jsr	@at_settled_sample:24
	cmp.b	#0xff, r0l
	beq	.Ls6_pop_abort:8
	mov.b	r0l, r2l		; r2l = settled swr10

	; Compute band-aware pulse_ticks -> r2h (2 = 20 ms < 10 MHz, 4 = 40 ms >= 10 MHz)
	mov.l	@atas_target_freq_hz:24, er0
	cmp.l	#10000000, er0
	blo	.Ls6_low_band:8
	mov.b	#AT_PULSE_HIGH_BAND_TICKS, r2h
	bra	.Ls6_check_target:8
.Ls6_low_band:
	mov.b	#AT_PULSE_LOW_BAND_TICKS, r2h

.Ls6_check_target:
	; at_settled_sample returned the preset limit in r1l (0 = MIN).
	cmp.b	r1l, r2l
	bls	.Ls6_pop_complete:16

	mov.b	@at_step_count:24, r0l
	cmp.b	#AT_MAX_FINE_STEPS, r0l
	blo	.Ls6_check_first:8
	; No target match or confirmed MIN dip. Keep same-frequency retry available.
.Ls6_pop_abort:
	mov.l	@er7+, er2
	bra	.Lss_abort:16

.Ls6_check_first:
	mov.b	@at_best_swr:24, r0l
	cmp.b	#99, r0l
	bne	.Ls6_walk:8
	; First settled sample after braking from coarse capture
	mov.b	r2l, @at_best_swr:24
	sub.b	r0l, r0l
	mov.b	r0l, @at_flat_cnt:24
	bra	.Ls6_fire_pulse:16

.Ls6_walk:
	mov.b	@at_rev_flags:24, r1l
	btst	#0, r1l
	bne	.Ls6_reversed:16

	; Forward walk: compare swr10 (r2l) vs best_swr (r0l)
	cmp.b	r0l, r2l
	blo	.Ls6_fwd_better:8
	beq	.Ls6_fwd_flat:16

	; swr10 > best_swr: passed the null! Flip direction, save rev_prev in at_flat_cnt, & step back.
	mov.b	@atas_persisted_flags:24, r0l
	xor.b	#0x80, r0l
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	r2l, @at_flat_cnt:24
	mov.b	#1, r0l
	mov.b	r0l, @at_rev_flags:24
	bra	.Ls6_fire_pulse:16

.Ls6_fwd_better:
	mov.b	r2l, @at_best_swr:24
	sub.b	r0l, r0l
	mov.b	r0l, @at_flat_cnt:24
	bra	.Ls6_fire_pulse:16

.Ls6_fwd_flat:
	mov.b	@at_flat_cnt:24, r0l
	inc.b	r0l
	mov.b	r0l, @at_flat_cnt:24
	cmp.b	#2, r0l
	blo	.Ls6_fire_pulse:16
	cmp.b	#13, r2l
	bls	.Ls6_pop_complete:16
	bra	.Ls6_fire_pulse:16

.Ls6_reversed:
	; Reversed walk back into dip: r0l = best_swr, r1l = rev_flags, r2l = swr10,
	; at_flat_cnt = previous reverse swr10 (rev_prev).
	cmp.b	r0l, r2l
	blo	.Ls6_rev_better:16
	beq	.Ls6_pop_complete:16

	; If still improving or flat (swr10 <= rev_prev, e.g. gear backlash dead-band),
	; allow bounded retries in the same reverse direction!
	mov.b	@at_flat_cnt:24, r0h
	cmp.b	r0h, r2l
	bhi	.Ls6_rev_past:16
	mov.b	r1l, r0h
	shlr.b	r0h			; rev_steps = rev_flags >> 1
	cmp.b	#AT_MAX_REV_STEPS, r0h
	bhs	.Ls6_pop_complete:16
	mov.b	r2l, @at_flat_cnt:24
	add.b	#2, r1l
	mov.b	r1l, @at_rev_flags:24
	bra	.Ls6_fire_pulse:16

.Ls6_rev_past:
	; Reverse trend stopped improving: if we had already walked in (rev_steps > 0)
	; and climbed past best_swr + 1, fire a single 1-tick micro-nudge back.
	mov.b	r1l, r0h
	shlr.b	r0h
	cmp.b	#0, r0h
	beq	.Ls6_pop_complete:16
	inc.b	r0l
	cmp.b	r0l, r2l
	bls	.Ls6_pop_complete:16
	mov.b	@atas_persisted_flags:24, r0l
	xor.b	#0x80, r0l
	mov.b	r0l, @atas_persisted_flags:24
	mov.l	@er7+, er2
	jsr	@atas_motor_start:24
	mov.b	#2, r0l
	mov.b	r0l, @at_fine_phase:24	; PHASE_FINAL_PULSE
	mov.b	#1, r0l			; 10 ms micro-nudge
	mov.b	r0l, @at_fine_timer:24
	rts

.Ls6_rev_better:
	mov.b	r2l, @at_best_swr:24
	mov.b	r2l, @at_flat_cnt:24
	mov.b	r1l, r0l
	shlr.b	r0l			; rev_steps = rev_flags >> 1
	cmp.b	#AT_MAX_REV_STEPS, r0l
	bhs	.Ls6_pop_complete:16
	add.b	#2, r1l
	mov.b	r1l, @at_rev_flags:24

.Ls6_fire_pulse:
	mov.b	r2h, @at_fine_timer:24
	mov.l	@er7+, er2
	jsr	@atas_motor_start:24
	mov.b	#1, r0l
	mov.b	r0l, @at_fine_phase:24	; PHASE_PULSE
	rts

.Ls6_pop_complete:
	mov.l	@er7+, er2
.Ls6_complete:
	; All exits, including reverse exhaustion and the final nudge, must
	; match NOW. No tone, saved frequency or valid bit before this gate.
	jsr	@at_settled_sample:24
	cmp.b	#0, r1l
	bne	.Ls6_limit:8
	; MIN must recover the observed dip to within one tenth, never
	; exceeding 2.3:1 even if the historical minimum was worse.
	mov.b	@at_best_swr:24, r1l
	cmp.b	#99, r1l
	bhs	.Lss_abort:16
	inc.b	r1l
	cmp.b	#23, r0l
	bhi	.Lss_abort:16
.Ls6_limit:
	cmp.b	r1l, r0l		; 0xff (low forward power) also fails
	bhi	.Lss_abort:16
	jsr	@beep_atas_complete_tone:24
	jsr	@atas_save_tuned_freq:24
	mov.b	@atas_persisted_flags:24, r0l
	or.b	#0x40, r0l
	mov.b	r0l, @atas_persisted_flags:24
	jsr	@fram_save_setting_17c:24
	jsr	@atas_motor_stop_voltage:24
	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0xcf, r0l
	mov.b	r0l, @atas_active_and_tx_flags:24
	mov.b	#8, r0l
	mov.b	r0l, @atas_seq_state:24
	mov.w	#100, r0
	mov.w	r0, @atas_delay_timer:24
	jsr	@at_reset_fine:24
	rts

; ---------------------------------------------------------------------------
; Return the current SWR ceiling (r0l) and selected limit (r1l, 0 = MIN).
; at_calc_swr10 returns ceiling in r0h (preserving 99 and 0xff invalid).
at_settled_sample:
	jsr	@at_calc_swr10:24
	mov.b	r0h, r0l
	sub.l	er1, er1
	mov.b	@at_target_idx:24, r1l
	cmp.b	#5, r1l
	blo	.Lsample_index:8
	mov.b	#0xff, r0l		; invalid preset cannot authorize a save
	sub.b	r1l, r1l
	rts
.Lsample_index:
	add.l	#at_target_table, er1
	mov.b	@er1, r1l
	rts

	SUB_TEXT_LINE_DEFINE_INIT at_sub_text_line_init
	RX_GUARD_DEFINE_WALKER at_rx_guard_walk

; ---------------------------------------------------------------------------
; Helper: at_save_fram
;   Persists [0xA7, @at_target_idx] to FRAM 0x5B60..0x5B61.
;   Preserves: er2, er4-er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
at_save_fram:
	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.b	#0xa7, r0l
	mov.b	r0l, @er7
	mov.b	@at_target_idx:24, r0l
	mov.b	r0l, @(1:16, er7)
	mov.w	#0x5b60, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; menu-bus slot 0 (Menu 19-01 / CAT EX1901): _at_menu_ops
;   In:  r0l = op (MB_OP_GET=0, MB_OP_SET=1, MB_OP_COMMIT=2), r0h = val
;   Out: r0l = current target preset (0..4). Preserves ER4..ER6.
; ---------------------------------------------------------------------------
_at_menu_ops:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	jsr	@at_ensure_loaded:24
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lmo_get:8
	bsr	at_save_fram:16
	bra	.Lmo_get:8
.Lmo_set:
	cmp.b	#5, r0h
	bhs	.Lmo_get:8
	mov.b	r0h, @at_target_idx:24
.Lmo_get:
	mov.b	@at_target_idx:24, r0l
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Read-only preset tables (.rodata so verify-patches skips disassembling data)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC atas_menu_desc, MB_KIND_ENUM, 0, 0, 4, 1, at_menu_labels, _at_menu_ops, "ATAS TARGET    "

	.align 2
at_menu_labels:
	.ascii	"<=1.5     "
	.ascii	"<=1.8     "
	.ascii	"<=2.0     "
	.ascii	"MIN DIP   "
	.ascii	"<=1.3     "

	.align 2
at_f_chord_guards:
	RX_GUARD_ENTRY wait_display_flags, 0x80
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf0
	RX_GUARD_END
	.align 2
at_target_table:
	.byte	15, 18, 20, 0, 13

at_banner_table:
	.ascii	"ATAS SWR<=1.5  "
	.ascii	"ATAS SWR<=1.8  "
	.ascii	"ATAS SWR<=2.0  "
	.ascii	"ATAS: MIN DIP  "
	.ascii	"ATAS SWR<=1.3  "
