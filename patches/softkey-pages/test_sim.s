; H8SX CPU simulator test harness for patches/softkey-pages 2.0.0.
;
; Verifies real H8SX assembly execution in h8sx_elf_run:
;   1. Cold first-boot [F]+[CLAR] snapshots SSB P1 & loads P2 defaults (WDH/DNR/MON)
;      and persists the 80-byte hybrid FRAM block (0x5ba0..0x5bef).
;   2. Per-mode Page 1 switching via _skp_mode_poll across SSB, CW, DATA, FM,
;      plus Page 2 immunity during mode changes and TX / CW-in-SSB guards.
;   3. Non-destructive first-boot migration from 1.x ('P') and modekeys ('M').
;   4. Menu-browse per-bank prompts ("CW  A?A=OK" / "CW  A DONE") and stock F-LIST sync.
;   5. SKA2 MODS bind returning absolute slot 0..14 and FKH1/FKA1 fault injection.

	.h8300sx

	.section .bss
	.align 4
	.global operating_mode
operating_mode: .space 1
	.global wait_display_flags
wait_display_flags: .space 1
	.global tuner_active_flags
tuner_active_flags: .space 1
	.global panel_special_mode_flags
panel_special_mode_flags: .space 1
	.global radio_mode_flags
radio_mode_flags: .space 1
	.global panel_popup_screen_flags
panel_popup_screen_flags: .space 1
	.global cw_edit_and_list_flags
cw_edit_and_list_flags: .space 1
	.global panel_list_screen_flags
panel_list_screen_flags: .space 1
	.global key_event_flags
key_event_flags: .space 1
	.global soft_key_assignments
soft_key_assignments: .space 3
	.align 2
	.global softkey_focus_timer
softkey_focus_timer: .space 2

	; Contiguous hybrid RAM mirror matching patch.toml (0xff8f94..0xff8fef)
	.align 4
	.global skp_ram_magic, skp_class, skp_migrated, skp_ram_buf, skp_records
	.global skp_prompt, skp_ticks, skp_shown, skp_press, skp_shift, skp_hint
skp_ram_magic: .space 2
skp_class: .space 1
skp_migrated: .space 1
skp_ram_buf: .space 20
skp_records: .space 60
skp_prompt: .space 2
skp_ticks: .space 1
skp_shown: .space 1
skp_press: .space 1
skp_shift: .space 1
skp_hint: .space 1
	.space 1

	.align 4
sim_fram: .space 80          ; 0x5ba0..0x5bef
sim_v1_bank: .space 8        ; 0x5807..0x580e
sim_v1_recs: .space 24       ; 0x5b80..0x5b97
sim_mk_bank: .space 14       ; 0x5600..0x560d
sim_stock_keys: .space 4     ; 0x016e..0x0170 (+1 pad)
fram_read_calls: .space 1
fram_write_calls: .space 1
save_16e_calls: .space 1
save_170_calls: .space 1
beep_confirm_calls: .space 1
mode_task_calls: .space 1
	.align 4
	.space 3
sim_opcode: .space 1
sim_payload: .space 132

	.align 4
	.global cat_cmd_buffer, fk_idle, fk_stock_binding
cat_cmd_buffer: .space 60
faults: .space 1
fk_case: .space 1
	.global fp_marker, fp_action, held_keys, panel_link, scan_flags, quick_flags
	.global fp_tools, fp_tools_ext, fp_descriptors, fp_descriptors_ext, fp_count
fp_tools: .space 24
fp_tools_ext: .space 24
fp_descriptors: .space 56
fp_descriptors_ext: .space 48
fp_count: .space 1
	.align 4
fp_marker: .space 4
held_keys: .space 4
panel_link: .space 1
scan_flags: .space 1
quick_flags: .space 1
invocations: .space 1
record_writes: .space 1
	.align 4
	.global fav_mb_marker, fav_api_marker, fav_preview_ptr, key_hold_a_ptr
	.global menu_bus_abi, menu_bus_helper_abi
fav_mb_marker: .space 4
fav_api_marker: .space 4
fav_preview_ptr: .space 4
key_hold_a_ptr: .space 4
menu_bus_abi: .space 4
menu_bus_helper_abi: .space 4
sim_mb_slot7_installed: .space 1
sim_fmb_calls: .space 1
sim_fmb_last_slot: .space 1
sim_fmb_return: .space 1
	.align 2
sim_mb_desc_stub: .space 32
	.align 4
	.global menu_list_group, menu_selected_index, menu_cursor_row
menu_list_group: .space 200
menu_selected_index: .space 1
menu_cursor_row: .space 1
	.global tx_rx_seq_state, mox_flags, cw_spot_flags, cat_control_flags
	.global io_phdr, vfo_temp_and_tx_flags, panel_test_mode_flags, panel_tx_trigger_flags
