; FT-891 MAIN 01-10: Phased Audio / Morse Code Cues (patches/morse-cues).
;
; MAIN-only (0 B PANEL, 0 B DSP) eyes-free / mobile & accessibility audio cues
; driven by Lifecycle Bus 1.2+ extended slot 8 (10 ms tick) and Menu Bus slot 39
; (Menu 19-40 MORSE CUES / CAT EX1940). Zero stock hooks.
;
; Phased setting (extensible event-enable bitmask table mc_event_mask_lut):
;   0 = OFF       (0x00) — silent (default)
;   1 = MODE      (0x01) — single-letter mode cue (L/U/C/A/F/R/D)
;   2 = BAND      (0x02) — short band cue (160/80/60/40/30/20/17/15/12/10/6/MW/G)
;   3 = MODE+BAND (0x03) — both mode and band cues
;   (Bits 2..7 reserved for future phases without changing FRAM format v1.)
;
; Scratch RAM (mc_ram = 0xFF9A40..0xFF9A57, 24 B):
;   +0..+1  MC_MAGIC          uint16  0x4D43 ('MC') cold-boot guard
;   +2      MC_SETTING        uint8   0..3 (persisted in FRAM 0x6080..0x6083)
;   +3      MC_FLAGS          uint8   bit 7=synced, bit 6=in_mode_popup, bit 5=cursor_ch_valid
;   +4      MC_LAST_MODE      uint8   last observed effective RX mode (0..9, 0xFF=none)
;   +5      MC_LAST_BAND      uint8   last observed VFO-A band nibble (0..12, 0xFF=none)
;   +6      MC_LAST_CURSOR    uint8   last mode_select_cursor while popup open
;   +7      MC_LAST_CUR_CH    uint8   ASCII letter cued during Mode Select scroll
;   +8      MC_PB_STATE       uint8   0=IDLE, 1=WAIT_TPU3, 2=MARK, 3=SPACE, 4=STOPPING
;   +9      MC_TIMER          uint8   10 ms tick countdown for active playback phase
;   +10     MC_CUR_BITS       uint8   MSB-first Morse shift reg with trailing sentinel 1
;   +11     MC_Q_POS          uint8   read index into MC_Q_BUF (0..MC_Q_LEN)
;   +12     MC_Q_LEN          uint8   queued cue length (0..6)
;   +13     MC_RESERVED       uint8   pad
;   +14..19 MC_Q_BUF[6]       uint8[6] queued ASCII cue characters (e.g. "20 U")

	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/rx_guards.inc"
	.section .text
	.align 2

	.equ MC_FRAM_ADDR, 0x6080
	.equ MC_FRAM_MAGIC, 0x4d
	.equ MC_FRAM_VER, 0x01
	.equ MC_RAM_MAGIC, 0x4d43
	.equ MC_MAX_SETTING, 3

	.equ MC_MAGIC, 0
	.equ MC_SETTING, 2
	.equ MC_FLAGS, 3
	.equ MC_LAST_MODE, 4
	.equ MC_LAST_BAND, 5
	.equ MC_LAST_CURSOR, 6
	.equ MC_LAST_CUR_CH, 7
	.equ MC_PB_STATE, 8
	.equ MC_TIMER, 9
	.equ MC_CUR_BITS, 10
	.equ MC_Q_POS, 11
	.equ MC_Q_LEN, 12
	.equ MC_Q_BUF, 14

	.equ MC_EVT_MODE, 0x01
	.equ MC_EVT_BAND, 0x02

	.equ MC_FL_SYNCED, 0x80
	.equ MC_FL_IN_MODE_POP, 0x40
	.equ MC_FL_CUR_CH_VALID, 0x20

	.equ MC_PB_IDLE, 0
	.equ MC_PB_WAIT_TPU3, 1
	.equ MC_PB_MARK, 2
	.equ MC_PB_SPACE, 3
	.equ MC_PB_STOPPING, 4

	; ~20 WPM timing at nominal 10 ms Lifecycle Bus ticks
	.equ MC_DIT_TICKS, 6
	.equ MC_DAH_TICKS, 18
	.equ MC_INTRA_GAP, 6
	.equ MC_CHAR_GAP, 18
	.equ MC_WORD_GAP, 30
	.equ MC_WAIT_LIMIT, 50
	.equ MC_STOP_FAILSAFE, 2

	.equ MC_MODE_COUNT, 10
	.equ MC_BAND_COUNT, 13
	.equ MC_CURSOR_COUNT, 6

	.global _mc_lifecycle
	.global _mc_menu_ops
	.global morse_cues_menu_desc

; ---------------------------------------------------------------------------
; Helper: mc_ensure_loaded
;   Lazy-loads persisted 4 B record from FRAM 0x6080..0x6083 on cold boot.
;   Defaults to 0 (OFF) on erased/invalid FRAM.
;   Preserves: er4-er6, er7. Clobbers: er0-er3.
; ---------------------------------------------------------------------------
mc_ensure_loaded:
	mov.l	#mc_ram, er3
	mov.w	@(MC_MAGIC, er3), r0
	cmp.w	#MC_RAM_MAGIC, r0
	beq	.Lel_done:8

	sub.l	#4, er7
	mov.w	#MC_FRAM_ADDR, r1
	mov.w	#4, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#MC_FRAM_MAGIC, r0l
	bne	.Lel_default:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#MC_FRAM_VER, r0l
	bne	.Lel_default:8
	mov.b	@(2:16, er7), r0l
	cmp.b	#(MC_MAX_SETTING + 1), r0l
	blo	.Lel_store:8
