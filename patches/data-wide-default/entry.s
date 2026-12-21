; FT-891 MAIN 01-10: Configurable DATA Mode Default IF Width (patches/data-wide-default).
;
; Menu 19-07 DATA WIDTH (CAT EX1907, MB_FLAG_VFO_REFRESH):
;   0 = 500Hz  (stock code 9)     4 = 1700Hz (code 13)
;   1 = 800Hz  (code 10)          5 = 2000Hz (code 14)
;   2 = 1200Hz (code 11)          6 = 2400Hz (code 15)
;   3 = 1400Hz (code 12)          7 = 3000Hz (code 16, default)
;
; Leaves NAR narrow fallback at stock 300 Hz (code 5) and preserves manual WDH
; overrides cleanly. Committing Menu 19-07 or writing CAT EX1907x; sets
; MB_FLAG_VFO_REFRESH so DSP filter width updates live.

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.align 2

	.global _dw_wdh_off, _dw_store_normal, _dw_cat_sh_store
	.global _dw_menu_ops, dw_menu_desc

	.equ DW_RAM_MAGIC, 0x4457      ; 'DW'
	.equ DW_FRAM_ADDR, 0x5b6e
	.equ DW_FRAM_MAGIC, 0xa6
	.equ DW_DEFAULT_PRESET, 7      ; 3000Hz (code 16)

; Load persisted Menu 19-07 preset (0..7) into dw_cfg+2 once per cold boot.
; Preserves er3..er6. Clobbers er0..er2.
dw_ensure_loaded:
	mov.w	@dw_cfg:24, r0
	cmp.w	#DW_RAM_MAGIC, r0
	beq	.Lel_done:8
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.w	#DW_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l
	cmp.b	#DW_FRAM_MAGIC, r0l
	bne	.Lel_def:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#8, r0l
	blo	.Lel_store:8
.Lel_def:
	mov.b	#DW_DEFAULT_PRESET, r0l
.Lel_store:
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.b	r0l, @dw_cfg+2:24
	mov.w	#DW_RAM_MAGIC, r0
	mov.w	r0, @dw_cfg:24
.Lel_done:
	rts

dw_save_fram:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.b	#DW_FRAM_MAGIC, r0l
	mov.b	r0l, @er7
	mov.b	@dw_cfg+2:24, r0l
	mov.b	r0l, @(1:16, er7)
	mov.w	#DW_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; Return configured DATA normal width code (9..16) in r0l.
; Preserves er1..er6.
dw_get_code:
	stm.l	er1-er3, @-er7
	bsr	dw_ensure_loaded:16
	mov.b	@dw_cfg+2:24, r0l
	cmp.b	#8, r0l
	blo	.Lcode_ok:8
	mov.b	#DW_DEFAULT_PRESET, r0l
.Lcode_ok:
	add.b	#9, r0l
	ldm.l	@er7+, er1-er3
	rts

; Hook at data_width_selector WDH-off path (0x01f62c jmp _dw_wdh_off).
; Returns width code in r1l. Preserves r1h, er2..er6.
_dw_wdh_off:
	btst	#2, @cw_narrow_flags:24	; DATA NAR engaged?
	beq	.Lwdh_norm:8
	mov.b	#5, r1l			; stock 300 Hz narrow fallback
	rts
.Lwdh_norm:
	bsr	dw_get_code:16
	mov.b	r0l, r1l
	rts

; Hook replacing 8-byte `mov.b #9, @0xff209f:32` at filter_reset (0x0033f6)
; and function_reset_to_default (0x004864). Fully register-transparent.
_dw_store_normal:
	mov.l	er0, @-er7
	stc	ccr, r0l
	mov.w	r0, @-er7
	bsr	dw_get_code:16
	mov.b	r0l, @data_normal_width:24
	mov.w	@er7+, r0
	ldc	r0l, ccr
	mov.l	@er7+, er0
	rts

; Hook replacing 16-byte RMW of 0xff209f in CAT SH handler (0x01ccce..0x01ccdd).
; On SH0000; reset, stock reaches 0x01ccce with r3 == 0; explicit SH0010..SH0017
; reaches 0x01ccce with r3 != 0 and validated width code in r0l.
_dw_cat_sh_store:
	cmp.w	#0, r3
	bne	.Lsh_keep:8
	bsr	dw_get_code:16
.Lsh_keep:
	mov.b	@data_normal_width:24, r0h
	and.b	#0xe0, r0h
	or.b	r0h, r0l
	mov.b	r0l, @data_normal_width:24
	rts

_dw_menu_ops:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	dw_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lmo_get:8
	bsr	dw_save_fram:16
	; Keep stored normal width byte synced when WDH is currently OFF.
	btst	#1, @data_filter_flags:24
	bne	.Lmo_get:8
	bsr	dw_get_code:16
	mov.b	@data_normal_width:24, r0h
	and.b	#0xe0, r0h
	or.b	r0h, r0l
	mov.b	r0l, @data_normal_width:24
	bra	.Lmo_get:8
.Lmo_set:
	cmp.b	#8, r0h
	bhs	.Lmo_get:8
	mov.b	r0h, @dw_cfg+2:24
.Lmo_get:
	mov.b	@dw_cfg+2:24, r0l
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC dw_menu_desc, MB_KIND_ENUM | MB_FLAG_VFO_REFRESH, 7, 0, 7, 1, dw_menu_labels, _dw_menu_ops, "DATA WIDTH     "
	.align 2
dw_menu_labels:
	.ascii	"500Hz     "
	.ascii	"800Hz     "
	.ascii	"1200Hz    "
	.ascii	"1400Hz    "
	.ascii	"1700Hz    "
	.ascii	"2000Hz    "
	.ascii	"2400Hz    "
	.ascii	"3000Hz    "
