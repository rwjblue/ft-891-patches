; FT-891 MAIN 01-10: Shift MULTI preview & [F]+push MULTI recall for non-rotary
; bindings (MODS pages/tools via FPA1, non-adjustable F-LIST functions, stock
; browse-only Menu 17-01..18-03, and read-only Menu Bus 19-xx items).
; Placed right after fk-multi.s (0x46a00..0x46a0b) in the 0x46a00..0x46bfb gap.
	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/menu_recall.inc"
	.section .text
	.align 2

	.global sm_chord_recall_rx

; Recall non-rotary Shift MULTI bindings on [F] + push MULTI on normal RX.
; Rotary-adjustable bindings return 0 (handled by [F] + turn MULTI).
; Preserves er4..er6. Output: r0l = 1 (consumed) or 0 (pass).
sm_chord_recall_rx:
	stm.l	er4-er6, @-er7
	bsr	sm_recall_body:8
	ldm.l	@er7+, er4-er6
	rts

sm_recall_body:
	mov.b	@wait_display_flags:24, r0l
	btst	#7, r0l
	bne	.Lsr_pass:16
	jsr	@on_base_rx_screen:24
	beq	.Lsr_pass:16
	mov.b	@panel_popup_screen_flags:24, r0l
	and.b	#0xf0, r0l
	bne	.Lsr_pass:16
	mov.b	@tuner_active_flags:24, r0l
	and.b	#0x02, r0l
	bne	.Lsr_pass:16

	jsr	@ensure_loaded:24
	mov.b	@sm_ram_buf:24, r0l
	cmp.b	#0x42, r0l		; 'B' (Menu Bus 19-xx)
	beq	.Lsr_mb:16

	mov.b	@sm_ram_shift:24, r4l
	cmp.b	#0x9a, r4l		; editable stock Menu (rotary)
	bls	.Lsr_pass:16
	cmp.b	#0x9e, r4l		; stock Menu 17-01..18-03 (browse-only)
	bls	.Lsr_menu_browse:16
	cmp.b	#0xa5, r4l		; TOOL:PWR (rotary)
	beq	.Lsr_pass:16
	cmp.b	#0xa0, r4l
	blo	.Lsr_pass:16
	cmp.b	#0xbf, r4l		; MODS action (0xa0..0xbf, non-PWR)
	bls	.Lsr_mods:16
	cmp.b	#0xc0, r4l
	blo	.Lsr_pass:16
	cmp.b	#0xea, r4l		; F-LIST function
	bhi	.Lsr_pass:16

	; Non-adjustable F-LIST function: pass rotary ones, reject momentary, else run.
	add.b	#0x40, r4l		; fid = entry - 0xc0
	mov.b	r4l, r0l
	jsr	@is_stock_adjustable:24
	bne	.Lsr_pass:16
	mov.b	r4l, r0l
	jsr	@is_bindable_flist:24
	beq	.Lsr_error:16

	mov.b	r4l, @active_function_id:24
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#3, r0l
	beq	.Lsr_fl_clr:8
	jsr	@close_aux_popup:24
.Lsr_fl_clr:
	sub.w	r0, r0
	mov.w	r0, @panel_aux_popup_timer:24
	mov.w	r0, @softkey_focus_timer:24
	bclr	#1, @cw_edit_and_list_flags:24
	bclr	#0, @key_event_flags:24

	bset	#7, @panel_popup_screen_flags:24
	mov.w	r4, @-er7		; stock dispatch may clobber er4..er6
	mov.b	r4l, r0l
	jsr	@function_press_dispatch:24
	mov.w	@er7+, r4
	bclr	#7, @panel_popup_screen_flags:24

	btst	#0, @key_event_flags:24
	bne	.Lsr_fl_toast:8
	mov.w	r4, @-er7
	mov.b	r4l, r0l
	jsr	@function_short_release_dispatch:24
	mov.w	@er7+, r4
.Lsr_fl_toast:
	mov.w	@softkey_focus_timer:24, r0
	bne	.Lsr_fl_focus:8
	mov.w	@panel_aux_popup_timer:24, r0
	beq	.Lsr_consume:16
.Lsr_fl_focus:
	mov.b	r4l, @softkey_temp_func_id:24
	bset	#1, @cw_edit_and_list_flags:24
	bra	.Lsr_consume:16

.Lsr_mb:
	jsr	@sm_has_mbh1:24
	beq	.Lsr_error:16
	mov.b	@sm_ram_shift:24, r0l
	jsr	@mb_api_slot_to_live:24	; er0 = desc, r1l = live_index
	mov.l	er0, er0
	beq	.Lsr_error:16
	mov.b	@(MB_OFF_KIND_FLAGS:16, er0), r0l
	btst	#4, r0l			; MB_FLAG_READ_ONLY?
	beq	.Lsr_pass:16		; editable -> use [F]+turn MULTI
	mov.b	r1l, r4l
.Lsr_menu_browse:
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#3, r0l
	beq	.Lsr_mb_open:8
	jsr	@close_aux_popup:24
.Lsr_mb_open:
	mov.b	r4l, r0l
	MENU_RECALL_OPEN_BROWSE
	jsr	@beep_long_hold_confirm:24
	bra	.Lsr_consume:8

.Lsr_mods:
	mov.l	@fp_marker:24, er1
	cmp.l	#0x46504131, er1	; FPA1
	bne	.Lsr_error:8
	mov.b	@panel_popup_screen_flags:24, r0l
	btst	#3, r0l
	beq	.Lsr_mods_go:8
	jsr	@close_aux_popup:24
.Lsr_mods_go:
	mov.b	r4l, r0l
	mov.b	#1, r0h			; SHORTCUT
	jsr	@fp_action:24
	mov.l	er1, er1
	beq	.Lsr_error:8
	bra	.Lsr_consume:8

.Lsr_error:
	jsr	@beep_error_tone:24
.Lsr_consume:
	sub.b	r0l, r0l
	mov.b	r0l, @sm_f_state:24
	bset	#0, @key_event_flags:24
	mov.b	#1, r0l
	rts
.Lsr_pass:
	sub.b	r0l, r0l
	rts