.Lel_default:
	sub.b	r0l, r0l
.Lel_store:
	add.l	#4, er7
	mov.l	#mc_ram, er3
	mov.b	r0l, @(MC_SETTING, er3)
	sub.b	r0l, r0l
	mov.b	r0l, @(MC_FLAGS, er3)
	mov.b	r0l, @(MC_PB_STATE, er3)
	mov.b	r0l, @(MC_TIMER, er3)
	mov.b	r0l, @(MC_CUR_BITS, er3)
	mov.b	r0l, @(MC_Q_POS, er3)
	mov.b	r0l, @(MC_Q_LEN, er3)
	mov.b	#0xff, r0l
	mov.b	r0l, @(MC_LAST_MODE, er3)
	mov.b	r0l, @(MC_LAST_BAND, er3)
	mov.b	r0l, @(MC_LAST_CURSOR, er3)
	sub.b	r0l, r0l
	mov.b	r0l, @(MC_LAST_CUR_CH, er3)
	mov.w	#MC_RAM_MAGIC, r0
	mov.w	r0, @(MC_MAGIC, er3)
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: mc_save_fram
;   Persists [0x4D, 0x01, setting, 0x00] to FRAM 0x6080..0x6083.
;   Input: r0l = setting (0..3). Preserves: er4-er6, er7. Clobbers: er0-er3.
; ---------------------------------------------------------------------------
mc_save_fram:
	sub.l	#4, er7
	mov.b	#MC_FRAM_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	#MC_FRAM_VER, r1l
	mov.b	r1l, @(1:16, er7)
	mov.b	r0l, @(2:16, er7)
	sub.b	r1l, r1l
	mov.b	r1l, @(3:16, er7)
	mov.w	#MC_FRAM_ADDR, r1
	mov.w	#4, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	rts

; ---------------------------------------------------------------------------
; Helper: mc_stock_tpu3_busy
;   Returns r0l != 0 (Z clear) if any stock TPU3 tone/beep/1750 source is active.
;   Clobbers: r0l.
; ---------------------------------------------------------------------------
mc_stock_tpu3_busy:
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
; Helper: mc_tpu3_ready
;   Returns r0l = 1 (Z clear) iff TPU3 is idle for starting a Morse mark.
;   Tolerates an un-stepped RadioSim decay latch (env_state=2, env_step=45 with
;   no active stock source) and clears stale bit 7 before starting.
;   Clobbers: r0l.
; ---------------------------------------------------------------------------
mc_tpu3_ready:
	mov.b	@sidetone_1750_flags:24, r0l
	and.b	#0xc0, r0l
	bne	.Ltr_busy:8
	mov.b	@beep_playback_flags:24, r0l
	and.b	#0x38, r0l
	bne	.Ltr_busy:8
	mov.b	@sidetone_active_flags:24, r0l
	and.b	#0x5b, r0l
	bne	.Ltr_busy:8
	mov.b	@sidetone_active_flags:24, r0l
	and.b	#0xa0, r0l
	beq	.Ltr_ok:8
	mov.b	@sidetone_env_state:24, r0l
	cmp.b	#2, r0l
	bne	.Ltr_busy:8
	mov.b	@sidetone_env_step:24, r0l
	cmp.b	#45, r0l
	bne	.Ltr_busy:8
	bclr	#7, @sidetone_active_flags:24
.Ltr_ok:
	mov.b	#1, r0l
	rts
.Ltr_busy:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: mc_clear_pb_idle (er3 = mc_ram)
;   Clears playback state and queue without touching TPU3. Clobbers: r0l.
; ---------------------------------------------------------------------------
mc_clear_pb_idle:
	sub.b	r0l, r0l
	mov.b	r0l, @(MC_PB_STATE, er3)
	mov.b	r0l, @(MC_TIMER, er3)
	mov.b	r0l, @(MC_CUR_BITS, er3)
	mov.b	r0l, @(MC_Q_POS, er3)
	mov.b	r0l, @(MC_Q_LEN, er3)
	rts

; ---------------------------------------------------------------------------
; Helper: mc_abort_tone (er3 = mc_ram)
;   Stops our own active TPU3 mark safely (yielding without calling
;   sidetone_stop if stock already preempted TPU3) and clears the queue.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_abort_tone:
	mov.b	@(MC_PB_STATE, er3), r0l
	cmp.b	#MC_PB_MARK, r0l
	bne	.Labt_idle:8
	bsr	mc_stock_tpu3_busy:8
	bne	.Labt_idle:8
	btst	#5, @sidetone_active_flags:24
	beq	.Labt_idle:8
	mov.l	er3, @-er7
	jsr	@sidetone_stop:24
	mov.l	@er7+, er3
	sub.b	r0l, r0l
	mov.b	r0l, @(MC_CUR_BITS, er3)
	mov.b	r0l, @(MC_Q_POS, er3)
	mov.b	r0l, @(MC_Q_LEN, er3)
	mov.b	#MC_PB_STOPPING, r0l
	mov.b	r0l, @(MC_PB_STATE, er3)
	mov.b	#MC_STOP_FAILSAFE, r0l
	mov.b	r0l, @(MC_TIMER, er3)
	rts
