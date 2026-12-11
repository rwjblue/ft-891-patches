; FT-891 MAIN 01-10: Two-Dial Idle & Shifted MULTI Knob (patches/idle-multi).
;
; Addresses #3. Requires patches/key-bus (claims slot 0 = MULTI across press,
; short_release, long_hold, multi_press, and f_chord; zero overlap with
; menu-favorites slots 2/3/5 or [CLAR] slot 4) plus two stock call-site hooks:
;   0x00b98c (jsr -> _im_multi_knob)    inside multi_knob_route_dispatch
;   0x022f6c (jsr -> _im_toast_overlay) inside panel_build_operating_payload
;
; Two complementary customizable dials (persisted in FRAM 0x5804..0x5806):
;   Dial 1 (plain idle MULTI): fires ONLY when turning MULTI would otherwise be
;     a stock no-op (no popup/tuner, not Quick Dial / VFO-B, not CLAR, focused
;     soft key is a non-adjustable toggle like SPL/NAR/VOX/TNR/ZIN).
;     Bind on-radio: long-hold MULTI (~1 s) on any editable Menu item (01-01..
;     16-16) or adjustable F-LIST item.
;   Dial 2 ([F] + turn MULTI): always available on the operating screen (even
;     in Quick Dial mode); suppresses [F] release so F-LIST/Menu does not open.
;     Bind on-radio: [F] + push MULTI on any editable Menu item or adjustable
;     F-LIST item.
;
; First-boot defaults:
;   Dial 1 = 0xca (F-LIST WDH / IF Width)
;   Dial 2 = 0x84 (Menu 16-01 HF SSB PWR)

	.h8300sx
	.section .text
	.align 2

	.global _im_key_press
	.global _im_short_release
	.global _im_long_hold
	.global _im_multi_press
	.global _im_f_chord
	.global _im_multi_knob
	.global _im_toast_overlay
	.global _im_f_preview

; ---------------------------------------------------------------------------
; Internal helper: is_stock_adjustable
;   Input:  r0l = function ID
;   Output: r0l = 1 if handled by stock multi_knob_adjust_dispatch, else 0.
;   Clobbers: er0, er1.
; ---------------------------------------------------------------------------
is_stock_adjustable:
	cmp.b	#32, r0l
	blo	.Lisa_lo:16
	cmp.b	#48, r0l
	bhs	.Lisa_no:16

	add.b	#0xe0, r0l		; r0l -= 32 (0..15)
	mov.w	#0x10f3, r1
.Lisa_hi_loop:
	cmp.b	#0, r0l
	beq	.Lisa_hi_test:16
	shlr.w	r1
	dec.b	r0l
	bra	.Lisa_hi_loop:16
.Lisa_hi_test:
	btst	#0, r1l
	bne	.Lisa_yes:16
	bra	.Lisa_no:16

.Lisa_lo:
	mov.l	#0x4002df0c, er1
.Lisa_lo_loop:
	cmp.b	#0, r0l
	beq	.Lisa_lo_test:16
	shlr.l	er1
	dec.b	r0l
	bra	.Lisa_lo_loop:16
.Lisa_lo_test:
	btst	#0, r1l
	bne	.Lisa_yes:16

.Lisa_no:
	sub.b	r0l, r0l
	rts
.Lisa_yes:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: is_bindable_flist
;   Input:  r0l = F-LIST func_id
;   Output: r0l = 1 if <= 42 and adjustable, else 0.
; ---------------------------------------------------------------------------
is_bindable_flist:
	cmp.b	#0x2a, r0l
	bhi	.Libf_no:16
	jmp	@is_stock_adjustable:24
.Libf_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: entry_is_valid
;   Input:  r0l = encoded dial entry byte
;   Output: r0l = 1 if editable menu (0x00..0x9a) or adjustable F-LIST, else 0.
; ---------------------------------------------------------------------------
entry_is_valid:
	cmp.b	#0x9a, r0l
	bls	.Leiv_ok:16
	cmp.b	#0xc0, r0l
	blo	.Leiv_bad:16
	add.b	#0x40, r0l		; val - 0xc0
	jmp	@is_bindable_flist:24
.Leiv_bad:
	sub.b	r0l, r0l
	rts
