; FT-891 MAIN 01-10: Shift MULTI. Only the F chord binds the shortcut.
; Ordinary MULTI button events stay on the stock path. On rotation, clear
; our own temporary display focus before handing an unshifted turn back.
	.h8300sx
	.section .text
	.align 2

	.global entry_is_valid, save_dial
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
;   Output: r0l = 1 if <= 42 and adjustable, else 0.
; ---------------------------------------------------------------------------
is_bindable_flist:
	cmp.b	#0x2a, r0l
	bhi	.Libf_no:8
	jmp	@is_stock_adjustable:24
.Libf_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: entry_is_valid
;   Input:  r0l = encoded dial entry byte
;   Output: r0l = 1 if editable menu (0x00..0x9a), 0xa5 TOOL:PWR, or adjustable F-LIST, else 0.
; ---------------------------------------------------------------------------
entry_is_valid:
	cmp.b	#0x9a, r0l
	bls	.Leiv_ok:8
	cmp.b	#0xa5, r0l		; TOOL:PWR (dynamic TX power)
	beq	.Leiv_ok:8
	cmp.b	#0xc0, r0l
	blo	.Leiv_bad:8
	add.b	#0x40, r0l		; val - 0xc0
	jmp	@is_bindable_flist:24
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
resolve_tx_pwr:
	mov.b	#0x84, r0l		; HF base (16-01)
	mov.b	@synth_tx_pwr_band_group:24, r0h
	cmp.b	#4, r0h
	blo	.Lrtp_mode:8
	add.b	#3, r0l			; 50 MHz base (16-04)
.Lrtp_mode:
	mov.b	@synth_tx_mode_id:24, r0h
	cmp.b	#2, r0h			; 0/1 (LSB/USB) -> +0
	blo	.Lrtp_done:8
	inc.b	r0l			; +1 = AM
	cmp.b	#4, r0h			; 4 (AM) -> +1
	beq	.Lrtp_done:8
	inc.b	r0l			; +2 = CW/FM/RTTY/DATA
.Lrtp_done:
	rts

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
	beq	.Lel_done:16

	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	mov.w	#0x5804, r1
	mov.w	#3, r2
	mov.l	#sm_ram_buf, er3
	jsr	@fram_read_block:24

	mov.b	@sm_ram_buf:24, r0l
	cmp.b	#0x53, r0l		; 'S' (explicit v0.5+ record)
	beq	.Lel_check_s:8
	cmp.b	#0x4d, r0l		; 'M' (legacy v0.4 record)
	bne	.Lel_seed:8

	mov.b	@sm_ram_shift:24, r0l
	cmp.b	#0xa5, r0l		; v0.4 never wrote 0xa5 under 'M'
	beq	.Lel_seed:8
	cmp.b	#0x84, r0l		; legacy default 16-01 -> migrate to TOOL:PWR
	bne	.Lel_check_s:8
	mov.b	#0xa5, r0l
	mov.b	r0l, @sm_ram_shift:24
	bra	.Lel_mark:8

.Lel_check_s:
	mov.b	@sm_ram_shift:24, r0l
	jsr	@entry_is_valid:24
	beq	.Lel_seed:8
	bra	.Lel_mark:8

.Lel_seed:
	; Unpersisted default in RAM only (lazy seed: 0 FRAM writes on boot/preview).
	sub.b	r0l, r0l
	mov.b	r0l, @sm_ram_buf:24
	mov.b	#0xca, r0l		; reserved byte; keep the legacy seed
	mov.b	r0l, @sm_ram_buf+1:24
	mov.b	#0xa5, r0l		; Shift MULTI default: TOOL:PWR (dynamic TX power)
	mov.b	r0l, @sm_ram_shift:24

.Lel_mark:
	mov.b	#0xff, r0l
	mov.b	r0l, @sm_ram_toast_entry:24
	mov.w	#0x1d1e, r0
	mov.w	r0, @sm_ram_magic:24

	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.l	@er7+, er1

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
	and.b	#0x80, r0l
	bne	.Limb_no:8
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x8d, r0l
	cmp.b	#0x08, r0l
	bne	.Limb_no:8
	mov.b	@menu_selected_index:24, r0l
	cmp.b	#0x9a, r0l
	bhi	.Limb_no:8
	mov.b	#1, r0l
	rts
.Limb_no:
	sub.b	r0l, r0l
	rts

; ---------------------------------------------------------------------------
; Internal helper: on_base_rx_screen
;   Output: r0l = 1 (Z clear) when not in special mode, menu/align/reset,
;           CW text edit, or memory/QMB list; else 0 (Z set).
; ---------------------------------------------------------------------------
on_base_rx_screen:
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lobrs_no:8
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0x89, r0l
	bne	.Lobrs_no:8
	mov.b	@cw_edit_and_list_flags:24, r0l
	and.b	#0x80, r0l
	bne	.Lobrs_no:8
	mov.b	@panel_list_screen_flags:24, r0l
	and.b	#0x90, r0l
	bne	.Lobrs_no:8
	mov.b	#1, r0l
	rts
.Lobrs_no:
	sub.b	r0l, r0l
	rts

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
	jsr	@save_dial:24
	bra	.Lbind_finish:16

