; FT-891 MAIN 01-10: Shift MULTI. Only the F chord binds the shortcut.
; Ordinary MULTI button events stay on the stock path. On rotation, clear
; our own temporary display focus before handing an unshifted turn back.
	.h8300sx
	.include "include/dynamic_power.inc"
	.include "include/menu_live.inc"
	.include "include/rx_guards.inc"
	.include "include/sub_text_line.inc"
	.section .text
	.align 2

	.global entry_is_valid, ensure_loaded, save_dial
	.global is_stock_adjustable, is_bindable_flist, on_base_rx_screen, close_aux_popup
	.global _sm_f_press, _sm_menu_exit
	.global _sm_f_chord
	.global _sm_multi_knob
	.global _sm_toast_overlay
	.global _sm_f_preview

; ---------------------------------------------------------------------------
; Internal helper: is_stock_adjustable
;   Input:  r0l = function ID
;   Output: r0l = 1 if handled by stock multi_knob_adjust_dispatch, else 0.
;   Clobbers: er0, er1.
; ---------------------------------------------------------------------------
is_stock_adjustable:
	cmp.b	#32, r0l
	blo	.Lisa_lo:8
	cmp.b	#48, r0l
	bhs	.Lisa_no:8

	add.b	#0xe0, r0l		; r0l -= 32 (0..15)
	mov.w	#0x10f3, r1
.Lisa_hi_loop:
	cmp.b	#0, r0l
	beq	.Lisa_hi_test:8
	shlr.w	r1
	dec.b	r0l
	bra	.Lisa_hi_loop:8
.Lisa_hi_test:
	btst	#0, r1l
	bne	.Lisa_yes:8
	bra	.Lisa_no:8

.Lisa_lo:
	mov.l	#0x4002df0c, er1
.Lisa_lo_loop:
	cmp.b	#0, r0l
	beq	.Lisa_lo_test:8
	shlr.l	er1
	dec.b	r0l
	bra	.Lisa_lo_loop:8
.Lisa_lo_test:
	btst	#0, r1l
	bne	.Lisa_yes:8

.Lisa_no:
	sub.b	r0l, r0l
	rts
.Lisa_yes:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: is_bindable_flist
;   Input:  r0l = F-LIST func_id
;   Output: r0l = 1 if <= 42 and non-momentary (not MOX 18, TXW 19, ATAS 41/42), else 0.
; ---------------------------------------------------------------------------
is_bindable_flist:
	cmp.b	#0x2a, r0l
	bhi	.Libf_no:8
	cmp.b	#18, r0l
	beq	.Libf_no:8
	cmp.b	#19, r0l
	beq	.Libf_no:8
	cmp.b	#41, r0l
	bhs	.Libf_no:8
	mov.b	#1, r0l
	rts
.Libf_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: entry_is_valid
;   Input:  r0l = encoded dial entry byte
;   Output: r0l = 1 if menu (0x00..0x9e), MODS (0xa0..0xbf), or non-momentary F-LIST, else 0.
; ---------------------------------------------------------------------------
entry_is_valid:
	cmp.b	#0x9e, r0l
	bls	.Leiv_ok:8
	cmp.b	#0xa0, r0l
	blo	.Leiv_bad:8
	cmp.b	#0xbf, r0l		; durable MODS codes (including 0xa5 TOOL:PWR)
	bls	.Leiv_ok:8
	add.b	#0x40, r0l		; val - 0xc0
	bra	is_bindable_flist:8
.Leiv_bad:
	sub.b	r0l, r0l
	rts
.Leiv_ok:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: resolve_tx_pwr
;   Output: r0l = resolved Menu index (0x84..0x89) for the active TX VFO.
;   Preserves er1..er6; clobbers r0l, r0h.
; ---------------------------------------------------------------------------
	DP_DEFINE_RESOLVE_TX_PWR resolve_tx_pwr

; ---------------------------------------------------------------------------
; Internal helper: ensure_loaded
;   Loads FRAM 0x5804..0x5806 into sm_ram_buf with zero FRAM writes:
;     - ['S', res, val] (valid):  verbatim -> ['S', res, val]
;     - ['M', res, 0x84]:         migrated -> ['M', res, 0xa5] (TOOL:PWR)
;     - ['M', res, val] (other):  preserved -> ['M', res, val]
;     - blank / corrupt / invalid: default -> [0x00, 0xca, 0xa5]
;   Preserves er1..er3; clobbers er0.
; ---------------------------------------------------------------------------
ensure_loaded:
	mov.w	@sm_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	beq	.Lel_done:8
	jmp	@sm_ensure_loaded_cold:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Internal helper: save_dial
