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
	.space 5 * 6, 0x20
	.byte 0x33
	.ascii "IPO  "
	.space 4 * 6, 0x20
	.byte 0x33
	.ascii "WDH  "
	.space 4 * 6, 0x20
	.byte 0x33
	.ascii "DNR  "
	.space 27 * 6, 0x20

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
	.align 2
	.global fav_ram_mb_buf, fav_ram_mb_slots
fav_ram_mb_buf:
	.space 1
fav_ram_mb_slots:
	.space 3

	.align 4
sim_fram:
	.space 4
sim_fram_mb:
	.space 4
	.global menu_bus_abi, menu_bus_helper_abi
menu_bus_abi:
	.space 4
menu_bus_helper_abi:
	.space 4
sim_mb_step_calls:
	.space 1
sim_mb_toast_calls:
	.space 1
sim_mb_last_slot:
	.space 1
sim_mb_slot7_installed:
	.space 1
sim_fram_mb_read_calls:
	.space 1
sim_fram_mb_write_calls:
	.space 1
	.align 2
sim_mb_desc_edit:
	.space 32
sim_mb_desc_ro:
	.space 32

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
sim_turn_mode:
	.space 1
sim_turn_seen_bit1:
	.space 1
sim_allow_fmt:
	.space 1

	.align 4
	.global live_focus, live_ticks
live_focus: .space 2
live_ticks: .space 2
	.global live_box, status_overlay_flags, menu_labels
live_box: .space 28
status_overlay_flags: .space 1
menu_labels: .space 35 * 159
	.global panel_enc2_raw
panel_enc2_raw: .space 1
	.global multi_knob_prev_raw
multi_knob_prev_raw: .space 1
	.global tx_rx_seq_state
tx_rx_seq_state: .space 1
	.global mox_flags
mox_flags: .space 1
	.global cw_spot_flags
cw_spot_flags: .space 1
	.global cat_control_flags
cat_control_flags: .space 1
	.global io_phdr
io_phdr: .space 1
	.global tuner_active_flags
tuner_active_flags: .space 1
	.global vfo_temp_and_tx_flags
vfo_temp_and_tx_flags: .space 1
	.global synth_tx_pwr_band_group, synth_tx_mode_id
synth_tx_pwr_band_group: .space 1
synth_tx_mode_id: .space 1
	.section .text
	.align 2
	.global menu_edit_step, menu_save_if_dirty, menu_item_format_value
	.global multi_knob_clear_temp_toast, multi_knob_route_continue, multi_knob_finish
	.global softkey_focus_timer_tick
menu_edit_step:
menu_save_if_dirty:
	bra	.Lstub_bad_fram:16	; must not reach a stock editor on recall
menu_item_format_value:
	mov.b	@sim_allow_fmt:24, r1l
	beq	.Lstub_bad_fram:16
	mov.b	#'5', r0l
	mov.b	r0l, @er3+
	mov.b	#'0', r0l
	mov.b	r0l, @er3+
	mov.b	#' ', r0l
	mov.b	r0l, @er3+
	rts
multi_knob_clear_temp_toast:
multi_knob_finish:
softkey_focus_timer_tick:
	rts
; sim_turn_mode controls simulated stock multi_knob_route_continue behavior:
;   0 = no-op
;   1 = simulate softkey_clear_temp_and_arm (clear bit 1, rearm timer=200)
;   2 = simulate shift-multi takeover (clear bit 1, sentinel=0xfe, timer=0)
;   3 = simulate toast_overlay_clear (clear bit 1, timer=0)
;   4 = simulate popup opening (clear bit 1, popup |= 0x08, timer=200)
multi_knob_route_continue:
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	mov.b	r0l, @sim_turn_seen_bit1:24
	mov.b	@sim_turn_mode:24, r0l
	beq	.Lmkrc_done:16
	cmp.b	#1, r0l
	beq	.Lmkrc_rearm:8
	cmp.b	#2, r0l
	beq	.Lmkrc_sm:8
	cmp.b	#3, r0l
	beq	.Lmkrc_clear:8
	cmp.b	#4, r0l
	beq	.Lmkrc_popup:8
	bra	.Lmkrc_done:8
