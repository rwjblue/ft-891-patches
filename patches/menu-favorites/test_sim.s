; H8SX CPU simulator test harness for patches/menu-favorites/entry.s.
;
; Exercises all 5 key-bus handlers (_fav_key_press, _fav_short_release,
; _fav_long_hold, _fav_multi_press, _fav_f_chord) using the key-bus ABI
; (r0l = key code 2/3/5 on entry; returns r0l = 1 handled or 0 pass-through;
; preserves callee-saved er4..er6 and stack pointer).

	.h8300sx

	.section .data
	.align 4
	.global function_labels
function_labels:
	.space 10 * 6, 0x20
	.byte 0x33
	.ascii "WDH  "
	.space 32 * 6, 0x20

	.section .bss
	.align 4
sim_payload:
	.space 132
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
	.global active_function_id
active_function_id:
	.space 1
	.global softkey_temp_func_id
softkey_temp_func_id:
	.space 1

	.align 2
	.global wait_display_flags
wait_display_flags: .space 1
error_calls: .space 1
	.global panel_popup_aux_timer
panel_popup_aux_timer: .space 2
	.global softkey_focus_timer
softkey_focus_timer:
	.space 2

	.align 2
	.global fav_ram_magic
fav_ram_magic:
	.space 2
	.global fav_ram_buf
fav_ram_buf:
	.space 1
	.global fav_ram_slots
fav_ram_slots:
	.space 3

	.align 4
sim_fram:
	.space 4

	.align 4
saved_sp:
	.space 4
fram_read_calls:
	.space 1
fram_write_calls:
	.space 1
beep_click_calls:
	.space 1
beep_confirm_calls:
	.space 1
func_press_calls:
	.space 1
func_sr_calls:
	.space 1
func_press_seen_id:
	.space 1
func_press_seen_popup:
	.space 1
func_sr_seen_id:
	.space 1
sim_flist_cursor_id:
	.space 1
sim_func_arms_toast:
	.space 1
sim_func_sets_suppress:
	.space 1

	.section .text
	.align 2

; --- FRAM stubs: verify r1 == 0x5800, r2 == 4, copy 4 bytes, clobber er0..er3 ---
	.global fram_read_block
fram_read_block:
	cmp.w	#0x5800, r1
	bne	.Lstub_bad_fram:16
	cmp.w	#4, r2
	bne	.Lstub_bad_fram:16
	mov.b	@fram_read_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_read_calls:24
	mov.l	#sim_fram, er1
	mov.b	@er1+, r0l
	mov.b	r0l, @er3
	add.l	#1, er3
	mov.b	@er1+, r0l
	mov.b	r0l, @er3
	add.l	#1, er3
	mov.b	@er1+, r0l
	mov.b	r0l, @er3
	add.l	#1, er3
	mov.b	@er1+, r0l
	mov.b	r0l, @er3
	mov.l	#0xdead0001, er0
	mov.l	#0xdead0002, er1
	mov.l	#0xdead0003, er2
	mov.l	#0xdead0004, er3
	rts

	.global fram_write_block
fram_write_block:
	cmp.w	#0x5800, r1
	bne	.Lstub_bad_fram:16
	cmp.w	#4, r2
	bne	.Lstub_bad_fram:16
	mov.b	@fram_write_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_write_calls:24
	mov.l	#sim_fram, er1
	mov.b	@er3+, r0l
	mov.b	r0l, @er1
	add.l	#1, er1
	mov.b	@er3+, r0l
	mov.b	r0l, @er1
	add.l	#1, er1
	mov.b	@er3+, r0l
	mov.b	r0l, @er1
	add.l	#1, er1
	mov.b	@er3+, r0l
	mov.b	r0l, @er1
	mov.l	#0xbeef0001, er0
	mov.l	#0xbeef0002, er1
	mov.l	#0xbeef0003, er2
	mov.l	#0xbeef0004, er3
	rts

.Lstub_bad_fram:
	mov.b	#99, r0l
	rts

	.global panel_popup_aux_close
panel_popup_aux_close:
	rts
	.global beep_error_tone
beep_error_tone:
	mov.b	#1, r0l
	mov.b	r0l, @error_calls:24
	rts

