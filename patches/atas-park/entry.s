; FT-891 MAIN 01-10: ATAS-120A Park Mode (patches/atas-park).
;
; One-tap hands-free, RF-free DC-only ATAS-120A timed retract from MODS -> PARK
; (TOOL:PARK, permanent code 0xac, bindable to A/B/C, F+A/B/C, and F+MULTI).
;
; Safety & behavior:
;   - Zero RF TX: never sets atas_active_and_tx_flags bit 4 (TX request), never
;     enters stock atas_seq_state 1..7, and never touches tx-bus.
;   - Requires Menu 16-15 TUNER SELECT = ATAS and idle RX; shows " SET ATAS "
;     and error-beeps if another tuner mode is selected.
;   - Drives stock ATAS DOWN DC (~8-9 V, RF DAC CH10 = 0x51) via atas_motor_start
;     with stock atas_overcurrent_check active on io_porta bit 7, bounded to
;     60.0 s (6000 x 10 ms Lifecycle Bus ticks).
;   - Instant abort on any front-panel key (key-bus modal_key_ext[2]), PTT, TX,
;     MOX, CW key, menu, tuner mode change, external ATAS abort, or overcurrent,
;     finishing through the stock 100 ms brake-to-off sequence (0x60 -> 0x00).
;   - Clean completion persists atas_last_tuned_freq_hz = 60,000,000 Hz and
;     atas_persisted_flags (bit 6 = 1 known, bit 7 = 0 UP) so the next TNR
;     press extends directly without running another 60 s blind retract.
;   - Early abort / overcurrent clears bit 6 (unknown position) safely.
;
; Scratch RAM (ap_ram = 0xFF9A58..0xFF9A5F, 8 B):
;   +0      AP_STATE      uint8   0=IDLE, 1=PARKING, 2=BRAKING, 3=TOAST
;   +1      AP_RESULT     uint8   0=NONE, 1=DONE, 2=ABORT, 3=FAULT
;   +2..+3  AP_TIMER      uint16  remaining 10 ms ticks (BE)
;   +4      AP_TOAST      uint8   0=NONE, 1=PARKED, 2=ABORT, 3=FAULT, 4=SET ATAS
;   +5      AP_ABORT_REQ  uint8   1 = abort requested by key-bus / shortcut
;   +6      AP_SWALLOW    uint8   1 = swallow release/repeat of aborting key
;   +7      AP_PAD        uint8   pad

	.h8300sx
	.include "include/rx_guards.inc"
	.section .text
	.align 2

	.equ AP_STATE, 0
	.equ AP_RESULT, 1
	.equ AP_TIMER, 2
	.equ AP_TOAST, 4
	.equ AP_ABORT_REQ, 5
	.equ AP_SWALLOW, 6
	.equ AP_KEY_ARMED, 7

	.equ AP_ST_IDLE, 0
	.equ AP_ST_PARKING, 1
	.equ AP_ST_BRAKING, 2
	.equ AP_ST_TOAST, 3

	.equ AP_RES_NONE, 0
	.equ AP_RES_DONE, 1
	.equ AP_RES_ABORT, 2
	.equ AP_RES_FAULT, 3

	.equ AP_TOAST_NONE, 0
	.equ AP_TOAST_PARKED, 1
	.equ AP_TOAST_ABORT, 2
	.equ AP_TOAST_FAULT, 3
	.equ AP_TOAST_NEED_ATAS, 4

	.equ AP_PARK_TICKS, 6000	; 60.0 s at nominal 10 ms ticks
	.equ AP_BRAKE_TICKS, 10		; 100 ms brake-to-off (stock State 8/15)
	.equ AP_TOAST_TICKS, 200	; 2.0 s completion/status toast

	.equ AP_PARK_FREQ_HI, 0x0393	; 60,000,000 Hz = 0x03938700
	.equ AP_PARK_FREQ_LO, 0x8700

	; Operating-screen 0x20 payload offsets (matching band-badge / quick-tune)
	.equ OP_FLAGS, 8
	.equ OP_METER_MODE, 13
	.equ TOP_CENTER, 153

	.global _ap_tool
	.global _ap_key
	.global _ap_lifecycle
	.global _ap_draw

