; FT-891 MAIN 01-10: Configurable Per-Band Filter & DSP Preserve (patches/band-filters).
;
; Menu 19-06 BAND FILTERS (CAT EX1906):
;   0 = OFF      Stock filter_reset (0x00324a) on every band change / [A/B] swap
;                (also enables Service Alignment Mode without reflashing)
;   1 = SFT+WDH  Preserve per-band IF WIDTH (normal & narrow) and IF SHIFT across
;                SSB, CW, RTTY, and DATA while letting stock reset Clarifier/XIT,
;                DNR, Contour, Notch/DNF, and CW APF
;   2 = ALL      (default) Preserve all filter, DSP, and Clarifier state across
;                band changes and [A/B] swaps (identical to band-filters 1.0.0)
;
; Hooks both callers of stock filter_reset (0x003202 and 0x00323c) while
; leaving stock filter_reset (0x00324a) untouched.

	.h8300sx
	.include "include/menu_bus.inc"
	.text
	.align 2

	.global _bf_filter_reset, _bf_menu_ops, bf_menu_desc

	.equ BF_RAM_MAGIC, 0x4246      ; 'BF'
	.equ BF_FRAM_ADDR, 0x5b6c
	.equ BF_FRAM_MAGIC, 0xa5
	.equ BF_DEFAULT_MODE, 2        ; ALL

; Load persisted mode (0..2) into bf_cfg+2 once per cold boot.
; Preserves er3..er6. Clobbers er0..er2.
bf_ensure_loaded:
	mov.w	@bf_cfg:24, r0
	cmp.w	#BF_RAM_MAGIC, r0
	beq	.Lel_done:8
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.w	#BF_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24
	mov.b	@er7, r0l
	cmp.b	#BF_FRAM_MAGIC, r0l
	bne	.Lel_def:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#3, r0l
	blo	.Lel_store:8
.Lel_def:
	mov.b	#BF_DEFAULT_MODE, r0l
.Lel_store:
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.b	r0l, @bf_cfg+2:24
	mov.w	#BF_RAM_MAGIC, r0
	mov.w	r0, @bf_cfg:24
.Lel_done:
	rts

bf_save_fram:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.b	#BF_FRAM_MAGIC, r0l
	mov.b	r0l, @er7
	mov.b	@bf_cfg+2:24, r0l
	mov.b	r0l, @(1:16, er7)
	mov.w	#BF_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; Hook replacing jsr 0x00324a at 0x003202 and 0x00323c.
; Preserves er0..er6 cleanly on preserve paths; delegates to stock when OFF/SFT+WDH.
_bf_filter_reset:
	btst	#0, @vfo_synth_flags:24	; cold-boot preserve bit
	bne	.Lfr_ret:16
	stm.l	er0-er3, @-er7
	bsr	bf_ensure_loaded:16
	mov.b	@bf_cfg+2:24, r0l
	cmp.b	#2, r0l
	bhs	.Lfr_all:16		; mode 2 (ALL): preserve everything
	mov.b	r0l, r0l
	beq	.Lfr_off:16		; mode 0 (OFF): run stock filter_reset

	; mode 1 (SFT+WDH): snapshot 4 mode blocks (SSB/CW/RTTY/DATA) x 5 B = 20 B
	sub.l	#20, er7
	mov.l	#ssb_filter_block, er1
	mov.l	er7, er2
	mov.b	#4, r3l
.Lsnap:
	mov.b	@(1:16, er1), r0l
	and.b	#0x03, r0l		; WDH (bit 1) + SFT (bit 0)
	mov.b	r0l, @er2+
	mov.b	@(6:16, er1), r0l	; narrow width
	mov.b	r0l, @er2+
	mov.b	@(7:16, er1), r0l	; normal width
	mov.b	r0l, @er2+
	mov.b	@(8:16, er1), r0l	; shift hi
	mov.b	r0l, @er2+
	mov.b	@(9:16, er1), r0l	; shift lo
	mov.b	r0l, @er2+
	add.l	#10, er1
	dec.b	r3l
	bne	.Lsnap:8

	jsr	@stock_filter_reset:24

	mov.l	#ssb_filter_block, er1
	mov.l	er7, er2
	mov.b	#4, r3l
.Lrest:
	mov.b	@er2+, r0l
	mov.b	@(1:16, er1), r0h
	and.b	#0xfc, r0h
	or.b	r0l, r0h
	mov.b	r0h, @(1:16, er1)
	mov.b	@er2+, r0l
	mov.b	r0l, @(6:16, er1)
	mov.b	@er2+, r0l
	mov.b	r0l, @(7:16, er1)
	mov.b	@er2+, r0l
	mov.b	r0l, @(8:16, er1)
	mov.b	@er2+, r0l
	mov.b	r0l, @(9:16, er1)
	add.l	#10, er1
	dec.b	r3l
	bne	.Lrest:8

	add.l	#20, er7
.Lfr_all:
	ldm.l	@er7+, er0-er3
.Lfr_ret:
	rts

.Lfr_off:
	ldm.l	@er7+, er0-er3
	jmp	@stock_filter_reset:24

_bf_menu_ops:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	bf_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lmo_get:8
	bsr	bf_save_fram:16
	bra	.Lmo_get:8
.Lmo_set:
	cmp.b	#3, r0h
	bhs	.Lmo_get:8
	mov.b	r0h, @bf_cfg+2:24
.Lmo_get:
	mov.b	@bf_cfg+2:24, r0l
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC bf_menu_desc, MB_KIND_ENUM, 2, 0, 2, 1, bf_menu_labels, _bf_menu_ops, "BAND FILTERS   "
	.align 2
bf_menu_labels:
	.ascii	"OFF       "
	.ascii	"SFT+WDH   "
	.ascii	"ALL       "
