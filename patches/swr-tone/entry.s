; FT-891 MAIN 01-10: Optional Local SWR Audio Tone (patches/swr-tone).
;
; Shared falling-pitch SWR audio cue (480 Hz at 1.0:1 up to 1040 Hz at 4.0:1+)
; across Quick Tune and SWR Sweep with zero private-RAM coupling and zero stock
; audio DAC or speaker-mute hooks.
;
; Operator behavior:
;   - Opt-in, default OFF on fresh flash (2 B FRAM 0x5B64..0x5B65: [0x53, 0|1]).
;   - Hold [F] + tap [A>M] (key-bus f_chord[8] at 0x40220) in normal RX to
;     toggle ON/OFF, persist FRAM, play key beep, and show a 1.5 s center toast
;     ("SWR TONE" / "ON" or "OFF") via display-bus Slot 3 (0x4430C).
;   - Volume follows stock Menu 05-04 GENERAL BEEP LEVEL across all VFO modes
;     even with MONI = OFF, by setting only sidetone_active_flags bit 5 via
;     stock sidetone_pwm_enable (0x01EA30) and calling stock
;     audio_dac_ch8_beep_moni_vol (0x02C06E).
;   - Stops immediately via stock sidetone_stop (0x01EA62) on any invalid/stale
;     sample, warning, fault, cancel, timeout, pause, TX drop, or competing PTT.
;   - Yields cleanly without stopping TPU3 if a stock tone preempts it.
;
; Scratch RAM (0xFF900C..0xFF9013, 8 B):
;   0xFF900C..0xFF900D  st_ram_magic   (uint16_t: 0x5354 'ST' cold-boot guard)
;   0xFF900E            st_enabled     (uint8_t: 0 = OFF, 1 = ON)
;   0xFF900F            st_toast_ticks (uint8_t: 0..150, 10 ms countdown)
;   0xFF9010            st_state       (uint8_t: 0=IDLE 1=SETTLING 2=PLAYING 3=STOPPING)
;   0xFF9011            st_timer_ms    (uint8_t: ms accumulator for settle / stop)
;   0xFF9012..0xFF9013  st_cur_step    (uint16_t: current slewed TPU3 phase step)

	.h8300sx
	.include "include/rx_guards.inc"
	.include "include/swr_math.inc"
	.include "include/tx_bus_probe.inc"
	.section .text
	.align 2

	.equ ST_FRAM_ADDR, 0x5b64
	.equ ST_FRAM_MAGIC, 0x53
	.equ ST_RAM_MAGIC, 0x5354
	.equ ST_TOAST_TICKS, 150
	.equ ST_SETTLE_MS, 30
	.equ ST_STALE_MS, 150
	.equ ST_STOP_FAILSAFE_MS, 8
	.equ ST_STATE_IDLE, 0
	.equ ST_STATE_SETTLING, 1
	.equ ST_STATE_PLAYING, 2
	.equ ST_STATE_STOPPING, 3
	.equ OP_FLAGS_OFF, 8
	.equ OP_TOAST_OFF, 125

	.global _st_tick
	.global _st_f_chord
	.global _st_toast_frame
	.global st_ensure_loaded
	.global st_save_fram

; ---------------------------------------------------------------------------
; Helper: st_ensure_loaded
;   Lazy-loads persisted enable flag from FRAM 0x5B64..0x5B65 on cold boot.
;   Defaults to OFF (0) when FRAM magic != 0x53 or flag > 1.
;   Preserves: er2, er4-er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
st_ensure_loaded:
	mov.w	@st_ram_magic:24, r0
	cmp.w	#ST_RAM_MAGIC, r0
	beq	.Lel_done:8

	mov.l	er2, @-er7
	sub.l	#4, er7			; 2 B stack buffer (4-byte aligned)
	mov.w	#ST_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#ST_FRAM_MAGIC, r0l
	bne	.Lel_default:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#2, r0l
	blo	.Lel_store:8
.Lel_default:
	sub.b	r0l, r0l		; default OFF on uninitialized/corrupt FRAM
.Lel_store:
	mov.b	r0l, @st_enabled:24
	add.l	#4, er7
	mov.l	@er7+, er2

	sub.b	r0l, r0l
	mov.b	r0l, @st_toast_ticks:24
	bsr	st_reset_idle:16
	mov.w	#ST_RAM_MAGIC, r0
	mov.w	r0, @st_ram_magic:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: st_save_fram
