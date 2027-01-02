; FT-891 MAIN 01-10: Menu Bus interactive 0x40 sub-screen extension (ABI 1).
;
; Placed in erased MAIN flash at 0x54c00. Keeps radio_mode_flags bit 3 (Menu
; active) and bit 2 (Menu edit) SET while a consumer sub-screen is active so:
;   - menu_selected_index and menu_cursor_row are preserved automatically;
;   - MULTI turn/push, CLAR push, [F] back, and 0x40 Menu screen builds route
;     through menu-bus's existing hooks with 0 key-bus slots and 0 PANEL edits;
;   - hotkey binders (softkey-pages, menu-favorites, shift-multi) stay inactive
;     because they require Menu browse mode (bit 3 = 1, bit 2 = 0);
;   - [F] returns cleanly to the exact 19-xx row without corrupting stock FRAM,
;     and a second [F] exits Menu normally.

	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.global _mb_enter_edit_mode
	.global _mb_f_key_hook
	.global _mb_subscreen_build_screen
	.global _mb_subscreen_turn
	.global _mb_subscreen_multi
	.global _mb_subscreen_clar
	.global _mb_subscreen_abort

; Validate active sub-screen state: bit 2 set, mb_edit_state == MB_EDIT_SUBSCREEN,
; slot valid, and MB_FLAG_SUBSCREEN (0x40) set on descriptor.
; Returns ER0 = desc ptr (Z=0) or 0 (Z=1). Preserves ER4..ER6.
mb_subscreen_lookup:
	btst	#2, @radio_mode_flags:24
	beq	.Lsub_none:8
	mov.b	@mb_edit_state:24, r0l
	cmp.b	#MB_EDIT_SUBSCREEN, r0l
	bne	.Lsub_none:8
	mov.b	@mb_edit_slot:24, r0l
	jsr	@mb_get_slot_by_k:24
	mov.l	er0, er0
	beq	.Lsub_none:8
	mov.b	@(MB_OFF_KIND_FLAGS:16, er0), r1l
	btst	#6, r1l			; MB_FLAG_SUBSCREEN (0x40)
	beq	.Lsub_none:8
	mov.l	er0, er0		; guarantee Z=0
	rts
.Lsub_none:
	sub.l	er0, er0		; Z=1
	rts

; ---------------------------------------------------------------------------
; Hook (0x0043a2 jmp _mb_enter_edit_mode):
;   Runs right after stock `bset #2, @0xff2023:32` when pressing MULTI in Menu
;   browse. Clears mb_edit_state defensively, checks for MB_FLAG_SUBSCREEN on
;   19-xx items, and invokes MB_OP_SUBSCREEN_ENTER (op 4).
; ---------------------------------------------------------------------------
_mb_enter_edit_mode:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	sub.b	r0l, r0l
	mov.b	r0l, @mb_edit_state:24

	mov.b	@menu_selected_index:24, r0l
	cmp.b	#MENU_BUS_STOCK_COUNT, r0l
	blo	.Lenter_done:16
	add.b	#(256 - MENU_BUS_STOCK_COUNT), r0l
	jsr	@mb_nth_slot:24		; er0 = desc, r1l = slot_k
	mov.l	er0, er4
	beq	.Lenter_done:16
	mov.b	r1l, r5l

	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#6, r0l			; MB_FLAG_SUBSCREEN
	beq	.Lenter_done:16

	mov.b	#MB_OP_SUBSCREEN_ENTER, r0l
	sub.b	r0h, r0h
	mov.l	er4, er1
	jsr	@mb_call_op:24
	mov.b	r0l, r0l
	beq	.Lenter_refuse:8

	mov.b	#MB_EDIT_SUBSCREEN, r0l
	mov.b	r0l, @mb_edit_state:24
	mov.b	r5l, @mb_edit_slot:24
	bra	.Lenter_done:8

.Lenter_refuse:
	bclr	#2, @radio_mode_flags:24

.Lenter_done:
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	jmp	@menu_multi_done:24

; ---------------------------------------------------------------------------
; Hook (0x004d6a jsr _mb_f_key_hook):
;   Intercepts `jsr panel_popup_close_all_and_save (0x0040f4)` in [F] key
;   dispatch. When a sub-screen is active, keeps bit 3 set (Menu stays open),
;   dispatches MB_KEY_F to the consumer (closing sub-screen back to the exact
;   19-xx row on return 0), and returns with Carry SET so stock `bcs 0x004dfe`
;   beeps, sets key_flags bit 0 (suppressing [F] release), and returns.
;   Otherwise tail-jumps to stock panel_popup_close_all_and_save (0x0040f4).
; ---------------------------------------------------------------------------
_mb_f_key_hook:
	stm.l	er0-er3, @-er7
	stm.l	er4-er6, @-er7

	btst	#3, @radio_mode_flags:24
	beq	.Lf_normal_exit:16
	bsr	mb_subscreen_lookup:16
	mov.l	er0, er4
	beq	.Lf_normal_exit:16

	mov.b	#MB_OP_SUBSCREEN_KEY, r0l
	mov.b	#MB_KEY_F, r0h
	mov.l	er4, er1
	jsr	@mb_call_op:24
	mov.b	r0l, r0l
	bne	.Lf_handled:8

	bclr	#2, @radio_mode_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @mb_edit_state:24
	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#5, r0l			; MB_FLAG_VFO_REFRESH
	beq	.Lf_handled:8
	jsr	@vfo_mark_full_refresh:24

