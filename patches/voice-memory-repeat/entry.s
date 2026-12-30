; FT-891 MAIN 01-10: SSB Voice-Memory CQ Repeat (patches/voice-memory-repeat).
;
; Operator-attended SSB voice memory repeat using stock DVS playback and
; TX/RX sequencing (no DSP audio changes; volatile repeat state only, plus
; 4 B FRAM persistence for Menu 19-18 VMR DELAY / EX1918 and Menu 19-19
; VMR REPEATS / EX1919):
;   - On soft keys A/B/C assigned to CH1..CH5 (func IDs 25..29) on the clean
;     operating screen (works on stock soft keys, softkey-pages P1/P2, and modekeys):
;     * Short press stays stock one-shot playback (local if PB off, TX if PB on).
;     * Long hold (~1 s) starts repeating that channel (requires SSB simplex and
;       F-LIST PB on), waiting the full listening gap from Menu 19-18 VMR DELAY
;       (1s..5m, default 5s) after each RX recovery, for Menu 19-19 VMR REPEATS
;       (INF [default] or 1..10 repeats after initial play).
;   - F-LIST itself stays 100% stock (short/long MULTI and A/B/C programming).
;   - Display Bus slot 5 shows RPT TX during repeat TX/teardown,
;     RPT 1s..RPT59s / R 1:00..R 5:00 during the RX listening gap, and a brief
;     1.5 s PB OFF hint if long-hold is refused solely because F-LIST PB is OFF
;     in the top-right PLAY status banner (yielding to stock TOT/APO/REC/alignment).
;   - Cancels immediately on any key press, MULTI turn, Mic/DATA PTT, TX-REQ,
;     CW key, CAT TX, MOX, dial/frequency/mode/split/PB change, menu/list/popup,
;     tuner/ATAS/TX-Bus/scan/fault, DSP/PANEL link drop, or empty/error slot.
;   - On cancellation, stops DVS only if owned by this feature; never clears
;     manual PTT, MOX, or CAT TX.
;
; Volatile MAIN RAM (0xFF9070..0xFF9086, 22 B):
;   +0  uint16_t magic             (0x5652 'VR')
;   +2  uint8_t  state             (0=IDLE, 1=REQ_START, 2=PLAYING, 3=WAIT_RX, 4=LISTEN)
;   +3  uint8_t  channel           (0..4 = CH1..CH5)
;   +4  uint8_t  pending_press     (0/1)
;   +5  uint8_t  pending_ch        (0..4)
;   +6  uint8_t  snap_mode         (operating_mode & 0x0f)
;   +7  uint8_t  snap_enc1         (panel_enc1_raw)
;   +8  uint32_t snap_rx_hz        (synth_rx_effective_hz)
;   +12 uint8_t  repeats_remaining (0xff=INF, or 10..0 finite repeats left)
;   +13 uint8_t  pending_key       (key code: 2=A, 3=B, 5=C)
;   +14 uint16_t phase_ticks       (start=250, play=2500, wait_rx=300)
;   +16 uint16_t listen_secs       (1..300 s remaining)
;   +18 uint8_t  listen_sub        (100..1 x 10 ms)
;   +19 uint8_t  eof_seen          (0=none, 1=normal EOF, 2=error/empty)
;   +20 uint8_t  arm_hold_mask     (debounced_key_matrix[0] bit for held arming key)
;   +21 uint8_t  notice_ticks      (150..0 x 10 ms countdown for brief PB OFF banner)

	.h8300sx
	.include "include/rx_guards.inc"
	.include "include/tx_bus_probe.inc"
	.section .text
	.align 2

	.equ VMR_MAGIC,                 0x5652
	.equ VMR_STATE_IDLE,            0
	.equ VMR_STATE_REQ_START,       1
	.equ VMR_STATE_PLAYING,         2
	.equ VMR_STATE_WAIT_RX,         3
	.equ VMR_STATE_LISTEN,          4

	.equ VMR_EOF_NONE,              0
	.equ VMR_EOF_NORMAL,            1
	.equ VMR_EOF_ERROR,             2

	.equ VMR_START_TIMEOUT_TICKS,   250
	.equ VMR_PLAY_TIMEOUT_TICKS,    2500
	.equ VMR_WAIT_RX_TIMEOUT_TICKS, 300
	.equ VMR_PB_OFF_NOTICE_TICKS,   150
	.equ VMR_REPEATS_INF,           0xff
	.equ VMR_SUB_TICKS_PER_SEC,     100

	.equ OFF_MAGIC,             0
	.equ OFF_STATE,             2
	.equ OFF_CHANNEL,           3
	.equ OFF_PENDING_PRESS,     4
	.equ OFF_PENDING_CH,        5
	.equ OFF_SNAP_MODE,         6
	.equ OFF_SNAP_ENC1,         7
	.equ OFF_SNAP_RX_HZ,        8
	.equ OFF_REPEATS_REM,       12
	.equ OFF_PENDING_KEY,       13
	.equ OFF_PHASE_TICKS,       14
	.equ OFF_LISTEN_SECS,       16
	.equ OFF_LISTEN_SUB,        18
	.equ OFF_EOF_SEEN,          19
	.equ OFF_ARM_HOLD_MASK,     20
	.equ OFF_NOTICE_TICKS,      21

	.global _vmr_lifecycle
	.global _vmr_modal_key
	.global _vmr_turn
	.global _vmr_display
	.global _vmr_dvs_reply_hook