;   Input: r1h = validated encoded entry byte
;   Writes ['S', reserved, r1h] to FRAM 0x5804..0x5806 and updates RAM cache.
; ---------------------------------------------------------------------------
save_dial:
	jsr	@ensure_loaded:24

	mov.b	#0x53, r0l		; 'S' (explicit binding magic)
	mov.b	r0l, @sm_ram_buf:24

	mov.b	r1h, @sm_ram_shift:24

	mov.w	#0x5804, r1
	mov.w	#3, r2
	mov.l	#sm_ram_buf, er3
	jsr	@fram_write_block:24
	rts

; ---------------------------------------------------------------------------
; Internal helper: in_menu_browse
;   Output: r0l = 1 if in Menu browse on editable item (<= 0x9a), else 0.
; ---------------------------------------------------------------------------
in_menu_browse:
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x82, r0l
	bne	.Limb_no:8
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x8d, r0l
	cmp.b	#0x08, r0l
	bne	.Limb_no:8
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x9e, r0l
	bhi	.Limb_mb:8
	mov.b	#1, r0l
	rts
.Limb_mb:
	jmp	@sm_in_menu_browse_mb:24
.Limb_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: on_base_rx_screen
;   Output: r0l = 1 (Z clear) when not in special mode, menu/align/reset,
;           CW text edit, or memory/QMB list; else 0 (Z set).
; ---------------------------------------------------------------------------
on_base_rx_screen:
	mov.l	#sm_base_rx_guards, er2
	bra	sm_rx_guard_walk:16

; ---------------------------------------------------------------------------
; Internal helper: bindable_flist_cursor
;   Output: r0l = func_id (0..42) if in F-LIST on an adjustable item, else 0xff.
; ---------------------------------------------------------------------------
bindable_flist_cursor:
	bsr	on_base_rx_screen:16
	beq	.Lbfc_none:8
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	cmp.b	#0x80, r0l
	bne	.Lbfc_none:8
	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	bne	.Lbfc_none:8

	stm.l	er4-er6, @-er7
	jsr	@function_grid_cursor_to_func_id:24
	mov.b	r0l, r4l
	jsr	@is_bindable_flist:24
	cmp.b	#0, r0l
	beq	.Lbfc_pop_none:8
	mov.b	r4l, r0l
	ldm.l	@er7+, er4-er6
	rts

.Lbfc_pop_none:
	ldm.l	@er7+, er4-er6
.Lbfc_none:
	mov.b	#0xff, r0l
	rts

; ---------------------------------------------------------------------------
; Stock exits Menu on F down, before a second key can arrive. Defer only
; editable browse rows until release or the normal long-hold deadline.
; Each new F press resets the state even if the last release was consumed.
_sm_f_press:
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#4, r0l
	bne	.Lfp_browse:8
	mov.w	@sm_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	bne	.Lfp_browse:8
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	#0xcc, r0l		; MTR
	beq	.Lfp_clr_magc:8
	cmp.b	#0xce, r0l		; AGC
	bne	.Lfp_browse:8
.Lfp_clr_magc:
	mov.b	#0xff, r0l
	mov.b	r0l, @sm_ram_toast_entry:24
.Lfp_browse:
	jsr	@in_menu_browse:24
	shll.b	r0l			; 0 = pass, 2 = pending Menu exit
	bne	.Lfp_store:8
	; On normal RX, stock [F] down dismisses an active DSP bar or toast and
	; sets key_event_flags bit 0. Mark sm_f_state = 1 so holding [F] and
	; turning MULTI right away still fires Shift MULTI (while quick tap [F]
	; still dismisses without opening F-LIST).
	bsr	on_base_rx_screen:16
	beq	.Lfp_store:8
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	bne	.Lfp_zero:8
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#3, r0l
	bne	.Lfp_allow:8
	mov.w	@softkey_focus_timer:24, r0
	bne	.Lfp_allow:8
