; H8SX CPU simulator test harness for patches/menu-favorites/entry.s.
;
; Links against the real entry.s object file, provides RAM symbols in .bss and
; instrumented stubs for SPI FRAM, F-LIST dispatchers, beep helpers, and stock
; key dispatchers, and exits 0 on pass or a non-zero test code on failure.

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
	.global active_function_id
active_function_id:
	.space 1
	.global softkey_temp_func_id
softkey_temp_func_id:
	.space 1

	.align 2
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

	; Simulated 4-byte external FRAM slice backing 0x5800..0x5803
	.align 4
sim_fram:
	.space 4

	; Stub observability counters & config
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
stock_press_calls:
	.space 1
stock_sr_calls:
	.space 1
stock_lh_calls:
	.space 1
stock_mp_calls:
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

; --- FRAM stubs: verify r1 == 0x5800, r2 == 4, copy 4 bytes, clobber regs ---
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

; --- F-LIST stubs ---
	.global function_grid_cursor_to_func_id
function_grid_cursor_to_func_id:
	mov.b	@sim_flist_cursor_id:24, r0l
	rts

	.global function_press_dispatch
function_press_dispatch:
	mov.b	r0l, @func_press_seen_id:24
	mov.b	@panel_popup_screen_flags:24, r0l
	mov.b	r0l, @func_press_seen_popup:24
	mov.b	@func_press_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @func_press_calls:24
	mov.b	@sim_func_arms_toast:24, r0l
	beq	.Lfp_no_toast:16
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
.Lfp_no_toast:
	mov.b	@sim_func_sets_suppress:24, r0l
	beq	.Lfp_done:16
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
.Lfp_done:
	mov.l	#0x11223344, er0
	mov.l	#0x55667788, er2
	rts

	.global function_short_release_dispatch
function_short_release_dispatch:
	mov.b	r0l, @func_sr_seen_id:24
	mov.b	@func_sr_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @func_sr_calls:24
	rts

; --- Beep & stock key dispatch stubs ---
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

	.global key_press_dispatch
key_press_dispatch:
	mov.b	@stock_press_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_press_calls:24
	rts

	.global key_short_release_dispatch
key_short_release_dispatch:
	mov.b	@stock_sr_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_sr_calls:24
	rts

	.global key_long_hold_dispatch
key_long_hold_dispatch:
	mov.b	@stock_lh_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_lh_calls:24
	rts

	.global key_multi_press_dispatch
key_multi_press_dispatch:
	mov.b	@stock_mp_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @stock_mp_calls:24
	rts

; --- Helper: zero all RAM state & counters (preserves sim_fram) ---
reset_state:
	sub.b	r0l, r0l
	mov.b	r0l, @active_key_code:24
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
	mov.b	r0l, @stock_press_calls:24
	mov.b	r0l, @stock_sr_calls:24
	mov.b	r0l, @stock_lh_calls:24
	mov.b	r0l, @stock_mp_calls:24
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
	sub.l	er0, er0
	mov.l	er0, @debounced_key_matrix:24
	rts

	.global _main
