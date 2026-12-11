; FT-891 MAIN 01-10: Dual TX Meter payload encoder (patches/dual-tx-meter).
;
; Addresses #5. Hooked at 0x022f94 (jsr panel_format_status_badge at the tail
; of panel_build_operating_payload). Completely disjoint from fventuri/891flash
; voltmeter (0x022280 hook, payload offsets 180..181) and all key-bus patches.
;
; Wire contract (0x20 operating-screen payload offsets 168..169):
;   MAIN 0xff253c -> PANEL 0xff2a03 (op_tx_meter2_mode):
;     bit 7   = 1 when TX secondary meter is active, 0 on RX / alignment
;     bits 2..0 = secondary scale (0=PO, 1=ALC, 2=SWR, 3=COMP, 4=ID)
;   MAIN 0xff253d -> PANEL 0xff2a04 (op_tx_meter2_value):
;     0..255 live TX bar reading (0 when hardware PTT is unkeyed or tuner muted)
;
; Smart automatic pairing against panel_meter_mode_byte & 0x07:
;   0 (PO)   -> 2 (SWR)  from tx_meter_swr_bar (0xff2448)
;   1 (ALC)  -> 0 (PO)   from tx_meter_po_bar  (0xff2402)
;   2 (SWR)  -> 0 (PO)   from tx_meter_po_bar  (0xff2402)
;   3 (COMP) -> 1 (ALC)  from tx_meter_alc     (0xff2447)
;   4 (ID)   -> 0 (PO)   from tx_meter_po_bar  (0xff2402)
;
; Calling convention at 0x022f94:
;   Input:  er3 = payload + 162 (0xff2536 on hardware; 6-byte status badge slot)
;   Preserves er0, er1, er4..er6; calls stock panel_format_status_badge first.

	.h8300sx
	.section .text
	.align 2

	.global _dtm_main_hook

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

	; Select smart automatic pair from effective primary scale (0..4)
	mov.b	@panel_meter_mode_byte:24, r1l
	and.b	#0x07, r1l
	cmp.b	#0, r1l
	beq	.Ldtm_pair_swr:16
	cmp.b	#3, r1l
	beq	.Ldtm_pair_alc:16
	cmp.b	#5, r1l
	bcc	.Ldtm_main_write:16	; >= 5: stay disabled (0, 0)

	; Primary is ALC (1), SWR (2), or ID (4) -> secondary = PO (0)
	mov.b	#0x80, r0h
	mov.b	@tx_meter_po_bar:24, r1h
	bra	.Ldtm_gate_val:16

.Ldtm_pair_swr:
	; Primary is PO (0) -> secondary = SWR (2)
	mov.b	#0x82, r0h
	mov.b	@tx_meter_swr_bar:24, r1h
	bra	.Ldtm_gate_val:16

.Ldtm_pair_alc:
	; Primary is COMP (3) -> secondary = ALC (1)
	mov.b	#0x81, r0h
	mov.b	@tx_meter_alc:24, r1h

.Ldtm_gate_val:
	; Match stock operating-payload value gating (tuner mute + hardware PTT)
	mov.b	@tuner_active_flags:24, r1l
	btst	#1, r1l
	bne	.Ldtm_main_write:16
	mov.b	@io_phdr:24, r1l
	btst	#2, r1l
	beq	.Ldtm_main_write:16
	mov.b	r1h, r0l

.Ldtm_main_write:
	mov.b	r0h, @(6:16, er3)	; payload offset 168 (0xff253c)
	mov.b	r0l, @(7:16, er3)	; payload offset 169 (0xff253d)

	mov.l	@er7+, er1
	mov.l	@er7+, er0
	rts