; Stock dispatch can clobber er4 as well as er0..er3.
	.global function_grid_cursor_to_func_id
function_grid_cursor_to_func_id:
	mov.l	#0x11223344, er4
	mov.l	#0x22334455, er5
	mov.l	#0x33445566, er6
	mov.l	#0x55aa1111, er1
	mov.l	#0x55aa2222, er2
	mov.l	#0x55aa3333, er3
	mov.b	@sim_flist_cursor_id:24, r0l
	rts

	.global function_press_dispatch
function_press_dispatch:
	mov.l	#0x11223344, er4
	mov.l	#0x22334455, er5
	mov.l	#0x33445566, er6
	mov.b	r0l, @func_press_seen_id:24
	mov.b	@panel_popup_screen_flags:24, r0l
	mov.b	r0l, @func_press_seen_popup:24
	mov.b	@func_press_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @func_press_calls:24
	mov.b	@sim_func_arms_toast:24, r0l
	beq	.Lfp_no_toast:16
	mov.w	#200, r0
	mov.w	r0, @panel_popup_aux_timer:24
.Lfp_no_toast:
	mov.b	@sim_func_sets_suppress:24, r0l
	beq	.Lfp_done:16
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
.Lfp_done:
	mov.l	#0x11223344, er0
	mov.l	#0x22334455, er1
	mov.l	#0x55667788, er2
	mov.l	#0x66778899, er3
	rts

	.global function_short_release_dispatch
function_short_release_dispatch:
	mov.b	r0l, @func_sr_seen_id:24
	mov.b	@func_sr_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @func_sr_calls:24
	rts

	.global beep_key_click
beep_key_click:
	mov.b	@beep_click_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @beep_click_calls:24
	mov.l	#0xaaaa1111, er1
	rts

	.global beep_long_hold_confirm
beep_long_hold_confirm:
	mov.b	@beep_confirm_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @beep_confirm_calls:24
	mov.l	#0xbbbb2222, er2
	rts

reset_state:
	sub.b	r0l, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	mov.b	r0l, @radio_mode_flags:24
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.b	r0l, @panel_list_screen_flags:24
	mov.b	r0l, @key_event_flags:24
	mov.b	r0l, @menu_selected_index:24
	mov.b	r0l, @menu_cursor_row:24
	mov.b	r0l, @active_function_id:24
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	r0l, @fram_read_calls:24
	mov.b	r0l, @fram_write_calls:24
	mov.b	r0l, @beep_click_calls:24
	mov.b	r0l, @beep_confirm_calls:24
	mov.b	r0l, @func_press_calls:24
	mov.b	r0l, @func_sr_calls:24
	mov.b	r0l, @func_press_seen_id:24
	mov.b	r0l, @func_press_seen_popup:24
	mov.b	r0l, @func_sr_seen_id:24
	mov.b	r0l, @sim_flist_cursor_id:24
	mov.b	r0l, @sim_func_arms_toast:24
	mov.b	r0l, @sim_func_sets_suppress:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	rts

	.macro checked_chord
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	mov.l	#0x66666666, er6
	jsr	@_fav_f_chord
	cmp.l	#0x44444444, er4
	bne	.Lfail_10:16
	cmp.l	#0x55555555, er5
	bne	.Lfail_10:16
	cmp.l	#0x66666666, er6
	bne	.Lfail_10:16
	.endm

	.global _main
