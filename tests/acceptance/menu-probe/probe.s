; RadioSim-only Menu Bus consumer probe (slots 90, 92, 94, 95 -> 19-91, 19-93, 19-95, 19-96).
	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.global probe_desc_bool, probe_desc_enum, probe_desc_cb, probe_desc_ro

; Ensure 4-byte RAM mirror at probe_ram (0xff8ffc) is loaded from FRAM 0x5cf0.
; Preserves ER4..ER6.
probe_ensure_loaded:
	mov.b	@probe_ram:24, r1l
	cmp.b	#0x4d, r1l
	beq	.Lloaded:16
	stm.l	er0-er3, @-er7
	stm.l	er4-er6, @-er7
	mov.w	#0x5cf0, r1
	mov.w	#4, r2
	mov.l	#probe_ram, er3
	jsr	@fram_read_block:24
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
	mov.b	@probe_ram:24, r1l
	cmp.b	#0x4d, r1l
	beq	.Lloaded:16
	; Cold defaults: magic 'M', bool=0, enum=1, cb=0
	mov.l	#0x4d000100, er1
	mov.l	er1, @probe_ram:24
.Lloaded:
	rts

probe_commit_fram:
	stm.l	er0-er3, @-er7
	stm.l	er4-er6, @-er7
	mov.b	#0x4d, r0l
	mov.b	r0l, @probe_ram:24
	mov.w	#0x5cf0, r1
	mov.w	#4, r2
	mov.l	#probe_ram, er3
	jsr	@fram_write_block:24
	ldm.l	@er7+, er4-er6
	ldm.l	@er7+, er0-er3
	rts

; Shared ops for slot offset in ER2 (probe_ram+1, +2, or +3).
probe_ops_bool:
	bsr	probe_ensure_loaded:16
	mov.l	#probe_ram+1, er2
	bra	probe_rw:16

probe_ops_enum:
	bsr	probe_ensure_loaded:16
	mov.l	#probe_ram+2, er2
	bra	probe_rw:16

probe_ops_cb:
	cmp.b	#MB_OP_FORMAT, r0l
	beq	.Lcb_fmt:16
	bsr	probe_ensure_loaded:16
	mov.l	#probe_ram+3, er2
	bra	probe_rw:16
.Lcb_fmt:
	mov.b	r0h, r0l
	cmp.b	#3, r0l
	bls	.Lcb_idx_ok:16
	mov.b	#3, r0l
.Lcb_idx_ok:
	mov.b	#10, r0h
	mulxu.b	r0h, r0
	extu.l	er0
	add.l	#probe_cb_labels, er0
	mov.b	#10, r1l
.Lcb_cp:
	mov.b	@er0+, r1h
	mov.b	r1h, @er3+
	dec.b	r1l
	bne	.Lcb_cp:16
	rts

probe_rw:
	cmp.b	#MB_OP_GET, r0l
	beq	.Lrw_get:16
	cmp.b	#MB_OP_SET, r0l
	beq	.Lrw_set:16
	cmp.b	#MB_OP_COMMIT, r0l
	beq	probe_commit_fram:16
	rts
.Lrw_get:
	mov.b	@er2, r0l
	rts
.Lrw_set:
	mov.b	r0h, @er2
	mov.b	r0h, r0l
	rts

probe_ops_ro:
	cmp.b	#MB_OP_GET, r0l
	bne	.Lro_done:16
	mov.b	#42, r0l
.Lro_done:
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC probe_desc_bool, MB_KIND_BOOL, 0, 0, 1, 1, 0, probe_ops_bool, "PROBE BOOL     "
	MENU_BUS_DESC probe_desc_enum, MB_KIND_ENUM | MB_FLAG_VFO_REFRESH, 1, 0, 2, 1, probe_enum_labels, probe_ops_enum, "PROBE ENUM     "
	MENU_BUS_DESC probe_desc_cb, MB_KIND_CALLBACK, 0, 0, 3, 1, 0, probe_ops_cb, "PROBE CB       "
	MENU_BUS_DESC probe_desc_ro, MB_KIND_INT | MB_FLAG_READ_ONLY, 42, 0, 255, 1, 0, probe_ops_ro, "PROBE RO       "

	.align 2
probe_enum_labels:
	.ascii "PICKER    "
	.ascii "UP-DN     "
	.ascii "HYBRID    "

probe_cb_labels:
	.ascii "<=1.5     "
	.ascii "<=1.8     "
	.ascii "<=2.0     "
	.ascii "MIN DIP   "
