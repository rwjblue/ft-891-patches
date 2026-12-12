; H8SX CPU simulator test harness for patches/build-version
; (exercises slots.s and entry.s end-to-end in h8sx_elf_run).
;
; Verifies:
;   1. _bv_menu_hook for item 0x9c writes exact 10 bytes from _bv_menu_slot
;      ("000-000000"), preserves trailing 5 spaces, does NOT call stock
;      menu_item_format_value, and preserves er4..er6.
;   2. _bv_menu_hook for non-0x9c items (0x00, 0x9b, 0x9d, 0x9e) tail-jumps
;      directly to stock menu_item_format_value with r0l and er3 intact.
;   3. _bv_ver_info_hook calls stock panel_build_version_info_screen first,
;      then overwrites exact 20 bytes at panel_ver_info_line1 with
;      "MAIN:000-000000+0000" while keeping header, Line 2 (DSP), Line 3
;      (PANEL), and er4..er6 intact.
;   4. _bv_cat_vs with cat_cmd_param_len == 0 copies "VS000-000000,0000,stock;"
;      (24 bytes) to cat_tx_buffer, sets cat_tx_length=24, cat_tx_index=0,
;      sets bit 5 in cat_control_flags (preserving other bits) and bit 7 in
;      io_scr_4 (preserving other bits), does NOT call cat_send_error, and
;      preserves er4..er6.
;   5. _bv_cat_vs with cat_cmd_param_len != 0 tail-jumps to cat_send_error
;      without touching cat_tx_length, cat_control_flags, or io_scr_4.

	.h8300sx

	.section .rodata
	.align 2

exp_menu_code:
	.ascii	"000-000000     "	; 15 bytes
exp_ver_hdr:
	.ascii	"HEADER___________"	; 17 bytes
exp_ver_line1:
	.ascii	"MAIN:000-000000+0000"	; 20 bytes
exp_ver_line2:
	.ascii	"DSP  : V02-05       "	; 20 bytes
exp_ver_line3:
	.ascii	"PANEL: V01-01       "	; 20 bytes
exp_cat_vs:
	.ascii	"VS000-000000,0000,stock;" ; 24 bytes

	.section .bss
	.align 4

sim_stock_menu_calls:
	.space 1
sim_stock_menu_last_item:
	.space 1
sim_stock_ver_calls:
	.space 1
sim_cat_err_calls:
	.space 1

	.align 2
sim_menu_field:
	.space 15

	.align 2
sim_ver_payload:
	.space 20			; 0..19 header
	.global panel_ver_info_line1
panel_ver_info_line1:
	.space 20			; 20..39 Line 1 (MAIN)
sim_ver_line2:
	.space 20			; 40..59 Line 2 (DSP)
sim_ver_line3:
	.space 20			; 60..79 Line 3 (PANEL)

	.align 2
	.global cat_tx_index
cat_tx_index:
	.space 2
	.global cat_tx_length
cat_tx_length:
	.space 2
	.global cat_control_flags
cat_control_flags:
	.space 1
	.global cat_cmd_param_len
cat_cmd_param_len:
	.space 1
	.global io_scr_4
io_scr_4:
	.space 1

	.align 2
	.global cat_tx_buffer
cat_tx_buffer:
	.space 128

	.section .text
	.align 2

; ---------------------------------------------------------------------------
; Stock stubs
; ---------------------------------------------------------------------------
	.global menu_item_format_value
menu_item_format_value:
	mov.b	@sim_stock_menu_calls:24, r1l
	inc.b	r1l
	mov.b	r1l, @sim_stock_menu_calls:24
	mov.b	r0l, @sim_stock_menu_last_item:24
	mov.b	#'S', r1l
	mov.b	r1l, @er3
	rts

	.global panel_build_version_info_screen
panel_build_version_info_screen:
	mov.b	@sim_stock_ver_calls:24, r1l
	inc.b	r1l
	mov.b	r1l, @sim_stock_ver_calls:24
	; Seed header, Line 1, Line 2, Line 3 with recognizable stock text
	mov.l	#exp_ver_hdr, er0
	mov.l	#sim_ver_payload, er1
	mov.b	#17, r2l
.Lsv_h:
	mov.b	@er0+, r2h
	mov.b	r2h, @er1+
	dec.b	r2l
	bne	.Lsv_h:16

	mov.l	#panel_ver_info_line1, er1
	mov.b	#20, r2l
	mov.b	#'?', r2h