_main:
	mov.l	#0xffffffff, er0
	mov.l	er0, @sim_fram:24
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24

	; === Test 1: First-boot [F]+[A] (key 2) seeds FRAM & recalls 04-01 (0x0c) ===
	jsr	@reset_state
	mov.b	#0x26, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#0x03, r0l
	mov.b	r0l, @menu_cursor_row:24

	mov.l	er7, @saved_sp:24
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	mov.b	#2, r0l
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	cmp.l	#0x44444444, er4
	bne	.Lfail_1:16
	cmp.l	#0x55555555, er5
	bne	.Lfail_1:16
	mov.l	@saved_sp:24, er0
	cmp.l	er0, er7
	bne	.Lfail_1:16

	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x0c, r0l
	bne	.Lfail_2:16
	mov.b	@menu_cursor_row:24, r0l
	bne	.Lfail_2:16
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x2a, r0l
	bne	.Lfail_2:16
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@fram_write_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@beep_confirm_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16

	; === Test 2: Warm cache [F]+[B] (key 3) & [F]+[C] (key 5) do zero FRAM I/O ===
	jsr	@reset_state
	mov.b	#3, r0l
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_4:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x84, r0l
	bne	.Lfail_4:16
	mov.b	@fram_read_calls:24, r0l
	bne	.Lfail_4:16

	jsr	@reset_state
	mov.b	#5, r0l
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_5:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x62, r0l
	bne	.Lfail_5:16

	; === Test 3: Menu browse press -> short-release -> multi_press -> long-hold ===
	jsr	@reset_state
	mov.b	#0x08, r0l		; menu browse mode
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#0x86, r0l		; 16-03 HF OTHER PWR
	mov.b	r0l, @menu_selected_index:24

	mov.b	#2, r0l			; [A]
	jsr	@_fav_key_press
	cmp.b	#1, r0l
	bne	.Lfail_6:16
	mov.b	@beep_click_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_6:16
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	bne	.Lfail_6:16

	mov.b	#2, r0l
	jsr	@_fav_short_release
	cmp.b	#1, r0l
	bne	.Lfail_7:16
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail_7:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_7:16

	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	#2, r0l
	jsr	@_fav_multi_press
	cmp.b	#1, r0l
	bne	.Lfail_7:16
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail_7:16

	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	#2, r0l
	jsr	@_fav_long_hold
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@fram_write_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@beep_confirm_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lfail_8:16

	; Cold reboot & recall [F]+[A] -> loads 0x86 without re-seeding
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	jsr	@reset_state
	mov.b	#2, r0l
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lfail_9:16
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_9:16

	; === Test 4: F-LIST bind ([F]+[B], cursor=4 SPL) & recall toggle ===
	jsr	@reset_state
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#4, r0l
	mov.b	r0l, @sim_flist_cursor_id:24
	mov.b	#3, r0l			; [B]
	checked_chord
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0xc4, r0l
	bne	.Lfail_10:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfail_10:16
	mov.b	@beep_confirm_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_10:16

	; Recall slot B (SPL = 4)
	jsr	@reset_state
	mov.b	#3, r0l
	checked_chord
	cmp.b	#1, r0l
	bne	.Lfail_11:16
	mov.b	@active_function_id:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_11:16
	mov.b	@func_press_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_11:16
	mov.b	@func_press_seen_id:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_11:16
	mov.b	@func_press_seen_popup:24, r0l
	and.b	#0x80, r0l
	beq	.Lfail_11:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfail_11:16
	mov.b	@func_sr_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_11:16
	mov.b	@func_sr_seen_id:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_11:16

	; === Test 5: F-LIST WDH (arms aux bar) then consecutive SPL clears stale timer ===
	jsr	@reset_state
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#10, r0l		; WDH
	mov.b	r0l, @sim_flist_cursor_id:24
	mov.b	#5, r0l			; [C]
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_12:16

	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @sim_func_arms_toast:24
	mov.b	r0l, @sim_func_sets_suppress:24
	mov.b	#5, r0l
	checked_chord
	cmp.b	#1, r0l
	bne	.Lfail_12:16
	mov.b	@func_sr_calls:24, r0l
	bne	.Lfail_12:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_12:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_12:16

	sub.b	r0l, r0l
	mov.b	r0l, @sim_func_arms_toast:24
	mov.b	r0l, @sim_func_sets_suppress:24
	mov.b	#3, r0l			; [B] = SPL (4)
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_17:16
	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	bne	.Lfail_17:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_17:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_17:16
	mov.b	@func_sr_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_17:16

	mov.w	@panel_popup_aux_timer:24, r0
	bne	.Lfail_17:16

	; An old MOX binding must not dispatch, and TX must pass through.
	jsr	@reset_state
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	mov.b	#0xd2, r0l
	mov.b	r0l, @sim_fram+1:24
	mov.b	#2, r0l
	jsr	@_fav_f_chord
	mov.b	@func_press_calls:24, r0l
	bne	.Lfail_17:16
	mov.b	@error_calls:24, r0l
	beq	.Lfail_17:16
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#3, r0l
	jsr	@_fav_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_17:16
	mov.b	r0l, @wait_display_flags:24

	; === Test 6: Pass-through cases return r0l == 0 ===
	jsr	@reset_state
	mov.b	#4, r0l			; [CLAR] -> not our key
	jsr	@_fav_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_13:16

	jsr	@reset_state
	mov.b	#0x0c, r0l		; menu edit mode
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#2, r0l
	jsr	@_fav_key_press
	cmp.b	#0, r0l
	bne	.Lfail_14:16
	mov.b	#2, r0l
	jsr	@_fav_long_hold
	cmp.b	#0, r0l
	bne	.Lfail_14:16

	jsr	@reset_state
	mov.b	#0x80, r0l		; alignment mode
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#2, r0l
	jsr	@_fav_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_15:16

	; === Test 7: Corrupt FRAM gap byte forces re-seed on cold boot ===
	mov.l	#0x460ca562, er0
	mov.l	er0, @sim_fram:24
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	jsr	@reset_state
	mov.b	#3, r0l			; [F]+[B]
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_16:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x84, r0l
	bne	.Lfail_16:16
	mov.b	@fram_write_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_16:16

	; === Test 7: _fav_f_preview renders inverted mnemonics & F-LIST labels ===
	; Currently fav_ram_slots holds defaults: 04-01 (KEY), 16-01 (PWR), 11-07 (BFO)
	mov.l	#sim_payload, er2
	jsr	@_fav_f_preview
	mov.b	@sim_payload+100:24, r0l
	cmp.b	#0x83, r0l
	bne	.Lfail_17:16
	mov.b	@sim_payload+101:24, r0l
	cmp.b	#0x4b, r0l		; 'K' (KEY)
	bne	.Lfail_17:16
	mov.b	@sim_payload+102:24, r0l
	cmp.b	#0x45, r0l		; 'E'
	bne	.Lfail_17:16
	mov.b	@sim_payload+103:24, r0l
	cmp.b	#0x59, r0l		; 'Y'
	bne	.Lfail_17:16
	mov.b	@sim_payload+107:24, r0l
	cmp.b	#0x50, r0l		; 'P' (PWR)
	bne	.Lfail_17:16
	mov.b	@sim_payload+108:24, r0l
	cmp.b	#0x57, r0l		; 'W'
	bne	.Lfail_17:16
	mov.b	@sim_payload+109:24, r0l
	cmp.b	#0x52, r0l		; 'R'
	bne	.Lfail_17:16
	mov.b	@sim_payload+113:24, r0l
	cmp.b	#0x42, r0l		; 'B' (BFO)
	bne	.Lfail_17:16

	; Put F-LIST WDH (0xca) in slot B and 18-03 (0x9e = VLC) in slot C
	mov.b	#0xca, r0l
	mov.b	r0l, @fav_ram_slots+1:24
	mov.b	#0x9e, r0l
	mov.b	r0l, @fav_ram_slots+2:24
	mov.l	#sim_payload, er2
	jsr	@_fav_f_preview
	mov.b	@sim_payload+106:24, r0l
	cmp.b	#0x83, r0l
	bne	.Lfail_17:16
	mov.b	@sim_payload+107:24, r0l
	cmp.b	#0x57, r0l		; 'W' (WDH)
	bne	.Lfail_17:16
	mov.b	@sim_payload+113:24, r0l
	cmp.b	#0x56, r0l		; 'V' (VLC)
	bne	.Lfail_17:16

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
.Lfail_11:
	mov.b	#11, r0l
	rts
.Lfail_12:
	mov.b	#12, r0l
	rts
.Lfail_13:
	mov.b	#13, r0l
	rts
.Lfail_14:
	mov.b	#14, r0l
	rts
.Lfail_15:
	mov.b	#15, r0l
	rts
.Lfail_16:
	mov.b	#16, r0l
	rts
.Lfail_17:
	mov.b	#17, r0l
	rts
