; H8SX CPU simulator test harness for patches/key-bus/entry.s.
;
; Verifies real H8SX assembly execution in GNU h8300-elf-run:
;   1. Erased (0xffffffff) and null (0x00000000) slots pass through to stock.
;   2. Populated press/short_release/long_hold/multi_press slots invoke the
;      handler with key_code in r0l and preserve er0..er3 across the call.
;   3. Handler returning r0l == 0 falls through cleanly to stock.
;   4. [F] + key across bytes 0..3 dispatches through f_chord[second_key],
;      rejects 3-key holds, and falls back to multi_press[1] then stock.
;   5. Out-of-range key_code (>= 32) passes through cleanly to stock.
;   6. When f_chord and f_preview are empty (0xffffffff or 0x00000000), [F]
;      preserves stock 1.0 s Menu hold and < 1.0 s F-LIST release timing
;      even when non-Shift slots (press/short/long/modal/turn) are populated.
;   7. When ANY f_chord or f_preview slot is populated (including boundary
;      slots f_chord[31] and f_preview[7]), [F] activates 2.0 s Menu long-hold,
;      250 ms peek-and-cancel release, and _kb_softkey_preview.

	.h8300sx

	.section .data
	.align 4
	.global key_bus_press_table
key_bus_press_table:
	.fill 32, 4, 0xffffffff

	.global key_bus_short_release_table
key_bus_short_release_table:
	.fill 32, 4, 0xffffffff

	.global key_bus_long_hold_table
key_bus_long_hold_table:
	.fill 32, 4, 0xffffffff

	.global key_bus_multi_press_table
key_bus_multi_press_table:
	.fill 32, 4, 0xffffffff

	.global key_bus_f_chord_table
key_bus_f_chord_table:
	.fill 32, 4, 0xffffffff

	.global key_bus_f_preview_table
key_bus_f_preview_table:
	.fill 8, 4, 0xffffffff

	.global key_bus_modal_key_table
key_bus_modal_key_table:
	.fill 8, 4, 0xffffffff
	.global key_bus_modal_key_ext_table
key_bus_modal_key_ext_table:
	.fill 8, 4, 0xffffffff
	.global key_bus_turn_table
key_bus_turn_table:
	.fill 8, 4, 0xffffffff
	.global multi_steps, band_step_flags
multi_steps: .byte 0
band_step_flags: .byte 0
	.text
	.global multi_continue, multi_finish, apo_timer_reset
	.global key_repeat_hold_dispatch, key_final_release_dispatch
apo_timer_reset:
	rts
multi_continue:
key_repeat_hold_dispatch:
key_final_release_dispatch:
	mov.b #42, r0l
	rts
multi_finish:
	mov.b #43, r0l
	rts

	.section .bss
	.align 4
	.global debounced_key_matrix
debounced_key_matrix:
	.space 4

	.global key_dispatch_state
key_dispatch_state:
	.space 1
	.global active_key_code
active_key_code:
	.space 1
	.global key_hold_timer
key_hold_timer:
	.space 1
	.global key_event_flags
key_event_flags:
	.space 1
	.global wait_display_flags
wait_display_flags:
	.space 1
	.global radio_mode_flags
radio_mode_flags:
	.space 1
	.global cw_edit_and_list_flags
cw_edit_and_list_flags:
	.space 1
	.global panel_popup_screen_flags
panel_popup_screen_flags:
	.space 1
	.global panel_list_screen_flags
panel_list_screen_flags:
	.space 1
	.global panel_tx_trigger_flags
panel_tx_trigger_flags: .space 1
	.global panel_test_mode_flags
panel_test_mode_flags: .space 1
	.global vfo_temp_and_tx_flags
vfo_temp_and_tx_flags: .space 1
	.global panel_special_mode_flags
panel_special_mode_flags:
	.space 1
	.global kb_f_hold_flags
kb_f_hold_flags:
	.space 1

	.align 4
sim_payload:
	.space 132

	.align 2
stock_press_calls:
	.space 1
stock_short_calls:
	.space 1
stock_long_calls:
	.space 1
stock_multi_calls:
	.space 1
stock_fmt_calls:
	.space 1
handler_calls:
	.space 1
handler_last_key:
	.space 1
handler_return_val:
	.space 1
multi_f_calls:
	.space 1
preview_calls:
	.space 1