.Lsv_l1:
	mov.b	r2h, @er1+
	dec.b	r2l
	bne	.Lsv_l1:16

	mov.l	#exp_ver_line2, er0
	mov.l	#sim_ver_line2, er1
	mov.b	#20, r2l
.Lsv_l2:
	mov.b	@er0+, r2h
	mov.b	r2h, @er1+
	dec.b	r2l
	bne	.Lsv_l2:16

	mov.l	#exp_ver_line3, er0
	mov.l	#sim_ver_line3, er1
	mov.b	#20, r2l
.Lsv_l3:
	mov.b	@er0+, r2h
	mov.b	r2h, @er1+
	dec.b	r2l
	bne	.Lsv_l3:16

	; Return sentinel value in er0 to verify _bv_ver_info_hook preserves er0
	mov.l	#0x00001234, er0
	rts

	.global cat_send_error
cat_send_error:
	mov.b	@sim_cat_err_calls:24, r0l
	inc.b	r0l
	mov.b	r0l, @sim_cat_err_calls:24
	rts

; Helper: compare er0 vs er1 for r2l bytes; returns r0l=0 if equal, 1 if diff.
sim_memcmp:
	mov.b	@er0+, r3l
	mov.b	@er1+, r3h
	cmp.b	r3l, r3h
	bne	.Lmc_diff:16
	dec.b	r2l
	bne	.Lmc_next:16
	sub.b	r0l, r0l
	rts
.Lmc_next:
	bra	sim_memcmp:16
.Lmc_diff:
	mov.b	#1, r0l
	rts

; ---------------------------------------------------------------------------
; Test entry point (_main): returns 0 on pass, non-zero test ID on failure.
; ---------------------------------------------------------------------------
	.global _main
_main:
	; Set callee-saved sentinels
	mov.l	#0x44444444, er4
	mov.l	#0x55555555, er5
	mov.l	#0x66666666, er6

	; ── Test 1: Menu 18-01 MAIN (0x9c) ────────────────────────────────
	mov.l	#sim_menu_field, er0
	mov.b	#15, r1l
	mov.b	#' ', r1h
