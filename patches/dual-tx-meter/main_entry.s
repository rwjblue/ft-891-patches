; FT-891 MAIN 01-10: Dual TX Meter payload encoder & Menu 19-14 handler (patches/dual-tx-meter).
;
; Addresses #5 and #293. Hooked at 0x022f94 (jsr panel_format_status_badge at
; the tail of panel_build_operating_payload). Completely disjoint from
; fventuri/891flash voltmeter (0x022280 hook, payload offsets 180..181) and all
; key-bus patches.
;
; Menu 19-14 DUAL TX MTR / CAT EX1914 (menu-bus slot 13 @ 0x51034):
;   0 = AUTO (default: PO->SWR, ALC->PO, SWR->PO, COMP->ALC, ID->PO)
;   1 = PO   (scale 0: tx_meter_po_bar @ 0xff2402)
;   2 = ALC  (scale 1: tx_meter_alc @ 0xff2447)
;   3 = SWR  (scale 2: tx_meter_swr_bar @ 0xff2448)
;   4 = COMP (scale 3: stock meter_calc_comp @ 0x02b79a)
;   5 = ID   (scale 4: tx_meter_id @ 0xff244a)
;
; Wire contract (0x20 operating-screen payload offsets 168..169):
;   MAIN 0xff253c -> PANEL 0xff2a03 (op_tx_meter2_mode):
;     bit 7     = 1 when TX secondary meter is active, 0 on RX / alignment
;     bits 2..0 = secondary scale (0=PO, 1=ALC, 2=SWR, 3=COMP, 4=ID)
;   MAIN 0xff253d -> PANEL 0xff2a04 (op_tx_meter2_value):
;     0..255 live TX bar reading (0 when hardware PTT is unkeyed or tuner muted)
;
; Scratch RAM (0xff9594..0xff9597, 4 B):
;   0xff9594..0xff9595  cold-boot magic 0x4454 ('DT')
;   0xff9596            active Menu 19-14 setting (0..5)
;   0xff9597            pad
;
; Persisted FRAM (0x5b7e..0x5b7f, 2 B):
;   [magic 0xab, setting 0..5]; defaults to 0 (AUTO) on erased/corrupt FRAM.
;
; Calling convention at 0x022f94:
;   Input:  er3 = payload + 162 (0xff2536 on hardware; 6-byte status badge slot)
;   Preserves er0..er6; calls stock panel_format_status_badge first.

	.h8300sx
	.include "include/menu_bus.inc"
	.section .text
	.align 2

	.equ DTM_RAM_MAGIC,  0x4454	; 'DT'
	.equ DTM_FRAM_ADDR,  0x5b7e
	.equ DTM_FRAM_MAGIC, 0xab
	.equ DTM_CFG_COUNT,  6		; 0=AUTO, 1=PO, 2=ALC, 3=SWR, 4=COMP, 5=ID

	.global _dtm_main_hook
	.global _dtm_menu_ops
	.global dtm_menu_desc

; ---------------------------------------------------------------------------
; Helper: dtm_ensure_loaded
;   Lazy-loads persisted Menu 19-14 setting (0..5) from FRAM 0x5b7e..0x5b7f
;   once per cold boot. Defaults to 0 (AUTO) on erased or out-of-range FRAM.
;   Preserves: er2..er6, er7. Clobbers: er0, er1.
; ---------------------------------------------------------------------------
dtm_ensure_loaded:
	mov.w	@dtm_cfg:24, r0
	cmp.w	#DTM_RAM_MAGIC, r0
	beq	.Lel_done:8

	mov.l	er2, @-er7
	mov.l	er3, @-er7
	sub.l	#4, er7			; 2 B stack buffer (4-byte aligned)
	mov.w	#DTM_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_read_block:24

	mov.b	@er7, r0l
	cmp.b	#DTM_FRAM_MAGIC, r0l
	bne	.Lel_default:8
	mov.b	@(1:16, er7), r0l
	cmp.b	#DTM_CFG_COUNT, r0l
	blo	.Lel_store:8
.Lel_default:
	sub.b	r0l, r0l		; default 0 = AUTO
.Lel_store:
	mov.b	r0l, @dtm_cfg+2:24
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.l	@er7+, er2

	mov.w	#DTM_RAM_MAGIC, r0
	mov.w	r0, @dtm_cfg:24
.Lel_done:
	rts

; ---------------------------------------------------------------------------
; Helper: dtm_save_fram
;   Persists [0xab, r0l] to FRAM 0x5b7e..0x5b7f.
;   Input: r0l = setting (0..5).
;   Preserves: er2..er6, er7. Clobbers: er0, er1.
; ---------------------------------------------------------------------------
dtm_save_fram:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	sub.l	#4, er7
	mov.b	#DTM_FRAM_MAGIC, r1l
	mov.b	r1l, @er7
	mov.b	r0l, @(1:16, er7)
	mov.w	#DTM_FRAM_ADDR, r1
	mov.w	#2, r2
	mov.l	er7, er3
	jsr	@fram_write_block:24
	add.l	#4, er7
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	rts

; ---------------------------------------------------------------------------
; Menu Bus slot 13 (19-14 DUAL TX MTR, EX1914): _dtm_menu_ops
;   Preserves er2..er6, er7.
; ---------------------------------------------------------------------------
_dtm_menu_ops:
	mov.w	r0, @-er7
	bsr	dtm_ensure_loaded:16
	mov.w	@er7+, r0

	cmp.b	#MB_OP_GET, r0l
	beq	.Lmo_get:8
	cmp.b	#MB_OP_SET, r0l
	beq	.Lmo_set:8
	cmp.b	#MB_OP_COMMIT, r0l
	bne	.Lmo_get:8

	mov.b	@dtm_cfg+2:24, r0l
	bsr	dtm_save_fram:16
	bra	.Lmo_get:8