; ---------------------------------------------------------------------------
; Helper: ap_begin_brake (er3 = ap_ram, r0l = AP_RES_*)
;   Transitions to AP_ST_BRAKING (100 ms), drives 0x60 brake voltage.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
ap_begin_brake:
	mov.b	r0l, @(AP_RESULT, er3)
	mov.b	#AP_ST_BRAKING, r0l
	mov.b	r0l, @(AP_STATE, er3)
	sub.b	r0l, r0l
	mov.b	r0l, @(AP_ABORT_REQ, er3)
	mov.w	#AP_BRAKE_TICKS, r0
	mov.w	r0, @(AP_TIMER, er3)
	mov.l	er3, @-er7
	jsr	@atas_motor_stop_voltage:24
	mov.l	@er7+, er3
	rts

; ---------------------------------------------------------------------------
; Helper: ap_can_start_rx
;   Returns r0l = 1 (Z clear) iff radio is on idle RX with no TX/key/fault/menu.
;   Preserves: er3, er4-er6. Clobbers: er0-er2.
; ---------------------------------------------------------------------------
ap_can_start_rx:
	mov.b	@io_port2:24, r0l
	and.b	#0x90, r0l
	cmp.b	#0x90, r0l		; MIC/DATA PTT released when both high
	bne	.Lcsr_no:8
	mov.b	@cw_keyer_state:24, r0l
	bne	.Lcsr_no:8
	mov.b	@cw_keyer_ctrl_flags:24, r0l
	and.b	#0x07, r0l
	bne	.Lcsr_no:8
	mov.b	@atas_seq_state:24, r0l
	bne	.Lcsr_no:8
	mov.b	@atas_manual_ctrl_flags:24, r0l
	and.b	#0xc0, r0l
	bne	.Lcsr_no:8
	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0xb0, r0l		; queued/busy/TX
	bne	.Lcsr_no:8
	RX_GUARD_CALL_PRESERVE_ER23 ap_idle_guards, ap_rx_guard_walk
	rts
.Lcsr_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Helper: ap_try_start_or_toggle
;   Invoked from MODS RUN_RX (7) or bound SHORTCUT (8).
;   If already PARKING: requests abort cleanly.
;   If IDLE/TOAST: validates Menu 16-15 == ATAS and idle RX, then starts
;   RF-free DC-only DOWN retract (RF DAC CH10 = 0x51, 60 s timer).
;   Preserves: er4-er6, er7. Clobbers: er0-er3.
; ---------------------------------------------------------------------------
ap_try_start_or_toggle:
	mov.l	#ap_ram, er3
	mov.b	@(AP_STATE, er3), r0l
	cmp.b	#AP_ST_PARKING, r0l
	bne	.Lts_not_active:8
	mov.b	#1, r0l
	mov.b	r0l, @(AP_ABORT_REQ, er3)
	rts
.Lts_not_active:
	cmp.b	#AP_ST_BRAKING, r0l
	beq	.Lts_ret:16		; finish ongoing 100 ms brake first

	; Check Menu 16-15 TUNER SELECT == ATAS (returns Z set iff ATAS).
	jsr	@atas_get_tuner_select:24
	bne	.Lts_need_atas:8
	mov.l	#ap_ram, er3

	; Verify idle RX and no competing ATAS/TX/menu activity.
	bsr	ap_can_start_rx:16
	beq	.Lts_err_beep:8

	; Clear any stale overcurrent fault latch (matching stock TNR toggle)
	; and confirm io_porta bit 7 is not actively faulted before driving DC.
	bclr	#1, @atas_active_and_tx_flags:24
	btst	#7, @io_porta:24
	bne	.Lts_err_beep:8

	; Start RF-free DC-only retract:
	; 1. Mark ATAS busy (bit 5) WITHOUT setting TX request (bit 4)!
	; 2. Clear tuned-valid (bit 6) and set direction DOWN (bit 7 = 1), persist.
	; 3. Drive motor DOWN (0x51) via stock atas_motor_start (sets bit 0 for
	;    stock atas_overcurrent_check supervision).
	bset	#5, @atas_active_and_tx_flags:24
	bclr	#6, @atas_persisted_flags:24
	bset	#7, @atas_persisted_flags:24
	mov.l	er3, @-er7
	jsr	@fram_save_setting_17c:24
	jsr	@atas_motor_start:24
	jsr	@beep_key_click:24
	mov.l	@er7+, er3

	mov.b	#AP_ST_PARKING, r0l
	mov.b	r0l, @(AP_STATE, er3)
	sub.b	r0l, r0l
	mov.b	r0l, @(AP_RESULT, er3)
	mov.b	r0l, @(AP_TOAST, er3)
	mov.b	r0l, @(AP_ABORT_REQ, er3)
	mov.b	r0l, @(AP_SWALLOW, er3)
	mov.b	r0l, @(AP_KEY_ARMED, er3)
	mov.w	#AP_PARK_TICKS, r0
	mov.w	r0, @(AP_TIMER, er3)
	rts