; ---------------------------------------------------------------------------
; Helper: vmr_reset_ram / vmr_ensure_init
;   Clobbers: er0, er1.
; ---------------------------------------------------------------------------
vmr_reset_ram:
	mov.l	#vmr_ram, er1
	sub.l	er0, er0
	mov.l	er0, @(0:16, er1)
	mov.l	er0, @(4:16, er1)
	mov.l	er0, @(8:16, er1)
	mov.l	er0, @(12:16, er1)
	mov.l	er0, @(16:16, er1)
	mov.w	r0, @(20:16, er1)
	mov.w	#VMR_MAGIC, r0
	mov.w	r0, @(OFF_MAGIC:16, er1)
	rts

vmr_ensure_init:
	mov.w	@vmr_ram:24, r0
	cmp.w	#VMR_MAGIC, r0
	bne	vmr_reset_ram:8
	rts

; ---------------------------------------------------------------------------
; Helper: vmr_common_guards_ok / vmr_common_guards_no_pb_ok
;   Output: r0l = 1 if ok, 0 if blocked
;   Clobbers: er0, er1.
; ---------------------------------------------------------------------------
vmr_common_guards_ok:
	btst	#1, @ssb_mode_option_flags:24	; F-LIST PB (voice TX) must be ON
	beq	.Lcg_no:16
vmr_common_guards_no_pb_ok:
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l
	cmp.b	#2, r0l
	bhs	.Lcg_no:16

	mov.b	@proc_eq_and_split_flags:24, r0l
	and.b	#0x10, r0l
	bne	.Lcg_no:16

	btst	#7, @panel_link_flags:24	; one frame retry (bit 4) isn't a disconnect
	beq	.Lcg_no:16

	btst	#7, @dsp_link_flags:24
	beq	.Lcg_no:16

	mov.b	@io_port2:24, r0l
	and.b	#0xdc, r0l
	cmp.b	#0xdc, r0l
	bne	.Lcg_no:16

	RX_GUARD_CALL_PRESERVE_ER23 vmr_common_guards, vmr_rx_guard_walk
	beq	.Lcg_no:16

	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#10, r0l
	bhs	.Lcg_no:16

	; Optional TX Bus check (Quick Tune / SWR Sweep).
	bsr	vmr_tx_bus_is_busy:8
	bne	.Lcg_no:8

.Lcg_ok:
	mov.b	#1, r0l
	rts
.Lcg_no:
	sub.b	r0l, r0l
	rts

	TX_BUS_DEFINE_IS_BUSY vmr_tx_bus_is_busy

; ---------------------------------------------------------------------------
; Helper: vmr_can_start
;   Output: r0l = 1 if ok, 0 if blocked
; ---------------------------------------------------------------------------
vmr_can_start:
	bsr	vmr_common_guards_ok:16
	mov.b	r0l, r0l
	beq	.Lcs_no:8

	mov.l	#vmr_start_guards, er2
	bsr	vmr_rx_guard_walk:16
	beq	.Lcs_no:8

	jsr	@tx_band_check_update:24
	bcc	.Lcs_oob:8
	jsr	@vfo_load_rx:24
	mov.b	#1, r0l
	rts
.Lcs_oob:
	jsr	@vfo_load_rx:24		; restore SPLIT RX even on OOB reject
.Lcs_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: vmr_pb_off_guards_ok
;   Output: r0l = 1 (Z=0) iff PB is OFF and all non-PB common + start guards
;   pass; 0 (Z=1) otherwise. Clobbers: er0..er3.
; ---------------------------------------------------------------------------
vmr_pb_off_guards_ok:
	btst	#1, @ssb_mode_option_flags:24
	bne	.Lcs_no:8
	bsr	vmr_common_guards_no_pb_ok:16
	mov.b	r0l, r0l
	beq	.Lcs_no:8
	mov.l	#vmr_start_guards, er2
	bra	vmr_rx_guard_walk:16

; ---------------------------------------------------------------------------
; Helper: vmr_abort
;   Disarms repeat first, then stops DVS only if owned by our channel.
;   Clobbers: er0, er1, er2, er3.
; ---------------------------------------------------------------------------
vmr_abort:
	mov.l	#vmr_ram, er1
	mov.b	@(OFF_STATE:16, er1), r2l
	mov.b	@(OFF_CHANNEL:16, er1), r2h
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_STATE:16, er1)
	mov.b	r0l, @(OFF_EOF_SEEN:16, er1)
	mov.b	r0l, @(OFF_LISTEN_SUB:16, er1)
	mov.b	r0l, @(OFF_REPEATS_REM:16, er1)
	mov.b	r0l, @(OFF_ARM_HOLD_MASK:16, er1)
	mov.b	r0l, @(OFF_NOTICE_TICKS:16, er1)
	sub.w	r0, r0
	mov.w	r0, @(OFF_PHASE_TICKS:16, er1)
	mov.w	r0, @(OFF_LISTEN_SECS:16, er1)

	mov.b	r2l, r2l
	beq	.Lab_done:8
	btst	#7, @dvs_dsp_ack_flags:24
	beq	.Lab_done:8
	add.b	#6, r2h
	mov.b	@dvs_channel_state:24, r0l
	cmp.b	r2h, r0l
	bne	.Lab_done:8
	jsr	@dvs_stop_and_clear:24