.Lfp_zero:
	sub.b	r0l, r0l
	bra	.Lfp_store:8
.Lfp_allow:
	mov.b	#1, r0l
.Lfp_store:
	mov.b	r0l, @sm_f_state:24
	cmp.b	#2, r0l			; return nonzero (consume) only for Menu browse
	beq	.Lfp_consume:8
	sub.b	r0l, r0l
.Lfp_consume:
	rts

_sm_menu_exit:
	mov.b	@sm_f_state:24, r0l
	cmp.b	#2, r0l
	bne	.Lkb_pass:16
	sub.b	r0l, r0l
	mov.b	r0l, @sm_f_state:24
	mov.b	@radio_mode_flags:24, r0l
	btst	#3, r0l
	beq	.Lkb_pass:16
	mov.b	#1, r0l
	jsr	@key_press_dispatch:24
	mov.b	#1, r0l
	rts

; Bind [F] + push MULTI from Menu browse or the function grid.
_sm_f_chord:
	cmp.b	#0, r0l
	bne	.Lkb_pass:16
	jsr	@in_menu_browse:24
	cmp.b	#0, r0l
	beq	.Lbind_try_flist:16

	mov.b	@menu_selected_index:24, r1h
	cmp.b	#0x9e, r1h
	bhi	.Lbind_mb:8
	jsr	@save_dial:24
	bra	.Lbind_finish:16
.Lbind_mb:
	jsr	@sm_chord_bind_mb:24
	beq	.Lkb_pass:16
	bra	.Lbind_finish:16

.Lbind_try_flist:
	jsr	@bindable_flist_cursor:24
	cmp.b	#0xff, r0l
	beq	.Lrecall_rx:8

	or.b	#0xc0, r0l		; tag F-LIST entry
	mov.b	r0l, r1h
	jsr	@save_dial:24

	bclr	#7, @panel_popup_screen_flags:24	; close F-LIST cleanly

.Lbind_finish:
	sub.b	r0l, r0l
	mov.b	r0l, @sm_f_state:24
	bset	#0, @key_event_flags:24
	jsr	@beep_long_hold_confirm:24
	mov.b	#1, r0l
	rts
.Lrecall_rx:
	jmp	@sm_chord_recall_rx:24

.Lkb_pass:
	sub.b	r0l, r0l
	rts

; Internal helper: close_aux_popup (clobbers er0..er3; preserves er4..er6)
close_aux_popup:
	stm.l	er4-er6, @-er7
	jsr	@panel_popup_aux_close:24
	ldm.l	@er7+, er4-er6
	sub.w	r0, r0
	mov.w	r0, @panel_aux_popup_timer:24
	rts

; ---------------------------------------------------------------------------
; Internal helper: dispatch_binding
;   Input: r1h = validated dial entry byte (0x00..0x9a menu or 0xc0..0xea F-LIST)
;   Uses private sentinel softkey_temp_func_id = 0xfe for BOTH menu and F-LIST
;   toasts so any external temp focus (even for the same func_id) immediately
;   replaces 0xfe without colliding with shift-multi ownership.
;   Preserve caller er4..er6 separately from live indices on the stack.
; ---------------------------------------------------------------------------
dispatch_binding:
	stm.l	er4-er6, @-er7
	; Dismiss any active stock/favorite DSP bar before dispatching Shift MULTI
	; so stock bit-3 priority cannot override our temporary focus or clash
	; with a Menu toast.
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#3, r0l
	beq	.Ldb_no_aux:8
	mov.w	r1, @-er7
	bsr	close_aux_popup:8
	mov.w	@er7+, r1
.Ldb_no_aux:
	mov.b	@sm_ram_buf:24, r0l
	cmp.b	#0x42, r0l		; 'B' (Menu Bus 19-xx)
	beq	.Ldb_menubus:16
	cmp.b	#0xa5, r1h		; TOOL:PWR -> resolve active TX VFO bucket
	bne	.Ldb_kind:8
	bsr	resolve_tx_pwr:16
	mov.b	r0l, r1h		; menu index 0x84..0x89
	mov.b	r0l, r0h
	add.b	#0x2c, r0h		; auto toast tag 0xb0..0xb5 (0x84 + 0x2c)
	bra	.Ldb_menu_tagged:16
