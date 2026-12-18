; FT-891 MAIN 01-10: Dynamic TX Power Shortcut (MODS slot 5, TOOL:PWR, code 0xa5).
;
; Resolves the active TX VFO's stock power register (16-01..16-06, indices
; 0x84..0x89) from MAIN's cached TX synthesizer bytes (0xff23af + 0xff23ab)
; and opens live RX editing via Menu Favorites (FPW1) when installed, or
; gracefully falls back to stock Menu browse on the resolved row.
;
; Function Pages callback ABI:
;   Input:  r0l = opcode (0 DRAW, 1 SELECT, 7 RUN_RX, 8 SHORTCUT); er1 = cell on DRAW.
;   Preserves er4..er6 and sp; clobbers only er0..er3.
	.h8300sx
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
	mov.l	@fav_api_marker:24, er1
	cmp.l	#0x46505731, er1	; FPW1
	bne	.Lfallback:8
	jsr	@fav_api_recall:24
	bra	.Lconfirm:8
.Lfallback:
	mov.b	r0l, @menu_selected_index:24
	sub.b	r0l, r0l
	mov.b	r0l, @menu_cursor_row:24
	mov.b	@radio_mode_flags:24, r0l
	and.b	#0xfb, r0l
	or.b	#0x08, r0l
	mov.b	r0l, @radio_mode_flags:24
.Lconfirm:
	jsr	@beep_long_hold_confirm:24
	ldm.l	@er7+, er4-er6
.Lnoop:
	sub.w	r0, r0
	rts

; Z clear only on clean RX (allows aux popup bit 3, closed before recall).
rx_ok:
	mov.l	#rx_guards, er2
.Lrx_loop:
	mov.b	@er2, r0l
	beq	.Lrx_ok:8
	mov.l	@er2+, er3
	and.l	#0x00ffffff, er3
	mov.b	@er3, r0h
	and.b	r0l, r0h
	beq	.Lrx_loop:8
	sub.b	r0l, r0l
	rts
.Lrx_ok:
	mov.b	#1, r0l
	rts

; Output: r0l = resolved Menu index (0x84..0x89) for the active TX VFO.
resolve_tx_pwr:
	mov.b	#0x84, r0l		; HF base (16-01)
	mov.b	@synth_tx_pwr_band_group:24, r0h
	cmp.b	#4, r0h
	blo	.Lrtp_mode:8
	add.b	#3, r0l			; 50 MHz base (16-04)
.Lrtp_mode:
	mov.b	@synth_tx_mode_id:24, r0h
	cmp.b	#2, r0h			; 0/1 (LSB/USB) -> +0
	blo	.Lrtp_done:8
	inc.b	r0l			; +1 = AM
	cmp.b	#4, r0h			; 4 (AM) -> +1
	beq	.Lrtp_done:8
	inc.b	r0l			; +2 = CW/FM/RTTY/DATA
.Lrtp_done:
	rts

	.section .rodata
	.align 2
rx_guards:
	.long	wait_display_flags + 0x80000000
	.long	tx_rx_seq_state + 0xff000000
	.long	mox_flags + 0xf8000000
	.long	cw_spot_flags + 0x02000000
	.long	cat_control_flags + 0x80000000
	.long	io_phdr + 0x04000000
	.long	tuner_active_flags + 0x02000000
	.long	vfo_temp_and_tx_flags + 0x40000000
	.long	radio_mode_flags + 0x8f000000
	.long	panel_popup_screen_flags + 0xf0000000
	.long	panel_list_screen_flags + 0x90000000
	.long	panel_special_mode_flags + 0x82000000
	.long	cw_edit_and_list_flags + 0x80000000
	.byte	0
label:
	.byte	3
	.ascii	"PWR  "
