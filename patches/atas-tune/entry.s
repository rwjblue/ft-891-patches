; FT-891 MAIN 01-10: Smart ATAS-120A Tuning (patches/atas-tune).
;
; Solves ATAS-120A 40 m overshoot, premature jitter-induced false reversals,
; and forced 60-second retract recalibrations:
;   - Wider coarse capture in State 4 (< 2.8:1 instead of stock < 2.1:1),
;     catching narrow 40 m nulls and marginal ~2.2:1 mobile ground planes.
;   - Immediate brake (0x60 stop voltage) upon coarse capture, followed by
;     100 ms coast+ADC settle with 2-tick settled jitter averaging and
;     adaptive band-aware pulses (60/80 ms approach above 2.2:1; 40/50 ms
;     fine steps near resonance on < 10 MHz / >= 10 MHz), reversal hysteresis,
;     bounded deadband/up-slope recovery, and a 30 ms final micro-nudge.
;   - Preserves atas_persisted_flags bit 6 (0x40, tuned-valid) and restores
;     the pre-State-6 direction bit (bit 7) on State 6 non-convergence so
;     back-to-back tunes and band changes do not trigger 60 s recalibrations.
;     True RF/hardware faults (overcurrent, PLL unlock, TX drop, low forward
;     power, State 4 coarse exhaustion) still abort via atas_abort_error.
;   - Configurable SWR stop target via Menu 19-01 / CAT EX1901, persisted in
;     2 B FRAM (0x5B60..0x5B61, magic 0xA8; migrates legacy 0xA7 records):
;       0 = <= 1.3:1
;       1 = <= 1.5:1 (default)
;       2 = <= 1.8:1
;       3 = <= 2.0:1
;       4 = MIN DIP
;   - Caps per-direction coarse search timeout to 45 s (4500 x 10 ms).
;   - Leaves atas_overcurrent_check (0x01dfa4), 10 W TX cap (0x02bd4c),
;     State 8 cooldown, and manual UP/DOWN (States 9-15) 100% stock.
;
; Scratch RAM (0xFF9036..0xFF903F, 10 B):
;   0xFF9036..0xFF9037  at_ram_magic   (uint16_t: 0x4154 'AT' cold-boot guard)
;   0xFF9038            at_target_idx  (uint8_t: 0..4 preset index)
;   0xFF9039            at_sample_prev (uint8_t: penultimate settle sample, 0=none)
;   0xFF903A            at_fine_phase  (uint8_t: 0=SETTLE 1=PULSE 2=FINAL_P 3=FINAL_S)
;   0xFF903B            at_fine_timer  (uint8_t: 10 ms countdown)
;   0xFF903C            at_best_swr    (uint8_t: best settled swr10, 99=none)
;   0xFF903D            at_step_count  (uint8_t: total fine pulses, max 60)
;   0xFF903E            at_rev_flags   (uint8_t: bit0=in_rev, bit1=dir_flipped,
;                                       bit2=re_searched, bits7..3=rev_steps)
;   0xFF903F            at_flat_cnt    (uint8_t: fwd low4=flat high4=worse; rev=rev_prev)

	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/swr_math.inc"
	.section .text
	.align 2

	.equ AT_FRAM_MAGIC, 0xa8
	.equ AT_FRAM_LEGACY_MAGIC, 0xa7
	.equ AT_PRESET_COUNT, 5
	.equ AT_DEFAULT_PRESET, 1
	.equ AT_SETTLE_TICKS, 10
	.equ AT_APPROACH_SWR10, 22
	.equ AT_APPROACH_LOW_BAND_TICKS, 6
	.equ AT_APPROACH_HIGH_BAND_TICKS, 8
	.equ AT_PULSE_LOW_BAND_TICKS, 4
	.equ AT_PULSE_HIGH_BAND_TICKS, 5
	.equ AT_FINAL_NUDGE_TICKS, 3
	.equ AT_MAX_FINE_STEPS, 60
	.equ AT_MAX_REV_STEPS, 10
	.equ AT_SKIRT_HYST_SWR10, 20
	.equ AT_MIN_DIP_MAX_SWR10, 23

	.global at_calc_swr10
	.global _at_seq_step
	.global _at_menu_ops
	.global atas_menu_desc