tx_rx_seq_state: .space 1
mox_flags: .space 1
cw_spot_flags: .space 1
cat_control_flags: .space 1
io_phdr: .space 1
vfo_temp_and_tx_flags: .space 1
panel_test_mode_flags: .space 1
panel_tx_trigger_flags: .space 1
	.align 4
	.space 3
	.global panel_operating_frame
panel_operating_frame: .space 183

	.section .text
	.align 2
	.global task_mode_change, panel_operating_continue, panel_build_menu_screen
	.global panel_popup_aux_timer_noop, fav_api_recall, fav_mb_recall, panel_format_function_label
	.global mb_api_live_to_slot, mb_api_slot_to_live, mb_api_get_desc
task_mode_change:
	mov.b @mode_task_calls:24, r0l
	inc.b r0l
	mov.b r0l, @mode_task_calls:24
	rts

fp_action:
	sub.l er1, er1
	cmp.b #0xa0, r0l
	beq .Lmods_page
	cmp.b #0xa1, r0l
	bne .Lunknown
	mov.l #test_label, er1
	cmp.b #1, r0h
	bne .Lunknown
	mov.b @invocations:24, r0l
	inc.b r0l
	mov.b r0l, @invocations:24
	rts
.Lmods_page:
	mov.l #mods_page_label, er1
.Lunknown:
	rts
test_label:
	.byte 5
	.ascii "QTUNE"
mods_page_label:
	.byte 4
	.ascii "MODS "

panel_operating_continue:
panel_build_menu_screen:
panel_popup_aux_timer_noop:
	rts
fav_api_recall:
	bra .Lbad_fram:16
fav_mb_recall:
	mov.b r0l, @sim_fmb_last_slot:24
	mov.b @sim_fmb_calls:24, r0l
	inc.b r0l
	mov.b r0l, @sim_fmb_calls:24
	mov.b @sim_fmb_return:24, r0l
	rts

; Mock MBH1 helpers: slot 1 (19-02) at live=159, slot 7 (19-08) at live=160 when installed.
mb_api_live_to_slot:
	cmp.b #159, r0l
	beq .Lmb_l2s_1:8
	cmp.b #160, r0l
	bne .Lmb_none:8
	mov.b @sim_mb_slot7_installed:24, r0l
	beq .Lmb_none:8
	mov.l #sim_mb_desc_stub, er0
	mov.b #7, r1l
	rts
.Lmb_l2s_1:
	mov.l #sim_mb_desc_stub, er0
	mov.b #1, r1l
	rts
mb_api_slot_to_live:
	cmp.b #1, r0l
	beq .Lmb_s2l_1:8
	cmp.b #7, r0l
	bne .Lmb_none:8
	mov.b @sim_mb_slot7_installed:24, r0l
	beq .Lmb_none:8
	mov.l #sim_mb_desc_stub, er0
	mov.b #160, r1l
	rts
.Lmb_s2l_1:
	mov.l #sim_mb_desc_stub, er0
	mov.b #159, r1l
	rts
mb_api_get_desc:
	cmp.b #1, r0l
	beq .Lmb_gd_ok:8
	cmp.b #7, r0l
	bne .Lmb_none:8
	mov.b @sim_mb_slot7_installed:24, r0l
	beq .Lmb_none:8
.Lmb_gd_ok:
	mov.l #sim_mb_desc_stub, er0
	rts
.Lmb_none:
	sub.l er0, er0
	sub.b r1l, r1l
	rts

panel_format_function_label:
	add.l #6, er2
	rts

; Map simulated FRAM ranges:
;   0x5ba0..0x5bef -> sim_fram (80 B)
;   0x5807..0x580e -> sim_v1_bank (8 B)
;   0x5b80..0x5b97 -> sim_v1_recs (24 B)
;   0x5600..0x560d -> sim_mk_bank (14 B)
	.global fram_read_block
fram_read_block:
	btst #0, @faults:24
	beq .Lfr_nb
	bset #0, @tx_rx_seq_state:24
.Lfr_nb:
	cmp.w #0x5ba0, r1
	blo .Lfr_legacy
	cmp.w #0x5bf0, r1
	bhs .Lbad_fram:16
	sub.w #0x5ba0, r1
	extu.l er1
	add.l #sim_fram, er1
	mov.b @fram_read_calls:24, r0l
	inc.b r0l
	mov.b r0l, @fram_read_calls:24
	bra .Lfr_cp
.Lfr_legacy:
	cmp.w #0x5807, r1
	bne .Lfr_v1r
	mov.l #sim_v1_bank, er1
	bra .Lfr_cp
.Lfr_v1r:
	cmp.w #0x5b80, r1
	bne .Lfr_mk
	mov.l #sim_v1_recs, er1
	bra .Lfr_cp
.Lfr_mk:
	cmp.w #0x5600, r1
	bne .Lbad_fram:16
	mov.l #sim_mk_bank, er1
.Lfr_cp:
	mov.b r2l, r0h
.Lfr_loop:
	mov.b @er1+, r0l
	mov.b r0l, @er3+
	dec.b r0h
	bne .Lfr_loop
	rts

	.global fram_write_block
