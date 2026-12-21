; MAIN 01-10, foreground only. R0 = owner:operation. Quick Tune (1)
; and SWR Sweep (2) share one request. Bit 2 retains sweep ownership
; until the stock sequencer finishes teardown.
; Status, cancel and Quick Tune feedback clobber R0 and CCR only. Start preserves
; callee-saved ER4-6 across stock band-check calls. Never defer a denied request
; or cancel a stock TX source.
	.h8300sx
	.include "include/rx_guards.inc"
	.text
	.align 2
	.global tx_call, _txb_seq_poll, _txb_power_cap
	.equ QT_TIMEOUT, -1
	.equ QT_CANCEL, -2
	.equ QT_INTERRUPT, -3
	.equ QT_STOPPED, -4
	.equ QT_REPORT_TAG, 0x8000
	.equ QT_REPORT_TICKS, 150

tx_call:
	cmp.b #1, r0h
	beq .Lknown
	cmp.b #2, r0h
	bne .Ldeny
.Lknown:
	cmp.b #3, r0l
	beq .Lqt_query
	mov.w r0, @-er7
	bsr txb_ensure_init:16
	mov.w @er7+, r0
	cmp.b #1, r0l
	beq .Llegacy:16
	cmp.w #0x0104, r0
	beq .Llegacy:16
	cmp.b #2, r0h
	beq .Lscan
	cmp.w #0x0105, r0            ; configured MULTI
	beq .Lconfigured:16
	cmp.w #0x0106, r0            ; configured letter
	beq .Lconfigured:16
	btst #2, @txb_active:24
	bne .Ldeny
	bra .Lowned
.Lscan:
	btst #2, @txb_active:24
	beq .Ldeny
.Lowned:
	cmp.b #0, r0l
	beq .Lstatus
	cmp.b #2, r0l
	bne .Ldeny
	btst #0, @txb_active:24
	beq .Ldeny
	mov.b #QT_CANCEL, r0l
	bsr txb_stop:16
	mov.b #2, r0l
	rts
.Lstatus:
	mov.b @txb_active:24, r0l
	and.b #3, r0l
	rts
.Ldeny:
	sub.w r0, r0
	rts

; Read only. Positive word = live ticks, negative = recent stop, zero = neither.
.Lqt_query:
	cmp.b #1, r0h
	bne .Ldeny
	mov.w @txb_ram_magic:24, r0
	cmp.w #0x5154, r0
	bne .Ldeny
	btst #2, @txb_active:24
	bne .Ldeny
	btst #0, @txb_active:24
	bne .Lqt_live
	mov.w @txb_ticks:24, r0
	bpl .Ldeny
	mov.b @txb_enc1_snap:24, r0l
	exts.w r0
	rts
.Lqt_live:
	mov.w @txb_ticks:24, r0
	rts

; Cold boot guard. Keep the original six bytes and flag layout.
txb_ensure_init:
	mov.w	@txb_ram_magic:24, r0
	cmp.w	#0x5154, r0		; 'QT'
	beq	.Lqi_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @txb_active:24
	mov.b	r0l, @txb_enc1_snap:24
	sub.w	r0, r0
	mov.w	r0, @txb_ticks:24
	mov.w	#0x5154, r0
	mov.w	r0, @txb_ram_magic:24
.Lqi_done:
	rts


; MAIN hook (0x02e670, jsr): _txb_seq_poll
;   Wraps tx_poll_data_ptt (0x02f0a6) at the top of tx_rx_sequencer_task.
;   Calls stock first so physical DATA PTT / carrier pin is sampled cleanly,
;   then maintains cw_spot_flags bit 1 while bit 0 is set unless any abort
;   condition or the owner-specific timeout fires.
; ---------------------------------------------------------------------------
_txb_seq_poll:
	jsr	@tx_poll_data_ptt:24

	mov.l	er0, @-er7
	mov.l	er1, @-er7

	jsr	@txb_ensure_init:24
	mov.b	@txb_active:24, r0l
	btst	#0, r0l
	bne	.Lsp_active
	; The idle/draining Quick Tune notice is tagged; a dropped request
	; (without txb_stop) or a Sweep timer can never be mistaken for one.
	btst	#2, r0l
	bne	.Lsp_unlock:16
	btst	#0, @dial_motion_flags:24
	beq	.Lsp_idle
	mov.w	@txb_ticks:24, r1
	bpl	.Lsp_idle
	dec.w	#1, r1
	cmp.w	#QT_REPORT_TAG, r1
	bne	.Lsp_report
	sub.w	r1, r1
.Lsp_report:
	mov.w	r1, @txb_ticks:24
.Lsp_idle:
	cmp.b	#0, r0l
	beq	.Lsp_done:16
	bra	.Lsp_unlock:16