.Ldb_kind:
	cmp.b	#0x9a, r1h
	bls	.Ldb_menu:16
	cmp.b	#0xc0, r1h
	blo	.Ldb_mb_noop:16		; non-rotary Menu 17-18 or MODS action: safe no-op on turn

	; Only rotary-adjustable F-LIST functions step on turn; toggles use F+push MULTI.
	mov.b	r1h, r0l
	add.b	#0x40, r0l
	mov.w	r1, @-er7
	bsr	is_stock_adjustable:16
	mov.w	@er7+, r1
	mov.b	r0l, r0l
	beq	.Ldb_mb_noop:16

	; The stock adjuster and FRAM helpers may clobber er4..er6.
	mov.w	r1, @-er7
	mov.b	r1h, r0l
	add.b	#0x40, r0l		; func_id = entry - 0xc0
	mov.b	r0l, @softkey_temp_func_id:24
	bset	#1, @cw_edit_and_list_flags:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24
	jsr	@multi_knob_adjust_dispatch:24
	mov.w	@er7+, r1

	mov.w	@softkey_focus_timer:24, r0
	bne	.Ldb_toast:8
.Ldb_flist_clear:
	; No toast means no timer tick to drop the temporary routing bit.
	; Stamp DSP-bar popups (bit 3) with sentinel 0x534d in panel_aux_popup_timer
	; and keep sm_ram_toast_entry for Meter/AGC popups (bit 4) so the next
	; unshifted turn closes our own popup and hands back to plain MULTI.
	bclr	#1, @cw_edit_and_list_flags:24
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#3, r0l
	beq	.Ldb_chk_magc:8
	mov.w	#0x534d, r0
	mov.w	r0, @panel_aux_popup_timer:24
	bra	.Ldb_popup:8
.Ldb_chk_magc:
	btst	#4, r0l
	bne	.Ldb_popup:8
	mov.b	#0xff, r1h
.Ldb_popup:
	mov.b	r1h, @sm_ram_toast_entry:24
	ldm.l	@er7+, er4-er6
	rts

.Ldb_menubus:
	jsr	@sm_dispatch_mb:24
	beq	.Ldb_mb_noop:8
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24
	mov.b	#0x9f, r1h		; SM_MENUBUS_TOAST_TAG
	bra	.Ldb_toast:8
.Ldb_mb_noop:
	ldm.l	@er7+, er4-er6
	rts

.Ldb_menu:
	mov.b	r1h, r0h		; direct menu toast entry (0x00..0x9a)
.Ldb_menu_tagged:
	mov.b	r1h, r0l		; menu_idx to step
	mov.b	r0h, r1h		; preserve toast tag in r1h across stock calls
	mov.w	r1, @-er7
	bsr	sm_menu_edit_and_save:16
	mov.w	@er7+, r1
	mov.w	#200, r0
	mov.w	r0, @softkey_focus_timer:24

.Ldb_toast:
	mov.b	r1h, @sm_ram_toast_entry:24
	mov.b	#0xfe, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	bset	#1, @cw_edit_and_list_flags:24
	ldm.l	@er7+, er4-er6
	rts

; ---------------------------------------------------------------------------
; Internal helper: close_own_popup
;   Closes only Shift MULTI-owned temporary display focus:
;     - 0xfe sentinel value-box toast (cw_edit_and_list_flags bit 1 + 0xfe)
;     - 0x534d sentinel DSP-bar popup (panel_popup_screen_flags bit 3 + 0x534d)
;     - Owned Meter/AGC popup (panel_popup_screen_flags bit 4 + matching entry)
;   External/stock/favorite popups stay untouched.
;   Clobbers er0..er3; preserves er4..er6.
; ---------------------------------------------------------------------------
close_own_popup:
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	beq	.Lcop_chk_aux:8
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lcop_chk_aux:8
	bclr	#1, @cw_edit_and_list_flags:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24

.Lcop_chk_aux:
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#3, r0l
	beq	.Lcop_chk_magc:8
	mov.w	@panel_aux_popup_timer:24, r0
	cmp.w	#0x534d, r0
	bne	.Lcop_chk_magc:8
	bsr	close_aux_popup:16
	mov.b	#0xff, r0l
	mov.b	r0l, @sm_ram_toast_entry:24
	rts

