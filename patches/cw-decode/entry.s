; MAIN 01-10. Listen to the keyer, never drive it.
	.h8300sx
	.include "include/menu_bus.inc"
	.include "include/rx_guards.inc"
	.global _cw_event, _cw_observe, _cw_display, _cw_tool, cw_decode_menu
	.equ DIRECTION, 1      ; bit 0: send, bit 1: receive (not connected)
	.equ NOTICE, 2         ; grid feedback, slow ticks
	.equ SOURCE, 3         ; 0: inactive, 4..60: paddle WPM, 255: hand timed
	.equ DOT, 4            ; u16, ms
	.equ AGE, 6            ; u16, ms since last accepted transition
	.equ DOWN, 8
	.equ EDGE, 9           ; ms of consecutive contrary samples
	.equ PATH, 10          ; 1: root, 0: invalid, 2..127: Morse tree
	.equ SPACE, 11         ; insert on next letter, not during silence
	.equ LEARNED, 12
	.equ LINE, 13          ; last 15 characters, newest at right

	.text
	.align 2
; Lifecycle slot 4. Read once on INIT, not from the key or frame paths.
_cw_event:
	cmp.b #0, r0l
	bne .Lnot_init
	mov.w #cw_config, r1
	mov.w #2, r2
	mov.l #state, er3
	jsr @fram_read_block:24
	mov.w @state:24, r0
	and.w #0xfffc, r0            ; accept only signature + direction 0..3
	cmp.w #0xd300, r0
	beq .Lvalid
	mov.w #0xd300, r0
	mov.w r0, @state:24
.Lvalid:
	bsr .Lcancel:8
	bra rx_notice:16
.Lcancel:
	sub.w r0, r0
	mov.w r0, @state+NOTICE:24     ; clear notice and invalidate source
	rts
.Lnot_init:
	cmp.b #2, r0l
	beq .Lcancel
	cmp.b #1, r0l
	bne .Lreturn
	mov.b @state+NOTICE:24, r0l
	beq .Lreturn
	btst #3, @radio_mode_flags:24 ; keep feedback until numbered Menu closes
	bne .Lreturn
	dec.b r0l
	mov.b r0l, @state+NOTICE:24
.Lreturn:
	rts

menu_ops:
	cmp.b #MB_OP_COMMIT, r0l
	beq save
	cmp.b #MB_OP_SET, r0l
	bne .Lget
	cmp.b #4, r0h
	bhs .Lget
	mov.b r0h, @state+DIRECTION:24
	bsr .Lcancel:8
.Lget:
	mov.b @state+DIRECTION:24, r0l
	rts
save:
	mov.w #cw_config, r1
	mov.w #2, r2
	mov.l #state, er3
	jsr @fram_write_block:24
	bsr rx_notice:8
	bra .Lget

; A saved receive preference does not enable a receive input.
rx_notice:
	btst #1, @state+DIRECTION:24
	beq .Lreturn
notice:
	mov.b #150, r0l
	mov.b r0l, @state+NOTICE:24
	rts

; Five cells per MODS label. SELECT closes F-LIST; toggle only on RUN_RX.
_cw_tool:
	cmp.b #0, r0l
	bne .Lselect
	mov.l #label, er2
	mov.b #6, r0l
	bra copy:16
.Lselect:
	cmp.b #1, r0l
	bne .Lrun
	mov.w #0x5258, r0
	rts
.Lrun:
	cmp.b #7, r0l
	beq .Ltoggle
	cmp.b #8, r0l               ; SHORTCUT: toggle CW send decode directly
	bne .Lreturn:16
.Ltoggle:
	mov.l #guards, er2
	bsr rx_guard_walk:16
	beq .Lreturn:16
	mov.b @state+DIRECTION:24, r0h
	xor.b #1, r0h                ; preserve the receive preference
	mov.b #MB_OP_SET, r0l
	bsr menu_ops:16
	bsr save:16
	bsr notice:8
	sub.w r0, r0
	rts
	RX_GUARD_DEFINE_WALKER

; Display slot 3. ER1 points one byte BEFORE the operating payload. Yield
; to stock text, alpha tags, Shift previews, popups and warning overlays.
; Advertise an active CW sub-line in payload byte 172 bit 0 (@(173, er1))
; so dual-tx-meter PANEL 1.2+ can share Page 4 during CW TX.
_cw_display:
	mov.b @(173:16, er1), r0l
	and.b #0xfe, r0l
	mov.b r0l, @(173:16, er1)
	mov.b @(8:16, er1), r0l
	and.b #0x67, r0l
	bne .Lskip
	mov.b @(37:16, er1), r0l
	and.b #3, r0l
	bne .Lskip
	mov.b @state+NOTICE:24, r0l
	beq .Ltext
	mov.b @state+DIRECTION:24, r0l
	mov.b #15, r0h
	mulxu.b r0h, r0
	extu.l er0
	mov.l #notices, er2
	add.l er0, er2
	bra .Lshow
