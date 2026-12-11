; FT-891 PANEL 01-01: Dual TX Meter Page-4 renderer (patches/dual-tx-meter).
;
; Addresses #5. Hooked at 0x0024c6 (jsr draw_sub_display_area inside
; draw_operating_screen). Completely disjoint from fventuri/891flash voltmeter
; (0x005a72 lcd_flush hook, 0x0C640 cave, Page 0 x=140..159).
;
; Behavior:
;   - When op_tx_meter2_mode (0xff2a03) bit 7 is 0 (RX, alignment, or stock
;     MAIN without dual-tx-meter) or scale >= 5, tail-jumps to stock
;     draw_sub_display_area (100% stock sub-VFO / Clarifier / memory tag).
;   - When active on TX, draws a 7-px-tall secondary meter on Page 4
;     (0xff2776, y=32..38, leaving bit 7 / y=39 blank above Page 5 soft keys):
;       * x=21..39  : stock 19x7 PO/ALC/SWR/COMP/ID badge via
;                     meter_badge_desc_ptrs (0x01d10), load_sprite_descriptor
;                     (0x005084), and blit_sprite_7px (0x0058e2).
;       * x=40      : 1-px blank gap.
;       * x=41..138 : 98-column framed bar graph (1-px left/right 0x7f borders,
;                     96 inner columns scaled via round(val * 96 / 256) with
;                     SWR 1-column minimum floor, 3-px interior fill 0x5d,
;                     empty rails 0x41, quarter-scale ticks 0x63 at 24/48/72).
;   - Preserves er4..er6; never touches x=0..20, x=40, x=139..159, or other pages.

	.h8300sx
	.section .text
	.align 2

	.global _dtm_panel_hook

_dtm_panel_hook:
	mov.b	@op_tx_meter2_mode:24, r0l
	btst	#7, r0l
	beq	.Ldtm_panel_stock:16
	and.b	#0x07, r0l
	cmp.b	#5, r0l
	bcc	.Ldtm_panel_stock:16

	mov.l	er4, @-er7
	mov.l	er5, @-er7
	mov.l	er6, @-er7

	; Blit stock 19x7 meter badge to Page 4 x=21..39 (y=32..38)
	sub.l	er3, er3
	mov.b	r0l, r3l
	shll.b	#2, r3l
	add.l	#meter_badge_desc_ptrs, er3
	mov.l	@er3, er5
	jsr	@load_sprite_descriptor:24
	mov.l	#lcd_page4_base, er2
	jsr	@blit_sprite_7px:24

	; Scale op_tx_meter2_value (0..255) -> 0..96 inner columns: round(val * 96 / 256)
	sub.w	r0, r0
	mov.b	@op_tx_meter2_value:24, r0l
	mov.b	#96, r1l
	mulxu.b	r1l, r0			; r0h = floor(val*96/256), r0l = frac
	cmp.b	#0x80, r0l
	bcs	.Ldtm_no_round:16
	inc.b	r0h

.Ldtm_no_round:
	cmp.b	#0, r0h
	bne	.Ldtm_clamp:16
	mov.b	@op_tx_meter2_mode:24, r1l
	and.b	#0x07, r1l
	cmp.b	#2, r1l			; SWR minimum 1-column indicator
	bne	.Ldtm_draw_bar:16
	mov.b	#1, r0h
	bra	.Ldtm_draw_bar:16

.Ldtm_clamp:
	cmp.b	#96, r0h
	bls	.Ldtm_draw_bar:16
	mov.b	#96, r0h

.Ldtm_draw_bar:
	mov.l	#lcd_page4_base + 41, er2
	mov.b	#0x7f, r1l		; left border at x=41
	mov.b	r1l, @er2+

	sub.b	r1h, r1h		; inner column index 0..95 (x=42..137)
.Ldtm_col_loop:
	cmp.b	r0h, r1h
	bcs	.Ldtm_col_fill:16

	mov.b	#0x41, r1l		; top + bottom frame rails
	cmp.b	#24, r1h
	beq	.Ldtm_col_tick:16
	cmp.b	#48, r1h
	beq	.Ldtm_col_tick:16
	cmp.b	#72, r1h
	bne	.Ldtm_col_store:16

.Ldtm_col_tick:
	mov.b	#0x63, r1l		; quarter-scale tick notch on rails
	bra	.Ldtm_col_store:16

.Ldtm_col_fill:
	mov.b	#0x5d, r1l		; framed 3-px active bar (bits 0, 2..4, 6)

.Ldtm_col_store:
	mov.b	r1l, @er2+
	inc.b	r1h
	cmp.b	#96, r1h
	bne	.Ldtm_col_loop:16

	mov.b	#0x7f, r1l		; right border at x=138
	mov.b	r1l, @er2

	mov.l	@er7+, er6
	mov.l	@er7+, er5
	mov.l	@er7+, er4
	rts

.Ldtm_panel_stock:
	jmp	@draw_sub_display_area:24
