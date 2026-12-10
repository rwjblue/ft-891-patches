; FT-891 MAIN 01-10: Customizable 3-slot Universal Favorites ([F]+[A]/[B]/[C]).
;
; Each slot stores either a numbered menu item (0x00..0x9e = 01-01..18-03) or
; an F-LIST front-panel function (0xc0..0xea = 0xc0 + func_id 0..42), persisted
; in SPI FRAM 0x5800..0x5803 and cached in MAIN RAM 0xFF9000..0xFF9005.
; Leaves [CLAR] and [F]+[CLAR] untouched for RIT/XIT and soft-key paging (#1).
;
; Recall from normal operating screen:
;   Hold [F] and tap [A], [B], or [C].
;   - Menu slot: jumps directly to that numbered menu on row 0 (browse mode).
;   - F-LIST slot: invokes that function directly (with temporary toast/MULTI
;     focus when applicable) without disturbing [A]/[B]/[C] soft-key bindings.
;
; Rebind on-radio:
;   - Numbered Menu item: browse to any item in Menu mode, hold [A]/[B]/[C]
;     for ~1 s until confirmation beep.
;   - F-LIST function: open F-LIST, highlight any function, press [F]+[A]/[B]/[C]
;     until confirmation beep (stock long-hold [A]/[B]/[C] still binds soft keys).
;
; Default first-boot bindings (seeded if FRAM 0x5800 is uninitialized/corrupt):
;   Slot 0 ([F]+[A]): 0x0c = 04-01 KEYER TYPE
;   Slot 1 ([F]+[B]): 0x84 = 16-01 HF SSB PWR
;   Slot 2 ([F]+[C]): 0x62 = 11-07 SSB BFO

	.h8300sx
	.section .text
	.align 2

	.global _fav_key_press
	.global _fav_short_release
	.global _fav_long_hold
	.global _fav_multi_press

; ---------------------------------------------------------------------------
; Internal helper: entry_is_valid
;   Input:  r0l = slot byte
;   Output: r0l = 1 if valid (0x00..0x9e or 0xc0..0xea), else 0.
; ---------------------------------------------------------------------------
entry_is_valid:
	cmp.b	#0x9e, r0l
	bls	.Leiv_ok:16
	cmp.b	#0xc0, r0l
	blo	.Leiv_bad:16
	cmp.b	#0xea, r0l
	bls	.Leiv_ok:16
.Leiv_bad:
	sub.b	r0l, r0l
	rts
.Leiv_ok:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: menu_browse_slot
;   Returns slot index 0..2 in r0l if in menu browse mode (not write/test mode,
;   menu bit 3 set, edit bit 2 clear, alignment bit 7 clear, reset bit 0 clear)
;   and active_key_code is A(2), B(3), or C(5). Otherwise returns 0xff.
; ---------------------------------------------------------------------------
menu_browse_slot:
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lmbs_none:16

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x8d, r0l
	cmp.b	#0x08, r0l
	bne	.Lmbs_none:16

	mov.b	@active_key_code:24, r0l
	cmp.b	#2, r0l
	beq	.Lmbs_slot0:16
	cmp.b	#3, r0l
	beq	.Lmbs_slot1:16
	cmp.b	#5, r0l
	beq	.Lmbs_slot2:16

.Lmbs_none:
	mov.b	#0xff, r0l
	rts
.Lmbs_slot0:
	mov.b	#0, r0l
	rts
.Lmbs_slot1:
	mov.b	#1, r0l
	rts
.Lmbs_slot2:
	mov.b	#2, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: ensure_loaded
;   Ensures fav_ram_buf (4 bytes: 'F' + 3 slots) is loaded from FRAM
;   0x5800..0x5803 (or seeded with defaults if uninitialized/corrupt).
;   Preserves er1..er3; clobbers er0.
; ---------------------------------------------------------------------------
ensure_loaded:
	mov.w	@fav_ram_magic:24, r0
	cmp.w	#0xfa55, r0
	beq	.Lel_done:16

	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#fav_ram_buf, er3
	jsr	@fram_read_block:24

	mov.b	@fav_ram_buf:24, r0l
	cmp.b	#0x46, r0l		; 'F'
	bne	.Lel_seed:16

	mov.b	@fav_ram_slots:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:16
	mov.b	@fav_ram_slots+1:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:16
	mov.b	@fav_ram_slots+2:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:16
	bra	.Lel_mark:16

.Lel_seed:
	mov.b	#0x46, r0l
	mov.b	r0l, @fav_ram_buf:24
	mov.b	#0x0c, r0l		; 04-01 KEYER TYPE
	mov.b	r0l, @fav_ram_slots:24
	mov.b	#0x84, r0l		; 16-01 HF SSB PWR
	mov.b	r0l, @fav_ram_slots+1:24
	mov.b	#0x62, r0l		; 11-07 SSB BFO
	mov.b	r0l, @fav_ram_slots+2:24

	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#fav_ram_buf, er3
	jsr	@fram_write_block:24

.Lel_mark:
	mov.w	#0xfa55, r0
	mov.w	r0, @fav_ram_magic:24

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1

.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Internal helper: save_slot
;   Input: r1l = slot index (0..2), r1h = validated encoded entry byte
;   Saves into RAM cache and persists 4 bytes to FRAM 0x5800..0x5803.
;   Clobbers er0..er3 (callers preserve er1..er3).
; ---------------------------------------------------------------------------
save_slot:
	jsr	@ensure_loaded:24

	mov.b	#0x46, r0l
	mov.b	r0l, @fav_ram_buf:24

	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_slots, er0
	mov.b	r1h, @er0

	mov.w	#0x5800, r1
	mov.w	#4, r2
	mov.l	#fav_ram_buf, er3
	jsr	@fram_write_block:24
	rts

; ---------------------------------------------------------------------------
; Hook 1 (0x00cf28, jmp): _fav_key_press
;   In menu browse mode, arm long-hold for [A]/[B]/[C] with a key click and
;   leave key_event_flags bit 0 clear so key_hold_timer counts down.
; ---------------------------------------------------------------------------
_fav_key_press:
	mov.l	er0, @-er7
	jsr	@menu_browse_slot:24
	cmp.b	#0xff, r0l
	beq	.Lkp_pass:16

	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	jsr	@beep_key_click:24
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1

	mov.l	@er7+, er0
	rts

.Lkp_pass:
	mov.l	@er7+, er0
	jmp	@key_press_dispatch:24

; ---------------------------------------------------------------------------
; Hook 2 (0x00cfa2, jsr): _fav_short_release
;   In menu browse mode, releasing [A]/[B]/[C] early suppresses follow-up
;   release events without overwriting any favorite or invoking soft keys.
; ---------------------------------------------------------------------------
_fav_short_release:
	mov.l	er0, @-er7
	jsr	@menu_browse_slot:24
	cmp.b	#0xff, r0l
	beq	.Lsr_pass:16

	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	mov.l	@er7+, er0
	rts

.Lsr_pass:
	mov.l	@er7+, er0
	jmp	@key_short_release_dispatch:24

; ---------------------------------------------------------------------------
; Hook 3 (0x00cf72, jmp): _fav_long_hold
;   In menu browse mode, holding [A]/[B]/[C] for ~1 s saves the current
;   menu_selected_index into that slot in RAM & FRAM and plays a confirm beep.
; ---------------------------------------------------------------------------
_fav_long_hold:
	mov.l	er0, @-er7
	jsr	@menu_browse_slot:24
	cmp.b	#0xff, r0l
	beq	.Llh_pass:16

	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.b	r0l, r1l		; slot 0..2
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x9e, r0l
	bhi	.Llh_finish:16

	mov.b	r0l, r1h
	jsr	@save_slot:24

.Llh_finish:
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	jsr	@beep_long_hold_confirm:24

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

.Llh_pass:
	mov.l	@er7+, er0
	jmp	@key_long_hold_dispatch:24

; ---------------------------------------------------------------------------
; Hook 4 (0x00cf8c, jmp): _fav_multi_press
;   1. In menu browse mode, suppress second-key chords while holding A/B/C.
;   2. In F-LIST (panel_popup_screen_flags & 0xf0 == 0x80), [F]+[A]/[B]/[C]
;      saves the highlighted F-LIST function (0xc0 + func_id) into that slot.
;   3. In normal operating mode, [F]+[A]/[B]/[C] recalls that slot's Menu item
;      or F-LIST function.
; ---------------------------------------------------------------------------
_fav_multi_press:
	mov.l	er0, @-er7

	jsr	@menu_browse_slot:24
	cmp.b	#0xff, r0l
	beq	.Lmp_check_f_chord:16

	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
	mov.l	@er7+, er0
	rts

.Lmp_check_f_chord:
	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l			; [F] pressed first
	bne	.Lmp_pass:16

	mov.l	@debounced_key_matrix:24, er0
	cmp.l	#0x06000000, er0	; [F] + [A]
	beq	.Lmp_slot0:16
	cmp.l	#0x0a000000, er0	; [F] + [B]
	beq	.Lmp_slot1:16
	cmp.l	#0x22000000, er0	; [F] + [C]
	beq	.Lmp_slot2:16
	bra	.Lmp_pass:16

.Lmp_slot0:
	mov.b	#0, r0h
	bra	.Lmp_common_guards:16
.Lmp_slot1:
	mov.b	#1, r0h
	bra	.Lmp_common_guards:16
.Lmp_slot2:
	mov.b	#2, r0h

.Lmp_common_guards:
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lmp_pass:16

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lmp_pass:16

	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lmp_pass:16

	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lmp_pass:16

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	cmp.b	#0x80, r0l		; F-LIST open alone -> bind F-LIST item
	beq	.Lmp_bind_flist:16
	cmp.b	#0x00, r0l		; normal operating screen -> recall slot
	bne	.Lmp_pass:16

	; --- Recall from normal operating screen ---
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.b	r0h, r1l		; slot 0..2
	jsr	@ensure_loaded:24

	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#fav_ram_slots, er0
	mov.b	@er0, r0l

	cmp.b	#0xc0, r0l
	bhs	.Lmp_recall_flist:16

	; Recall numbered menu item (0x00..0x9e)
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

	jsr	@beep_long_hold_confirm:24
	bra	.Lmp_done_regs:16

.Lmp_recall_flist:
	; Recall F-LIST function (func_id = entry - 0xc0, 0..42)
	add.b	#0x40, r0l		; -0xc0 mod 256
	mov.b	r0l, r1l		; save func_id in r1l
	mov.b	r0l, @active_function_id:24

	; Clear any pre-existing temporary focus/toast timer so we only assign
	; softkey_temp_func_id if THIS dispatch arms softkey_focus_timer.
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0xfd, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24

	mov.b	@key_event_flags:24, r0l
	and.b	#0xfe, r0l
	mov.b	r0l, @key_event_flags:24

	; Run function_press_dispatch with F-LIST bit 7 temporarily set so
	; softkey_assign_and_save / softkey_focus_or_clear_toast preserve A/B/C.
	mov.b	@panel_popup_screen_flags:24, r0l
	or.b	#0x80, r0l
	mov.b	r0l, @panel_popup_screen_flags:24

	mov.b	r1l, r0l
	jsr	@function_press_dispatch:24

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x7f, r0l
	mov.b	r0l, @panel_popup_screen_flags:24

	; Complete short-release functions (TNR, SPL, ZIN) unless suppressed.
	mov.b	@key_event_flags:24, r0l
	and.b	#0x01, r0l
	bne	.Lmp_check_toast:16

	mov.b	r1l, r0l
	jsr	@function_short_release_dispatch:24

.Lmp_check_toast:
	; If function_press_dispatch armed the toast/focus timer, bind MULTI
	; knob & toast overlay to this temporary function ID without touching A/B/C.
	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	beq	.Lmp_flist_finish:16

	mov.b	r1l, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24

.Lmp_flist_finish:
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
	bra	.Lmp_done_regs:16

.Lmp_bind_flist:
	; --- Inside F-LIST: bind highlighted function to slot 0..2 ---
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.b	r0h, r1l		; slot 0..2
	jsr	@function_grid_cursor_to_func_id:24
	cmp.b	#0x2a, r0l
	bhi	.Lmp_bind_flist_pass:16

	or.b	#0xc0, r0l		; tag as F-LIST entry (0xc0..0xea)
	mov.b	r0l, r1h
	jsr	@save_slot:24

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x7f, r0l		; close F-LIST cleanly
	mov.b	r0l, @panel_popup_screen_flags:24

	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24

	jsr	@beep_long_hold_confirm:24

.Lmp_done_regs:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

.Lmp_bind_flist_pass:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1

.Lmp_pass:
	mov.l	@er7+, er0
	jmp	@key_multi_press_dispatch:24
