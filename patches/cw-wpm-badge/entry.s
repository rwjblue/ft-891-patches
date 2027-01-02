; FT-891 MAIN 01-10: Live CW Keyer Speed (WPM) Badge (patches/cw-wpm-badge).
;
; Badge Bus slot 4 (0x4D010): _cwb_badge
;   - Active only in CW (2) and CW-R (3) operating modes (synth_rx_mode_id).
;   - Hidden when Menu 19-33 CW WPM BADGE is OFF, on non-CW modes, or if
;     cw_key_speed_wpm (0xFF8D18) is outside 4..60 WPM.
;   - Two-row non-inverted plain readout:
;       ER0 = 0x80 'W' 'P' 'M'
;       ER1 = 0xA0 <tens> <ones> ' ' (10..60 WPM) or 0x80 ' ' <ones> ' ' (4..9)
;       ER2 = 0 (always require both rows; never show bare numeric speed alone).
;   - Preserves ER4..ER7 per Badge Bus ABI 1.
;
; Menu Bus slot 32 (19-33 CW WPM BADGE, CAT EX1933 @ 0x51080):
;   0 = OFF, 1 = ON (default).
;
; Scratch RAM (0xFF9984..0xFF9987, 4 B):
;   0xFF9984..0xFF9985  cwb_ram_magic (uint16_t: 0x4357 'CW' cold-boot guard)
;   0xFF9986            cwb_enabled   (uint8_t: 0 = OFF, 1 = ON)
;   0xFF9987            pad
;
; Persisted FRAM (0x5EDE..0x5EDF, 2 B):
;   [magic 0xA6, enabled 0|1]; defaults to 1 (ON) on erased/corrupt FRAM.

	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.equ CWB_FRAM_ADDR,  0x5ede
	.equ CWB_FRAM_MAGIC, 0xa6
	.equ CWB_RAM_MAGIC,  0x4357	; 'CW'

	.global _cwb_badge
	.global _cwb_menu_ops
	.global cwb_menu_desc

; ---------------------------------------------------------------------------
; Helper: cwb_ensure_loaded
;   Lazy-loads persisted enabled flag from FRAM 0x5EDE..0x5EDF once per boot.
;   Defaults to 1 (ON) when magic != 0xA6 or value > 1.
;   Preserves: er2, er4..er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
cwb_ensure_loaded:
	mov.w	@cwb_ram_magic:24, r0
	cmp.w	#CWB_RAM_MAGIC, r0
	beq	.Lel_done:8

	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.w	#CWB_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#CWB_FRAM_MAGIC, r0l
	bne	.Lel_default:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#2, r0l
	blo	.Lel_store:8
.Lel_default:
	mov.b	#1, r0l			; default ON on fresh flash
.Lel_store:
	mov.b	r0l, @cwb_enabled:24
	add.l	#4, er7
	mov.l	@er7+, er2

	mov.w	#CWB_RAM_MAGIC, r0
	mov.w	r0, @cwb_ram_magic:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: cwb_save_fram
;   Persists [0xA6, r0l] to FRAM 0x5EDE..0x5EDF.
;   Preserves: er2, er4..er6. Clobbers: er0, er1, er3.
; ---------------------------------------------------------------------------
cwb_save_fram:
	mov.l	er2, @-er7
	sub.l	#4, er7
	mov.b	#CWB_FRAM_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	r0l, @(1:16, er7)
	mov.w	#CWB_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Badge Bus slot 4 (0x4D010): _cwb_badge
;   Input:  r0l = 0 (RX) or 0x10 (TX).
;   Output: ER0 = top row (or 0 to withdraw), ER1 = bottom row, ER2 = 0.
;   Preserves: er4..er7.
; ---------------------------------------------------------------------------
_cwb_badge:
	bsr	cwb_ensure_loaded:16
	mov.b	@cwb_enabled:24, r0l
	beq	.Lbg_off:8

	mov.b	@synth_rx_mode_id:24, r0l
	and.b	#0x0e, r0l
	cmp.b	#2, r0l			; CW (2) or CW-R (3) only
	bne	.Lbg_off:8

	mov.b	@cw_key_speed_wpm:24, r0l
	cmp.b	#4, r0l
	blo	.Lbg_off:8
	cmp.b	#60, r0l
	bhi	.Lbg_off:8

	cmp.b	#10, r0l
	blo	.Lbg_single:8

	extu.w	r0
	mov.b	#10, r1l
	divxu.b	r1l, r0			; r0l = tens (1..6), r0h = ones (0..9)
	mov.l	#0xa0303020, er1	; plain 2-char centered: 0xA0 '0' '0' ' '
	add.b	r0h, r1h		; byte 2 = '0' + ones
	mov.w	e1, r2
	add.b	r0l, r2l		; byte 1 = '0' + tens
	mov.w	r2, e1
	bra	.Lbg_emit:8

.Lbg_single:
	mov.l	#0x80203020, er1	; plain 3-char centered: 0x80 ' ' '0' ' '
	add.b	r0l, r1h		; byte 2 = '0' + wpm

.Lbg_emit:
	mov.l	#0x8057504d, er0	; plain 3-char: 0x80 'W' 'P' 'M'
	sub.l	er2, er2		; no single-row compact fallback
	rts

.Lbg_off:
	sub.l	er0, er0
	rts

; ---------------------------------------------------------------------------
; Menu Bus slot 32 (19-33 CW WPM BADGE, CAT EX1933): _cwb_menu_ops
;   Preserves er2..er6 and er7.
; ---------------------------------------------------------------------------
_cwb_menu_ops:
	mov.l	er3, @-er7
	mov.w	r0, @-er7
	bsr	cwb_ensure_loaded:16
	mov.w	@er7+, r0
	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	beq	.Lmo_commit:8
	mov.l	@er7+, er3
	rts
.Lmo_get:
	mov.b	@cwb_enabled:24, r0l
	mov.l	@er7+, er3
	rts
.Lmo_set:
	mov.b	r0h, r0l
	beq	.Lmo_store:8
	mov.b	#1, r0l
.Lmo_store:
	mov.b	r0l, @cwb_enabled:24
	mov.l	@er7+, er3
	rts
.Lmo_commit:
	mov.b	@cwb_enabled:24, r0l
	bsr	cwb_save_fram:16
	mov.b	@cwb_enabled:24, r0l
	mov.l	@er7+, er3
	rts

; ---------------------------------------------------------------------------
; Menu Bus descriptor (.rodata)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC cwb_menu_desc, MB_KIND_BOOL, 1, 0, 1, 1, 0, _cwb_menu_ops, "CW WPM BADGE   "
