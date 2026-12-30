; Menu Bus slots 17 & 18 (19-18 VMR DELAY / EX1918 and 19-19 VMR REPEATS / EX1919)
; adapters, delay/repeat config resolvers, and FRAM persistence for
; patches/voice-memory-repeat.
;
; FRAM layout (0x5ECC..0x5ED0, 4 B, schema v2):
;   +0  'W' (0x57, v2 tag)
;   +1  delay_preset: 0..18 (1s..10s in 1 s steps [5s default], 15s, 20s, 30s, 45s, 60s, 90s, 2m, 3m, 5m)
;   +2  repeat_limit: 0..10 (0 = INF [default], 1..10 = finite repeat count after initial play)
;   +3  ~(0x57 ^ delay_preset ^ repeat_limit)
;
; Backward-compatible cold-boot migration from schema v1:
;   +0  'V' (0x56), +1 0x01, +2 (repeat_limit << 4) | delay_v1, +3 ~packed
;   Remaps delay_v1: 0..4 unchanged, 5 (8s) -> 7, 6..15 (10s..5m) -> 9..18.
;
; MAIN RAM config cache at vmr_cfg (0xFF9598..0xFF959C, 4 B):
;   +0..+1  0x5644 ('VD') when loaded from FRAM
;   +2      delay_preset (0..18)
;   +3      repeat_limit (0..10)

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.align 2

	.global vmr_cfg_ensure_loaded
	.global vmr_effective_interval_seconds
	.global vmr_get_repeat_limit
	.global _vmr_delay_menu_ops
	.global _vmr_repeats_menu_ops
	.global vmr_delay_menu_desc
	.global vmr_repeats_menu_desc

	.equ VMR_CFG_RAM_MAGIC,    0x5644	; 'VD'
	.equ VMR_FRAM_ADDR,        0x5ecc
	.equ VMR_FRAM_TAG_V1,      0x56		; 'V' (legacy v1)
	.equ VMR_FRAM_VER_V1,      0x01
	.equ VMR_FRAM_TAG_V2,      0x57		; 'W' (v2)
	.equ VMR_DELAY_COUNT,      19
	.equ VMR_DELAY_DEFAULT,    4		; 5s
	.equ VMR_REPEATS_COUNT,    11		; 0=INF, 1..10
	.equ VMR_REPEATS_DEFAULT,  0		; INF

; ---------------------------------------------------------------------------
; Load persisted Menu 19-18/19-19 config into vmr_cfg+2..3 once per cold boot.
; Supports v2 records ('W') and migrates legacy v1 records ('V', 0x01).
; Preserves er3..er6 and SP. Clobbers er0..er2.
; ---------------------------------------------------------------------------
vmr_cfg_ensure_loaded:
	mov.w	@vmr_cfg:24, r0
	cmp.w	#VMR_CFG_RAM_MAGIC, r0
	beq	.Lel_done:16
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.w	#VMR_FRAM_ADDR, r1
	mov.w	#4, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l
	cmp.b	#VMR_FRAM_TAG_V2, r0l
	beq	.Lel_v2:8
	cmp.b	#VMR_FRAM_TAG_V1, r0l
	bne	.Lel_def:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#VMR_FRAM_VER_V1, r0l
	bne	.Lel_def:8
	mov.b	@(2:16, er7), r0l	; packed = (repeats << 4) | delay_v1
	mov.b	r0l, r0h
	not.b	r0h
	mov.b	@(3:16, er7), r1l
	cmp.b	r0h, r1l
	bne	.Lel_def:8
	mov.b	r0l, r0h
	and.b	#0x0f, r0l		; r0l = delay_v1 (0..15)
	shlr.b	#2, r0h
	shlr.b	#2, r0h			; r0h = repeats (0..15)
	cmp.b	#VMR_REPEATS_COUNT, r0h
	bhs	.Lel_def:8
	cmp.b	#5, r0l			; 0..4 (1s..5s) unchanged
	blo	.Lel_store:8
	beq	.Lel_v1_8s:8		; 5 (8s) -> 7 (+2)
	add.b	#3, r0l			; 6..15 (10s..5m) -> 9..18 (+3)
	bra	.Lel_store:8
.Lel_v1_8s:
	add.b	#2, r0l
	bra	.Lel_store:8
.Lel_v2:
	mov.b	@(1:16, er7), r0l	; delay (0..18)
	cmp.b	#VMR_DELAY_COUNT, r0l
	bhs	.Lel_def:8
	mov.b	@(2:16, er7), r0h	; repeats (0..10)
	cmp.b	#VMR_REPEATS_COUNT, r0h
	bhs	.Lel_def:8
	mov.b	#VMR_FRAM_TAG_V2, r1l
	xor.b	r0l, r1l
	xor.b	r0h, r1l
	not.b	r1l
	mov.b	@(3:16, er7), r1h
	cmp.b	r1l, r1h
	beq	.Lel_store:8
.Lel_def:
	mov.b	#VMR_DELAY_DEFAULT, r0l
	mov.b	#VMR_REPEATS_DEFAULT, r0h
.Lel_store:
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.b	r0l, @vmr_cfg+2:24
	mov.b	r0h, @vmr_cfg+3:24
	mov.w	#VMR_CFG_RAM_MAGIC, r0
	mov.w	r0, @vmr_cfg:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Persist current vmr_cfg+2..3 to FRAM 0x5ECC..0x5ED0 (4 B v2 record).