; ---------------------------------------------------------------------------
; Helper: at_reset_fine
;   Clears fine-tune sub-FSM scratch bytes. Clobbers: r0l.
; ---------------------------------------------------------------------------
at_reset_fine:
	sub.b	r0l, r0l
	mov.b	r0l, @at_sample_prev:24
	mov.b	r0l, @at_fine_phase:24
	mov.b	r0l, @at_fine_timer:24
	mov.b	r0l, @at_step_count:24
	mov.b	r0l, @at_rev_flags:24
	mov.b	r0l, @at_flat_cnt:24
	mov.b	#99, r0l
	mov.b	r0l, @at_best_swr:24
	rts

; ---------------------------------------------------------------------------
; Helper: at_restore_dir
;   Restores pre-State-6 direction bit (atas_persisted_flags bit 7) if
;   State 6 flipped it an odd number of times (at_rev_flags bit 1).
;   Clobbers: r0l.
; ---------------------------------------------------------------------------
at_restore_dir:
	mov.b	@at_rev_flags:24, r0l
	btst	#1, r0l
	beq	.Lrd_done:8
	mov.b	@atas_persisted_flags:24, r0l
	xor.b	#0x80, r0l
	mov.b	r0l, @atas_persisted_flags:24
.Lrd_done:
	rts

; ---------------------------------------------------------------------------
; Helper: at_ensure_loaded
;   Loads persisted preset index from FRAM 0x5B60..0x5B61 on cold boot.
;   Migrates legacy 0xA7 records (old 0..4 -> (old + 1) % 5).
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

	mov.b	@er7, r0h		; FRAM magic
	mov.b	@(1:16, er7), r0l	; stored preset index
	cmp.b	#AT_PRESET_COUNT, r0l
	bhs	.Lel_default:16
	cmp.b	#AT_FRAM_MAGIC, r0h
	beq	.Lel_store:16
	cmp.b	#AT_FRAM_LEGACY_MAGIC, r0h
	bne	.Lel_default:16
	; Legacy 0xA7 order (<=1.5, <=1.8, <=2.0, MIN DIP, <=1.3) ->
	; v0.5.0 monotonic order (<=1.3, <=1.5, <=1.8, <=2.0, MIN DIP).
	inc.b	r0l
	cmp.b	#AT_PRESET_COUNT, r0l
	blo	.Lel_store:16
	sub.b	r0l, r0l
	bra	.Lel_store:16
.Lel_default:
	mov.b	#AT_DEFAULT_PRESET, r0l	; default preset 1 (<= 1.5:1)
.Lel_store:
	mov.b	r0l, @at_target_idx:24
	add.l	#4, er7
	mov.l	@er7+, er2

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
	mov.b	#AT_SETTLE_TICKS, r0l	; 100 ms coast+ADC settle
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

; Hard fault abort: clears atas_persisted_flags bit 6 (tuned-valid) via stock
; atas_abort_error after restoring any speculative State 6 direction flip.
.Lss_abort:
	bsr	at_restore_dir:16
	jsr	@at_reset_fine:24
	jmp	@atas_abort_error:24

; State 6 soft-fail: fine-tune could not meet target with valid RF power.
; Stops motor, drops TX, beeps error, restores pre-State-6 bit 7, and enters
; State 8 cooldown WITHOUT clearing bit 6 (0x40). When bit 6 is set, writes
; an unmatchable odd-Hz position marker (target_freq_hz ^ 1) via
; atas_save_tuned_freq so returning to either the previous frequency or
; target_freq_hz still tunes (and picks the right physical direction) instead
; of short-circuiting stock State 0's already-tuned check.
.Lss_soft_fail:
	bsr	at_restore_dir:16
	mov.b	@atas_persisted_flags:24, r0l
	btst	#6, r0l
	beq	.Lsf_beep:8
	mov.b	@atas_target_freq_hz+3:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @atas_target_freq_hz+3:24
	jsr	@atas_save_tuned_freq:24
	mov.b	@atas_target_freq_hz+3:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @atas_target_freq_hz+3:24
.Lsf_beep:
	jsr	@beep_error_tone:24
	bra	.Ls6_exit_state8:16

; --- State 6: Adaptive Pulsed Fine-Tune + Hysteresis + Soft-Fail ---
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
	mov.b	r0l, @at_sample_prev:24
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
	beq	.Ls6_settled:8
	cmp.b	#1, r0l
	bne	.Lss_ret:16
	; Penultimate settle tick (10 ms before decision): capture first
	; settled reading for 2-tick jitter smoothing.
	jsr	@at_settled_sample:24
	mov.b	r0l, @at_sample_prev:24
	rts