modal_calls:
	.space 1
modal_last_key:
	.space 1
modal_last_phase:
	.space 1
modal_return_val:
	.space 1

	.section .text
	.align 2

; Stub stock dispatchers
	.global key_press_dispatch
key_press_dispatch:
	mov.b	@stock_press_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_press_calls:24
	rts

	.global key_short_release_dispatch
key_short_release_dispatch:
	mov.b	@stock_short_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_short_calls:24
	rts

	.global key_long_hold_dispatch
key_long_hold_dispatch:
	mov.b	@stock_long_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_long_calls:24
	rts

	.global key_multi_press_dispatch
key_multi_press_dispatch:
	mov.b	@stock_multi_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_multi_calls:24
	rts

; Stub stock panel_format_function_label: advances er2 by 6 bytes
	.global panel_format_function_label
panel_format_function_label:
	mov.b	@stock_fmt_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_fmt_calls:24
	add.l	#6, er2
	rts

; Test spy handler: records key_code, clobbers er1..er3 to test caller save
spy_handler:
	mov.b	r0l, @handler_last_key:24
	mov.b	@handler_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @handler_calls:24
	mov.l	#0xdeadbeef, er1
	mov.l	#0xcafebabe, er2
	mov.l	#0x12345678, er3
	mov.b	@handler_return_val:24, r0l
	rts

multi_f_handler:
	mov.b	@multi_f_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @multi_f_calls:24
	sub.b	r0l, r0l
	rts

; Preview spy: writes marker at payload[100] and clobbers er0..er3
preview_spy:
	mov.b	@preview_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @preview_calls:24
	mov.b	#0x83, r0l
	mov.b	r0l, @(100:16, er2)
	mov.l	#0xaaaaaaaa, er0
	mov.l	#0xbbbbbbbb, er1
	mov.l	#0xcccccccc, er2
	mov.l	#0xdddddddd, er3
	rts

; Modal spy: records (key, phase) and returns modal_return_val
modal_spy:
	mov.b	r0l, @modal_last_key:24
	mov.b	r0h, @modal_last_phase:24
	mov.b	@modal_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @modal_calls:24
	mov.b	@modal_return_val:24, r0l
	rts

	.global _main
