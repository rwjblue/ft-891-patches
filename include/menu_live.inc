; Shared H8SX helper for live RX Menu editing + dirty-save.
;
; Original code (MIT). Included via `.include "include/menu_live.inc"`
; (assembled with `-I <repo_root>`).

; ---------------------------------------------------------------------------
; MENU_LIVE_DEFINE_EDIT_AND_SAVE [label]
;   Steps a validated editable Menu item (r0l = 0x00..0x9a) using stock
;   menu_edit_step and persists the change via menu_save_if_dirty while
;   preserving the operator's saved menu_selected_index cursor (restored
;   BEFORE menu_save_if_dirty because the saved settings block includes it).
;
;   Input:     r0l = validated editable Menu index (0x00..0x9a)
;   Clobbers:  er0..er3 (stock menu_edit_step / menu_save_if_dirty)
;   Preserves: er4..er6, sp
;   Symbols:   menu_selected_index, radio_mode_flags,
;              menu_edit_step, menu_save_if_dirty
; ---------------------------------------------------------------------------
.macro MENU_LIVE_DEFINE_EDIT_AND_SAVE label=menu_edit_and_save
	.text
	.align 2
\label:
	stm.l	er4-er6, @-er7
	mov.b	@menu_selected_index:24, r1l
	mov.w	r1, @-er7
	mov.b	r0l, @menu_selected_index:24
	bclr	#1, @radio_mode_flags:24
	jsr	@menu_edit_step:24
	; Restore the operator's Menu cursor before saving because the
	; persisted settings block includes menu_selected_index.
	mov.w	@er7+, r1
	mov.b	r1l, @menu_selected_index:24
	jsr	@menu_save_if_dirty:24
	bclr	#1, @radio_mode_flags:24
	ldm.l	@er7+, er4-er6
	rts
.endm