.Lts_need_atas:
	mov.l	#ap_ram, er3
	mov.b	#AP_ST_TOAST, r0l
	mov.b	r0l, @(AP_STATE, er3)
	mov.b	#AP_TOAST_NEED_ATAS, r0l
	mov.b	r0l, @(AP_TOAST, er3)
	mov.w	#AP_TOAST_TICKS, r0
	mov.w	r0, @(AP_TIMER, er3)
.Lts_err_beep:
	jmp	@beep_error_tone:24
.Lts_ret:
	rts

; ---------------------------------------------------------------------------
; Function Pages 1.2+ extended slot 10 (0x49e90): _ap_tool
;   R0L: 0=DRAW, 1=SELECT, 7=RUN_RX, 8=SHORTCUT.
;   Preserves ER4..ER6 and SP.
; ---------------------------------------------------------------------------
_ap_tool:
	cmp.b	#0, r0l
	bne	.Ltl_sel:8
	mov.l	#ap_tool_label, er2
	mov.b	#6, r0l
.Ltl_draw:
	mov.b	@er2+, r0h
	mov.b	r0h, @er1+
	dec.b	r0l
	bne	.Ltl_draw:8
	rts
.Ltl_sel:
	cmp.b	#1, r0l
	bne	.Ltl_run:8
	mov.w	#0x5258, r0		; 'RX': close MODS grid, call RUN_RX
	rts
.Ltl_run:
	cmp.b	#7, r0l
	beq	.Ltl_invoke:8
	cmp.b	#8, r0l
	bne	.Ltl_zero:8
.Ltl_invoke:
	bsr	ap_try_start_or_toggle:16
.Ltl_zero:
	sub.w	r0, r0
	rts

; ---------------------------------------------------------------------------
; Key Bus 1.2+ modal_key_ext slot 2 (0x58e08): _ap_key
;   R0L = key index (0..31), R0H = phase (0..5).
;   Pure RAM-only handler: on any press/multi-press while PARKING, arms
;   AP_ABORT_REQ (acted on in <=10 ms by _ap_lifecycle) and swallows that
;   key gesture through release so it cannot trigger another action.
;   Preserves ER4..ER6 and SP.
; ---------------------------------------------------------------------------
_ap_key:
	mov.l	#ap_ram, er3
	mov.b	@(AP_STATE, er3), r1l
	cmp.b	#AP_ST_PARKING, r1l
	bne	.Lkey_chk_swallow:8
	; Initial press (0) or multi-press (3) aborts park immediately!
	cmp.b	#0, r0h
	beq	.Lkey_abort:8
	cmp.b	#3, r0h
	beq	.Lkey_abort:8
	; Ignore releases of the launching key unless already swallowing an abort.
	bra	.Lkey_chk_swallow:8

.Lkey_abort:
	mov.b	#1, r1l
	mov.b	r1l, @(AP_ABORT_REQ, er3)
	mov.b	r1l, @(AP_SWALLOW, er3)
	mov.b	#1, r0l
	rts

.Lkey_chk_swallow:
	mov.b	@(AP_SWALLOW, er3), r1l
	beq	.Lkey_pass:8
	; Consume remaining phases of the aborting key; clear on short/final release.
	cmp.b	#1, r0h
	beq	.Lkey_clr_swallow:8
	cmp.b	#5, r0h
	beq	.Lkey_clr_swallow:8
	mov.b	#1, r0l
	rts