.Leiv_ok:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: ensure_loaded
;   Loads FRAM 0x5804..0x5806 into im_ram_buf (or seeds defaults 'M', 0xca, 0x84).
;   Preserves er1..er3; clobbers er0.
; ---------------------------------------------------------------------------
ensure_loaded:
	mov.w	@im_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	beq	.Lel_done:16

	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.w	#0x5804, r1
	mov.w	#3, r2
	mov.l	#im_ram_buf, er3
	jsr	@fram_read_block:24

	mov.b	@im_ram_buf:24, r0l
	cmp.b	#0x4d, r0l		; 'M'
	bne	.Lel_seed:16

	mov.b	@im_ram_dials:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:16
	mov.b	@im_ram_dials+1:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:16
	bra	.Lel_mark:16

.Lel_seed:
	mov.b	#0x4d, r0l
	mov.b	r0l, @im_ram_buf:24
	mov.b	#0xca, r0l		; Dial 1 default: F-LIST WDH (10)
	mov.b	r0l, @im_ram_dials:24
	mov.b	#0x84, r0l		; Dial 2 default: Menu 16-01 HF SSB PWR
	mov.b	r0l, @im_ram_dials+1:24

	mov.w	#0x5804, r1
	mov.w	#3, r2
	mov.l	#im_ram_buf, er3
	jsr	@fram_write_block:24

.Lel_mark:
	mov.b	#0xff, r0l
	mov.b	r0l, @im_ram_toast_entry:24
	mov.w	#0x1d1e, r0
	mov.w	r0, @im_ram_magic:24

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1

.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Internal helper: save_dial
;   Input: r1l = dial index (0 or 1), r1h = validated encoded entry byte
; ---------------------------------------------------------------------------
save_dial:
	jsr	@ensure_loaded:24

	mov.b	#0x4d, r0l
	mov.b	r0l, @im_ram_buf:24

	mov.b	r1l, r0l
	extu.w	r0
	extu.l	er0
	add.l	#im_ram_dials, er0
	mov.b	r1h, @er0

	mov.w	#0x5804, r1
	mov.w	#3, r2
	mov.l	#im_ram_buf, er3
	jsr	@fram_write_block:24
	rts

; ---------------------------------------------------------------------------
; Internal helper: in_menu_browse
;   Output: r0l = 1 if in Menu browse on editable item (<= 0x9a), else 0.
; ---------------------------------------------------------------------------
in_menu_browse:
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Limb_no:16
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x8d, r0l
	cmp.b	#0x08, r0l
	bne	.Limb_no:16
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x9a, r0l
	bhi	.Limb_no:16
	mov.b	#1, r0l
	rts
.Limb_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: bindable_flist_cursor
;   Output: r0l = func_id (0..42) if in F-LIST on an adjustable item, else 0xff.
; ---------------------------------------------------------------------------
bindable_flist_cursor:
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lbfc_none:16
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lbfc_none:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lbfc_none:16
	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lbfc_none:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	cmp.b	#0x80, r0l
	bne	.Lbfc_none:16
	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	bne	.Lbfc_none:16

	mov.l	er4, @-er7
	jsr	@function_grid_cursor_to_func_id:24
	mov.b	r0l, r4l
	jsr	@is_bindable_flist:24
	cmp.b	#0, r0l
	beq	.Lbfc_pop_none:16
	mov.b	r4l, r0l
	mov.l	@er7+, er4
	rts

.Lbfc_pop_none:
	mov.l	@er7+, er4
.Lbfc_none:
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus press[0] (MULTI): _im_key_press
; ---------------------------------------------------------------------------
_im_key_press:
	cmp.b	#0, r0l
	bne	.Lkb_pass:16
	jsr	@in_menu_browse:24
	cmp.b	#0, r0l
	bne	.Lkp_click:16
	jsr	@bindable_flist_cursor:24
	cmp.b	#0xff, r0l
	beq	.Lkb_pass:16
.Lkp_click:
	jsr	@beep_key_click:24
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus short_release[0] (MULTI): _im_short_release
;   Preserves stock short-tap behavior (enter menu edit / select F-LIST item).
; ---------------------------------------------------------------------------
_im_short_release:
	cmp.b	#0, r0l
	bne	.Lkb_pass:16
	jsr	@in_menu_browse:24
	cmp.b	#0, r0l
	beq	.Lsr_check_flist:16
	jsr	@key_press_dispatch:24
	mov.b	#1, r0l
	rts