.Ltext:
	mov.b @state+SOURCE:24, r0l
	beq .Lskip
	mov.b @state+LINE+14:24, r0l
	cmp.b #32, r0l
	beq .Lskip
	mov.l #state+LINE, er2
.Lshow:
	mov.b @(173:16, er1), r0l
	or.b #1, r0l
	mov.b r0l, @(173:16, er1)
	mov.b @(37:16, er1), r0l
	or.b #1, r0l
	mov.b r0l, @(37:16, er1)
	add.l #42, er1
	mov.b #15, r0l
copy:
	mov.b @er2+, r0h
	mov.b r0h, @er1+
	dec.b r0l
	bne copy
.Lskip:
	rts

; Run stock once and preserve its result. Use actual scheduler deltas,
; not the 10 ms lifecycle pulse, TX hang, sidetone or raw paddle GPIO.
_cw_observe:
	jsr @cw_keying_task:24
	stm.l er0-er3, @-er7
	stc ccr, r0l
	mov.w r0, @-er7
	btst #0, @state+DIRECTION:24
	beq .Lrestore
	mov.b @tick_elapsed_delta:24, r0l
	beq .Lrestore
	mov.l #state, er3
	bsr sample:16
.Lrestore:
	mov.w @er7+, r0
	ldc r0l, ccr
	ldm.l @er7+, er0-er3
	rts

invalidate:
	sub.b r0l, r0l
	mov.b r0l, @(SOURCE, er3)
	rts
sample:
	mov.b @operating_mode:24, r1l
	and.b #0x0e, r1l
	cmp.b #2, r1l                 ; CW and CW-R only
	bne invalidate
	btst #2, @cw_spot_flags:24
	bne invalidate
	mov.b @cw_mem_play_rec_flags:24, r1l
	and.b #0xf0, r1l
	bne invalidate
	mov.b #255, r2l
	btst #6, @vox_and_keyer_flags:24
	beq .Lsource
	mov.b @menu_cw_keyer_type:24, r1l
	and.b #0x70, r1l
	beq .Lsource                  ; KEYER TYPE off is also straight
	mov.b @active_cw_speed_wpm:24, r2l
	cmp.b #4, r2l
	blo invalidate
	cmp.b #60, r2l
	bhi invalidate
.Lsource:
	mov.b @(SOURCE, er3), r1l
	cmp.b r1l, r2l
	beq .Ltime
	; Don't decode a fragment when enabling or switching mid-element.
	btst #0, @cw_keyer_ctrl_flags:24
	bne invalidate
	mov.b r2l, @(SOURCE, er3)
.Lseed:
	cmp.b #255, r2l
	beq .Lhand
	jsr @cw_calc_dot_ticks:24
	bra .Lstart
.Lhand:
	mov.w #60, r0                ; first mark seed, independent of KS
.Lstart:
	mov.w r0, @(DOT, er3)
	sub.w r0, r0
	mov.w r0, @(AGE, er3)
	mov.w r0, @(DOWN, er3)
	mov.b r0l, @(LEARNED, er3)
	mov.b #1, r0h
	mov.w r0, @(PATH, er3)       ; root, no pending word space
	mov.l #state+LINE, er1
	mov.b #32, r0h
	mov.b #15, r0l
.Lblank:
	mov.b r0h, @er1+
	dec.b r0l
	bne .Lblank
	rts

.Ltime:
	extu.w r0
	mov.w @(AGE, er3), r1
	add.w r0, r1
	cmp.w #8000, r1              ; abandon long pauses and stuck contacts
	blo .Lcount
	mov.b @(DOWN, er3), r0l
	bne invalidate:16
	bra .Lseed:16                ; stay armed after a long idle
.Lcount:
	mov.w r1, @(AGE, er3)
	mov.b @cw_keyer_ctrl_flags:24, r2l
	and.b #1, r2l
	mov.b @(DOWN, er3), r2h
	cmp.b r2h, r2l
	beq .Lstable
	mov.b @(EDGE, er3), r0h
	add.b r0h, r0l
	mov.b r0l, @(EDGE, er3)
	cmp.b #5, r0l
	blo .Ldone
	mov.b r2l, @(DOWN, er3)
	sub.w r0, r0
	mov.b r0l, @(EDGE, er3)
	mov.w r0, @(AGE, er3)
	cmp.b #0, r2l
	beq mark:16
	rts