.Labt_idle:
	bra	mc_clear_pb_idle:8

; ---------------------------------------------------------------------------
; Helper: mc_get_effective_mode
;   Returns live effective RX mode ID (0..9) in r0l.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_get_effective_mode:
	mov.l	er3, @-er7
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l
	jsr	@get_effective_rx_mode_id:24
	mov.l	@er7+, er3
	rts

; ---------------------------------------------------------------------------
; Helper: mc_mode_to_char
;   Input: r0l = effective mode ID (0..9).
;   Output: r0l = ASCII letter ('L','U','C','A','F','R','D') or 0 if invalid.
;   Preserves: er3, er4-er6. Clobbers: er0, er1, er2.
; ---------------------------------------------------------------------------
mc_mode_to_char:
	cmp.b	#MC_MODE_COUNT, r0l
	bhs	.Lmtc_zero:8
	sub.l	er1, er1
	mov.b	r0l, r1l
	mov.l	#mc_mode_char_lut, er2
	add.l	er1, er2
	mov.b	@er2, r0l
	rts
.Lmtc_zero:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: mc_cursor_to_char
;   Input: r0l = mode_select_cursor (0..5: SSB, CW, RTTY, DATA, AM, FM).
;   Output: r0l = ASCII letter or 0 if out of range.
;   For cursor 0 (SSB), resolves L/U from Menu 11-07 BFO (0=U, 1=L, 2=AUTO ->
;   standard_usb). Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_cursor_to_char:
	cmp.b	#0, r0l
	bne	.Lctc_lut:8
	mov.b	@menu_ssb_bfo:24, r0l
	and.b	#0x03, r0l
	beq	.Lctc_usb:8
	cmp.b	#1, r0l
	beq	.Lctc_lsb:8
	mov.l	er3, @-er7
	jsr	@standard_usb:24
	mov.l	@er7+, er3
	bcs	.Lctc_usb:8
.Lctc_lsb:
	mov.b	#'L', r0l
	rts
.Lctc_usb:
	mov.b	#'U', r0l
	rts
.Lctc_lut:
	cmp.b	#MC_CURSOR_COUNT, r0l
	bhs	.Lctc_zero:8
	sub.l	er1, er1
	mov.b	r0l, r1l
	mov.l	#mc_cursor_char_lut, er2
	add.l	er1, er2
	mov.b	@er2, r0l
	rts
.Lctc_zero:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: mc_lookup_morse
;   Input: r0l = ASCII char ('0'..'9', 'A'..'Z').
;   Output: r0l = 1-byte MSB-first Morse pattern with sentinel 1, or 0 if none.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_lookup_morse:
	mov.l	#mc_morse_lut, er2
.Lml_loop:
	mov.b	@er2+, r1l
	beq	.Lml_none:8
	mov.b	@er2+, r1h
	cmp.b	r0l, r1l
	bne	.Lml_loop:8
	mov.b	r1h, r0l
	rts
.Lml_none:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: mc_start_mark
;   Loads live CW pitch (0..75 clamped -> stock tables) into TPU3, starts PWM,
;   and sets audio DAC ch8 to Menu 05-04 GENERAL BEEP LEVEL.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_start_mark:
	mov.l	er3, @-er7
	sub.l	er1, er1
	mov.b	@active_cw_pitch_code:24, r1l
	cmp.b	#76, r1l
	blo	.Lsm_pitch_ok:8
	mov.b	#75, r1l
.Lsm_pitch_ok:
	mov.l	#cw_sidetone_pitch_index_table, er2
	add.l	er1, er2
	sub.l	er1, er1
	mov.b	@er2, r1l
	shll.w	r1
	mov.l	#sidetone_phase_step_table, er2
	add.l	er1, er2
	mov.w	@er2, r0
	mov.w	r0, @sidetone_phase_step:24
	sub.w	r0, r0
	mov.w	r0, @sidetone_phase_accum:24
	jsr	@sidetone_pwm_enable:24
	jsr	@audio_dac_ch8_beep_moni_vol:24
	mov.l	@er7+, er3
	rts

; ---------------------------------------------------------------------------
; Helper: mc_queue_append_char (er3 = mc_ram, r0l = char)
;   Appends r0l to MC_Q_BUF if space remains (len < 6). Clobbers: er1, er2.
; ---------------------------------------------------------------------------
mc_queue_append_char:
	mov.b	@(MC_Q_LEN, er3), r1l
	cmp.b	#6, r1l
	bhs	.Lqac_done:8
	sub.l	er2, er2
	mov.b	r1l, r2l
	add.l	er3, er2
	mov.b	r0l, @(MC_Q_BUF, er2)
	inc.b	r1l
	mov.b	r1l, @(MC_Q_LEN, er3)
.Lqac_done:
	rts

; ---------------------------------------------------------------------------
; Helper: mc_queue_append_band (er3 = mc_ram, r0l = band index 0..12)
;   Appends the 1..3-char band token from mc_band_str_lut to MC_Q_BUF.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_queue_append_band:
	cmp.b	#MC_BAND_COUNT, r0l
	bhs	.Lqab_done:8
	sub.l	er1, er1
	mov.b	r0l, r1l
	shll.l	#2, er1			; 4 B stride per band entry
	mov.l	#mc_band_str_lut, er2
	add.l	er1, er2
	mov.l	er2, @-er7
	mov.b	#4, r0h