;   Persists [0x53, r0l] to FRAM 0x5B64..0x5B65.
;   Input: r0l = enabled (0 or 1).
;   Preserves: er2, er4-er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
st_save_fram:
	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.b	#ST_FRAM_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	r0l, @(1:16, er7)
	mov.w	#ST_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Helper: st_reset_idle
;   Clears runtime state, timer, and slewed phase step. Clobbers: r0.
; ---------------------------------------------------------------------------
st_reset_idle:
	sub.w	r0, r0
	mov.b	r0l, @st_state:24
	mov.b	r0l, @st_timer_ms:24
	mov.w	r0, @st_cur_step:24
	rts

; ---------------------------------------------------------------------------
; Helper: st_sat_add_timer
;   Adds tick_elapsed_delta to st_timer_ms with uint8 saturation at 255.
;   Output: r0l = updated st_timer_ms. Clobbers: r0.
; ---------------------------------------------------------------------------
st_sat_add_timer:
	mov.b	@st_timer_ms:24, r0l
	mov.b	@tick_elapsed_delta:24, r0h
	add.b	r0h, r0l
	bcc	.Lsat_ok:8
	mov.b	#255, r0l
.Lsat_ok:
	mov.b	r0l, @st_timer_ms:24
	rts

; ---------------------------------------------------------------------------
; Helper: st_stock_tpu3_busy
;   Returns r0l != 0 (Z clear) if any stock TPU3 source/beep/1750 flag is set.
;   Clobbers: r0l.
; ---------------------------------------------------------------------------
st_stock_tpu3_busy:
	mov.b	@sidetone_1750_flags:24, r0l
	and.b	#0xc0, r0l
	bne	.Lstb_ret:8
	mov.b	@sidetone_active_flags:24, r0l
	and.b	#0xdb, r0l
	bne	.Lstb_ret:8
	mov.b	@beep_playback_flags:24, r0l
	and.b	#0x38, r0l
.Lstb_ret:
	rts

; ---------------------------------------------------------------------------
; Helper: st_tpu3_ready_to_start
;   Returns r0l = 1 (Z clear) iff TPU3 is idle for a fresh SWR tone start.
;   Yields to any active stock tone or active hardware release ramp. After
;   our 30 ms settle window, tolerates an un-stepped simulator decay latch
;   (sidetone_env_state == 2 && sidetone_env_step == 45 with all active
;   stock source flags clear) and clears stale bit 7 before starting.
;   Clobbers: r0l.
; ---------------------------------------------------------------------------
st_tpu3_ready_to_start:
	mov.b	@sidetone_1750_flags:24, r0l
	and.b	#0xc0, r0l
	bne	.Ltrs_busy:8
	mov.b	@beep_playback_flags:24, r0l
	and.b	#0x38, r0l
	bne	.Ltrs_busy:8
	mov.b	@sidetone_active_flags:24, r0l
	and.b	#0x5b, r0l
	bne	.Ltrs_busy:8
	mov.b	@sidetone_active_flags:24, r0l
	and.b	#0xa0, r0l
	beq	.Ltrs_ok:8
	; Bit 7 or bit 5 set with no active source: allow only un-stepped decay.
	mov.b	@sidetone_env_state:24, r0l
	cmp.b	#2, r0l
	bne	.Ltrs_busy:8
	mov.b	@sidetone_env_step:24, r0l
	cmp.b	#45, r0l
	bne	.Ltrs_busy:8
	bclr	#7, @sidetone_active_flags:24
.Ltrs_ok:
	mov.b	#1, r0l
	rts
.Ltrs_busy:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: st_query_owner
;   Probes public tx-bus ABI for an actively requesting owner (status == 3).
;   Output: r0l = 1 (Quick Tune), 2 (SWR Sweep), or 0 (none). Clobbers: r0.
; ---------------------------------------------------------------------------
st_query_owner:
	mov.w	@tx_abi:24, r0
	cmp.w	#0x5401, r0
	bne	.Lqo_none:8
	mov.w	#0x0100, r0		; Quick Tune status
	jsr	@tx_call:24
	cmp.b	#3, r0l
	beq	.Lqo_qt:8
	mov.w	@tx_abi+2:24, r0
	cmp.w	#0x5301, r0
	bne	.Lqo_none:8
	mov.w	#0x0200, r0		; SWR Sweep status
	jsr	@tx_call:24
	cmp.b	#3, r0l
	beq	.Lqo_sw:8
.Lqo_none:
	sub.b	r0l, r0l
	rts
.Lqo_qt:
	mov.b	#1, r0l
	rts