.Lkey_clr_swallow:
	sub.b	r1l, r1l
	mov.b	r1l, @(AP_SWALLOW, er3)
	mov.b	#1, r0l
	rts
.Lkey_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Lifecycle Bus 1.2+ extended slot 9 (0x58e44): _ap_lifecycle
;   R0L = event (0=INIT, 1=TICK, 2=CANCEL, 3=CLEANUP).
;   Preserves ER4..ER6 and SP.
; ---------------------------------------------------------------------------
_ap_lifecycle:
	mov.l	#ap_ram, er3
	cmp.b	#0, r0l
	beq	.Llc_init:8
	cmp.b	#1, r0l
	beq	.Llc_tick:8
	; CANCEL (2) / CLEANUP (3): abort if actively parking.
	mov.b	@(AP_STATE, er3), r0l
	cmp.b	#AP_ST_PARKING, r0l
	bne	.Llc_ret:8
	mov.b	#AP_RES_ABORT, r0l
	bra	ap_begin_brake:16

.Llc_init:
	sub.l	er0, er0
	mov.l	er0, @er3
	mov.l	er0, @(4:16, er3)
.Llc_ret:
	rts

.Llc_tick:
	mov.b	@(AP_STATE, er3), r0l
	beq	.Llc_ret:8		; AP_ST_IDLE
	cmp.b	#AP_ST_PARKING, r0l
	beq	.Llc_parking:16
	cmp.b	#AP_ST_BRAKING, r0l
	beq	.Llc_braking:16

	; AP_ST_TOAST: clear on TX/menu or when timer expires.
	btst	#7, @wait_display_flags:24
	bne	.Llc_toast_clear:8
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Llc_toast_clear:8
	mov.w	@(AP_TIMER, er3), r0
	beq	.Llc_toast_clear:8
	dec.w	#1, r0
	mov.w	r0, @(AP_TIMER, er3)
	bne	.Llc_ret:8
.Llc_toast_clear:
	sub.b	r0l, r0l
	mov.b	r0l, @(AP_STATE, er3)
	mov.b	r0l, @(AP_TOAST, er3)
	rts

.Llc_parking:
	; 1. Overcurrent / hardware fault check (stock atas_overcurrent_check
	;    sets atas_active_and_tx_flags bit 1 on io_porta bit 7).
	btst	#1, @atas_active_and_tx_flags:24
	bne	.Llc_park_fault:16
	btst	#7, @io_porta:24
	bne	.Llc_park_fault:16

	; 2. Key/shortcut abort request.
	mov.b	@(AP_ABORT_REQ, er3), r0l
	bne	.Llc_park_abort:16

	; 2b. Live debounced key matrix check (catches presses/chords even if
	;     eco-dim Stage 2 Dark swallows the press before key-bus modal_key_ext).
	mov.l	@debounced_key_matrix:24, er0
	beq	.Llc_arm_keys:8
	mov.b	@(AP_KEY_ARMED, er3), r0l
	bne	.Llc_park_abort:16
	bra	.Llc_after_keys:8
.Llc_arm_keys:
	mov.b	#1, r0l
	mov.b	r0l, @(AP_KEY_ARMED, er3)
.Llc_after_keys:

	; 3. External ATAS / tuner-mode / TX / PTT / CW / menu safety checks.
	jsr	@atas_get_tuner_select:24
	bne	.Llc_park_abort_reload:16
	mov.l	#ap_ram, er3
	mov.b	@atas_seq_state:24, r0l
	bne	.Llc_park_abort:16
	btst	#5, @atas_active_and_tx_flags:24
	beq	.Llc_park_abort:16	; external abort (e.g. TNR or CAT AC000;)
	btst	#4, @atas_active_and_tx_flags:24
	bne	.Llc_park_abort:16	; never allow TX during park
	mov.b	@atas_manual_ctrl_flags:24, r0l
	and.b	#0xc0, r0l
	bne	.Llc_park_abort:16
	mov.b	@io_port2:24, r0l
	and.b	#0x90, r0l
	cmp.b	#0x90, r0l
	bne	.Llc_park_abort:16	; PTT pressed
	mov.b	@cw_keyer_state:24, r0l
	bne	.Llc_park_abort:16
	mov.b	@cw_keyer_ctrl_flags:24, r0l
	and.b	#0x07, r0l
	bne	.Llc_park_abort:16
	RX_GUARD_CALL_PRESERVE_ER23 ap_idle_guards, ap_rx_guard_walk
	beq	.Llc_park_abort:16

	; 4. Bounded 60 s retract timer.
	mov.w	@(AP_TIMER, er3), r0
	beq	.Llc_park_done:8
	dec.w	#1, r0
	mov.w	r0, @(AP_TIMER, er3)
	bne	.Llc_ret:16
