; H8SX CPU simulator test harness for patches/idle-multi/entry.s.
;
; Exercises all 7 entry points in real GNU h8300-elf-run execution:
;   1. Dial 1 idle fallback (first-boot FRAM seed -> default WDH, re-asserts
;      cw_edit_and_list_flags bit 1 after stock softkey_clear_temp_and_arm).
;   2. Stock non-regression when focused soft key is adjustable, Quick Dial
;      bit 7 is set, Clarifier slot 3 is focused, or menu-favorites temp focus
;      is active.
;   3. Dial 2 ([F] + turn MULTI) fires even in Quick Dial mode, sets suppress
;      bit 0, steps 16-01 HF SSB PWR via menu_edit_step + menu_save_if_dirty,
;      and renders a 28-char live toast via menu_labels + menu_item_format_value.
;   4. Releasing [F] and turning plain MULTI clears our 0xfe toast sentinel so
;      stock VFO step resumes cleanly.
;   5. On-radio binding in Menu browse (short tap enters edit, long-hold binds
;      Dial 1, [F]+MULTI binds Dial 2; 17-01 RESET 0x9b passes through).
;   6. On-radio binding in F-LIST (adjustable MON/SPD bind Dial 1/2 and short
;      tap calls stock press+short_release; non-adjustable SPL passes through).

	.h8300sx

	.section .data
	.align 4
	; Minimal fake menu_labels table covering index 0x84 (132 * 35 = 4620 B)
	; Real stock layout: 5-char ID + 10-char group + 20-char item title
	.global menu_labels
menu_labels:
	.space 132 * 35, 0x20
	.ascii "16-01TX GNRL   HF SSB PWR          "
	.space 27 * 35, 0x20

	.align 4
	.global function_labels
function_labels:
	.space 30 * 6, 0x20
	.byte 0x33
	.ascii "SPD  "
	.space 12 * 6, 0x20

	.section .bss
	.align 4
sim_payload:
	.space 132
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
	.global tuner_active_flags
tuner_active_flags:
	.space 1
	.global softkey_and_scope_flags
softkey_and_scope_flags:
	.space 1
	.global soft_key_assignments
soft_key_assignments:
	.space 3
	.global menu_selected_index
menu_selected_index:
	.space 1
	.global softkey_temp_func_id
softkey_temp_func_id:
	.space 1
	.align 2
	.global wait_display_flags
wait_display_flags: .space 1
adjust_inactive: .space 1
	.global softkey_focus_timer
softkey_focus_timer:
	.space 2

	; Scratch RAM (0xFF9006..0xFF900b)
	.align 2
	.global im_ram_magic
im_ram_magic:
	.space 2
	.global im_ram_buf
im_ram_buf:
	.space 1
	.global im_ram_dials
im_ram_dials:
	.space 2
	.global im_ram_toast_entry
im_ram_toast_entry:
	.space 1
	.global im_shift_owned
im_shift_owned: .space 1

	.align 4
sim_fram:
	.space 4
toast_buf:
	.space 28

	.align 4
fram_read_calls:
	.space 1
fram_write_calls:
	.space 1
beep_click_calls:
	.space 1
beep_confirm_calls:
	.space 1
stock_adjust_calls:
	.space 1
last_adjust_temp_id:
	.space 1
last_adjust_cw_flags:
	.space 1
menu_edit_calls:
	.space 1
last_menu_edit_idx:
	.space 1
menu_save_calls:
	.space 1
stock_toast_calls:
	.space 1
last_stock_toast_id:
	.space 1
menu_format_calls:
	.space 1
last_menu_format_idx:
	.space 1
stock_kp_calls:
	.space 1
stock_sr_calls:
	.space 1
sim_flist_cursor:
	.space 1

	.section .text
	.align 2

; --- Stubs ---
	.global fram_read_block
fram_read_block:
	cmp.w	#0x5804, r1
	bne	.Lbad_fram:16
	cmp.w	#3, r2
	bne	.Lbad_fram:16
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
	rts

	.global fram_write_block
fram_write_block:
	cmp.w	#0x5804, r1
	bne	.Lbad_fram:16
	cmp.w	#3, r2
	bne	.Lbad_fram:16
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
	rts

.Lbad_fram:
	mov.b	#99, r0l
	rts

	.global function_grid_cursor_to_func_id