.Lqo_sw:
	mov.b	#2, r0l
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x0015CA, jsr): _st_tick
;   Wraps main_task_loop -> af_rf_sql_control_task (0x0295E0), running right
;   after tx_rx_sequencer_task for 0 ms same-pass stop latency.
;   Calls stock first and preserves er0..er6, CCR, and stack.
; ---------------------------------------------------------------------------
_st_tick:
	jsr	@af_rf_sql_control_task:24
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7
	bsr	st_tick_body:16
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; Core foreground tick state machine (called with er0..er6 saved).
; ---------------------------------------------------------------------------
st_tick_body:
	bsr	st_ensure_loaded:16

	; Toast countdown runs on 10 ms pulses even when st_enabled == 0.
	mov.b	@st_toast_ticks:24, r0l
	beq	.Ltoast_done:8
	btst	#7, @wait_display_flags:24
	bne	.Ltoast_clear:8
	mov.b	@tx_rx_seq_state:24, r0h
	bne	.Ltoast_clear:8
	btst	#0, @dial_motion_flags:24
	beq	.Ltoast_done:8
	dec.b	r0l
	bra	.Ltoast_store:8
.Ltoast_clear:
	sub.b	r0l, r0l
.Ltoast_store:
	mov.b	r0l, @st_toast_ticks:24
.Ltoast_done:

	; Service STOPPING release failsafe before checking enable/owner gates.
	mov.b	@st_state:24, r0l
	cmp.b	#ST_STATE_STOPPING, r0l
	bne	.Lnot_stopping:16

	bsr	st_stock_tpu3_busy:16
	bne	.Lstop_yield:16
	btst	#5, @sidetone_active_flags:24
	beq	.Lstop_yield:16
	mov.b	@sidetone_env_state:24, r0l
	cmp.b	#2, r0l
	bne	.Lstop_yield:16

	bsr	st_sat_add_timer:16
	cmp.b	#ST_STOP_FAILSAFE_MS, r0l
	blo	.Ltick_ret:16
	mov.b	@sidetone_env_step:24, r0l
	cmp.b	#45, r0l
	bne	.Ltick_ret:16

	; Un-stepped decay after 8 ms (RadioSim): cleanly silence & restore DAC.
	bclr	#0, @io_tier_3:24
	bclr	#5, @sidetone_active_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @sidetone_env_state:24
	mov.b	r0l, @sidetone_env_step:24
	mov.w	#0x001f, r0
	mov.w	r0, @io_tgrb_3:24
	mov.b	r0l, @sidetone_pwm_sample:24
	jsr	@audio_dac_ch8_beep_moni_vol:24
.Lstop_yield:
	bsr	st_reset_idle:16
.Ltick_ret:
	rts

.Lnot_stopping:
	; If PLAYING and stock preempted or stopped TPU3, yield without stopping it.
	cmp.b	#ST_STATE_PLAYING, r0l
	bne	.Lcheck_gates:8
	bsr	st_stock_tpu3_busy:16
	bne	.Lstop_yield:8
	btst	#5, @sidetone_active_flags:24
	beq	.Lstop_yield:8

.Lcheck_gates:
	mov.b	@st_enabled:24, r0l
	beq	.Lgate_fail:16
	bsr	st_query_owner:16
	mov.b	r0l, r4l		; r4l = owner (1=quick-tune, 2=swr-sweep)
	beq	.Lgate_fail:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Lgate_fail:16
	btst	#7, @wait_display_flags:24
	beq	.Lgate_fail:16
	btst	#2, @io_phdr:24
	beq	.Lgate_fail:16

	mov.l	#st_tx_fault_guards, er2
	bsr	st_rx_guard_walk:16
	beq	.Lgate_fail:16

	mov.b	@tick_elapsed_delta:24, r0l
	cmp.b	#ST_STALE_MS, r0l
	bhs	.Lgate_fail:16

	; Initial 30 ms carrier settle window.
	mov.b	@st_state:24, r0l
	cmp.b	#ST_STATE_IDLE, r0l
	bne	.Lcheck_settling:8
	mov.b	#ST_STATE_SETTLING, r0l
	mov.b	r0l, @st_state:24
	sub.b	r0l, r0l
	mov.b	r0l, @st_timer_ms:24
	sub.w	r0, r0
	mov.w	r0, @st_cur_step:24
	rts

