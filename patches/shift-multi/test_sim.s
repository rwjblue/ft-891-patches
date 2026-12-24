; Shift MULTI: stock handoff, display focus, Shift binding and FK faults.
	.h8300sx

	.section .data
	.align 4
	; Minimal fake menu_labels table covering indices 0x84..0x89 (16-01..16-06)
	; Real stock layout: 5-char ID + 10-char group + 20-char item title
	.global menu_labels
menu_labels:
	.space 132 * 35, 0x20
	.ascii "16-01TX GNRL   HF SSB PWR          "
	.ascii "16-02TX GNRL   HF AM PWR           "
	.ascii "16-03TX GNRL   HF PWR              "
	.ascii "16-04TX GNRL   50M SSB PWR         "
	.ascii "16-05TX GNRL   50M AM PWR          "
	.ascii "16-06TX GNRL   50M PWR             "
	.space 22 * 35, 0x20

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
	.global key_dispatch_state
key_dispatch_state:
	.space 1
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
	.global menu_selected_index, menu_cursor_row, active_function_id
menu_selected_index:
	.space 1
menu_cursor_row:
	.space 1
active_function_id:
	.space 1
	.global synth_tx_pwr_band_group, synth_tx_mode_id
synth_tx_pwr_band_group:
	.space 1
synth_tx_mode_id:
	.space 1
	.global softkey_temp_func_id
softkey_temp_func_id:
	.space 1
	.align 2
	.global wait_display_flags
wait_display_flags: .space 1
adjust_inactive: .space 1
adjust_popup: .space 1
	.align 2
	.global softkey_focus_timer
softkey_focus_timer:
	.space 2
	.global panel_meter_agc_popup_timer
panel_meter_agc_popup_timer:
	.space 2
	.global panel_aux_popup_timer
panel_aux_popup_timer:
	.space 2
	.global panel_meter_agc_popup_type
panel_meter_agc_popup_type:
	.space 1

	; Scratch RAM (0xFF9006..0xFF900b)
	.align 2
	.global sm_ram_magic
sm_ram_magic:
	.space 2
	.global sm_ram_buf
sm_ram_buf:
	.space 2
	.global sm_ram_shift
sm_ram_shift:
	.space 1
	.global sm_ram_toast_entry
sm_ram_toast_entry:
	.space 1
	.global sm_f_state
sm_f_state: .space 1

	.align 4
	.global fp_marker
fp_marker: .space 4
fp_action_calls: .space 1
fp_last_code: .space 1
fp_last_op: .space 1
error_calls: .space 1
func_press_calls: .space 1
func_rel_calls: .space 1
last_func_id: .space 1
	.align 4
	.global menu_bus_abi, menu_bus_helper_abi
menu_bus_abi: .space 4
menu_bus_helper_abi: .space 4
sim_mb_slot7_installed: .space 1
sim_mb_step_calls: .space 1
sim_mb_toast_calls: .space 1
sim_mb_last_slot: .space 1
	.align 2
sim_mb_desc_edit: .space 32
sim_mb_desc_ro: .space 32

	.align 4
sim_fram:
	.space 4
	.global status_overlay_flags
status_overlay_flags: .space 1
toast_buf:
	.space 28
next_overlay: .space 1

	.align 4
fram_read_calls:
	.space 1
fram_write_calls:
	.space 1
beep_confirm_calls:
	.space 1
stock_adjust_calls:
	.space 1
last_adjust_temp_id:
	.space 1
last_adjust_cw_flags:
	.space 1
last_adjust_popup_flags:
	.space 1
aux_close_calls:
	.space 1
magc_close_calls:
	.space 1
menu_edit_calls:
	.space 1
last_menu_edit_idx:
	.space 1
menu_save_calls:
	.space 1
last_menu_save_cursor:
	.space 1
stock_toast_calls:
	.space 1
last_stock_toast_id:
	.space 1
menu_format_calls:
	.space 1
last_menu_format_idx:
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
	btst #7, @multi_fault:24
	beq .Lread_tail
	bset #0, @sm_ram_buf+1:24
.Lread_tail:
	btst #1, @multi_fault:24
	bne .Lclobber:16
	mov.b	@er1+, r0l
	mov.b	r0l, @er3
	bra .Lclobber:16

	.global fram_write_block
fram_write_block:
	cmp.w	#0x5804, r1
	bne	.Lbad_fram:16
	cmp.w	#3, r2
	bne	.Lbad_fram:16
	mov.b	@fram_write_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_write_calls:24
	btst #2, @multi_fault:24
	bne .Lclobber:16
	mov.l	#sim_fram, er1
	mov.b	@er3+, r0l
	mov.b	r0l, @er1
	add.l	#1, er1
	mov.b	@er3+, r0l
	mov.b	r0l, @er1
	add.l	#1, er1
	btst #3, @multi_fault:24
	bne .Lclobber
	mov.b	@er3+, r0l
	mov.b	r0l, @er1
	btst #4, @multi_fault:24
	beq .Lsaved_fault
	bset #1, @multi_fault:24
.Lsaved_fault:
	btst #5, @multi_fault:24
	beq .Llive_fault
	bclr #0, @sim_fram+2:24
.Llive_fault:
	btst #6, @multi_fault:24
	beq .Lclobber
	bset #0, @sm_ram_buf+1:24
.Lclobber:
	mov.l #0xdead0001, er0
	mov.l #0xdead0002, er1
	mov.l #0xdead0003, er2
	mov.l #0xdead0004, er3
	rts

.Lbad_fram:
	mov.b	#99, r0l
	rts

	.global function_grid_cursor_to_func_id
function_grid_cursor_to_func_id:
	mov.b	@sim_flist_cursor:24, r0l
	rts

	.global beep_long_hold_confirm, beep_error_tone
beep_long_hold_confirm:
	mov.b	@beep_confirm_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @beep_confirm_calls:24
	rts
beep_error_tone:
	mov.b	@error_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @error_calls:24
	rts

	.global function_press_dispatch, function_short_release_dispatch