.Lqab_loop:
	mov.l	@er7, er2
	mov.b	@er2+, r0l
	beq	.Lqab_pop:8
	mov.l	er2, @er7
	bsr	mc_queue_append_char:8
	dec.b	r0h
	bne	.Lqab_loop:8
.Lqab_pop:
	adds	#4, er7
.Lqab_done:
	rts

; ---------------------------------------------------------------------------
; Helper: mc_arm_new_queue (er3 = mc_ram)
;   Cancels any previous cue and arms MC_Q_BUF[0..MC_Q_LEN) for immediate
;   playback (waiting briefly for stock key beep if TPU3 is busy).
;   If Menu 05-04 GENERAL BEEP LEVEL == 0, stays cleanly silent.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_arm_new_queue:
	mov.b	@menu_beep_level:24, r0l
	beq	.Lanq_mute:8
	; If currently driving our own mark, cleanly stop it first before
	; starting the replacement cue on the next tick.
	mov.b	@(MC_PB_STATE, er3), r0l
	cmp.b	#MC_PB_MARK, r0l
	bne	.Lanq_wait:8
	bsr	mc_stock_tpu3_busy:8
	bne	.Lanq_wait:8
	btst	#5, @sidetone_active_flags:24
	beq	.Lanq_wait:8
	mov.l	er3, @-er7
	jsr	@sidetone_stop:24
	mov.l	@er7+, er3
.Lanq_wait:
	sub.b	r0l, r0l
	mov.b	r0l, @(MC_Q_POS, er3)
	mov.b	r0l, @(MC_CUR_BITS, er3)
	mov.b	#MC_PB_WAIT_TPU3, r0l
	mov.b	r0l, @(MC_PB_STATE, er3)
	mov.b	#MC_WAIT_LIMIT, r0l
	mov.b	r0l, @(MC_TIMER, er3)
	rts
.Lanq_mute:
	bra	mc_abort_tone:16

; ---------------------------------------------------------------------------
; Helper: mc_sync_baseline (er3 = mc_ram)
;   Snapshots current effective mode and VFO-A band without emitting a cue.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_sync_baseline:
	bsr	mc_get_effective_mode:16
	mov.b	r0l, @(MC_LAST_MODE, er3)
	mov.b	@vfo_band_indices:24, r0l
	and.b	#0x0f, r0l
	mov.b	r0l, @(MC_LAST_BAND, er3)
	mov.b	#MC_FL_SYNCED, r0l
	mov.b	r0l, @(MC_FLAGS, er3)
	rts

; ---------------------------------------------------------------------------
; Helper: mc_step_playback (er3 = mc_ram)
;   Advances the non-blocking 10 ms Morse state machine.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
mc_step_playback:
	mov.b	@(MC_PB_STATE, er3), r0l
	beq	.Lpb_ret:16		; MC_PB_IDLE

	; Mute immediately if operator turned Menu 05-04 to 0 mid-cue.
	mov.b	@menu_beep_level:24, r0h
	beq	.Lpb_abort:16

	cmp.b	#MC_PB_STOPPING, r0l
	beq	.Lpb_stopping:16
	cmp.b	#MC_PB_MARK, r0l
	beq	.Lpb_mark:16
	cmp.b	#MC_PB_SPACE, r0l
	beq	.Lpb_space:16

	; MC_PB_WAIT_TPU3: wait until stock key beep clears (up to MC_WAIT_LIMIT).
	bsr	mc_tpu3_ready:16
	bne	.Lpb_next_elem:16
	mov.b	@(MC_TIMER, er3), r0l
	beq	.Lpb_clear:16
	dec.b	r0l
	mov.b	r0l, @(MC_TIMER, er3)
	beq	.Lpb_clear:16
	rts

.Lpb_stopping:
	bsr	mc_stock_tpu3_busy:16
	bne	.Lpb_clear:16
	btst	#5, @sidetone_active_flags:24
	beq	.Lpb_clear:16
	mov.b	@sidetone_env_state:24, r0l
	cmp.b	#2, r0l
	bne	.Lpb_clear:16
	mov.b	@(MC_TIMER, er3), r0l
	beq	.Lpb_failsafe:8
	dec.b	r0l
	mov.b	r0l, @(MC_TIMER, er3)
	bne	.Lpb_ret:16
.Lpb_failsafe:
	mov.b	@sidetone_env_step:24, r0l
	cmp.b	#45, r0l
	bne	.Lpb_clear:16
	; Un-stepped RadioSim decay latch: cleanly silence & restore DAC.
	bclr	#0, @io_tier_3:24
	bclr	#5, @sidetone_active_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @sidetone_env_state:24
	mov.b	r0l, @sidetone_env_step:24
	mov.w	#0x001f, r0
	mov.w	r0, @io_tgrb_3:24
	mov.b	r0l, @sidetone_pwm_sample:24
	mov.l	er3, @-er7
	jsr	@audio_dac_ch8_beep_moni_vol:24
	mov.l	@er7+, er3
.Lpb_clear:
	bra	mc_clear_pb_idle:16

.Lpb_abort:
	bra	mc_abort_tone:16

.Lpb_mark:
	; Yield cleanly without stopping TPU3 if a stock tone preempted us.
	bsr	mc_stock_tpu3_busy:16
	bne	.Lpb_clear:16
	btst	#5, @sidetone_active_flags:24
	beq	.Lpb_clear:16

	mov.b	@(MC_TIMER, er3), r0l
	beq	.Lpb_mark_end:8
	dec.b	r0l
	mov.b	r0l, @(MC_TIMER, er3)
	bne	.Lpb_ret:16
