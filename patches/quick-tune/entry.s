; MAIN 01-10. Quick Tune owns the MODS tool, modal key and SWR display.
; TX Bus owns the request, countdown, power lock and sequencer hooks.
	.h8300sx
	.text
	.align 2
	.global _qt_modal_key, _qt_meter_bar, _qt_meter_badge
	.equ TX_ABI, 0x5401
	.equ QT_STATUS, 0x0100
	.equ QT_CANCEL, 0x0102

; Refuse a missing/old provider even if built outside a checked stack.
; The bus status call preserves R1H (modal phase).
.Lstatus:
	mov.w @tx_abi:24, r0
	cmp.w #TX_ABI, r0
	bne .Lpass
	mov.w #QT_STATUS, r0
	jmp @tx_call:24

; Modal slot 1: abort on a fresh key or a second key during the opening
; push. Holding or releasing the opening MULTI must not toggle the tune.
_qt_modal_key:
	mov.b r0h, r1h
	bsr .Lstatus:8
	cmp.b #3, r0l
	bne .Lpass
	cmp.b #0, r1h
	beq .Lstop
	cmp.b #3, r1h
	bne .Lconsume
.Lstop:
	mov.w #QT_CANCEL, r0
	jsr @tx_call:24
	bset #0, @key_event_flags:24
.Lconsume:
	mov.b #1, r0l
	rts
.Lpass:
	sub.b r0l, r0l
	rts

; ---------------------------------------------------------------------------
; MAIN hook (0x02b3fa, jsr): _qt_meter_bar
;   Wraps meter_select_tx_display (0x02b458) inside meter_update_task.
;   Output: r0l = TX meter bar value, r1l = CAT meter value.
; ---------------------------------------------------------------------------
_qt_meter_bar:
	bsr	.Lstatus:16
	cmp.b	#3, r0l
	bne	.Lmb_stock:8

	mov.b @qt_auto:24, r0l
	beq .Lbar
	stm.l er2-er3, @-er7
	jsr @qt_observe:24
	ldm.l @er7+, er2-er3
.Lbar:
	mov.b	@tx_meter_swr_bar:24, r0l
	mov.b	@tx_meter_swr:24, r1l
	rts

.Lmb_stock:
	jmp	@meter_select_tx_display:24

; ---------------------------------------------------------------------------
; MAIN hook (0x022f5a, jsr): _qt_meter_badge
;   Wraps 3rd panel_format_function_label call (slot 2 = [C]) inside
;   panel_build_operating_payload. After stock returns, er2 = payload + 118.
;   While Quick Tune is transmitting, forces panel_meter_mode_byte (0xff2c2e)
;   and payload[12] (er2 - 106) low nibble to 2 (SWR), preserving TX & peak
;   bits so PANEL shows the SWR badge and dual-tx-meter auto-pairs SWR + PO.
; ---------------------------------------------------------------------------
_qt_meter_badge:
	jsr	@panel_format_function_label:24

	mov.l	er0, @-er7
	mov.l	er2, @-er7

	bsr	.Lstatus:16
	cmp.b	#3, r0l
	bne	.Lbg_done:8

	mov.b	@wait_display_flags:24, r0l
	and.b	#0x80, r0l
	beq	.Lbg_done:16

	mov.b	@panel_meter_mode_byte:24, r0l
	and.b	#0xf0, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @panel_meter_mode_byte:24
	sub.l	#106, er2		; payload + 118 - 106 = payload + 12
	mov.b	r0l, @er2

.Lbg_done:
	mov.l	@er7+, er2
	mov.l	@er7+, er0
	rts
