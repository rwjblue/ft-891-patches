; FT-891 PANEL 01-01: Dual TX Meter Page-4 renderer (patches/dual-tx-meter).
;
; Addresses #5 and #346. Hooked at 0x0024c6 (jsr draw_sub_display_area inside
; draw_operating_screen). Completely disjoint from fventuri/891flash voltmeter
; (0x005a72 lcd_flush hook, 0x0C640 cave, Page 0 x=140..159).
;
; Behavior:
;   - When op_tx_meter2_mode (0xff2a03) bit 7 is 0 (RX, alignment, or stock
;     MAIN without dual-tx-meter) or scale >= 5, tail-jumps to stock
;     draw_sub_display_area (100% stock sub-VFO / Clarifier / memory tag /
;     full 15-char CW decode ticker on RX).
;   - When active on TX, draws a 7-px-tall secondary meter on Page 4
;     (0xff2776, y=32..38, leaving bit 7 / y=39 blank above Page 5 soft keys):
;       * x=21..39  : stock 19x7 PO/ALC/SWR/COMP/ID badge via
;                     meter_badge_desc_ptrs (0x01d10), load_sprite_descriptor
;                     (0x005084), and blit_sprite_7px (0x0058e2).
;       * x=40      : 1-px blank gap.
;       * If op_cw_decode_flags (0xff2a07, payload byte 172) bit 0 == 0:
;           - x=41..138 : 98-column framed bar graph (1-px left/right 0x7f
;                         borders, 96 inner columns scaled via
;                         round(val * 96 / 256) with SWR 1-column minimum
;                         floor, 3-px interior fill 0x5d, empty rails 0x41,
;                         quarter-scale ticks 0x63 at 24/48/72).
;       * If op_cw_decode_flags (0xff2a07, payload byte 172) bit 0 == 1
;         (cw-decode 1.1+ active CW sub-line coexistence — Page-4 split):
;           - x=41..74  : 34-column compact framed bar graph (1-px left/right
;                         0x7f borders, 32 inner columns scaled via
;                         round(val * 32 / 256) with SWR 1-column minimum
;                         floor, ticks 0x63 at 8/16/24).
;           - x=75..76  : 2-px blank gap.
;           - x=77..136 : last 10 characters of op_sub_text_line
;                         (0xff2984 + 5 = 0xff2989) rendered with PANEL's
;                         small_6px font (load_text_descriptor 0x005062 +
;                         render_text_small_6px 0x005814) at y=33..37
;                         (bit_offset=1, 6-px pitch x 10 chars = 60 px).
;   - Preserves er4..er6; never touches x=0..20, x=40, x=139..159, or Page 5.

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

	; Select full-width (96 inner cols, ticks 24/48/72) vs CW-split (32 inner
	; cols, ticks 8/16/24) based on payload byte 172 bit 0 (op_cw_decode_flags).
	mov.b	#96, r3l		; inner bar width (96 full, 32 split)
	mov.b	#24, r4l		; 1/4 tick
	mov.b	#48, r4h		; 2/4 tick
	mov.b	#72, r5l		; 3/4 tick
	mov.b	@op_cw_decode_flags:24, r0l
	btst	#0, r0l
	beq	.Ldtm_scale:8
	mov.b	#32, r3l
	mov.b	#8, r4l
	mov.b	#16, r4h
	mov.b	#24, r5l

.Ldtm_scale:
	; Scale op_tx_meter2_value (0..255) -> 0..r3l inner cols: round(val * width / 256)
	sub.w	r0, r0
	mov.b	@op_tx_meter2_value:24, r0l
	mulxu.b	r3l, r0			; r0h = floor(val*width/256), r0l = frac
	cmp.b	#0x80, r0l
	bcs	.Ldtm_no_round:8
	inc.b	r0h

.Ldtm_no_round:
	cmp.b	#0, r0h
	bne	.Ldtm_clamp:8
	mov.b	@op_tx_meter2_mode:24, r1l
	and.b	#0x07, r1l
	cmp.b	#2, r1l			; SWR minimum 1-column indicator
	bne	.Ldtm_draw_bar:8
	mov.b	#1, r0h
	bra	.Ldtm_draw_bar:8

.Ldtm_clamp:
	cmp.b	r3l, r0h
	bls	.Ldtm_draw_bar:8
	mov.b	r3l, r0h

.Ldtm_draw_bar:
	mov.l	#lcd_page4_base + 41, er2
	mov.b	#0x7f, r1l		; left border at x=41
	mov.b	r1l, @er2+

	sub.b	r1h, r1h		; inner column index 0..(r3l-1)
.Ldtm_col_loop:
	cmp.b	r0h, r1h
	bcs	.Ldtm_col_fill:8

	mov.b	#0x41, r1l		; top + bottom frame rails
	cmp.b	r4l, r1h
	beq	.Ldtm_col_tick:8
	cmp.b	r4h, r1h
	beq	.Ldtm_col_tick:8
	cmp.b	r5l, r1h
	bne	.Ldtm_col_store:8

.Ldtm_col_tick:
	mov.b	#0x63, r1l		; quarter-scale tick notch on rails
	bra	.Ldtm_col_store:8

.Ldtm_col_fill:
	mov.b	#0x5d, r1l		; framed 3-px active bar (bits 0, 2..4, 6)

.Ldtm_col_store:
	mov.b	r1l, @er2+
	inc.b	r1h
	cmp.b	r3l, r1h
	bne	.Ldtm_col_loop:8

	mov.b	#0x7f, r1l		; right border at x=138 (full) or x=74 (split)
	mov.b	r1l, @er2

	; In CW-split mode (r3l == 32), draw last 10 chars of op_sub_text_line
	; in small_6px at x=77..136, y=33..37 (2-px blank gap at x=75..76).
	cmp.b	#32, r3l
	bne	.Ldtm_done:8
	mov.l	#dtm_cw_text_desc, er5
	jsr	@load_text_descriptor:24
	jsr	@render_text_small_6px:24

.Ldtm_done:
	mov.l	@er7+, er6
	mov.l	@er7+, er5
	mov.l	@er7+, er4
	rts

.Ldtm_panel_stock:
	jmp	@draw_sub_display_area:24

	.section .rodata
	.align 2
dtm_cw_text_desc:
	.byte	77			; text_horizontal_origin = 77 (x=77..136)
	.byte	1			; render_bit_offset = 1 (y=33..37, 5 px tall)
	.long	lcd_page4_base		; Page 4 framebuffer (0xff2776)
	.long	op_sub_text_line + 5	; Last 10 chars of 15-char CW buffer (0xff2989)
	.byte	10			; render_char_count = 10
