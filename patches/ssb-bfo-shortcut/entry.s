; FT-891 MAIN 01-10: [F] + [CLAR] shortcut to menu 11-07 SSB BFO.
;
; Hooked from key_dispatch_hook (0x00cf8c, replacing the 4-byte tail-jump to
; key_multi_press_dispatch). When [F] is held first (active_key_code == 1) and
; [CLAR] is tapped while in normal operating mode, jumps directly to numbered
; menu 11-07 SSB BFO (zero-based index 0x62, row 0) with a confirmation beep.
; Every other chord or UI mode passes straight through to stock
; key_multi_press_dispatch with general-purpose registers and SP untouched.

	.h8300sx
	.section .text
	.align 2
	.global _ssb_bfo_shortcut

_ssb_bfo_shortcut:
	mov.l	er0, @-er7

	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lpassthrough:16

	mov.l	@debounced_key_matrix:24, er0
	cmp.l	#0x12000000, er0
	bne	.Lpassthrough:16

	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lpassthrough:16

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lpassthrough:16

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	bne	.Lpassthrough:16

	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lpassthrough:16

	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lpassthrough:16

	mov.b	#0x62, r0l
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	mov.b	r0l, @menu_cursor_row:24

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0xfb, r0l
	or.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24

	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	jsr	@beep_long_hold_confirm:24
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1

	mov.l	@er7+, er0
	rts

.Lpassthrough:
	mov.l	@er7+, er0
	jmp	@key_multi_press_dispatch:24