.Lab_done:
	rts

; ---------------------------------------------------------------------------
; Helper: vmr_trigger_dvs
;   Input: r3l = channel (0..4). Arms REQUEST_START and calls stock start once.
; ---------------------------------------------------------------------------
vmr_trigger_dvs:
	mov.l	#vmr_ram, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_EOF_SEEN:16, er1)
	mov.b	r0l, @(OFF_NOTICE_TICKS:16, er1)
	mov.b	#VMR_STATE_REQ_START, r0l
	mov.b	r0l, @(OFF_STATE:16, er1)
	mov.w	#VMR_START_TIMEOUT_TICKS, r0
	mov.w	r0, @(OFF_PHASE_TICKS:16, er1)
	mov.b	r3l, r0l
	mov.b	r0l, @keyer_or_dvs_sel_ch:24
	jsr	@dvs_channel_play_or_toggle:24
	rts

; ---------------------------------------------------------------------------
; Helper: vmr_record_hold_mask
;   Input: er1 = #vmr_ram. Sets OFF_ARM_HOLD_MASK from OFF_PENDING_KEY
;   (A=2->0x04, B=3->0x08, C=5->0x20). Preserves er1. Clobbers r0.
; ---------------------------------------------------------------------------
vmr_record_hold_mask:
	mov.b	@(OFF_PENDING_KEY:16, er1), r0h
	mov.b	#0x04, r0l
	cmp.b	#2, r0h
	beq	.Lrhm_st:8
	mov.b	#0x08, r0l
	cmp.b	#3, r0h
	beq	.Lrhm_st:8
	mov.b	#0x20, r0l
.Lrhm_st:
	mov.b	r0l, @(OFF_ARM_HOLD_MASK:16, er1)
	rts

; ---------------------------------------------------------------------------
; Helper: vmr_any_other_key_down
;   Input: er1 = #vmr_ram. Returns r0l != 0 (Z=0) if any debounced key other
;   than the still-held arming soft key is down; clears OFF_ARM_HOLD_MASK
;   once that arming key releases. Preserves er1. Clobbers r0, r2l.
; ---------------------------------------------------------------------------
vmr_any_other_key_down:
	mov.b	@debounced_key_matrix:24, r0l
	mov.b	@(OFF_ARM_HOLD_MASK:16, er1), r2l
	beq	.Lak_or:8
	mov.b	r0l, r0h
	and.b	r2l, r0h
	bne	.Lak_mask:8
	sub.b	r2l, r2l
	mov.b	r2l, @(OFF_ARM_HOLD_MASK:16, er1)
	bra	.Lak_or:8
.Lak_mask:
	not.b	r2l
	and.b	r2l, r0l
.Lak_or:
	mov.b	@debounced_key_matrix+1:24, r2l
	or.b	r2l, r0l
	mov.b	@debounced_key_matrix+2:24, r2l
	or.b	r2l, r0l
	mov.b	@debounced_key_matrix+3:24, r2l
	or.b	r2l, r0l
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x0203FE, jsr): _vmr_dvs_reply_hook
;   Wraps stock dsp_rx_dvs_reply_handler (0x02046C) to latch normal EOF (bit 0)
;   or empty/error (bit 1) for our owned playback channel before mode_change_task
;   clears dvs_dsp_ack_flags. Preserves all registers across the wrapper.
; ---------------------------------------------------------------------------
_vmr_dvs_reply_hook:
	jsr	@dsp_rx_dvs_reply_handler:24
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	#vmr_ram, er1
	mov.w	@(OFF_MAGIC:16, er1), r0
	cmp.w	#VMR_MAGIC, r0
	bne	.Ldr_done:8
	mov.b	@(OFF_STATE:16, er1), r0l
	cmp.b	#VMR_STATE_REQ_START, r0l
	beq	.Ldr_check:8
	cmp.b	#VMR_STATE_PLAYING, r0l
	bne	.Ldr_done:8
.Ldr_check:
	mov.b	@dvs_dsp_ack_flags:24, r0l
	btst	#7, r0l
	beq	.Ldr_done:8
	mov.b	@(OFF_CHANNEL:16, er1), r0h
	add.b	#6, r0h
	mov.b	@dvs_channel_state:24, r1l
	cmp.b	r0h, r1l
	bne	.Ldr_done:8
	btst	#1, r0l
	bne	.Ldr_err:8
	btst	#0, r0l
	beq	.Ldr_done:8
	mov.b	#VMR_EOF_NORMAL, r0h
	mov.l	#vmr_ram, er1
	mov.b	r0h, @(OFF_EOF_SEEN:16, er1)
	bra	.Ldr_done:8