.Lmkrc_rearm:
	bclr	#1, @cw_edit_and_list_flags:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
	bra	.Lmkrc_clobber:8
.Lmkrc_sm:
	bclr	#1, @cw_edit_and_list_flags:24
	mov.b	#0xfe, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	bra	.Lmkrc_clobber:8
.Lmkrc_clear:
	bclr	#1, @cw_edit_and_list_flags:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	bra	.Lmkrc_clobber:8
.Lmkrc_popup:
	bclr	#1, @cw_edit_and_list_flags:24
	bset	#3, @panel_popup_screen_flags:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
.Lmkrc_clobber:
	mov.l	#0xdead1111, er0
	mov.l	#0xdead2222, er1
	mov.l	#0xdead3333, er2
	mov.l	#0xdead4444, er3
.Lmkrc_done:
	rts

; --- FRAM stubs: verify the stock pair, mode triple or FAV record; clobber er0..er3 ---
	.global fram_read_block
fram_read_block:
	btst #0, @busy_during_load:24
	beq .Lread
	bset #0, @tx_rx_seq_state:24
.Lread:
	cmp.w #0x5600, r1
	beq .Lseed_read:16
	cmp.w #3, r2
	beq .Lmode_read:16
	cmp.w #2, r2
	beq .Lkeys_read:16
	cmp.w	#0x5bf0, r1
	beq	.Lmb_fram_read:16
	cmp.w	#0x5800, r1
	bne	.Lstub_bad_fram:16
	cmp.w	#4, r2
	bne	.Lstub_bad_fram:16
	mov.b	@fram_read_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_read_calls:24
	mov.l	#sim_fram, er1
	bra	.Lfav_copy_read:8
.Lmb_fram_read:
	cmp.w	#4, r2
	bne	.Lstub_bad_fram:16
	mov.b	@sim_fram_mb_read_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_fram_mb_read_calls:24
	mov.l	#sim_fram_mb, er1
.Lfav_copy_read:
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
.Lread_clobber:
	mov.l	#0xdead0001, er0
	mov.l	#0xdead0002, er1
	mov.l	#0xdead0003, er2
	mov.l	#0xdead0004, er3
	rts

	.global fram_write_block
fram_write_block:
	cmp.w #3, r2
	beq .Lmode_write:16
	cmp.w	#0x5bf0, r1
	beq	.Lmb_fram_write:16
	cmp.w	#0x5800, r1
	bne	.Lstub_bad_fram:16
	cmp.w	#4, r2
	bne	.Lstub_bad_fram:16
	mov.b	@fram_write_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_write_calls:24
	btst #0, @drop_write:24
	bne .Ldrop
	mov.l	#sim_fram, er1
	bra	.Lfav_copy_write:8
.Lmb_fram_write:
	cmp.w	#4, r2
	bne	.Lstub_bad_fram:16
	mov.b	@sim_fram_mb_write_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_fram_mb_write_calls:24
	btst #0, @drop_write:24
	bne .Ldrop
	mov.l	#sim_fram_mb, er1
.Lfav_copy_write:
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
.Ldrop:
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
	mov.b	@error_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @error_calls:24
	rts

; Mock MBH1 Menu Bus helpers (slots: 1 -> 19-02 editable live=159,
; 7 -> 19-08 editable live=160 when sim_mb_slot7_installed!=0,
; 95 -> 19-96 READ_ONLY live=161 or 160).
	.global mb_api_live_to_slot, mb_api_slot_to_live, mb_api_get_desc
	.global mb_api_step_and_commit, mb_api_format_toast
mb_api_live_to_slot:
	cmp.b	#159, r0l
	beq	.Lmb_l2s_1:8
	cmp.b	#160, r0l
	beq	.Lmb_l2s_160:8
	cmp.b	#161, r0l
	beq	.Lmb_l2s_161:8
	bra	.Lmb_none:8
.Lmb_l2s_1:
	mov.l	#sim_mb_desc_edit, er0
	mov.b	#1, r1l
	rts
.Lmb_l2s_160:
	mov.b	@sim_mb_slot7_installed:24, r0l
	beq	.Lmb_l2s_95:8
	mov.l	#sim_mb_desc_edit, er0
	mov.b	#7, r1l
	rts