.Ls6_settled:
	; Sample only after the motor has stopped and the settle timer expired.
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	jsr	@at_settled_sample:24	; r0l = current swr10 (or 0xff), r1l = target
	mov.b	@at_sample_prev:24, r0h
	sub.b	r1h, r1h
	mov.b	r1h, @at_sample_prev:24
	cmp.b	#0xff, r0l
	beq	.Ls6_pop_abort:16
	cmp.b	#0xff, r0h
	beq	.Ls6_pop_abort:16

	mov.b	r1l, r3l		; r3l = target limit (0 = MIN DIP)
	mov.b	r0l, r3h		; r3h = raw current settled swr10
	mov.b	r0l, r2l		; r2l = filtered swr10
	cmp.b	#0, r0h
	beq	.Ls6_band:8
	add.b	r0h, r2l		; max 99 + 99 = 198 (no 8-bit carry)
	shlr.b	r2l

.Ls6_band:
	; Fine pulse width -> r2h (40 ms on < 10 MHz, 50 ms on >= 10 MHz)
	mov.l	@atas_target_freq_hz:24, er0
	cmp.l	#10000000, er0
	blo	.Ls6_low_band:8
	mov.b	#AT_PULSE_HIGH_BAND_TICKS, r2h
	bra	.Ls6_check_target:8
.Ls6_low_band:
	mov.b	#AT_PULSE_LOW_BAND_TICKS, r2h

.Ls6_check_target:
	; Numeric presets require the raw current settled reading <= limit.
	cmp.b	#0, r3l
	beq	.Ls6_check_budget:8
	cmp.b	r3l, r3h
	bls	.Ls6_pop_complete:16

.Ls6_check_budget:
	mov.b	@at_step_count:24, r0l
	cmp.b	#AT_MAX_FINE_STEPS, r0l
	blo	.Ls6_check_first:8
	; Fine-step budget exhausted with valid RF -> soft-fail (preserve bit 6).
.Ls6_pop_soft_fail:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	bra	.Lss_soft_fail:16

.Ls6_pop_abort:
	mov.l	@er7+, er3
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
	bra	.Ls6_fire_fwd:16

.Ls6_walk:
	mov.b	@at_rev_flags:24, r1l
	btst	#0, r1l
	bne	.Ls6_reversed:16

	; Forward walk: compare filtered swr10 (r2l) vs best_swr (r0l)
	cmp.b	r0l, r2l
	blo	.Ls6_fwd_better:8
	beq	.Ls6_fwd_flat:16

	; Worsening sample (filtered > best_swr): clear flat nibble, bump worse nibble.
	mov.b	@at_flat_cnt:24, r0h
	and.b	#0xf0, r0h
	cmp.b	#0xf0, r0h
	bhs	.Ls6_fwd_hyst:8
	add.b	#0x10, r0h
.Ls6_fwd_hyst:
	mov.b	r0h, @at_flat_cnt:24
	cmp.b	#0x20, r0h		; 2 consecutive worsening samples -> reverse
	bhs	.Ls6_start_rev:8

	; Single worsening sample: only reverse immediately when already near
	; resonance (best_swr <= 2.0:1) AND jump is >= +0.2. On the noisier
	; > 2.0:1 skirt (where 5 W ADC + rev_scale maps 1 LSB to 0.2-0.3 SWR),
	; always require 2 consecutive worsening steps before reversing.
	cmp.b	#AT_SKIRT_HYST_SWR10, r0l
	bhi	.Ls6_fire_fine:16
	mov.b	r0l, r1h
	add.b	#2, r1h
	cmp.b	r1h, r2l
	bhs	.Ls6_start_rev:8
	bra	.Ls6_fire_fine:16	; take one fine probe step before reversing

.Ls6_start_rev:
	; Confirmed overshoot: flip direction, toggle dir_flipped (bit 1),
	; latch in_rev (bit 0), reset rev_steps, save rev_prev in at_flat_cnt.
	mov.b	@atas_persisted_flags:24, r0l
	xor.b	#0x80, r0l
	mov.b	r0l, @atas_persisted_flags:24
	mov.b	r2l, @at_flat_cnt:24
	and.b	#0x06, r1l		; preserve dir_flipped + re_searched
	xor.b	#0x02, r1l		; toggle dir_flipped parity
	or.b	#0x01, r1l		; set in_reverse
	mov.b	r1l, @at_rev_flags:24
	bra	.Ls6_fire_fine:16

