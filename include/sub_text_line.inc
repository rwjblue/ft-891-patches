; Shared H8SX helper for enabling and space-filling the 15-byte Page 4
; operating-screen sub-text line (op_sub_freq_flags bit 0 + @(41..55, payload)).
;
; Original code (MIT). Included via `.include "include/sub_text_line.inc"`
; (assembled with `-I <repo_root>`).

; ---------------------------------------------------------------------------
; SUB_TEXT_LINE_DEFINE_INIT [label]
;   Input:     er2 = operating payload base (0xff2494)
;   Action:    Sets bit 0 of @(36, er2) and fills @(41..55, er2) with 0x20.
;   Output:    er3 = er2 + 41 (start of 15-byte op_sub_text_line)
;   Clobbers:  r0, r1l, er3
;   Preserves: er2, er4..er6, sp
; ---------------------------------------------------------------------------
.macro SUB_TEXT_LINE_DEFINE_INIT label=sub_text_line_init
	.text
	.align 2
\label:
	mov.b	@(36:16, er2), r0l
	or.b	#0x01, r0l
	mov.b	r0l, @(36:16, er2)
	mov.l	er2, er3
	add.l	#41, er3
	mov.l	er3, @-er7
	mov.b	#15, r1l
	mov.b	#0x20, r0h
.Lstl_fill_\@:
	mov.b	r0h, @er3+
	dec.b	r1l
	bne	.Lstl_fill_\@:8
	mov.l	@er7+, er3
	rts
.endm
