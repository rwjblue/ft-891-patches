; Menu Bus slot 1 (19-02 SWR TONE, EX1902) adapter for patches/swr-tone.
	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.global _st_menu_ops
	.global swr_tone_menu_desc

; Consumer ops handler: preserves ER4..ER6 and ER7.
_st_menu_ops:
	mov.w	r0, @-er7
	jsr	@st_ensure_loaded:24
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmo_commit:8
	rts
.Lmo_get:
	mov.b	@st_enabled:24, r0l
	rts
.Lmo_set:
	mov.b	r0h, r0l
	beq	.Lmo_store:8
	mov.b	#1, r0l
.Lmo_store:
	mov.b	r0l, @st_enabled:24
	rts
.Lmo_commit:
	mov.b	@st_enabled:24, r0l
	jmp	@st_save_fram:24

	.section .rodata
	.align 2
	MENU_BUS_DESC swr_tone_menu_desc, MB_KIND_BOOL, 0, 0, 1, 1, 0, _st_menu_ops, "SWR TONE       "