function_press_dispatch:
	mov.b	r0l, @last_func_id:24
	mov.b	@func_press_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @func_press_calls:24
	mov.l	#0xdead00fe, er4	; stock dispatch may clobber er4..er6
	mov.l	#0xdead0005, er5
	mov.l	#0xdead0006, er6
	rts
function_short_release_dispatch:
	mov.b	r0l, @last_func_id:24
	mov.b	@func_rel_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @func_rel_calls:24
	mov.l	#0xdead00fd, er4
	mov.l	#0xdead0015, er5
	mov.l	#0xdead0016, er6
	rts

	.global fp_action
fp_action:
	mov.b	r0l, @fp_last_code:24
	mov.b	r0h, @fp_last_op:24
	mov.b	@fp_action_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fp_action_calls:24
	mov.b	@fp_last_code:24, r0l
	cmp.b	#0xa1, r0l
	beq	.Lfp_qtune:8
	sub.l	er1, er1
	rts
.Lfp_qtune:
	mov.l	#sim_qtune_lbl, er1
	rts
	.section .rodata
sim_qtune_lbl:
	.byte	5
	.ascii	"QTUNE"
	.text
	.align 2

	.global key_press_dispatch
key_press_dispatch:
	bclr #3, @radio_mode_flags:24
	rts

	.global panel_popup_aux_close
panel_popup_aux_close:
	mov.w	#0xabcd, r4
	bclr	#3, @panel_popup_screen_flags:24
	sub.w	r0, r0
	mov.w	r0, @panel_aux_popup_timer:24
	mov.b	@aux_close_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @aux_close_calls:24
	rts

	.global panel_popup_meter_agc_close
panel_popup_meter_agc_close:
	mov.w	#0xabcd, r4
	bclr	#4, @panel_popup_screen_flags:24
	sub.w	r0, r0
	mov.w	r0, @panel_meter_agc_popup_timer:24
	mov.b	@magc_close_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @magc_close_calls:24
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
	mov.b	@panel_popup_screen_flags:24, r0l
	mov.b	r0l, @last_adjust_popup_flags:24
	; Simulate stock DSP-bar / Meter-AGC popup open when adjust_popup != 0
	mov.b	@adjust_popup:24, r0l
	beq	.Lmad_toast:8
	or.b	r0l, @panel_popup_screen_flags:24
	btst	#3, r0l
	beq	.Lmad_pop4:8
	mov.w	#200, r0
	mov.w	r0, @panel_aux_popup_timer:24
	bra	.Lmad_ret:16
.Lmad_pop4:
	btst	#4, r0l
	beq	.Lmad_ret:16
	mov.w	#200, r0
	mov.w	r0, @panel_meter_agc_popup_timer:24
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#14, r0l
	beq	.Lmad_agc:8
	sub.b	r0l, r0l
	bra	.Lmad_type:8
.Lmad_agc:
	mov.b	#1, r0l
.Lmad_type:
	mov.b	r0l, @panel_meter_agc_popup_type:24
	bra	.Lmad_ret:16
.Lmad_toast:
	; Simulate stock softkey_clear_temp_and_arm when temp bit was set
	mov.b	@cw_edit_and_list_flags:24, r0l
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
	mov.b	@menu_selected_index:24, r0l
	mov.b	r0l, @last_menu_save_cursor:24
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
	.global mb_api_live_to_slot, mb_api_slot_to_live, mb_api_get_desc, mb_api_step_and_commit, mb_api_format_toast
mb_api_slot_to_live:
	cmp.b	#1, r0l
	beq	.Lmb_s2l_1:8
	cmp.b	#7, r0l
	beq	.Lmb_s2l_7:8
	cmp.b	#95, r0l
	beq	.Lmb_s2l_95:8
	bra	.Lmb_none:16
.Lmb_s2l_1:
	mov.l	#sim_mb_desc_edit, er0
	mov.b	#159, r1l
	rts
.Lmb_s2l_7:
	mov.b	@sim_mb_slot7_installed:24, r0l
	beq	.Lmb_none:16
	mov.l	#sim_mb_desc_edit, er0
	mov.b	#160, r1l
	rts
.Lmb_s2l_95:
	mov.l	#sim_mb_desc_ro, er0
	mov.b	#161, r1l
	rts
mb_api_live_to_slot:
	cmp.b	#159, r0l
	beq	.Lmb_l2s_1:8
	cmp.b	#160, r0l
	beq	.Lmb_l2s_7:8
	cmp.b	#161, r0l
	beq	.Lmb_l2s_95:8
	bra	.Lmb_none:8
.Lmb_l2s_1:
	mov.l	#sim_mb_desc_edit, er0
	mov.b	#1, r1l
	rts
.Lmb_l2s_7:
	mov.b	@sim_mb_slot7_installed:24, r0l
	beq	.Lmb_none:8
	mov.l	#sim_mb_desc_edit, er0
	mov.b	#7, r1l
	rts
.Lmb_l2s_95:
	mov.l	#sim_mb_desc_ro, er0
	mov.b	#95, r1l
	rts
mb_api_get_desc:
	mov.l	#0xdeadbeef, er2	; model caller-saved clobber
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
	bne	.Lmb_step_no:8
	mov.b	@sim_mb_slot7_installed:24, r0l
	beq	.Lmb_step_no:8
.Lmb_step_ok:
	mov.b	@sim_mb_step_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_mb_step_calls:24
	mov.b	#1, r0l
	rts
.Lmb_step_no:
	sub.b	r0l, r0l
	rts
mb_api_format_toast:
	mov.b	r0l, @sim_mb_last_slot:24
	mov.b	@sim_mb_toast_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_mb_toast_calls:24
	mov.l	#0x534d4d42, er0		; "SMMB"
	mov.l	er0, @er3
	bset	#0, @status_overlay_flags:24
	mov.b	#1, r0l
	rts