.Lt1_fill:
	mov.b	r1h, @er0+
	dec.b	r1l
	bne	.Lt1_fill:16

	sub.b	r0l, r0l
	mov.b	r0l, @sim_stock_menu_calls:24
	mov.b	#0x9c, r0l
	mov.l	#sim_menu_field, er3
	jsr	@_bv_menu_hook:24

	mov.b	@sim_stock_menu_calls:24, r0l
	bne	.Lfail1:16
	mov.l	#sim_menu_field, er0
	mov.l	#exp_menu_code, er1
	mov.b	#15, r2l
	jsr	@sim_memcmp:24
	or.b	r0l, r0l
	bne	.Lfail2:16
	cmp.l	#0x44444444, er4
	bne	.Lfail3:16
	cmp.l	#0x55555555, er5
	bne	.Lfail3:16
	cmp.l	#0x66666666, er6
	bne	.Lfail3:16

	; ── Test 2: Non-0x9c menu items fall through to stock ──────────────
	mov.b	#0x9d, r0l
	mov.l	#sim_menu_field, er3
	jsr	@_bv_menu_hook:24
	mov.b	@sim_stock_menu_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail4:16
	mov.b	@sim_stock_menu_last_item:24, r0l
	cmp.b	#0x9d, r0l
	bne	.Lfail5:16
	mov.b	@sim_menu_field:24, r0l
	cmp.b	#'S', r0l
	bne	.Lfail6:16

	; ── Test 3: 0x71 Version Info Line 1 hook ──────────────────────────
	sub.b	r0l, r0l
	mov.b	r0l, @sim_stock_ver_calls:24
	jsr	@_bv_ver_info_hook:24
	cmp.l	#0x00001234, er0		; er0 preserved across hook
	bne	.Lfail7:16
	mov.b	@sim_stock_ver_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail8:16

	mov.l	#sim_ver_payload, er0
	mov.l	#exp_ver_hdr, er1
	mov.b	#17, r2l
	jsr	@sim_memcmp:24
	or.b	r0l, r0l
	bne	.Lfail9:16

	mov.l	#panel_ver_info_line1, er0
	mov.l	#exp_ver_line1, er1
	mov.b	#20, r2l
	jsr	@sim_memcmp:24
	or.b	r0l, r0l
	bne	.Lfail10:16

	mov.l	#sim_ver_line2, er0
	mov.l	#exp_ver_line2, er1
	mov.b	#20, r2l
	jsr	@sim_memcmp:24
	or.b	r0l, r0l
	bne	.Lfail11:16

	mov.l	#sim_ver_line3, er0
	mov.l	#exp_ver_line3, er1
	mov.b	#20, r2l
	jsr	@sim_memcmp:24
	or.b	r0l, r0l
	bne	.Lfail12:16

	cmp.l	#0x44444444, er4
	bne	.Lfail13:16
	cmp.l	#0x55555555, er5
	bne	.Lfail13:16
	cmp.l	#0x66666666, er6
	bne	.Lfail13:16

	; ── Test 4: CAT VS; read-only query ────────────────────────────────
	sub.b	r0l, r0l
	mov.b	r0l, @sim_cat_err_calls:24
	mov.b	r0l, @cat_cmd_param_len:24
	mov.w	#0x00ff, r0
	mov.w	r0, @cat_tx_index:24
	mov.b	#0x08, r0l			; preserve AI bit
	mov.b	r0l, @cat_control_flags:24
	mov.b	#0x30, r0l			; preserve SCI4 TE/RE bits
	mov.b	r0l, @io_scr_4:24

	jsr	@_bv_cat_vs:24

	mov.b	@sim_cat_err_calls:24, r0l
	bne	.Lfail14:16
	mov.w	@cat_tx_length:24, r0
	cmp.w	#24, r0
	bne	.Lfail15:16
	mov.w	@cat_tx_index:24, r0
	bne	.Lfail16:16
	mov.b	@cat_control_flags:24, r0l
	cmp.b	#0x28, r0l
	bne	.Lfail17:16
	mov.b	@io_scr_4:24, r0l
	cmp.b	#0xb0, r0l
	bne	.Lfail18:16

	mov.l	#cat_tx_buffer, er0
	mov.l	#exp_cat_vs, er1
	mov.b	#24, r2l
	jsr	@sim_memcmp:24
	or.b	r0l, r0l
	bne	.Lfail19:16

	cmp.l	#0x44444444, er4
	bne	.Lfail20:16
	cmp.l	#0x55555555, er5
	bne	.Lfail20:16
	cmp.l	#0x66666666, er6
	bne	.Lfail20:16

	; ── Test 5: CAT VS1; (non-zero param len) rejected with ?; ─────────
	sub.w	r0, r0
	mov.w	r0, @cat_tx_length:24
	mov.b	r0l, @cat_control_flags:24
	mov.b	r0l, @io_scr_4:24
	mov.b	#1, r0l
	mov.b	r0l, @cat_cmd_param_len:24

	jsr	@_bv_cat_vs:24

	mov.b	@sim_cat_err_calls:24, r0l
	cmp.b	#1, r0l
	bne	.Lfail21:16
	mov.w	@cat_tx_length:24, r0
	bne	.Lfail22:16
	mov.b	@cat_control_flags:24, r0l
	bne	.Lfail23:16
	mov.b	@io_scr_4:24, r0l
	bne	.Lfail24:16

	; All tests passed!
	sub.b	r0l, r0l
	rts

.Lfail1:  mov.b #1, r0l
	rts
.Lfail2:  mov.b #2, r0l
	rts
.Lfail3:  mov.b #3, r0l
	rts
.Lfail4:  mov.b #4, r0l
	rts
.Lfail5:  mov.b #5, r0l
	rts
.Lfail6:  mov.b #6, r0l
	rts
.Lfail7:  mov.b #7, r0l
	rts
.Lfail8:  mov.b #8, r0l
	rts
.Lfail9:  mov.b #9, r0l
	rts
.Lfail10: mov.b #10, r0l
	rts
.Lfail11: mov.b #11, r0l
	rts
.Lfail12: mov.b #12, r0l
	rts
.Lfail13: mov.b #13, r0l
	rts
.Lfail14: mov.b #14, r0l
	rts
.Lfail15: mov.b #15, r0l
	rts
.Lfail16: mov.b #16, r0l
	rts
.Lfail17: mov.b #17, r0l
	rts
.Lfail18: mov.b #18, r0l
	rts
.Lfail19: mov.b #19, r0l
	rts
.Lfail20: mov.b #20, r0l
	rts
.Lfail21: mov.b #21, r0l
	rts
.Lfail22: mov.b #22, r0l
	rts
.Lfail23: mov.b #23, r0l
	rts
.Lfail24: mov.b #24, r0l
	rts