.Lmb_l2s_161:
	mov.b	@sim_mb_slot7_installed:24, r0l
	beq	.Lmb_none:8
.Lmb_l2s_95:
	mov.l	#sim_mb_desc_ro, er0
	mov.b	#95, r1l
	rts

mb_api_slot_to_live:
	cmp.b	#1, r0l
	beq	.Lmb_s2l_1:8
	cmp.b	#7, r0l
	beq	.Lmb_s2l_7:8
	cmp.b	#95, r0l
	beq	.Lmb_s2l_95:8
	bra	.Lmb_none:8
.Lmb_s2l_1:
	mov.l	#sim_mb_desc_edit, er0
	mov.b	#159, r1l
	rts
.Lmb_s2l_7:
	mov.b	@sim_mb_slot7_installed:24, r0l
	beq	.Lmb_none:8
	mov.l	#sim_mb_desc_edit, er0
	mov.b	#160, r1l
	rts
.Lmb_s2l_95:
	mov.l	#sim_mb_desc_ro, er0
	mov.b	#160, r1l
	mov.b	@sim_mb_slot7_installed:24, r2l
	beq	.Lmb_s2l_95_ok:8
	inc.b	r1l
.Lmb_s2l_95_ok:
	mov.l	er0, er0
	rts

mb_api_get_desc:
	cmp.b	#1, r0l
	beq	.Lmb_gd_edit:8
	cmp.b	#7, r0l
	beq	.Lmb_gd_7:8
	cmp.b	#95, r0l
	beq	.Lmb_gd_ro:8
.Lmb_none:
	sub.l	er0, er0
	sub.b	r1l, r1l
	rts
.Lmb_gd_7:
	mov.b	@sim_mb_slot7_installed:24, r0l
	beq	.Lmb_none:8
.Lmb_gd_edit:
	mov.l	#sim_mb_desc_edit, er0
	rts
.Lmb_gd_ro:
	mov.l	#sim_mb_desc_ro, er0
	rts

mb_api_step_and_commit:
	mov.b	r0l, @sim_mb_last_slot:24
	cmp.b	#1, r0l
	beq	.Lmb_step_ok:8
	cmp.b	#7, r0l
	bne	.Lmb_step_fail:8
	mov.b	@sim_mb_slot7_installed:24, r0l
	beq	.Lmb_step_fail:8
.Lmb_step_ok:
	mov.b	@sim_mb_step_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_mb_step_calls:24
	mov.b	#1, r0l
	rts
.Lmb_step_fail:
	sub.b	r0l, r0l
	rts

mb_api_format_toast:
	mov.b	r0l, @sim_mb_last_slot:24
	mov.b	@sim_mb_toast_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_mb_toast_calls:24
	mov.l	#0x4d42544f, er0		; "MBTO"
	mov.l	er0, @er3
	bset	#0, @status_overlay_flags:24
	mov.b	#1, r0l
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
	mov.b	r0l, @sim_turn_mode:24
	mov.b	r0l, @sim_turn_seen_bit1:24
	mov.b	r0l, @error_calls:24
	mov.b	r0l, @sim_mb_step_calls:24
	mov.b	r0l, @sim_mb_toast_calls:24
	mov.b	r0l, @sim_fram_mb_read_calls:24
	mov.b	r0l, @sim_fram_mb_write_calls:24
	sub.l	er0, er0
	mov.w	r0, @softkey_focus_timer:24
	mov.w	r0, @panel_popup_aux_timer:24
	mov.l	er0, @live_focus:24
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
	jsr @test_fk
	mov.b r0l, r0l
	beq .Lpanel
	rts