menu_item_format_value:
	mov.b	r0l, @last_menu_format_idx:24
	mov.b	@menu_format_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @menu_format_calls:24
	; Model stock 15-byte formatter (digits without 'W'; shared toast appends 'W').
	mov.b	#0x21, r0l
	mov.b	r0l, @(14:16, er3)
	mov.b	#0x35, r0l		; '5'
	mov.b	r0l, @er3+
	mov.b	#0x30, r0l		; '0'
	mov.b	r0l, @er3+
	mov.b	#0x20, r0l		; ' '
	mov.b	r0l, @er3+
	rts

reset_io:
	sub.b	r0l, r0l
	mov.b	r0l, @key_dispatch_state:24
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
	mov.b	r0l, @synth_tx_pwr_band_group:24
	mov.b	r0l, @synth_tx_mode_id:24
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	r0l, @panel_meter_agc_popup_type:24
	mov.b	r0l, @adjust_popup:24
	mov.b	r0l, @fram_read_calls:24
	mov.b	r0l, @fram_write_calls:24
	mov.b	r0l, @beep_confirm_calls:24
	mov.b	r0l, @stock_adjust_calls:24
	mov.b	r0l, @aux_close_calls:24
	mov.b	r0l, @magc_close_calls:24
	mov.b	r0l, @menu_edit_calls:24
	mov.b	r0l, @menu_save_calls:24
	mov.b	r0l, @stock_toast_calls:24
	mov.b	r0l, @menu_format_calls:24
	mov.b	r0l, @sim_mb_step_calls:24
	mov.b	r0l, @sim_mb_toast_calls:24
	mov.b	r0l, @fp_action_calls:24
	mov.b	r0l, @error_calls:24
	mov.b	r0l, @func_press_calls:24
	mov.b	r0l, @func_rel_calls:24
	mov.b	r0l, @menu_cursor_row:24
	mov.b	r0l, @active_function_id:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.w	r0, @panel_meter_agc_popup_timer:24
	mov.w	r0, @panel_aux_popup_timer:24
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
	mov.w	r0, @sm_ram_magic:24

	; A plain turn, even on a toggle, cannot seed the binding or edit a setting.
	jsr	@reset_io
	jsr	@_sm_multi_knob
	mov.b	@fram_read_calls:24, r0l
	bne	.Lfail_1:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_1:16
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16

	; A previous installation bound Shift to WDH. The retired byte is ignored.
	jsr	@reset_io
	mov.l	#0x4dffcaff, er0
	mov.l	er0, @sim_fram:24
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_sm_multi_knob
	mov.b	@last_adjust_temp_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_1:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_1:16		; must re-assert temp bit with 0xfe sentinel
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lfail_1:16

	; While [F] is held, toast overlay temporarily reveals WDH (10) & restores 0xfe
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@stock_toast_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@last_stock_toast_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_1:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lfail_1:16

	; Release [F]: next overlay frame dismisses 0xfe toast immediately
	sub.l	er0, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @key_event_flags:24
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_1:16
	mov.w	@softkey_focus_timer:24, r0
	bne	.Lfail_1:16

	; Regression: external recall of SAME func_id (WDH = 10) while focused on
	; adjustable soft key B (WDH/MON) replaces 0xfe -> next plain MULTI keeps temp focus
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	#1, r0l			; focus B (adjustable)
	mov.b	r0l, @softkey_and_scope_flags:24
	mov.b	#10, r0l		; menu-favorites recalled WDH (10 != 0xfe)
	mov.b	r0l, @softkey_temp_func_id:24
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay	; must NOT dismiss external temp focus!
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	beq	.Lfail_2:16
	jsr	@_sm_multi_knob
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
	jsr	@_sm_multi_knob
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail_2:16
	mov.b	@last_adjust_cw_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lfail_2:16		; cleared our 0xfe sentinel before stock

	mov.b	#0x80, r0l		; Quick Dial active
	mov.b	r0l, @softkey_and_scope_flags:24
	jsr	@_sm_multi_knob
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_2:16

	; Inactive WDH returns without starting a timer or clearing bit 1.
	jsr	@reset_io
	mov.b	#1, r0l
	mov.b	r0l, @adjust_inactive:24
	mov.b	r0l, @active_key_code:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_sm_multi_knob
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	bne	.Lfail_2:16
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail_2:16
	sub.b	r0l, r0l
	mov.b	r0l, @adjust_inactive:24

	sub.w	r0, r0
	mov.w	r0, @sm_ram_magic:24
	mov.l	#0xffffffff, er0
	mov.l	er0, @sim_fram:24
	; === Test 3: Shift MULTI default TOOL:PWR resolves active TX VFO with 0 FRAM writes ===
	jsr	@reset_io
	mov.b	#0x80, r0l		; Quick Dial active (Shift MULTI still fires!)
	mov.b	r0l, @softkey_and_scope_flags:24
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#0x11, r0l
	mov.b	r0l, @menu_selected_index:24
	mov.l	#0x12345678, er4
	jsr	@_sm_multi_knob
	cmp.l	#0x12345678, er4
	bne	.Lfail_3:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_3:16		; lazy seed: zero FRAM writes on default turn
	mov.b	@sm_ram_buf:24, r0l
	bne	.Lfail_3:16		; unpersisted default discriminator 0x00
	mov.b	@sm_ram_shift:24, r0l
	cmp.b	#0xa5, r0l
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
	mov.b	@last_menu_save_cursor:24, r0l
	cmp.b	#0x11, r0l		; restored BEFORE menu_save_if_dirty!
	bne	.Lfail_3:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x11, r0l		; restored
	bne	.Lfail_3:16

	; Version Info (panel_special_mode_flags bit 1 = 0x02) blocks Shift MULTI turn & F-LIST bind.
	mov.b	#0x02, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	mov.b	#0x00, r0l
	mov.b	r0l, @key_event_flags:24
	jsr	@_sm_multi_knob
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#1, r0l			; passed through to stock
	bne	.Lfail_3:16
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	sub.b	r0l, r0l
	jsr	@_sm_f_chord
	cmp.b	#0, r0l			; blocked by Version Info
	bne	.Lfail_3:16
	sub.b	r0l, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	r0l, @stock_adjust_calls:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
	bset	#1, @cw_edit_and_list_flags:24
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lfail_3:16

	; Preserve the existing overlay bits and show AUTO:HF SSB + 50W.
	mov.b	#0x08, r0l
	mov.b	r0l, @status_overlay_flags:24
	mov.b	r0l, @next_overlay:24
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@menu_format_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_4:16
	mov.b	@last_menu_format_idx:24, r0l
	cmp.b	#0x84, r0l
	bne	.Lfail_4:16
	mov.b	@toast_buf:24, r0l
	cmp.b	#0x41, r0l		; 'A' of "AUTO:HF SSB   "
	bne	.Lfail_4:16
	mov.b	@toast_buf+5:24, r0l
	cmp.b	#0x48, r0l		; 'H'
	bne	.Lfail_4:16
	mov.b	@status_overlay_flags:24, r0l
	cmp.b	#0x09, r0l
	bne	.Lfail_4:16
	mov.b	@next_overlay:24, r0l
	cmp.b	#0x08, r0l
	bne	.Lfail_4:16
	mov.b	@toast_buf+14:24, r0l
	cmp.b	#0x35, r0l		; '5' of "50W"
	bne	.Lfail_4:16
	mov.b	@toast_buf+15:24, r0l
	cmp.b	#0x30, r0l		; '0'
	bne	.Lfail_4:16
	mov.b	@toast_buf+16:24, r0l
	cmp.b	#0x57, r0l		; 'W'
	bne	.Lfail_4:16

	; 50 MHz CW (band=4, mode=2) resolves TOOL:PWR to 16-06 (0x89), auto tag 0xb5 -> "AUTO:50M OTHER" + "50W"
	mov.b	#4, r0l
	mov.b	r0l, @synth_tx_pwr_band_group:24
	mov.b	#2, r0l
	mov.b	r0l, @synth_tx_mode_id:24
	; A paused F hold still owns Shift MULTI even after the toast expires.
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	r0l, @cw_edit_and_list_flags:24
	jsr	@_sm_multi_knob
	mov.b	@menu_edit_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_4:16
	mov.b	@last_menu_edit_idx:24, r0l
	cmp.b	#0x89, r0l
	bne	.Lfail_4:16
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	#0xb5, r0l
	bne	.Lfail_4:16
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@toast_buf:24, r0l
	cmp.b	#0x41, r0l		; 'A' of "AUTO:50M OTHER"
	bne	.Lfail_4:16
	mov.b	@toast_buf+13:24, r0l
	cmp.b	#0x52, r0l		; 'R'
	bne	.Lfail_4:16
	mov.b	@toast_buf+16:24, r0l
	cmp.b	#0x57, r0l		; 'W'
	bne	.Lfail_4:16

	; Direct 16-01 (0x84) uses stock menu_labels title ("HF SSB PWR") + "50W"
	mov.b	#0x84, r0l
	mov.b	r0l, @sm_ram_toast_entry:24
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@toast_buf:24, r0l
	cmp.b	#0x48, r0l		; 'H' of "HF SSB PWR"
	bne	.Lfail_4:16
	mov.b	@toast_buf+16:24, r0l
	cmp.b	#0x57, r0l		; 'W'
	bne	.Lfail_4:16

	; Releasing [F] & turning plain MULTI in Quick Dial clears toast -> stock
	sub.b	r0l, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	r0l, @active_key_code:24
	sub.l	er0, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_sm_multi_knob
	mov.b	@stock_adjust_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_5:16
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@stock_toast_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_5:16

	; Neither TX nor an already-consumed chord may invoke the editor.
	jsr	@reset_io
	jsr	@_sm_f_press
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
	jsr	@_sm_multi_knob
	mov.b	@last_adjust_cw_flags:24, r0l
	btst	#1, r0l
	bne	.Lfail_5:16
	sub.b	r0l, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#1, r0l
	mov.b	r0l, @key_event_flags:24
	jsr	@_sm_multi_knob
	mov.b	@menu_edit_calls:24, r0l
	bne	.Lfail_5:16
	mov.b	@menu_save_calls:24, r0l
	bne	.Lfail_5:16

	; An unchorded F in browse replays the deferred stock exit exactly once.
	jsr	@reset_io
	bset	#3, @radio_mode_flags:24
	jsr	@_sm_f_press
	cmp.b	#0, r0l
	beq	.Lfail_8:16
	jsr	@_sm_menu_exit
	btst	#3, @radio_mode_flags:24
	bne	.Lfail_8:16
	jsr	@_sm_menu_exit
	cmp.b	#0, r0l
	bne	.Lfail_8:16

	; Bind an editable Menu row with F + push MULTI.
	jsr	@reset_io
	mov.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#0x86, r0l
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	jsr	@_sm_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@sim_fram:24, r0l
	cmp.b	#0x53, r0l		; explicit bind writes 'S'
	bne	.Lfail_8:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0x86, r0l
	bne	.Lfail_8:16

	; 17-01 RESET (0x9b) binds on F+push MULTI, no-ops on F+turn, opens Menu browse on F+push RX
	mov.b	#0x9b, r0l
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	jsr	@_sm_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0x9b, r0l
	bne	.Lfail_8:16
	jsr	@reset_io
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_sm_multi_knob
	mov.b	@menu_edit_calls:24, r0l
	bne	.Lfail_8:16
	sub.b	r0l, r0l
	jsr	@_sm_f_chord		; normal RX F+push MULTI -> Menu browse at 0x9b
	cmp.b	#1, r0l
	bne	.Lfail_8:16
	mov.b	@radio_mode_flags:24, r0l
	cmp.b	#0x08, r0l
	bne	.Lfail_8:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x9b, r0l
	bne	.Lfail_8:16

	; === Test 5: F-LIST momentary MOX passes; non-adjustable SPL binds & invokes; SPD binds ===
	jsr	@reset_io
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#18, r0l		; MOX (momentary -> passes through)
	mov.b	r0l, @sim_flist_cursor:24
	sub.b	r0l, r0l
	jsr	@_sm_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_9:16

	mov.b	#4, r0l			; SPL (non-adjustable -> binds & runs on F+push RX)
	mov.b	r0l, @sim_flist_cursor:24
	sub.b	r0l, r0l
	jsr	@_sm_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0xc4, r0l
	bne	.Lfail_9:16
	jsr	@reset_io
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_sm_multi_knob		; F+turn is safe no-op
	mov.b	@stock_adjust_calls:24, r0l
	bne	.Lfail_9:16
	sub.b	r0l, r0l
	jsr	@_sm_f_chord		; F+push on RX runs press+short-release for SPL (4)
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@func_press_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@func_rel_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_9:16
	mov.b	@last_func_id:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_9:16
	mov.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24

	mov.b	#30, r0l		; SPD (adjustable)
	mov.b	r0l, @sim_flist_cursor:24
	sub.b	r0l, r0l
	jsr	@_sm_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@sim_fram:24, r0l
	cmp.b	#0x53, r0l		; explicit bind writes 'S'
	bne	.Lfail_10:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0xde, r0l		; 0xc0 + 30 (SPD)
	bne	.Lfail_10:16

	; === Test 6: _sm_f_preview renders Shift MULTI F-LIST ("MLT:SPD") & Menu ("MLT:HF SSB PWR") ===
	mov.l	#sim_payload, er2
	jsr	@_sm_f_preview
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
	mov.b	r0l, @sm_ram_shift:24
	mov.l	#sim_payload, er2
	jsr	@_sm_f_preview
	mov.b	@sim_payload+45:24, r0l
	cmp.b	#0x48, r0l		; 'H' (HF SSB PWR)
	bne	.Lfail_10:16
	mov.b	@sim_payload+52:24, r0l
	cmp.b	#0x50, r0l		; 'P'
	bne	.Lfail_10:16

	; TOOL:PWR preview resolves active TX VFO (50 MHz AM -> "MLT:50M AM PWR ")
	mov.b	#0xa5, r0l
	mov.b	r0l, @sm_ram_shift:24
	mov.b	#5, r0l
	mov.b	r0l, @synth_tx_pwr_band_group:24
	mov.b	#4, r0l
	mov.b	r0l, @synth_tx_mode_id:24
	mov.l	#sim_payload, er2
	jsr	@_sm_f_preview
	mov.b	@sim_payload+45:24, r0l
	cmp.b	#'5', r0l
	bne	.Lfail_10:16
	mov.b	@sim_payload+49:24, r0l
	cmp.b	#'A', r0l
	bne	.Lfail_10:16
	mov.b	@sim_payload+52:24, r0l
	cmp.b	#'P', r0l
	bne	.Lfail_10:16

	; Verify fk_multi_bind: rejects 0xc0, accepts 0xa1 (QTUNE) & 0xa5 (PWR)
	jsr	@reset_io
	mov.w	#0xc000, r1
	jsr	@fk_multi_bind
	cmp.b	#0, r0l
	bne	.Lfail_10:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_10:16
	mov.w	#0xa100, r1
	jsr	@fk_multi_bind
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0xa1, r0l
	bne	.Lfail_10:16
	; Preview "MLT:QTUNE", F+turn safe no-op, F+push RX calls fp_action(0xa1, 1)
	mov.l	#0x46504131, er0
	mov.l	er0, @fp_marker:24
	mov.l	#sim_payload, er2
	jsr	@_sm_f_preview
	mov.b	@sim_payload+45:24, r0l
	cmp.b	#'Q', r0l
	bne	.Lfail_10:16
	mov.b	@sim_payload+49:24, r0l
	cmp.b	#'E', r0l
	bne	.Lfail_10:16
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_sm_multi_knob
	mov.b	@fp_action_calls:24, r0l
	cmp.b	#1, r0l			; only preview's lookup (op=0), turn did NOT call fp_action!
	bne	.Lfail_10:16
	sub.b	r0l, r0l
	jsr	@_sm_f_chord		; F+push RX -> fp_action(0xa1, 1)
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@fp_action_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_10:16
	mov.b	@fp_last_op:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.w	#0xa500, r1
	jsr	@fk_multi_bind
	cmp.b	#1, r0l
	bne	.Lfail_10:16
	mov.b	@sim_fram:24, r0l
	cmp.b	#0x53, r0l
	bne	.Lfail_10:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#0xa5, r0l
	bne	.Lfail_10:16

	; === Test 7: DSP-bar (bit 3) and AGC (bit 4) popup ownership & handback ===
	jsr	@reset_io
	mov.b	#0xca, r0l		; Shift MULTI = WDH (10)
	mov.b	r0l, @sm_ram_shift:24
	mov.b	#0x08, r0l
	mov.b	r0l, @adjust_popup:24
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @key_dispatch_state:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.l	#0x2468ace0, er4
	jsr	@_sm_multi_knob		; click 1 -> opens 0x08 + stamps 0x534d
	cmp.l	#0x2468ace0, er4
	bne	.Lfail_11:16
	mov.w	@panel_aux_popup_timer:24, r0
	cmp.w	#0x534d, r0
	bne	.Lfail_11:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	bne	.Lfail_11:16
	jsr	@_sm_multi_knob		; click 2 -> closes & redispatches WDH
	mov.b	@aux_close_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_11:16
	mov.b	@last_adjust_temp_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_11:16
	mov.b	@last_adjust_popup_flags:24, r0l
	bne	.Lfail_11:16
	; Release [F] and turn plain MULTI -> closes our 0x534d popup before stock
	sub.b	r0l, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @key_dispatch_state:24
	mov.b	r0l, @adjust_popup:24
	sub.l	er0, er0
	mov.l	er0, @debounced_key_matrix:24
	; Releasing [F] closes our 0x534d DSP bar on the very next overlay frame
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@aux_close_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_11:16
	mov.b	@panel_popup_screen_flags:24, r0l
	bne	.Lfail_11:16
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail_11:16
	jsr	@_sm_multi_knob
	mov.b	@aux_close_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_11:16
	mov.b	@last_adjust_popup_flags:24, r0l
	bne	.Lfail_11:16

	; Stock DSP bar (timer=200) stays open on overlay frames and plain turns;
	; [F] press marks sm_f_state=1 so immediate [F]+turn closes plain bar & fires Shift MULTI.
	mov.b	#0x08, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.w	#200, r0
	mov.w	r0, @panel_aux_popup_timer:24
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@aux_close_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_11:16
	jsr	@_sm_multi_knob
	mov.b	@aux_close_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_11:16
	jsr	@_sm_f_press
	cmp.b	#0, r0l
	bne	.Lfail_11:16
	mov.b	@sm_f_state:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_11:16
	mov.b	#1, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @key_dispatch_state:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.b	#0x08, r0l
	mov.b	r0l, @adjust_popup:24
	jsr	@_sm_multi_knob
	mov.b	@aux_close_calls:24, r0l
	cmp.b	#3, r0l
	bne	.Lfail_11:16
	mov.b	@last_adjust_temp_id:24, r0l
	cmp.b	#10, r0l
	bne	.Lfail_11:16

	; Meter/AGC (bit 4, AGC=14): owned across clicks, closed on plain handback,
	; foreign MTR (type=0) untouched, stale 0xce cleared by _sm_f_press.
	jsr	@reset_io
	mov.b	#0xce, r0l		; Shift MULTI = AGC (14)
	mov.b	r0l, @sm_ram_shift:24
	mov.b	#0x10, r0l
	mov.b	r0l, @adjust_popup:24
	mov.b	#1, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @key_dispatch_state:24
	mov.l	#0x02000000, er0
	mov.l	er0, @debounced_key_matrix:24
	jsr	@_sm_multi_knob		; click 1 -> opens 0x10, type=1, toast=0xce
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	#0xce, r0l
	bne	.Lfail_11:16
	jsr	@_sm_multi_knob		; click 2 -> closes & redispatches AGC
	mov.b	@magc_close_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_11:16
	mov.b	@last_adjust_temp_id:24, r0l
	cmp.b	#14, r0l
	bne	.Lfail_11:16
	sub.b	r0l, r0l
	mov.b	r0l, @active_key_code:24
	mov.b	r0l, @adjust_popup:24
	sub.l	er0, er0
	mov.l	er0, @debounced_key_matrix:24
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay	; [F] release closes owned 0x10 immediately
	mov.b	@magc_close_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_11:16
	mov.b	@panel_popup_screen_flags:24, r0l
	bne	.Lfail_11:16
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail_11:16
	jsr	@_sm_multi_knob		; subsequent plain turn sees clean screen
	mov.b	@magc_close_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_11:16
	mov.b	@last_adjust_popup_flags:24, r0l
	bne	.Lfail_11:16
	; Foreign MTR (type=0) must stay open on overlay and plain turn even if toast_entry were 0xce
	mov.b	#0xce, r0l
	mov.b	r0l, @sm_ram_toast_entry:24
	mov.b	#0x10, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	sub.b	r0l, r0l
	mov.b	r0l, @panel_meter_agc_popup_type:24
	mov.l	#toast_buf, er3
	jsr	@_sm_toast_overlay
	mov.b	@magc_close_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_11:16
	jsr	@_sm_multi_knob
	mov.b	@magc_close_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_11:16
	sub.b	r0l, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	jsr	@_sm_f_press		; clears stale 0xce once bit 4 is gone
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	#0xff, r0l
	bne	.Lfail_11:16

	jmp @test_fk_multi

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

	.section .bss
	.align 4
	.global cat_cmd_buffer