.Ldr_err:
	mov.b	#VMR_EOF_ERROR, r0h
	mov.l	#vmr_ram, er1
	mov.b	r0h, @(OFF_EOF_SEEN:16, er1)
.Ldr_done:
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

; ---------------------------------------------------------------------------
; Key Bus modal_key[6] (0x402B8): _vmr_modal_key
;   Input: r0l = key (0..31), r0h = phase (0..5)
;   Output: r0l = 1 consumed, 0 pass through. Preserves ER4..ER6.
; ---------------------------------------------------------------------------
_vmr_modal_key:
	mov.l	er4, @-er7
	mov.w	r0, r4			; r4l = key, r4h = phase
	bsr	vmr_ensure_init:16

	mov.l	#vmr_ram, er1
	mov.b	@(OFF_STATE:16, er1), r0l
	beq	.Lmk_idle:16

	; Armed: any press (0) or chord (3) cancels immediately.
	cmp.b	#0, r4h
	beq	.Lmk_cancel:8
	cmp.b	#3, r4h
	bne	.Lmk_pass:16
.Lmk_cancel:
	bsr	vmr_abort:16
	cmp.b	#0, r4l
	beq	.Lmk_stop_consume:8
	mov.l	#vmr_ram, er1
	mov.b	@(OFF_PENDING_KEY:16, er1), r0l
	cmp.b	r0l, r4l
	bne	.Lmk_pass:16
.Lmk_stop_consume:
	bset	#0, @key_event_flags:24
	jsr	@beep_key_click:24
	bra	.Lmk_consumed:16

.Lmk_idle:
	; Any fresh key press (0) or Shift chord (3) clears any active PB OFF notice.
	cmp.b	#0, r4h
	beq	.Lmk_clr_notice:8
	cmp.b	#3, r4h
	bne	.Lmk_idle_chk:8
.Lmk_clr_notice:
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_NOTICE_TICKS:16, er1)
	mov.b	r0l, @(OFF_ARM_HOLD_MASK:16, er1)
.Lmk_idle_chk:
	; Check eligible soft keys on operating screen: 2 (A), 3 (B), 5 (C).
	; F-LIST (including MULTI and A/B/C programming) stays 100% stock.
	cmp.b	#2, r4l
	beq	.Lmk_elig:8
	cmp.b	#3, r4l
	beq	.Lmk_elig:8
	cmp.b	#5, r4l
	beq	.Lmk_elig:8
	cmp.b	#0, r4h
	bne	.Lmk_pass:16
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_PENDING_PRESS:16, er1)
	bra	.Lmk_pass:16

.Lmk_elig:
	cmp.b	#0, r4h
	beq	.Lmk_press:8
	cmp.b	#1, r4h
	beq	.Lmk_short_rel:16
	cmp.b	#2, r4h
	beq	.Lmk_long_hold:16
	cmp.b	#5, r4h
	beq	.Lmk_final_rel:16
	bra	.Lmk_pass:16

.Lmk_press:
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_PENDING_PRESS:16, er1)
	mov.w	@panel_aux_popup_timer:24, r0
	bne	.Lmk_pass:16
	mov.w	@softkey_focus_timer:24, r0
	bne	.Lmk_pass:16
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l
	cmp.b	#2, r0l			; LSB/USB only
	bhs	.Lmk_pass:16
	; Clean operating screen & no active stock one-shot DVS / F-LIST / popups
	mov.l	#vmr_press_guards, er2
	bsr	vmr_rx_guard_walk:16
	beq	.Lmk_pass:16

	; Map key code 2->0 (A), 3->1 (B), 5->2 (C)
	mov.b	r4l, r0l
	cmp.b	#5, r0l
	bne	.Lmk_sk_ab:8
	dec.b	r0l
.Lmk_sk_ab:
	add.b	#-2, r0l
	extu.w	r0
	extu.l	er0
	mov.l	#soft_key_assignments, er2
	add.l	er0, er2
	mov.b	@er2, r0l

	cmp.b	#25, r0l		; CH1
	blo	.Lmk_pass:16
	cmp.b	#29, r0l		; CH5
	bhi	.Lmk_pass:16

	add.b	#-25, r0l
	mov.l	#vmr_ram, er1
	mov.b	r0l, @(OFF_PENDING_CH:16, er1)
	mov.b	r4l, @(OFF_PENDING_KEY:16, er1)
	mov.b	#1, r0l
	mov.b	r0l, @(OFF_PENDING_PRESS:16, er1)
	bra	.Lmk_consumed:16

.Lmk_short_rel:
	mov.b	@(OFF_PENDING_PRESS:16, er1), r0l
	beq	.Lmk_pass:16
	mov.b	@(OFF_PENDING_KEY:16, er1), r0l
	cmp.b	r4l, r0l
	bne	.Lmk_pass:16
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_PENDING_PRESS:16, er1)
	mov.b	@(OFF_PENDING_CH:16, er1), r0l
	jsr	@memory_keyer_or_dvs_play_action:24
	bra	.Lmk_consumed:16