.Lsr_check_flist:
	jsr	@bindable_flist_cursor:24
	cmp.b	#0xff, r0l
	beq	.Lkb_pass:16
	jsr	@key_press_dispatch:24
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	bne	.Lsr_flist_done:16
	jsr	@key_short_release_dispatch:24
.Lsr_flist_done:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus multi_press[0] (MULTI): _im_multi_press
; ---------------------------------------------------------------------------
_im_multi_press:
	cmp.b	#0, r0l
	bne	.Lkb_pass:16
	jsr	@in_menu_browse:24
	cmp.b	#0, r0l
	bne	.Lmp_suppress:16
	jsr	@bindable_flist_cursor:24
	cmp.b	#0xff, r0l
	beq	.Lkb_pass:16
.Lmp_suppress:
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; key-bus long_hold[0] (MULTI): _im_long_hold -> bind Dial 1 (slot 0)
; key-bus f_chord[0] ([F]+MULTI): _im_f_chord -> bind Dial 2 (slot 1)
; ---------------------------------------------------------------------------
_im_long_hold:
	cmp.b	#0, r0l
	bne	.Lkb_pass:16
	sub.b	r1l, r1l		; dial 0 (Dial 1)
	bra	.Lbind_common:16

_im_f_chord:
	cmp.b	#0, r0l
	bne	.Lkb_pass:16
	mov.b	#1, r1l			; dial 1 (Dial 2)

.Lbind_common:
	mov.l	er4, @-er7
	mov.b	r1l, r4l		; preserve dial index (0 or 1)
	jsr	@in_menu_browse:24
	cmp.b	#0, r0l
	beq	.Lbind_try_flist:16

	mov.b	r4l, r1l
	mov.b	@menu_selected_index:24, r1h
	jsr	@save_dial:24
	bra	.Lbind_finish:16

.Lbind_try_flist:
	jsr	@bindable_flist_cursor:24
	cmp.b	#0xff, r0l
	beq	.Lbind_pop_pass:16

	or.b	#0xc0, r0l		; tag F-LIST entry
	mov.b	r4l, r1l
	mov.b	r0l, r1h
	jsr	@save_dial:24

	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0x7f, r0l		; close F-LIST cleanly
	mov.b	r0l, @panel_popup_screen_flags:24

.Lbind_finish:
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l
	mov.b	r0l, @key_event_flags:24
	jsr	@beep_long_hold_confirm:24
	mov.l	@er7+, er4
	mov.b	#1, r0l
	rts

.Lbind_pop_pass:
	mov.l	@er7+, er4
.Lkb_pass:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: dispatch_binding
;   Input: r1h = validated dial entry byte (0x00..0x9a menu or 0xc0..0xea F-LIST)
;   Uses private sentinel softkey_temp_func_id = 0xfe for BOTH menu and F-LIST
;   toasts so any external temp focus (even for the same func_id) immediately
;   replaces 0xfe without colliding with idle-multi ownership.
;   Preserves er4..er6; clobbers er0..er3.
; ---------------------------------------------------------------------------
dispatch_binding:
	cmp.b	#0xc0, r1h
	blo	.Ldb_menu:16

	; Adjustable F-LIST entry: route through stock multi_knob_adjust_dispatch
	mov.l	er4, @-er7
	mov.b	r1h, r4l		; save tagged entry (0xc0 + func_id)
	mov.b	r1h, r0l
	add.b	#0x40, r0l		; func_id = entry - 0xc0
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24

	jsr	@multi_knob_adjust_dispatch:24

	; If stock armed softkey_focus_timer, record tagged entry and mark temp
	; focus with our private sentinel 0xfe for _im_toast_overlay.
	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	beq	.Ldb_flist_clear:16
	mov.b	r4l, @im_ram_toast_entry:24
	mov.b	#0xfe, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	bra	.Ldb_flist_done:16
.Ldb_flist_clear:
	mov.b	#0xff, r0l
	mov.b	r0l, @im_ram_toast_entry:24
.Ldb_flist_done:
	mov.l	@er7+, er4
	rts