.Lf_handled:
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
	orc	#0x01, ccr		; Carry = 1 -> stock bcs 0x004dfe (beep + suppress release)
	rts

.Lf_normal_exit:
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
	jmp	@panel_popup_close_all_and_save:24

; ---------------------------------------------------------------------------
; Render active sub-screen into the 0x40 Menu frame.
; Entered via jmp from _mb_build_menu_screen with ER4..ER6 already on stack.
; ---------------------------------------------------------------------------
_mb_subscreen_build_screen:
	bsr	mb_subscreen_lookup:16
	mov.l	er0, er4
	beq	.Lsub_bld_fallback:16
	mov.l	er4, @-er7

	jsr	@panel_buf_clear_183:24
	jsr	@panel_tx_buf_clear_500:24
	mov.b	#0x40, r0l
	mov.b	r0l, @panel_screen_stage_buf:24
	mov.l	#panel_operating_stage_payload, er2
	jsr	@panel_build_operating_payload:24
	mov.l	#panel_operating_stage_payload, er1
	mov.l	#panel_screen_stage_buf+1, er2
	mov.b	#0xb6, r0h
	jsr	@memcpy_bytes:24

	mov.l	@er7+, er4

	; Clear ext[0] (cursor/invert, odd 0xff2601) and ext[1] (default dots, 0xff2602),
	; then space-fill 4x50 rows (0xff2603..0xff26ca). Use byte stores (odd alignment).
	sub.b	r0l, r0l
	mov.b	r0l, @panel_screen_stage_buf+0xb7:24
	mov.b	r0l, @panel_screen_stage_buf+0xb8:24
	mov.l	#panel_screen_stage_buf+0xb9, er2
	mov.b	#200, r1l
	mov.b	#0x20, r1h
.Lsub_sp_loop:
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lsub_sp_loop:8

	mov.b	#MB_OP_SUBSCREEN_RENDER, r0l
	sub.b	r0h, r0h
	mov.l	er4, er1
	mov.l	#panel_screen_stage_buf+0xb7, er3
	jsr	@mb_call_op:24

	ldm.l	@er7+, er4-er6
	rts

.Lsub_bld_fallback:
	sub.b	r0l, r0l
	mov.b	r0l, @mb_edit_state:24
	ldm.l	@er7+, er4-er6
	jmp	@_mb_build_menu_screen:24

; ---------------------------------------------------------------------------
; MULTI turn while sub-screen is active (called from _mb_edit_step).
; ---------------------------------------------------------------------------
_mb_subscreen_turn:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	bsr	mb_subscreen_lookup:16
	mov.l	er0, er4
	beq	.Lsub_turn_done:16

	sub.b	r0h, r0h		; 0 = CW
	btst	#2, @band_step_flags:24
	beq	.Lsub_turn_call:8
	mov.b	#1, r0h			; 1 = CCW
.Lsub_turn_call:
	mov.b	#MB_OP_SUBSCREEN_TURN, r0l
	mov.l	er4, er1
	jsr	@mb_call_op:24

.Lsub_turn_done:
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; MULTI push (_mb_subscreen_multi) and CLAR push (_mb_subscreen_clar).
; ---------------------------------------------------------------------------
_mb_subscreen_multi:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7
	mov.b	#MB_KEY_MULTI, r5l
	bra	.Lsub_key_common:8

_mb_subscreen_clar:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7
	mov.b	#MB_KEY_CLAR, r5l

.Lsub_key_common:
	bsr	mb_subscreen_lookup:16
	mov.l	er0, er4
	beq	.Lsub_key_done:16

	mov.b	#MB_OP_SUBSCREEN_KEY, r0l
	mov.b	r5l, r0h
	mov.l	er4, er1
	jsr	@mb_call_op:24
	mov.b	r0l, r0l
	bne	.Lsub_key_done:8

	bclr	#2, @radio_mode_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @mb_edit_state:24
	mov.b	@(MB_OFF_KIND_FLAGS:16, er4), r0l
	btst	#5, r0l			; MB_FLAG_VFO_REFRESH
	beq	.Lsub_key_done:8
	jsr	@vfo_mark_full_refresh:24

.Lsub_key_done:
	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts

; ---------------------------------------------------------------------------
; Unconditional abort teardown (called from _mb_save_cursor_safe on forced
; Menu close via panel_popup_close_all_and_save, e.g. PTT/TX).
; Preserves all registers and CCR.
; ---------------------------------------------------------------------------
_mb_subscreen_abort:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	stm.l	er4-er6, @-er7

	bsr	mb_subscreen_lookup:16
	mov.l	er0, er4
	beq	.Lsub_abort_clear:8

	mov.b	#MB_OP_SUBSCREEN_KEY, r0l
	mov.b	#MB_KEY_ABORT, r0h
	mov.l	er4, er1
	jsr	@mb_call_op:24

.Lsub_abort_clear:
	bclr	#2, @radio_mode_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @mb_edit_state:24

	ldm.l	@er7+, er4-er6
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts
