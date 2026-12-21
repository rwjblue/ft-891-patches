; Menu Bus slot 3 (19-04 ECO DIM, EX1904) adapter for patches/eco-dim.
	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.global _eco_menu_ops
	.global eco_menu_desc

; Consumer ops handler: preserves ER4..ER6 and ER7.
_eco_menu_ops:
	mov.w	r0, @-er7
	jsr	@eco_ensure_loaded:24
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmo_commit:8
	rts
.Lmo_get:
	mov.b	@eco_preset:24, r0l
	rts
.Lmo_set:
	cmp.b	#5, r0h
	blo	.Lmo_ok:8
	sub.b	r0h, r0h
.Lmo_ok:
	mov.b	r0h, @eco_preset:24
	mov.b	r0h, @eco_cursor:24
	jsr	@eco_wake_inline:24
	mov.b	@eco_preset:24, r0l
	rts
.Lmo_commit:
	jsr	@eco_wake_inline:24
	mov.b	@eco_preset:24, r0l
	jmp	@eco_save_fram:24

	.section .rodata
	.align 2
	MENU_BUS_DESC eco_menu_desc, MB_KIND_ENUM, 0, 0, 4, 1, eco_menu_labels, _eco_menu_ops, "ECO DIM        "
	.align 2
eco_menu_labels:
	.ascii	"OFF       "
	.ascii	"15 SEC    "
	.ascii	"30 SEC    "
	.ascii	"60 SEC    "
	.ascii	"3 MIN     "
