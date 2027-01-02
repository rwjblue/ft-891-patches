; RadioSim-only Menu Bus interactive 0x40 sub-screen probe (slot 91 -> 19-92).
; RAM layout at subprobe_ram (0xff8ff4, 8 bytes):
;   +0: magic (0x53 = loaded)
;   +1: active_row (0..3)
;   +2: editing (0 = browse rows, 1 = edit row value)
;   +3: abort_count
;   +4..+7: row values v0..v3 (0..9; v0 is also exposed via GET/SET/CAT EX1992)

	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.global subprobe_desc

sp_ensure_loaded:
	mov.b	@subprobe_ram:24, r1l
	cmp.b	#0x53, r1l
	beq	.Lsp_ok:16
	stm.l	er0-er3, @-er7
	stm.l	er4-er6, @-er7
	sub.l	#4, er7
	mov.w	#0x5f84, r1
	mov.w	#4, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l
	cmp.b	#0x53, r0l
	beq	.Lsp_from_fram:8
	mov.b	#3, r0l
	mov.b	r0l, @subprobe_ram+4:24
	mov.b	#4, r0l
	mov.b	r0l, @subprobe_ram+5:24
	mov.b	#5, r0l
	mov.b	r0l, @subprobe_ram+6:24
	mov.b	#6, r0l
	mov.b	r0l, @subprobe_ram+7:24
	bra	.Lsp_mark:8
.Lsp_from_fram:
	mov.b	@(1:16, er7), r0l
	mov.b	r0l, @subprobe_ram+4:24
	mov.b	@(2:16, er7), r0l
	mov.b	r0l, @subprobe_ram+5:24
	mov.b	@(3:16, er7), r0l
	mov.b	r0l, @subprobe_ram+6:24
	mov.b	#6, r0l
	mov.b	r0l, @subprobe_ram+7:24
.Lsp_mark:
	add.l	#4, er7
	mov.b	#0x53, r0l
	mov.b	r0l, @subprobe_ram:24
	sub.b	r0l, r0l
	mov.b	r0l, @subprobe_ram+1:24
	mov.b	r0l, @subprobe_ram+2:24
	mov.b	r0l, @subprobe_ram+3:24
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
.Lsp_ok:
	rts

sp_save_fram:
	stm.l	er0-er3, @-er7
	stm.l	er4-er6, @-er7
	sub.l	#4, er7
	mov.b	#0x53, r0l
	mov.b	r0l, @er7
	mov.b	@subprobe_ram+4:24, r0l
	mov.b	r0l, @(1:16, er7)
	mov.b	@subprobe_ram+5:24, r0l
	mov.b	r0l, @(2:16, er7)
	mov.b	@subprobe_ram+6:24, r0l
	mov.b	r0l, @(3:16, er7)
	mov.w	#0x5f84, r1
	mov.w	#4, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
	rts

subprobe_ops:
	bsr	sp_ensure_loaded:16
	cmp.b	#MB_OP_GET, r0l
	beq	.Lop_get:16
	cmp.b	#MB_OP_SET, r0l
	beq	.Lop_set:16
	cmp.b	#MB_OP_COMMIT, r0l
	beq	sp_save_fram:16
	cmp.b	#MB_OP_SUBSCREEN_ENTER, r0l
	beq	.Lop_enter:16
	cmp.b	#MB_OP_SUBSCREEN_TURN, r0l
	beq	.Lop_turn:16
	cmp.b	#MB_OP_SUBSCREEN_KEY, r0l
	beq	.Lop_key:16
	cmp.b	#MB_OP_SUBSCREEN_RENDER, r0l
	beq	.Lop_render:16
	rts

.Lop_get:
	mov.b	@subprobe_ram+4:24, r0l
	rts

.Lop_set:
	mov.b	r0h, @subprobe_ram+4:24
	mov.b	r0h, r0l
	rts

.Lop_enter:
	sub.b	r0l, r0l
	mov.b	r0l, @subprobe_ram+1:24		; row = 0
	mov.b	r0l, @subprobe_ram+2:24		; editing = 0
	mov.b	#1, r0l
	rts

.Lop_turn:
	mov.b	@subprobe_ram+2:24, r1l
	bne	.Lturn_val:8
	mov.b	@subprobe_ram+1:24, r1l
	mov.b	r0h, r0h
	bne	.Lrow_ccw:8
	cmp.b	#3, r1l
	bhs	.Lturn_done:8
	inc.b	r1l
	mov.b	r1l, @subprobe_ram+1:24
	rts
.Lrow_ccw:
	mov.b	r1l, r1l
	beq	.Lturn_done:8
	dec.b	r1l
	mov.b	r1l, @subprobe_ram+1:24
	rts