.Llc_park_done:
	mov.b	#AP_RES_DONE, r0l
	bra	ap_begin_brake:16
.Llc_park_abort_reload:
	mov.l	#ap_ram, er3
.Llc_park_abort:
	mov.b	#AP_RES_ABORT, r0l
	bra	ap_begin_brake:16
.Llc_park_fault:
	mov.b	#AP_RES_FAULT, r0l
	bra	ap_begin_brake:16

.Llc_braking:
	mov.w	@(AP_TIMER, er3), r0
	beq	.Llc_brake_finish:8
	dec.w	#1, r0
	mov.w	r0, @(AP_TIMER, er3)
	bne	.Llc_ret:16
.Llc_brake_finish:
	; Cut motor drive (0x00, clears bit 0) and release ATAS busy (bit 5).
	mov.l	er3, @-er7
	jsr	@atas_motor_stop:24
	mov.l	@er7+, er3
	bclr	#5, @atas_active_and_tx_flags:24

	mov.b	@(AP_RESULT, er3), r0l
	cmp.b	#AP_RES_DONE, r0l
	bne	.Llc_finish_aborted:8

	; Clean completion at bottom limit switch:
	; Save 60,000,000 Hz as last-tuned frequency and set bit 6 = 1 (known),
	; bit 7 = 0 (UP) so the next TNR press extends directly!
	mov.w	#AP_PARK_FREQ_HI, r0
	mov.w	r0, @atas_target_freq_hz:24
	mov.w	#AP_PARK_FREQ_LO, r0
	mov.w	r0, @atas_target_freq_hz+2:24
	bset	#6, @atas_persisted_flags:24
	bclr	#7, @atas_persisted_flags:24
	mov.l	er3, @-er7
	jsr	@atas_save_tuned_freq:24
	jsr	@fram_save_setting_17c:24
	jsr	@beep_atas_complete_tone:24
	mov.l	@er7+, er3
	mov.b	#AP_TOAST_PARKED, r0l
	bra	.Llc_enter_toast:8

.Llc_finish_aborted:
	; Aborted / faulted mid-retract: mark whip position unknown (bit 6 = 0).
	bclr	#6, @atas_persisted_flags:24
	mov.l	er3, @-er7
	jsr	@fram_save_setting_17c:24
	mov.l	@er7+, er3
	mov.b	@(AP_RESULT, er3), r0l
	cmp.b	#AP_RES_FAULT, r0l
	beq	.Llc_fault_toast:8
	mov.l	er3, @-er7
	jsr	@beep_error_tone:24
	mov.l	@er7+, er3
	mov.b	#AP_TOAST_ABORT, r0l
	bra	.Llc_enter_toast:8
.Llc_fault_toast:
	mov.b	#AP_TOAST_FAULT, r0l
.Llc_enter_toast:
	mov.b	r0l, @(AP_TOAST, er3)
	mov.b	#AP_ST_TOAST, r0l
	mov.b	r0l, @(AP_STATE, er3)
	mov.w	#AP_TOAST_TICKS, r0
	mov.w	r0, @(AP_TIMER, er3)
	rts

