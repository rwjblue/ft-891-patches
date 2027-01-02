; Brief [F] hold (~0.5 s, key_hold_timer <= 100) audio cue and backward F-LIST
; page stepping for patches/function-pages (Issue #332).
; Placed separately from entry.s to preserve room at 0x49a00 for acceptance
; fixtures and keep all existing entry.s hot paths compact.
	.h8300sx
	.text
	.align 2
	.global _fp_tick_f_cue, _fp_is_brief_f, _fp_step_prev_page

_fp_tick_f_cue:
	mov.b @fp_active:24, r1l
	cmp.b #1, r1l
	bhi .Lfc_clr
	mov.b @fp_feedback:24, r1l
	cmp.b #1, r1l
	beq .Lfc_clr
	mov.b @key_dispatch_state:24, r1l
	cmp.b #1, r1l
	bne .Lfc_clr
	mov.b @active_key_code:24, r1l
	cmp.b #1, r1l
	bne .Lfc_clr
	btst #0, @key_flags:24
	bne .Lfc_clr
	jsr @_fp_grid_rx:24
	beq .Lfc_clr
	mov.b @key_hold_timer:24, r1l
	beq .Lfc_clr
	cmp.b #100, r1l
	bhi .Lfc_clr
	mov.b @fp_f_cue:24, r1l
	bne .Lfc_ret
	mov.b #1, r1l
	mov.b r1l, @fp_f_cue:24
	stm.l er0-er3, @-er7
	jsr @beep_key_click:24
	ldm.l @er7+, er0-er3
.Lfc_ret:
	rts
.Lfc_clr:
	sub.b r1l, r1l
	mov.b r1l, @fp_f_cue:24
	rts

; Input: r1l = prior fp_f_cue. Returns r1l = 1 (Z clear) when brief-hold
; threshold (~0.5 s: prior cue or 1 <= key_hold_timer <= 100) was reached,
; and preserves r0h = prior fp_f_cue for _fp_step_prev_page's cue-beep guard.
_fp_is_brief_f:
	mov.b r1l, r0h
	mov.b r1l, r1l
	bne .Lbf_yes
	mov.b @key_hold_timer:24, r1l
	beq .Lbf_no
	cmp.b #100, r1l
	bhi .Lbf_no
.Lbf_yes:
	mov.b #1, r1l
	rts
.Lbf_no:
	sub.b r1l, r1l
	rts

; Return highest enabled stock F-LIST page in r0l (5..2) per 05-10..05-12.
last_enabled_stock_page:
	mov.b @menu_fm_rec_atas_flags:24, r1l
	mov.b #5, r0l
	btst #5, r1l               ; 05-12 ATAS SETTING
	bne .Llesp_done
	dec.b r0l                  ; 4
	btst #6, r1l               ; 05-11 REC SETTING
	bne .Llesp_done
	dec.b r0l                  ; 3
	btst #7, r1l               ; 05-10 FM SETTING
	bne .Llesp_done
	dec.b r0l                  ; 2 (CW SETTING)
.Llesp_done:
	rts

; Step backward one enabled F-LIST page across stock pages and MODS (1/2, 2/2).
; Input: r0h = prior fp_f_cue (if 0, play the cue click once now).
; Preserves er4..er6.
_fp_step_prev_page:
	mov.b r0h, r0h
	bne .Lsp_cued
	stm.l er0-er3, @-er7
	jsr @beep_key_click:24
	ldm.l @er7+, er0-er3
.Lsp_cued:
	mov.b @popup:24, r1l
	and.b #0x9f, r1l
	mov.b r1l, @popup:24
	sub.w r1, r1
	mov.w r1, @fp_press:24     ; clear fp_press and fp_feedback
	mov.b @fp_active:24, r1l
	beq .Lsp_from_stock
	; Currently on MODS root: if 2-page MODS and on page 2, step back to page 1.
	mov.b @fp_count:24, r1l
	cmp.b #7, r1l
	blo .Lsp_leave_mods
	mov.b @fp_cursor:24, r1l
	cmp.b #6, r1l
	blo .Lsp_leave_mods
	sub.b r1l, r1l
	mov.b r1l, @fp_cursor:24
	rts
.Lsp_leave_mods:
	sub.b r1l, r1l
	mov.b r1l, @fp_active:24
	bsr last_enabled_stock_page:16
	bra .Lsp_save_stock:16
.Lsp_from_stock:
	mov.b @stock_page:24, r0l
	bne .Lsp_dec_stock:16
	; Wrapping backward from FUNCTION-1 (0): enter MODS if tools are installed.
	bsr last_enabled_stock_page:16
	mov.b @fp_count:24, r1l
	beq .Lsp_save_stock:16
	mov.b r0l, @stock_page:24  ; RAM only so forward F tap wraps back to 0
	mov.b #1, r1l
	mov.b r1l, @fp_active:24
	mov.b @fp_count:24, r1h
	cmp.b #7, r1h
	blo .Lsp_clamp_cursor
	mov.b @fp_cursor:24, r1l
	cmp.b #6, r1l
	blo .Lsp_set_p2
	cmp.b r1h, r1l
	blo .Lsp_done
.Lsp_set_p2:
	mov.b #6, r1l
	mov.b r1l, @fp_cursor:24
.Lsp_done:
	rts
.Lsp_clamp_cursor:
	mov.b @fp_cursor:24, r1l
	cmp.b r1h, r1l
	blo .Lsp_done
	sub.b r1l, r1l
	mov.b r1l, @fp_cursor:24
	rts
.Lsp_dec_stock:
	cmp.b #6, r0l
	blo .Lsp_dec_loop
	mov.b #6, r0l
.Lsp_dec_loop:
	dec.b r0l
	cmp.b #3, r0l
	blo .Lsp_save_stock
	mov.b @menu_fm_rec_atas_flags:24, r1l
	cmp.b #5, r0l
	bne .Lsp_chk4
	btst #5, r1l
	bne .Lsp_save_stock
	bra .Lsp_dec_loop
.Lsp_chk4:
	cmp.b #4, r0l
	bne .Lsp_chk3
	btst #6, r1l
	bne .Lsp_save_stock
	bra .Lsp_dec_loop
.Lsp_chk3:
	btst #7, r1l
	beq .Lsp_dec_loop
.Lsp_save_stock:
	mov.b r0l, @stock_page:24
	mov.w #0x0171, r1
	jmp @fram_write_byte:24