.Lmo_set:
	cmp.b	#DTM_CFG_COUNT, r0h
	bhs	.Lmo_get:8
	mov.b	r0h, @dtm_cfg+2:24

.Lmo_get:
	mov.b	@dtm_cfg+2:24, r0l
	rts

; ---------------------------------------------------------------------------
; Hook: _dtm_main_hook (0x022f94 inside panel_build_operating_payload)
;   Wraps stock panel_format_status_badge, then writes [mode, bar] to
;   payload offsets 168..169 (@(6, er3) and @(7, er3)).
; ---------------------------------------------------------------------------
_dtm_main_hook:
	mov.l	er3, @-er7
	jsr	@panel_format_status_badge:24
	mov.l	@er7+, er3

	mov.l	er0, @-er7
	mov.l	er1, @-er7

	sub.w	r0, r0			; r0h = mode (0), r0l = value (0)

	; Keep alignment/service mode 100% stock
	mov.b	@radio_mode_flags:24, r1l
	btst	#7, r1l
	bne	.Ldtm_main_write:16

	; Only emit secondary meter while TX display is active
	mov.b	@wait_display_flags:24, r1l
	btst	#7, r1l
	beq	.Ldtm_main_write:16

	; Lazy-load Menu 19-14 setting once per cold boot (preserves er2..er6)
	bsr	dtm_ensure_loaded:16
	sub.w	r0, r0			; restore r0h = 0, r0l = 0

	mov.b	@dtm_cfg+2:24, r1l
	cmp.b	#0, r1l
	beq	.Ldtm_auto:8
	cmp.b	#DTM_CFG_COUNT, r1l
	bhs	.Ldtm_auto:8

	; Explicit choice 1..5 -> PANEL scale 0..4 (PO/ALC/SWR/COMP/ID)
	dec.b	r1l
	bra	.Ldtm_have_scale:8

.Ldtm_auto:
	; Select smart automatic pair from effective primary scale (0..4)
	mov.b	@panel_meter_mode_byte:24, r1l
	and.b	#0x07, r1l
	cmp.b	#0, r1l
	beq	.Ldtm_auto_swr:8
	cmp.b	#3, r1l
	beq	.Ldtm_auto_alc:8
	cmp.b	#5, r1l
	bcc	.Ldtm_main_write:16	; >= 5: stay disabled (0, 0)
	sub.b	r1l, r1l		; ALC(1), SWR(2), ID(4) -> PO(0)
	bra	.Ldtm_have_scale:8
.Ldtm_auto_swr:
	mov.b	#2, r1l			; PO(0) -> SWR(2)
	bra	.Ldtm_have_scale:8
.Ldtm_auto_alc:
	mov.b	#1, r1l			; COMP(3) -> ALC(1)

.Ldtm_have_scale:
	; r1l = secondary scale (0..4); encode mode byte = 0x80 | scale
	mov.b	r1l, r0h
	or.b	#0x80, r0h

	; Match stock operating-payload value gating (tuner mute + hardware PTT)
	mov.b	@tuner_active_flags:24, r1h
	btst	#1, r1h
	bne	.Ldtm_main_write:16
	mov.b	@io_phdr:24, r1h
	btst	#2, r1h
	beq	.Ldtm_main_write:16

	; Read live bar reading for secondary scale r1l (0..4) into r0l
	cmp.b	#0, r1l
	beq	.Ldtm_val_po:8
	cmp.b	#1, r1l
	beq	.Ldtm_val_alc:8
	cmp.b	#2, r1l
	beq	.Ldtm_val_swr:8
	cmp.b	#3, r1l
	beq	.Ldtm_val_comp:8

	; Scale 4: ID
	mov.b	@tx_meter_id:24, r0l
	bra	.Ldtm_main_write:8

.Ldtm_val_po:
	mov.b	@tx_meter_po_bar:24, r0l
	bra	.Ldtm_main_write:8

.Ldtm_val_alc:
	mov.b	@tx_meter_alc:24, r0l
	bra	.Ldtm_main_write:8

.Ldtm_val_swr:
	mov.b	@tx_meter_swr_bar:24, r0l
	bra	.Ldtm_main_write:8

.Ldtm_val_comp:
	mov.l	er2, @-er7
	mov.l	er3, @-er7
	stm.l	er4-er6, @-er7
	jsr	@meter_calc_comp:24
	ldm.l	@er7+, er4-er6
	mov.l	@er7+, er3
	mov.l	@er7+, er2
	mov.b	#0x83, r0h		; restore active | COMP (3)

.Ldtm_main_write:
	mov.b	r0h, @(6:16, er3)	; payload offset 168 (0xff253c)
	mov.b	r0l, @(7:16, er3)	; payload offset 169 (0xff253d)

	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts

; ---------------------------------------------------------------------------
; Menu Bus descriptor & enum labels (.rodata)
; ---------------------------------------------------------------------------
	.section .rodata
	.align 2
	MENU_BUS_DESC dtm_menu_desc, MB_KIND_ENUM, 0, 0, 5, 1, dtm_menu_labels, _dtm_menu_ops, "DUAL TX MTR    "
	.align 2
dtm_menu_labels:
	.ascii	"AUTO      "
	.ascii	"PO        "
	.ascii	"ALC       "
	.ascii	"SWR       "
	.ascii	"COMP      "
	.ascii	"ID        "