cat_cmd_buffer: .space 60
stage_guard: .space 4
multi_fault: .space 1

	.text
	.align 2
	.global fk_idle
fk_idle:
	btst #0, @multi_fault:24       ; busy after SPI load
	bne .Lblocked
	mov.b #1, r0l
	rts
.Lblocked:
	sub.b r0l, r0l
	rts

; Include space for the handler's saved registers, calls and slot pointer
; in the 48-byte stack budget. Clobber ER0..3 in each SPI stub.
	.macro binding request, result
	mov.l #0x12345678, er0
	mov.l er0, @(-28:16,er7)
	mov.w #\request, r1
	jsr @fk_multi_owner
	cmp.b #\result, r0l
	bne .Lfail_fk:16
	mov.l @(-28:16,er7), er1
	cmp.l #0x12345678, er1
	bne .Lfail_fk:16
	.endm
	.macro writes n
	mov.b @fram_write_calls:24, r0l
	cmp.b #\n, r0l
	bne .Lfail_fk:16
	.endm
	.macro cold
	sub.w r0, r0
	mov.w r0, @sm_ram_magic:24
	.endm
	.macro fault bit, value, result
	bset #\bit, @multi_fault:24
	binding \value, \result
	bclr #\bit, @multi_fault:24
	.endm

