; Shared H8SX SWR calibration scale selector and pure SWR ratio math.
;
; Original code (MIT). Included via `.include "include/swr_math.inc"`
; (assembled with `-I <repo_root>`). Patches stay independently installable at
; runtime without cross-patch `requires`.

; ---------------------------------------------------------------------------
; SWR_DEFINE_LOOKUP_SCALE [label]
;   Maps stock @power_group:24 (0xff23af) to its Q7 calibration byte:
;     0    -> @scale_low:24
;     1..3 -> @scale_mid:24
;     4    -> @scale_high:24
;     > 4  -> invalid (returns r0l = 0, Z set)
;
;   Output:    r0l = 1 (Z clear) and r2l = Q7 scale if valid;
;              r0l = 0 (Z set) if power_group > 4.
;   Clobbers:  r0l, r2l
;   Preserves: r0h, er1, r2h, e2, er3..er6, sp
;   Symbols:   power_group, scale_low, scale_mid, scale_high
; ---------------------------------------------------------------------------
.macro SWR_DEFINE_LOOKUP_SCALE label=swr_lookup_scale
	.text
	.align 2
\label:
	mov.b	@power_group:24, r0l
	beq	.Lsls_low_\@:8
	cmp.b	#4, r0l
	bhi	.Lsls_bad_\@:8
	beq	.Lsls_high_\@:8
	mov.b	@scale_mid:24, r2l
	bra	.Lsls_ok_\@:8
.Lsls_low_\@:
	mov.b	@scale_low:24, r2l
	bra	.Lsls_ok_\@:8
.Lsls_high_\@:
	mov.b	@scale_high:24, r2l
.Lsls_ok_\@:
	mov.b	#1, r0l
	rts
.Lsls_bad_\@:
	sub.b	r0l, r0l
	rts
.endm

; ---------------------------------------------------------------------------
; SWR_DEFINE_RATIO_10 [label]
;   Computes 10 * (F + R) / (F - R) in tenths with floor in r0l and ceiling
;   in r0h. Rejects R >= F or ratio > 9.9 with r0 = 0xfefe (SWR_HIGH).
;
;   Input:     r0 = F (0..32512), r1 = R (same units as F)
;   Output:    r0l = floor (10..99), r0h = ceiling (10..99), or r0 = 0xfefe
;   Clobbers:  er0..er2
;   Preserves: er3..er6, sp
; ---------------------------------------------------------------------------
.macro SWR_DEFINE_RATIO_10 label=swr_ratio_10
	.text
	.align 2
\label:
	; Keep the fractional correction. For R < F <= 32512 the sum fits a
	; word. Reject values above 9.9 before a possible divide overflow
	; (the difference can be as small as one Q7 unit).
	cmp.w	r0, r1
	bhs	.Lsr10_high_\@:8
	mov.w	r0, r2
	sub.w	r1, r2
	add.w	r1, r0
	mov.w	#10, r1
	mulxu.w	r1, er0
	mov.w	#99, r1
	mulxu.w	r2, er1
	cmp.l	er1, er0
	bhi	.Lsr10_high_\@:8
	divxu.w	r2, er0
	mov.b	r0l, r0h
	mov.w	e0, r1
	beq	.Lsr10_done_\@:8
	inc.b	r0h
.Lsr10_done_\@:
	rts
.Lsr10_high_\@:
	mov.w	#0xfefe, r0
	rts
.endm

; ---------------------------------------------------------------------------
; SWR_DEFINE_CORRECTED [label], [ratio_label]
;   Corrected-byte SWR math (ATAS compatibility): clamps SWR_HIGH to 99,
;   rejects fwd < 10 with 0xffff (SWR_INVALID).
;
;   Input:     r0l = fwd, r1l = rev (corrected detector bytes)
;   Output:    r0l = floor (10..99), r0h = ceiling (10..99), or r0 = 0xffff
;   Clobbers:  er0..er2
;   Preserves: er3..er6, sp
; ---------------------------------------------------------------------------
.macro SWR_DEFINE_CORRECTED label=swr_corrected, ratio_label=swr_ratio_10
	.text
	.align 2
\label:
	cmp.b	#10, r0l
	blo	.Lsc_invalid_\@:8
	extu.w	r0
	extu.w	r1
	bsr	\ratio_label:16
	cmp.b	#254, r0l
	bne	.Lsc_done_\@:8
	mov.w	#0x6363, r0
.Lsc_done_\@:
	rts
.Lsc_invalid_\@:
	mov.w	#0xffff, r0
	rts
.endm
