; H8SX CPU simulator test harness for patches/ssb-bfo-shortcut/entry.s.
;
; Links against the real entry.s object file, provides RAM symbols in .bss and
; instrumented stubs for beep_long_hold_confirm and key_multi_press_dispatch,
; and exits 0 on pass or a non-zero test code on failure.

	.h8300sx

	.section .bss
	.align 4
	.global debounced_key_matrix
debounced_key_matrix:
	.space 4

	.global active_key_code
active_key_code:
	.space 1
	.global panel_special_mode_flags
panel_special_mode_flags:
	.space 1
	.global radio_mode_flags
radio_mode_flags:
	.space 1
	.global panel_popup_screen_flags
panel_popup_screen_flags:
	.space 1
	.global cw_edit_and_list_flags
cw_edit_and_list_flags:
	.space 1
	.global panel_list_screen_flags
panel_list_screen_flags:
	.space 1
	.global key_event_flags
key_event_flags:
	.space 1
	.global menu_selected_index
menu_selected_index:
	.space 1
	.global menu_cursor_row
menu_cursor_row:
	.space 1

	.align 4
beep_calls:
	.space 1
stock_calls:
	.space 1
	.align 4
saved_sp:
	.space 4
stock_seen_er0:
	.space 4

	.section .text
	.align 2

; Stub: record call and aggressively clobber er0..er3 + CCR to prove entry.s
; preserves caller registers and CCR across the stock helper call.
	.global beep_long_hold_confirm
beep_long_hold_confirm:
	mov.b	@beep_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @beep_calls:24
	mov.l	#0xdeadbeef, er0
	mov.l	#0x11111111, er1
	mov.l	#0x22222222, er2
	mov.l	#0x33333333, er3
	ldc.b	#0x00, ccr
	rts

; Stub: record pass-through entry and capture incoming er0 before return.
	.global key_multi_press_dispatch
key_multi_press_dispatch:
	mov.l	er0, @stock_seen_er0:24
	mov.b	@stock_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_calls:24
	mov.l	@stock_seen_er0:24, er0
	rts

; Reset all simulated MAIN RAM variables to a clean [F]+[CLAR] normal-mode state.
reset_chord_state:
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x12000000, er0
	mov.l	er0, @debounced_key_matrix:24
	sub.b	r0l, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.b	r0l, @panel_list_screen_flags:24
	mov.b	r0l, @beep_calls:24
	mov.b	r0l, @stock_calls:24
	mov.b	#0x26, r0l		; unrelated bits + stale menu edit bit 2
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#0x1a, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	#0x15, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	#0x03, r0l
	mov.b	r0l, @menu_cursor_row:24
	rts

; Helper: verify passthrough happened cleanly with sentinel er0..er3 and SP.
; Expects test failure code in r5l on failure.
run_expect_passthrough:
	mov.l	er7, @saved_sp:24
	mov.l	#0xa1a2a3a4, er0
	mov.l	#0xb1b2b3b4, er1
	mov.l	#0xc1c2c3c4, er2
	mov.l	#0xd1d2d3d4, er3
	jsr	@_ssb_bfo_shortcut

	mov.l	@saved_sp:24, er6
	cmp.l	er6, er7
	bne	.Lfail_code
	cmp.l	#0xa1a2a3a4, er0
	bne	.Lfail_code
	cmp.l	#0xb1b2b3b4, er1
	bne	.Lfail_code
	cmp.l	#0xc1c2c3c4, er2
	bne	.Lfail_code
	cmp.l	#0xd1d2d3d4, er3
	bne	.Lfail_code

	mov.l	@stock_seen_er0:24, er0
	cmp.l	#0xa1a2a3a4, er0
	bne	.Lfail_code

	mov.b	@stock_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_code
	mov.b	@beep_calls:24, r0l
	bne	.Lfail_code
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x15, r0l
	bne	.Lfail_code
	mov.b	@menu_cursor_row:24, r0l
	cmp.b	#0x03, r0l
	bne	.Lfail_code
	mov.b	@key_event_flags:24, r0l
	cmp.b	#0x1a, r0l
	bne	.Lfail_code
	rts

.Lfail_code:
	mov.b	r5l, r0l
	add.l	#4, er7			; discard return address to _main
	rts

	.global _main