.Lpb_mark_end:
	mov.l	er3, @-er7
	jsr	@sidetone_stop:24
	mov.l	@er7+, er3
	; Decide gap duration: intra-char (60 ms) vs inter-char (180 ms) vs done.
	mov.b	@(MC_CUR_BITS, er3), r0l
	cmp.b	#0x80, r0l
	bne	.Lpb_intra_gap:8
	; Finished current character. Any more chars left in queue?
	mov.b	@(MC_Q_POS, er3), r0l
	mov.b	@(MC_Q_LEN, er3), r0h
	cmp.b	r0h, r0l
	blo	.Lpb_char_gap:8
	; Entire cue complete -> run STOPPING failsafe for clean decay.
	mov.b	#MC_PB_STOPPING, r0l
	mov.b	r0l, @(MC_PB_STATE, er3)
	mov.b	#MC_STOP_FAILSAFE, r0l
	mov.b	r0l, @(MC_TIMER, er3)
	rts
.Lpb_char_gap:
	mov.b	#MC_CHAR_GAP, r0l
	bra	.Lpb_enter_space:8
.Lpb_intra_gap:
	mov.b	#MC_INTRA_GAP, r0l
.Lpb_enter_space:
	mov.b	r0l, @(MC_TIMER, er3)
	mov.b	#MC_PB_SPACE, r0l
	mov.b	r0l, @(MC_PB_STATE, er3)
	rts

.Lpb_space:
	; During SPACE, also complete RadioSim un-stepped decay after 2 ticks
	; so the next element starts cleanly without stale bit 5/7.
	bsr	mc_stock_tpu3_busy:16
	bne	.Lpb_clear:16
	btst	#5, @sidetone_active_flags:24
	beq	.Lpb_space_dec:8
	mov.b	@sidetone_env_state:24, r0l
	cmp.b	#2, r0l
	bne	.Lpb_space_dec:8
	mov.b	@sidetone_env_step:24, r0l
	cmp.b	#45, r0l
	bne	.Lpb_space_dec:8
	bclr	#0, @io_tier_3:24
	bclr	#5, @sidetone_active_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @sidetone_env_state:24
	mov.b	r0l, @sidetone_env_step:24
	mov.w	#0x001f, r0
	mov.w	r0, @io_tgrb_3:24
	mov.b	r0l, @sidetone_pwm_sample:24
	mov.l	er3, @-er7
	jsr	@audio_dac_ch8_beep_moni_vol:24
	mov.l	@er7+, er3
.Lpb_space_dec:
	mov.b	@(MC_TIMER, er3), r0l
	beq	.Lpb_next_elem:8
	dec.b	r0l
	mov.b	r0l, @(MC_TIMER, er3)
	bne	.Lpb_ret:16

.Lpb_next_elem:
	; Fetch next element bit from MC_CUR_BITS, or load next char from queue.
	mov.b	@(MC_CUR_BITS, er3), r0l
	beq	.Lpb_load_char:8
	cmp.b	#0x80, r0l
	bne	.Lpb_shift_elem:8
.Lpb_load_char:
	mov.b	@(MC_Q_POS, er3), r1l
	mov.b	@(MC_Q_LEN, er3), r1h
	cmp.b	r1h, r1l
	bhs	.Lpb_clear:16
	sub.l	er2, er2
	mov.b	r1l, r2l
	add.l	er3, er2
	mov.b	@(MC_Q_BUF, er2), r0l
	inc.b	r1l
	mov.b	r1l, @(MC_Q_POS, er3)
	cmp.b	#' ', r0l
	bne	.Lpb_lookup:8
	; Word space between band and mode in MODE+BAND.
	sub.b	r0l, r0l
	mov.b	r0l, @(MC_CUR_BITS, er3)
	mov.b	#MC_WORD_GAP, r0l
	mov.b	r0l, @(MC_TIMER, er3)
	mov.b	#MC_PB_SPACE, r0l
	mov.b	r0l, @(MC_PB_STATE, er3)
	rts
.Lpb_lookup:
	bsr	mc_lookup_morse:16
	beq	.Lpb_load_char:8	; skip unknown char
.Lpb_shift_elem:
	; Ensure TPU3 is free before starting this element.
	mov.b	r0l, r1l
	bsr	mc_tpu3_ready:16
	beq	.Lpb_defer_wait:8
	mov.b	r1l, r0l
	shll.b	r0l			; MSB -> C (1=dah, 0=dit)
	mov.b	r0l, @(MC_CUR_BITS, er3)
	bcc	.Lpb_dit:8
	mov.b	#MC_DAH_TICKS, r0l
	bra	.Lpb_begin_mark:8
.Lpb_dit:
	mov.b	#MC_DIT_TICKS, r0l
.Lpb_begin_mark:
	mov.b	r0l, @(MC_TIMER, er3)
	mov.b	#MC_PB_MARK, r0l
	mov.b	r0l, @(MC_PB_STATE, er3)
	bra	mc_start_mark:16

