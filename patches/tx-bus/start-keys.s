; R1 = already decoded owner:operation. Z set only for the expected
; debounced matrix (ER0). Keep the original MULTI path narrow.
	.h8300sx
	.text
	.global txb_start_keys, txb_chord_check
txb_start_keys:
	cmp.b #2, r1h
	beq .Lreleased
	cmp.b #4, r1l
	beq .Lletter
	cmp.l #0x01000000, er0
	rts
.Lreleased:
	mov.l er0, er0
	rts
.Lletter:
	cmp.l #0x04000000, er0       ; plain A
	beq .Lreturn
	cmp.l #0x08000000, er0       ; plain B
	beq .Lreturn
	cmp.l #0x20000000, er0       ; plain C
	beq .Lreturn
	cmp.l #0x06000000, er0       ; F + A
	beq .Lreturn
	cmp.l #0x0a000000, er0       ; F + B
	beq .Lreturn
	cmp.l #0x22000000, er0       ; F + C
	beq .Lreturn
	cmp.l #0x03000000, er0       ; F + MULTI
.Lreturn:
	rts

; Check held_keys during active Quick Tune. If started from an F+chord,
; allow only a monotonically-narrowing subset of the opening chord keys
; until all keys are released; any other key or re-press cancels immediately.
; Returns Z set if OK, Z clear to cancel. Clobbers er0, er1.
txb_chord_check:
	mov.l @held_keys:24, er0
	mov.b @txb_stable:24, r1h
	mov.b r1h, r1l
	and.b #0x3f, r1l
	beq .Lmulti_key
	and.l #0x00ffffff, er0
	bne .Lcancel_chord
	mov.b @held_keys:24, r0l
	mov.b r1l, r0h
	not.b r0h
	and.b r0l, r0h
	bne .Lcancel_chord
	and.b r0l, r1l
	and.b #0x80, r1h
	or.b r1l, r1h
	mov.b r1h, @txb_stable:24
	sub.b r0l, r0l
	rts
.Lcancel_chord:
	mov.b #1, r0l
	rts
.Lmulti_key:
	mov.l er0, er1
	dec.l #1, er1
	and.l er1, er0
	rts

	.include "include/rx_guards.inc"
	.global txb_rx_guard_walk, txb_start_guards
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