.Ls6_fwd_better:
	mov.b	r2l, @at_best_swr:24
	sub.b	r0l, r0l
	mov.b	r0l, @at_flat_cnt:24
	bra	.Ls6_fire_fwd:16

.Ls6_fwd_flat:
	; Equal reading (including motor stiction/deadband): clear worse nibble,
	; increment flat nibble. Only stop early for MIN DIP at a flat <= 1.3:1.
	mov.b	@at_flat_cnt:24, r0h
	and.b	#0x0f, r0h
	cmp.b	#15, r0h
	bhs	.Ls6_fwd_flat_chk:8
	inc.b	r0h
.Ls6_fwd_flat_chk:
	mov.b	r0h, @at_flat_cnt:24
	cmp.b	#2, r0h
	blo	.Ls6_fire_fwd:16
	cmp.b	#0, r3l			; MIN DIP only
	bne	.Ls6_fire_fwd:16
	cmp.b	#13, r3h		; raw current <= 1.3:1
	bls	.Ls6_pop_complete:16
	bra	.Ls6_fire_fwd:16

.Ls6_reversed:
	; Reversed walk: r0l = best_swr, r1l = rev_flags, r2l = filtered,
	; r3l = target (0=MIN), r3h = raw current swr10, at_flat_cnt = rev_prev.
	cmp.b	r0l, r2l
	blo	.Ls6_rev_better:16

	; If MIN DIP already recovered into a valid dip (raw <= best+1 and <= 2.3:1),
	; finish immediately instead of risking jumping out the far side of a narrow dip.
	cmp.b	#0, r3l
	bne	.Ls6_rev_chk_prev:8
	cmp.b	#AT_MIN_DIP_MAX_SWR10, r3h
	bhi	.Ls6_rev_chk_prev:8
	mov.b	r0l, r0h
	inc.b	r0h
	cmp.b	r0h, r3h
	bls	.Ls6_pop_complete:16

.Ls6_rev_chk_prev:
	; Continue bounded reverse while improving or flat across backlash/stiction
	; deadband (filtered <= rev_prev). Never abort early on filtered == best_swr
	; when a numeric target or MIN ceiling is still unmet.
	mov.b	@at_flat_cnt:24, r0h
	cmp.b	r0h, r2l
	bhi	.Ls6_rev_past:16

.Ls6_rev_retry:
	mov.b	r1l, r0h
	shlr.b	r0h
	shlr.b	r0h
	shlr.b	r0h			; rev_steps = rev_flags >> 3
	cmp.b	#AT_MAX_REV_STEPS, r0h
	bhs	.Ls6_pop_complete:16
	mov.b	r2l, @at_flat_cnt:24
	add.b	#8, r1l
	mov.b	r1l, @at_rev_flags:24
	bra	.Ls6_fire_fine:16

.Ls6_rev_past:
	; Reverse trend started climbing up-slope (filtered > rev_prev).
	mov.b	r1l, r0h
	shlr.b	r0h
	shlr.b	r0h
	shlr.b	r0h			; rev_steps = rev_flags >> 3
	cmp.b	#0, r0h
	bne	.Ls6_rev_nudge:8

	; Very first reverse step moved up-slope: if target/MIN dip not yet in
	; reach and we have not recovered once already, flip back to forward walk.
	btst	#2, r1l			; re_searched already?
	bne	.Ls6_pop_complete:16
	cmp.b	#0, r3l
	bne	.Ls6_recover_fwd:8
	cmp.b	#AT_MIN_DIP_MAX_SWR10, r0l
	bls	.Ls6_pop_complete:16
.Ls6_recover_fwd:
	mov.b	@atas_persisted_flags:24, r0l
	xor.b	#0x80, r0l
	mov.b	r0l, @atas_persisted_flags:24
	and.b	#0x02, r1l		; keep dir_flipped, clear in_rev + rev_steps
	xor.b	#0x02, r1l		; toggle dir_flipped parity
	or.b	#0x04, r1l		; latch re_searched = 1
	mov.b	r1l, @at_rev_flags:24
	mov.b	r2l, @at_best_swr:24	; re-anchor baseline for forward descent
	sub.b	r0l, r0l
	mov.b	r0l, @at_flat_cnt:24
	bra	.Ls6_fire_fine:16