.Lstable:
	sub.b r0l, r0l
	mov.b r0l, @(EDGE, er3)
	cmp.b #0, r2l
	bne .Ldone
	mov.w @(DOT, er3), r0
	shll.w r0
	cmp.w r0, r1
	blo .Ldone                   ; intra-character gap
	mov.b @(PATH, er3), r2l
	cmp.b #1, r2l
	bne letter
	shll.w r0
	mov.w @(DOT, er3), r2
	add.w r2, r0
	cmp.w r0, r1
	blo .Ldone                   ; < 5 dits
	mov.b @(LINE+14, er3), r0l
	cmp.b #32, r0l
	beq .Ldone
	mov.b #1, r0l
	mov.b r0l, @(SPACE, er3)
.Ldone:
	rts

letter:
	sub.b r0l, r0l
	mov.b r0l, @(NOTICE, er3)    ; don't hide the first decoded letter
	mov.b @(SPACE, er3), r0l
	beq .Llookup
	mov.b #32, r0h
	bsr append:8
.Llookup:
	mov.b @(PATH, er3), r0l
	extu.w r0
	extu.l er0
	mov.b @(morse:32, er0), r0h
	mov.w #0x0100, r1
	mov.w r1, @(PATH, er3)
append:
	mov.l #state+LINE, er1
	mov.b #14, r0l
.Lscroll:
	mov.b @(1:16, er1), r2l
	mov.b r2l, @er1+
	dec.b r0l
	bne .Lscroll
	mov.b r0h, @er1
	rts

; Falling edge. R1 = measured mark in ms. Treat brief taps as noise and
; overlong/oversized codes as one unknown, never a wrapped valid letter.
mark:
	mov.w @(DOT, er3), r0
	shlr.w r0
	cmp.w r0, r1
	blo .Ldone
	mov.b @(PATH, er3), r2l
	cmp.b #64, r2l
	bhs .Linvalid
	cmp.b #0, r2l
	beq .Ldone
	mov.w @(DOT, er3), r0
	shll.w r0
	shll.w r0
	mov.b @(SOURCE, er3), r2h
	cmp.b #255, r2h
	bne .Llimit
	mov.b @(LEARNED, er3), r2h
	bne .Llimit
	mov.w #450, r0               ; allow a slow opening hand-sent dah
.Llimit:
	cmp.w r0, r1
	bhi .Linvalid
	mov.w @(DOT, er3), r0
	shll.w r0
	shll.b r2l
	cmp.w r0, r1
	blo .Ldit
	inc.b r2l
	mov.b @(SOURCE, er3), r2h
	cmp.b #255, r2h
	bne .Ldit                     ; a slow paddle dah can exceed 765 ms
	mov.b #3, r2h
	divxu.b r2h, r1              ; normalize hand-sent dah to dit length
	extu.w r1
.Ldit:
	mov.b r2l, @(PATH, er3)
	mov.b @(SOURCE, er3), r2h
	cmp.b #255, r2h
	bne .Lend                     ; paddles always use stock timing
	cmp.w #30, r1
	blo .Lend
	cmp.w #150, r1
	bhi .Lend
	mov.b @(LEARNED, er3), r2h
	beq .Llearn
	mov.w @(DOT, er3), r2
	add.w r2, r0
	add.w r0, r1
	add.w #2, r1
	shlr.w r1
	shlr.w r1                     ; (3 * old + measured + 2) / 4
.Llearn:
	mov.w r1, @(DOT, er3)
	mov.b #1, r2h
	mov.b r2h, @(LEARNED, er3)
.Lend:
	rts
.Linvalid:
	sub.b r2l, r2l
	mov.b r2l, @(PATH, er3)
	rts

	.section .rodata
	.align 2
	MENU_BUS_DESC cw_decode_menu, MB_KIND_ENUM, 0, 0, 3, 1, labels, menu_ops, "CW DECODE      "
labels:
	.ascii "OFF       SEND      RECEIVE   BOTH      "
label:
	.byte 5
	.ascii "CWDEC"
notices:
	.ascii "CW DECODE OFF  "
	.ascii "CW DECODE SEND "
	.ascii "RX UNAVAILABLE "
	.ascii "BOTH: SEND ONLY"
guards:
	RX_GUARDS_TX_IDLE
	RX_GUARD_END
; Heap index 1 = root, dit = left, dah = right. Unknowns render as '?'.
morse:
	.ascii "??ETIANMSURWDKGO"
	.ascii "HVF?L?PJBXCYZQ??"
	.ascii "54?3???2&?+????1"
	.ascii "6=/???(?7???8?90"
	.ascii "?????????????_??"
	.ascii "?????.????@???'?"
	.ascii "?-????????;!?)??"
	.ascii "???,????:???????"
