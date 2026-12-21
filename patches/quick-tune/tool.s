; MODS slot 1. SELECT asks Function Pages 0.4 to close F-LIST. Only the
; synchronous RUN_RX or SHORTCUT callback can start a tune.
	.h8300sx
	.text
	.global _qt_tool
	.equ RUN_RX, 7
	.equ SHORTCUT, 8

_qt_tool:
	cmp.b #0, r0l
	bne .Lselect
	mov.l #label, er2
	mov.b #6, r0l
.Llabel:
	mov.b @er2+, r0h
	mov.b r0h, @er1
	adds #1, er1
	dec.b r0l
	bne .Llabel
	rts
.Lselect:
	cmp.b #1, r0l
	bne .Lrun
	mov.w #0x5258, r0            ; RX
	rts
.Lrun:
	mov.w @tx_abi:24, r1
	cmp.w #0x5401, r1
	bne .Lno
	cmp.b #SHORTCUT, r0l
	bne .Lgrid
	mov.w #0x0106, r0           ; older buses reject configured starts
	bra .Lconfigured_start
.Lgrid:
	cmp.b #RUN_RX, r0l
	bne .Lno
	mov.w #0x0105, r0
.Lconfigured_start:
	mov.w r0, @-er7
	jsr @qt_settings:24         ; r1h watts, r1l seconds
	mov.w @er7+, r0
	jsr @tx_call:24
	cmp.b #1, r0l
	bne .Ldone_tool
	; Band rejection also consumes the gesture. Only arm on ownership.
	mov.w #0x0100, r0
	jsr @tx_call:24
	cmp.b #3, r0l
	bne .Lconsumed
	sub.l er0, er0
	mov.l er0, @qt_auto:24
	mov.l er0, @qt_auto+4:24
	mov.l er0, @qt_auto+8:24
	mov.b @qt_cfg+3:24, r0l
	cmp.b #6, r0l
	bne .Lconsumed
	mov.b #1, r0l
	mov.b r0l, @qt_auto:24
.Lconsumed:
	mov.b #1, r0l
.Ldone_tool:
	rts
.Lno:
	sub.w r0, r0
	rts

	.section .rodata
label: .byte 5
	.ascii "QTUNE"