function_grid_cursor_to_func_id:
	mov.b	@sim_flist_cursor:24, r0l
	rts

	.global beep_key_click
beep_key_click:
	mov.b	@beep_click_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @beep_click_calls:24
	rts

	.global beep_long_hold_confirm
beep_long_hold_confirm:
	mov.b	@beep_confirm_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @beep_confirm_calls:24
	rts

	.global key_press_dispatch
key_press_dispatch:
	jsr	@beep_key_click
	mov.b	@stock_kp_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_kp_calls:24
	rts

	.global key_short_release_dispatch
key_short_release_dispatch:
	mov.b	@stock_sr_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_sr_calls:24
	rts

	.global multi_knob_adjust_dispatch
multi_knob_adjust_dispatch:
	mov.w	#0xabcd, r4
	mov.b	@adjust_inactive:24, r0l
	bne	.Lmad_ret:16
	mov.b	@stock_adjust_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_adjust_calls:24
	mov.b	@softkey_temp_func_id:24, r0l
	mov.b	r0l, @last_adjust_temp_id:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	mov.b	r0l, @last_adjust_cw_flags:24
	; Simulate stock softkey_clear_temp_and_arm when temp bit was set
	btst	#1, r0l
	beq	.Lmad_ret:16
	and.b	#0xfd, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
.Lmad_ret:
	rts

	.global menu_edit_step
menu_edit_step:
	mov.w	#0xabcd, r4
	mov.b	@menu_edit_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @menu_edit_calls:24
	mov.b	@menu_selected_index:24, r0l
	mov.b	r0l, @last_menu_edit_idx:24
	mov.b	@radio_mode_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @radio_mode_flags:24
	rts

	.global menu_save_if_dirty
menu_save_if_dirty:
	mov.w	#0xfedc, r4
	mov.b	@radio_mode_flags:24, r0l
	btst	#1, r0l
	beq	.Lmsd_ret:16
	mov.b	@menu_save_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @menu_save_calls:24
.Lmsd_ret:
	rts

	.global panel_build_toast_overlay
panel_build_toast_overlay:
	mov.b	@softkey_temp_func_id:24, r0l
	mov.b	r0l, @last_stock_toast_id:24
	mov.b	@stock_toast_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_toast_calls:24
	rts

	.global menu_item_format_value
menu_item_format_value:
	mov.b	r0l, @last_menu_format_idx:24
	mov.b	@menu_format_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @menu_format_calls:24
	; Write "50W" into @er3
	mov.b	#0x35, r0l		; '5'
	mov.b	r0l, @er3+
	mov.b	#0x30, r0l		; '0'
	mov.b	r0l, @er3+
	mov.b	#0x57, r0l		; 'W'
	mov.b	r0l, @er3+
	rts

reset_io:
	sub.b	r0l, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @panel_special_mode_flags:24
	mov.b	r0l, @radio_mode_flags:24
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.b	r0l, @panel_list_screen_flags:24
	mov.b	r0l, @key_event_flags:24
	mov.b	r0l, @tuner_active_flags:24
	mov.b	r0l, @softkey_and_scope_flags:24
	mov.b	r0l, @menu_selected_index:24
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	r0l, @fram_read_calls:24
	mov.b	r0l, @fram_write_calls:24
	mov.b	r0l, @beep_click_calls:24
	mov.b	r0l, @beep_confirm_calls:24
	mov.b	r0l, @stock_adjust_calls:24
	mov.b	r0l, @menu_edit_calls:24
	mov.b	r0l, @menu_save_calls:24
	mov.b	r0l, @stock_toast_calls:24
	mov.b	r0l, @menu_format_calls:24
	mov.b	r0l, @stock_kp_calls:24
	mov.b	r0l, @stock_sr_calls:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	sub.l	er0, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#4, r0l			; A = SPL (toggle)
	mov.b	r0l, @soft_key_assignments:24
	mov.b	#10, r0l		; B = WDH (adjustable)
	mov.b	r0l, @soft_key_assignments+1:24
	mov.b	#1, r0l			; C = VOX (toggle)
	mov.b	r0l, @soft_key_assignments+2:24
	rts

	.global _main