fram_write_block:
	btst #1, @faults:24
	bne .Lfw_drop:16
	cmp.w #0x016e, r1
	bne .Lfw_hybrid
	mov.l #sim_stock_keys, er1
	mov.b r2l, r0h
.Lfw_stk_loop:
	mov.b @er3+, r0l
	mov.b r0l, @er1+
	dec.b r0h
	bne .Lfw_stk_loop
	rts
.Lfw_hybrid:
	cmp.w #0x5ba0, r1
	blo .Lbad_fram:16
	cmp.w #0x5bf0, r1
	bhs .Lbad_fram:16
	cmp.w #0x5bb4, r1
	blo .Lfw_bank
	mov.b @record_writes:24, r0l
	inc.b r0l
	mov.b r0l, @record_writes:24
	btst #3, @faults:24
	beq .Lfw_bank
	mov.l #0x4d00a05f, er0
	mov.l er0, @er3
.Lfw_bank:
	mov.b @fram_write_calls:24, r0l
	inc.b r0l
	mov.b r0l, @fram_write_calls:24
	sub.w #0x5ba0, r1
	extu.l er1
	add.l #sim_fram, er1
	mov.b r2l, r0h
.Lfw_loop:
	mov.b @er3+, r0l
	mov.b r0l, @er1+
	dec.b r0h
	bne .Lfw_loop
	btst #2, @faults:24
	beq .Lfw_drop
	bset #0, @tx_rx_seq_state:24
.Lfw_drop:
	rts

.Lbad_fram:
	mov.b #99, r0l
	rts

	.global fram_save_setting_16e, fram_save_setting_170
	.global beep_long_hold_confirm, panel_popup_aux_close
fram_save_setting_16e:
	mov.b @save_16e_calls:24, r0l
	inc.b r0l
	mov.b r0l, @save_16e_calls:24
	rts
fram_save_setting_170:
	mov.b @save_170_calls:24, r0l
	inc.b r0l
	mov.b r0l, @save_170_calls:24
	rts
beep_long_hold_confirm:
	mov.b @beep_confirm_calls:24, r0l
	inc.b r0l
	mov.b r0l, @beep_confirm_calls:24
	rts
panel_popup_aux_close:
	sub.b r0l, r0l
	mov.b r0l, @panel_popup_screen_flags:24
	mov.b @faults:24, r0l
	btst #2, r0l
	beq .Laux_done:8
	bset #2, @radio_mode_flags:24	; simulate stale Menu edit bit 2 before fallback
.Laux_done:
	rts

reset_flags:
	sub.b r0l, r0l
	mov.b r0l, @wait_display_flags:24
	mov.b r0l, @tx_rx_seq_state:24
	mov.b r0l, @vfo_temp_and_tx_flags:24
	mov.b r0l, @panel_special_mode_flags:24
	mov.b r0l, @panel_test_mode_flags:24
	mov.b r0l, @radio_mode_flags:24
	mov.b r0l, @panel_popup_screen_flags:24
	mov.b r0l, @cw_edit_and_list_flags:24
	mov.b r0l, @panel_list_screen_flags:24
	mov.b r0l, @key_event_flags:24
	rts

wipe_all_fram:
	mov.l #sim_fram, er1
	mov.b #126, r0h             ; 80 + 8 + 24 + 14
	mov.b #0xff, r0l
.Lw_lp:
	mov.b r0l, @er1+
	dec.b r0h
	bne .Lw_lp
	sub.w r0, r0
	mov.w r0, @skp_ram_magic:24
	rts

	.global _main