.Lmk_long_hold:
	mov.b	@(OFF_PENDING_PRESS:16, er1), r0l
	beq	.Lmk_pass:16
	mov.b	@(OFF_PENDING_KEY:16, er1), r0l
	cmp.b	r4l, r0l
	bne	.Lmk_pass:16
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_PENDING_PRESS:16, er1)
	bset	#0, @key_event_flags:24

	jsr	@vmr_cfg_ensure_loaded:24
	bsr	vmr_can_start:16
	mov.b	r0l, r0l
	beq	.Lmk_refuse:16

	mov.l	#vmr_ram, er1
	mov.b	@(OFF_PENDING_CH:16, er1), r3l
	mov.b	r3l, @(OFF_CHANNEL:16, er1)
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l
	mov.b	r0l, @(OFF_SNAP_MODE:16, er1)
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	r0l, @(OFF_SNAP_ENC1:16, er1)
	mov.l	@rx_hz:24, er0
	mov.l	er0, @(OFF_SNAP_RX_HZ:16, er1)
	jsr	@vmr_get_repeat_limit:24
	mov.b	r0l, r0l
	bne	.Lmk_rep_lim:8
	mov.b	#VMR_REPEATS_INF, r0l
.Lmk_rep_lim:
	mov.b	r0l, @(OFF_REPEATS_REM:16, er1)
	; Record arming soft key bit in debounced_key_matrix[0] (A=2->0x04, B=3->0x08, C=5->0x20).
	; Reload from vmr_ram because tx_band_check_update clobbers r4.
	bsr	vmr_record_hold_mask:16

	bsr	vmr_trigger_dvs:16
	jsr	@beep_long_hold_confirm:24
	bra	.Lmk_consumed:16

.Lmk_refuse:
	; If refusal was specifically due to F-LIST PB OFF on idle SSB simplex RX,
	; show a brief ~1.5 s "PB OFF" top-right hint (zero RF, never auto-enables PB).
	bsr	vmr_pb_off_guards_ok:16
	beq	.Lmk_ref_beep:8
	mov.l	#vmr_ram, er1
	mov.b	#VMR_PB_OFF_NOTICE_TICKS, r0l
	mov.b	r0l, @(OFF_NOTICE_TICKS:16, er1)
	bsr	vmr_record_hold_mask:16
.Lmk_ref_beep:
	jsr	@beep_error_tone:24
	bra	.Lmk_consumed:16

.Lmk_final_rel:
	mov.b	@(OFF_PENDING_PRESS:16, er1), r0l
	beq	.Lmk_pass:16
	mov.b	@(OFF_PENDING_KEY:16, er1), r0l
	cmp.b	r4l, r0l
	bne	.Lmk_pass:16
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_PENDING_PRESS:16, er1)
	bra	.Lmk_consumed:16

.Lmk_consumed:
	mov.b	#1, r0l
	mov.l	@er7+, er4
	rts
.Lmk_pass:
	sub.b	r0l, r0l
	mov.l	@er7+, er4
	rts

; ---------------------------------------------------------------------------
; Key Bus turn[3] (0x402CC): _vmr_turn
;   Cancels armed repeat on MULTI turn and falls through to stock (r0l = 0).
; ---------------------------------------------------------------------------
_vmr_turn:
	bsr	vmr_ensure_init:16
	mov.l	#vmr_ram, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_NOTICE_TICKS:16, er1)
	mov.b	@(OFF_STATE:16, er1), r0l
	beq	.Ltn_clr_mask:8
	bsr	vmr_abort:16
	bra	.Ltn_done:8
.Ltn_clr_mask:
	mov.b	r0l, @(OFF_ARM_HOLD_MASK:16, er1)
.Ltn_done:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Lifecycle Bus slot 1 (0x48204): _vmr_lifecycle
;   Input: r0l = event (0=INIT, 1=TICK, 2=CANCEL, 3=CLEANUP), r0h = reason.
;   Preserves ER4..ER6.
; ---------------------------------------------------------------------------
_vmr_lifecycle:
	cmp.b	#0, r0l
	beq	vmr_reset_ram:16
	mov.l	er4, @-er7
	mov.b	r0l, r4l
	bsr	vmr_ensure_init:16

	cmp.b	#2, r4l
	bhs	.Llc_cancel:16		; CANCEL (2) or CLEANUP (3)
	cmp.b	#1, r4l
	bne	.Llc_ret:16

	mov.l	#vmr_ram, er1
	mov.b	@(OFF_STATE:16, er1), r4h
	beq	.Llc_idle_tick:16

	; Continuous safety and operating-context guards while armed.
	bsr	vmr_common_guards_ok:16
	mov.b	r0l, r0l
	beq	.Llc_abort:16

	mov.l	#vmr_ram, er1
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l
	mov.b	@(OFF_SNAP_MODE:16, er1), r0h
	cmp.b	r0h, r0l
	bne	.Llc_abort:16

	mov.l	@rx_hz:24, er0
	mov.l	@(OFF_SNAP_RX_HZ:16, er1), er2
	cmp.l	er2, er0
	bne	.Llc_abort:16

	mov.b	@panel_enc1_raw:24, r0l
	mov.b	@(OFF_SNAP_ENC1:16, er1), r0h
	cmp.b	r0h, r0l
	bne	.Llc_abort:16

	; Cancel on any debounced front-panel/mic key press, even if an earlier
	; modal_key[0..5] handler (e.g. softkey-pages Menu/MODS binding) consumed it.
	bsr	vmr_any_other_key_down:16
	bne	.Llc_abort:16

	mov.b	@mox_flags:24, r0l
	and.b	#0xe8, r0l
	bne	.Llc_abort:16
	cmp.b	#VMR_STATE_LISTEN, r4h
	bne	.Llc_disp:16
	btst	#4, @mox_flags:24
	bne	.Llc_abort:16