.Ls6_rev_nudge:
	; Walked past best_swr on reverse pass: if > best_swr + 1, fire a single
	; 30 ms micro-nudge back into the dip.
	inc.b	r0l
	cmp.b	r0l, r2l
	bls	.Ls6_pop_complete:16
	mov.b	@atas_persisted_flags:24, r0l
	xor.b	#0x80, r0l
	mov.b	r0l, @atas_persisted_flags:24
	xor.b	#0x02, r1l		; toggle dir_flipped parity
	mov.b	r1l, @at_rev_flags:24
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	jsr	@atas_motor_start:24
	mov.b	#2, r0l
	mov.b	r0l, @at_fine_phase:24	; PHASE_FINAL_PULSE
	mov.b	#AT_FINAL_NUDGE_TICKS, r0l
	mov.b	r0l, @at_fine_timer:24
	rts

.Ls6_rev_better:
	mov.b	r2l, @at_best_swr:24
	mov.b	r2l, @at_flat_cnt:24
	mov.b	r1l, r0h
	shlr.b	r0h
	shlr.b	r0h
	shlr.b	r0h
	cmp.b	#AT_MAX_REV_STEPS, r0h
	bhs	.Ls6_pop_complete:16
	add.b	#8, r1l
	mov.b	r1l, @at_rev_flags:24
	bra	.Ls6_fire_fine:8

.Ls6_fire_fwd:
	; Adaptive pulse width: use larger approach pulse while > 2.2:1.
	cmp.b	#AT_APPROACH_SWR10, r2l
	bls	.Ls6_fire_fine:8
	cmp.b	#AT_PULSE_LOW_BAND_TICKS, r2h
	beq	.Ls6_appr_low:8
	mov.b	#AT_APPROACH_HIGH_BAND_TICKS, r2h
	bra	.Ls6_fire_fine:8
.Ls6_appr_low:
	mov.b	#AT_APPROACH_LOW_BAND_TICKS, r2h

.Ls6_fire_fine:
	mov.b	r2h, @at_fine_timer:24
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	jsr	@atas_motor_start:24
	mov.b	#1, r0l
	mov.b	r0l, @at_fine_phase:24	; PHASE_PULSE
	rts

.Ls6_pop_complete:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
.Ls6_complete:
	; All exits, including reverse exhaustion and the final nudge, must
	; match NOW. No tone, saved frequency or valid bit before this gate.
	jsr	@at_settled_sample:24
	cmp.b	#0xff, r0l		; low forward power / invalid preset -> hard abort
	beq	.Lss_abort:16
	cmp.b	#0, r1l
	bne	.Ls6_limit:8
	; MIN must recover the observed dip to within one tenth, never
	; exceeding 2.3:1 even if the historical minimum was worse.
	mov.b	@at_best_swr:24, r1l
	cmp.b	#99, r1l
	bhs	.Lss_soft_fail:16
	inc.b	r1l
	cmp.b	#AT_MIN_DIP_MAX_SWR10, r0l
	bhi	.Lss_soft_fail:16
.Ls6_limit:
	cmp.b	r1l, r0l
	bhi	.Lss_soft_fail:16
	jsr	@beep_atas_complete_tone:24
	jsr	@atas_save_tuned_freq:24
	mov.b	@atas_persisted_flags:24, r0l
	or.b	#0x40, r0l
	mov.b	r0l, @atas_persisted_flags:24
.Ls6_exit_state8:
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
	cmp.b	#AT_PRESET_COUNT, r1l
	blo	.Lsample_index:8
	mov.b	#0xff, r0l		; invalid preset cannot authorize a save
	sub.b	r1l, r1l
	rts
.Lsample_index:
	add.l	#at_target_table, er1
	mov.b	@er1, r1l
	rts

; ---------------------------------------------------------------------------
; Helper: at_save_fram
;   Persists [0xA8, @at_target_idx] to FRAM 0x5B60..0x5B61.
;   Preserves: er2, er4-er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
at_save_fram:
	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.b	#AT_FRAM_MAGIC, r0l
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
	cmp.b	#AT_PRESET_COUNT, r0h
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
	MENU_BUS_DESC atas_menu_desc, MB_KIND_ENUM, AT_DEFAULT_PRESET, 0, 4, 1, at_menu_labels, _at_menu_ops, "ATAS TARGET    "

	.align 2
at_menu_labels:
	.ascii	"<=1.3     "
	.ascii	"<=1.5     "
	.ascii	"<=1.8     "
	.ascii	"<=2.0     "
	.ascii	"MIN DIP   "

	.align 2
at_target_table:
	.byte	13, 15, 18, 20, 0