.Lpb_defer_wait:
	mov.b	r1l, @(MC_CUR_BITS, er3)
	mov.b	#MC_PB_WAIT_TPU3, r0l
	mov.b	r0l, @(MC_PB_STATE, er3)
	mov.b	#MC_WAIT_LIMIT, r0l
	mov.b	r0l, @(MC_TIMER, er3)
.Lpb_ret:
	rts

; ---------------------------------------------------------------------------
; Lifecycle Bus slot 8 (0x58e40): _mc_lifecycle
;   R0L = event (0=INIT, 1=TICK, 2=CANCEL, 3=CLEANUP), R0H = reason.
;   Preserves ER4..ER6 and SP. Uses ER0..ER3.
; ---------------------------------------------------------------------------
_mc_lifecycle:
	cmp.b	#0, r0l
	beq	.Llc_init:8
	cmp.b	#1, r0l
	beq	.Llc_tick:8
	; CANCEL (2) / CLEANUP (3) / unknown: stop any active tone cleanly.
	mov.l	#mc_ram, er3
	mov.w	@(MC_MAGIC, er3), r0
	cmp.w	#MC_RAM_MAGIC, r0
	bne	.Llc_ret:8
	bra	mc_abort_tone:16

.Llc_init:
	bsr	mc_ensure_loaded:16
	mov.l	#mc_ram, er3
	bra	mc_sync_baseline:16

.Llc_ret:
	rts

.Llc_tick:
	bsr	mc_ensure_loaded:16
	mov.l	#mc_ram, er3

	; Fast path when setting == OFF: abort any residual tone, keep synced, exit.
	mov.b	@(MC_SETTING, er3), r0l
	bne	.Llc_enabled:8
	mov.b	@(MC_PB_STATE, er3), r0l
	beq	.Llc_off_sync:8
	bsr	mc_abort_tone:16
	bsr	mc_step_playback:16
.Llc_off_sync:
	bra	mc_sync_baseline:16

.Llc_enabled:
	; Look up event-enable bitmask from mc_event_mask_lut[setting].
	cmp.b	#(MC_MAX_SETTING + 1), r0l
	bhs	.Llc_off_sync:8

	; Hard lockouts: splash, TX, PTT (io_port2 bits 4/7 active-low), CW keying,
	; menus, alignment, scan, scope.
	mov.w	@splash_timer:24, r0
	bne	.Llc_lockout:16
	mov.b	@io_port2:24, r0l
	and.b	#0x90, r0l
	cmp.b	#0x90, r0l		; MIC/DATA PTT released when both bits high
	bne	.Llc_lockout:16
	mov.b	@cw_keyer_state:24, r0l
	bne	.Llc_lockout:16
	mov.b	@cw_keyer_ctrl_flags:24, r0l
	and.b	#0x07, r0l
	bne	.Llc_lockout:16

	RX_GUARD_CALL_PRESERVE_ER23 mc_lockout_guards, mc_rx_guard_walk
	beq	.Llc_lockout:16

	; Popups other than Mode Select (bit 5) and Band Select (bit 6) silence cues.
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x98, r0l		; F-LIST (7), quick list (4), aux DSP (3)
	bne	.Llc_lockout:16

	; Ensure initial baseline is captured cleanly after cold boot / splash.
	mov.b	@(MC_FLAGS, er3), r0l
	bpl	.Llc_first_sync:16

	; Check if Mode Select popup (bit 5) is open.
	btst	#5, @panel_popup_screen_flags:24
	beq	.Llc_not_mode_popup:16

	; Mode Select popup open: cue cursor changes when MC_EVT_MODE enabled.
	mov.b	@(MC_FLAGS, er3), r0l
	btst	#6, r0l			; already in Mode Select?
	bne	.Lmp_scroll_chk:8
	or.b	#MC_FL_IN_MODE_POP, r0l
	and.b	#(~MC_FL_CUR_CH_VALID & 0xff), r0l
	mov.b	r0l, @(MC_FLAGS, er3)
	mov.b	@mode_select_cursor:24, r0l
	mov.b	r0l, @(MC_LAST_CURSOR, er3)
	bra	.Llc_advance_pb:16

.Lmp_scroll_chk:
	mov.b	@mode_select_cursor:24, r0l
	mov.b	@(MC_LAST_CURSOR, er3), r0h
	cmp.b	r0h, r0l
	beq	.Llc_advance_pb:16
	mov.b	r0l, @(MC_LAST_CURSOR, er3)
	; Check MC_EVT_MODE bit in mc_event_mask_lut[setting].
	sub.l	er1, er1
	mov.b	@(MC_SETTING, er3), r1l
	mov.l	#mc_event_mask_lut, er2
	add.l	er1, er2
	mov.b	@er2, r1l
	btst	#0, r1l			; MC_EVT_MODE
	beq	.Llc_advance_pb:16
	; r0l still holds new mode_select_cursor.
	bsr	mc_cursor_to_char:16
	beq	.Llc_advance_pb:16
	mov.b	r0l, @(MC_LAST_CUR_CH, er3)
	mov.b	@(MC_FLAGS, er3), r1l
	or.b	#MC_FL_CUR_CH_VALID, r1l
	mov.b	r1l, @(MC_FLAGS, er3)
	sub.b	r1l, r1l
	mov.b	r1l, @(MC_Q_LEN, er3)
	bsr	mc_queue_append_char:16
	bsr	mc_arm_new_queue:16
	bra	.Llc_advance_pb:16

.Llc_first_sync:
	bsr	mc_sync_baseline:16
	rts

