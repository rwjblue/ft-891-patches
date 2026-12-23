; MAIN 01-10: live RX Menu favorites. Private focus, not a fake F-LIST ID.
; The stock menu stepper uses the encoder's direction and magnitude. It
; selects the saved slot by menu index, not by the current band or mode.
	.h8300sx
	.include "include/menu_live.inc"
	.include "include/menu_recall.inc"
	.include "include/rx_guards.inc"
	.section .text
	.align 2
	.global _fav_recall_menu
	.global _fav_recall_auto_pwr
	.global _fav_live_turn
	.global _fav_live_tick
	.global _fav_live_key
	.global _fav_live_frame
	.global live_rx, live_active

; Optional caller ABI (FPW1 at 0x44000): r0l = validated menu index, clobbers er0-er3.
; Call only for a recognized RX gesture. Caller owns key suppression/beep.
_fav_recall_menu:
	jsr	@live_supported:24
	beq	.Lopen_direct:8
	; All other entries are browse-only, including reset and versions.
	MENU_RECALL_OPEN_BROWSE
	rts
.Lopen_direct:
	mov.b	#0x50, r1h		; direct live Menu tag
	bra	.Lopen_tagged:8

; Optional caller ABI (FDP1 at 0x43ff0): r0l = resolved power index (0x84..0x89).
; Opens live RX power editing with tag 0x51 so the toast shows "AUTO:..." + "W".
_fav_recall_auto_pwr:
	cmp.b	#0x84, r0l
	blo	.Ldeny:8
	cmp.b	#0x89, r0l
	bhi	.Ldeny:8
	mov.b	#0x51, r1h		; auto-resolved TOOL:PWR tag
.Lopen_tagged:
	mov.b	r0l, r1l
	jsr	@live_rx:24
	beq	.Ldeny:8
	; Don't replay movement sampled before the shortcut.
	mov.b	@panel_enc2_raw:24, r0l
	mov.b	r0l, @multi_knob_prev_raw:24
	mov.w	r1, @live_focus:24
.Lrefresh:
	mov.w	#300, r0		; ~3 seconds, renewed on a turn
	mov.w	r0, @live_ticks:24
.Ldeny:
	rts

; Return zero (Z set) off the normal RX screen. Recheck before each edit,
; not just at recall, and drop ownership at the start of a TX transition.
; Preserves er1..er6 (required by _fav_live_tick and fk_idle).
live_rx:
	RX_GUARD_CALL_PRESERVE_ER23 live_rx_guards, live_rx_guard_walk
	rts
.Lunsafe:
	sub.b	r0l, r0l
	rts

; Return Z set for a vetted Menu index. Keep the same allowlist for both
; opening and using the focus; never dispatch an arbitrary scratch byte.
live_supported:
	cmp.b	#0x0c, r0l		; 04-01 KEYER TYPE
	beq	.Lresult:8
	cmp.b	#0x62, r0l		; 11-07 SSB BFO (global)
	beq	.Lresult:8
	cmp.b	#0x84, r0l		; 16-01 through 16-06 only
	blo	.Lresult:8		; out of range: Z already clear
	cmp.b	#0x89, r0l
	bhi	.Lresult:8
	cmp.b	r0l, r0l		; in range: set Z, preserve index
.Lresult:
	rts

; Z clear only for an exact live tag (0x50 direct, 0x51 auto power, 0x52 Menu Bus) and running timer.
live_active:
	mov.w	@live_focus:24, r0
	beq	.Lresult:8		; idle fast path: 0x0000 -> r0=0, Z=1
	cmp.b	#0x50, r0h
	beq	.Lchk_direct:8
	cmp.b	#0x52, r0h
	beq	.Lchk_mb:8
	cmp.b	#0x51, r0h
	bne	.Lunsafe:8
	cmp.b	#0x84, r0l
	blo	.Lunsafe:8
	cmp.b	#0x89, r0l
	bhi	.Lunsafe:8
	bra	.Lchk_timer:8
.Lchk_mb:
	cmp.b	#96, r0l
	bhs	.Lunsafe:8
	bra	.Lchk_timer:8
.Lchk_direct:
	jsr	@live_supported:24
	bne	.Lunsafe:8
.Lchk_timer:
	mov.w	@live_ticks:24, r0
	rts
live_close:
	sub.l	er0, er0
	mov.l	er0, @live_focus:24
	rts

; Drop an orphaned F-LIST favorite temp-focus bit (0xff2024 bit 1) once
; neither the stock toast nor aux DSP bar is open. Never touch shift-multi's
; 0xfe sentinel (or any non-F-LIST ID > 0x2a). Clobbers r0.
clear_stale_temp_focus:
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	beq	.Lcstf_done:8
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0x2a, r0l
	bhi	.Lcstf_done:8
	mov.w	@softkey_focus_timer:24, r0
	bne	.Lcstf_done:8
	mov.w	@panel_popup_aux_timer:24, r0
	bne	.Lcstf_done:8
	bclr	#1, @cw_edit_and_list_flags:24
