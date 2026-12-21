; Menu Bus slot 7 (19-08 SWR HOLD, EX1908) adapter and FRAM config for patches/swr-hold.
	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.align 2

	.global sh_ensure_loaded, sh_get_hold_ms, _sh_menu_ops, swr_hold_menu_desc

	.equ SH_RAM_MAGIC, 0x5348     ; 'SH'
	.equ SH_FRAM_ADDR, 0x5b70
	.equ SH_FRAM_MAGIC, 0xa3
	.equ SH_DEFAULT_PRESET, 3     ; 10s

; Load persisted Menu 19-08 preset into sh_cfg+2 once per cold boot.
; Preserves er3..er6. Clobbers er0..er2.
sh_ensure_loaded:
	mov.w @sh_cfg:24, r0
	cmp.w #SH_RAM_MAGIC, r0
	beq .Lel_done
	mov.l er3, @-er7
	sub.l #4, er7
	mov.w #SH_FRAM_ADDR, r1
	mov.w #2, r2
	mov.l er7, er3
	jsr @fram_read_block:24
	mov.b @er7, r0l
	cmp.b #SH_FRAM_MAGIC, r0l
	bne .Lel_def
	mov.b @(1:16, er7), r0l
	cmp.b #5, r0l
	blo .Lel_store
.Lel_def:
	mov.b #SH_DEFAULT_PRESET, r0l
.Lel_store:
	add.l #4, er7
	mov.l @er7+, er3
	mov.b r0l, @sh_cfg+2:24
	mov.w #SH_RAM_MAGIC, r0
	mov.w r0, @sh_cfg:24
.Lel_done:
	rts

sh_save_fram:
	mov.l er2, @-er7
	mov.l er3, @-er7
	sub.l #4, er7
	mov.b #SH_FRAM_MAGIC, r0l
	mov.b r0l, @er7
	mov.b @sh_cfg+2:24, r0l
	mov.b r0l, @(1:16, er7)
	mov.w #SH_FRAM_ADDR, r1
	mov.w #2, r2
	mov.l er7, er3
	jsr @fram_write_block:24
	add.l #4, er7
	mov.l @er7+, er3
	mov.l @er7+, er2
	rts

; Return configured hold duration in ms in r0 (0, 3000, 5000, 10000, 15000).
; Preserves er1..er6.
sh_get_hold_ms:
	sub.l er0, er0
	mov.b @sh_cfg+2:24, r0l
	cmp.b #5, r0l
	blo .Lhold_ok
	mov.b #SH_DEFAULT_PRESET, r0l
.Lhold_ok:
	shll.l #1, er0
	add.l #sh_hold_ms_table, er0
	mov.w @er0, r0
	rts

_sh_menu_ops:
	mov.l er2, @-er7
	mov.l er3, @-er7
	mov.w r0, @-er7
	bsr sh_ensure_loaded:16
	mov.w @er7+, r0
	cmp.b #MB_OP_GET, r0l
	beq .Lmo_get
	cmp.b #MB_OP_SET, r0l
	beq .Lmo_set
	cmp.b #MB_OP_COMMIT, r0l
	bne .Lmo_get
	bsr sh_save_fram:16
	bra .Lmo_get
.Lmo_set:
	cmp.b #5, r0h
	bhs .Lmo_get
	mov.b r0h, @sh_cfg+2:24
	mov.b r0h, r0h
	bne .Lmo_get
	sub.l er0, er0
	mov.l er0, @state:24
.Lmo_get:
	mov.b @sh_cfg+2:24, r0l
	mov.l @er7+, er3
	mov.l @er7+, er2
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC swr_hold_menu_desc, MB_KIND_ENUM, 3, 0, 4, 1, sh_menu_labels, _sh_menu_ops, "SWR HOLD       "
	.align 2
sh_menu_labels:
	.ascii "OFF       "
	.ascii "3s        "
	.ascii "5s        "
	.ascii "10s       "
	.ascii "15s       "
	.align 2
sh_hold_ms_table:
	.word 0, 3000, 5000, 10000, 15000
