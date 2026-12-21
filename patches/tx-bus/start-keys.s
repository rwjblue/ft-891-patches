; R1 = already decoded owner:operation. Z set only for the expected
; debounced matrix (ER0). Keep the original MULTI path narrow.
	.h8300sx
	.text
	.global txb_start_keys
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
	cmp.l #0x04000000, er0
	beq .Lreturn
	cmp.l #0x08000000, er0
	beq .Lreturn
	cmp.l #0x20000000, er0
.Lreturn:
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