_main:
	mov.l er7, er6
	jsr @wipe_all_fram
	jsr @reset_flags
	sub.b r0l, r0l
	mov.b r0l, @operating_mode:24
	mov.b #4, r0l               ; SPL
	mov.b r0l, @soft_key_assignments:24
	mov.b #7, r0l               ; NAR
	mov.b r0l, @soft_key_assignments+1:24
	mov.b #0, r0l               ; TNR
	mov.b r0l, @soft_key_assignments+2:24
	mov.w #150, r0
	mov.w r0, @softkey_focus_timer:24
	mov.b #0x02, r0l
	mov.b r0l, @cw_edit_and_list_flags:24

	; === Test 1: First [F]+[CLAR] seeds curated P1 (SSB WDH/SFT/DNF), persists 'H', switches to P2 (SPL/SCP/NAR) ===
	mov.b #4, r0l
	jsr @_skp_f_chord
	cmp.b #1, r0l
	bne .Lfail_1:16
	mov.b @soft_key_assignments:24, r0l
	cmp.b #4, r0l               ; SPL
	bne .Lfail_1:16
	mov.b @soft_key_assignments+1:24, r0l
	cmp.b #13, r0l              ; SCP
	bne .Lfail_1:16
	mov.b @soft_key_assignments+2:24, r0l
	cmp.b #7, r0l               ; NAR (FPA1 absent)
	bne .Lfail_1:16
	mov.b @sim_fram:24, r0l
	cmp.b #0x48, r0l            ; 'H'
	bne .Lfail_1:16
	mov.b @sim_fram+1:24, r0l
	cmp.b #1, r0l               ; active_page = 1 (P2)
	bne .Lfail_1:16
	mov.b @sim_fram+2:24, r0l
	cmp.b #10, r0l              ; SSB[0] = WDH
	bne .Lfail_1:16
	mov.b @sim_fram+3:24, r0l
	cmp.b #9, r0l               ; SSB[1] = SFT
	bne .Lfail_1:16
	mov.b @sim_fram+4:24, r0l
	cmp.b #16, r0l              ; SSB[2] = DNF
	bne .Lfail_1:16

	; === Test 2: Mode change while on P2 keeps P2 live & updates skp_class ===
	mov.b #2, r0l               ; CW-U -> class 1
	mov.b r0l, @operating_mode:24
	jsr @_skp_mode_poll
	mov.b @skp_class:24, r0l
	cmp.b #1, r0l
	bne .Lfail_2:16
	mov.b @soft_key_assignments:24, r0l
	cmp.b #4, r0l               ; still P2 SPL!
	bne .Lfail_2:16

	; Edit P2 [B] = 30 (SPD), flip back to P1 -> loads curated CW bank (SPD/ZIN/APF = 30,31,32)
	mov.b #30, r0l
	mov.b r0l, @soft_key_assignments+1:24
	mov.b #4, r0l
	jsr @_skp_f_chord
	cmp.b #1, r0l
	bne .Lfail_2:16
	mov.b @sim_fram+15:24, r0l  ; P2[1] saved = 30
	cmp.b #30, r0l
	bne .Lfail_2:16
	mov.b @soft_key_assignments:24, r0l
	cmp.b #30, r0l              ; CW[0] = SPD (30)
	bne .Lfail_2:16
	mov.b @soft_key_assignments+1:24, r0l
	cmp.b #31, r0l              ; CW[1] = ZIN (31)
	bne .Lfail_2:16
	mov.b @soft_key_assignments+2:24, r0l
	cmp.b #32, r0l              ; CW[2] = APF (32)
	bne .Lfail_2:16

	; === Test 3: Per-mode P1 swap (CW edit -> DATA -> back to CW) ===
	mov.b #31, r0l              ; ZIN in CW
	mov.b r0l, @soft_key_assignments:24
	jsr @_skp_save_a            ; immediate bank sync
	mov.b @sim_fram+5:24, r0l   ; CW[0] persisted immediately!
	cmp.b #31, r0l
	bne .Lfail_3:16

	; Guarded CW-in-SSB temp TX blocks swap
	mov.b #9, r0l               ; DATA-U -> class 2
	mov.b r0l, @operating_mode:24
	mov.b #0x20, r0l
	mov.b r0l, @vfo_temp_and_tx_flags:24
	jsr @_skp_mode_poll
	mov.b @skp_class:24, r0l
	cmp.b #1, r0l               ; still CW
	bne .Lfail_3:16
	sub.b r0l, r0l
	mov.b r0l, @vfo_temp_and_tx_flags:24
	jsr @_skp_mode_poll
	mov.b @skp_class:24, r0l
	cmp.b #2, r0l               ; now DATA
	bne .Lfail_3:16
	mov.b @soft_key_assignments:24, r0l
	cmp.b #6, r0l               ; DATA[0] = ATT (6, separate from CW[0]=31!)
	bne .Lfail_3:16
	mov.b @soft_key_assignments+1:24, r0l
	cmp.b #12, r0l              ; DATA[1] = MTR (12)
	bne .Lfail_3:16
	mov.b @soft_key_assignments+2:24, r0l
	cmp.b #9, r0l               ; DATA[2] = SFT (9)
	bne .Lfail_3:16

	; Switch back to CW -> recalls ZIN (31)
	mov.b #3, r0l               ; CW-L -> class 1
	mov.b r0l, @operating_mode:24
	jsr @_skp_mode_poll
	mov.b @soft_key_assignments:24, r0l
	cmp.b #31, r0l
	bne .Lfail_3:16

	; === Test 4: Menu-browse prompt shows CW bank & writes slot 3 ===
	jsr @reset_flags
	mov.b #8, r0l
	mov.b r0l, @radio_mode_flags:24
	mov.b #0x86, r0l            ; 16-03
	mov.b r0l, @menu_selected_index:24
	jsr @tap_a
	jsr @_skp_menu_frame
	mov.l @menu_list_group:24, er0
	cmp.l #0x43572020, er0      ; "CW  "
	bne .Lfail_4:16
	mov.l @menu_list_group+4:24, er0
	cmp.l #0x413f413d, er0      ; "A?A="
	bne .Lfail_4:16
	mov.b #200, r0l
	mov.b r0l, @skp_ticks:24
	jsr @tap_a
	jsr @_skp_menu_frame
	mov.l @menu_list_group+6:24, er0
	cmp.l #0x444f4e45, er0      ; "DONE"
	bne .Lfail_4:16
	mov.l @sim_fram+32:24, er0  ; slot 3 = 20 + 4*3 = 32
	cmp.l #0x4b038679, er0
	bne .Lfail_4:16

	; Regression: FPW1-absent Menu recall clears radio_mode_flags bit 2 and sets bit 3.
	jsr @reset_flags
	mov.l #0xffffffff, er0
	mov.l er0, @fav_api_marker:24
	mov.b #3, r0l
	mov.b r0l, @menu_cursor_row:24
	bset #2, @faults:24
	mov.w #0x0002, r0           ; press A on CW P1 (Menu 0x86 bound)
	jsr @_skp_key
	bclr #2, @faults:24
	cmp.b #1, r0l
	bne .Lfail_4:16
	mov.b @menu_selected_index:24, r0l
	cmp.b #0x86, r0l
	bne .Lfail_4:16
	mov.b @menu_cursor_row:24, r0l
	bne .Lfail_4:16
	mov.b @radio_mode_flags:24, r0l
	cmp.b #0x08, r0l            ; bit 3 set, bit 2 cleared!
	bne .Lfail_4:16

	; Regression: stale Menu edit bit 2 (0x04/0x06) already present on RX still recalls
	; plain Menu pins, whereas active Menu edit (0x0c) passes through untouched.
	.irp stale,0x04,0x06
	jsr @reset_flags
	mov.b #\stale, r0l
	mov.b r0l, @radio_mode_flags:24
	mov.w #0x0002, r0           ; press A on CW P1 (Menu 0x86 bound)
	jsr @_skp_key
	cmp.b #1, r0l
	bne .Lfail_4:16
	mov.b @menu_selected_index:24, r0l
	cmp.b #0x86, r0l
	bne .Lfail_4:16
	mov.b @radio_mode_flags:24, r0l
	and.b #0x8d, r0l
	cmp.b #0x08, r0l            ; bit 3 set, bit 2 cleared!
	bne .Lfail_4:16
	.endr
	jsr @reset_flags
	mov.b #0x0c, r0l            ; active Menu edit must pass through
	mov.b r0l, @radio_mode_flags:24
	mov.w #0x0002, r0
	jsr @_skp_key
	cmp.b #0, r0l
	bne .Lfail_4:16

	; Regression: Version Info (panel_special_mode_flags bit 1 = 0x02) blocks _skp_f_chord.
	jsr @reset_flags
	mov.b #0x02, r0l
	mov.b r0l, @panel_special_mode_flags:24
	mov.b #4, r0l
	jsr @_skp_f_chord
	cmp.b #0, r0l
	bne .Lfail_4:16
	sub.b r0l, r0l
	mov.b r0l, @panel_special_mode_flags:24

	; === Test 5: SKA2 bind in CW returns slot 3 (CW A) ===
	jsr @reset_flags
	mov.l #0x46504131, er0
	mov.l er0, @fp_marker:24
	mov.l #0x04000000, er0
	mov.l er0, @held_keys:24
	mov.b #0x80, r0l
	mov.b r0l, @panel_link:24
	mov.b r0l, @panel_popup_screen_flags:24
	mov.w #0x02a1, r0
	jsr @_skp_bind
	cmp.w #0x0103, r0           ; success=1, abs_slot=3 (CW A)
	bne .Lfail_5:16
	mov.l @sim_fram+32:24, er0
	cmp.l #0x4d03a15e, er0
	bne .Lfail_5:16

	; === Test 6: Non-destructive migration from modekeys 1.0 ===
	jsr @wipe_all_fram
	mov.b #0x4d, r0l            ; 'M'
	mov.b r0l, @sim_mk_bank:24
	mov.b #21, r0l
	mov.b r0l, @sim_mk_bank+5:24 ; CW[0] = 21
	mov.b #22, r0l
	mov.b r0l, @sim_mk_bank+6:24 ; CW[1] = 22
	mov.b #23, r0l
	mov.b r0l, @sim_mk_bank+7:24 ; CW[2] = 23
	mov.b #1, r0l
	mov.b r0l, @sim_mk_bank+2:24 ; SSB[0] = 1
	mov.b #2, r0l
	mov.b r0l, @sim_mk_bank+3:24
	mov.b #3, r0l
	mov.b r0l, @sim_mk_bank+4:24
	mov.b #4, r0l
	mov.b r0l, @sim_mk_bank+8:24
	mov.b #5, r0l
	mov.b r0l, @sim_mk_bank+9:24
	mov.b #6, r0l
	mov.b r0l, @sim_mk_bank+10:24
	mov.b #7, r0l
	mov.b r0l, @sim_mk_bank+11:24
	mov.b #8, r0l
	mov.b r0l, @sim_mk_bank+12:24
	mov.b #9, r0l
	mov.b r0l, @sim_mk_bank+13:24
	mov.b #2, r0l               ; CW
	mov.b r0l, @operating_mode:24
	jsr @skp_ensure_loaded
	mov.b @skp_migrated:24, r0l
	cmp.b #1, r0l
	bne .Lfail_6:16
	mov.b @soft_key_assignments:24, r0l
	cmp.b #21, r0l              ; migrated CW[0]!
	bne .Lfail_6:16

	; === Test 7: FKH1 stability & binding checks across slots 0..14 ===
	; (fk.s saves er4..er6 before calling fk_pages_binding; preserve er6 here.)
	mov.l er6, @-er7
	jsr @fk_hybrid_stable:24
	beq .Lfail_7:16
	mov.b #9, r0l               ; pending mode change -> unstable (BUSY)
	mov.b r0l, @operating_mode:24
	jsr @fk_hybrid_stable:24
	bne .Lfail_7:16
	mov.b #2, r0l
	mov.b r0l, @operating_mode:24
	; Read CW[0] (slot 3 -> 0xc0 + 21 = 0xd5), P2[0] (slot 12 -> 0xc0 + 4 = 0xc4),
	; and P2[2] (slot 14 -> PAGE:MODS since FPA1 was enabled in Test 5!)
	mov.w #0xff03, r1
	jsr @fk_pages_binding:24
	cmp.b #0xd5, r0l
	bne .Lfail_7:16
	mov.w #0xff0c, r1
	jsr @fk_pages_binding:24
	cmp.b #0xc4, r0l
	bne .Lfail_7:16
	mov.w #0xff0e, r1
	jsr @fk_pages_binding:24
	cmp.b #0xa0, r0l
	bne .Lfail_7:16
	mov.l @er2, er0
	cmp.l #0x2c504147, er0      ; ",PAG"
	bne .Lfail_7:16
	; Write Menu 16-03 (0x86) to P2[0] (slot 12) -> flushes migrated block & verifies
	mov.w #0x860c, r1
	jsr @fk_pages_binding:24
	cmp.b #0x86, r0l
	bne .Lfail_7:16
	mov.b @skp_migrated:24, r0l
	bne .Lfail_7:16
	mov.l @sim_fram+68:24, er0  ; slot 12 = 20 + 48 = 68
	cmp.l #0x4b0c8679, er0
	bne .Lfail_7:16
	; Write inactive DATA[0] (slot 6) to FUNC:15 (0xcf) -> verifies single-byte write
	mov.w #0xcf06, r1
	jsr @fk_pages_binding:24
	cmp.b #0xcf, r0l
	bne .Lfail_7:16
	mov.b @sim_fram+8:24, r0l   ; 2 + 6 = 8
	cmp.b #15, r0l
	bne .Lfail_7:16
	; Dropped write fault returns SAVE (0xff)
	bset #1, @faults:24
	mov.w #0x8606, r1
	jsr @fk_pages_binding:24
	cmp.b #0xff, r0l
	bne .Lfail_7:16
	bclr #1, @faults:24
	; Save TOOL:PWR (0xa5) on P2 B (slot 13) via fk_save_action and read back suffix ",TOOL:PWR;"
	mov.w #0xa50d, r1
	jsr @fk_save_action:24
	cmp.b #0xa0, r0l
	bne .Lfail_7:16
	mov.l @er2, er0
	cmp.l #0x2c544f4f, er0      ; ",TOO"
	bne .Lfail_7:16
	mov.l @(4,er2), er0
	cmp.l #0x4c3a5057, er0      ; "L:PW"
	bne .Lfail_7:16
	mov.w #0xff0d, r1
	jsr @fk_pages_binding:24
	cmp.b #0xa0, r0l
	bne .Lfail_7:16
	mov.l @er7+, er6

	; === Test 8: Fresh boot with FPA1 seeds P2C = PAGE:MODS; active no-op does 0 writes; legacy 1.x 'P' keeps P2C ===
	jsr @wipe_all_fram
	mov.b #0, r0l               ; SSB
	mov.b r0l, @operating_mode:24
	jsr @skp_ensure_loaded
	mov.l @skp_records+56:24, er0
	cmp.l #0x4d0ea05f, er0      ; 'M', slot 14, 0xa0, 0x5f
	bne .Lfail_7:16
	; Pure active-slot no-op on fresh boot (SSBA = FUNC:10 = 0xca) succeeds with 0 writes
	mov.l er6, @-er7
	mov.w #0xca00, r1
	jsr @fk_pages_binding:24
	mov.l @er7+, er6
	cmp.b #0xca, r0l
	bne .Lfail_7:16
	mov.b @skp_migrated:24, r0l
	cmp.b #1, r0l
	bne .Lfail_7:16
	mov.b @sim_fram:24, r0l
	cmp.b #0xff, r0l            ; still unpersisted
	bne .Lfail_7:16
	; Flush persists hybrid + syncs stock 0x016e..0x0170 to SSB defaults (10, 9, 16)
	jsr @skp_flush_all
	mov.b @sim_stock_keys:24, r0l
	cmp.b #10, r0l
	bne .Lfail_7:16
	mov.b @sim_stock_keys+1:24, r0l
	cmp.b #9, r0l
	bne .Lfail_7:16
	mov.b @sim_stock_keys+2:24, r0l
	cmp.b #16, r0l
	bne .Lfail_7:16

	jsr @wipe_all_fram
	mov.b #0x50, r0l            ; 'P' (legacy 1.x)
	mov.b r0l, @sim_v1_bank:24
	sub.b r0l, r0l
	mov.b r0l, @sim_v1_bank+1:24
	mov.b #9, r0l
	mov.b r0l, @sim_v1_bank+2:24
	mov.b #13, r0l
	mov.b r0l, @sim_v1_bank+3:24
	mov.b #8, r0l
	mov.b r0l, @sim_v1_bank+4:24
	mov.b #10, r0l
	mov.b r0l, @sim_v1_bank+5:24
	mov.b #15, r0l
	mov.b r0l, @sim_v1_bank+6:24
	mov.b #3, r0l               ; legacy P2C = MON (3)
	mov.b r0l, @sim_v1_bank+7:24
	jsr @skp_ensure_loaded
	mov.b @skp_ram_buf+16:24, r0l
	cmp.b #3, r0l               ; preserved MON
	bne .Lfail_7:16
	mov.l @skp_records+56:24, er0
	cmp.l #0xffffffff, er0      ; NOT overwritten with PAGE:MODS!
	bne .Lfail_7:16

	; === Test 9: Menu 19-xx (MBH1) double-tap, plain 19-XX / N/A label, FMB1/browse recall, long-hold pass-through, FKB1 ===
	jsr @wipe_all_fram
	jsr @reset_flags
	mov.b #0, r0l               ; SSB
	mov.b r0l, @operating_mode:24
	mov.l #0xffffffff, er0
	mov.l er0, @menu_bus_abi:24
	mov.l er0, @menu_bus_helper_abi:24
	mov.l er0, @fav_mb_marker:24
	mov.l er0, @fav_preview_ptr:24
	mov.l #0x40600, er0         ; simulate menu-favorites long-hold handler installed
	mov.l er0, @key_hold_a_ptr:24
	mov.b #1, r0l
	mov.b r0l, @sim_mb_slot7_installed:24

	; 9a. Without MBH1: tapping A on Menu 159 cancels (does not open prompt).
	mov.b #8, r0l
	mov.b r0l, @radio_mode_flags:24
	mov.b #159, r0l
	mov.b r0l, @menu_selected_index:24
	jsr @tap_a
	mov.b @skp_ticks:24, r0l
	bne .Lfail_7:16

	; 9b. Enable MBH1: double-tap A on Menu 160 (slot 7 -> 19-08) writes ['B', 0, 7, ~7].
	mov.l #0x4d424231, er0      ; "MBB1"
	mov.l er0, @menu_bus_abi:24
	mov.l #0x4d424831, er0      ; "MBH1"
	mov.l er0, @menu_bus_helper_abi:24
	mov.b #160, r0l
	mov.b r0l, @menu_selected_index:24
	jsr @tap_a
	jsr @_skp_menu_frame
	mov.l @menu_list_group:24, er0
	cmp.l #0x53534220, er0      ; "SSB "
	bne .Lfail_7:16
	mov.b #200, r0l
	mov.b r0l, @skp_ticks:24
	jsr @tap_a
	mov.l @sim_fram+20:24, er0  ; slot 0 = 20 + 0
	cmp.l #0x420007f8, er0      ; 'B', 0, 7, ~7
	bne .Lfail_7:16

	; 9c. Long-hold A on Menu 160 passes through (returns r0l=0) to menu-favorites!
	mov.w #0x0002, r0           ; press A
	jsr @_skp_key
	cmp.b #1, r0l
	bne .Lfail_7:16
	mov.w #0x0202, r0           ; long-hold A
	jsr @_skp_key
	cmp.b #0, r0l
	bne .Lfail_7:16

	; 9d. Plain label renders [0x05, '1','9','-','0','8'] when installed.
	jsr @reset_flags
	jsr @_skp_labels
	mov.b @panel_operating_frame+101:24, r0l
	cmp.b #0x05, r0l
	bne .Lfail_7:16
	mov.b @panel_operating_frame+102:24, r0l
	cmp.b #'1', r0l
	bne .Lfail_7:16
	mov.b @panel_operating_frame+105:24, r0l
	cmp.b #'0', r0l
	bne .Lfail_7:16
	mov.b @panel_operating_frame+106:24, r0l
	cmp.b #'8', r0l
	bne .Lfail_7:16

	; 9e. RX press without FMB1 opens Menu browse directly at live index 160 + confirm beep.
	sub.b r0l, r0l
	mov.b r0l, @beep_confirm_calls:24
	mov.w #0x0002, r0
	jsr @_skp_key
	cmp.b #1, r0l
	bne .Lfail_7:16
	mov.b @radio_mode_flags:24, r0l
	cmp.b #0x08, r0l
	bne .Lfail_7:16
	mov.b @menu_selected_index:24, r0l
	cmp.b #160, r0l
	bne .Lfail_7:16
	mov.b @beep_confirm_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_7:16

	; 9f. RX press WITH FMB1 calls fav_mb_recall(7) and plays confirm beep when it returns 1.
	jsr @reset_flags
	mov.l #0x464d4231, er0      ; "FMB1"
	mov.l er0, @fav_mb_marker:24
	mov.b #1, r0l
	mov.b r0l, @sim_fmb_return:24
	sub.b r0l, r0l
	mov.b r0l, @sim_fmb_calls:24
	mov.b r0l, @beep_confirm_calls:24
	mov.w #0x0002, r0
	jsr @_skp_key
	cmp.b #1, r0l
	bne .Lfail_7:16
	mov.b @sim_fmb_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_7:16
	mov.b @sim_fmb_last_slot:24, r0l
	cmp.b #7, r0l
	bne .Lfail_7:16
	mov.b @beep_confirm_calls:24, r0l
	cmp.b #1, r0l
	bne .Lfail_7:16

	; 9g. Uninstall slot 7: plain label renders "N/A", RX press consumes silently without beep.
	sub.b r0l, r0l
	mov.b r0l, @sim_mb_slot7_installed:24
	mov.b r0l, @sim_fmb_return:24
	mov.b r0l, @beep_confirm_calls:24
	jsr @_skp_labels
	mov.b @panel_operating_frame+101:24, r0l
	cmp.b #0x03, r0l
	bne .Lfail_7:16
	mov.b @panel_operating_frame+102:24, r0l
	cmp.b #'N', r0l
	bne .Lfail_7:16
	mov.w #0x0002, r0
	jsr @_skp_key
	cmp.b #1, r0l
	bne .Lfail_7:16
	mov.b @beep_confirm_calls:24, r0l
	bne .Lfail_7:16

	; 9h. FKB1 read (even uninstalled -> 0xf0, r0h=7), FKB1 write + no-op, and non-aliasing vs 'K' 7!
	mov.l er6, @-er7
	mov.w #0xff00, r1           ; read slot 0 -> (r0l=0xf0, r0h=7)
	jsr @fk_pages_binding:24
	cmp.b #0xf0, r0l
	bne .Lfail_7:16
	cmp.b #7, r0h
	bne .Lfail_7:16
	; Repeat FKB1 write (slot 0, slot_k=7) -> zero FRAM writes (no-op)
	sub.b r0l, r0l
	mov.b r0l, @record_writes:24
	mov.w #0x0700, r1
	jsr @fk_pages_menubus_binding:24
	cmp.b #0xf0, r0l
	bne .Lfail_7:16
	cmp.b #7, r0h
	bne .Lfail_7:16
	mov.b @record_writes:24, r0l
	bne .Lfail_7:16
	; Writing stock Menu 0x07 ('K', 0, 7, ~7) over Menu 19 slot 7 ('B', 0, 7, ~7) MUST write!
	mov.w #0x0700, r1
	jsr @fk_pages_binding:24
	cmp.b #0x07, r0l
	bne .Lfail_7:16
	mov.b @record_writes:24, r0l
	cmp.b #1, r0l
	bne .Lfail_7:16
	mov.l @sim_fram+20:24, er0
	cmp.l #0x4b0007f8, er0      ; 'K', 0, 7, ~7
	bne .Lfail_7:16
	; Writing Menu 19 slot 7 ('B', 0, 7, ~7) back over stock Menu 0x07 MUST write!
	mov.w #0x0700, r1
	jsr @fk_pages_menubus_binding:24
	cmp.b #0xf0, r0l
	bne .Lfail_7:16
	cmp.b #7, r0h
	bne .Lfail_7:16
	mov.b @record_writes:24, r0l
	cmp.b #2, r0l
	bne .Lfail_7:16
	mov.l @sim_fram+20:24, er0
	cmp.l #0x420007f8, er0      ; 'B', 0, 7, ~7
	bne .Lfail_7:16
	mov.l @er7+, er6

	cmp.l er6, er7
	bne .Lfail_7:16
	sub.b r0l, r0l
	rts

tap_a:
	mov.w #2, r0
	jsr @_skp_key
	mov.w #0x102, r0
	jmp @_skp_key

fk_stock_binding:
	mov.b #0xff, r0l
	rts
fk_idle:
	mov.b @tx_rx_seq_state:24, r0l
	xor.b #1, r0l
	rts

.Lfail_1: mov.b #1, r0l
	rts
.Lfail_2: mov.b #2, r0l
	rts
.Lfail_3: mov.b #3, r0l
	rts
.Lfail_4: mov.b #4, r0l
	rts
.Lfail_5: mov.b #5, r0l
	rts
.Lfail_6: mov.b #6, r0l
	rts
.Lfail_7: mov.b #7, r0l
	rts