_main:
	; 1. Erased slot passes through to stock press
	mov.b	#2, r0l
	mov.b	r0l, @active_key_code:24
	jsr	@_kb_key_press:24
	mov.b	@stock_press_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail1:16

	; 2. Null slot (0x00000000) passes through cleanly
	sub.l	er0, er0
	mov.l	er0, @key_bus_press_table+8:24
	jsr	@_kb_key_press:24
	mov.b	@stock_press_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail2:16

	; 3. Out-of-range active_key_code (32) passes through cleanly
	mov.b	#32, r0l
	mov.b	r0l, @active_key_code:24
	jsr	@_kb_long_hold:24
	mov.b	@stock_long_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail3:16

	; 4. Populated press[2] handler consumes event & preserves er0..er3
	mov.l	#spy_handler, er0
	mov.l	er0, @key_bus_press_table+8:24
	mov.b	#1, r0l
	mov.b	r0l, @handler_return_val:24
	mov.b	#2, r0l
	mov.b	r0l, @active_key_code:24

	mov.l	#0x11111111, er0
	mov.l	#0x22222222, er1
	mov.l	#0x33333333, er2
	mov.l	#0x44444444, er3
	jsr	@_kb_key_press:24
	cmp.l	#0x11111111, er0
	bne	.Lfail4:16
	cmp.l	#0x22222222, er1
	bne	.Lfail4:16
	cmp.l	#0x33333333, er2
	bne	.Lfail4:16
	cmp.l	#0x44444444, er3
	bne	.Lfail4:16
	mov.b	@handler_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail4:16
	mov.b	@handler_last_key:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail4:16
	mov.b	@stock_press_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail4:16

	; 5. Handler returning 0 falls through to stock
	sub.b	r0l, r0l
	mov.b	r0l, @handler_return_val:24
	jsr	@_kb_key_press:24
	mov.b	@handler_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail5:16
	mov.b	@stock_press_calls:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail5:16

	; 6. Short release & long hold tables
	mov.l	#spy_handler, er0
	mov.l	er0, @key_bus_short_release_table+12:24
	mov.l	er0, @key_bus_long_hold_table+20:24
	mov.b	#1, r0l
	mov.b	r0l, @handler_return_val:24

	mov.b	#3, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	#0x40, r0l
	mov.b	r0l, @key_event_flags:24
	jsr	@_kb_short_release:24
	mov.b	@key_event_flags:24, r0l
	cmp.b	#0x41, r0l
	bne	.Lfail6:16
	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	@handler_last_key:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail6:16
	mov.b	@stock_short_calls:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail6:16

	mov.b	#5, r0l
	mov.b	r0l, @active_key_code:24
	jsr	@_kb_long_hold:24
	mov.b	@handler_last_key:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail6:16
	mov.b	@stock_long_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail6:16

	; 6b. Empty f_chord + f_preview (erased + null) preserves stock [F] timing
	;     even with non-Shift slots and adjacent modal_key[0] populated!
	sub.l	er0, er0
	mov.l	er0, @key_bus_f_chord_table+16:24
	mov.l	er0, @key_bus_f_preview_table+8:24
	mov.l	#modal_spy, er0
	mov.l	er0, @key_bus_modal_key_table:24
	sub.b	r0l, r0l
	mov.b	r0l, @modal_return_val:24
	mov.b	r0l, @key_event_flags:24
	mov.b	r0l, @kb_f_hold_flags:24
	mov.b	#1, r0l
	mov.b	r0l, @key_dispatch_state:24
	mov.b	r0l, @active_key_code:24

	; Holding [F] at timer=100 (500 ms) skips preview & release opens F-LIST
	mov.b	#100, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.l	#sim_payload+118, er2
	jsr	@_kb_softkey_preview:24
	cmp.l	#sim_payload+124, er2
	bne	.Lfail17:16
	mov.b	@preview_calls:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail17:16
	jsr	@_kb_short_release:24
	mov.b	@stock_short_calls:24, r0l
	cmp.b	#1, r0l			; stock F-LIST opened (not suppressed)
	bne	.Lfail17:16
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	bne	.Lfail17:16
	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail17:16

	; Holding [F] to 1.0 s opens stock Menu immediately (no 2.0 s reload)
	sub.b	r0l, r0l
	mov.b	r0l, @key_hold_timer:24
	jsr	@_kb_long_hold:24
	mov.b	@stock_long_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail17:16
	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail17:16
	mov.b	@key_hold_timer:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail17:16

	; Restore modal_key[0] to erased and reset counters for remaining tests
	mov.l	#0xffffffff, er0
	mov.l	er0, @key_bus_modal_key_table:24
	mov.l	er0, @key_bus_f_chord_table+16:24
	mov.l	er0, @key_bus_f_preview_table+8:24
	sub.b	r0l, r0l
	mov.b	r0l, @modal_calls:24
	mov.b	r0l, @stock_short_calls:24
	mov.b	#1, r0l
	mov.b	r0l, @stock_long_calls:24

	; 6c. Populating ONLY boundary f_chord[31] activates 2.0 s hold & peek-cancel
	mov.l	#spy_handler, er0
	mov.l	er0, @key_bus_f_chord_table+124:24
	mov.b	#100, r0l
	mov.b	r0l, @key_hold_timer:24
	jsr	@_kb_short_release:24
	mov.b	@stock_short_calls:24, r0l
	cmp.b	#0, r0l			; suppressed by peek-and-cancel
	bne	.Lfail18:16
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	beq	.Lfail18:16
	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	r0l, @key_hold_timer:24
	jsr	@_kb_long_hold:24
	mov.b	@stock_long_calls:24, r0l
	cmp.b	#1, r0l			; extended to 2.0 s
	bne	.Lfail18:16
	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail18:16
	mov.b	@key_hold_timer:24, r0l
	cmp.b	#200, r0l
	bne	.Lfail18:16
	mov.l	#0xffffffff, er0
	mov.l	er0, @key_bus_f_chord_table+124:24
	sub.b	r0l, r0l
	mov.b	r0l, @kb_f_hold_flags:24

	; 6d. Populating ONLY boundary f_preview[7] activates 2.0 s hold & preview
	mov.l	#preview_spy, er0
	mov.l	er0, @key_bus_f_preview_table+28:24
	mov.b	#150, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.l	#sim_payload+118, er2
	jsr	@_kb_softkey_preview:24
	mov.b	@preview_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail19:16
	sub.b	r0l, r0l
	mov.b	r0l, @key_hold_timer:24
	jsr	@_kb_long_hold:24
	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail19:16
	mov.b	@key_hold_timer:24, r0l
	cmp.b	#200, r0l
	bne	.Lfail19:16
	mov.l	#0xffffffff, er0
	mov.l	er0, @key_bus_f_preview_table+28:24
	sub.b	r0l, r0l
	mov.b	r0l, @kb_f_hold_flags:24
	mov.b	r0l, @preview_calls:24
	mov.b	r0l, @sim_payload+100:24

	; 7. [F] + MULTI dispatches to f_chord[0] and clears kb_f_hold_flags
	mov.l	#spy_handler, er0
	mov.l	er0, @key_bus_f_chord_table:24
	mov.l	er0, @key_bus_f_chord_table+108:24
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @kb_f_hold_flags:24
	mov.l	#0x03000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_kb_multi_press:24
	mov.b	@handler_last_key:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail7:16
	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail7:16

	; 8. [F] + mic key 27 dispatches to f_chord[27]
	mov.l	#0x02000008, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_kb_multi_press:24
	mov.b	@handler_last_key:24, r0l
	cmp.b	#27, r0l
	bne	.Lfail8:16

	; 9. 3-key chord falls through to multi_press[1] -> stock
	mov.l	#multi_f_handler, er0
	mov.l	er0, @key_bus_multi_press_table+4:24
	mov.l	#0x0e000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_kb_multi_press:24
	mov.b	@multi_f_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail9:16
	mov.b	@stock_multi_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail9:16

	; 10. [F] 2.0 s hold, 250 ms peek-and-cancel, and f_preview dispatch
	mov.l	#preview_spy, er0
	mov.l	er0, @key_bus_f_preview_table:24	; slot 0
	mov.b	#1, r0l
	mov.b	r0l, @key_dispatch_state:24
	mov.b	r0l, @active_key_code:24

	; Quick tap (< 250 ms -> timer 175): no preview, opens stock F-LIST
	mov.b	#175, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.l	#sim_payload+118, er2
	jsr	@_kb_softkey_preview:24
	cmp.l	#sim_payload+124, er2
	bne	.Lfail10:16
	mov.b	@preview_calls:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail10:16
	jsr	@_kb_short_release:24
	mov.b	@stock_short_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail10:16

	; Hold >= 250 ms (timer = 150): preview fires & writes payload[100], release suppresses F-LIST
	mov.b	#150, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.l	#sim_payload+118, er2
	jsr	@_kb_softkey_preview:24
	cmp.l	#sim_payload+124, er2
	bne	.Lfail10:16
	mov.b	@preview_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail10:16
	mov.b	@sim_payload+100:24, r0l
	cmp.b	#0x83, r0l
	bne	.Lfail10:16

	jsr	@_kb_short_release:24
	mov.b	@stock_short_calls:24, r0l
	cmp.b	#1, r0l			; still 1 -> F-LIST suppressed!
	bne	.Lfail10:16
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	beq	.Lfail10:16

	; 1.0 s long-hold reloads timer=200 and sets kb_f_hold_flags=1; 2.0 s opens stock Menu
	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	r0l, @key_hold_timer:24
	jsr	@_kb_long_hold:24
	mov.b	@stock_long_calls:24, r0l
	cmp.b	#1, r0l			; not yet opened
	bne	.Lfail10:16
	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail10:16
	mov.b	@key_hold_timer:24, r0l
	cmp.b	#200, r0l
	bne	.Lfail10:16

	; Preview stays active even at timer=195 during second 1 s phase
	mov.b	#195, r0l
	mov.b	r0l, @key_hold_timer:24
	mov.l	#sim_payload+118, er2
	jsr	@_kb_softkey_preview:24
	mov.b	@preview_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail10:16

	; Second 1.0 s expiry (t=2.0 s) opens stock Menu
	sub.b	r0l, r0l
	mov.b	r0l, @key_hold_timer:24
	jsr	@_kb_long_hold:24
	mov.b	@stock_long_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail10:16
	mov.b	@kb_f_hold_flags:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail10:16

	; 11. modal_key[0..3] intercepts the original phases when active, falls through when 0
	mov.l	#modal_spy, er0
	mov.l	er0, @key_bus_modal_key_table:24
	mov.b	#1, r0l
	mov.b	r0l, @modal_return_val:24
	mov.b	#0, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @key_event_flags:24
	jsr	@_kb_short_release:24
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	beq	.Lfail11:16
	mov.b	@modal_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail11:16
	mov.b	@modal_last_key:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail12:16
	mov.b	@modal_last_phase:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail13:16

	jsr	@_kb_long_hold:24
	mov.b	@modal_last_phase:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail14:16

	; Returning 0 falls through cleanly to normal press[2] handler
	sub.b	r0l, r0l
	mov.b	r0l, @modal_return_val:24
	mov.b	#2, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	#1, r0l
	mov.b	r0l, @handler_return_val:24
	jsr	@_kb_key_press:24
	mov.b	@modal_calls:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail15:16
	mov.b	@handler_last_key:24, r0l
	cmp.b	#2, r0l
	bne .Lfail16:16

	; Legacy slot zero must not receive repeat/final. Exercise last slots.
	jsr @_kb_repeat:24
	cmp.b #42, r0l
	bne .Lfail16:16
	mov.b @modal_calls:24, r0l
	cmp.b #3, r0l
	bne .Lfail16:16
	mov.l #modal_spy, er0
	mov.l er0, @key_bus_modal_key_table+28:24
	mov.l er0, @key_bus_turn_table+28:24
	mov.b #3, r0l
	jsr @_kb_turn:24
	cmp.b #42, r0l
	bne .Lfail16:16
	mov.b #1, r0l
	mov.b r0l, @modal_return_val:24
	jsr @_kb_final:24
	mov.b @modal_last_phase:24, r0l
	cmp.b #5, r0l
	bne .Lfail16:16
	mov.b #0xff, r0l
	mov.b r0l, @band_step_flags:24
	mov.b #3, r0l
	jsr @_kb_turn:24
	cmp.b #43, r0l
	bne .Lfail16:16
	mov.b @modal_last_key:24, r0l
	cmp.b #3, r0l
	bne .Lfail16:16
	mov.b @modal_last_phase:24, r0l
	cmp.b #4, r0l
	bne .Lfail16:16

	; 12. Extended modal_key_ext[0] (slot 8) receives press (0) and final (5)
	;     after modal_key[0..7] falls through!
	mov.l #0xffffffff, er0
	mov.l er0, @key_bus_modal_key_table+28:24
	mov.l #modal_spy, er0
	mov.l er0, @key_bus_modal_key_ext_table:24
	mov.b #1, r0l
	mov.b r0l, @modal_return_val:24
	mov.b #4, r0l
	mov.b r0l, @active_key_code:24
	jsr @_kb_key_press:24
	mov.b @modal_last_key:24, r0l
	cmp.b #4, r0l
	bne .Lfail16:16
	mov.b @modal_last_phase:24, r0l
	cmp.b #0, r0l
	bne .Lfail16:16
	jsr @_kb_final:24
	mov.b @modal_last_phase:24, r0l
	cmp.b #5, r0l
	bne .Lfail16:16
	sub.b r0l, r0l
	rts

.Lfail11:
	mov.b	#11, r0l
	rts
.Lfail12:
	mov.b	#12, r0l
	rts
.Lfail13:
	mov.b	#13, r0l
	rts
.Lfail14:
	mov.b	#14, r0l
	rts
.Lfail15:
	mov.b	#15, r0l
	rts
.Lfail16:
	mov.b	#16, r0l
	rts
.Lfail17:
	mov.b	#17, r0l
	rts
.Lfail18:
	mov.b	#18, r0l
	rts
.Lfail19:
	mov.b	#19, r0l
	rts

.Lfail1:
	mov.b	#1, r0l
	rts
.Lfail2:
	mov.b	#2, r0l
	rts
.Lfail3:
	mov.b	#3, r0l
	rts
.Lfail4:
	mov.b	#4, r0l
	rts
.Lfail5:
	mov.b	#5, r0l
	rts
.Lfail6:
	mov.b	#6, r0l
	rts
.Lfail7:
	mov.b	#7, r0l
	rts
.Lfail8:
	mov.b	#8, r0l
	rts
.Lfail9:
	mov.b	#9, r0l
	rts
.Lfail10:
	mov.b	#10, r0l
	rts