.Ldb_menu:
	; Editable Menu item (0x00..0x9a): step via menu_edit_step & flush to FRAM
	mov.l	er4, @-er7
	mov.b	@menu_selected_index:24, r4h	; save original menu index
	mov.b	r1h, r4l			; target menu index
	mov.b	r4l, @menu_selected_index:24

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0xfd, r0l			; clear dirty bit 1 before step
	mov.b	r0l, @radio_mode_flags:24

	jsr	@menu_edit_step:24
	jsr	@menu_save_if_dirty:24

	mov.b	@radio_mode_flags:24, r0l
	and.b	#0xfd, r0l			; clear dirty bit 1 after flush
	mov.b	r0l, @radio_mode_flags:24
	mov.b	r4h, @menu_selected_index:24	; restore menu index

	mov.b	r4l, @im_ram_toast_entry:24
	mov.b	#0xfe, r0l			; private toast sentinel
	mov.b	r0l, @softkey_temp_func_id:24
	mov.b	@cw_edit_and_list_flags:24, r0l
	or.b	#0x02, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24

	mov.l	@er7+, er4
	rts

; ---------------------------------------------------------------------------
; Hook 1 (0x00b98c, jsr): _im_multi_knob
;   Replaces call to multi_knob_adjust_dispatch inside multi_knob_route_dispatch.
; ---------------------------------------------------------------------------
_im_multi_knob:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	; Never fire Dial 1 or Dial 2 in write/LED test mode
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lmk_stock:16

	; Dial 2: [F] held alone on clean operating screen
	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lmk_plain_turn:16
	mov.l	@debounced_key_matrix:24, er0
	cmp.l	#0x02000000, er0
	bne	.Lmk_plain_turn:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf8, r0l
	bne	.Lmk_plain_turn:16
	mov.b	@tuner_active_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lmk_plain_turn:16

	jsr	@ensure_loaded:24
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l		; suppress [F] Menu/F-LIST on release
	mov.b	r0l, @key_event_flags:24
	mov.b	@im_ram_dials+1:24, r1h
	jsr	@dispatch_binding:24
	bra	.Lmk_done:16

.Lmk_plain_turn:
	; Clear temp focus ONLY if it still carries our private sentinel (0xfe).
	; External temp focus (e.g., menu-favorites even for the same func_id)
	; has softkey_temp_func_id != 0xfe and is left untouched for stock.
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	beq	.Lmk_check_idle:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lmk_check_idle:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0xfd, r0l
	mov.b	r0l, @cw_edit_and_list_flags:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24

.Lmk_check_idle:
	; Dial 1 fires ONLY when stock multi_knob_adjust_dispatch would be a no-op.
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf8, r0l
	bne	.Lmk_stock:16
	mov.b	@tuner_active_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lmk_stock:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lmk_stock:16
	mov.b	@softkey_and_scope_flags:24, r0l
	btst	#7, r0l			; Quick Dial / VFO-B / Mem step active?
	bne	.Lmk_stock:16
	and.b	#0x03, r0l
	cmp.b	#3, r0l			; Clarifier focus?
	beq	.Lmk_stock:16

	extu.w	r0
	extu.l	er0
	add.l	#soft_key_assignments, er0
	mov.b	@er0, r0l
	jsr	@is_stock_adjustable:24
	cmp.b	#0, r0l
	bne	.Lmk_stock:16

	jsr	@ensure_loaded:24
	mov.b	@im_ram_dials:24, r1h
	jsr	@dispatch_binding:24

.Lmk_done:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

.Lmk_stock:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@multi_knob_adjust_dispatch:24

; ---------------------------------------------------------------------------
; Hook 2 (0x022f6c, jsr): _im_toast_overlay
;   When softkey_temp_func_id == 0xfe and im_ram_magic == 0x1d1e:
;     - Menu entry (0x00..0x9a): renders "<12-char name> <15-char value>".
;     - F-LIST entry (0xc0..0xea): temporarily reveals func_id to stock
;       panel_build_toast_overlay and restores 0xfe afterward.
;   Otherwise falls straight through to stock panel_build_toast_overlay.
;   Input: er3 = pointer to 28-byte ASCII toast buffer.
; ---------------------------------------------------------------------------
_im_toast_overlay:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	beq	.Lto_stock:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	beq	.Lto_stock:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lto_stock:16
	mov.w	@im_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	bne	.Lto_stock:16

	mov.b	@im_ram_toast_entry:24, r0l
	cmp.b	#0x9a, r0l
	bls	.Lto_menu:16
	cmp.b	#0xc0, r0l
	blo	.Lto_stock:16
	add.b	#0x40, r0l		; func_id = entry - 0xc0
	mov.b	r0l, r2l		; preserve func_id across check
	jsr	@is_bindable_flist:24
	cmp.b	#0, r0l
	beq	.Lto_stock:16

	; Temporarily expose func_id to stock panel_build_toast_overlay (er3 intact)
	mov.b	r2l, @softkey_temp_func_id:24
	jsr	@panel_build_toast_overlay:24
	mov.b	#0xfe, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