.Lcheck_settling:
	cmp.b	#ST_STATE_SETTLING, r0l
	bne	.Lqualify_swr:8
	bsr	st_sat_add_timer:16
	cmp.b	#ST_SETTLE_MS, r0l
	blo	.Ltick_ret:16
	mov.b	#ST_SETTLE_MS, r0l
	mov.b	r0l, @st_timer_ms:24

.Lqualify_swr:
	bsr	st_lookup_scale:16	; r2l = band Q7 scale; Z set if power_group > 4
	beq	.Lsample_bad:16
	cmp.b	#0, r2l
	beq	.Lsample_bad:16
	cmp.b	#255, r2l
	beq	.Lsample_bad:16

	mov.b	@forward:24, r0l
	cmp.b	#10, r0l
	blo	.Lsample_bad:16
	cmp.b	#255, r0l
	beq	.Lsample_bad:16

	mov.b	@reflected:24, r1l
	cmp.b	#255, r1l
	beq	.Lsample_bad:16

	; SWR Sweep treats reflected == 0 as an unmeasured gap; Quick Tune allows 1.0:1.
	cmp.b	#2, r4l
	bne	.Lchk_overflow:8
	cmp.b	#0, r1l
	beq	.Lsample_bad:16

.Lchk_overflow:
	mov.b	r1l, r3l
	mulxu.b	r2l, r3			; r3 = reflected * scale
	btst	#7, r3h			; reject >= 32768
	bne	.Lsample_bad:16

	mov.b	#1, r2h
	jsr	@swr_sample:24		; r0h = ceiling swr10 (10..99, 0xFE, 0xFF)
	cmp.b	#0xfe, r0h
	bhs	.Lsample_bad:16
	cmp.b	#10, r0h
	blo	.Lsample_bad:16

	; SWR Sweep aborts at swr10 >= 30.
	cmp.b	#2, r4l
	bne	.Llookup_pitch:8
	cmp.b	#30, r0h
	bhs	.Lsample_bad:16

.Llookup_pitch:
	cmp.b	#40, r0h
	bls	.Lswr_clamped:8
	mov.b	#40, r0h
.Lswr_clamped:
	sub.l	er1, er1
	mov.b	r0h, r1l
	add.b	#-10, r1l
	shll.w	r1
	mov.l	#st_pitch_lut, er2
	add.l	er1, er2
	mov.w	@er2, r5		; r5 = target_step

	mov.b	@st_state:24, r0l
	cmp.b	#ST_STATE_PLAYING, r0l
	beq	.Lplaying_slew:8

	; Fresh start from silence: load exact target pitch immediately.
	bsr	st_tpu3_ready_to_start:16
	beq	.Ltick_ret:16
	mov.w	r5, @st_cur_step:24
	sub.w	r0, r0
	mov.w	r0, @sidetone_phase_accum:24
	mov.w	r5, @sidetone_phase_step:24
	jsr	@sidetone_pwm_enable:24
	jsr	@audio_dac_ch8_beep_moni_vol:24
	mov.b	#ST_STATE_PLAYING, r0l
	mov.b	r0l, @st_state:24
	rts

.Lplaying_slew:
	; Live updates on 10 ms pulses only (~14.4 ms slew, atomic 16-bit write).
	btst	#0, @dial_motion_flags:24
	beq	.Ltick_ret:16
	mov.w	@st_cur_step:24, r0
	mov.w	r5, r1
	sub.w	r0, r1			; diff = target - cur
	beq	.Ltick_ret:16
	cmp.w	#1, r1
	beq	.Lslew_snap:8
	cmp.w	#-1, r1
	beq	.Lslew_snap:8
	shar.w	r1			; diff >> 1
	add.w	r1, r0
	bra	.Lslew_store:8
.Lslew_snap:
	mov.w	r5, r0
.Lslew_store:
	mov.w	r0, @st_cur_step:24
	mov.w	r0, @sidetone_phase_step:24
	rts

.Lsample_bad:
	mov.b	@st_state:24, r0l
	cmp.b	#ST_STATE_PLAYING, r0l
	bne	.Ltick_ret:16
	bra	.Ltrigger_stop:8

.Lgate_fail:
	mov.b	@st_state:24, r0l
	cmp.b	#ST_STATE_PLAYING, r0l
	bne	.Lstop_yield:16

.Ltrigger_stop:
	jsr	@sidetone_stop:24
	mov.b	#ST_STATE_STOPPING, r0l
	mov.b	r0l, @st_state:24
	sub.b	r0l, r0l
	mov.b	r0l, @st_timer_ms:24
	sub.w	r0, r0
	mov.w	r0, @st_cur_step:24
	rts

