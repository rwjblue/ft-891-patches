; Shared H8SX physical-key -> F-LIST action resolver and 32-key debounced
; hold-mask helper.
;
; Original code (MIT). Included via `.include "include/key_action.inc"`
; (assembled with `-I <repo_root>`). Keep in lockstep with include/key_action.h.
; Patches stay independently installable at runtime while sharing one audited
; key-action resolver and 32-key hold-mask check.
;
; Required symbols in caller patch.toml [target.main.symbols]:
;   soft_key_assignments      (0xff8cee) — for KEY_RESOLVE_FLIST_ID
;   quick_dial_rounding_flags (0xff201c) — for KEY_RESOLVE_FLIST_ID
;   debounced_key_matrix      (0xff2410) — for KEY_ANY_OTHER_DOWN_32

	.equ KEY_CODE_MULTI,   0
	.equ KEY_CODE_F,       1
	.equ KEY_CODE_A,       2
	.equ KEY_CODE_B,       3
	.equ KEY_CODE_CLAR,    4
	.equ KEY_CODE_C,       5
	.equ KEY_CODE_FH2_1,   0x10
	.equ KEY_CODE_FH2_5,   0x14
	.equ KEY_FLIST_CH1,    25
	.equ KEY_FLIST_CH5,    29
	.equ KEY_FLIST_NONE,   0xff

; ---------------------------------------------------------------------------
; KEY_RESOLVE_FLIST_ID [label]
;   Emit a callable routine that resolves a physical key code (0..31) on a
;   clean operating screen (running after earlier modal_key overrides such as
;   softkey-pages) to a stock F-LIST function ID (0..42), or KEY_FLIST_NONE
;   (0xff) if none:
;     - Front-panel [A]/[B]/[C] (2/3/5) -> soft_key_assignments[0..2]
;     - FH-2 keypad 1..5 (0x10..0x14)   -> CH1..CH5 (25..29), guarded against
;       direct frequency entry (quick_dial_rounding_flags bit 6 == 0).
;
;   Input:     r0l = physical key code (0..31)
;   Output:    r0l = F-LIST function ID (0..42) or 0xff
;   Clobbers:  er0, er2
;   Preserves: er1, er3..er6, sp
; ---------------------------------------------------------------------------
.macro KEY_RESOLVE_FLIST_ID label=key_resolve_flist_id
	.text
	.align 2
\label:
	cmp.b	#KEY_CODE_A, r0l
	beq	.Lkrf_sk_\@:8
	cmp.b	#KEY_CODE_B, r0l
	beq	.Lkrf_sk_\@:8
	cmp.b	#KEY_CODE_C, r0l
	bne	.Lkrf_fh2_\@:8
	dec.b	r0l
.Lkrf_sk_\@:
	add.b	#-2, r0l
	extu.w	r0
	extu.l	er0
	mov.l	#soft_key_assignments, er2
	add.l	er0, er2
	mov.b	@er2, r0l
	rts
.Lkrf_fh2_\@:
	cmp.b	#KEY_CODE_FH2_1, r0l
	blo	.Lkrf_none_\@:8
	cmp.b	#KEY_CODE_FH2_5, r0l
	bhi	.Lkrf_none_\@:8
	btst	#6, @quick_dial_rounding_flags:24
	bne	.Lkrf_none_\@:8
	add.b	#(KEY_FLIST_CH1 - KEY_CODE_FH2_1), r0l
	rts
.Lkrf_none_\@:
	mov.b	#KEY_FLIST_NONE, r0l
	rts
.endm

; ---------------------------------------------------------------------------
; KEY_ANY_OTHER_DOWN_32 [label]
;   Emit a callable routine that checks whether any debounced key (0..31)
;   other than an optionally still-held arming key is currently down across
;   all 4 bytes of debounced_key_matrix[0..3]. Clears the 1-byte hold-active
;   flag once the arming key releases (or if held_key >= 32).
;
;   Input:     r0l = held arming key code (0..31)
;              er2 = pointer to 1-byte hold_active flag (0=inactive, !=0=active)
;   Output:    r0l != 0 (Z clear) if any other key is down, else r0l = 0 (Z set)
;   Clobbers:  er0, er2, er3
;   Preserves: er1, er4..er6, sp
; ---------------------------------------------------------------------------
.macro KEY_ANY_OTHER_DOWN_32 label=key_any_other_down_32
	.text
	.align 2
\label:
	mov.b	#0xff, r3h		; default: no byte masked
	mov.b	#0xff, r3l		; default: keep all bits
	mov.b	@er2, r0h
	beq	.Lka_scan_\@:8
	cmp.b	#32, r0l
	bhs	.Lka_clr_\@:8
	; byte_idx = key >> 3 (0..3)
	mov.b	r0l, r3h
	shlr.b	#2, r3h
	shlr.b	#1, r3h
	; bit_mask = 1 << (key & 7)
	mov.b	#1, r3l
	and.b	#7, r0l
	beq	.Lka_bit_\@:8
.Lka_shl_\@:
	shll.b	r3l
	dec.b	r0l
	bne	.Lka_shl_\@:8
.Lka_bit_\@:
	mov.b	r3h, r0l
	extu.w	r0
	extu.l	er0
	add.l	#debounced_key_matrix, er0
	mov.b	@er0, r0h
	and.b	r3l, r0h
	beq	.Lka_clr_\@:8
	not.b	r3l			; still held: keep all bits except held bit
	bra	.Lka_scan_\@:8
.Lka_clr_\@:
	sub.b	r0l, r0l
	mov.b	r0l, @er2
	mov.b	#0xff, r3h
	mov.b	#0xff, r3l
.Lka_scan_\@:
	mov.w	r4, @-er7
	mov.l	#debounced_key_matrix, er2
	sub.b	r0l, r0l		; acc = 0
	sub.b	r4l, r4l		; i = 0..3
.Lka_loop_\@:
	mov.b	@er2+, r0h
	cmp.b	r3h, r4l
	bne	.Lka_or_\@:8
	and.b	r3l, r0h
.Lka_or_\@:
	or.b	r0h, r0l
	inc.b	r4l
	cmp.b	#4, r4l
	blo	.Lka_loop_\@:8
	mov.w	@er7+, r4
	mov.b	r0l, r0l		; set Z according to r0l
	rts
.endm
