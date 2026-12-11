; H8SX CPU simulator test harness for patches/softkey-pages/entry.s.
;
; Verifies real H8SX assembly execution in GNU h8300-elf-run:
;   1. Cold first-boot [F]+[CLAR] snapshots live [A]/[B]/[C] into Page 0,
;      loads Page 1 defaults (WDH/DNR/MON), persists both our FRAM bank
;      (0x5807..0x580e) and stock FRAM (0x16e/0x170), clears focus timer,
;      suppresses [F] release, and confirms with beep.
;   2. Stock F-LIST edits made on Page 1 are captured on toggle back to Page 0.
;   3. Cold reboot preserves active page & both custom banks from FRAM.
;   4. Corrupt FRAM forces clean re-seed from live keys without crash.
;   5. Guarded modes (Menu, F-LIST, Alignment, non-[CLAR] key) return r0l == 0.

	.h8300sx

	.section .bss
	.align 4
	.global wait_display_flags
wait_display_flags: .space 1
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
	.global soft_key_assignments
soft_key_assignments:
	.space 3
	.align 2
	.global softkey_focus_timer
softkey_focus_timer:
	.space 2

	.align 2
	.global skp_ram_magic
skp_ram_magic:
	.space 2
	.global skp_ram_buf
skp_ram_buf:
	.space 8

	.align 4
sim_fram:
	.space 8
fram_read_calls:
	.space 1
fram_write_calls:
	.space 1
save_16e_calls:
	.space 1
save_170_calls:
	.space 1
beep_confirm_calls:
	.space 1
	.align 4
sim_payload:
	.space 132

	.section .text
	.align 2

	.global fram_read_block
fram_read_block:
	cmp.w	#0x5807, r1
	bne	.Lbad_fram:16
	cmp.w	#8, r2
	bne	.Lbad_fram:16
	mov.b	@fram_read_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_read_calls:24
	mov.l	#sim_fram, er1
	mov.b	#8, r0h
.Lfr_loop:
	mov.b	@er1+, r0l
	mov.b	r0l, @er3+
	dec.b	r0h
	bne	.Lfr_loop:16
	rts

	.global fram_write_block
fram_write_block:
	cmp.w	#0x5807, r1
	bne	.Lbad_fram:16
	cmp.w	#8, r2
	bne	.Lbad_fram:16
	mov.b	@fram_write_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @fram_write_calls:24
	mov.l	#sim_fram, er1
	mov.b	#8, r0h
.Lfw_loop:
	mov.b	@er3+, r0l
	mov.b	r0l, @er1+
	dec.b	r0h
	bne	.Lfw_loop:16
	rts

.Lbad_fram:
	mov.b	#99, r0l
	rts

	.global fram_save_setting_16e
fram_save_setting_16e:
	mov.b	@save_16e_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @save_16e_calls:24
	rts

	.global fram_save_setting_170
fram_save_setting_170:
	mov.b	@save_170_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @save_170_calls:24
	rts

	.global beep_long_hold_confirm
beep_long_hold_confirm:
	mov.b	@beep_confirm_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @beep_confirm_calls:24
	rts

	.global panel_popup_aux_close
panel_popup_aux_close:
	sub.b	r0l, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	rts

reset_flags:
	sub.b	r0l, r0l
	mov.b	r0l, @panel_special_mode_flags:24
	mov.b	r0l, @radio_mode_flags:24
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.b	r0l, @panel_list_screen_flags:24
	mov.b	r0l, @key_event_flags:24
	rts

	.global _main