.Lturn_val:
	mov.b	@subprobe_ram+1:24, r1l
	extu.w	r1
	extu.l	er1
	add.l	#subprobe_ram+4, er1
	mov.b	@er1, r2l
	mov.b	r0h, r0h
	bne	.Lval_ccw:8
	cmp.b	#9, r2l
	bhs	.Lturn_done:8
	inc.b	r2l
	mov.b	r2l, @er1
	rts
.Lval_ccw:
	mov.b	r2l, r2l
	beq	.Lturn_done:8
	dec.b	r2l
	mov.b	r2l, @er1
.Lturn_done:
	rts

.Lop_key:
	cmp.b	#MB_KEY_MULTI, r0h
	beq	.Lk_multi:8
	cmp.b	#MB_KEY_F, r0h
	beq	.Lk_f:8
	cmp.b	#MB_KEY_CLAR, r0h
	beq	.Lk_clar:8
	cmp.b	#MB_KEY_ABORT, r0h
	bne	.Lk_stay:8
	mov.b	@subprobe_ram+3:24, r0l
	inc.b	r0l
	mov.b	r0l, @subprobe_ram+3:24
	sub.b	r0l, r0l
	rts
.Lk_multi:
	mov.b	@subprobe_ram+2:24, r0l
	xor.b	#1, r0l
	mov.b	r0l, @subprobe_ram+2:24
	bne	.Lk_stay:8
	bsr	sp_save_fram:16
	bra	.Lk_stay:8
.Lk_clar:
	mov.b	@subprobe_ram+1:24, r1l
	extu.w	r1
	extu.l	er1
	add.l	#subprobe_ram+4, er1
	mov.b	#3, r0l
	mov.b	r0l, @er1
	bra	.Lk_stay:8
.Lk_f:
	mov.b	@subprobe_ram+2:24, r0l
	beq	.Lk_exit:8
	sub.b	r0l, r0l
	mov.b	r0l, @subprobe_ram+2:24
	bsr	sp_save_fram:16
.Lk_stay:
	mov.b	#1, r0l
	rts
.Lk_exit:
	bsr	sp_save_fram:16
	sub.b	r0l, r0l
	rts

.Lop_render:
	mov.l	er4, @-er7
	mov.b	@subprobe_ram+1:24, r0l
	mov.b	@subprobe_ram+2:24, r1l
	beq	.Lr_cur:8
	or.b	#0x08, r0l
.Lr_cur:
	mov.b	r0l, @er3
	sub.b	r0l, r0l
	mov.b	r0l, @(1:16, er3)

	; Render 4 rows at er3+2 (0xff2603, odd-aligned -> byte stores only), stride 50
	adds	#2, er3
	sub.b	r4l, r4l		; row = 0..3
.Lr_loop:
	mov.l	er3, er2
	; ID: "SUB-0" .. "SUB-3" + Group: "DEMO"
	mov.l	#sp_hdr_prefix, er1
	mov.b	#4, r0h
.Lr_id:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lr_id:8
	mov.b	#'0', r0l
	add.b	r4l, r0l
	mov.b	r0l, @er2+
	mov.b	#4, r0h
.Lr_grp:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lr_grp:8
	; Title (+15): "ROW 0" .. "ROW 3"
	mov.l	er3, er2
	add.l	#15, er2
	mov.b	#4, r0h
.Lr_ttl:
	mov.b	@er1+, r0l
	mov.b	r0l, @er2+
	dec.b	r0h
	bne	.Lr_ttl:8
	mov.b	#'0', r0l
	add.b	r4l, r0l
	mov.b	r0l, @er2
	; Value (+35): "V=" + digit
	mov.l	er3, er2
	add.l	#35, er2
	mov.b	#'V', r0l
	mov.b	r0l, @er2+
	mov.b	#'=', r0l
	mov.b	r0l, @er2+
	mov.b	r4l, r1l
	extu.w	r1
	extu.l	er1
	add.l	#subprobe_ram+4, er1
	mov.b	@er1, r0l
	add.b	#'0', r0l
	mov.b	r0l, @er2

	add.l	#50, er3
	inc.b	r4l
	cmp.b	#4, r4l
	blo	.Lr_loop:16
	mov.l	@er7+, er4
	rts

	.section .rodata
	.align 2
sp_hdr_prefix:
	.ascii "SUB-DEMOROW "
	MENU_BUS_DESC subprobe_desc, MB_KIND_INT | MB_FLAG_SUBSCREEN, 3, 0, 9, 1, 0, subprobe_ops, "SUBSCREEN DEMO "
