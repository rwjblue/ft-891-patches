; Shared H8SX helpers for Menu recall: optional FPW1 live-Menu handoff
; with stock Menu-browse fallback.
;
; Original code (MIT). Included via `.include "include/menu_recall.inc"`
; (assembled with `-I <repo_root>`).

; ---------------------------------------------------------------------------
; MENU_RECALL_OPEN_BROWSE
;   Open stock Menu browse highlighted on the validated Menu index in r0l.
;   Clears radio_mode_flags bit 2 (edit) and sets bit 3 (menu active).
;
;   Input:     r0l = validated Menu index (0x00..0x9e)
;   Clobbers:  r0l
;   Preserves: r0h, er1..er6, sp
;   Symbols:   menu_selected_index, menu_cursor_row, radio_mode_flags
; ---------------------------------------------------------------------------
.macro MENU_RECALL_OPEN_BROWSE
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	mov.b	r0l, @menu_cursor_row:24
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0xfb, r0l
	or.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24
.endm

; ---------------------------------------------------------------------------
; MENU_RECALL_DEFINE_FPW1_OR_BROWSE [label], [close_aux=1]
;   Recalls validated Menu index in r0l via optional Menu Favorites FPW1
;   (0x46505731 at fav_api_marker -> fav_api_recall), falling back to stock
;   Menu browse when FPW1 is absent.
;   When close_aux != 0, closes any open aux popup first (preserving r0l).
;
;   Input:     r0l = validated Menu index (0x00..0x9e)
;   Clobbers:  er0..er3 (fav_api_recall contract)
;   Preserves: er4..er6, sp
;   Symbols:   fav_api_marker, fav_api_recall, menu_selected_index,
;              menu_cursor_row, radio_mode_flags (plus panel_popup_aux_close
;              when close_aux != 0)
; ---------------------------------------------------------------------------
.macro MENU_RECALL_DEFINE_FPW1_OR_BROWSE label=menu_recall_fpw1_or_browse, close_aux=1
	.text
	.align 2
\label:
.if \close_aux
	mov.w	r0, @-er7
	jsr	@panel_popup_aux_close:24
	mov.w	@er7+, r0
.endif
	mov.l	@fav_api_marker:24, er1
	cmp.l	#0x46505731, er1	; FPW1 (Menu Favorites >= 0.3)
	bne	.Lmrf_browse_\@:8
	jmp	@fav_api_recall:24
.Lmrf_browse_\@:
	MENU_RECALL_OPEN_BROWSE
	rts
.endm