test_fk_multi:
	jsr @reset_io
	cold
	mov.l #0x11223344, er0
	mov.l er0, @sm_ram_buf:24
	mov.l er0, @stage_guard:24
	mov.l #0x4dc3e9aa, er0        ; corrupt SHIFT (0xe9 ATAS UP -> use default 0xa5)
	mov.l er0, @sim_fram:24
	binding 0xff01, 0xa5
	binding 0xa501, 0xa5
	fault 0, 0xc901, 0xfe
	mov.l @sm_ram_buf:24, er0
	cmp.l #0x11223344, er0
	bne .Lfail_fk:16
	mov.w @sm_ram_magic:24, r0
	bne .Lfail_fk:16
	fault 1, 0x8601, 0xff         ; short initial reads cannot seed over a reserved byte
	writes 0
	; Cold migration: legacy 'M' + 0x84 reads as 0xa5; no-op W 0xa5 = 0 writes; W 0x84 upgrades to 'S'
	mov.l #0x4d7784aa, er0
	mov.l er0, @sim_fram:24
	binding 0xff01, 0xa5
	binding 0xa501, 0xa5
	writes 0
	; Warm migrated 'M' + 0x84: ensure_loaded sets RAM ['M', 0x77, 0xa5] with 0 FRAM writes
	mov.l #sim_payload, er2
	jsr @_sm_f_preview
	writes 0
	binding 0xff01, 0xa5
	binding 0xa501, 0xa5          ; warm preflight checks FRAM == ['M', 0x77, 0x84] -> 0 writes!
	writes 0
	bset #0, @sim_fram+2:24       ; diverge FRAM behind warm migrated cache -> SAVE
	binding 0xa501, 0xff
	binding 0x8401, 0xff
	bclr #0, @sim_fram+2:24
	binding 0x8401, 0x84          ; explicit 16-01 upgrades FRAM + RAM to ['S', 0x77, 0x84]
	writes 1
	mov.l @sim_fram:24, er0
	cmp.l #0x537784aa, er0
	bne .Lfail_fk:16
	; Warm unpersisted default (0x00): 0 writes on preview & no-op W 0xa5, catches surprise FRAM
	cold
	mov.l #0xffffffaa, er0
	mov.l er0, @sim_fram:24
	mov.l #sim_payload, er2
	jsr @_sm_f_preview
	writes 1
	binding 0xff01, 0xa5
	binding 0xa501, 0xa5
	writes 1
	mov.l #0x53cac3aa, er0        ; surprise valid record in FRAM -> preflight rejects!
	mov.l er0, @sim_fram:24
	binding 0xa501, 0xff
	binding 0x8601, 0xff
	mov.l #0xffffffaa, er0
	mov.l er0, @sim_fram:24
	; Preserve toast_entry byte (+3) across cold write priming
	cold
	mov.l #0x11223344, er0
	mov.l er0, @sm_ram_buf:24
	mov.l #0x4dc3e9aa, er0
	mov.l er0, @sim_fram:24
	binding 0xc901, 0xc9
	binding 0xc901, 0xc9
	binding 0xff01, 0xc9
	writes 2
	mov.l @sim_fram:24, er0
	cmp.l #0x53cac9aa, er0
	bne .Lfail_fk:16
	bset #0, @sim_fram+1:24       ; live and saved now disagree
	binding 0xff01, 0xc9
	binding 0xc901, 0xff
	binding 0x8601, 0xff
	bclr #0, @sim_fram+1:24
	bset #5, @sm_ram_shift:24     ; invalid live binding
	binding 0xff01, 0xff
	binding 0x8601, 0xff
	bclr #5, @sm_ram_shift:24
	fault 7, 0x8601, 0xff         ; reserved byte changed during the preflight read
	bclr #0, @sm_ram_buf+1:24
	fault 0, 0x8601, 0xfe
	fault 1, 0x8601, 0xff
	writes 2
	fault 2, 0x8601, 0xff         ; dropped write, no phantom binding
	binding 0xff01, 0xc9
	fault 3, 0x8601, 0xff         ; short write drops target
	binding 0xff01, 0xc9
	fault 4, 0x8601, 0xff         ; short verification drops binding
	bclr #1, @multi_fault:24
	binding 0xff01, 0x86
	fault 5, 0xc901, 0xff         ; corrupt saved binding
	binding 0xff01, 0xc8
	fault 6, 0x8401, 0xff         ; corrupt live reserved byte, persisted result correct
	binding 0xff01, 0x84
	writes 7
	mov.l @sim_fram:24, er0
	cmp.l #0x53ca84aa, er0
	bne .Lfail_fk:16
	mov.l @stage_guard:24, er0
	cmp.l #0x11223344, er0
	bne .Lfail_fk:16
	mov.b @sm_ram_toast_entry:24, r0l
	cmp.b #0x44, r0l
	bne .Lfail_fk:16
	mov.b @stock_adjust_calls:24, r0l
	bne .Lfail_fk
	mov.b @menu_edit_calls:24, r0l
	bne .Lfail_fk
	mov.b @menu_save_calls:24, r0l
	bne .Lfail_fk

	; === Menu Bus (19-xx, MBH1) panel + FKM2 coverage ===
	mov.b #0x10, r0l
	mov.b r0l, @sim_mb_desc_ro+1:24     ; MB_FLAG_READ_ONLY
	sub.b r0l, r0l
	mov.b r0l, @sim_mb_desc_edit+1:24
	; Copy title "SWR HOLD   " into sim_mb_desc_edit+16..26
	mov.l #0x53575220, er0              ; "SWR "
	mov.l er0, @sim_mb_desc_edit+16:24
	mov.l #0x484f4c44, er0              ; "HOLD"
	mov.l er0, @sim_mb_desc_edit+20:24
	mov.w #0x2020, r0
	mov.w r0, @sim_mb_desc_edit+24:24
	mov.b #' ', r0l
	mov.b r0l, @sim_mb_desc_edit+26:24
	mov.l #0x4d424231, er0              ; "MBB1"
	mov.l er0, @menu_bus_abi:24
	mov.l #0x4d424831, er0              ; "MBH1"
	mov.l er0, @menu_bus_helper_abi:24
	mov.b #1, r0l
	mov.b r0l, @sim_mb_slot7_installed:24

	; 1. READ_ONLY 19-96 (live 161, slot 95): defers, binds ['B', 0xca, 95], turn no-ops, F+push opens browse.
	jsr @reset_io
	mov.b #0x08, r0l
	mov.b r0l, @radio_mode_flags:24
	mov.b #161, r0l
	mov.b r0l, @menu_selected_index:24
	jsr @_sm_f_press
	cmp.b #2, r0l
	bne .Lfail_fk:16
	sub.b r0l, r0l
	jsr @_sm_f_chord
	cmp.b #1, r0l
	bne .Lfail_fk:16
	mov.l @sim_fram:24, er0
	cmp.l #0x42ca5faa, er0              ; 'B', preserved 0xca, slot_k=95
	bne .Lfail_fk:16
	jsr @reset_io
	mov.b #1, r0l
	mov.b r0l, @active_key_code:24
	mov.l #0x02000000, er0
	mov.l er0, @debounced_key_matrix:24
	jsr @_sm_multi_knob                 ; RO 19-96 turn -> safe no-op
	mov.b @sim_mb_step_calls:24, r0l
	bne .Lfail_fk:16
	sub.b r0l, r0l
	jsr @_sm_f_chord                    ; RO 19-96 F+push RX -> opens Menu browse at 161
	cmp.b #1, r0l
	bne .Lfail_fk:16
	mov.b @radio_mode_flags:24, r0l
	cmp.b #0x08, r0l
	bne .Lfail_fk:16
	mov.b @menu_selected_index:24, r0l
	cmp.b #161, r0l
	bne .Lfail_fk:16
	mov.b #0x08, r0l
	mov.b r0l, @radio_mode_flags:24

	; 2. Editable 19-08 (live 160, slot 7): _sm_f_press defers, _sm_f_chord writes ['B', 0xca, 7].
	mov.b #160, r0l
	mov.b r0l, @menu_selected_index:24
	jsr @_sm_f_press
	cmp.b #2, r0l
	bne .Lfail_fk:16
	sub.b r0l, r0l
	jsr @_sm_f_chord
	cmp.b #1, r0l
	bne .Lfail_fk:16
	mov.l @sim_fram:24, er0
	cmp.l #0x42ca07aa, er0              ; 'B', preserved 0xca, slot_k=7
	bne .Lfail_fk:16

	; 3. Cold reload keeps ['B', 0xca, 7]; preview renders "MLT:SWR HOLD   ".
	cold
	jsr @reset_io
	mov.l #sim_payload, er2
	jsr @_sm_f_preview
	mov.b @sim_payload+45:24, r0l
	cmp.b #'S', r0l
	bne .Lfail_fk:16
	mov.b @sim_payload+49:24, r0l
	cmp.b #'H', r0l
	bne .Lfail_fk:16

	; 4. [F]+turn MULTI steps slot 7, arms tag 0x9f toast, overlay calls mb_api_format_toast.
	mov.b #1, r0l
	mov.b r0l, @active_key_code:24
	mov.l #0x02000000, er0
	mov.l er0, @debounced_key_matrix:24
	jsr @_sm_multi_knob
	mov.b @sim_mb_step_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_fk:16
	mov.b @sim_mb_last_slot:24, r0l
	cmp.b #7, r0l
	bne .Lfail_fk:16
	mov.b @sm_ram_toast_entry:24, r0l
	cmp.b #0x9f, r0l
	bne .Lfail_fk:16
	mov.l #toast_buf, er3
	jsr @_sm_toast_overlay
	mov.b @sim_mb_toast_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_fk:16
	mov.l @toast_buf:24, er0
	cmp.l #0x534d4d42, er0              ; "SMMB"
	bne .Lfail_fk:16

	; 5. Uninstall slot 7: preview shows "MLT:19-XX N/A  ", turn is clean no-op (no toast armed).
	sub.b r0l, r0l
	mov.b r0l, @sim_mb_slot7_installed:24
	sub.w r0, r0
	mov.w r0, @softkey_focus_timer:24
	mov.b r0l, @cw_edit_and_list_flags:24
	mov.l #sim_payload, er2
	jsr @_sm_f_preview
	mov.b @sim_payload+45:24, r0l
	cmp.b #'1', r0l
	bne .Lfail_fk:16
	mov.b @sim_payload+51:24, r0l
	cmp.b #'N', r0l
	bne .Lfail_fk:16
	jsr @_sm_multi_knob
	mov.b @sim_mb_step_calls:24, r0l
	cmp.b #1, r0l                       ; unchanged
	bne .Lfail_fk:16
	mov.w @softkey_focus_timer:24, r0
	bne .Lfail_fk:16

	; 6. FKM2 fk_multi_valid & fk_multi_owner Menu 19 coverage + non-aliasing vs stock 0x07.
	mov.w #0x01f0, r0                   ; slot 1 (editable 19-02) -> valid
	jsr @fk_multi_valid
	cmp.b #1, r0l
	bne .Lfail_fk:16
	mov.w #0x5ff0, r0                   ; slot 95 (RO 19-96) -> valid!
	jsr @fk_multi_valid
	cmp.b #1, r0l
	bne .Lfail_fk:16
	mov.w #0x07f0, r0                   ; uninstalled slot 7 -> denied
	jsr @fk_multi_valid
	bne .Lfail_fk:16
	; Read uninstalled ['B', 0xca, 7] -> (r0l=0xf0, r0h=7)
	binding 0xff21, 0xf0
	cmp.b #7, r0h
	bne .Lfail_fk:16
	; Repeat write of same Menu 19 slot 7 -> 0 writes (no-op)
	sub.b r0l, r0l
	mov.b r0l, @fram_write_calls:24
	binding 0xf007, 0xf0
	cmp.b #7, r0h
	bne .Lfail_fk:16
	writes 0
	; Writing stock Menu 0x07 over ['B', 0xca, 7] MUST write ['S', 0xca, 7] (no alias!)
	binding 0x0721, 0x07
	writes 1
	mov.l @sim_fram:24, er0
	cmp.l #0x53ca07aa, er0
	bne .Lfail_fk:16
	; Writing Menu 19 slot 7 back over ['S', 0xca, 7] MUST write ['B', 0xca, 7]
	binding 0xf007, 0xf0
	cmp.b #7, r0h
	bne .Lfail_fk:16
	writes 2
	mov.l @sim_fram:24, er0
	cmp.l #0x42ca07aa, er0
	bne .Lfail_fk:16
	; Cold read of ['B', 0xca, 7] -> (r0l=0xf0, r0h=7)
	cold
	binding 0xff21, 0xf0
	cmp.b #7, r0h
	bne .Lfail_fk:16

	sub.b r0l, r0l
	rts
.Lfail_fk:
	mov.b #11, r0l
	rts