.Lbind_try_flist:
	jsr	@bindable_flist_cursor:24
	cmp.b	#0xff, r0l
	beq	.Lkb_pass:16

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
	cmp.b	#0xa5, r1h		; TOOL:PWR -> resolve active TX VFO bucket
	bne	.Ldb_kind:8
	bsr	resolve_tx_pwr:16
	mov.b	r0l, r1h
	bra	.Ldb_menu:16
.Ldb_kind:
	cmp.b	#0xc0, r1h
	blo	.Ldb_menu:16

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

.Ldb_menu:
	; Keep the requested index in r1h and the saved cursor in r1l.
	mov.b	@menu_selected_index:24, r1l
	mov.w	r1, @-er7
	mov.b	r1h, @menu_selected_index:24
	bclr	#1, @radio_mode_flags:24
	jsr	@menu_edit_step:24
	jsr	@menu_save_if_dirty:24
	bclr	#1, @radio_mode_flags:24
	mov.w	@er7+, r1
	mov.b	r1l, @menu_selected_index:24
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
; Hook 1 (0x00b98c, jsr): _sm_multi_knob
;   Replaces call to multi_knob_adjust_dispatch inside multi_knob_route_dispatch.
; ---------------------------------------------------------------------------
_sm_multi_knob:
	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7
	mov.l	er3, @-er7

	; Never pass our private 0xfe ID to stock, even if TX interrupted a
	; toast. The sentinel only owns display focus, not the held key.
	mov.b	@cw_edit_and_list_flags:24, r0l
	btst	#1, r0l
	beq	.Lmk_chk_aux:8
	mov.b	@softkey_temp_func_id:24, r0l
	cmp.b	#0xfe, r0l
	bne	.Lmk_chk_aux:8
	bclr	#1, @cw_edit_and_list_flags:24
	sub.w	r0, r0
	mov.w	r0, @softkey_focus_timer:24

.Lmk_chk_aux:
	; Close our own DSP-bar popup (bit 3 + 0x534d timer sentinel) before
	; routing so an unshifted turn hands back to plain MULTI immediately
	; while stock/favorite DSP bars (timer 200) stay untouched.
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#3, r0l
	beq	.Lmk_chk_magc:8
	mov.w	@panel_aux_popup_timer:24, r0
	cmp.w	#0x534d, r0
	bne	.Lmk_chk_magc:8
	bsr	close_aux_popup:16
	mov.b	#0xff, r0l
	mov.b	r0l, @sm_ram_toast_entry:24
	bra	.Lmk_guard:8

.Lmk_chk_magc:
	; Close our own Meter/AGC popup (bit 4 + matching sm_ram_toast_entry)
	; so repeated shifted turns stay owned and plain turns hand back.
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#4, r0l
	beq	.Lmk_guard:8
	mov.w	@sm_ram_magic:24, r0
	cmp.w	#0x1d1e, r0
	bne	.Lmk_guard:8
	mov.b	@panel_meter_agc_popup_type:24, r1l
	cmp.b	#2, r1l
	bhs	.Lmk_guard:8
	shll.b	r1l			; 0 -> 0, 1 -> 2
	add.b	#0xcc, r1l		; 0xcc (MTR) or 0xce (AGC)
	mov.b	@sm_ram_toast_entry:24, r0l
	cmp.b	r1l, r0l
	bne	.Lmk_guard:8
	stm.l	er4-er6, @-er7
	jsr	@panel_popup_meter_agc_close:24
	ldm.l	@er7+, er4-er6
	sub.w	r0, r0
	mov.w	r0, @panel_meter_agc_popup_timer:24
	mov.b	#0xff, r0l
	mov.b	r0l, @sm_ram_toast_entry:24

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
	; Never fire Shift MULTI in write/LED test mode
	mov.b	@panel_special_mode_flags:24, r0l
	and.b	#0x80, r0l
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
	bra	.Lto_done:16

.Lto_menu:
	; Stock formats a 15-byte value. Stage it at the start of the 28-byte
	; slot, not at +14 where it could overrun into the next overlay.
	mov.b	#14, r1l
	mov.b	#0x20, r0h
.Lto_fill:
	mov.b	r0h, @er3+
	dec.b	r1l
	bne	.Lto_fill:16
	mov.l	@er7, er3
	stm.l	er4-er6, @-er7
	mov.b	@sm_ram_toast_entry:24, r0l
	jsr	@menu_item_format_value:24
	ldm.l	@er7+, er4-er6

	; Copy the visible value to line 2 before replacing each byte on
	; line 1 with the title (35-byte label record, title starts at +15).
	mov.b	@sm_ram_toast_entry:24, r0l
	mov.b	#35, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#menu_labels+15, er0
	mov.l	@er7, er2
	mov.l	er2, er3
	add.l	#14, er3
	mov.b	#14, r1l
.Lto_copy:
	mov.b	@er2, r1h
	mov.b	r1h, @er3+
	mov.b	@er0+, r1h
	mov.b	r1h, @er2+
	dec.b	r1l
	bne	.Lto_copy:8
	bset	#0, @status_overlay_flags:24	; enable the center box on PANEL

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
	mov.b	@sm_ram_shift:24, r0l	; Shift MULTI ([F] + turn MULTI)
	cmp.b	#0xa5, r0l
	bne	.Lfp_kind:8
	bsr	resolve_tx_pwr:16
	bra	.Lfp_menu:16
.Lfp_kind:
	cmp.b	#0x9a, r0l
	bls	.Lfp_menu:16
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