.Lpanel:
	mov.l	#0xffffffff, er0
	mov.l	er0, @sim_fram:24
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24

	; === Test 1: First-boot [F]+[A] (key 2) uses RAM defaults & recalls F-LIST DNR (15) ===
	jsr	@reset_state
	mov.b	#0x20, r0l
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

	mov.b	@func_press_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	mov.b	@active_function_id:24, r0l
	cmp.b	#15, r0l		; DNR
	bne	.Lfail_2:16
	mov.b	@menu_selected_index:24, r0l
	bne	.Lfail_2:16
	mov.b	@menu_cursor_row:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail_2:16
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x20, r0l
	bne	.Lfail_2:16
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_3:16

	; === Test 2: Warm cache [F]+[B] (IPO) & [F]+[C] (WDH) do zero FRAM I/O; live RX menu recall ===
	jsr	@reset_state
	mov.b	#3, r0l
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_4:16
	mov.b	@active_function_id:24, r0l
	cmp.b	#5, r0l			; IPO
	bne	.Lfail_4:16
	mov.b	@fram_read_calls:24, r0l
	bne	.Lfail_4:16

	jsr	@reset_state
	mov.b	#5, r0l
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_5:16
	mov.b	@active_function_id:24, r0l
	cmp.b	#10, r0l		; WDH
	bne	.Lfail_5:16

	; Live RX focus for 04-01, 11-07, and 16-01 (with TX cancel on 16-01)
	jsr	@reset_state
	mov.b	#0x0c, r0l		; 04-01
	jsr	@_fav_recall_menu
	mov.w	@live_focus:24, r0
	cmp.w	#0x500c, r0
	bne	.Lfail_4:16
	mov.b	#0x62, r0l		; 11-07
	jsr	@_fav_recall_menu
	mov.w	@live_focus:24, r0
	cmp.w	#0x5062, r0
	bne	.Lfail_4:16
	mov.b	#0x84, r0l		; 16-01
	jsr	@_fav_recall_menu
	mov.w	@live_focus:24, r0
	cmp.w	#0x5084, r0
	bne	.Lfail_4:16
	mov.w	@live_ticks:24, r0
	cmp.w	#300, r0
	bne	.Lfail_4:16
	mov.b	@menu_selected_index:24, r0l
	bne	.Lfail_4:16
	mov.b	#1, r0l
	mov.b	r0l, @tx_rx_seq_state:24
	jsr	@_fav_live_tick
	mov.l	@live_focus:24, er0
	bne	.Lfail_4:16
	mov.b	r0l, @tx_rx_seq_state:24

	; All six consecutive power settings share live RX focus.
	mov.b	#0x84, r4l