_main:
	; Seed erased FRAM (0xff x 4) and cold RAM magic (0x0000)
	mov.l	#0xffffffff, er0
	mov.l	er0, @sim_fram:24
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24

	; === Test 1: First-boot [F]+[A] seeds FRAM & recalls 04-01 (0x0c) ===
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x06000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#0x26, r0l		; unrelated bits + stale edit bit 2
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#0x03, r0l
	mov.b	r0l, @menu_cursor_row:24

	mov.l	er7, @saved_sp:24
	mov.l	#0x12345678, er0
	mov.l	#0x23456789, er1
	mov.l	#0x3456789a, er2
	mov.l	#0x456789ab, er3
	jsr	@_fav_multi_press

	cmp.l	#0x12345678, er0
	bne	.Lfail_1:16
	cmp.l	#0x23456789, er1
	bne	.Lfail_1:16
	cmp.l	#0x3456789a, er2
	bne	.Lfail_1:16
	cmp.l	#0x456789ab, er3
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

	; === Test 2: Warm cache [F]+[B] (0x84) & [F]+[C] (0x62) do zero FRAM I/O ===
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x0a000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_fav_multi_press
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x84, r0l
	bne	.Lfail_4:16
	mov.b	@fram_read_calls:24, r0l
	bne	.Lfail_4:16

	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x22000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_fav_multi_press
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x62, r0l
	bne	.Lfail_5:16

	; === Test 3: Menu browse press -> short-release safety -> long-hold rebind ===
	jsr	@reset_state
	mov.b	#0x08, r0l		; menu browse mode
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#2, r0l			; [A]
	mov.b	r0l, @active_key_code:24
	mov.b	#0x86, r0l		; 16-03 HF OTHER PWR
	mov.b	r0l, @menu_selected_index:24

	jsr	@_fav_key_press
	mov.b	@beep_click_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_6:16
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	bne	.Lfail_6:16		; must stay clear for hold timer

	jsr	@_fav_short_release
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	beq	.Lfail_7:16		; must suppress follow-up
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_7:16		; short tap must NOT overwrite FRAM
	mov.b	@stock_sr_calls:24, r0l
	bne	.Lfail_7:16

	; Full long-hold saves 0x86 into slot 0 (FRAM + RAM)
	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	jsr	@_fav_long_hold
	mov.b	@fram_write_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@beep_confirm_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lfail_8:16

	; Simulate cold reboot & recall [F]+[A] -> must load 0x86 from FRAM without re-seeding
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x06000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_fav_multi_press
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lfail_9:16
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_9:16

	; === Test 4: F-LIST bind ([F]+[B] with cursor=4 SPL) & recall toggle ===
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x0a000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#0x80, r0l		; F-LIST open
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#4, r0l			; SPL
	mov.b	r0l, @sim_flist_cursor_id:24
	jsr	@_fav_multi_press

	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0xc4, r0l		; 0xc0 + 4
	bne	.Lfail_10:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfail_10:16		; F-LIST closed
	mov.b	@beep_confirm_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_10:16

	; Recall slot B (SPL = 4) from normal operating screen
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x0a000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_fav_multi_press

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
	beq	.Lfail_11:16		; F-LIST bit 7 must be set during dispatch
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lfail_11:16		; and cleared afterward
	mov.b	@func_sr_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_11:16
	mov.b	@func_sr_seen_id:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_11:16

	; === Test 5: F-LIST bind & recall adjustable function (10 = WDH, arms toast) ===
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x22000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#10, r0l		; WDH
	mov.b	r0l, @sim_flist_cursor_id:24
	jsr	@_fav_multi_press

	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x22000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#1, r0l
	mov.b	r0l, @sim_func_arms_toast:24
	mov.b	r0l, @sim_func_sets_suppress:24
	jsr	@_fav_multi_press

	mov.b	@func_press_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_12:16
	mov.b	@func_sr_calls:24, r0l
	bne	.Lfail_12:16		; skipped because suppress bit set
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_12:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_12:16		; temp func bit 1 must be set

	; Consecutive recall: non-adjustable SPL (slot B) while WDH timer (200)
	; is still running must clear prior focus instead of binding SPL to MULTI.
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x0a000000, er0	; [F]+[B] = SPL (4)
	mov.l	er0, @debounced_key_matrix:24
	sub.b	r0l, r0l
	mov.b	r0l, @sim_func_arms_toast:24
	mov.b	r0l, @sim_func_sets_suppress:24
	jsr	@_fav_multi_press

	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	bne	.Lfail_17:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_17:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#10, r0l		; must NOT be overwritten with 4
	bne	.Lfail_17:16
	mov.b	@func_sr_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_17:16

	; === Test 6: [F]+[CLAR] and menu-edit [A] pass straight through to stock ===
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x12000000, er0	; [F]+[CLAR]
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_fav_multi_press
	mov.b	@stock_mp_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_13:16
	mov.b	@beep_confirm_calls:24, r0l
	bne	.Lfail_13:16

	; Menu edit mode (bit 2 set) passes [A] press & long-hold through to stock
	jsr	@reset_state
	mov.b	#0x0c, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#2, r0l
	mov.b	r0l, @active_key_code:24
	jsr	@_fav_key_press
	jsr	@_fav_long_hold
	mov.b	@stock_press_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_14:16
	mov.b	@stock_lh_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_14:16

	; Alignment mode guard passes [F]+[A] through untouched
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x06000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#0x80, r0l
	mov.b	r0l, @radio_mode_flags:24
	jsr	@_fav_multi_press
	mov.b	@stock_mp_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_15:16

	; === Test 7: Corrupt FRAM gap byte (0xa5) forces clean re-seed on cold boot ===
	mov.l	#0x460ca562, er0	; 'F', 0x0c, invalid 0xa5, 0x62
	mov.l	er0, @sim_fram:24
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	jsr	@reset_state
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x0a000000, er0	; [F]+[B]
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_fav_multi_press
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x84, r0l		; re-seeded to default slot B (16-01)
	bne	.Lfail_16:16
	mov.b	@fram_write_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_16:16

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
