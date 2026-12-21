/*
 * H8SX CPU simulator test for patches/band-key (MAIN 01-10).
 *
 * Verifies:
 *   1. Default mode 1 (UP-DN): short BAND release triggers band_step_worker UP
 *      (band_step_flags bit 2 cleared) and sets key_event_flags bit 0.
 *   2. FAST + BAND chord triggers band_step_worker DOWN (band_step_flags bit 2
 *      set) without toggling FAST on release.
 *   3. Menu 19-05 SET 0 (PICKER) + COMMIT writes FRAM 0x5b6a and routes
 *      directly to stock key_dispatch_body without intercepting BAND/FAST.
 */

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.global _main, fram_read_block, fram_write_block
	.global key_debounce, key_edge_scan, key_dispatch_body
	.global tx_ready_gate, band_step_worker, fast_toggle

fram_read_block:
	mov.b	@sim_fram:24, r0l
	mov.b	r0l, @er3
	mov.b	@sim_fram+1:24, r0l
	mov.b	r0l, @(1:16, er3)
	rts

fram_write_block:
	mov.b	@er3, r0l
	mov.b	r0l, @sim_fram:24
	mov.b	@(1:16, er3), r0l
	mov.b	r0l, @sim_fram+1:24
	rts

key_debounce:
key_edge_scan:
	rts

key_dispatch_body:
	mov.b	@stock_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_calls:24
	rts

tx_ready_gate:
	mov.b	@sim_tx_block:24, r0l
	rts

band_step_worker:
	mov.b	@band_step_flags:24, r0l
	btst	#2, r0l
	bne	.Lrec_dn
	mov.b	@up_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @up_calls:24
	rts
.Lrec_dn:
	mov.b	@dn_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @dn_calls:24
	rts

fast_toggle:
	mov.b	@fast_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fast_calls:24
	rts

_main:
	; Test 1: Cold-boot default = 1 (UP-DN). Short BAND release -> UP.
	mov.w	#0x010b, r0
	mov.w	r0, @key_dispatch_state:24
	mov.b	#20, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.b	#0x04, r0l		; all keys released
	mov.b	r0l, @key_event_flags:24
	jsr	@_bk_hook:24
	mov.b	@up_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	beq	.Lfail_1:16

	; Test 2: FAST held -> BAND press -> BAND release -> FAST release -> DOWN, 0 FAST toggles.
	sub.w	r0, r0
	mov.w	r0, @key_dispatch_state:24
	mov.b	#0x10, r0l
	mov.b	r0l, @key_matrix:24
	jsr	@_bk_hook:24
	mov.b	#0x18, r0l
	mov.b	r0l, @key_matrix:24
	jsr	@_bk_hook:24
	mov.b	#0x10, r0l
	mov.b	r0l, @key_matrix:24
	jsr	@_bk_hook:24
	mov.b	@dn_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	sub.b	r0l, r0l
	mov.b	r0l, @key_matrix:24
	jsr	@_bk_hook:24
	mov.b	@fast_calls:24, r0l
	bne	.Lfail_2:16

	; Test 3: _bk_menu_ops SET 0 (PICKER) + COMMIT persists [0xa8, 0] and routes straight to stock.
	mov.b	#MB_OP_SET, r0l
	mov.b	#0, r0h
	jsr	@_bk_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail_3:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_bk_menu_ops:24
	mov.b	@sim_fram:24, r0l
	cmp.b	#0xa8, r0l
	bne	.Lfail_3:16
	mov.b	@sim_fram+1:24, r0l
	bne	.Lfail_3:16

	sub.b	r0l, r0l
	mov.b	r0l, @up_calls:24
	mov.b	r0l, @stock_calls:24
	mov.w	#0x010b, r0
	mov.w	r0, @key_dispatch_state:24
	mov.b	#20, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.b	#0x04, r0l
	mov.b	r0l, @key_event_flags:24
	jsr	@_bk_hook:24
	mov.b	@up_calls:24, r0l
	bne	.Lfail_4:16
	mov.b	@stock_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_4:16

	sub.b	r0l, r0l
	rts

.Lfail_1:
	mov.b	#1, r0l
	rts
.Lfail_2:
	mov.b	#2, r0l
	rts
.Lfail_3:
	mov.b	#3, r0l
	rts
.Lfail_4:
	mov.b	#4, r0l
	rts

	.data
	.align 2
	.global key_event_flags, band_step_flags, key_dispatch_state
	.global key_hold_timer, key_matrix, bk_cfg, bk_phase
key_event_flags: .byte 0
band_step_flags: .byte 0
key_hold_timer: .byte 0
key_matrix: .byte 0
sim_tx_block: .byte 0
up_calls: .byte 0
dn_calls: .byte 0
fast_calls: .byte 0
stock_calls: .byte 0
sim_fram: .byte 0xff, 0xff
	.align 2
key_dispatch_state: .word 0
bk_cfg: .space 3
bk_phase: .byte 0