; ---------------------------------------------------------------------------
; key-bus f_chord[8] (0x40220): _st_f_chord ([F] + [A>M])
;   Toggles SWR Tone ON/OFF in normal RX, persists FRAM 0x5B64..0x5B65, plays
;   stock key click, and arms a 1.5 s center toast.
;   Output: r0l = 1 (consumed) or 0 (fall through to stock).
;   Preserves: er4..er6.
; ---------------------------------------------------------------------------
_st_f_chord:
	RX_GUARD_CALL_PRESERVE_ER23 st_f_chord_guards, st_rx_guard_walk
	beq	.Lfc_pass:8
	bsr	st_tx_bus_is_busy:16
	bne	.Lfc_pass:8

	bsr	st_ensure_loaded:16
	mov.b	@st_enabled:24, r0l
	xor.b	#1, r0l
	and.b	#1, r0l
	mov.b	r0l, @st_enabled:24
	bsr	st_save_fram:16
	mov.b	#ST_TOAST_TICKS, r0l
	mov.b	r0l, @st_toast_ticks:24
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts
.Lfc_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; display-bus Slot 3 (0x4430C): _st_toast_frame
;   Writes 28-byte center toast ("SWR TONE" / "ON" or "OFF") when armed and no
;   stock or earlier Display Bus overlay/warning is active. Issues no FRAM I/O.
;   Input: er1 = pointer to 0x20 opcode byte. Preserves: er4..er7.
; ---------------------------------------------------------------------------
_st_toast_frame:
	mov.w	@st_ram_magic:24, r0
	cmp.w	#ST_RAM_MAGIC, r0
	bne	.Ltf_done:8
	mov.b	@st_toast_ticks:24, r0l
	beq	.Ltf_done:8
	mov.b	@(OP_FLAGS_OFF:16, er1), r0l
	and.b	#0x67, r0l
	bne	.Ltf_done:8
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x58, r0l
	bne	.Ltf_done:8
	btst	#7, @wait_display_flags:24
	bne	.Ltf_done:8

	mov.l	#st_toast_off, er2
	mov.b	@st_enabled:24, r0l
	beq	.Ltf_copy:8
	mov.l	#st_toast_on, er2
.Ltf_copy:
	mov.l	er1, er3
	add.l	#OP_TOAST_OFF, er3
	mov.b	#28, r0h
.Ltf_loop:
	mov.b	@er2+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Ltf_loop:8
	mov.b	@(OP_FLAGS_OFF:16, er1), r0l
	or.b	#1, r0l
	mov.b	r0l, @(OP_FLAGS_OFF:16, er1)
.Ltf_done:
	rts

	RX_GUARD_DEFINE_WALKER st_rx_guard_walk
	SWR_DEFINE_LOOKUP_SCALE st_lookup_scale
	TX_BUS_DEFINE_IS_BUSY st_tx_bus_is_busy

; ---------------------------------------------------------------------------
; Read-only tables (.rodata so verify-patches skips disassembling data)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2

; 31-entry falling-pitch phase-step LUT (swr10 = 10..40, 480..1040 Hz):
st_pitch_lut:
	.word	0x0b56, 0x0ba2, 0x0bef, 0x0c3f, 0x0c91, 0x0ce5, 0x0d3b, 0x0d94
	.word	0x0dee, 0x0e4c, 0x0eab, 0x0f0d, 0x0f72, 0x0fd9, 0x1043, 0x10b0
	.word	0x111f, 0x1192, 0x1207, 0x127f, 0x12fb, 0x137a, 0x13fc, 0x1482
	.word	0x150b, 0x1597, 0x1628, 0x16bc, 0x1754, 0x17f0, 0x1890

	.align 2
st_tx_fault_guards:
	RX_GUARD_ENTRY swr_display_flags, 0x58
	RX_GUARD_ENTRY rx_busy_flags, 0x1c
	RX_GUARD_ENTRY mox_flags, 0xf8
	RX_GUARD_ENTRY cat_control_flags, 0x80
	RX_GUARD_ENTRY atas_active_and_tx_flags, 0xb0
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_ENTRY radio_mode_flags, 0x80
	RX_GUARD_END

	.align 2
st_f_chord_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_SCREEN_BASE
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY atas_active_and_tx_flags, 0xb0
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_END

st_toast_on:
	.ascii	"   SWR TONE   "
	.ascii	"      ON      "
st_toast_off:
	.ascii	"   SWR TONE   "
	.ascii	"     OFF      "