.Lcop_chk_magc:
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#4, r0l
	beq	.Lcop_done:8
	mov.w	@sm_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	bne	.Lcop_done:8
	mov.b	@panel_meter_agc_popup_type:24, r1l
	cmp.b	#2, r1l
	bhs	.Lcop_done:8
	shll.b	r1l			; 0 -> 0, 1 -> 2
	add.b	#0xcc, r1l		; 0xcc (MTR) or 0xce (AGC)
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	r1l, r0l
	bne	.Lcop_done:8
	stm.l	er4-er6, @-er7
	jsr	@panel_popup_meter_agc_close:24
	ldm.l	@er7+, er4-er6
	sub.w	r0, r0
	mov.w	r0, @panel_meter_agc_popup_timer:24
	mov.b	#0xff, r0l
	mov.b	r0l, @sm_ram_toast_entry:24
.Lcop_done:
	rts

; ---------------------------------------------------------------------------
; Hook 1 (0x00b98c, jsr): _sm_multi_knob
;   Replaces call to multi_knob_adjust_dispatch inside multi_knob_route_dispatch.
; ---------------------------------------------------------------------------
_sm_multi_knob:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	; Never pass our private 0xfe ID or leave our own popup open before
	; routing an unshifted turn back to stock.
	bsr	close_own_popup:16

.Lmk_guard:
	; Never run an editor during TX. A consumed key also belongs to stock,
	; except for turns during our own single-key F hold (not after a chord).
	mov.b	@wait_display_flags:24, r0l
	btst	#7, r0l
	bne	.Lmk_stock:16
	mov.b	@key_event_flags:24, r0l
	btst	#0, r0l
	beq	.Lmk_screen:8
	; Stock leaves the release flag set until another press.
	mov.l	@debounced_key_matrix:24, er0
	beq	.Lmk_screen:8
	cmp.l	#0x02000000, er0
	bne	.Lmk_stock:16
	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lmk_stock:16
	mov.b	@key_dispatch_state:24, r0l
	cmp.b	#2, r0l
	beq	.Lmk_stock:16
	mov.b	@sm_f_state:24, r0l
	cmp.b	#1, r0l
	bne	.Lmk_stock:16
.Lmk_screen:
	; Never fire Shift MULTI in write/LED test or Version Info mode
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x82, r0l
	bne	.Lmk_stock:16

	; Shift MULTI: [F] held alone on clean operating screen
	mov.b	@active_key_code:24, r0l
	cmp.b	#1, r0l
	bne	.Lmk_stock:16
	mov.l	@debounced_key_matrix:24, er0
	cmp.l	#0x02000000, er0
	bne	.Lmk_stock:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l		; allow aux DSP bar (bit 3); block F-LIST/Band/Mode/foreign Meter-AGC
	bne	.Lmk_stock:16
	mov.b	@tuner_active_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lmk_stock:16

	jsr	@ensure_loaded:24
	mov.b	@key_event_flags:24, r0l
	or.b	#0x01, r0l		; suppress [F] Menu/F-LIST on release
	mov.b	r0l, @key_event_flags:24
	mov.b	#1, r0l
	mov.b	r0l, @sm_f_state:24	; owns turns until next F press
	mov.b	@sm_ram_shift:24, r1h
	jsr	@dispatch_binding:24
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
; Hook 2 (0x022f6c, jsr): _sm_toast_overlay
;   When softkey_temp_func_id == 0xfe and sm_ram_magic == 0x1d1e:
;     - Menu entry (0x00..0x9a): renders two 14-character lines.
;     - F-LIST entry (0xc0..0xea): temporarily reveals func_id to stock
;       panel_build_toast_overlay and restores 0xfe afterward.
;   Otherwise falls straight through to stock panel_build_toast_overlay.
;   Input: er3 = pointer to 28-byte ASCII toast buffer.
; ---------------------------------------------------------------------------
_sm_toast_overlay:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	; Hold-to-adjust: once [F] is no longer held alone, immediately dismiss
	; Shift MULTI's own toast, DSP bar, or Meter/AGC popup on the next frame.
	mov.l	@debounced_key_matrix:24, er0
	cmp.l	#0x02000000, er0
	beq	.Lto_active:8
	bsr	close_own_popup:16
	bra	.Lto_stock:16

