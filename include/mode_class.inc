; Shared H8SX helpers mapping stock operating_mode low nibble (0..9) to the
; 4-class soft-key bank index: 0=SSB, 1=CW, 2=DATA/RTTY, 3=FM/AM.
;
; Original code (MIT). Included via `.include "include/mode_class.inc"`
; (assembled with `-I <repo_root>`).

.macro MODE_CLASS_TABLE
	.byte	0, 0, 1, 1, 3, 3, 2, 2, 2, 2
.endm

; ---------------------------------------------------------------------------
; MODE_CLASS_LOOKUP_INLINE invalid_label
;   Inline zero-call-overhead lookup for tight single-call-site caves.
;   Reads @operating_mode:24 & 0x0f:
;     - If >= 10: branches to `invalid_label`.
;     - If < 10:  loads mode class (0..3) into r0l (Carry stays 1).
;
;   Clobbers:  er0
;   Preserves: er1..er6, sp
;   Symbols:   operating_mode
; ---------------------------------------------------------------------------
.macro MODE_CLASS_LOOKUP_INLINE invalid_label
	mov.b	@operating_mode:24, r0l
	and.b	#0x0f, r0l
	cmp.b	#10, r0l
	bhs	\invalid_label
	extu.w	r0
	extu.l	er0
	mov.b	@(.Lmcli_table_\@:32, er0), r0l
	.section .rodata
.Lmcli_table_\@:
	MODE_CLASS_TABLE
	.text
.endm

; ---------------------------------------------------------------------------
; MODE_CLASS_DEFINE_LOOKUP [label]
;   Subroutine form for callers that invoke mode-class lookup from multiple
;   sites or export the symbol (e.g., softkey-pages).
;   Reads @operating_mode:24 & 0x0f:
;     - If < 10: returns r0l = class (0..3) with Carry SET (C=1).
;     - If >= 10: returns r0l = 0 (SSB fallback) with Carry CLEAR (C=0).
;
;   Clobbers:  er0
;   Preserves: er1..er6, sp
;   Symbols:   operating_mode
; ---------------------------------------------------------------------------
.macro MODE_CLASS_DEFINE_LOOKUP label=mode_class_lookup
	.text
	.align 2
\label:
	MODE_CLASS_LOOKUP_INLINE .Lmcl_inv_\@:8
	rts
.Lmcl_inv_\@:
	sub.b	r0l, r0l		; >= 10: fallback 0, C=0
	rts
.endm