; ---------------------------------------------------------------------------
; Display Bus 0.8+ extended slot 9 (0x58e24): _ap_draw
;   ER1 = pointer to 0x20 opcode byte. Preserves ER1, ER4..ER7.
; ---------------------------------------------------------------------------
_ap_draw:
	mov.l	#ap_ram, er3
	mov.b	@(AP_STATE, er3), r0l
	beq	.Ldr_done:16
	btst	#7, @wait_display_flags:24
	bne	.Ldr_done:16
	mov.b	@(OP_METER_MODE:16, er1), r0h
	btst	#4, r0h
	bne	.Ldr_done:16
	mov.b	@(OP_FLAGS:16, er1), r0h
	and.b	#0x67, r0h
	bne	.Ldr_done:16
	mov.b	@swr_display_flags:24, r0h
	and.b	#0x50, r0h
	bne	.Ldr_done:16

	cmp.b	#AP_ST_PARKING, r0l
	beq	.Ldr_parking:8
	cmp.b	#AP_ST_BRAKING, r0l
	beq	.Ldr_braking:8

	; AP_ST_TOAST: index AP_TOAST (1..4) -> 10-byte string table.
	mov.b	@(AP_TOAST, er3), r0l
	beq	.Ldr_done:16
	cmp.b	#5, r0l
	bhs	.Ldr_done:16
	dec.b	r0l
	sub.l	er2, er2
	mov.b	r0l, r2l
	mov.b	#10, r0h
	mulxu.b	r0h, r2
	mov.l	#ap_toast_strs, er0
	add.l	er0, er2
	bra	.Ldr_copy10:8

.Ldr_braking:
	mov.l	#ap_str_stop, er2
	bra	.Ldr_copy10:8

.Ldr_parking:
	; Format "PARK  NNs " with ceil(timer / 100) seconds (1..60).
	mov.w	@(AP_TIMER, er3), r0
	add.w	#99, r0
	mov.b	#100, r2l
	divxu.b	r2l, r0			; r0l = seconds (1..60), r0h = rem
	extu.w	r0			; zero r0h
	mov.b	#10, r2l
	divxu.b	r2l, r0			; r0l = tens (0..6), r0h = ones (0..9)
	mov.l	er1, er3
	add.l	#TOP_CENTER, er3
	mov.b	#'P', r2l
	mov.b	r2l, @er3+
	mov.b	#'A', r2l
	mov.b	r2l, @er3+
	mov.b	#'R', r2l
	mov.b	r2l, @er3+
	mov.b	#'K', r2l
	mov.b	r2l, @er3+
	mov.b	#' ', r2l
	mov.b	r2l, @er3+
	mov.b	r2l, @er3+
	cmp.b	#0, r0l
	beq	.Ldr_sp_tens:8
	add.b	#'0', r0l
	bra	.Ldr_wr_tens:8
.Ldr_sp_tens:
	mov.b	#' ', r0l
.Ldr_wr_tens:
	mov.b	r0l, @er3+
	add.b	#'0', r0h
	mov.b	r0h, @er3+
	mov.b	#'s', r2l
	mov.b	r2l, @er3+
	mov.b	#' ', r2l
	mov.b	r2l, @er3+
	bra	.Ldr_set_flag:8

.Ldr_copy10:
	mov.l	er1, er3
	add.l	#TOP_CENTER, er3
	mov.b	#10, r0l
.Ldr_cp_loop:
	mov.b	@er2+, r0h
	mov.b	r0h, @er3+
	dec.b	r0l
	bne	.Ldr_cp_loop:8

.Ldr_set_flag:
	mov.b	@(OP_FLAGS:16, er1), r0l
	or.b	#2, r0l
	mov.b	r0l, @(OP_FLAGS:16, er1)
.Ldr_done:
	rts

	RX_GUARD_DEFINE_WALKER ap_rx_guard_walk

; ---------------------------------------------------------------------------
; Read-only tables (.rodata)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2

ap_tool_label:
	.byte	4
	.ascii	"PARK "

ap_str_stop:
	.ascii	"PARK STOP "

ap_toast_strs:
	.ascii	"  PARKED  "		; 1: AP_TOAST_PARKED
	.ascii	"PARK ABORT"		; 2: AP_TOAST_ABORT
	.ascii	"PARK FAULT"		; 3: AP_TOAST_FAULT
	.ascii	" SET ATAS "		; 4: AP_TOAST_NEED_ATAS

	.align 2
ap_idle_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARD_ENTRY swr_display_flags, 0x58
	RX_GUARD_ENTRY cw_spot_flags, 0x03
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_ENTRY tuner_active_flags, 0x02
	RX_GUARD_END