.Lcstf_done:
	rts

; Wrap the slow tick without borrowing or rearming the stock focus timer.
_fav_live_tick:
	mov.l	er0, @-er7
	mov.w	@live_focus:24, r0
	beq	.Ltick_done:8
	jsr	@live_active:24
	beq	.Ltick_done:8
	jsr	@live_rx:24
	beq	.Lexpire:8
	mov.w	@live_ticks:24, r0
	dec.w	#1, r0
	beq	.Lexpire:8
	mov.w	r0, @live_ticks:24
	bra	.Ltick_done:8
.Lexpire:
	jsr	@live_close:24
.Ltick_done:
	jsr	@clear_stale_temp_focus:24
	mov.l	@er7+, er0
	jmp	@softkey_focus_timer_tick:24

; modal_key[2]: the original chord's release is not a new press. A fresh
; MULTI push or F tap dismisses; other keys cancel then dispatch normally.
_fav_live_key:
	cmp.b	#0, r0h
	bne	.Lpass:8
	mov.b	r0l, r1l
	jsr	@live_active:24
	beq	.Lpass:8
	jsr	@live_close:24
	cmp.b	#1, r1l
	bhi	.Lpass:8
	bset	#0, @key_event_flags:24
	mov.b	#1, r0l
	rts
.Lpass:
	sub.b	r0l, r0l
	rts

; Intercept the shared route before the shift-multi hook at 0x00b98c.
; The original dispatch tail clears the step count on both paths.
_fav_live_turn:
	stm.l	er0-er3, @-er7
	jsr	@live_active:24
	beq	.Lstock:8
	jsr	@live_rx:24
	beq	.Lcancel:8
	mov.w	@live_focus:24, r0
	cmp.b	#0x52, r0h
	beq	.Lturn_mb:8
	bsr	fav_menu_edit_and_save:16
	jsr	@.Lrefresh:24
	bra	.Lconsumed:8
.Lturn_mb:
	jsr	@fav_live_turn_mb:24
	beq	.Lcancel:8
	jsr	@.Lrefresh:24
	bra	.Lconsumed:8
.Lcancel:
	jsr	@live_close:24
.Lconsumed:
	ldm.l	@er7+, er0-er3
	jmp	@multi_knob_finish:24
.Lstock:
	jsr	@clear_stale_temp_focus:24
	; Preserve temporary F-LIST focus (0xff2024 bit 1) across stock
	; multi_knob_adjust_dispatch: toast adjusters call
	; softkey_clear_temp_and_arm (0x00bcb6), clearing bit 1 after one click
	; while rearming softkey_focus_timer.
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	beq	.Lstock_tail:8
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0x2a, r0l
	bhi	.Lstock_tail:8
	mov.w	@softkey_focus_timer:24, r1
	beq	.Lstock_tail:8
	mov.b	r0l, r1l
	mov.w	r1, @-er7
	jsr	@multi_knob_clear_temp_toast:24
	jsr	@multi_knob_route_continue:24
	mov.w	@er7+, r1
	mov.w	@softkey_focus_timer:24, r0
	beq	.Lstock_done:8
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf8, r0l
	bne	.Lstock_done:8
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	r1l, r0l
	bne	.Lstock_done:8
	bset	#1, @cw_edit_and_list_flags:24
.Lstock_done:
	ldm.l	@er7+, er0-er3
	rts
.Lstock_tail:
	ldm.l	@er7+, er0-er3
	jsr	@multi_knob_clear_temp_toast:24
	jmp	@multi_knob_route_continue:24

; Display Bus slot 0. Change only the center box and its flag. The
; stock top-center warning is left intact and renders after this box.
_fav_live_frame:
	mov.w	@live_focus:24, r0
	beq	.Lframe_done:8
	jsr	@live_active:24
	beq	.Lframe_done:8
	jsr	@live_rx:24
	beq	.Lframe_done:8
	mov.w	@live_focus:24, r0	; r0h = 0x50 (direct), 0x51 (auto), or 0x52 (Menu Bus)
	mov.l	#live_box, er3
	cmp.b	#0x52, r0h
	beq	.Lframe_mb:8
	and.b	#0x01, r0h		; r0h = 0 (direct) or 1 (auto)
	jmp	@_fav_format_menu_toast:24
.Lframe_mb:
	jmp	@fav_live_frame_mb:24
.Lframe_done:
	rts

	MENU_LIVE_DEFINE_EDIT_AND_SAVE fav_menu_edit_and_save
	RX_GUARD_DEFINE_WALKER live_rx_guard_walk

	.section .rodata
	.align 2
live_rx_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_SCREEN_BASE
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf8
	RX_GUARD_END