.Llc_disp:
	; State dispatch (r4h = state 1..4)
	cmp.b	#VMR_STATE_REQ_START, r4h
	beq	.Lst_req_start:16
	cmp.b	#VMR_STATE_PLAYING, r4h
	beq	.Lst_playing:16
	cmp.b	#VMR_STATE_WAIT_RX, r4h
	beq	.Lst_wait_rx:16
	cmp.b	#VMR_STATE_LISTEN, r4h
	beq	.Lst_listen:16
	bra	.Llc_abort:16

.Llc_cancel:
	mov.l	#vmr_ram, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_PENDING_PRESS:16, er1)
.Llc_abort:
	bsr	vmr_abort:16
.Llc_ret:
	mov.l	@er7+, er4
	rts

.Llc_idle_tick:
	mov.b	@(OFF_NOTICE_TICKS:16, er1), r0l
	beq	.Llc_ret:16
	; Clear PB OFF banner immediately if PB turns ON, mode/screen/TX changes,
	; any other key is pressed, or the ~1.5 s countdown expires.
	bsr	vmr_pb_off_guards_ok:16
	beq	.Llc_notice_clr:8
	mov.l	#vmr_ram, er1
	bsr	vmr_any_other_key_down:16
	bne	.Llc_notice_clr:8
	mov.b	@(OFF_NOTICE_TICKS:16, er1), r0l
	dec.b	r0l
	mov.b	r0l, @(OFF_NOTICE_TICKS:16, er1)
	bne	.Llc_ret:16
.Llc_notice_clr:
	mov.l	#vmr_ram, er1
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_NOTICE_TICKS:16, er1)
	mov.b	r0l, @(OFF_ARM_HOLD_MASK:16, er1)
	bra	.Llc_ret:16

.Lst_req_start:
	mov.b	@(OFF_EOF_SEEN:16, er1), r0l
	cmp.b	#VMR_EOF_ERROR, r0l
	beq	.Llc_abort:16
	cmp.b	#VMR_EOF_NORMAL, r0l
	beq	.Lto_wait_rx:16
	btst	#7, @dvs_dsp_ack_flags:24
	beq	.Llc_abort:16
	mov.b	@(OFF_CHANNEL:16, er1), r0h
	add.b	#6, r0h
	mov.b	@dvs_channel_state:24, r0l
	cmp.b	r0h, r0l
	bne	.Llc_abort:16
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#3, r0l
	bne	.Lst_phase_dec:16
	btst	#7, @wait_display_flags:24
	beq	.Lst_phase_dec:16
	mov.b	#VMR_STATE_PLAYING, r0l
	mov.b	r0l, @(OFF_STATE:16, er1)
	mov.w	#VMR_PLAY_TIMEOUT_TICKS, r0
	mov.w	r0, @(OFF_PHASE_TICKS:16, er1)
	bra	.Llc_ret:16

.Lst_playing:
	mov.b	@(OFF_EOF_SEEN:16, er1), r0l
	cmp.b	#VMR_EOF_ERROR, r0l
	beq	.Llc_abort:16
	cmp.b	#VMR_EOF_NORMAL, r0l
	beq	.Lto_wait_rx:16
	btst	#7, @dvs_dsp_ack_flags:24
	beq	.Llc_abort:16
	mov.b	@(OFF_CHANNEL:16, er1), r0h
	add.b	#6, r0h
	mov.b	@dvs_channel_state:24, r0l
	cmp.b	r0h, r0l
	bne	.Llc_abort:16
	bra	.Lst_phase_dec:16

.Lto_wait_rx:
	sub.b	r0l, r0l
	mov.b	r0l, @(OFF_EOF_SEEN:16, er1)
	mov.b	#VMR_STATE_WAIT_RX, r0l
	mov.b	r0l, @(OFF_STATE:16, er1)
	mov.w	#VMR_WAIT_RX_TIMEOUT_TICKS, r0
	mov.w	r0, @(OFF_PHASE_TICKS:16, er1)
	bra	.Llc_ret:16

.Lst_wait_rx:
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lst_phase_dec:16
	btst	#7, @wait_display_flags:24
	bne	.Lst_phase_dec:16
	btst	#2, @io_phdr:24
	bne	.Lst_phase_dec:16
	btst	#7, @dvs_dsp_ack_flags:24
	bne	.Lst_phase_dec:16
	btst	#4, @mox_flags:24
	bne	.Lst_phase_dec:16

	mov.b	@(OFF_REPEATS_REM:16, er1), r0l
	beq	.Llc_abort:16		; finite repeat count exhausted -> stop cleanly

	jsr	@vmr_effective_interval_seconds:24
	cmp.w	#0, r0
	beq	.Llc_abort:16
	mov.l	#vmr_ram, er1
	mov.w	r0, @(OFF_LISTEN_SECS:16, er1)
	mov.b	#VMR_SUB_TICKS_PER_SEC, r0l
	mov.b	r0l, @(OFF_LISTEN_SUB:16, er1)
	mov.b	#VMR_STATE_LISTEN, r0l
	mov.b	r0l, @(OFF_STATE:16, er1)
	bra	.Llc_ret:16

.Lst_phase_dec:
	mov.w	@(OFF_PHASE_TICKS:16, er1), r0
	beq	.Llc_abort:16
	dec.w	#1, r0
	mov.w	r0, @(OFF_PHASE_TICKS:16, er1)
	beq	.Llc_abort:16
	bra	.Llc_ret:16

.Lst_listen:
	btst	#7, @dvs_dsp_ack_flags:24
	bne	.Llc_abort:16
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Llc_abort:16
	mov.b	@(OFF_LISTEN_SUB:16, er1), r0l
	beq	.Lls_sec:8
	dec.b	r0l
	mov.b	r0l, @(OFF_LISTEN_SUB:16, er1)
	bne	.Llc_ret:16
.Lls_sec:
	mov.w	@(OFF_LISTEN_SECS:16, er1), r0
	beq	.Lls_fire:8
	dec.w	#1, r0
	mov.w	r0, @(OFF_LISTEN_SECS:16, er1)
	beq	.Lls_fire:8
	mov.b	#VMR_SUB_TICKS_PER_SEC, r0l
	mov.b	r0l, @(OFF_LISTEN_SUB:16, er1)
	bra	.Llc_ret:16
.Lls_fire:
	mov.b	@(OFF_REPEATS_REM:16, er1), r0l
	beq	.Llc_abort:16
	bsr	vmr_can_start:16
	mov.b	r0l, r0l
	beq	.Llc_abort:16
	mov.l	#vmr_ram, er1
	mov.b	@(OFF_REPEATS_REM:16, er1), r0l
	cmp.b	#VMR_REPEATS_INF, r0l
	beq	.Lls_fire_go:8
	dec.b	r0l
	mov.b	r0l, @(OFF_REPEATS_REM:16, er1)
.Lls_fire_go:
	mov.b	@(OFF_CHANNEL:16, er1), r3l
	bsr	vmr_trigger_dvs:16
	bra	.Llc_ret:16

; ---------------------------------------------------------------------------
; Display Bus slot 5 (0x44314): _vmr_display
;   Input: ER1 = pointer to 0x20 frame opcode (payload[i] at @(1+i:16, er1)).
;   Writes the 6-char top-right PLAY status banner (payload[162..167] and
;   payload[7] bits 2/4): "RPT TX" during repeat TX/teardown and live per-second
;   countdown "RPT 1s".."RPT59s" / "R 1:00".."R 5:00" during the RX listening gap.
;   Yields to alignment, scope, stock TOT/APO/REC/CW-mem, and any foreign
;   top-right overlay. Preserves ER4..ER7.
; ---------------------------------------------------------------------------
_vmr_display:
	mov.b	@er1, r0l
	cmp.b	#0x20, r0l
	bne	.Ldp_ret:16
	mov.l	#vmr_ram, er3
	mov.w	@(OFF_MAGIC:16, er3), r0
	cmp.w	#VMR_MAGIC, r0
	bne	.Ldp_ret:16
	mov.b	@(OFF_STATE:16, er3), r2l
	beq	.Ldp_chk_notice:8
	cmp.b	#VMR_STATE_LISTEN, r2l
	bhi	.Ldp_ret:16
	bra	.Ldp_yield:8
.Ldp_chk_notice:
	mov.b	@(OFF_NOTICE_TICKS:16, er3), r0l
	beq	.Ldp_ret:16

.Ldp_yield:
	; Yield to alignment, scope, and stock top-right overlays (TOT, APO, REC, CW mem).
	RX_GUARD_CALL_PRESERVE_ER23 vmr_disp_yield_guards, vmr_rx_guard_walk
	beq	.Ldp_ret:16

	mov.b	@(8:16, er1), r0l		; payload[7] (op_overlay_flags)
	btst	#4, r0l				; yield to any 5-char top-right banner
	bne	.Ldp_ret:16
	mov.b	r2l, r2l
	beq	.Ldp_yield_b2:8			; IDLE+notice: yield if top-right already set
	cmp.b	#VMR_STATE_WAIT_RX, r2l
	blo	.Ldp_write:8			; REQ_START/PLAYING: own stock PLAY
.Ldp_yield_b2:
	btst	#2, r0l				; WAIT_RX/LISTEN/notice: yield if top-right set
	bne	.Ldp_ret:16

.Ldp_write:
	mov.b	r2l, r2l
	beq	.Ldp_pb_off:16
	cmp.b	#VMR_STATE_LISTEN, r2l
	bne	.Ldp_tx:16

	mov.w	@(OFF_LISTEN_SECS:16, er3), r0
	cmp.w	#60, r0
	bhs	.Ldp_mmss:8

	mov.b	#'R', r2l
	mov.b	r2l, @(163:16, er1)
	mov.b	#'P', r2l
	mov.b	r2l, @(164:16, er1)
	mov.b	#'T', r2l
	mov.b	r2l, @(165:16, er1)
	mov.b	#10, r2l
	divxu.b	r2l, r0			; r0l = tens (0..5), r0h = ones (0..9)
	mov.b	r0l, r0l
	beq	.Ldp_sp:8
	add.b	#'0', r0l
	bra	.Ldp_ones:8
.Ldp_sp:
	mov.b	#' ', r0l
.Ldp_ones:
	add.b	#'0', r0h
	mov.b	r0l, @(166:16, er1)
	mov.b	r0h, @(167:16, er1)
	mov.b	#'s', r0l
	mov.b	r0l, @(168:16, er1)
	bra	.Ldp_flag:16

.Ldp_mmss:
	; 60..300 s -> live "R m:ss" countdown (e.g. "R 5:00" -> "R 4:59" -> ... -> "R 1:00")
	mov.b	#60, r2l
	divxu.b	r2l, r0			; r0l = mins (1..5), r0h = rem_secs (0..59)
	mov.b	#'R', r2l
	mov.b	r2l, @(163:16, er1)
	mov.b	#' ', r2l
	mov.b	r2l, @(164:16, er1)
	add.b	#'0', r0l
	mov.b	r0l, @(165:16, er1)
	mov.b	#':', r2l
	mov.b	r2l, @(166:16, er1)
	mov.b	r0h, r0l
	extu.w	r0
	mov.b	#10, r2l
	divxu.b	r2l, r0			; r0l = sec_tens (0..5), r0h = sec_ones (0..9)
	add.b	#'0', r0l
	add.b	#'0', r0h
	mov.b	r0l, @(167:16, er1)
	mov.b	r0h, @(168:16, er1)
	bra	.Ldp_flag:16

.Ldp_pb_off:
	mov.l	#vmr_str_pb_off, er0
	bra	.Ldp_copy6:8

.Ldp_tx:
	mov.l	#vmr_str_rpt_tx, er0

.Ldp_copy6:
	mov.l	er1, er2
	add.l	#163, er2
	mov.b	#6, r3l
.Ldp_cp_lp:
	mov.b	@er0+, r3h
	mov.b	r3h, @er2+
	dec.b	r3l
	bne	.Ldp_cp_lp:8

.Ldp_flag:
	mov.b	@(8:16, er1), r0l
	and.b	#0xef, r0l		; clear bit 4 -> 6-char mode
	or.b	#0x04, r0l		; set bit 2 -> enable top-right status box
	mov.b	r0l, @(8:16, er1)
.Ldp_ret:
	rts

	RX_GUARD_DEFINE_WALKER vmr_rx_guard_walk

	.section .rodata
	.align 2
vmr_common_guards:
	RX_GUARDS_CHORD_BASE
	RX_GUARDS_BG_BUSY
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
	RX_GUARD_ENTRY cat_control_flags, 0x80
	RX_GUARD_ENTRY cw_spot_flags, 0x02
	RX_GUARD_ENTRY swr_display_flags, 0x50
	RX_GUARD_END
	.align 2
vmr_start_guards:
	RX_GUARD_ENTRY tx_rx_seq_state, 0xff
	RX_GUARD_ENTRY wait_display_flags, 0x80
	RX_GUARD_ENTRY io_phdr, 0x04
	RX_GUARD_ENTRY mox_flags, 0xf8
	RX_GUARD_ENTRY dvs_dsp_ack_flags, 0xe0
	RX_GUARD_END
	.align 2
vmr_press_guards:
	RX_GUARD_ENTRY dvs_dsp_ack_flags, 0x80
	RX_GUARD_ENTRY cw_edit_and_list_flags, 0x80
	RX_GUARD_ENTRY dvs_status_flags, 0xc0
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
	RX_GUARD_ENTRY panel_list_screen_flags, 0xd0
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY panel_special_mode_flags, 0x82
	RX_GUARD_ENTRY tuner_active_flags, 0x02
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x40
	RX_GUARD_END
	.align 2
vmr_disp_yield_guards:
	RX_GUARD_ENTRY radio_mode_flags, 0x80
	RX_GUARD_ENTRY tuner_active_flags, 0x02
	RX_GUARD_ENTRY rx_busy_flags, 0x04
	RX_GUARD_ENTRY apo_and_mem_banner_flags, 0x40
	RX_GUARD_ENTRY dvs_status_flags, 0xc0
	RX_GUARD_ENTRY cw_mem_play_rec_flags, 0x60
	RX_GUARD_END
vmr_str_pb_off:
	.ascii "PB OFF"
vmr_str_rpt_tx:
	.ascii "RPT TX"
