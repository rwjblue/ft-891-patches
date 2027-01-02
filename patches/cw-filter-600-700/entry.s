; FT-891 CW 600 Hz & 700 Hz Receive Filter Widths — MAIN 01-10 hooks
;
; Clean-room MIT implementation. Appends 5-bit CW Normal width codes
; 17 (600 Hz) and 18 (700 Hz) without renumbering stock codes 0..16.
; Uses 0 B MAIN RAM, 0 B FRAM, and 0 B PANEL flash.

	.h8300sx
	.section .text

	.global _cw600_knob_step
	.global _cw600_width_display_lookup
	.global _cw600_lo_width_word

; ---------------------------------------------------------------------------
; _cw600_knob_step
;   Hook at 0x00c34e (replaces jsr @knob_step_u8_clamped inside MULTI WIDTH).
;   Entry: er1 = target field pointer, r2l = min, r2h = max.
;   Exit:  C=1 if modified, C=0 if clamped/unchanged.
; ---------------------------------------------------------------------------
_cw600_knob_step:
	cmp.l	#cw_normal_width_code, er1
	beq	.Lcw_normal_step
	jmp	@knob_step_u8_clamped:24

.Lcw_normal_step:
	mov.b	@cw_normal_width_code:32, r0l
	mov.b	r0l, r0h
	and.b	#0xe0, r0h		; preserve upper 3 flag bits
	and.b	#0x1f, r0l		; current 5-bit CW normal width code

	; Locate current code in the 10-entry ordered CW Normal table.
	sub.l	er3, er3
.Lfind_loop:
	mov.b	@(.Lcw_order:32, er3), r1l
	cmp.b	r1l, r0l
	beq	.Lfound
	inc.b	r3l
	cmp.b	#10, r3l
	bcs	.Lfind_loop

	; Defensive clamp for any out-of-band code (< 9 -> 0, > 18 -> 9).
	sub.l	er3, er3
	cmp.b	#9, r0l
	bcs	.Lfound
	mov.b	#9, r3l

.Lfound:
	btst	#2, @multi_knob_dir_flags:32
	bne	.Lstep_ccw

	; CW turn (widen): clamp at index 9 (code 16 = 3000 Hz).
	cmp.b	#9, r3l
	bcc	.Lno_change
	inc.b	r3l
	bra	.Lcommit

.Lstep_ccw:
	; CCW turn (narrow): clamp at index 0 (code 9 = 500 Hz).
	or.b	r3l, r3l
	beq	.Lno_change
	dec.b	r3l

.Lcommit:
	extu.w	r3
	extu.l	er3
	mov.b	@(.Lcw_order:32, er3), r0l
	or.b	r0h, r0l
	mov.b	r0l, @cw_normal_width_code:32
	orc	#0x01, ccr		; C = 1 (changed)
	rts

.Lno_change:
	andc	#0xfe, ccr		; C = 0 (unchanged / clamped)
	rts

; ---------------------------------------------------------------------------
; _cw600_width_display_lookup
;   Hook at 0x01f66c (replaces jsr @rx_width_selector_dispatch at entry of
;   width_display_lookup). Returns active RX filter width in Hz in er1 (r1).
;   Handles extended CW codes 17 (600 Hz) and 18 (700 Hz) before falling
;   through to stock table lookup for all other codes and modes.
; ---------------------------------------------------------------------------
_cw600_width_display_lookup:
	mov.b	@operating_mode:32, r0l
	and.b	#0x0f, r0l
	jsr	@get_effective_rx_mode_id:24
	cmp.b	#2, r0l			; CW-U
	beq	.Lis_cw
	cmp.b	#3, r0l			; CW-L
	bne	.Lstock_dispatch

.Lis_cw:
	jsr	@cw_width_selector:24	; returns 5-bit code in r1l
	cmp.b	#17, r1l
	beq	.Lret_600
	cmp.b	#18, r1l
	beq	.Lret_700
	add.b	#0x19, r1l		; stock CW display table bias (+25)
	jmp	@width_display_lookup_tail:24

.Lret_600:
	mov.l	#600, er1
	rts

.Lret_700:
	mov.l	#700, er1
	rts

.Lstock_dispatch:
	jsr	@rx_width_selector_dispatch:24
	jmp	@width_display_lookup_tail:24

; ---------------------------------------------------------------------------
; _cw600_lo_width_word
;   Hook at 0x028db0 (CW-U) and 0x028e44 (CW-L) in synth_calc_lo_offsets_by_mode.
;   Entry: er0 = cw_last_queued_width << 1 (zero-extended byte offset).
;   Exit:  r0  = CW filter width in Hz (e0 preserved as 0).
; ---------------------------------------------------------------------------
_cw600_lo_width_word:
	cmp.w	#34, r0			; code 17 << 1
	beq	.Llo_600
	cmp.w	#36, r0			; code 18 << 1
	beq	.Llo_700
	mov.w	@(cw_width_words:32, er0), r0
	rts

.Llo_600:
	mov.w	#600, r0
	rts

.Llo_700:
	mov.w	#700, r0
	rts

; Ordered CW Normal (NAR off) step sequence:
; 500, 600, 700, 800, 1200, 1500, 1800, 2100, 2400, 3000 Hz
.Lcw_order:
	.byte	9, 17, 18, 10, 11, 12, 13, 14, 15, 16
	.balign	2