_main:
	; Uninitialized FRAM + cold RAM magic
	mov.l	#0xffffffff, er0
	mov.l	er0, @sim_fram:24
	sub.w	r0, r0
	mov.w	r0, @im_ram_magic:24

	; === Test 1: Idle plain MULTI fires Dial 1 (default WDH = 10) ===
	jsr	@reset_io
	jsr	@_im_multi_knob
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@fram_write_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@last_adjust_temp_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_1:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_1:16		; must re-assert temp bit with 0xfe sentinel
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lfail_1:16

	; Toast overlay temporarily reveals WDH (10) to stock toast renderer & restores 0xfe
	mov.l	#toast_buf, er3
	jsr	@_im_toast_overlay
	mov.b	@stock_toast_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@last_stock_toast_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_1:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lfail_1:16

	; Regression: external recall of SAME func_id (WDH = 10) while focused on
	; adjustable soft key B (WDH/MON) replaces 0xfe -> next plain MULTI keeps temp focus
	mov.b	#1, r0l			; focus B (adjustable)
	mov.b	r0l, @softkey_and_scope_flags:24
	mov.b	#10, r0l		; menu-favorites recalled WDH (10 != 0xfe)
	mov.b	r0l, @softkey_temp_func_id:24
	jsr	@_im_multi_knob
	mov.b	@last_adjust_temp_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_2:16
	mov.b	@last_adjust_cw_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_2:16		; must NOT clear external temp focus!

	; === Test 2: Adjustable soft key B & Quick Dial bit 7 pass cleanly to stock ===
	mov.b	#0xfe, r0l		; simulate our sentinel still active
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.b	#1, r0l			; focus B (adjustable)
	mov.b	r0l, @softkey_and_scope_flags:24
	jsr	@_im_multi_knob
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail_2:16
	mov.b	@last_adjust_cw_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_2:16		; cleared our 0xfe sentinel before stock

	mov.b	#0x80, r0l		; Quick Dial active
	mov.b	r0l, @softkey_and_scope_flags:24
	jsr	@_im_multi_knob
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_2:16

	; Inactive WDH returns without starting a timer or clearing bit 1.
	jsr	@reset_io
	mov.b	#1, r0l
	mov.b	r0l, @adjust_inactive:24
	jsr	@_im_multi_knob
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	bne	.Lfail_2:16
	mov.b	@im_ram_toast_entry:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail_2:16
	sub.b	r0l, r0l
	mov.b	r0l, @adjust_inactive:24

	; === Test 3: Dial 2 ([F] + turn MULTI) runs 16-01 & renders live toast ===
	jsr	@reset_io
	mov.b	#0x80, r0l		; Quick Dial active (Dial 2 still fires!)
	mov.b	r0l, @softkey_and_scope_flags:24
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#0x11, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.l	#0x12345678, er4
	jsr	@_im_multi_knob
	cmp.l	#0x12345678, er4
	bne	.Lfail_3:16

	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail_3:16		; must suppress [F] release
	mov.b	@menu_edit_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@last_menu_edit_idx:24, r0l
	cmp.b	#0x84, r0l
	bne	.Lfail_3:16
	mov.b	@menu_save_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x11, r0l		; restored
	bne	.Lfail_3:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lfail_3:16

	; Toast overlay renders "HF SSB PWR   50W..."
	mov.l	#toast_buf, er3
	jsr	@_im_toast_overlay
	mov.b	@menu_format_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_4:16
	mov.b	@last_menu_format_idx:24, r0l
	cmp.b	#0x84, r0l
	bne	.Lfail_4:16
	mov.b	@toast_buf:24, r0l
	cmp.b	#0x48, r0l		; 'H' of "HF SSB PWR"
	bne	.Lfail_4:16
	mov.b	@toast_buf+12:24, r0l
	cmp.b	#0x20, r0l		; space separator
	bne	.Lfail_4:16
	mov.b	@toast_buf+13:24, r0l
	cmp.b	#0x35, r0l		; '5' of "50W"
	bne	.Lfail_4:16

	; A paused F hold still owns Dial 2 even after the toast expires.
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	r0l, @cw_edit_and_list_flags:24
	jsr	@_im_multi_knob
	mov.b	@menu_edit_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_4:16

	; Releasing [F] & turning plain MULTI in Quick Dial clears toast -> stock
	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	r0l, @active_key_code:24
	sub.l	er0, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_im_multi_knob
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_5:16
	mov.l	#toast_buf, er3
	jsr	@_im_toast_overlay
	mov.b	@stock_toast_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_5:16

	; Neither TX nor an already-consumed chord may invoke the editor.
	jsr	@reset_io
	jsr	@_im_f_press
	cmp.b	#0, r0l
	bne	.Lfail_5:16
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	; PTT can arrive while our menu toast still owns temporary focus.
	mov.b	#0xfe, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	#2, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.w	#100, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	jsr	@_im_multi_knob
	mov.b	@last_adjust_cw_flags:24, r0l
	btst	#1, r0l
	bne	.Lfail_5:16
	sub.b	r0l, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#1, r0l
	mov.b	r0l, @key_event_flags:24
	jsr	@_im_multi_knob
	mov.b	@menu_edit_calls:24, r0l
	bne	.Lfail_5:16
	mov.b	@menu_save_calls:24, r0l
	bne	.Lfail_5:16

	; === Test 4: Menu browse short-tap edit, long-hold Dial 1, [F]+MULTI Dial 2 ===
	jsr	@reset_io
	mov.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#0x62, r0l
	mov.b	r0l, @menu_selected_index:24

	sub.b	r0l, r0l
	jsr	@_im_key_press
	cmp.b	#1, r0l
	bne	.Lfail_6:16
	sub.b	r0l, r0l
	jsr	@_im_short_release
	cmp.b	#1, r0l
	bne	.Lfail_6:16
	mov.b	@beep_click_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_6:16
	mov.b	@stock_kp_calls:24, r0l
	cmp.b	#1, r0l			; delegated to stock key_press_dispatch
	bne	.Lfail_6:16

	mov.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24
	sub.b	r0l, r0l
	jsr	@_im_long_hold
	cmp.b	#1, r0l
	bne	.Lfail_7:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#0x62, r0l
	bne	.Lfail_7:16

	mov.b	#0x86, r0l
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	jsr	@_im_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lfail_8:16

	; 17-01 RESET (0x9b) passes through untouched
	mov.b	#0x9b, r0l
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	jsr	@_im_long_hold
	cmp.b	#0, r0l
	bne	.Lfail_8:16

	; === Test 5: F-LIST adjustable MON/SPD bind; non-adjustable SPL passes ===
	jsr	@reset_io
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#4, r0l			; SPL (non-adjustable)
	mov.b	r0l, @sim_flist_cursor:24
	sub.b	r0l, r0l
	jsr	@_im_key_press
	cmp.b	#0, r0l
	bne	.Lfail_9:16

	mov.b	#3, r0l			; MON (adjustable)
	mov.b	r0l, @sim_flist_cursor:24
	sub.b	r0l, r0l
	jsr	@_im_short_release
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@stock_kp_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@stock_sr_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_9:16

	sub.b	r0l, r0l
	jsr	@_im_long_hold
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#0xc3, r0l		; 0xc0 + 3 (MON)
	bne	.Lfail_10:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfail_10:16		; closed F-LIST

	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#30, r0l		; SPD (adjustable)
	mov.b	r0l, @sim_flist_cursor:24
	sub.b	r0l, r0l
	jsr	@_im_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0xde, r0l		; 0xc0 + 30 (SPD)
	bne	.Lfail_10:16

	; === Test 6: _im_f_preview renders Dial 2 F-LIST ("MLT:SPD") & Menu ("MLT:HF SSB PWR") ===
	mov.l	#sim_payload, er2
	jsr	@_im_f_preview
	mov.b	@sim_payload+36:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail_10:16
	mov.b	@sim_payload+41:24, r0l
	cmp.b	#0x4d, r0l		; 'M'
	bne	.Lfail_10:16
	mov.b	@sim_payload+44:24, r0l
	cmp.b	#0x3a, r0l		; ':'
	bne	.Lfail_10:16
	mov.b	@sim_payload+45:24, r0l
	cmp.b	#0x53, r0l		; 'S' (SPD)
	bne	.Lfail_10:16

	mov.b	#0x84, r0l		; Menu 16-01 HF SSB PWR
	mov.b	r0l, @im_ram_dials+1:24
	mov.l	#sim_payload, er2
	jsr	@_im_f_preview
	mov.b	@sim_payload+45:24, r0l
	cmp.b	#0x48, r0l		; 'H' (HF SSB PWR)
	bne	.Lfail_10:16
	mov.b	@sim_payload+52:24, r0l
	cmp.b	#0x50, r0l		; 'P'
	bne	.Lfail_10:16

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