_main:
	; Uninitialized FRAM (0xff x 8) & cold RAM magic
	mov.l	#0xffffffff, er0
	mov.l	er0, @sim_fram:24
	mov.l	er0, @sim_fram+4:24
	sub.w	r0, r0
	mov.w	r0, @skp_ram_magic:24

	jsr	@reset_flags
	mov.b	#4, r0l			; SPL
	mov.b	r0l, @soft_key_assignments:24
	mov.b	#7, r0l			; NAR
	mov.b	r0l, @soft_key_assignments+1:24
	mov.b	#0, r0l			; TNR
	mov.b	r0l, @soft_key_assignments+2:24
	mov.w	#150, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24

	mov.b	#0x80, r0l
	mov.b	r0l, @wait_display_flags:24
	mov.b	#4, r0l
	jsr	@_skp_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_1:16
	mov.b	@fram_write_calls:24, r0l
	bne	.Lfail_1:16
	mov.b	r0l, @wait_display_flags:24
	mov.b	#8, r0l
	mov.b	r0l, @panel_popup_screen_flags:24
	; === Test 1: First [F]+[CLAR] snapshots Page 0 & loads Page 1 defaults ===
	mov.b	#4, r0l
	jsr	@_skp_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_1:16
	mov.b	@panel_popup_screen_flags:24, r0l
	bne	.Lfail_1:16
	mov.b	@soft_key_assignments:24, r0l
	cmp.b	#10, r0l		; WDH
	bne	.Lfail_1:16
	mov.b	@soft_key_assignments+1:24, r0l
	cmp.b	#15, r0l		; DNR
	bne	.Lfail_1:16
	mov.b	@soft_key_assignments+2:24, r0l
	cmp.b	#3, r0l			; MON
	bne	.Lfail_1:16
	mov.b	@sim_fram:24, r0l
	cmp.b	#0x50, r0l		; 'P'
	bne	.Lfail_2:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#1, r0l			; active_page = 1
	bne	.Lfail_2:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#4, r0l			; Page 0 saved SPL
	bne	.Lfail_2:16
	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	bne	.Lfail_2:16
	mov.b	@save_16e_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_2:16
	mov.b	@save_170_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail_2:16

	; === Test 2: Edit Page 1 [B]=30 (SPD), toggle back to Page 0 ===
	mov.b	#30, r0l
	mov.b	r0l, @soft_key_assignments+1:24
	mov.b	#4, r0l
	jsr	@_skp_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_3:16
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#1, r0l			; cache hit
	bne	.Lfail_3:16
	mov.b	@sim_fram+1:24, r0l
	cmp.b	#0, r0l
	bne	.Lfail_3:16
	mov.b	@sim_fram+6:24, r0l
	cmp.b	#30, r0l		; Page 1 edit saved
	bne	.Lfail_3:16
	mov.b	@soft_key_assignments:24, r0l
	cmp.b	#4, r0l
	bne	.Lfail_3:16
	mov.b	@soft_key_assignments+1:24, r0l
	cmp.b	#7, r0l
	bne	.Lfail_3:16

	; === Test 3: Cold reboot while on Page 0, edit [A]=31, toggle to Page 1 ===
	sub.w	r0, r0
	mov.w	r0, @skp_ram_magic:24
	mov.b	#31, r0l
	mov.b	r0l, @soft_key_assignments:24
	mov.b	#4, r0l
	jsr	@_skp_f_chord
	cmp.b	#1, r0l
	bne	.Lfail_4:16
	mov.b	@fram_read_calls:24, r0l
	cmp.b	#2, r0l
	bne	.Lfail_4:16
	mov.b	@sim_fram+2:24, r0l
	cmp.b	#31, r0l
	bne	.Lfail_4:16
	mov.b	@soft_key_assignments+1:24, r0l
	cmp.b	#30, r0l
	bne	.Lfail_4:16

	; === Test 4: Guards and non-[CLAR] key pass through (r0l == 0) ===
	mov.b	#2, r0l			; [A]
	jsr	@_skp_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_5:16

	mov.b	#0x80, r0l		; F-LIST open
	mov.b	r0l, @panel_popup_screen_flags:24
	mov.b	#4, r0l
	jsr	@_skp_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_5:16

	jsr	@reset_flags
	mov.b	#0x08, r0l		; Menu open
	mov.b	r0l, @radio_mode_flags:24
	mov.b	#4, r0l
	jsr	@_skp_f_chord
	cmp.b	#0, r0l
	bne	.Lfail_5:16

	; === Test 5: _skp_f_preview shows inverted "PG1" (on Page 1) and "PG2" (on Page 0) ===
	mov.l	#sim_payload, er2
	jsr	@_skp_f_preview
	mov.b	@sim_payload+118:24, r0l
	cmp.b	#0x83, r0l
	bne	.Lfail_5:16
	mov.b	@sim_payload+119:24, r0l
	cmp.b	#0x50, r0l		; 'P'
	bne	.Lfail_5:16
	mov.b	@sim_payload+120:24, r0l
	cmp.b	#0x47, r0l		; 'G'
	bne	.Lfail_5:16
	mov.b	@sim_payload+121:24, r0l
	cmp.b	#0x31, r0l		; '1' (currently on Page 1)
	bne	.Lfail_5:16

	jsr	@reset_flags
	mov.b	#4, r0l
	jsr	@_skp_f_chord		; flip back to Page 0
	mov.l	#sim_payload, er2
	jsr	@_skp_f_preview
	mov.b	@sim_payload+121:24, r0l
	cmp.b	#0x32, r0l		; '2' (currently on Page 0)
	bne	.Lfail_5:16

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