.Lsp_active:
	cmp.b	#7, r0l
	bne	.Lsp_quick
	; Scan starts only after release. No key is part of its request.
	mov.l @held_keys:24, er0
	bne .Lsp_abort:16
	btst #7, @panel_link:24    ; one frame retry isn't a disconnect
	beq .Lsp_abort:16
	bra .Lsp_check
.Lsp_quick:
	cmp.b	#3, r0l
	bne	.Lsp_unlock:16
.Lsp_check:

	; Abort if physical DATA PTT / external tune key asserted.
	mov.b	@cw_spot_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lsp_interrupt:16

	; Abort if Mic PTT, MOX, CW key, CAT TX, or rear TX-REQ asserted.
	mov.b	@mox_flags:24, r0l
	and.b	#0xf8, r0l
	bne	.Lsp_interrupt:16

	mov.b	@cat_control_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lsp_interrupt:16

	; Stock can suppress chord callbacks while a key owns the opening
	; gesture. Catch a second key here, but leave standalone presses to
	; the modal handler so it can consume them before stock acts.
	mov.l	@held_keys:24, er0
	mov.l	er0, er1
	dec.l	#1, er1
	and.l	er1, er0		; nonzero if two or more keys down
	bne	.Lsp_cancel:16
	; Abort if [BAND] or [FAST] pressed (covers ft891_bandupdown which
	; intercepts keys 11/12 at 0xCE82 ahead of key-bus modal_key).
	mov.b	@debounced_key_matrix_1:24, r0l
	and.b	#0x18, r0l
	bne	.Lsp_cancel:16

	; Abort if main VFO dial moved since Quick Tune started.
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	@txb_enc1_snap:24, r1l
	cmp.b	r1l, r0l
	bne	.Lsp_cancel:16

	; Abort on Hi-SWR (bit 4) or hardware SWR/PLL alarm (bit 6).
	mov.b	@swr_display_flags:24, r0l
	and.b	#0x50, r0l
	bne	.Lsp_abort:8

	; Abort if ATAS (queued/active/TX, not bit 6 selected), FC-50, or Service Alignment Mode becomes active.
	mov.b	@atas_active_and_tx_flags:24, r0l
	and.b	#0xb0, r0l
	bne	.Lsp_abort:8

	mov.b	@wait_tuner_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lsp_abort:8

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lsp_abort:8

	; Abort if TX sequencer entered lockout (states 10 or 11).
	mov.b	@tx_rx_seq_state:24, r0l
	cmp.b	#10, r0l
	bhs	.Lsp_abort:8

	; Decrement the owner timer once per 10 ms pulse (dial_motion_flags bit 0).
	mov.b	@dial_motion_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lsp_key:8

	mov.w	@txb_ticks:24, r0
	cmp.w	#0, r0
	beq	.Lsp_timeout
	dec.w	#1, r0
	mov.w	r0, @txb_ticks:24
	cmp.w	#0, r0
	beq	.Lsp_timeout

.Lsp_key:
	mov.b	@cw_spot_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @cw_spot_flags:24
	bra	.Lsp_done:8

.Lsp_abort:
	mov.b	#QT_STOPPED, r0l
	bra	.Lsp_stop
.Lsp_cancel:
	mov.b	#QT_CANCEL, r0l
	bra	.Lsp_stop
.Lsp_interrupt:
	mov.b	#QT_INTERRUPT, r0l
	bra	.Lsp_stop
.Lsp_timeout:
	mov.b	#QT_TIMEOUT, r0l
.Lsp_stop:
	jsr	@txb_stop:24
.Lsp_unlock:
	; Task 2 may update the DAC before the sequencer runs again. Only
	; release the lock after stock has finished TX (including DCS tail).
	mov.b	@tx_rx_seq_state:24, r0l
	bne	.Lsp_done:8
	mov.b	@io_phdr:24, r0l
	btst	#2, r0l
	bne	.Lsp_done:8
	mov.b	@wait_display_flags:24, r0l
	btst	#7, r0l
	bne	.Lsp_done:8
	sub.b	r0l, r0l
	mov.b	r0l, @txb_active:24

.Lsp_done:
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

txb_stop:
	btst	#2, @txb_active:24
	bne	.Lstop_sweep
	mov.b	r0l, @txb_enc1_snap:24
	mov.w	#QT_REPORT_TAG+QT_REPORT_TICKS, r0
	bra	.Lstop_publish
.Lstop_sweep:
	sub.w	r0, r0