.Lpowers:
	mov.b	r4l, r0l
	jsr	@_fav_recall_menu
	mov.w	@live_focus:24, r0
	cmp.b	#0x50, r0h
	bne	.Lfail_5:16
	cmp.b	r4l, r0l
	bne	.Lfail_5:16
	inc.b	r4l
	cmp.b	#0x8a, r4l
	blo	.Lpowers:8

	; A plausible tag with an unapproved index must not reach the editor.
	mov.w	#0x508a, r0		; 16-07, just beyond the family
	mov.w	r0, @live_focus:24
	jsr	@_fav_live_turn
	jsr	@_fav_live_frame
	mov.w	#0x509b, r0		; RESET
	mov.w	r0, @live_focus:24
	jsr	@_fav_live_turn
	jsr	@_fav_live_frame
	; Sticky/stale post-Menu-edit bits (0x02/0x04/0x06) must still allow live recall.
	.irp allowed,0x02,0x04,0x06
	sub.l	er0, er0
	mov.l	er0, @live_focus:24
	mov.b	#\allowed, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#0x84, r0l
	jsr	@_fav_recall_menu
	mov.w	@live_focus:24, r0
	cmp.w	#0x5084, r0
	bne	.Lfail_5:16
	.endr
	; Guarded bits (0x01 reset, 0x08 menu, 0x0c menu edit, 0x80 align) block live recall.
	.irp blocked,0x01,0x08,0x0c,0x80
	sub.l	er0, er0
	mov.l	er0, @live_focus:24
	mov.b	#\blocked, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#0x84, r0l
	jsr	@_fav_recall_menu
	mov.l	@live_focus:24, er0
	bne	.Lfail_5:16
	.endr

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
	mov.w	@live_focus:24, r0
	cmp.w	#0x5086, r0
	bne	.Lfail_9:16
	mov.b	@menu_selected_index:24, r0l
	bne	.Lfail_9:16
	sub.w	r0, r0
	jsr	@_fav_live_key
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.l	@live_focus:24, er0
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
	mov.l	#0x460ceb62, er0
	mov.l	er0, @sim_fram:24
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	jsr	@reset_state
	mov.b	#3, r0l			; [F]+[B] -> default IPO (5)
	jsr	@_fav_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_16:16
	mov.b	@active_function_id:24, r0l
	cmp.b	#5, r0l
	bne	.Lfail_16:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_16:16

	; === Test 7: _fav_f_preview renders inverted F-LIST & menu labels ===
	; Currently fav_ram_slots holds defaults: DNR (15), IPO (5), WDH (10)
	mov.l	#sim_payload, er2
	jsr	@_fav_f_preview
	mov.b	@sim_payload+100:24, r0l
	cmp.b	#0x83, r0l
	bne	.Lfail_17:16
	mov.b	@sim_payload+101:24, r0l
	cmp.b	#0x44, r0l		; 'D' (DNR)
	bne	.Lfail_17:16
	mov.b	@sim_payload+102:24, r0l
	cmp.b	#0x4e, r0l		; 'N'
	bne	.Lfail_17:16
	mov.b	@sim_payload+103:24, r0l
	cmp.b	#0x52, r0l		; 'R'
	bne	.Lfail_17:16
	mov.b	@sim_payload+107:24, r0l
	cmp.b	#0x49, r0l		; 'I' (IPO)
	bne	.Lfail_17:16
	mov.b	@sim_payload+108:24, r0l
	cmp.b	#0x50, r0l		; 'P'
	bne	.Lfail_17:16
	mov.b	@sim_payload+109:24, r0l
	cmp.b	#0x4f, r0l		; 'O'
	bne	.Lfail_17:16
	mov.b	@sim_payload+113:24, r0l
	cmp.b	#0x57, r0l		; 'W' (WDH)
	bne	.Lfail_17:16

	; === Test 8: FBM1 bind MODS (0xa1 QTUNE & 0xa5 TOOL:PWR), preview, and recall ===
	jsr	@reset_state
	mov.w	#0xc001, r1		; non-MODS code -> denied
	jsr	@_fav_bind_mods
	cmp.b	#0, r0l
	bne	.Lfail_17:16
	mov.w	#0xa503, r1		; invalid slot -> denied
	jsr	@_fav_bind_mods
	cmp.b	#0, r0l
	bne	.Lfail_17:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_17:16
	; Bind slot 0 (A) = 0xa1 (QTUNE)
	mov.w	#0xa100, r1
	jsr	@_fav_bind_mods
	cmp.b	#1, r0l
	bne	.Lfail_17:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#0xa1, r0l
	bne	.Lfail_17:16
	; With FPA1 active, preview shows inverted "NEW" (stub label for 0xa1) and [F]+[A] recalls via FPA1
	mov.l	#0x46504131, er0	; "FPA1"
	mov.l	er0, @fp_marker:24
	mov.l	#sim_payload, er2
	jsr	@_fav_f_preview
	mov.b	@sim_payload+100:24, r0l
	cmp.b	#0x83, r0l
	bne	.Lfail_17:16
	mov.b	@sim_payload+101:24, r0l
	cmp.b	#'N', r0l
	bne	.Lfail_17:16
	mov.b	@sim_payload+102:24, r0l
	cmp.b	#'E', r0l
	bne	.Lfail_17:16
	mov.b	@sim_payload+103:24, r0l
	cmp.b	#'W', r0l
	bne	.Lfail_17:16
	mov.b	#1, r0l
	mov.b	r0l, @sim_allow_fp_recall:24
	sub.b	r0l, r0l
	mov.b	r0l, @fp_recall_calls:24
	mov.b	#2, r0l			; [F]+[A]
	checked_chord
	cmp.b	#1, r0l
	bne	.Lfail_17:16
	mov.b	@fp_recall_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_17:16
	mov.b	@fp_last_recall_code:24, r0l
	cmp.b	#0xa1, r0l
	bne	.Lfail_17:16
	; Without FPA1, preview shows inverted "N/A" and [F]+[A] error-beeps
	mov.l	#0xffffffff, er0
	mov.l	er0, @fp_marker:24
	mov.l	#sim_payload, er2
	jsr	@_fav_f_preview
	mov.l	@sim_payload+100:24, er0
	cmp.l	#0x834e2f41, er0
	bne	.Lfail_17:16
	sub.b	r0l, r0l
	mov.b	r0l, @error_calls:24
	mov.b	#2, r0l
	checked_chord
	cmp.b	#1, r0l
	bne	.Lfail_17:16
	mov.b	@error_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_17:16
	sub.b	r0l, r0l
	mov.b	r0l, @sim_allow_fp_recall:24
	mov.w	#0xa501, r1		; slot 1 (B) = TOOL:PWR (0xa5)
	jsr	@_fav_bind_mods
	cmp.b	#1, r0l
	bne	.Lfail_17:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0xa5, r0l
	bne	.Lfail_17:16
	mov.l	#sim_payload, er2
	jsr	@_fav_f_preview
	mov.b	@sim_payload+106:24, r0l
	cmp.b	#0x83, r0l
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
	; Cold reload 0xa5 and recall on 50 MHz CW (band=4, mode=2 -> auto 0x5189)
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	jsr	@reset_state
	mov.b	#4, r0l
	mov.b	r0l, @synth_tx_pwr_band_group:24
	mov.b	#2, r0l
	mov.b	r0l, @synth_tx_mode_id:24
	mov.b	#3, r0l			; [F]+[B]
	checked_chord
	cmp.b	#1, r0l
	bne	.Lfail_17:16
	mov.w	@live_focus:24, r0
	cmp.w	#0x5189, r0
	bne	.Lfail_17:16
	; Render auto live frame -> "AUTO:50M OTHER" + "50W"
	mov.b	#1, r0l
	mov.b	r0l, @sim_allow_fmt:24
	jsr	@_fav_live_frame
	sub.b	r0l, r0l
	mov.b	r0l, @sim_allow_fmt:24
	mov.b	@live_box:24, r0l
	cmp.b	#'A', r0l		; "AUTO:50M OTHER"
	bne	.Lfail_17:16
	mov.b	@live_box+5:24, r0l
	cmp.b	#'5', r0l
	bne	.Lfail_17:16
	mov.b	@live_box+13:24, r0l
	cmp.b	#'R', r0l
	bne	.Lfail_17:16
	mov.b	@live_box+14:24, r0l
	cmp.b	#'5', r0l		; "50W"
	bne	.Lfail_17:16
	mov.b	@live_box+15:24, r0l
	cmp.b	#'0', r0l
	bne	.Lfail_17:16
	mov.b	@live_box+16:24, r0l
	cmp.b	#'W', r0l
	bne	.Lfail_17:16
	; HF AM (band=2, mode=4 -> auto 0x5185)
	jsr	@reset_state
	mov.b	#2, r0l
	mov.b	r0l, @synth_tx_pwr_band_group:24
	mov.b	#4, r0l
	mov.b	r0l, @synth_tx_mode_id:24
	mov.b	#3, r0l
	checked_chord
	mov.w	@live_focus:24, r0
	cmp.w	#0x5185, r0
	bne	.Lfail_17:16
	; FDP1 direct call rejects non-power index (0x0c) without opening live_focus
	sub.l	er0, er0
	mov.l	er0, @live_focus:24
	mov.b	#0x0c, r0l
	jsr	@_fav_recall_auto_pwr
	mov.w	@live_focus:24, r0
	bne	.Lfail_17:16
	; Direct 16-01 (0x5084) keeps stock menu_labels title + "50W"
	mov.b	#'H', r0l
	mov.b	r0l, @menu_labels + 132 * 35 + 15:24
	mov.b	#0x84, r0l
	jsr	@_fav_recall_menu
	mov.w	@live_focus:24, r0
	cmp.w	#0x5084, r0
	bne	.Lfail_17:16
	mov.b	#1, r0l
	mov.b	r0l, @sim_allow_fmt:24
	jsr	@_fav_live_frame
	sub.b	r0l, r0l
	mov.b	r0l, @sim_allow_fmt:24
	mov.b	@live_box:24, r0l
	cmp.b	#'H', r0l
	bne	.Lfail_17:16
	mov.b	@live_box+16:24, r0l
	cmp.b	#'W', r0l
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

	; === Test 8: F-LIST temp focus preserved across stock softkey_clear_temp_and_arm ===
	jsr	@reset_state
	mov.b	#30, r0l		; SPD (CW keyer speed)
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	#1, r0l			; simulate softkey_clear_temp_and_arm
	mov.b	r0l, @sim_turn_mode:24
	mov.l	er7, @saved_sp:24
	jsr	@_fav_live_turn
	mov.l	@saved_sp:24, er0
	cmp.l	er0, er7
	bne	.Lfail_18:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_18:16		; bit 1 must be restored
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#30, r0l
	bne	.Lfail_18:16

	; shift-multi takeover (sentinel 0xfe, timer=0) must NOT restore bit 1
	mov.b	#2, r0l
	mov.b	r0l, @sim_turn_mode:24
	jsr	@_fav_live_turn
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_18:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lfail_18:16

	; toast cleared during turn must NOT restore bit 1
	jsr	@reset_state
	mov.b	#30, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	#3, r0l
	mov.b	r0l, @sim_turn_mode:24
	jsr	@_fav_live_turn
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_18:16

	; popup opening during turn must NOT restore bit 1
	jsr	@reset_state
	mov.b	#30, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	#4, r0l
	mov.b	r0l, @sim_turn_mode:24
	jsr	@_fav_live_turn
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_18:16

	; Orphaned DSP-bar bit 1 (fid=10, both timers 0) is cleared by _fav_live_tick
	; and before stock routing in _fav_live_turn; sentinel 0xfe is untouched.
	jsr	@reset_state
	mov.b	#10, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.w	#200, r0
	mov.w	r0, @panel_popup_aux_timer:24
	jsr	@_fav_live_tick
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_19:16		; still active while aux bar open
	sub.w	r0, r0
	mov.w	r0, @panel_popup_aux_timer:24
	jsr	@_fav_live_tick
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_19:16		; cleared once aux bar closed

	; Same stale cleanup happens before stock turn routing if turn arrives first.
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	jsr	@_fav_live_turn
	mov.b	@sim_turn_seen_bit1:24, r0l
	bne	.Lfail_19:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_19:16

	; Sentinel 0xfe (shift-multi) is never cleared by stale-focus cleanup.
	mov.b	#0xfe, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	jsr	@_fav_live_tick
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_19:16

	; Version Info (panel_special_mode_flags bit 1 = 0x02) blocks _fav_f_chord.
	jsr	@reset_state
	mov.b	#0x02, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	mov.b	#2, r0l
	jsr	@_fav_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_19:16
	sub.b	r0l, r0l
	mov.b	r0l, @panel_special_mode_flags:24

	; === Test 9: Menu 19-xx (MBH1) long-hold, error-beep fix, preview, FMB1 live & RO recall ===
	mov.b	#0x10, r0l
	mov.b	r0l, @sim_mb_desc_ro+1:24	; MB_FLAG_READ_ONLY
	sub.b	r0l, r0l
	mov.b	r0l, @sim_mb_desc_edit+1:24
	mov.l	#0xffffffff, er0
	mov.l	er0, @menu_bus_abi:24
	mov.l	er0, @menu_bus_helper_abi:24
	mov.l	er0, @sim_fram_mb:24

	; 9a. Absent MBH1: long-hold on Menu >= 0x9f plays error_tone, NOT confirm beep!
	jsr	@reset_state
	mov.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#159, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.b	#2, r0l
	jsr	@_fav_long_hold
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.b	@error_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.b	@beep_confirm_calls:24, r0l
	bne	.Lfail_19:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_19:16

	; 9b. Enable MBH1 + slot 7 installed: bind slot A = 19-08 (live 160), slot B = 19-96 RO (live 161).
	mov.l	#0x4d424231, er0		; "MBB1"
	mov.l	er0, @menu_bus_abi:24
	mov.l	#0x4d424831, er0		; "MBH1"
	mov.l	er0, @menu_bus_helper_abi:24
	mov.b	#1, r0l
	mov.b	r0l, @sim_mb_slot7_installed:24

	jsr	@reset_state
	mov.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#160, r0l			; slot 7 -> 19-08
	mov.b	r0l, @menu_selected_index:24
	mov.b	#2, r0l				; [A]
	jsr	@_fav_long_hold
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.b	@beep_confirm_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#0x9f, r0l
	bne	.Lfail_19:16
	mov.b	@sim_fram_mb:24, r0l
	cmp.b	#0x42, r0l			; 'B'
	bne	.Lfail_19:16
	mov.b	@sim_fram_mb+1:24, r0l
	cmp.b	#7, r0l
	bne	.Lfail_19:16

	mov.b	#161, r0l			; slot 95 -> 19-96 (READ_ONLY)
	mov.b	r0l, @menu_selected_index:24
	mov.b	#3, r0l				; [B]
	jsr	@_fav_long_hold
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0x9f, r0l
	bne	.Lfail_19:16
	mov.b	@sim_fram_mb+2:24, r0l
	cmp.b	#95, r0l
	bne	.Lfail_19:16

	; 9c. Cold reboot reloads both 0x5800 & 0x5bf0; preview shows inverted "19-08" and "19-96".
	sub.w	r0, r0
	mov.w	r0, @fav_ram_magic:24
	jsr	@reset_state
	mov.l	#sim_payload, er2
	jsr	@_fav_f_preview
	mov.b	@sim_fram_mb_read_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+100:24, r0l
	cmp.b	#0x85, r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+101:24, r0l
	cmp.b	#'1', r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+102:24, r0l
	cmp.b	#'9', r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+103:24, r0l
	cmp.b	#'-', r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+104:24, r0l
	cmp.b	#'0', r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+105:24, r0l
	cmp.b	#'8', r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+106:24, r0l
	cmp.b	#0x85, r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+110:24, r0l
	cmp.b	#'9', r0l
	bne	.Lfail_19:16
	mov.b	@sim_payload+111:24, r0l
	cmp.b	#'6', r0l
	bne	.Lfail_19:16

	; 9d. Recall [F]+[A] (editable 19-08) -> live_focus=(0x52, 7), live_turn & live_frame invoke MBH1.
	jsr	@reset_state
	mov.b	#2, r0l
	checked_chord
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.w	@live_focus:24, r0
	cmp.w	#0x5207, r0
	bne	.Lfail_19:16
	jsr	@_fav_live_frame
	mov.b	@sim_mb_toast_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.l	@live_box:24, er0
	cmp.l	#0x4d42544f, er0		; "MBTO"
	bne	.Lfail_19:16
	jsr	@_fav_live_turn
	mov.b	@sim_mb_step_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.b	@sim_mb_last_slot:24, r0l
	cmp.b	#7, r0l
	bne	.Lfail_19:16

	; 9e. Recall [F]+[B] (READ_ONLY 19-96) -> opens Menu browse at live index 161 (never live overlay).
	jsr	@reset_state
	mov.b	#3, r0l
	checked_chord
	mov.w	@live_focus:24, r0
	bne	.Lfail_19:16
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x08, r0l
	bne	.Lfail_19:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#161, r0l
	bne	.Lfail_19:16

	; 9f. Uninstall slot 7: preview shows inverted "N/A", [F]+[A] error-beeps, 19-96 shifts to live 160.
	sub.b	r0l, r0l
	mov.b	r0l, @sim_mb_slot7_installed:24
	jsr	@reset_state
	mov.l	#sim_payload, er2
	jsr	@_fav_f_preview
	mov.l	@sim_payload+100:24, er0
	cmp.l	#0x834e2f41, er0		; [0x83, 'N', '/', 'A']
	bne	.Lfail_19:16
	mov.b	#2, r0l
	checked_chord
	mov.b	@error_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_19:16
	mov.b	@beep_confirm_calls:24, r0l
	bne	.Lfail_19:16
	mov.b	#3, r0l				; 19-96 now resolves to shifted live index 160
	checked_chord
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#160, r0l
	bne	.Lfail_19:16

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
.Lfail_18:
	mov.b	#18, r0l
	rts
.Lfail_19:
	mov.b	#19, r0l
	rts

	.include "patches/menu-favorites/test_fk.s"