_main:
	; --- Test 1: Happy path ([F] + [CLAR] in normal mode) ---
	jsr	@reset_chord_state
	mov.l	er7, @saved_sp:24
	mov.l	#0x12345678, er0
	mov.l	#0x23456789, er1
	mov.l	#0x3456789a, er2
	mov.l	#0x456789ab, er3
	mov.l	#0x56789abc, er4
	mov.l	#0x6789abcd, er5
	mov.l	#0x789abcde, er6
	jsr	@_ssb_bfo_shortcut

	cmp.l	#0x12345678, er0
	bne	.Lfail_4:16
	mov.l	@saved_sp:24, er0
	cmp.l	er0, er7
	bne	.Lfail_1:16
	cmp.l	#0x23456789, er1
	bne	.Lfail_2:16
	cmp.l	#0x3456789a, er2
	bne	.Lfail_2:16
	cmp.l	#0x456789ab, er3
	bne	.Lfail_2:16
	cmp.l	#0x56789abc, er4
	bne	.Lfail_2:16
	cmp.l	#0x6789abcd, er5
	bne	.Lfail_2:16
	cmp.l	#0x789abcde, er6
	bne	.Lfail_2:16

	; Verify RAM updates & stub call counts.
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x62, r0l
	bne	.Lfail_5:16
	mov.b	@menu_cursor_row:24, r0l
	bne	.Lfail_6:16
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x2a, r0l		; bit 2 cleared, bit 3 set, bits 5 & 1 kept
	bne	.Lfail_7:16
	mov.b	@key_event_flags:24, r0l
	cmp.b	#0x1b, r0l		; bit 0 set, prior bits kept
	bne	.Lfail_8:16
	mov.b	@beep_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@stock_calls:24, r0l
	bne	.Lfail_10:16

	; --- Test 2: Wrong active_key_code ([A] = 2) passes through ---
	jsr	@reset_chord_state
	mov.b	#2, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	#11, r5l
	jsr	@run_expect_passthrough

	; --- Test 3: Wrong key matrix ([F] + [BAND] = 0x02080000) passes through ---
	jsr	@reset_chord_state
	mov.l	#0x02080000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#12, r5l
	jsr	@run_expect_passthrough

	; --- Test 4: Extra mic key bit in matrix byte 3 passes through ---
	jsr	@reset_chord_state
	mov.l	#0x12000001, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#13, r5l
	jsr	@run_expect_passthrough

	; --- Test 5: Write/LED test mode guard (panel_special_mode_flags bit 7) ---
	jsr	@reset_chord_state
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	mov.b	#14, r5l
	jsr	@run_expect_passthrough

	; --- Test 6: Service alignment guard (radio_mode_flags bit 7) ---
	jsr	@reset_chord_state
	mov.b	#0xa6, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#15, r5l
	jsr	@run_expect_passthrough

	; --- Test 7: Already-in-menu guard (radio_mode_flags bit 3) ---
	jsr	@reset_chord_state
	mov.b	#0x2e, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#16, r5l
	jsr	@run_expect_passthrough

	; --- Test 8: Factory reset popup guard (radio_mode_flags bit 0) ---
	jsr	@reset_chord_state
	mov.b	#0x27, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#17, r5l
	jsr	@run_expect_passthrough

	; --- Test 9: Popup active guard (F-LIST bit 7, Mode bit 5) ---
	jsr	@reset_chord_state
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#18, r5l
	jsr	@run_expect_passthrough

	jsr	@reset_chord_state
	mov.b	#0x20, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#19, r5l
	jsr	@run_expect_passthrough

	; --- Test 10: CW text editor guard (cw_edit_and_list_flags bit 7) ---
	jsr	@reset_chord_state
	mov.b	#0x80, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.b	#20, r5l
	jsr	@run_expect_passthrough

	; --- Test 11: Memory list & QMB list guards (panel_list_screen_flags bits 7 & 4) ---
	jsr	@reset_chord_state
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_list_screen_flags:24
	mov.b	#21, r5l
	jsr	@run_expect_passthrough

	jsr	@reset_chord_state
	mov.b	#0x10, r0l
	mov.b	r0l, @panel_list_screen_flags:24
	mov.b	#22, r5l
	jsr	@run_expect_passthrough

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
.Lfail_5:
	mov.b	#5, r0l
	rts
.Lfail_6:
	mov.b	#6, r0l
	rts
.Lfail_7:
	mov.b	#7, r0l
	rts
.Lfail_8:
	mov.b	#8, r0l
	rts
.Lfail_9:
	mov.b	#9, r0l
	rts
.Lfail_10:
	mov.b	#10, r0l
	rts
