; FT-891 MAIN 01-10: Dynamic TX Power Shortcut (MODS slot 5, TOOL:PWR, code 0xa5).
;
; Resolves the active TX VFO's stock power register (16-01..16-06, indices
; 0x84..0x89) from MAIN's cached TX synthesizer bytes (0xff23af + 0xff23ab)
; and opens live RX editing via Menu Favorites (FDP1 auto toast, or FPW1
; fallback on older Menu Favorites) when installed, or gracefully falls back
; to stock Menu browse on the resolved row.
;
; Function Pages callback ABI:
;   Input:  r0l = opcode (0 DRAW, 1 SELECT, 7 RUN_RX, 8 SHORTCUT); er1 = cell on DRAW.
;   Preserves er4..er6 and sp; clobbers only er0..er3.
	.h8300sx
	.include "include/dynamic_power.inc"
	.include "include/menu_recall.inc"
	.include "include/rx_guards.inc"
	.text
	.align 2
	.global _pwr_tool

	.equ CLOSE_RX, 0x5258
	.equ RUN_RX, 7
	.equ SHORTCUT, 8

_pwr_tool:
	cmp.b	#0, r0l
	bne	.Lselect:8
	mov.l	#label, er2
	mov.b	#6, r0l
.Ldraw:
	mov.b	@er2+, r0h
	mov.b	r0h, @er1+
	dec.b	r0l
	bne	.Ldraw:8
	rts

.Lselect:
	cmp.b	#1, r0l
	bne	.Lrun:8
	mov.w	#CLOSE_RX, r0
	rts

.Lrun:
	cmp.b	#RUN_RX, r0l
	beq	.Lexec:8
	cmp.b	#SHORTCUT, r0l
	bne	.Lnoop:8

.Lexec:
	bsr	rx_ok:8
	beq	.Lnoop:8
	stm.l	er4-er6, @-er7
	jsr	@panel_popup_aux_close:24
	bsr	resolve_tx_pwr:8
	mov.l	@fav_auto_marker:24, er1
	cmp.l	#0x46445031, er1	; FDP1 (Menu Favorites 1.11+ auto power)
	bne	.Ltry_fpw1:8
	jsr	@fav_auto_recall:24
	bra	.Lconfirm:8
.Ltry_fpw1:
	bsr	dp_recall_fpw1_or_browse:8
.Lconfirm:
	jsr	@beep_long_hold_confirm:24
	ldm.l	@er7+, er4-er6
.Lnoop:
	sub.w	r0, r0
	rts

; Z clear only on clean RX (allows aux popup bit 3, closed before recall).
rx_ok:
	mov.l	#rx_guards, er2
	RX_GUARD_DEFINE_WALKER dp_rx_guard_walk

; Output: r0l = resolved Menu index (0x84..0x89) for the active TX VFO.
	DP_DEFINE_RESOLVE_TX_PWR resolve_tx_pwr
	MENU_RECALL_DEFINE_FPW1_OR_BROWSE dp_recall_fpw1_or_browse, 0

	.section .rodata
	.align 2
rx_guards:
	RX_GUARDS_TX_IDLE
	RX_GUARDS_SCREEN_BASE
	RX_GUARD_ENTRY radio_mode_flags, 0x8f
	RX_GUARD_ENTRY panel_popup_screen_flags, 0xf0
	RX_GUARD_END
label:
	.byte	3
	.ascii	"PWR  "
