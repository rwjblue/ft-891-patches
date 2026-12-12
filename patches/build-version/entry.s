; FT-891 MAIN 01-10: Build Version Identity & CAT VS; hooks (patches/build-version).
;
; Clean-room MIT implementation. Zero scratch RAM, zero FRAM, zero collision
; with fventuri/891flash (including scope's CAT hook at 0x192da) or other
; experimental patches.
;
; Three read-only entry points:
;   1. _bv_menu_hook     (0x0253a2 jsr menu_item_format_value):
;      For Menu 18-01 MAIN (r0l == 0x9c), writes the 10-char build code from
;      _bv_menu_slot (0x43000) into er3[0..9] (already space-padded to 15 B by
;      panel_build_menu_screen). All other 158 menu items tail-jump directly to
;      stock menu_item_format_value.
;   2. _bv_ver_info_hook (0x02246a jsr panel_build_version_info_screen):
;      Runs stock panel_build_version_info_screen, then overwrites Line 1
;      (panel_ver_info_line1 = 0xff255f..0xff2572, 20 bytes) with
;      _bv_ver_line1_slot ("MAIN:" + 15-char DDD-MMMMMM+SSSS). Header, Line 2
;      (DSP), and Line 3 (PANEL) remain 100% stock.
;   3. _bv_cat_vs        (cat_handler_table[111] @ 0x019570, replacing unused VS
;      error stub):
;      Strictly read-only query. If cat_cmd_param_len != 0, tail-jumps to
;      cat_send_error (?;). Otherwise streams the NUL-terminated ASCII reply in
;      _bv_cat_vs_slot (up to 127 bytes) via cat_tx_buffer / SCI4 TXI4.

	.h8300sx
	.section .text
	.align 2

	.global _bv_menu_hook
	.global _bv_ver_info_hook
	.global _bv_cat_vs

; ---------------------------------------------------------------------------
; 1. Menu 18-01 MAIN value hook (0x0253a2)
;    Input:  r0l = menu item index (0x00..0x9e)
;            er3 = pointer to 15-byte space-padded value slot in 0x40 buffer
;    Preserves er0..er6 on the 0x9c path; tail-jumps stock for all other items.
; ---------------------------------------------------------------------------
_bv_menu_hook:
	cmp.b	#0x9c, r0l
	bne	.Lbv_menu_stock:16

	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er3, @-er7

	mov.l	#_bv_menu_slot, er0
	mov.b	#10, r1l
.Lbv_menu_loop:
	mov.b	@er0+, r1h
	mov.b	r1h, @er3+
	dec.b	r1l
	bne	.Lbv_menu_loop:16

	mov.l	@er7+, er3
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

.Lbv_menu_stock:
	jmp	@menu_item_format_value:24

; ---------------------------------------------------------------------------
; 2. 0x71 Version Info Line 1 hook (0x02246a)
;    Calls stock panel_build_version_info_screen, then overwrites 20-byte
;    Line 1 at panel_ver_info_line1 (0xff255f..0xff2572).
;    Preserves all registers returned by stock panel_build_version_info_screen.
; ---------------------------------------------------------------------------
_bv_ver_info_hook:
	jsr	@panel_build_version_info_screen:24

	mov.l	er0, @-er7
	mov.l	er1, @-er7
	mov.l	er2, @-er7

	mov.l	#_bv_ver_line1_slot, er0
	mov.l	#panel_ver_info_line1, er1
	mov.b	#20, r2l
.Lbv_ver_loop:
	mov.b	@er0+, r2h
	mov.b	r2h, @er1+
	dec.b	r2l
	bne	.Lbv_ver_loop:16

	mov.l	@er7+, er2
	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

; ---------------------------------------------------------------------------
; 3. Read-only CAT VS; handler (cat_handler_table[111] @ 0x019570)
;    Rejects any argument (cat_cmd_param_len != 0) or empty slot via
;    cat_send_error (?;). Preserves er4..er6.
; ---------------------------------------------------------------------------
_bv_cat_vs:
	mov.b	@cat_cmd_param_len:24, r0l
	bne	.Lbv_cat_err:16

	mov.l	#_bv_cat_vs_slot, er0
	mov.l	#cat_tx_buffer, er1
	sub.w	r2, r2			; r2 = copied byte count (0..127)
.Lbv_cat_loop:
	cmp.w	#127, r2
	bcc	.Lbv_cat_done:16
	mov.b	@er0+, r3l
	beq	.Lbv_cat_done:16
	mov.b	r3l, @er1+
	inc.w	#1, r2
	bra	.Lbv_cat_loop:16

.Lbv_cat_done:
	mov.w	r2, r2
	beq	.Lbv_cat_err:16

	mov.w	r2, @cat_tx_length:24
	sub.w	r0, r0
	mov.w	r0, @cat_tx_index:24

	mov.b	@cat_control_flags:24, r0l
	or.b	#0x20, r0l		; bit 5 = CAT TX busy
	mov.b	r0l, @cat_control_flags:24

	mov.b	@io_scr_4:24, r0l
	or.b	#0x80, r0l		; bit 7 = SCI4 TIE (start TXI4 stream)
	mov.b	r0l, @io_scr_4:24
	rts

.Lbv_cat_err:
	jmp	@cat_send_error:24