.Lto_active:
	mov.w	@softkey_focus_timer:24, r0
	cmp.w	#0, r0
	beq	.Lto_stock:16
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	beq	.Lto_stock:16
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lto_stock:16
	mov.w	@sm_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	bne	.Lto_stock:16

	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	#0x9a, r0l
	bls	.Lto_menu_direct:16
	cmp.b	#0x9f, r0l		; SM_MENUBUS_TOAST_TAG
	beq	.Lto_menubus:16
	cmp.b	#0xb0, r0l
	blo	.Lto_stock:16
	cmp.b	#0xb5, r0l
	bls	.Lto_menu_auto:16
	cmp.b	#0xc0, r0l
	blo	.Lto_stock:16
	add.b	#0x40, r0l		; func_id = entry - 0xc0
	mov.b	r0l, r2l		; preserve func_id across check
	jsr	@is_stock_adjustable:24
	cmp.b	#0, r0l
	beq	.Lto_stock:16

	; Temporarily expose func_id to stock panel_build_toast_overlay (er3 intact)
	mov.b	r2l, @softkey_temp_func_id:24
	jsr	@panel_build_toast_overlay:24
	mov.b	#0xfe, r0l
	mov.b	r0l, @softkey_temp_func_id:24
	bra	.Lto_done:16

.Lto_menubus:
	mov.l	@er7, er3		; 28-byte toast buffer
	jsr	@sm_toast_mb:24
	beq	.Lto_stock:16
	bra	.Lto_done:8

.Lto_menu_direct:
	sub.b	r0h, r0h		; direct Menu title (stock menu_labels)
	bra	.Lto_menu:8

.Lto_menu_auto:
	add.b	#0xd4, r0l		; 0xb0..0xb5 -> 0x84..0x89 (-0x2c mod 256)
	mov.b	#1, r0h			; AUTO:... title

.Lto_menu:
	mov.l	@er7, er3		; 28-byte toast buffer
	jsr	@sm_format_menu_toast:24

.Lto_done:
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

	MENU_LIVE_DEFINE_EDIT_AND_SAVE sm_menu_edit_and_save
	RX_GUARD_DEFINE_WALKER sm_rx_guard_walk
	SUB_TEXT_LINE_DEFINE_INIT sm_sub_text_line_init

	.section .rodata
	.align 2
sm_base_rx_guards:
	RX_GUARDS_CHORD_BASE
	RX_GUARD_ENTRY radio_mode_flags, 0x89
	RX_GUARD_END
	.text
; ---------------------------------------------------------------------------
; key-bus f_preview[2] ([F] held >= 250 ms): _sm_f_preview
;   Input: er2 = operating payload base (0xff2494).
;   Enables Page 4 15-char op_sub_text_line (@(41, er2)) and renders
;   "MLT:<Shift MULTI label>" so the operator sees what [F] + turn MULTI adjusts.
; ---------------------------------------------------------------------------
_sm_f_preview:
	mov.l	er2, @-er7
	jsr	@ensure_loaded:24
	mov.l	@er7+, er2

	bsr	sm_sub_text_line_init:16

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
	mov.b	@sm_ram_buf:24, r0l
	cmp.b	#0x42, r0l		; 'B' (Menu Bus 19-xx)
	bne	.Lfp_not_mb:8
	jmp	@sm_preview_mb:24
.Lfp_not_mb:
	mov.b	@sm_ram_shift:24, r0l	; Shift MULTI ([F] + turn MULTI)
	cmp.b	#0xa5, r0l
	bne	.Lfp_kind:8
	bsr	resolve_tx_pwr:16
	bra	.Lfp_menu:16
.Lfp_kind:
	cmp.b	#0x9e, r0l
	bls	.Lfp_menu:16
	cmp.b	#0xa0, r0l
	blo	.Lfp_done:16
	cmp.b	#0xbf, r0l
	bls	.Lfp_mods:8
	cmp.b	#0xc0, r0l
	blo	.Lfp_done:16
	cmp.b	#0xea, r0l
	bhi	.Lfp_done:16

	; F-LIST Shift MULTI: copy 5-char label from function_labels[fid] + 1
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
.Lfp_mods:
	jmp	@sm_preview_mods:24

.Lfp_menu:
	; Menu Shift MULTI: copy 11 chars of item title from menu_labels[idx] + 15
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