.Llc_lockout:
	bsr	mc_abort_tone:16
	bsr	mc_step_playback:16
	bra	mc_sync_baseline:16

.Llc_not_mode_popup:
	; Clear IN_MODE_POP flag while remembering whether cursor_ch was valid
	; for this closing transition (stored in r4l? NO: preserve er4! Use stack).
	mov.b	@(MC_FLAGS, er3), r0l
	and.b	#MC_FL_CUR_CH_VALID, r0l
	mov.b	r0l, r1h		; r1h != 0 if Mode Select just closed with a cursor cue
	mov.b	#MC_FL_SYNCED, r0l
	mov.b	r0l, @(MC_FLAGS, er3)

	; While Band Select popup (bit 6) is open, hold baseline (like band-badge)
	; and just step any running playback.
	btst	#6, @panel_popup_screen_flags:24
	bne	.Llc_advance_pb:16

	; Load event-enable bitmask into r1l (preserve across helpers on stack).
	sub.l	er2, er2
	mov.b	@(MC_SETTING, er3), r2l
	mov.l	#mc_event_mask_lut, er0
	add.l	er2, er0
	mov.b	@er0, r1l		; r1l = event mask, r1h = cur_ch_valid
	mov.w	r1, @-er7		; save [r1h, r1l] on stack

	; Detect band change on plain VFO RX (ignore Memory / QMB / HOME / PMS).
	; Result: r2h = 1 if band changed & MC_EVT_BAND enabled, else 0.
	sub.w	r2, r2			; r2h = band_changed, r2l = new_band
	mov.b	@vfo_band_indices:24, r0l
	and.b	#0x0f, r0l
	mov.b	r0l, r2l
	mov.b	@vfo_mem_flags:24, r0h
	and.b	#0x7e, r0h
	bne	.Lband_sync_only:8
	btst	#0, @qmb_flags:24
	bne	.Lband_sync_only:8
	mov.b	@(MC_LAST_BAND, er3), r0h
	cmp.b	r0h, r2l
	beq	.Lchk_mode:8
	mov.b	r2l, @(MC_LAST_BAND, er3)
	cmp.b	#MC_BAND_COUNT, r2l
	bhs	.Lchk_mode:8
	mov.w	@er7, r1
	btst	#1, r1l			; MC_EVT_BAND
	beq	.Lchk_mode:8
	mov.b	#1, r2h
	bra	.Lchk_mode:8
.Lband_sync_only:
	mov.b	r2l, @(MC_LAST_BAND, er3)

.Lchk_mode:
	; Save r2 (band_changed, new_band) on stack while reading effective mode.
	mov.w	r2, @-er7
	bsr	mc_get_effective_mode:16
	mov.b	r0l, r2l		; new_mode
	sub.b	r2h, r2h		; r2h = mode_char (0 if no cue)
	mov.b	@(MC_LAST_MODE, er3), r0h
	cmp.b	r0h, r2l
	beq	.Lbuild_cue:8
	mov.b	r2l, @(MC_LAST_MODE, er3)
	mov.w	@(2:16, er7), r1	; r1l = event_mask, r1h = cur_ch_valid
	btst	#0, r1l			; MC_EVT_MODE
	beq	.Lbuild_cue:8
	mov.b	r2l, r0l
	bsr	mc_mode_to_char:16
	sub.b	r2h, r2h		; restore no-cue sentinel after mc_mode_to_char clobbered er2
	mov.b	r0l, r0l
	beq	.Lbuild_cue:8
	; Suppress duplicate if Mode Select just closed on the exact same letter.
	mov.w	@(2:16, er7), r1
	cmp.b	#0, r1h
	beq	.Lset_mode_ch:8
	mov.b	@(MC_LAST_CUR_CH, er3), r1l
	cmp.b	r1l, r0l
	beq	.Lbuild_cue:8
.Lset_mode_ch:
	mov.b	r0l, r2h		; r2h = mode_char to cue

.Lbuild_cue:
	; Stack: @(0,er7)=[band_changed, new_band], @(2,er7)=[cur_ch_valid, mask]
	; r2h = mode_char (0 if none).
	mov.w	@er7+, r1		; r1h = band_changed, r1l = new_band
	adds	#2, er7			; pop [cur_ch_valid, mask]

	mov.b	r1h, r0l
	or.b	r2h, r0l
	beq	.Llc_advance_pb:8	; neither band nor mode triggered

	; Build fresh cue in MC_Q_BUF: [band] [' '] [mode].
	sub.b	r0l, r0l
	mov.b	r0l, @(MC_Q_LEN, er3)
	mov.w	r2, @-er7		; save r2h = mode_char (even 2 B push)
	cmp.b	#0, r1h
	beq	.Lcue_mode_only:8
	mov.b	r1l, r0l		; r0l = new_band
	bsr	mc_queue_append_band:16
	mov.w	@er7, r2
	cmp.b	#0, r2h
	beq	.Lcue_arm:8
	mov.b	#' ', r0l
	bsr	mc_queue_append_char:16
.Lcue_mode_only:
	mov.w	@er7, r2
	cmp.b	#0, r2h
	beq	.Lcue_arm:8
	mov.b	r2h, r0l
	bsr	mc_queue_append_char:16
.Lcue_arm:
	adds	#2, er7
	mov.b	@(MC_Q_LEN, er3), r0l
	beq	.Llc_advance_pb:8
	bsr	mc_arm_new_queue:16

