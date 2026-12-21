/*
 * H8SX CPU simulator test for patches/band-key (MAIN 01-10, key-bus).
 *
 * Verifies:
 *   1. Default PICKER passes through; selecting UP-DN enables band stepping.
 *   2. _bk_fast_press + _bk_chord_multi (twice) + _bk_fast_release steps DOWN
 *      twice, re-arms State 1 / key 12, and does not toggle FAST on release.
 *   3. _bk_fast_press + _bk_fast_long + _bk_fast_release toggles FAST once.
 *   4. Screen guard (Menu/popup open) passes through without stepping or toggling.
 *   5. Menu 19-05 SET 0 (PICKER) + COMMIT writes FRAM 0x5b6a and passes through.
 */

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.global _main, fram_read_block, fram_write_block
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

tx_ready_gate:
	mov.b	@sim_tx_block:24, r0l
	rts

band_step_worker:
	mov.l	#0xdead4444, er4	; simulate stock handler clobbering ER4/ER6
	mov.l	#0xdead6666, er6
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
	mov.l	#0xbeef4444, er4	; simulate callee clobbering ER4/ER6
	mov.l	#0xbeef6666, er6
	mov.b	@fast_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fast_calls:24
	rts

_main:
	mov.l	#0x11114444, er4
	mov.l	#0x22225555, er5
	mov.l	#0x33336666, er6

	; Test 1: Erased FRAM defaults to PICKER. Pass BAND through without stepping.
	mov.b	#11, r0l
	jsr	@_bk_band_release:24
	cmp.b	#0, r0l
	bne	.Lfail_1:16
	mov.b	@up_calls:24, r0l
	bne	.Lfail_1:16

	; Select UP-DN. BAND steps UP and preserves ER4..ER6 across band_step_worker.
	mov.b	#MB_OP_SET, r0l
	mov.b	#1, r0h
	jsr	@_bk_menu_ops:24
	mov.b	#11, r0l
	jsr	@_bk_band_release:24
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	cmp.l	#0x11114444, er4
	bne	.Lfail_1:16
	cmp.l	#0x22225555, er5
	bne	.Lfail_1:16
	cmp.l	#0x33336666, er6
	bne	.Lfail_1:16
	mov.b	@up_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16

	; Test 2: FAST press -> two FAST+BAND chords -> FAST release: 2 DOWN, 0 FAST toggles.
	mov.b	#12, r0l
	jsr	@_bk_fast_press:24
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	mov.l	#0x00180000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#2, r0l
	mov.b	r0l, @key_dispatch_state:24
	mov.b	#12, r0l
	jsr	@_bk_chord_multi:24
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	mov.b	@key_dispatch_state:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	mov.b	@active_key_code:24, r0l
	cmp.b	#12, r0l
	bne	.Lfail_2:16
	mov.b	#12, r0l
	jsr	@_bk_chord_multi:24
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	mov.b	@dn_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_2:16
	mov.b	#12, r0l
	jsr	@_bk_fast_release:24
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	mov.b	@fast_calls:24, r0l
	bne	.Lfail_2:16

	; Test 3: FAST alone (including long-hold reload) -> toggles FAST once.
	mov.b	#12, r0l
	jsr	@_bk_fast_press:24
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	sub.b	r0l, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.b	#12, r0l
	jsr	@_bk_fast_long:24
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@key_hold_timer:24, r0l
	cmp.b	#200, r0l
	bne	.Lfail_3:16
	mov.b	#12, r0l
	jsr	@_bk_fast_release:24
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@fast_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	cmp.l	#0x11114444, er4
	bne	.Lfail_3:16
	cmp.l	#0x22225555, er5
	bne	.Lfail_3:16
	cmp.l	#0x33336666, er6
	bne	.Lfail_3:16

	; Test 4: Menu open (radio_mode_flags bit 3) blocks UP-DN interception.
	mov.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#12, r0l
	jsr	@_bk_fast_press:24
	cmp.b	#0, r0l
	bne	.Lfail_4:16
	mov.b	#11, r0l
	jsr	@_bk_band_release:24
	cmp.b	#0, r0l
	bne	.Lfail_4:16
	sub.b	r0l, r0l
	mov.b	r0l, @radio_mode_flags:24

	; Test 5: Menu 19-05 SET 0 (PICKER) + COMMIT persists [0xa8, 0] and passes through.
	mov.b	#MB_OP_SET, r0l
	mov.b	#0, r0h
	jsr	@_bk_menu_ops:24
	cmp.b	#0, r0l
	bne	.Lfail_5:16
	mov.b	#MB_OP_COMMIT, r0l
	jsr	@_bk_menu_ops:24
	mov.b	@sim_fram:24, r0l
	cmp.b	#0xa8, r0l
	bne	.Lfail_5:16
	mov.b	@sim_fram+1:24, r0l
	bne	.Lfail_5:16
	mov.b	#11, r0l
	jsr	@_bk_band_release:24
	cmp.b	#0, r0l
	bne	.Lfail_5:16
	mov.b	#12, r0l
	jsr	@_bk_fast_press:24
	cmp.b	#0, r0l
	bne	.Lfail_5:16

	sub.b	r0l, r0l
	rts

.Lfail_1: mov.b #1, r0l
	rts
.Lfail_2: mov.b #2, r0l
	rts
.Lfail_3: mov.b #3, r0l
	rts
.Lfail_4: mov.b #4, r0l
	rts
.Lfail_5: mov.b #5, r0l
	rts

	.data
	.align 2
	.global band_step_flags, radio_mode_flags, cw_edit_and_list_flags
	.global panel_popup_screen_flags, panel_list_screen_flags
	.global panel_test_mode_flags, panel_special_mode_flags
	.global key_dispatch_state, active_key_code, key_hold_timer
	.global debounced_key_matrix, bk_cfg, bk_phase
band_step_flags: .byte 0
radio_mode_flags: .byte 0
cw_edit_and_list_flags: .byte 0
panel_popup_screen_flags: .byte 0
panel_list_screen_flags: .byte 0
panel_test_mode_flags: .byte 0
panel_special_mode_flags: .byte 0
	.align 2
key_dispatch_state: .byte 0
active_key_code: .byte 0
key_hold_timer: .byte 0
sim_tx_block: .byte 0
up_calls: .byte 0
dn_calls: .byte 0
fast_calls: .byte 0
sim_fram: .byte 0xff, 0xff
	.align 2
debounced_key_matrix: .long 0
bk_cfg: .space 3
bk_phase: .byte 0
