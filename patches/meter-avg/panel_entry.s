; FT-891 PANEL 01-01: Rolling Average Meter (Ghost Meter, patches/meter-avg).
;
; Original code (MIT). 0 B PANEL RAM.
; Wraps the three operating-screen meter draw call sites (not quick-list 0x72):
;   - 0x0024c2 (draw_operating_screen -> draw_meter_and_scale)
;   - 0x007f7c (tick_meter_decay -> draw_meter_bar_and_peak)
;   - 0x0080e8 (tick_meter_peak_hold -> draw_meter_bar_and_peak)
;
; Reads operating payload byte 171 (op_meter_avg at 0xff2a06):
;   0 or >99 => hidden; 1..99 => average position 0..98 columns.
; Draws a 2x3 px marker (XOR 0x38, y=27..29 centered inside the 0x7c bar) at
; columns [c0, c0+1] clamped inside [0, 97] (0xff26ff..0xff2760). Skips drawing
; if it would overlap or touch an active stock peak marker, or on any screen
; other than 0x20. Always runs BEFORE draw_screen_overlays so HI-SWR, WAIT,
; and popups/toasts take priority.

	.h8300sx
	.section .text
	.align 2

	.global _ma_panel_normal
	.global _ma_panel_decay
	.global _ma_panel_peak_exp

_ma_panel_normal:
	jsr	@draw_meter_and_scale:24
	bra	ma_panel_compose:8

_ma_panel_decay:
_ma_panel_peak_exp:
	jsr	@draw_meter_bar_and_peak:24

ma_panel_compose:
	stm.l	er0-er3, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7

	mov.b	@operating_message_tag:24, r0l
	cmp.b	#0x20, r0l
	bne	.Lmp_done:16

	mov.b	@op_meter_avg:24, r0l
	beq	.Lmp_done:16
	cmp.b	#99, r0l
	bhi	.Lmp_done:16

	; avg_cols = op_meter_avg - 1 (0..98)
	; c0 = (avg_cols >= 2) ? (avg_cols - 2) : 0, clamped to 0..96; c1 = c0 + 1
	dec.b	r0l
	cmp.b	#2, r0l
	blo	.Lmp_c0_zero:8
	add.b	#-2, r0l
	cmp.b	#96, r0l
	bls	.Lmp_c0_ok:8
	mov.b	#96, r0l
	bra	.Lmp_c0_ok:8
.Lmp_c0_zero:
	sub.b	r0l, r0l
.Lmp_c0_ok:
	mov.b	r0l, r2l		; r2l = c0 (0..96)
	mov.b	r0l, r2h
	inc.b	r2h			; r2h = c1 (1..97)

	; Check whether stock peak marker is active and would touch [c0, c1].
	btst	#2, @meter_and_bcd_flags:24	; peak draw suppressed during expiry clear
	bne	.Lmp_draw:16
	mov.b	@op_meter_mode:24, r0l
	and.b	#0xc0, r0l			; 02-05 PEAK HOLD enabled?
	beq	.Lmp_draw:16
	btst	#6, @display_state:24
	beq	.Lmp_draw:16
	mov.b	@meter_peak_value:24, r0l
	beq	.Lmp_draw:16

	; pk = clamp(round(meter_peak_value * 98 / 256), 0..98)
	mov.b	#98, r0h
	mulxu.b	r0h, r0
	add.w	#128, r0		; r0h = rounded pk (0..98)
	cmp.b	#0, r0h
	beq	.Lmp_draw:16
	cmp.b	#98, r0h
	bls	.Lmp_pk_ok:8
	mov.b	#98, r0h
.Lmp_pk_ok:
	; pk_hi = pk - 1 (0..97); pk_lo = (pk >= 2) ? pk - 2 : 0
	mov.b	r0h, r1h
	dec.b	r1h			; r1h = pk_hi
	cmp.b	#2, r0h
	blo	.Lmp_pklo_zero:8
	mov.b	r0h, r1l
	add.b	#-2, r1l		; r1l = pk_lo
	bra	.Lmp_chk_touch:8
.Lmp_pklo_zero:
	sub.b	r1l, r1l

.Lmp_chk_touch:
	; Touch/overlap iff (c0 <= pk_hi + 1) && (c1 + 1 >= pk_lo).
	mov.b	r1h, r0l
	inc.b	r0l			; pk_hi + 1 (1..98)
	cmp.b	r0l, r2l		; c0 > pk_hi + 1 => clear (no touch)
	bhi	.Lmp_draw:8
	mov.b	r2h, r0l
	inc.b	r0l			; c1 + 1 (2..98)
	cmp.b	r1l, r0l		; c1 + 1 < pk_lo => clear (no touch)
	blo	.Lmp_draw:8
	bra	.Lmp_done:8		; overlaps or touches peak -> hide average

.Lmp_draw:
	sub.l	er1, er1
	mov.b	r2l, r1l
	add.l	#lcd_meter_bar_base, er1
	mov.b	@er1, r0l
	xor.b	#0x38, r0l		; 3-px notch inside bar / tick beyond bar
	mov.b	r0l, @er1+
	mov.b	@er1, r0l
	xor.b	#0x38, r0l
	mov.b	r0l, @er1

.Lmp_done:
	mov.w	@er7+, r0
	ldc	r0l, ccr
	ldm.l	@er7+, er0-er3
	rts