.Llc_advance_pb:
	bra	mc_step_playback:16

; ---------------------------------------------------------------------------
; Menu Bus slot 39 (Menu 19-40 MORSE CUES / CAT EX1940): _mc_menu_ops
;   R0L = op (0=GET, 1=SET, 2=COMMIT), R0H = value (for SET).
;   Preserves ER4..ER6 and ER7.
; ---------------------------------------------------------------------------
_mc_menu_ops:
	mov.w	r0, @-er7
	bsr	mc_ensure_loaded:16
	mov.w	@er7+, r0
	mov.l	#mc_ram, er3
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmo_commit:8
	rts
.Lmo_get:
	mov.b	@(MC_SETTING, er3), r0l
	rts
.Lmo_set:
	mov.b	r0h, r0l
	cmp.b	#(MC_MAX_SETTING + 1), r0l
	blo	.Lmo_store:8
	sub.b	r0l, r0l
.Lmo_store:
	mov.b	r0l, @(MC_SETTING, er3)
	rts
.Lmo_commit:
	mov.b	@(MC_SETTING, er3), r0l
	bra	mc_save_fram:16

	RX_GUARD_DEFINE_WALKER mc_rx_guard_walk

; ---------------------------------------------------------------------------
; Read-only tables (.rodata so verify-patches skips disassembling data)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2

; Extensible phased event-enable bitmask table indexed by MC_SETTING (0..3).
; Bit 0 = MODE, Bit 1 = BAND; bits 2..7 reserved for future phases.
mc_event_mask_lut:
	.byte	0x00			; 0 = OFF
	.byte	MC_EVT_MODE		; 1 = MODE
	.byte	MC_EVT_BAND		; 2 = BAND
	.byte	(MC_EVT_MODE | MC_EVT_BAND) ; 3 = MODE+BAND

; Operating mode ID (0..9) -> single-letter Morse cue:
; 0=LSB, 1=USB, 2=CWU, 3=CWL, 4=AM, 5=FM, 6=R-L, 7=R-U, 8=D-L, 9=D-U
mc_mode_char_lut:
	.ascii	"LUCCAF"
	.ascii	"RRDD"

; Mode Select cursor (0..5: SSB, CW, RTTY, DATA, AM, FM) -> single-letter cue
; (index 0 SSB is resolved dynamically via Menu 11-07 / standard_usb).
mc_cursor_char_lut:
	.ascii	"UCRDAF"

	.align 2
; Band index (0..12, matching band-badge / vfo_band_indices) -> 4-byte NUL-padded
; Morse string: 160, 80, 60, 40, 30, 20, 17, 15, 12, 10, 6, MW, G.
mc_band_str_lut:
	.asciz	"160"			; 0: 160m
	.ascii	"80\0\0"		; 1: 80m
	.ascii	"60\0\0"		; 2: 60m
	.ascii	"40\0\0"		; 3: 40m
	.ascii	"30\0\0"		; 4: 30m
	.ascii	"20\0\0"		; 5: 20m
	.ascii	"17\0\0"		; 6: 17m
	.ascii	"15\0\0"		; 7: 15m
	.ascii	"12\0\0"		; 8: 12m
	.ascii	"10\0\0"		; 9: 10m
	.ascii	"6\0\0\0"		; 10: 6m
	.ascii	"MW\0\0"		; 11: MW
	.ascii	"G\0\0\0"		; 12: GEN

	.align 2
; 1-byte MSB-first ITU Morse encoding with trailing sentinel 1 bit:
;   pattern = (elements_msb << (8 - n)) | (1 << (7 - n)), 0=dit, 1=dah.
mc_morse_lut:
	.byte	'0', 0xfc		; -----
	.byte	'1', 0x7c		; .----
	.byte	'2', 0x3c		; ..---
	.byte	'3', 0x1c		; ...--
	.byte	'4', 0x0c		; ....-
	.byte	'5', 0x04		; .....
	.byte	'6', 0x84		; -....
	.byte	'7', 0xc4		; --...
	.byte	'8', 0xe4		; ---..
	.byte	'9', 0xf4		; ----.
	.byte	'A', 0x60		; .-
	.byte	'C', 0xa8		; -.-.
	.byte	'D', 0x90		; -..
	.byte	'F', 0x28		; ..-.
	.byte	'G', 0xd0		; --.
	.byte	'L', 0x48		; .-..
	.byte	'M', 0xe0		; --
	.byte	'R', 0x50		; .-.
	.byte	'U', 0x30		; ..-
	.byte	'W', 0x70		; .--
	.byte	0, 0

	.align 2
mc_lockout_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARD_ENTRY swr_display_flags, 0x58
	RX_GUARD_ENTRY cw_spot_flags, 0x03
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY scan_flags, 0x80
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_ENTRY tuner_active_flags, 0x02
	RX_GUARD_ENTRY atas_active_and_tx_flags, 0xb0
	RX_GUARD_END

	.align 2
mc_menu_options:
	.ascii	"OFF       "
	.ascii	"MODE      "
	.ascii	"BAND      "
	.ascii	"MODE+BAND "

	.align 2
	MENU_BUS_DESC morse_cues_menu_desc, MB_KIND_ENUM, 0, 0, 3, 1, mc_menu_options, _mc_menu_ops, "MORSE CUES     "