; Preserves er2..er6 and SP. Clobbers er0..er1.
; ---------------------------------------------------------------------------
vmr_cfg_save_fram:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.b	#VMR_FRAM_TAG_V2, r0l
	mov.b	r0l, @er7
	mov.b	@vmr_cfg+2:24, r0l
	cmp.b	#VMR_DELAY_COUNT, r0l
	blo	.Lsf_dok:8
	mov.b	#VMR_DELAY_DEFAULT, r0l
	mov.b	r0l, @vmr_cfg+2:24
.Lsf_dok:
	mov.b	@vmr_cfg+3:24, r0h
	cmp.b	#VMR_REPEATS_COUNT, r0h
	blo	.Lsf_rok:8
	mov.b	#VMR_REPEATS_DEFAULT, r0h
	mov.b	r0h, @vmr_cfg+3:24
.Lsf_rok:
	mov.b	r0l, @(1:16, er7)
	mov.b	r0h, @(2:16, er7)
	mov.b	#VMR_FRAM_TAG_V2, r1l
	xor.b	r0l, r1l
	xor.b	r0h, r1l
	not.b	r1l
	mov.b	r1l, @(3:16, er7)
	mov.w	#VMR_FRAM_ADDR, r1
	mov.w	#4, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Resolve configured listening-gap delay in seconds (1..300 s).
; Never accesses FRAM (uses RAM cache, falling back to default 5s if unloaded).
; Output: r0 = seconds. Preserves er1..er6 and SP. Clobbers er0.
; ---------------------------------------------------------------------------
vmr_effective_interval_seconds:
	mov.w	@vmr_cfg:24, r0
	cmp.w	#VMR_CFG_RAM_MAGIC, r0
	bne	.Lvi_def:8
	mov.b	@vmr_cfg+2:24, r0l
	cmp.b	#VMR_DELAY_COUNT, r0l
	blo	.Lvi_lookup:8
.Lvi_def:
	mov.b	#VMR_DELAY_DEFAULT, r0l
.Lvi_lookup:
	extu.w	r0
	extu.l	er0
	shll.l	#1, er0
	add.l	#vmr_delay_secs_table, er0
	mov.w	@er0, r0
	rts

; ---------------------------------------------------------------------------
; Resolve configured repeat limit (0 = INF, 1..10 = finite repeats).
; Never accesses FRAM (uses RAM cache, falling back to INF if unloaded).
; Output: r0l = repeat limit (0..10). Preserves er1..er6 and SP. Clobbers r0.
; ---------------------------------------------------------------------------
vmr_get_repeat_limit:
	mov.w	@vmr_cfg:24, r0
	cmp.w	#VMR_CFG_RAM_MAGIC, r0
	bne	.Lvr_def:8
	mov.b	@vmr_cfg+3:24, r0l
	cmp.b	#VMR_REPEATS_COUNT, r0l
	blo	.Lvr_done:8
.Lvr_def:
	mov.b	#VMR_REPEATS_DEFAULT, r0l
.Lvr_done:
	rts

; ---------------------------------------------------------------------------
; Menu Bus ABI 1 callback (Menu 19-18 VMR DELAY / CAT EX1918).
; Preserves er4..er6 and SP; clobbers er0..er3 and CCR.
; ---------------------------------------------------------------------------
_vmr_delay_menu_ops:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	vmr_cfg_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Ldmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Ldmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Ldmo_get:8
	bsr	vmr_cfg_save_fram:16
	bra	.Ldmo_get:8
.Ldmo_set:
	cmp.b	#VMR_DELAY_COUNT, r0h
	bhs	.Ldmo_get:8
	mov.b	r0h, @vmr_cfg+2:24
.Ldmo_get:
	mov.b	@vmr_cfg+2:24, r0l
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Menu Bus ABI 1 callback (Menu 19-19 VMR REPEATS / CAT EX1919).
; Preserves er4..er6 and SP; clobbers er0..er3 and CCR.
; ---------------------------------------------------------------------------
_vmr_repeats_menu_ops:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	vmr_cfg_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lrmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lrmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lrmo_get:8
	bsr	vmr_cfg_save_fram:16
	bra	.Lrmo_get:8
.Lrmo_set:
	cmp.b	#VMR_REPEATS_COUNT, r0h
	bhs	.Lrmo_get:8
	mov.b	r0h, @vmr_cfg+3:24
.Lrmo_get:
	mov.b	@vmr_cfg+3:24, r0l
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC vmr_delay_menu_desc, MB_KIND_ENUM, 4, 0, 18, 1, vmr_delay_labels, _vmr_delay_menu_ops, "VMR DELAY      "
	.align 2
	MENU_BUS_DESC vmr_repeats_menu_desc, MB_KIND_ENUM, 0, 0, 10, 1, vmr_repeats_labels, _vmr_repeats_menu_ops, "VMR REPEATS    "
	.align 2
vmr_delay_labels:
	.ascii "1s        "
	.ascii "2s        "
	.ascii "3s        "
	.ascii "4s        "
	.ascii "5s        "
	.ascii "6s        "
	.ascii "7s        "
	.ascii "8s        "
	.ascii "9s        "
	.ascii "10s       "
	.ascii "15s       "
	.ascii "20s       "
	.ascii "30s       "
	.ascii "45s       "
	.ascii "60s       "
	.ascii "90s       "
	.ascii "2m        "
	.ascii "3m        "
	.ascii "5m        "
	.align 2
vmr_repeats_labels:
	.ascii "INF       "
	.ascii "1         "
	.ascii "2         "
	.ascii "3         "
	.ascii "4         "
	.ascii "5         "
	.ascii "6         "
	.ascii "7         "
	.ascii "8         "
	.ascii "9         "
	.ascii "10        "
	.align 2
vmr_delay_secs_table:
	.word 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 15, 20, 30, 45, 60, 90, 120, 180, 300