.Lstop_publish:
	mov.w	r0, @txb_ticks:24
	mov.b	@txb_active:24, r0l
	and.b	#6, r0l			; keep owner and power lock
	mov.b	r0l, @txb_active:24
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x02bc42, jsr): _txb_power_cap
;   Wraps tx_power_cap_10w_for_tuner (0x02bd4c) inside tx_power_interp_cal_curve.
;   Input/Output: r0l = TX power in watts; preserves er1 (band cal ptr).
; ---------------------------------------------------------------------------
_txb_power_cap:
	jsr	@tx_power_cap_10w_for_tuner:24

	mov.w	r0, @-er7
	jsr	@txb_ensure_init:24
	mov.b	@txb_active:24, r0l
	btst	#1, r0l
	beq	.Lpc_restore:8

	; Keep Sweep on its short, constant 5 W path even during drain.
	btst #2, r0l
	beq .Lqt_cap
	mov.w @er7+, r0
	cmp.b #5, r0l
	bls .Lpc_done
	mov.b #5, r0l
	rts
.Lqt_cap:
	mov.w	@er7+, r0
	mov.w r1, @-er7
	mov.b @txb_cap:24, r1l
	cmp.b #5, r1l
	blo .Lsafe_cap
	cmp.b #10, r1l
	bls .Llimit
.Lsafe_cap:
	mov.b #5, r1l
.Llimit:
	cmp.b r1l, r0l
	bls .Llimited
	mov.b r1l, r0l
.Llimited:
	mov.w @er7+, r1
	rts

.Lpc_restore:
	mov.w	@er7+, r0
.Lpc_done:
	rts


; Both Quick Tune starts use the same guards. Restore stock SPLIT RX
; before publishing the request and power lock.
.Llegacy:
	mov.w #0x050a, r1            ; legacy Quick Tune and Sweep: 5 W
	bra .Lstart
.Lconfigured:
	cmp.b #5, r1h
	blo .Lno:16
	cmp.b #10, r1h
	bhi .Lno:16
	cmp.b #2, r1l
	blo .Lno:16
	cmp.b #20, r1l
	bhi .Lno:16
	; Normalize to the original guarded start operations.
	cmp.b #5, r0l
	beq .Lmulti
	mov.b #4, r0l
	bra .Lstart
.Lmulti:
	mov.b #1, r0l
.Lstart:
	mov.w r1, e1                ; preserve settings across guard walk
	mov.w r0, r1
	mov.b @txb_active:24, r0l
	bne .Lno:16                 ; includes power lock during teardown
	mov.l @held_keys:24, er0
	jsr @txb_start_keys:24
	bne .Lno:16
	mov.b @panel_link:24, r0l
	and.b #0x90, r0l
	cmp.b #0x80, r0l
	bne .Lno:16
	mov.l #txb_start_guards, er2
	bsr txb_rx_guard_walk:16
	beq .Lno:16

	; Enforce stock TX band limits before starting carrier.
	stm.l	er4-er6, @-er7
	mov.l	er1, @-er7
	jsr	@tx_band_check_update:24
	bcc	.Loob:8
	jsr	@vfo_load_rx:24		; band check selects TX in SPLIT

	mov.l	@er7+, er1
	ldm.l	@er7+, er4-er6
	; The short scan watchdog includes startup. Normal stop is earlier.
	mov.b	@panel_enc1_raw:24, r0l
	mov.b	r0l, @txb_enc1_snap:24
	mov.w e1, r0
	mov.b r0h, @txb_cap:24
	mov.b #100, r0h
	mulxu.b r0h, r0
	mov.b #3, r1l
	cmp.b #2, r1h
	bne .Lpublish
	mov.w #25, r0
	mov.b #7, r1l
.Lpublish:
	mov.w	r0, @txb_ticks:24
	mov.b r1l, r0l
	mov.b	r0l, @txb_active:24
	mov.b	#1, r0l
	rts

.Loob:
	adds	#4, er7
	jsr	@vfo_load_rx:24
	jsr	@beep_error_tone:24
	ldm.l	@er7+, er4-er6
	mov.b	#1, r0l
	rts

.Lno:
	sub.w r0, r0
	rts

	RX_GUARD_DEFINE_WALKER txb_rx_guard_walk

	.section .rodata
	.align 2
txb_start_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY panel_test_mode_flags, 0x08
	RX_GUARD_ENTRY panel_tx_trigger_flags, 0x80
	RX_GUARD_ENTRY swr_display_flags, 0x50
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
	RX_GUARD_ENTRY atas_active_and_tx_flags, 0xb0
	RX_GUARD_ENTRY wait_tuner_flags, 0x80
	RX_GUARD_ENTRY scan_status_flags, 0x80
	RX_GUARD_ENTRY quick_dial_rounding_flags, 0x80
	RX_GUARD_ENTRY vfo_temp_and_tx_flags, 0x41
	RX_GUARD_END