.Lto_menu:
	; Space-fill all 28 bytes of toast buffer (@er3)
	mov.l	er4, @-er7
	mov.l	er3, er4		; er4 = toast base
	mov.b	#28, r1l
	mov.b	#0x20, r0h
.Lto_fill:
	mov.b	r0h, @er3+
	dec.b	r1l
	bne	.Lto_fill:16

	; Compute &menu_labels[idx] + 15 (stride = 35 = 0x23 bytes: 5 ID + 10 group + 20 title)
	mov.b	@im_ram_toast_entry:24, r0l
	mov.b	#35, r0h
	mulxu.b	r0h, r0			; r0 = idx * 35 (0..5390)
	extu.l	er0
	add.l	#menu_labels+15, er0	; er0 = item title (20-char field)

	; Copy 12 chars of menu name into toast[0..11]
	mov.l	er4, er2		; dst = toast[0]
	mov.b	#12, r1l
.Lto_copy:
	mov.b	@er0+, r1h
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lto_copy:16

	; Format 15-byte live menu value into toast[13..27] (toast[12] stays ' ')
	mov.l	er4, er3
	add.l	#13, er3
	mov.b	@im_ram_toast_entry:24, r0l
	jsr	@menu_item_format_value:24

	mov.l	@er7+, er4
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

.Lto_stock:
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	jmp	@panel_build_toast_overlay:24

; ---------------------------------------------------------------------------
; key-bus f_preview[2] ([F] held >= 250 ms): _im_f_preview
;   Input: er2 = operating payload base (0xff2494).
;   Enables Page 4 15-char op_sub_text_line (@(41, er2)) and renders
;   "MLT:<Dial 2 label>" so the operator sees what [F] + turn MULTI adjusts.
; ---------------------------------------------------------------------------
_im_f_preview:
	mov.l	er2, @-er7
	jsr	@ensure_loaded:24
	mov.l	@er7+, er2

	; Enable op_sub_text_line (op_sub_freq_flags bit 0)
	mov.b	@(36:16, er2), r0l
	or.b	#0x01, r0l
	mov.b	r0l, @(36:16, er2)

	; Space-fill all 15 bytes of op_sub_text_line (@(41..55, er2))
	mov.l	er2, er3
	add.l	#41, er3
	mov.b	#15, r1l
	mov.b	#0x20, r0h
.Lfp_fill:
	mov.b	r0h, @er3+
	dec.b	r1l
	bne	.Lfp_fill:16

	; Prefix "MLT:" at @(41..44, er2)
	mov.b	#0x4d, r0l		; 'M'
	mov.b	r0l, @(41:16, er2)
	mov.b	#0x4c, r0l		; 'L'
	mov.b	r0l, @(42:16, er2)
	mov.b	#0x54, r0l		; 'T'
	mov.b	r0l, @(43:16, er2)
	mov.b	#0x3a, r0l		; ':'
	mov.b	r0l, @(44:16, er2)

	add.l	#45, er2		; dst = @(45, payload) (11 chars remaining)
	mov.b	@im_ram_dials+1:24, r0l	; Dial 2 ([F] + turn MULTI)
	cmp.b	#0x9a, r0l
	bls	.Lfp_menu:16
	cmp.b	#0xc0, r0l
	blo	.Lfp_done:16
	cmp.b	#0xea, r0l
	bhi	.Lfp_done:16

	; F-LIST Dial 2: copy 5-char label from function_labels[fid] + 1
	add.b	#0x40, r0l		; fid = entry - 0xc0 (0..42)
	mov.b	#6, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#function_labels+1, er0
	mov.b	#5, r1l
.Lfp_copy_fl:
	mov.b	@er0+, r1h
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lfp_copy_fl:16
	rts

.Lfp_menu:
	; Menu Dial 2: copy 11 chars of item title from menu_labels[idx] + 15
	mov.b	#35, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#menu_labels+15, er0
	mov.b	#11, r1l
.Lfp_copy_mn:
	mov.b	@er0+, r1h
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lfp_copy_mn:16

.Lfp_done:
	rts
