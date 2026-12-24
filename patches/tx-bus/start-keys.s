; R1 = already decoded owner:operation. Z set only for the expected
; debounced matrix (ER0). Keep the original MULTI path narrow.
	.h8300sx
	.text
	.global txb_start_keys, txb_chord_check
	.global txb_scan_op, txb_scan_clr_meta, txb_scan_pll_check
	.global txb_scan_burst_tick, txb_scan_carrier, txb_scan_stop_clr
	.global txb_scan_start_guard, txb_scan_setup_timers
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

	.text
	.align 2
; Dispatch Owner 2 hold/blank operations (0x0209 blank, 0x020a unblank).
txb_scan_op:
	cmp.w #0x0209, r0
	beq .Lsb_blank:8
	cmp.w #0x020a, r0
	beq .Lsb_unblank:8
.Lsb_deny:
	sub.w r0, r0
	rts
.Lsb_blank:
	btst #0, @txb_active:24
	beq .Lsb_deny:8
	btst #1, @txb_scan_flags:24
	beq .Lsb_deny:8
	mov.w #0x033c, r0           ; TXB_SCAN_HOLD|TXB_SCAN_BLANKED, burst=60
	mov.w r0, @txb_scan_flags:24
	bset #6, @cw_spot_flags:24
	mov.b #255, r0l
	mov.b r0l, @tx_carrier_blank_timer:24
	mov.b #1, r0l
	rts
.Lsb_unblank:
	btst #0, @txb_active:24
	beq .Lsb_deny:8
	mov.b @txb_scan_flags:24, r0l
	and.b #0x03, r0l
	cmp.b #0x03, r0l
	bne .Lsb_deny:8
	mov.b @tx_rx_seq_state:24, r0l
	cmp.b #3, r0l
	bne .Lsb_deny:8
	mov.b @io_phdr:24, r0l
	and.b #0x06, r0l
	cmp.b #0x02, r0l
	bne .Lsb_deny:8
	btst #0, @io_porti:24
	beq .Lsb_deny:8
	stm.l er4-er6, @-er7
	jsr @tx_band_check_update:24
	bcc .Lsu_oob:8
	jsr @vfo_load_rx:24
	ldm.l @er7+, er4-er6
	mov.w #0x0219, r0           ; TXB_SCAN_HOLD (unblanked), burst=25
	mov.w r0, @txb_scan_flags:24
	bclr #6, @cw_spot_flags:24
	sub.b r0l, r0l
	mov.b r0l, @tx_carrier_blank_timer:24
	mov.b #1, r0l
	rts
.Lsu_oob:
	jsr @vfo_load_rx:24
	ldm.l @er7+, er4-er6
	jsr @txb_stop:24
	sub.w r0, r0
	rts

; Extra start guard for 0x0208 (relay-held pass): Z set if OK.
txb_scan_start_guard:
	cmp.w #0x0208, r1
	bne .Lssg_ok:8
	mov.b @io_phdr:24, r0l
	and.b #0x06, r0l
	bne .Lssg_fail:8
	btst #0, @io_porti:24
	beq .Lssg_fail:8
.Lssg_ok:
	sub.b r0l, r0l
	rts
.Lssg_fail:
	mov.b #1, r0l
	rts

; Configure ticks, burst_ticks, scan_flags, and active byte (r1l).
; Input: r0 = Quick Tune ticks, r1 = owner:op.
txb_scan_setup_timers:
	sub.w r2, r2
	mov.w r2, @txb_scan_flags:24
	cmp.b #2, r1h
	bne .Lsst_qt:8
	cmp.b #8, r1l
	bne .Lsst_pt:8
	mov.w #0x0219, r2           ; TXB_SCAN_HOLD, burst=25
	mov.w r2, @txb_scan_flags:24
	mov.w #750, r0
	mov.b #7, r1l
	rts
.Lsst_pt:
	mov.w #25, r0
	mov.b #7, r1l
	rts
.Lsst_qt:
	mov.b #3, r1l
	rts

; Fast raw PLL lock check while relay-held sweep is unblanked. Z set if OK.
txb_scan_pll_check:
	mov.b @txb_scan_flags:24, r0l
	and.b #0x03, r0l
	cmp.b #0x02, r0l
	bne .Lssg_ok:8
	btst #0, @io_porti:24
	beq .Lssg_fail:8
	bra .Lssg_ok:8

; Decrement per-point/per-blank burst watchdog when hold mode active. Z set if OK.
txb_scan_burst_tick:
	btst #1, @txb_scan_flags:24
	beq .Lssg_ok:8
	mov.b @txb_burst_ticks:24, r0l
	beq .Lssg_fail:8
	dec.b r0l
	mov.b r0l, @txb_burst_ticks:24
	beq .Lssg_fail:8
	bra .Lssg_ok:8

; Assert cw_spot_flags bit 1, plus bit 6 and blank timer while blanked.
txb_scan_carrier:
	mov.b @cw_spot_flags:24, r0l
	or.b #0x02, r0l
	btst #0, @txb_scan_flags:24
	beq .Lssc_wr:8
	or.b #0x40, r0l
	mov.b #255, r1l
	mov.b r1l, @tx_carrier_blank_timer:24
.Lssc_wr:
	mov.b r0l, @cw_spot_flags:24
	rts

; Clear blanking (if owned) and scan hold metadata on Owner 2 stop.
txb_scan_stop_clr:
	btst #0, @txb_scan_flags:24
	beq txb_scan_clr_meta:8
	bclr #6, @cw_spot_flags:24
	sub.b r0l, r0l
	mov.b r0l, @tx_carrier_blank_timer:24
txb_scan_clr_meta:
	sub.w r0, r0
	mov.w r0, @txb_scan_flags:24
	rts
